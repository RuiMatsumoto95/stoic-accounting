---
status: 採用
decided: 2026-12-04
verified: 2026-12-04 @ 40fe5f6
code: [supabase/schema.sql, supabase/manual-migrations/20261204120000_journal_history_read.sql, supabase/manual-migrations/20261204120000_journal_history_read.test.sql, lib/journal-history.ts, lib/journal-fetch.ts, lib/journal-unchanged.ts, lib/reports/journal.ts, lib/reports/ledger.ts, lib/reports/subsidiary-ledger.ts, lib/csv-export.ts, app/journal-history/page.tsx, components/journals/FixedJournalId.tsx, components/journals/JournalList.tsx, components/ledger/LedgerTable.tsx, components/pdf/documents/JournalDocument.tsx, components/pdf/documents/LedgerDocument.tsx, components/pdf/documents/SubsidiaryLedgerDocument.tsx, components/layout/NavLinks.tsx]
related: [README.md, ADR-0012, ADR-0018, ../20-database/functions-rpc.md, ../20-database/security-rls.md]
---

# ADR-0019 履歴画面と仕訳の固定ID表示

## 背景

ADR-0018で `journal_entry_versions` への版の保存を整えた。フェーズBでは、削除済みを含む全版と入力日時をSQL操作なしで確認できるよう、アプリに閲覧と出力の入口を追加した。 [要件定義 第2節・第6節](../70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md)

## 決定

### 1. 固定ID

既存の `journal_entries.id`（UUID）を固定IDとする。DB変更も別の番号の新設もしない。`ledger_view` は `entry_id` を既に持つため、ビューも変更しない。

| 出力先 | 表示 |
| --- | --- |
| 仕訳帳の一覧 | 先頭8桁 |
| 仕訳帳の詳細表示とコピー操作 | 全桁 |
| 総勘定元帳・補助元帳の画面 | 先頭8桁（行の詳細またはコピー操作で全桁） |
| 印刷・PDF・仕訳帳CSV・履歴画面・履歴CSV | 全桁 |

- 総勘定元帳・補助元帳のCSVは未実装のため対象外。
- 印刷とPDFの全桁は、列を足さず、摘要の下に小さい文字の副行として置く。A4横の現行列幅（伝票番号の列が36〜42pt）に36文字は入らない。ページあたりの行数の見積りを変えるため、PDFのページ分割は実機の出力で確認する。
- 保存中の行は仮UUIDで表示している。仮UUIDは固定IDとして表示・コピー・出力せず「保存中」と示し、保存後にDBが返したIDで置き換える。
- 利用者が編集できる伝票番号とは別の列・別のラベル（「固定ID」）で扱う。

### 2. 入力日時

- `journal_entries.created_at` を、取引日と別の項目「入力日時」として仕訳帳の一覧と詳細、履歴に出す。表示は Asia/Tokyo。NULLは「入力日時不明」。
- 履歴では「取引日」「当初の入力日時」「各版の記録日時（`recorded_at`）」の3つを分けて表示する。
- DBで保存が成功した時点で確定UUIDに切り替え、当該仕訳を1件再取得して `created_at` を反映する。再取得に失敗したら「保存済み・入力日時の取得に失敗」と表示し、再取得だけをやり直せるようにする。`create_journal_entry` の戻り値は維持する。
- 処理サイクルを超えた入力の抽出は今回含めない。

### 3. 読み取りRPC（2本）

`journal_entry_versions` への直接アクセス権限を閉じたまま、次の2本を2026-12-04に試用DBへ適用した。`SECURITY DEFINER`、所有者 `postgres`、`search_path = pg_catalog, public, pg_temp`、`STABLE` とし、実行権限は `anon` と `authenticated` に付与する。`PUBLIC` と `service_role` からは実行権限を取り消す。 [適用・検証記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)

**`search_journal_entry_histories`**（仕訳の候補を探す）

