# 電子帳簿保存法の要件と現行実装の差分

## 次の担当者が最初に読む資料

1. [ADR-0018：仕訳の登録から削除までの版を保存する](../docs/40-decisions/ADR-0018-journal-entry-versions.md)
2. [ADR-0019：履歴画面と仕訳の固定ID表示](../docs/40-decisions/ADR-0019-journal-history-view-and-fixed-id.md)
3. [仕訳履歴の操作と出力](../docs/30-features/journal-history.md)
4. [読み取りRPCの適用手順と検証記録](../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)

## フェーズB後の状況（2026-12-04）

`main` の `40fe5f6` でフェーズBを実装し、2026-12-04に読み取りRPC2本を試用DBへ手動適用した。履歴の完全性の起点は2026-12-03の段階2適用時点。段階1で記録済みの版も表示し、旧ログ（`journal_entry_logs`）は検索・表示の対象外とする。 [適用・検証記録](../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)

### 解消済みの項目

| 項目 | 実装された範囲 |
| --- | --- |
| 固定ID | 既存の仕訳UUIDを伝票番号と分けて表示する。仕訳日記帳・総勘定元帳・補助元帳の一覧は先頭8桁、詳細・コピー・印刷・PDF・仕訳日記帳CSVと履歴は全桁。 [ADR-0019](../docs/40-decisions/ADR-0019-journal-history-view-and-fixed-id.md#1-固定id) |
| 入力日時 | 仕訳日記帳と履歴で取引日と当初の入力日時を別項目として表示する。表示は Asia/Tokyo。日時がNULLの場合は「入力日時不明」と表示する。 [仕訳履歴](../docs/30-features/journal-history.md#検索と版の表示) |
| 削除済みを含む履歴の閲覧・CSV | 固定ID、旧版・新版の取引日や伝票番号、摘要・補足から履歴を検索できる。開いた仕訳の全版・全明細を表示し、同じ範囲をCSVに出力する。 [仕訳履歴](../docs/30-features/journal-history.md) |

試用DBのテストSQLは意図的な終了例外 `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)` まで到達した。総4,125版・8,795明細を集計し、総版数のうち `BASELINE` は4,104版だった。利用者は検索、全版表示、履歴CSV、固定ID・入力日時、日記帳の入力を画面確認した。日記帳の行内編集で変更せずに離れた場合は版が増えなかった。この時点で未確認だった、実際の訂正で「訂正」版が1つ増えること、検索の所要時間、2接続の同時実行は、2026-12-10〜13に試用DBで確認した。 [変更履歴](../CHANGELOG.md)フェーズBでは独立した検証DBを用意しないと決めた。標準ビルドは変更前の `7d2dec1` と同じくTurbopackで途中終了し、`--webpack` では成功した。 [画面・ビルドの検証記録](../docs/60-testing/manual-verification.md#仕訳履歴と固定id2026-12-04)

### 残る項目

| 項目 | 引継ぎ内容 |
| --- | --- |
| 生成元とCSV取込元の照合 | 元ファイル・行・取込バッチと本登録した仕訳IDを結び付ける。【フェーズEで実装し、mainへ反映済み。履歴の画面とCSVに生成元を表示する。DB適用とSQLテスト通過は2026-12-05。ブラウザー確認と2接続の同時実行は2026-12-06に確認済み。1,200仕訳の取込でブラウザーが固まった件は、画面・RPCの改善と分割送信、DB内の定期実行による本登録の受付を実装した。2026-12-10に架空の1,531仕訳の本登録が受付で完了した。日本語IME（Edge・Google日本語入力）は2026-12-06に仕訳日記帳・履歴画面の入力欄で確認済み】 |
| 処理サイクルを超えた入力の抽出 | **実装済み・試用DBで確認済み（一部未確認）**。会社ごとの処理サイクル、期限後検索、日記帳・印刷・PDF・CSVの根拠表示を実装し、2026-12-13に利用者がChromeで通常操作と再現用の状態を確認した。未確認は入力日時が不明の実機再現、性能、同時実行、Edge・Google日本語入力。 [設計](../docs/40-decisions/ADR-0022-late-journal-entry-search.md)・[受入手順](late-entry-phase3-browser-check.md) |
| 全件取得と出力条件の統一 | **実装済み・試用DBで確認済み（一部未確認）**。仕訳日記帳と両元帳の画面・印刷・PDF・CSVに同じ検索条件を使い、取得上限の1,000行を超える件数で確認した。未確認は紙への出力と、科目一覧・期首残高の取得上限超過（模擬APIの自動テストでは確認済み）。 [仕訳日記帳の確認](../docs/60-testing/manual-verification.md#仕訳日記帳の全件出力2026-12-04)・[試用DBでの確認](../docs/60-testing/manual-verification.md#試用dbでの残項目の確認2026-12-11) |
| 総勘定元帳のCSV | **実装済み・試用DBで確認済み**。「表示中の科目」と「年度全体」を出力でき、前期繰越行は区分で明示する。 [両元帳の出力](../docs/30-features/ledger.md#期首残高と出力) |
| 元帳から借貸全行を開く導線 | 2026-12-14に `e441461` で実装した。総勘定元帳・補助元帳の明細行から借方・貸方の全明細と貸借合計を読み取り専用で開き、固定IDの全桁を確認できる。キー操作・フォーカス・日本語入力・印刷を含む実機確認は、2026-12-14にWindows 11・Chrome・日本語入力で利用者が確認済み。Edge・Google日本語入力は未確認。 [両元帳の閲覧操作](../docs/30-features/ledger.md#仕訳全体の閲覧) |
| システム関係書類の備付け | 4種類のひな形、管理表、試験5・6の手順を整備。実際の備付け（使用版と保存先の管理表への記録）は未確認。試験5は架空データで実施済み（2026-12-18、表示・書面出力は本人の報告）、試験6は未実施。 [書類一覧](../docs/50-operations/denshi-books/README.md) |
| 改称前の科目の再現 | **実装済み・画面確認は一部実施**（2026-12-17に最終状態の画面・PDF・CSVを照合し、移行時点の名称の表示も確認。2026-12-18に新しい架空の会社で改称・確定・解除・再確定の各直後の画面を確認し、日記帳・両元帳のPDFと4画面の印刷プレビューを利用者が確認。補助元帳のCSV、移行時点の名称の補助元帳・日記帳のPDFと印刷は未確認）。確定済みの期は確定時の科目名・コード・親科目、仕訳履歴は各版の記録時点の名称を表示する。段階2bまでのDB変更は2026-12-14に試用DBへ適用済み。段階2cの未確認分の確認と、別環境への復元と照合（試験5）が残る。定義ダンプは2026-12-17に更新済み。記録開始前の名称は不明と扱う。 [設計](../docs/40-decisions/ADR-0023-historical-account-names.md)・[画面確認手順](../docs/60-testing/manual-verification.md#改称前の科目名の表示と出力adr-0023-段階2c) |
| 履歴の検索条件の拡張 | 明細の科目・金額・税区分を検索条件に加えるか検討する。 |
| 認証と会社への所属確認 | RPCの会社ID照合は指定会社の外の履歴を除く。利用者本人と会社への所属に基づくアクセス制御は今後の課題。 |
| 仕訳帳の空欄検索 | 【2026-12-13に実装。摘要の空欄（空白のみを含む）と伝票番号なしで絞り込み、画面・印刷・PDF・CSVに同じ条件を使う。取引日と明細金額はDBで必須のため空欄はない。税区分なしの検索は対象外。試用DBでブラウザー確認・PDFの目視・日本語入力を確認済み。両方の条件を載せたPDFの目視は未確認】 [仕訳日記帳](../docs/30-features/journals.md#一覧の検索と並び順)・[確認記録](../docs/60-testing/manual-verification.md#仕訳帳の空欄検索2026-12-13) |
| 履歴CSVの対象範囲 | 現在は開いている1仕訳の全版を出力する。検索結果全体に広げるかは未決。 |

## フェーズA・B前の調査記録

以下の第1〜7節と判定表は、履歴の記録・閲覧を実装する前の調査記録。現在の適用状況と残課題は上のフェーズB後の状況を参照。

調査基準は2026年12月3日時点のローカル `main`（`5ae56c77aaff5c4c173ae4d84ddfbc27b0b2548d`）。ローカルの `origin/main` 参照も同じコミットで、元帳編集の `80a816f` を含む。判定基準は [要件定義の第2・3節と第6節の試験1〜4](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L17) の記述と受入条件。

通常の訂正・削除では、変更前のヘッダーと全明細を1件ずつ保存する経路がある。一方、初回登録と明細だけの変更は記録されず、履歴・削除済み仕訳を利用者が探せる画面やCSVもない。仕訳帳は検索機能を持つが、画面・PDFの取得上限とブラウザー印刷の表示範囲に制約がある。総勘定元帳は科目別に明細をページ取得するが、日付・金額検索とCSV出力がない。

| 要件 | 判定 | 主な不足 |
| --- | --- | --- |
| 帳簿の記載事項 | 一部 | 仕訳帳の全件取得と、元帳から複合仕訳の全明細を確認する導線に制約がある。 |
| 画面・書面出力 | 一部 | 仕訳帳の全件印刷と元帳の抽出印刷が不足し、所要時間・見読性は未確認。 |
| ダウンロード | 一部 | 総勘定元帳のCSVがなく、仕訳帳CSVにも取得上限が及ぶ。 |
| 訂正・削除履歴 | 満たさない | 全経路の履歴が揃わず、利用者が履歴を閲覧・出力できない。 |
| 処理期間後の追加入力 | 一部 | 通常登録時刻は記録するが、NULL・上書きを防げず、取引日と並べて確認できない。 |
| 帳簿間の相互関連性 | 満たさない | 利用者が編集できない共通IDが両帳簿に掲載されていない。 |
| 基本検索 | 一部 | 総勘定元帳の日付・金額検索と結果出力、未記録値の抽出がない。 |
| 当時の帳簿の再現 | 満たさない | 科目改称前の表示情報を保持していない。 |
| システム関係書類 | 未確認 | 使用版に対応する4種類の備付けと表示・書面出力は未確認。 |

この報告の「確認」はファイルの静的照合を指す。SQL・ブラウザー操作・帳票生成・試験1〜4は今回未実施。実DBの権限、NULL件数、取得上限、出力時間、印刷結果は未確認。既存の試験・適用記録は出典を明記した。要件定義第2節の「一部」は実装済みの部分と不足がある行、「満たさない」は採用案の中心機能が欠ける行、「未確認」は運用の実態を判定できない行。

判定の定義は維持し、9行とも要件定義の採用案の中心機能があるかを先に確認してから、不足と未確認事項を整理した。今回の見直しで、26行の訂正・削除履歴と28行の帳簿間の相互関連性を「一部」から「満たさない」に変更した。詳しい理由は第4節に記載した。

## 1. 仕訳の書換えと履歴

`journal_entry_logs.before_data` に入るのは、ヘッダーの `OLD` とその時点で同じ仕訳IDを持つ明細の全行。履歴トリガーはヘッダーの行単位の `BEFORE UPDATE OR DELETE` で、明細から連鎖したヘッダー更新は `pg_trigger_depth() > 1` で除外する。表の件数は、DBが保存を確定した場合の対象仕訳1件あたり。制約違反などで書込みが失敗すれば、同一トランザクションの履歴も確定しない。 [schema.sql 1804–1836、3291、3354行](../supabase/schema.sql#L1804)・[連鎖更新の変更SQL 11–44行](../supabase/manual-migrations/20261101000000_suppress_chained_update_logs.sql#L11)・[ADR-0012 16–34行](../docs/40-decisions/ADR-0012-journal-change-history.md#L16)

| 経路 | 呼び出すRPC・SQL | 履歴が残るか | 根拠のファイルと行 |
| --- | --- | --- | --- |
| 仕訳画面の新規入力（単純・複合）、単純仕訳の複製 | 下部入力欄から `create_journal_entry`。<br>ヘッダーをINSERTし、`insert_journal_lines` で明細をINSERT | **0件**。<br>元仕訳の変更はなく、明細INSERTからの親UPDATEも除外 | [InlineJournalForm.tsx 298行](../components/journals/InlineJournalForm.tsx#L298)<br>[journals/page.tsx 252–266行](../app/journals/page.tsx#L252)<br>[journal-save.ts 74–94行](../lib/journal-save.ts#L74)<br>[schema.sql 772–800行](../supabase/schema.sql#L772) |
| 仕訳画面の上部フォーム（複合仕訳の複製と、コンポーネントに残る編集分岐） | 複製の保存は `create_journal_entry`。<br>編集分岐の `update_journal_entry` は `editTarget` が必要 | 複製は **0件**。<br>編集分岐を呼べば **1件** の構造。<br>現行ページには `editTarget` に既存仕訳をセットする箇所がなく、通常操作の編集は下記の行内編集 | [journals/page.tsx 67–71、238–284、577–589行](../app/journals/page.tsx#L238)<br>[JournalForm.tsx 249–275、315行](../components/journals/JournalForm.tsx#L249) |
| 仕訳画面の行内編集（単純・複合。金額・科目・日付・伝票番号・複合の明細増減を含む） | `InlineEditRow` または `InlineCompoundEditRow` → 共通保存 → `update_journal_entry`。<br>版引数は省略。<br>ヘッダーUPDATE後に全明細を置換 | **1件**。<br>置換前のヘッダーと全明細。<br>個々の明細のDELETE／INSERTでは追加されない | [JournalList.tsx 380–409行](../components/journals/JournalList.tsx#L380)<br>[journals/page.tsx 400–414行](../app/journals/page.tsx#L400)<br>[use-journal-edit-save.ts 14–23行](../lib/use-journal-edit-save.ts#L14)<br>[journal-save.ts 98–112行](../lib/journal-save.ts#L98)<br>[版照合SQL 67–87行](../supabase/manual-migrations/20261130223000_journal_edit_version.sql#L67) |
| 仕訳画面の一括変更（日付・摘要） | 対象IDと会社IDでヘッダーを直接UPDATE。<br>版引数・明細更新なし | **実際にUPDATEされた行ごとに1件**。<br>値が同じでもUPDATEが走れば記録。<br>版照合SQL適用後は `updated_at` も進む | [journals/page.tsx 359–393行](../app/journals/page.tsx#L359)<br>[schema.sql 1810–1829、3291行](../supabase/schema.sql#L1810)<br>[版照合SQL 4–20行](../supabase/manual-migrations/20261130223000_journal_edit_version.sql#L4) |
| 仕訳画面の削除／一括削除 | IDまたはID集合と会社IDでヘッダーを直接DELETE。<br>FKで明細を連鎖削除 | **実際に削除された行ごとに1件**。<br>親のBEFORE DELETEは明細の連鎖削除に先行するので、削除前ヘッダーと全明細が残る | [journals/page.tsx 287–307、340–352行](../app/journals/page.tsx#L296)<br>[schema.sql 1815–1833、3291、3581行](../supabase/schema.sql#L3291) |
| 総勘定元帳からの編集（`80a816f`） | 行の `entry_id` でヘッダーと明細を取得。<br>単純のセル編集・複合の展開編集とも `update_journal_entry` に全明細と `p_expected_updated_at` を渡す | **1件**。<br>版不一致はヘッダーUPDATE前に拒否されるため **0件** | [ledger/page.tsx 1–5行](../app/ledger/page.tsx#L1)<br>[LedgerTable.tsx 101–124、159–193、272–278行](../components/ledger/LedgerTable.tsx#L101)<br>[journal-fetch.ts 35–59行](../lib/journal-fetch.ts#L35)<br>[版照合SQL 45–87行](../supabase/manual-migrations/20261130223000_journal_edit_version.sql#L45) |
| 補助元帳からの編集（`80a816f`） | 同じ元帳コンポーネントとRPC。<br>表示中の補助科目を固定する制約がある | **1件**。<br>版不一致は **0件**。<br>保存順は総勘定元帳と共通 | [subsidiary-ledger/page.tsx 1–5行](../app/subsidiary-ledger/page.tsx#L1)<br>[LedgerPage.tsx 128–132行](../components/ledger/LedgerPage.tsx#L128)<br>[ledger-edit.ts 29–56、94–119行](../lib/ledger-edit.ts#L94)<br>[LedgerTable.tsx 159–193行](../components/ledger/LedgerTable.tsx#L159) |
| CSVアップロード・中間表編集／削除 | `import_staging` の書込み | **対象外**。<br>仕訳帳に登録するのは本登録時 | [csv-upload.ts 78–91行](../lib/csv-upload.ts#L78)<br>[StagingTable.tsx 62–89行](../components/csv-import/StagingTable.tsx#L62)<br>[CSV仕様 8–17行](../docs/30-features/csv-import.md#L8) |
| CSV本登録（独自形式・弥生単純・弥生の複合振替伝票） | `import_staging_entries` が新規IDでヘッダーINSERT → 明細INSERT → 中間表を処理済みにUPDATE | **0件**。<br>既存仕訳をUPDATEしない。<br>同じCSVを再アップロードして本登録できた場合も別の新規仕訳。<br>取込後の訂正・削除は各画面の経路で **1件** | [csv-import/page.tsx 162–176行](../app/csv-import/page.tsx#L162)<br>[journal-save.ts 115–130行](../lib/journal-save.ts#L115)<br>[schema.sql 1495–1526、1682–1706行](../supabase/schema.sql#L1495)<br>[複合取込SQL 237–261行](../supabase/manual-migrations/20261129120000_import_staging_compound.sql#L237) |
| 画面を介さない保存RPC | `create_journal_entry`／`update_journal_entry`／`import_staging_entries` を直接呼ぶ | 新規・取込は **0件**、編集は **1件**。<br>通常のトップレベルのRPCからのUPDATEは履歴を記録 | [schema.sql 772–800、1682–1706、2370–2385、3943–3944、4135–4137行](../supabase/schema.sql#L2370)<br>[版照合SQL 67–92行](../supabase/manual-migrations/20261130223000_journal_edit_version.sql#L67) |
| ヘッダーへの直接INSERT／UPDATE／DELETE（アプリのテーブルAPI・SQL） | `journal_entries` へのDML。<br>アプリロールに書込み権限と全操作RLSポリシーがある。<br>期・貸借等の制約は適用される | INSERTは **0件**。<br>トップレベルのUPDATE／DELETEは **1件**。<br>明細も手で変更する場合、先に明細を変更してからヘッダーUPDATEすると、履歴に入る明細は変更済み | [schema.sql 3263–3291、3702、4363–4364行](../supabase/schema.sql#L3263)<br>[連鎖更新の変更SQL 19–37行](../supabase/manual-migrations/20261101000000_suppress_chained_update_logs.sql#L19) |
| 明細だけの直接追加・更新・削除、明細用RPCの単独呼出し | `journal_lines` へのDML、または `insert_journal_lines`。<br>明細AFTERトリガーが親の `updated_at` をUPDATE | **0件**。<br>制約を満たして保存できる変更でも、親の連鎖UPDATEは深さ2以上で除外。<br>明細用RPCにもアプリロールのEXECUTEがある | [schema.sql 38–47、1328–1351、1759–1777、3305–3326、3354、3709、4151–4153、4381–4382行](../supabase/schema.sql#L3305)<br>[ADR-0012 28–30行](../docs/40-decisions/ADR-0012-journal-change-history.md#L28) |
| その他のトリガー更新・付随する管理操作 | 現行定義で見つかった仕訳ヘッダーへの連鎖UPDATEは上記の明細トリガー。<br>履歴除外条件はトリガーの名前や更新列を検査しない。<br>会計期・科目の削除は仕訳への連鎖削除FKを持たず、期首残高手動設定は専用表 | 今後ほかのトリガーがヘッダーをUPDATEしても、深さ2以上なら **0件** と読める。<br>科目名変更で帳簿の表示は変わるが仕訳DMLはなく **0件** | [schema.sql 38–47、1810–1813、2693–2723、3565–3581行](../supabase/schema.sql#L3565)<br>[account-master.ts 60–83行](../lib/account-master.ts#L60)<br>[期首残高仕様 20–23行](../docs/30-features/opening-balances.md#L20) |

### 版管理トリガーとの干渉

- `schema.sql` は7引数の `update_journal_entry`（`p_expected_updated_at` つき）と `trg_journal_entries_touch_updated_at` を含む（2026-12-17のダンプで確認）。適用記録では試用DBに2026年11月30日付で適用済み。 [schema.sql](../supabase/schema.sql)・[版照合SQL 4–24行](../supabase/manual-migrations/20261130223000_journal_edit_version.sql#L4)・[適用手順 3行](../supabase/manual-migrations/20261130223000_journal_edit_version_apply.md#L3)・[元帳引継ぎ 14–28行](../docs/90-notes/ledger-edit-handoff.md#L14)
- 同じヘッダー行のBEFORE UPDATEでは、トリガー名順で `trg_journal_entries_touch_updated_at`（`entries`）が `trg_journal_entry_changes`（`entry`）より先に呼ばれる。版トリガーは `NEW.updated_at` を `greatest(clock_timestamp(), old.updated_at + interval '1 microsecond')` に設定して返す。別のUPDATEを発行しない。履歴側は `OLD` を読むため、先に設定した新しい版は変更前JSONに入らない。直接UPDATEで履歴関数に入る深さは1のまま。明細からの連鎖UPDATEでは版は進むが、履歴関数に入る深さは2以上のまま。**定義の照合では干渉を認めない**。 [版照合SQL 4–20行](../supabase/manual-migrations/20261130223000_journal_edit_version.sql#L4)・[schema.sql 38–47、1804–1829、3291、3354行](../supabase/schema.sql#L1804)
- 既存の版照合テストは、更新直後の `updated_at` が進むこと、`INTO STRICT` でUPDATE履歴がちょうど1件であること、旧摘要・旧版・明細2行を確認する。一括変更では版が進むことを確認する。試用DBで同テストの合格記録がある。複合仕訳の一連の訂正・削除、一括削除の全明細、明細単独DMLの実DBでの再試験は今回未確認。 [版照合テスト 24–64行](../supabase/manual-migrations/20261130223000_journal_edit_version.test.sql#L24)・[保存テスト 111–141行](../supabase/manual-migrations/20261101180000_atomic_journal_save.test.sql#L111)・[SQLテスト記録 30–33行](../docs/60-testing/sql-tests.md#L30)

## 2. 入力日時・識別子・生成元・履歴の閲覧・権限

### 入力日時

| 確認項目 | 現行の事実と根拠 |
| --- | --- |
| 入力日時の付与とNULL | `journal_entries.created_at` は `timestamptz DEFAULT now()` でNULL可。画面の新規・複製・CSV本登録のINSERTは列を省略するため、DBの既定値が付く。CSVの取引日は別列 `date`。直接INSERT／UPDATEで `created_at` を明示すれば、列としてはNULLや別時刻を受け入れる。時刻を固定する制約・トリガー・列単位の権限制限は見当たらない。既存のNULL有無・発生経路は未確認。CSV用中間表の既存行をNULLのままにした変更は `import_staging.created_at` に対するもの。 [schema.sql 793–797、1603–1617、1685–1689、2607–2619、3256–3291、4363–4364行](../supabase/schema.sql#L2607)・[複合取込SQL 9–20行](../supabase/manual-migrations/20261129120000_import_staging_compound.sql#L9) |
| 日付・番号の変更、CSV再取込 | 通常編集・元帳編集・一括変更・明細連鎖UPDATEは `created_at` を更新しない。番号を変更しても同じIDの当初の時刻を維持する。既存のNULLも補正しない。同一ステージIDでの再登録は処理済み検査で拒否。同じCSVを改めてアップロードすると新しい中間行を作り、本登録では新しい仕訳ID・採番・入力日時を付ける。既存仕訳の上書きやファイル内容での重複判定はない。仕訳帳の取得は `created_at` を並び順に使うだけで、仕訳帳・元帳・帳簿CSVに入力日時を表示しない。 [版照合SQL 73–87行](../supabase/manual-migrations/20261130223000_journal_edit_version.sql#L73)・[journals/page.tsx 375–381行](../app/journals/page.tsx#L375)・[csv-import.ts 403–434行](../lib/csv-import.ts#L403)・[schema.sql 38–45、1495–1526、1682–1706行](../supabase/schema.sql#L1495)・[journal-fetch.ts 10–31、113–120行](../lib/journal-fetch.ts#L113) |

### 識別子と生成元

| 確認項目 | 現行の事実と根拠 |
| --- | --- |
| 固定ID | `journal_entries.id` はDB生成のUUID・主キー。通常編集・番号変更で維持され、履歴の `entry_id` と元帳の `entry_id` に引き継がれる。DBの主キー定義自体にはIDの更新禁止はなく、通常の明細を持つ仕訳では明細FKがID変更を制約する。仕訳帳・両元帳の画面・印刷・PDFでは伝票番号を表示し、UUIDは内部処理に使う。仕訳帳CSVも伝票番号のみ。両元帳のCSVは未実装。元帳の編集は内部IDで該当仕訳を読むが、読取専用の相互移動やID検索は見当たらない。 [schema.sql 2607–2618、2693–2723、2927、3581行](../supabase/schema.sql#L2693)・[JournalList.tsx 434–456行](../components/journals/JournalList.tsx#L434)・[LedgerTable.tsx 101–124、232–245行](../components/ledger/LedgerTable.tsx#L232)・[JournalDocument.tsx 102–117行](../components/pdf/documents/JournalDocument.tsx#L102)・[LedgerDocument.tsx 156–169行](../components/pdf/documents/LedgerDocument.tsx#L156)・[csv-export.ts 98–121行](../lib/csv-export.ts#L98) |
| CSVの生成元 | 中間表には複合仕訳のグループID・元行番号・中間表での作成日時がある。登録先の仕訳IDやファイル単位の取込IDとの対応は保存しない。本登録で採番したIDは明細登録に使い、戻り値は件数だけ。仕訳ヘッダーに生成元の列がなく、後日の変更前JSONにも生成元が入らない。 [schema.sql 1682–1706、2574–2619行](../supabase/schema.sql#L1682)・[複合取込SQL 237–261行](../supabase/manual-migrations/20261129120000_import_staging_compound.sql#L237) |

### 履歴の閲覧

| 確認項目 | 現行の事実と根拠 |
| --- | --- |
| 履歴・削除済みの検索 | DBではログの `entry_id` に外部キーがなく、削除後も `DELETE` ログは残り、IDの索引で探せる。アプリに `journal_entry_logs` の読取り、履歴CSV、削除済みの検索導線は見当たらない。帳簿画面・CSVは現存する仕訳を読む。ログは `UPDATE`／`DELETE` の変更前JSONのみで、未訂正の新規仕訳にはログがない。漏れのない経路なら各ログと現行行または削除直前のログから各状態を組み立てられるが、明細単独更新の中間状態は失われる。`changed_at` は `now()`、ログIDはランダムUUIDで、同じトランザクション内の複数更新を確実に並べる履歴連番もない。 [schema.sql 1804–1836、2626–2634、2934–2935、3088–3095行](../supabase/schema.sql#L2626)・[テーブル仕様 375行](../docs/20-database/tables.md#L375)・[journal-fetch.ts 62–69行](../lib/journal-fetch.ts#L62)・[JournalSearch.tsx 164–170行](../components/journals/JournalSearch.tsx#L164) |

### 権限

| 確認項目 | 現行の事実と根拠 |
| --- | --- |
| 履歴へのアプリロールの権限 | アプリは公開anonキーを使う。<br>定義上、`anon`／`authenticated` の `journal_entry_logs` に **UPDATE・DELETEの付与もRLSポリシーもない**。<br>付与はSELECT・INSERT・MAINTAIN。<br>RLS有効で、SELECT・INSERTの条件はいずれも `true`。<br>トリガーによる追加は `changed_by` を指定せず既定値の `'user'` になり、操作者を識別しない。<br>直接INSERTでは `changed_by` の任意値・NULLや、列制約内で任意の `before_data` を指定できるため、追加されたログの出所は保証されない。<br>実DBの有効権限と実際の行は未確認。<br>[supabase.ts 1–6行](../lib/supabase.ts#L1)<br>[schema.sql 1821–1829、2626–2634、3744、3765、3809、4372–4374行](../supabase/schema.sql#L3744)<br>[RLSと権限 44–55行](../docs/20-database/security-rls.md#L44) |
| 管理用ロールの `TRUNCATE` | `journal_entry_logs` のACLでは `service_role` に `TRUNCATE` が明示されている。履歴表の全行を消去できる権限で、RLSの対象外。<br>現行アプリは公開anonキーを使い、`service_role` を通常のアプリ操作に使わない。要件定義の「通常の利用権限では履歴を書き換えられない」を運用するうえで、管理用ロールの分離と利用範囲は第6節の論点2。実DBの有効権限は未確認。<br>[schema.sql 4372–4374行](../supabase/schema.sql#L4372)<br>[supabase.ts 1–6行](../lib/supabase.ts#L1)<br>[連鎖更新の変更SQL 47–48行](../supabase/manual-migrations/20261101000000_suppress_chained_update_logs.sql#L47)<br>[要件定義 26行](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L26) |
| `MAINTAIN` の範囲 | `anon`／`authenticated`／`service_role` に付与されている。PostgreSQL 17で追加された保守権限で、表の `VACUUM`、`ANALYZE`、`REINDEX`、`CLUSTER`、`LOCK TABLE` などを許す。履歴行の内容を書き換える `UPDATE` や、行を削除する `DELETE`・`TRUNCATE` の権限は含まない。<br>操作の範囲は PostgreSQL 17 公式マニュアル「5.8. Privileges」の `MAINTAIN` 項とリリースノートの「Privileges」を参照。<br>[schema.sql 4372–4374行](../supabase/schema.sql#L4372)<br>[RLSと権限 47–55行](../docs/20-database/security-rls.md#L47) |

要件定義の参考例は「現行の `journal_entry_logs.before_data`（変更**前**のヘッダー＋全明細）と情報量は同等」とする。記録済みの1時点について、実装の `'entry', row_to_json(OLD)` と `'lines', COALESCE(lines_snapshot, '[]')` はこの記述に沿う。第2節の「登録時から各変更前後と削除直前の全明細を自動保存」と照合すると、発生時点の網羅性、生成元、削除後に閲覧・出力できることは現行では不足する。 [要件定義 26、85–91行](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L85)・[schema.sql 1809–1834、3291行](../supabase/schema.sql#L1809)

## 3. 検索と年度全件出力

### 第3節の検索項目

対象は仕訳帳の取引年月日・取引金額、総勘定元帳の記載年月日・取引金額。要件定義では、ダウンロードに応じる場合に省けるのは日付・金額の範囲指定と任意の2項目以上の組合せで、単独条件と結果出力は残る。売上帳・仕入帳・売掛金元帳・買掛金元帳などを兼ねる場合の取引先名は、相手勘定科目・補助科目とは区別する。兼用関係は未決で、ここでは両帳簿の標準機能を判定した。 [要件定義 35–51行](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L35)

| 条件 | 仕訳帳 | 総勘定元帳 |
| --- | --- | --- |
| 日付単独・範囲 | あり。年度内の取引日に開始・終了（両端込み、片端のみも可）。同一日を両端に指定すれば1日を指定できる | なし。会計期と科目を選ぶ。明細に記載年月日を表示するが抽出条件はない |
| 金額単独・範囲 | あり。借方・貸方を問わず明細金額に上下限（両端込み、片端のみも可）。同額を両端に指定すれば完全一致。複合仕訳は、少なくとも1明細が合う仕訳を全明細付きで表示・出力する。仕訳単位の貸借合計での一致は実装されていない | なし。金額の表示・残高計算はある |
| 日付＋金額など2項目以上 | あり。日付・摘要のヘッダー条件と金額・科目の明細条件をANDで適用。金額と科目は同じ明細が両方を満たす必要がある | なし。日付・金額のいずれも抽出できない |
| すべて空欄（条件なし） | 対象期の条件なし取得。空欄の初期値とクリアを用意 | 科目未選択は明細を表示しない。科目を選ぶと当該科目の対象期の明細を取得 |
| 未記録の値を抽出・金額0との区別 | 空欄は条件省略。NULL／空文字を対象にする指定はない。文字列の `'0'` は数値0に変換して上下限に使う。明細金額はDBで `NOT NULL` かつ正の値に制約され、0の上下限一致は保存済み仕訳明細には該当しない。検索での0件と、0金額の登録拒否を分けて試験する | 空欄を値として探す指定も、金額0を指定する検索もない |
| 取引先名（兼用時） | 摘要の部分一致と科目選択はある。独立した取引先項目・検索は見当たらない | 科目・補助科目の選択と相手勘定科目表示はある。独立した取引先項目・検索は見当たらない |

根拠は [JournalSearch.tsx 17–33、77–170行](../components/journals/JournalSearch.tsx#L77)・[journal-fetch.ts 62–120行](../lib/journal-fetch.ts#L62)・[journals/page.tsx 188–212行](../app/journals/page.tsx#L188)・[LedgerPage.tsx 58–63、98–133行](../components/ledger/LedgerPage.tsx#L98)・[ledger PDF API 11–37行](../app/api/pdf/ledger/route.ts#L11)・[schema.sql 2607–2652行](../supabase/schema.sql#L2607)。

### 表示・印刷・CSVの取得範囲

| 帳簿・媒体 | 現行の取得・出力 | 上限、欠落や照合時の注意 |
| --- | --- | --- |
| 仕訳帳の画面 | 対象会社・期のヘッダーと埋め込み明細を取得し、通常12表示行の窓で移動する。<br>大きな1仕訳は窓を超えてもまとめて表示 | DB取得のページングがない。<br>検索なしでもヘッダーのAPI上限を超える年は全件取得を保証できない。<br>金額・科目検索は会社内の明細を先に1回取得してIDを集め、後からヘッダーで年度・日付を絞るため、別年度の候補も明細側の上限を使う。<br>候補IDを1つの `in` にまとめるのでURL長にも依存する。<br>埋め込み明細の件数照合は元帳の編集時にはあるが、この一覧にはない。<br>[journal-fetch.ts 35–59、62–120行](../lib/journal-fetch.ts#L62)<br>[JournalList.tsx 45、92–96、529–538行](../components/journals/JournalList.tsx#L529)<br>[journal-paging.ts 67–88行](../lib/journal-paging.ts#L67)<br>[report-pagination.ts 7–8行](../lib/report-pagination.ts#L7) |
| 仕訳帳のブラウザー印刷 | ボタンは `window.print()`。<br>画面の表示中の窓を印刷 | 年度全件・検索全件を一度に出力しない。<br>要件定義の「年度全体と抽出結果を表示・印刷」に対し、実装仕様には「画面の表示範囲にある明細をブラウザーで印刷する」とある。<br>[要件定義 24行](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L24)<br>[仕訳帳仕様 52–58行](../docs/30-features/journals.md#L52)<br>[PrintButton.tsx 6–17行](../components/print/PrintButton.tsx#L6)<br>[JournalList.tsx 92–94、380行](../components/journals/JournalList.tsx#L380) |
| 仕訳帳のPDF | 日付・金額・摘要・科目をURLに渡してサーバーで再取得。<br>借方・貸方を同じ行に並べ、その表示行は `wrap={false}` | 明細の事前検索もヘッダーもページングなし。<br>複合仕訳の複数行全体を一括で改ページ禁止にする構造ではない。<br>金額範囲は抽出に使うが条件欄に印字しない。<br>補足はPDFに出ない。<br>改ページ・見読性は実物未確認。<br>[journals/page.tsx 512–524行](../app/journals/page.tsx#L512)<br>[journal PDF API 11–47行](../app/api/pdf/journal/route.ts#L11)<br>[reports/journal.ts 127–185行](../lib/reports/journal.ts#L127)<br>[JournalDocument.tsx 66–77、102–152行](../components/pdf/documents/JournalDocument.tsx#L102) |
| 仕訳帳のCSV | 画面に取得済みの配列を全件出力する。<br>表示窓の12行制限は継承しない | DB取得上限や絞り込みの欠落を継承する。<br>新規登録は検索にかかわらず一覧に追加し、一括変更は表示配列を直接変更するため、再検索前は画面とCSVに条件外の仕訳が残り得る。<br>PDFは再取得するのでこの状態を共有しない。<br>CSVは税区分を出さない。<br>[journals/page.tsx 220–230、375–393行](../app/journals/page.tsx#L220)<br>[JournalSearch.tsx 164–170行](../components/journals/JournalSearch.tsx#L164)<br>[csv-export.ts 83–128行](../lib/csv-export.ts#L83) |
| 総勘定元帳（補助元帳も同系統）の画面・印刷・PDF | 1年度・1科目ずつ（総勘定元帳は選択した親と配下の補助科目）取得し、全取得行を画面と印刷に渡す。<br>PDFも同じ科目の帳票関数で再取得。<br>明細は日付・仕訳ID・明細番号・明細IDで安定順に1,000件ずつ取得 | 実装に総明細件数の固定上限はない。<br>1,001件の模擬テストあり。<br>実DBの1回上限が1,000未満なら短いページを末尾とみなす実装で打ち切られる。<br>科目マスター取得はページングなし。<br>全科目を1回で出力する機能はない。<br>試用DBの上限、年度の件数・貸借合計・科目別増減、印刷・PDFの一致は未確認。<br>画面には補助・税区分等の列があり、PDFの表示列と同一ではない。<br>[reports/ledger.ts 49–79、106–151行](../lib/reports/ledger.ts#L106)<br>[reports/subsidiary-ledger.ts 87–96行](../lib/reports/subsidiary-ledger.ts#L87)<br>[report-pagination.ts 22–35行](../lib/report-pagination.ts#L22)<br>[元帳ページングテスト 43–69行](../__tests__/ledger-report-pagination.test.ts#L43)<br>[LedgerTable.tsx 232–245行](../components/ledger/LedgerTable.tsx#L232)<br>[LedgerDocument.tsx 156–169行](../components/pdf/documents/LedgerDocument.tsx#L156) |
| 総勘定元帳・補助元帳のCSV | CSVボタン・エクスポーターとも見当たらない | 年度全件・抽出結果ともCSV照合不可。<br>[LedgerPage.tsx 98–133行](../components/ledger/LedgerPage.tsx#L98)<br>[元帳仕様 29–33行](../docs/30-features/ledger.md#L29) |

CSV取込は画面で取り込んだ仕訳数・中間行数、本登録の仕訳数を通知する。弥生形式の未対応識別フラグは行番号つきの警告としてスキップし、構文・変換エラーがあれば中間表に追加しない。本登録では複合仕訳のグループ明細数・貸借等を検査し、不整合を例外にする。入力CSVから登録仕訳IDまでを結ぶ明細別結果や、取込前後の貸借合計を突き合わせる永続的な照合結果はない。2026年11月29日の既存記録は少量の架空CSVで件数・連番・貸借を確認している。1,000件超の画面確認は既存記録でも未実施。 [csv-upload.ts 8–15、78–91行](../lib/csv-upload.ts#L78)・[csv-import-yayoi.ts 231–271行](../lib/csv-import-yayoi.ts#L231)・[csv-import/page.tsx 162–176行](../app/csv-import/page.tsx#L162)・[schema.sql 1584–1600、1677–1706行](../supabase/schema.sql#L1677)・[画面確認記録 60–71行](../docs/60-testing/manual-verification.md#L60)

## 4. 要件定義の第2節の行別判定

| 要件定義の行 | 判定 | 根拠 |
| --- | --- | --- |
| [23行　帳簿の法定記載事項を保存する](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L23) | **一部** | 日付・摘要・貸借の科目と金額を保存し、元帳の記載日には取引日を使う。<br>貸借一致の遅延制約と残高計算がある。<br>仕訳帳の全件取得に制約があり、元帳の通常行は相手が複数なら代表科目と「ほか」を表示する。<br>借貸全行を確認できる導線は編集可の条件に依存し、実入力日の併記もない。<br>両帳簿の科目別残高の実データ照合は未確認。<br>[schema.sql 2607–2652、2693–2723、3263、3305行](../supabase/schema.sql#L2693)<br>[reports/ledger.ts 106–141行](../lib/reports/ledger.ts#L106)<br>[元帳仕様 18–27行](../docs/30-features/ledger.md#L18) |
| [24行　読める帳簿を速やかに出す](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L24) | **一部** | 両帳簿に画面・ブラウザー印刷・PDFがある。<br>仕訳帳の印刷は表示窓のみ、PDFには取得上限が残る。<br>総勘定元帳は日付・金額の抽出印刷がない。<br>法定保存場所からの所要時間と複数ページの見読性は未確認。<br>[仕訳帳仕様 52–58行](../docs/30-features/journals.md#L52)<br>[元帳仕様 29–33行](../docs/30-features/ledger.md#L29)<br>[reports/journal.ts 127–185行](../lib/reports/journal.ts#L127) |
| [25行　ダウンロードの求めに応じる](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L25) | **一部** | 仕訳帳CSVは取得済み配列を出す。<br>総勘定元帳CSVがなく、仕訳帳も上限を超える年度の全件と両帳簿・媒体間の照合を担保できない。<br>[JournalSearch.tsx 164–170行](../components/journals/JournalSearch.tsx#L164)<br>[journal-fetch.ts 91–120行](../lib/journal-fetch.ts#L91)<br>[LedgerPage.tsx 98–133行](../components/ledger/LedgerPage.tsx#L98) |
| [26行　訂正・削除の事実と内容を確認できる](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L26) | **満たさない** | 登録から削除までの履歴を揃えて利用者が確認・出力する中心機能が欠けるため、「満たさない」に変更した。<br>通常の編集・削除の変更前全体は同時確定。<br>新規・CSV本登録、明細のみの変更には履歴がなく、直後版の保存・履歴表示・履歴CSVもない。<br>アプリロールのUPDATE・DELETEは不可の定義だがINSERTは可。<br>本報告第1・2節参照。<br>[ADR-0012 16–30行](../docs/40-decisions/ADR-0012-journal-change-history.md#L16)<br>[schema.sql 2626–2634、4372–4374行](../supabase/schema.sql#L2626) |
| [27行　通常の処理期間経過後に追加された事実を確認できる](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L27) | **実装済み・試用DBで確認済み（一部未確認）** | 登録時の当初の取引日・入力日時と会社の設定で判定し、期限後検索の一覧・印刷・PDF・CSVに固定IDと根拠を表示する。判定不能は理由別に集計する。削除後は仕訳履歴で確認する。 [設計](../docs/40-decisions/ADR-0022-late-journal-entry-search.md)・[受入手順](late-entry-phase3-browser-check.md) |
| [28行　関連する帳簿の記録を相互に特定できる](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L28) | **満たさない** | 両帳簿で提示する共通番号が編集可能で、採用案の中心機能である不変の共通IDを掲載していないため、「満たさない」に変更した。<br>両帳簿に共通の伝票番号が出て、元帳の編集は内部UUIDで元仕訳を特定する。<br>要件定義の採用案である不変IDの掲載はない。<br>要件定義27行では利用者が変えられる伝票番号を唯一の証跡にしないとしている。<br>固有IDによる参照画面や双方向の移動も見当たらない。<br>外部帳簿・集計入力を兼用する運用は未確認。<br>[JournalList.tsx 448–456行](../components/journals/JournalList.tsx#L448)<br>[LedgerTable.tsx 101–124、232–245行](../components/ledger/LedgerTable.tsx#L101)<br>[csv-export.ts 98–121行](../lib/csv-export.ts#L98)<br>[要件定義 27–28行](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L27) |
| [29行　帳簿に応じた基本検索ができる](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L29) | **一部** | 仕訳帳は日付と明細金額それぞれの条件・組合せに対応しPDFにも引き継ぐ。<br>取得上限、未記録値抽出、総勘定元帳の日付・金額単独検索と結果出力が不足。<br>速さは未確認。<br>本報告第3節参照。<br>[journal-fetch.ts 62–120行](../lib/journal-fetch.ts#L62)<br>[journal PDF API 11–47行](../app/api/pdf/journal/route.ts#L11)<br>[LedgerPage.tsx 98–133行](../components/ledger/LedgerPage.tsx#L98) |
| [30行　保存期間中、当時の帳簿を再現できる](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L30) | **満たさない** | 科目名は現行マスターから取得。<br>改称は同じ科目行のUPDATEで、仕訳ログには科目IDが入るが当時の科目名の版を持たない。<br>バックアップ・復元手順と既存のDB復元記録はあるが、改称前を含む当時の画面・帳簿の再現は未確認。<br>[account-master.ts 60–83行](../lib/account-master.ts#L60)<br>[schema.sql 1815–1828、2693–2723行](../supabase/schema.sql#L2693)<br>[reports/journal.ts 97–106、136–149行](../lib/reports/journal.ts#L97)<br>[バックアップ・復元 26–37行](../docs/50-operations/backup-restore.md#L26) |
| [31行　システム関係書類を備え付ける](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L31) | **ひな形を整備・備付けは未確認** | システム概要書、開発書類の対応表、操作説明書、事務手続書のひな形を整備した。<br>実際の使用版・保存場所、そこでの備付けと表示・書面出力は未確認。試験5は未実施。<br>既存の復元確認は別のPostgreSQL 17への復元と照合まで。新規Supabaseへの復元とブラウザー上の帳票照合は未実施。<br>[書類一覧と管理表](../docs/50-operations/denshi-books/README.md)・[試験5・6](../docs/50-operations/denshi-books/acceptance.md)・[復元の確認範囲](../docs/50-operations/backup-restore.md#確認できた範囲) |

## 5. 第6節の試験1〜4と、合格に必要な変更候補

試験は**全て今回未実施**。表の規模は影響範囲から見た相対評価。小は局所変更、中は一機能と複数の出力・テスト、大は複数の書込み経路やDB移行・権限設計にまたがる変更。

試験の列ごとに、合格に必要な候補を「必須」、使い勝手を補う候補を「任意」とした。「条件付き必須」は候補欄の条件に該当するときに必要。「—」はその試験での追加対応を想定しない。

試験1で直接編集を維持する場合は、最初の2案からどちらかを選ぶ。一括変更・削除を含む通常ロールの入口と、履歴のINSERTを正規の記録処理に限る方針は両方の案で検討する。反対仕訳方式を選ぶ場合は、試験1の操作手順をその方式に合わせる。**論点1を決めてから採る案を確定**する。

伝票番号は利用者が編集できる項目とする。システムが登録時に自動採番し、利用者が編集できない固定IDを設ける。削除済みも含めた履歴の出力機能を採用する。以下はこの方針での変更候補であり、第4節の現行判定には含めない。

| 変更候補 | 影響範囲 | 規模 | [試験1 訂正・削除](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L104) | [試験2 追加入力](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L105) | [試験3 年間出力](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L106) | [試験4 検索](../docs/70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L107) |
| --- | --- | --- | --- | --- | --- | --- |
| **明細の直接変更とRPCの単独呼出しを閉じる**<br>通常ロールの明細直接書込み・明細用RPCを制限する。<br>直接の一括変更・削除も含め、仕訳の書込みをどの入口に集約するか決める。 | 明細・ヘッダーのACL/RLS、保存RPC、日記帳の一括操作、両元帳の版照合、CSV本登録。 | **大** | 必須（択一） | — | — | — |
| **明細の直接変更も一操作として記録する**<br>直接変更を許し、操作前のヘッダーと全明細をまとめて1件に記録する。<br>保存RPCや一括処理との重複記録を防ぐ。 | 履歴表・トリガー、変更の単位と順番、同時更新、貸借の遅延制約、保存RPCと直接DML。 | **大** | 必須（択一） | — | — | — |
| **履歴のINSERTを正規の記録処理に限る**<br>通常ロールの履歴表への直接INSERTを制限し、正規の処理で履歴が仕訳と同時に確定するようにする。 | 履歴表のACL/RLS、記録用トリガー・RPC、通常ロールでの保存と巻戻しの確認。 | **中** | 必須 | — | — | — |
| **登録から削除までの版を保存する**<br>新規・CSV本登録・訂正・削除の各版を全明細付きで確定し、仕訳ごとの順番を保持する。 | 履歴表・記録処理、日記帳の一括操作、両元帳、CSV、既存ログの扱い。<br>貸借の遅延制約と仕訳・履歴の同時確定を検証する。 | **大** | 必須 | — | — | — |
| **編集不可の自動採番IDを採用する**<br>仕訳登録時にシステムが付ける固定IDを、利用者が編集できる伝票番号とは別に持つ。<br>同じIDを両帳簿・履歴の画面と出力で使う。<br>既存UUIDを使うか、別の番号を設けるかは論点5。 | 仕訳の登録と既存データ、両帳簿・履歴・PDF・CSV、伝票番号変更と削除後の特定。 | **中** | 必須 | 必須 | 必須 | — |
| **削除済みも探せる履歴画面とCSVを設ける**<br>固定IDから削除済みを含む同じ仕訳の全版を変更順に確認・出力する。<br>入力日時と生成元も表示する。 | 会社・期を限定する読取りAPI、履歴画面、履歴CSV、操作手順。 | **中** | 必須 | 必須 | — | — |
| **履歴の検索入口を増やす**<br>旧・新の日付や伝票番号からも同じ仕訳の全版を開けるようにする。 | 履歴検索、画面、操作手順。 | **小** | 任意 | 任意 | — | — |
| **入力日時を固定して取引日と並べる**<br>新規の `created_at` はDBで付与し固定する。<br>既存NULL・由来不明行の表現を決めてからNOT NULL化の可否を決める。 | 仕訳ヘッダー、直接書込み制限、既存データ、仕訳帳・履歴・CSV、日付境界。 | **中** | — | 必須 | — | — |
| **処理サイクル終了後の入力を抽出する**<br>取引日と入力日時の比較に加え、処理サイクルを超えた入力を一覧で探せるようにする。 | 処理サイクルの指定、仕訳帳・履歴の抽出。 | **中** | — | 任意 | — | — |
| **取込元と本登録結果を照合する**<br>取込バッチと元CSV行から新規仕訳IDをたどれるようにする。<br>成功・スキップ・拒否、登録件数と貸借合計を出す。<br>再取込時の扱いは論点4の決定に従う。 | 中間表、本登録RPC、取込結果、仕訳・履歴の生成元、照合CSV。 | **大** | 必須 | 任意 | 必須 | — |
| **全件取得と出力条件を揃える**<br>仕訳帳のヘッダーと明細を全件取得し、検索・一覧・年度全件印刷・PDF・CSVで取得結果と条件を揃える。<br>年度・会社で先に絞り、長いID集合をURLに展開しない方式を採る。<br>元帳のページ件数と終了判定も実環境の上限で検証する。 | 仕訳取得、検索、ブラウザー印刷、PDF、CSV、元帳・科目マスターのページ取得、年次照合。 | **大** | — | — | 必須 | 必須 |
| **総勘定元帳のCSVを出す**<br>科目別の取引を出力し、繰越行を合計に含めるかも出力で明示する。 | 総勘定元帳、CSV、画面・紙面との照合。 | **中** | — | — | 必須 | — |
| **元帳から借貸全行を開く**<br>共通固定IDでの照合に加え、元帳の行から読取専用の全明細をたどれるようにする。 | 仕訳帳・元帳の読取り導線。 | **中** | — | — | 任意 | — |
| **改称前の科目を含めて再現する**<br>科目の履歴または当時の表示情報を保存する。<br>当時の科目名の再現は第6節の試験5で必須。 | 科目マスター、帳簿・履歴の表示、既存データの移行と復元。 | **大** | — | — | 任意 | — |
| **日付・金額の単独検索と空欄検索に対応する**<br>総勘定元帳に日付・金額の単独条件を追加し、画面・印刷・PDFで条件を共通化する。<br>条件なし・空欄を探す・値0を区別し、仕訳帳も同様にする。 | 両帳簿の検索・取得と出力、元帳の抽出時残高、年度末・複合仕訳の検索粒度。 | **中** | — | — | — | 必須 |
| **範囲指定と組合せを揃える**<br>ダウンロードで緩和を受ける方針を採る場合は任意。<br>採らない場合は両帳簿に日付・金額の範囲指定と組合せを用意する。<br>既存の仕訳帳の条件を踏まえ、実装範囲は論点6で確定する。 | 両帳簿の検索UIと取得・出力条件。 | **中** | — | — | — | 条件付き必須 |
| **取引先名・空欄で検索する**<br>取引先帳簿を兼用するときは、取引先名を独立項目にし、入力・CSV取込・名称と空欄の検索・出力に対応する。 | 仕訳・取込・履歴・帳簿のデータモデル、取引先名の一致方法。 | **大** | — | — | — | 条件付き必須 |
| **架空データで照合する**<br>版の数と全明細、当初日時、ID、入力・出力の仕訳件数と明細数・貸借・科目別増減を照合する。 | 明細増減・再訂正・一括操作・巻戻し、3月の追加入力、番号変更、同じCSVの再取込、同日同額、改称、取得上限超、年度末、空欄、0の検索と登録拒否、印刷の目視と所要時間。 | **中** | 必須 | 必須 | 必須 | 必須 |

## 6. 利用者が決める論点

1. **履歴の記録方式**。直接編集を維持して最初から全版を保存するか、反対仕訳方式を採るか。直接編集を維持する場合は、明細単独変更を禁止するか、その経路も一操作として記録するか。履歴に操作者識別が必要な運用か。
2. **管理用ロールの権限**。通常利用から `service_role` の `TRUNCATE` をどう分離・管理するかと、行の更新・削除を許さない保守権限 `MAINTAIN` を通常ロールに残す必要があるかを決める。 [schema.sql 4372–4374行](../supabase/schema.sql#L4372)・[RLSと権限 47–55行](../docs/20-database/security-rls.md#L47)
3. 通常の入力サイクルと締め時点、入力日を表示するタイムゾーン、日時の根拠がない既存データの扱い。現行の `created_at` や過去のログから確定できない情報をどう表示するか。
4. CSV再取込を別仕訳として許すか、重複警告・再取込防止・訂正扱いのどれを採るか。取込元のファイル・行・バッチの何を保持するか。
5. 伝票番号は編集可能とし、利用者が編集できない自動採番IDを採用する。DBが生成する既存UUIDを利用者に掲載するか、別の表示用番号を自動採番するかを決める。履歴出力を採用したうえで、履歴を取引日・変更日・旧番号でどう探すか、編集不可の期でも元の全明細を閲覧する導線をどこに置くかを決める。
6. 年度全件CSVを提出できる運用を採るか。範囲・組合せをどこまで実装するか。複合仕訳の金額検索を明細額・仕訳合計のどちらで判定するか。元帳の抽出残高に条件外の過去明細を反映するか。
7. 取引先名を要する帳簿を自作帳簿で兼ねるか、外部帳簿との共通番号で対応づけるか。兼ねる場合はどの名称と空欄の一致を必要とするか。
8. 改称前の科目をどう保持し、どの年度・アプリ版・マスターを一緒に保存するか。年度全件の書面の出力単位、取引行と繰越行の合計の定義、照合と出力時間の受入基準を決める。

## 7. 変更確認

初回調査の開始時は `## main...origin/main` のみで、報告書の新規作成後は `?? handover/denshi-gap-report.md` が加わった。今回の軽微な修正の前後にも `git status --short --branch --untracked-files=all` を確認し、同じブランチ行と未追跡の報告書1件のみだった。追跡済み・ステージ済みの差分はなく、コード・SQL・`docs/` は変更していない。DBへは接続しておらず、変更していない。
