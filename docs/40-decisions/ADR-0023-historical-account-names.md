---
status: 採用
decided: 2026-12-14
verified: 2026-12-17 @ 2fe6734 # 作業ツリーで段階2b適用後の定義ダンプと照合
code: [supabase/schema.sql, supabase/manual-migrations, lib/account-master.ts, lib/fiscal-period-operations.ts, lib/journal-query.ts, lib/journal-history.ts, lib/reports/ledger.ts, lib/ledger-counterparts.ts, lib/ledger-output.ts, lib/pdf/ledger-route.ts, lib/csv-export.ts, lib/ledger-journal-view.ts]
related: [ADR-0009, ADR-0010, ADR-0018, ADR-0019, ADR-0022, ../20-database/triggers-constraints.md, ../20-database/security-rls.md, ../50-operations/db-change-procedure.md, ../50-operations/denshi-books/acceptance.md]
---

# ADR-0023 科目の変更履歴と年度確定時の表示を保存する

## 背景と現行の確認

国税庁の一問一答の帳簿問18は、取引を正しく表示するために関係するマスターデータを保存する考え方を示している。ストイック会計の試験5では、旧年度の帳簿で改称前の科目名と明細・履歴を照合する（2026-12-18に、別環境への復元は試験5から外し、バックアップ手順で扱うことにした）。2027年1月1日の備付開始までに優先するのは、科目を改称した時点で記録が残ることである。 [国税庁「電子帳簿保存法一問一答」問18](https://www.nta.go.jp/law/joho-zeikaishaku/sonota/jirei/r0807/02.htm)・[試験5](../50-operations/denshi-books/acceptance.md#試験5旧年度の表示と提示提出)

| 確認箇所 | 調査基点 `8bf98b1` の状態 |
| --- | --- |
| 科目の変更 | 科目の作成・更新・削除は `accounts` に直接書き込む。親・区分の変更に対する確定済み期のガードは、名称・コードだけの変更には働かない。 [科目の保存・削除](../../lib/account-master.ts#L85)・[科目の削除](../../lib/account-master.ts#L119)・[科目のガード](../../supabase/schema.sql#L5533) |
| 期の確定・解除 | RPCは `closed_at` を更新する。`anon` と `authenticated` には期テーブルの直接 `UPDATE` 権限がある。両経路は同じトリガーで検査する。確定済みの状態で期を新規作成する操作は、既存の `INSERT` ガードが拒否する。 [確定RPC](../../supabase/schema.sql#L562)・[解除RPC](../../supabase/schema.sql#L3758)・[更新トリガー](../../supabase/schema.sql#L5589)・[新規作成のガード](../../supabase/schema.sql#L2318)・[期テーブルの権限](../../supabase/schema.sql#L7258) |
| 仕訳の版 | 明細の `account_id` は残る。科目の名称は版に記録していないため、画面とCSVは現在のマスターを参照する。 [版の作成](../../supabase/schema.sql#L3508)・[履歴の画面](../../app/journal-history/page.tsx#L217)・[履歴CSV](../../lib/journal-history.ts#L154) |
| 帳簿の名称 | 親科目と補助科目の表示は `journalAccountName` で組み立てる。元帳の科目見出しと残高の方向は取得時点の科目一覧を使い、相手科目は `ledger_view` が現在名から「ほか」付きの文字列を作る。元帳のPDFは画面側のダイジェストと照合する。 [科目名の組み立て](../../lib/journal-query.ts#L18)・[元帳の科目一覧](../../lib/reports/ledger.ts#L63)・[相手科目の表示](../../supabase/schema.sql#L4813)・[PDF照合](../../lib/pdf/ledger-route.ts#L22) |

## 1. 年度帳簿の表示と期中の履歴

| 要件 | 提案する基準 |
| --- | --- |
| 年度帳簿の表示 | 確定済みの期は確定操作時に保存した名称・コード・親科目で揃える。年末日と確定操作の日が異なる場合も、基準は確定操作時とする。未確定期は現在のマスターを表示する。 |
| 期中の変更の保存 | 名称・コード・親科目の変更ごとに旧値、新値、変更時刻を残す。A→B→Cの間に仕訳を更新しなくてもBを残す。仕訳履歴は各版の記録時点の表示を使う。 |

確定時のスナップショットだけでは、期中に一時的に使われた科目名を再現できない。仕訳の版に名称を含める場合も、仕訳を変更せず科目だけを改称した期間は科目の変更履歴で補う。 [仕訳の版が作られる操作](ADR-0018-journal-entry-versions.md#履歴の構造と操作単位)

## 2. 科目の変更履歴

- 追記専用の `account_display_history`（仮称）に会社ID、科目ID、イベントID、操作、変更時刻、旧値と新値の名称・コード・親科目IDを保持する。順序は同一科目のイベントIDで判別し、時刻が同じ行も区別する。親科目自身が改称した場合は、その親科目のイベントから名称をたどる。
- 作成と対象列に差がある更新を、`accounts` の行トリガーで同じトランザクションに記録する。現行の削除操作で科目が消えても最後の状態を追えるよう、削除時も旧値を記録する。削除や後続の改称で既に記録した履歴は消えない構造にする。 [科目マスターの更新・削除](../../lib/account-master.ts#L85)
- 適用時に現存する科目を `BASELINE` として記録し、操作名と記録日時で「移行時点」を示す。適用前の科目名や変更日は推定せず、不明と扱う。基点追加の再試行で同じ基点を二重登録しない。
- 新表はRLSを有効にし、通常ロールからの直接操作を許さないポリシーとACLにする。 `PUBLIC`・`anon`・`authenticated`・`service_role` の直接権限を取り消し、既定の `TRUNCATE`・`REFERENCES`・`TRIGGER`・`MAINTAIN` も確認する。保護表へ追記するトリガー関数には専用の `SECURITY DEFINER` を使い、検索パスを `pg_catalog, pg_temp` に固定して参照先をスキーマ修飾する。トリガー用・内部関数の `EXECUTE` は通常ロールと `PUBLIC` に付与しない。 [既存の仕訳履歴の権限](../20-database/security-rls.md#仕訳履歴の段階1と段階2)・[権限確認の手順](../50-operations/db-change-procedure.md#権限変更で確認する点)

## 3. 期の科目スナップショットと有効版

- `period_account_name_events` と `period_account_names`（仮称）を追加する。イベントのキーは会社ID・期ID・連番とし、種類、操作日時、名称採取日時、確定時か移行時点かを保持する。名称の行は同じ会社・期・確定イベントに属する科目IDで一意とし、科目名、コード、親科目IDを保存する。親科目も同じ版に含める。既存の元帳が残高の借貸方向に使う科目の `type` も補助情報として同じ版に保存する。科目・期のマスターを削除しても監査記録は維持する。 [元帳の科目と残高方向](../../lib/reports/ledger.ts#L117)
- 確定操作で `CLOSE` と同時にその会社の科目一覧を保存する。確定済み期の最新イベントが `CLOSE` ならその版を有効とする。確定解除は `REOPEN` を追記して有効版を外す。再確定は連番を進め、新しい `CLOSE` と名称の行を追加する。旧版は照合用に保持する。確定後に科目が追加されても、確定済み期の科目一覧には加えない。
- 既存の確定済み期は、保存済みの確定日時を維持しつつ、適用時の値で初期化する。画面・出力で「移行時点の名称」と示し、適用前の表示は不明として扱う。確定済み期に有効版や必要な科目・親科目がない場合は、取得不完全として画面・出力を止める。
- 名称スナップショットとイベントの表にも前節のRLSと権限の方針を適用する。帳簿用の読み取りは会社IDと期IDの一致、対象版と科目の所属を検証する専用RPCを使う。必要な入口に限り `anon`・`authenticated` に `EXECUTE` を付与する。この照合は会社・期の取り違えを防ぐ。利用者の会社所属に基づく認可は引き続き別の課題である。 [履歴の読み取りRPCの方針](ADR-0019-journal-history-view-and-fixed-id.md#3-読み取りrpc2本)

## 4. 確定処理の原子性とロック

| 比較した案 | 提案の判断 |
| --- | --- |
| 共通のトリガーでスナップショットを保存する | 採用案。既存の `BEFORE UPDATE` で検査・会社ロックを行い、`closed_at` が遷移した場合の `AFTER UPDATE` で保護表へ追記する。RPCと直接更新の両方に効き、保存失敗時は確定・解除と既存の操作ログも同じトランザクションで取り消される。 |
| 確定・解除をRPCに限定する | 見送り。 `closed_at` の直接更新を閉じるには、現在期の切替や期名・終了日の編集に使う直接更新権限も見直す必要がある。アプリは既存の確定・解除RPCを引き続き入口にする。 [現在期と期名の更新](../../lib/fiscal-period-operations.ts#L60) |

| 処理 | ロックと並行実行の扱い |
| --- | --- |
| 確定・解除 | 期の更新行 → 会社単位の排他アドバイザリロックを維持する。確定後のトリガーはそのロックの下で通常の参照を行い、科目行の追加ロックを取らない。確定・解除の順序と1トランザクション1期の運用は既存どおりとする。 [現行トリガーのロック](../../supabase/schema.sql#L2406)・[既存のロック順](../20-database/triggers-constraints.md#ロック取得順序) |
| 科目変更 | 科目行の操作 → 同じ会社単位の共有アドバイザリロック → 履歴追記。名称・コードの変更、親の変更、作成、削除を対象にする。現行の親・区分のガードが先に共有ロックを取得する経路もある。期の行はロックしない。 [科目ガードのロック](../../supabase/schema.sql#L2127)・[会社単位のロック関数](../../supabase/schema.sql#L3321) |
| 改称が先 | 共有ロックを保持する改称の終了を確定が待つ。改称がコミットされた場合は変更後、取り消された場合は変更前の値を保存する。 |
| 確定が先 | 確定の終了を改称のトランザクションが待つ。確定版には確定から見えていたコミット済みの名称を保存し、その後の改称は現在のマスターと変更履歴に反映する。 |

確定・解除は `READ COMMITTED` で実行し、排他ロック取得後に別のSQL文で確定用のマスターを取得する。待機前のスナップショットを使い続ける分離レベルでは処理を拒否する。確定・解除の入口を問わずトリガーで検査し、追加する拒否は `P0001` と業務コードを使ってアプリのエラー表示に対応させる。既存のCSV受付にも、ロック取得と参照を分けて同じ分離レベルを要求する実装がある。 [CSV受付の検査](../../supabase/schema.sql#L1150)・[PostgreSQLの分離レベル](https://www.postgresql.org/docs/17/transaction-iso.html)・[関数内の参照の可視性](https://www.postgresql.org/docs/17/xfunc-volatility.html)

## 5. 表示対象と名称を解決する位置

- 対象は仕訳日記帳・総勘定元帳・補助元帳・仕訳履歴。帳簿3画面の画面・印刷・PDF・CSVと、仕訳履歴の詳細画面・既存の1仕訳単位のCSVを揃える。仕訳履歴の専用PDFは対象外。確定版か現在の科目マスターかを会社・期単位で決める共通の読み取りを `lib/account-master.ts` 付近に置く。画面で選ぶ科目、科目見出し、仕訳明細、印刷・PDF・CSVで同じ資料を参照する。期の有効版が読み込み中に変わった場合は世代を照合し、結果を読み直す。対象帳簿の表示に必要な名称の取得件数と重複を確認する。 [現行の履歴CSV](../30-features/journal-history.md#履歴csv)
- 元帳は `lib/reports/ledger.ts` を共通の取得経路とする。 `lib/ledger-counterparts.ts` が取得する反対側明細を、行番号・明細IDの順に扱い、先頭の科目IDと件数から「ほか」を組み立て直す。 `ledger_view` の既存列・権限は維持し、対象帳簿の相手科目名には表示用の科目一覧を使う。年度全体CSVも同じ経路を使い、同一期の版を共有する。元帳の「仕訳を表示」は埋め込みの現在名より期の表示用の科目一覧を優先する。元帳のPDF照合にも、解決済みの科目・相手科目と名称の出典を反映する。 [反対側明細の取得](../../lib/ledger-counterparts.ts#L11)・[元帳の照合データ](../../lib/ledger-output.ts#L47)・[元帳の閲覧ダイアログ](../../lib/ledger-journal-view.ts#L59)
- 履歴の明細には科目・親科目の記録時点のID、コード、名称を、科目と親を同じ参照で読んで埋め込む案を採用する。履歴表の時刻から都度解決する案は、削除済みの仕訳を読むたびに科目と親の有効範囲を復元する必要があり、同時更新で観測した名称の判定も増える。埋め込み方式では画面と履歴CSVが同じ版の値を使える。旧い版は現在名（科目がなければID）を参考表示し、画面と履歴CSVで「当時の名称なし」と識別する。旧版のJSONは書き換えない。 [仕訳版を見せる画面](../../app/journal-history/page.tsx#L195)・[履歴CSVの現行列](../../lib/journal-history.ts#L154)
- 科目コードは保存し、現行の出力でコードを使う箇所にも同じ版を反映する。仕訳履歴CSVは名称の出典と記録時点のコードを確認できる列を設ける。対象は科目名・コード・親科目の表示。試算表・B/S・P/Lは後続の対象とし、現在のマスターで解決される税区分名の変更も残課題とする。

## 6. 確定済み期に関係する科目の変更

名称・コードだけの改称は現行どおり可能とする。変更後の値は現在のマスターと以後の履歴・確定時の記録に反映する。既に確定した期は保存した版で表示する。親科目や区分の変更は現行の期首残高・確定済み期のガードに従う。 [年度確定後に制限される変更](../20-database/triggers-constraints.md#年度確定後の書き込み)

## 承認後の変更範囲とSQLの構成案

段階2a（科目変更履歴と移行時点の登録）、段階2b（期のスナップショット、仕訳の版、読み取りRPC）、段階2c（アプリの表示と出力）の順に進める。各段階の適用と確認は利用者が行い、結果を受け取ってから次の段階に進む。段階2aは2026年12月14日に試用DBへ適用済み。段階2bも隔離DBでの検証後、同日に試用DBへ適用済み。段階2cはアプリに実装済みで、画面確認は2026-12-17に最終状態を照合して一部を残した（[実施結果](../60-testing/manual-verification.md#実施結果2026-12-17)）。段階2bまでの定義ダンプは2026-12-17に取得して `schema.sql` に反映済み。 [段階2aの適用結果](../../supabase/manual-migrations/20261214200000_account_display_history_apply.md#試用dbへの適用結果2026-12-14)・[段階2bの適用結果](../../supabase/manual-migrations/20261214210000_period_account_names_apply.md#試用dbへの適用結果2026-12-14)・[段階2cの画面確認手順](../60-testing/manual-verification.md#改称前の科目名の表示と出力adr-0023-段階2c)

| 単位 | 変更候補と適用順 |
| --- | --- |
| 科目変更の記録を開始 | 先に `supabase/manual-migrations/` の日時付き変更SQLで、変更履歴表・RLS・ACLと科目のトリガーを追加し、移行時点を同じトランザクションで登録する。対応する `.test.sql` と `_apply.md` で改称・権限を確認する。2027年1月1日の備付開始前に記録の開始を優先する。 |
| 期のスナップショットと読み取り | 次の日時付き変更SQLで期のイベント・明細表、確定・解除の追記トリガー、履歴版の名称捕捉、読み取りRPCを追加し、既存の確定済み期を初期化する。対応する `.test.sql`、`_apply.md` と2接続の確認手順を用意する。適用は事前のバックアップと書き込み停止の範囲を確認し、同じトランザクションで権限・トリガー・初期化を揃える。失敗時に部分適用を残さず、適用後の切り戻しで記録済みデータを保全する手順も決める。 |
| 仕訳日記帳・履歴 | `lib/account-master.ts` 近傍の共通モジュール、`lib/journal-query.ts`、`lib/journal-history.ts`、`lib/csv-export.ts`、`lib/reports/journal.ts`、`app/journals/page.tsx`、`app/journal-history/page.tsx`。`components/journals/JournalList.tsx`、`JournalPrint.tsx` と `app/api/pdf/journal/route.ts`・PDF書類に表示経路の漏れがないか確認する。 |
| 総勘定元帳・補助元帳 | `lib/reports/ledger.ts`、`lib/ledger-counterparts.ts`、`lib/ledger-output.ts`、`lib/pdf/ledger-route.ts`、`lib/ledger-journal-view.ts`、`components/ledger/LedgerPage.tsx`、`LedgerTable.tsx`、`JournalEntryViewDialog.tsx`。既存の編集用科目と閲覧用の名称は用途を区別する。 |
| エラー・テスト | `lib/errors.ts`、`lib/supabase-error-handler.ts`、`__tests__/journal-history.test.ts`、`journal-report.test.ts`、`journal-full-output.test.ts`、`ledger-journal-view.test.ts`、`ledger-report-pagination.test.ts`、`ledger-search-output.test.ts` 等の関連テスト。 |
| 適用後の記録 | 利用者による適用後の定義ダンプを `supabase/schema.sql` に反映する（段階2bまでは2026-12-17に反映済み）。DB仕様・適用履歴と機能仕様、`docs/50-operations/denshi-books/acceptance.md`、`system-overview.md`、`handover/denshi-gap-report.md`、`docs/roadmap.md`、`CHANGELOG.md` を更新する。実装、利用者による適用、別環境での復元を区別する。 |

## 検証計画と試験5

- 通常のSQLテストは単一の `DO` ブロックとし、最後の意図的な例外で架空データを取り消す。移行起点、作成、A→B→C、親科目の改称・付替え、コード変更、削除、未変更時、各操作の巻き戻しを確認する。確定RPCと直接更新、解除後の旧版、再確定後の有効版、帳票の名称欠落、別会社との照合、通常ロールの実効権限を確認する。
- 独立した2接続で、Aが改称を保留してBが確定する順と、Aが確定を保留してBが改称する順を確認する。待機の有無、先行側のコミット・取り消し、両方の処理後の有効版と改称履歴まで照合する。非対応の分離レベルでは中途半端な確定状態が残らないことも確認する。検証専用DBを使い、後片付けまで手順に含める。
- 利用者向けの適用手順書では、個別の確認SQLは1文ずつ番号・期待結果を付け、それぞれ1回実行と明記する。変更SQL、ロールバック、単一 `DO` のテストはそれぞれブロック全体を1回で実行するよう示す。 [SQL Editorのルール](../../AGENTS.md#supabase-sql-editor)・[SQLテスト](../60-testing/sql-tests.md)
- 承認後のアプリ変更は `npm test`、`npm run typecheck`、試用設定での `npm run build`、文書検査とdriftを実施する。4画面の該当出力を比較し、親の改称、相手科目複数の「ほか」、旧版の出典表示、元帳PDFの照合も確認する。
- 試験5は、改称・確定・解除・再確定を含む架空データで、当時の科目名・コード・親科目と全明細を画面・書面・CSVで照合した時点で判定する（2026-12-18変更。別環境への復元はバックアップ手順で確認する）。解除後に仕訳自体を変更した場合に、過去に出した帳簿と同じ明細で照合するには、当時の仕訳データを含むバックアップも併せて使用する。別環境への復元と帳票照合は未実施。 [試験5の手順](../50-operations/denshi-books/acceptance.md#試験5旧年度の表示と提示提出)