| 引数 | 型 | 内容 |
| --- | --- | --- |
| `p_company_id` | uuid | 必須。`journal_entry_versions.company_id` と照合 |
| `p_entry_id` | uuid | 固定IDの完全一致。省略可 |
| `p_date_from`, `p_date_to` | date | 取引日の範囲。いずれかの版が範囲内なら対象。省略可 |
| `p_reference_number` | integer | 伝票番号の完全一致。いずれかの版で一致。省略可 |
| `p_keyword` | text | 摘要・補足の部分一致。`%` `_` `\` はエスケープし、`ilike` に型付きで渡す。省略可 |
| `p_limit`, `p_offset` | integer | 件数は既定50、上限200。開始位置は既定0、0以上。範囲外は拒否する |

- 複数条件は**同じ版**がすべて満たしたときにヒットとする。日付が旧版、摘要が新版のように版をまたぐ組合せは、ヒットしない。
- 明細の科目・金額・税区分は検索条件に含めない。
- 戻り値は仕訳単位の行：`entry_id`、`period_id`、`version_count`、`first_recorded_at`、`last_op`（`DELETE` なら削除済み）、最新版の取引日・摘要・伝票番号、`total_count`。並びは最新の `recorded_at` の降順、次いで `entry_id`。
- 条件が1つもない場合は拒否する（全件走査を避ける）。

**`get_journal_entry_history`**（1件の全版）

- 引数は `p_company_id`、`p_entry_id`、`p_after_version_no`（既定0）、`p_limit`（既定200、上限500）。`version_no` が開始位置より大きい版を昇順に返す。戻り値は `version_no`、`op`、`recorded_at`、`period_id`、`snapshot`。
- 版の `company_id` が引数と異なる場合は、存在しない場合と同じ「見つからない」として返し、他社の仕訳の有無を明かさない。
- クライアントは最後の `version_no` から次を取得し、空のページまで繰り返す。画面とCSVは取得した全版を扱う。

**範囲と限界**

- RPCの会社照合が保証するのは、**指定した会社の外の履歴を返さない**こと。現行アプリには利用者のログインと会社への所属判定がないため、別会社のIDを指定した呼び出しを利用者単位で拒否することはできない。仕訳・明細の読み取りポリシーも同じ前提。架空データを利用者1人で扱う試用段階で許容し、利用者単位の閲覧制限が必須になった時点で認証と所属確認を先に設計する。
- クライアントは `assertActiveCompany` で作業中の会社と照合する。画面上の取り違え防止であり、認可ではない。

### 4. 検索方式と試用DBの実測件数

スナップショットのJSON（`snapshot->'entry'->>'date'` など）を直接検索し、新しい索引・列は追加していない。2026-12-04の適用後に試用DBを集計した結果は、総4,125版・8,795明細。総版数のうち `BASELINE` は4,104版。2026-12-12に、版の最も多い会社（6,338版・試用DB全体11,662版）でpsqlから検索を計ると、会社全体で216〜454 ms、件数の多いキーワードで65〜315 ms、そのほかの条件は100 ms未満だった。会社全体の条件では、表全体のSeq Scan・件数の見積もりのずれ・一時ファイルの使用がある。2026-12-13に、同じ会社・同じ条件をアプリの画面からChromeのネットワークパネルで各3回計ると、RPCの応答待ちは、0件のキーワード検索の1回（1.03秒）を除くと45〜652 msだった。条件を変えた最初の1回が遅いことが多く、会社全体の条件は続けて計っても130〜420 msの幅でばらついた。`pg_stat_statements` では、この1.03秒と2026-12-12の1,392 msはどちらもDBの中での実行時間で、ディスクの読み込みや一時ファイルでは説明できない。原因は特定していない。改善の候補（`snapshot` を持ち回らない集計、`company_id` を含む索引）は記録だけで、方針は未決定。 [集計と測定手順](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)・[ブラウザーでの計測](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md#ブラウザーでの検索所要時間2026-12-13)

### 5. 画面と履歴CSV

- メニューに独立した項目「仕訳履歴」（`/journal-history`）を置く。固定ID・取引日・伝票番号・摘要で検索し、候補一覧から1件を開くと全版を `version_no` 順に表示する。`BASELINE` の版は「移行時点の状態」と表示し、`CREATE` などの版と区別する。
- 確定済みの期の仕訳でも全版を読める。画面から仕訳は書き換えない。
- 画面に「段階1で記録済みの版も表示します。履歴の完全性の起点は2026-12-03の段階2適用時点です。旧ログ（`journal_entry_logs`）は表示しません」と示す。（2026-12-22に、試用DBだけの日付と内部の用語を除き、「仕訳の登録・訂正・削除の記録をすべて表示します。「移行時点の状態」と表示される記録より前の変更は、残っていない場合があります。」へ改めた。旧ログを表示しないことは変わらない。）履歴は `journal_entry_versions` を読む2本のRPCから取得する。
- 科目名と税区分名は、現在のマスターで解決する。解決できない科目はIDを表示する。当時の名称は再現しない（第5節の「改称前の科目」は別件）。
- 履歴CSVは共通のCSV出力関数を使う。対象は**開いている1件の全版**とし、画面の版数・明細数と照合できるようにする。1行は版×明細。明細が0件の版は明細欄を空欄にした行を出す。列は、固定ID、版番号、操作、記録日時、入力日時、取引日、伝票番号、摘要、補足、期ID、明細行、借貸、科目ID、科目名、金額、税区分、生成元。生成元は、別セッションの完了前は空欄とする。
- 取り込んだ文字列はJSXで表示し、`dangerouslySetInnerHTML` は使わない。取得失敗は空の結果として扱わず、エラーを表示する。

### 6. 試験

- SQLテストは単一の `DO` ブロックで行い、最後の例外で取り消す。会社Aを指定し、会社Bの固定IDを渡すと検索・詳細ともに見つからないこと、`anon` と `authenticated` から表を直接読めないこと、検索条件ごとの結果、上限と不正引数の拒否、分割取得、削除済み仕訳の全版を検証する。
- 利用者が試用DBに手動適用し、テストSQLが最後の意図的な例外 `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)` で終了した。フェーズBでは独立した検証DBを用意しないと決めた。2接続の同時実行は2026-12-12に試用DBで確認した。読み取りは書き込みの未コミット中も待機せず、未コミットの版は見えず、全版の続きの取得に抜けや重複はなかった。検索のoffset方式のページ送りは、途中の訂正で重複と抜けが起きる。 [適用・検証記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)
- 日記帳の行内編集は、内容に変更がなければ保存を省略する。利用者は変更せずに行を離れたときに版が増えないことを確認した。実際の訂正で「訂正」版が1つ増えることは2026-12-10に確認した。処理サイクルを設定して遅れた入力を見分ける試験は未確認。 [画面確認の記録](../60-testing/manual-verification.md#仕訳履歴と固定id2026-12-04)・[訂正の確認](../60-testing/manual-verification.md#試用dbでの残項目の確認2026-12-10)

## 検討した別案

| 案 | 不採用の理由 |
| --- | --- |
| 版の表に `anon` のSELECT権限とポリシーを付ける | 会社の絞り込みがクライアント任せになり、ADR-0018 の「直接のSELECT権限を付けない」と矛盾する |
| 別の表示用番号を自動採番する | DB変更とロックが増える。UUIDで要件を満たせるため、利用者の決定で見送り |
| 作成RPCの戻り値に `created_at` を足す | 書き込みRPCの変更になる。保存後の再取得で足りる |
| 旧ログも画面に出す | 版順を持たず、完全性の起点も異なる。旧ログだけにある削除済みの仕訳はテストデータ |

## 実装への影響

- DB：読み取りRPC2本の変更・テスト・ロールバック・適用手順のSQL。表と書き込みRPCは変更しない。
- アプリ：履歴画面、履歴CSV、固定ID・入力日時の表示、ナビゲーション。
- 文書：仕訳帳・元帳・履歴機能の仕様、`functions-rpc.md`、`security-rls.md`、`CHANGELOG.md`、`roadmap.md`。

