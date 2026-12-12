---
status: 現行
verified: 2026-12-07 @ 152b583 # 段階2の適用前修正後にSQLと独立接続のテストを確認
code: [supabase/schema.sql, supabase/manual-migrations, .github/workflows/test.yml]
related: [README.md, manual-verification.md, ../20-database/migrations.md, ../20-database/triggers-constraints.md, ../50-operations/db-change-procedure.md]
---

# SQLテスト

`supabase/manual-migrations/` には `.test.sql` が17本、ローカル専用の `.test_local.sql` が1本あります。仕訳保存と履歴、貸借一致、補足、伝票番号、会社の範囲、アーカイブ、期首残高、年度確定、CSV取込を確認します。CIでは実行せず、対象の定義を復元した検証DBで手動実行します。 [変更とテストSQLの一覧](../20-database/migrations.md)

## 通常のテスト

1. 架空データを使える検証DBを用意し、対象テストの冒頭に記された前提を確認します。現行スキーマを使う場合は、ダンプに含まれる変更の再適用は不要です。
2. `.test.sql` のファイル全体を一度に実行します。検証に `DO` ブロックを使い、意図的な例外でテストの変更を取り消します。年度確定のテストでは `BEGIN` で開始し、記録用の表と関数も同じトランザクションで作成します。
3. 結果に `TEST RESULT: ALL PASSED` が含まれれば成功です。チェック数が出るテストは、対象の版と一致することも確認します。`FAILED` や途中のエラーが出た場合は、項目名とエラーを確認します。成功時にも例外を返す形式なので、SQLクライアントの終了コードだけでは判定できません。
4. 年度確定の `.test_local.sql` は `session_replication_role = replica` を使うローカル専用テストです。本番DBでは通常の `.test.sql` を使用します。 [年度確定のテスト](../../supabase/manual-migrations/20261115120000_period_close.test.sql)・[ローカル専用テスト](../../supabase/manual-migrations/20261115120000_period_close.test_local.sql)

### RLSの自動有効化と記録用テーブル

`rls_auto_enable()` をイベントトリガーに登録した環境では、`public` に作るテスト用の表にもRLSが有効になります。ポリシーがないと、アプリと同じ `anon` ロールでテストの結果を書き込めません。年度確定のテストでは、トランザクション内の記録専用表 `public.t_results` だけRLSを無効にし、ロールを切り替えても記録できるようにします。SQLは通常の `CREATE TABLE` で `t_results` を作成し、最後のロールバックで取り消します。業務テーブルのRLSは維持します。 [年度確定のテスト](../../supabase/manual-migrations/20261115120000_period_close.test.sql)・[RLSの自動有効化](../20-database/security-rls.md#rlsを自動で有効にする関数)

## DBの保証を確かめる

- 貸借不一致、会社の異なる参照、確定後の変更など、拒否される条件ではエラーと保存されなかったことを確認します。意図した失敗は例外処理を持つ内側のブロックで受けます。遅延制約は、通常のテスト内で `SET CONSTRAINTS … IMMEDIATE` により検査を前倒しできます。
- ロールによって可否が変わる処理は、アプリが使うロールでも試します。テストのために設けた記録用テーブルと、アプリが使う表のRLS・権限はそれぞれ確認します。
- 実際のコミット時の制約や同時実行は、独立したDB接続を使って検証します。待機が起きたこと、コミット・取り消し後の成功または拒否、最終状態まで確認します。 [貸借一致のコミット確認](../../supabase/manual-migrations/20261101180100_concurrency_test.md)・[年度確定の同時実行手順](../../supabase/manual-migrations/20261115120000_period_close_concurrency.md)
- 制約を検査するテストが実際に失敗を検出するかは、別の使い捨てDBで対象の仕組みを一時的に変え、該当テストが失敗することを確かめる方法があります。年度確定ではこの変異テストも実施されています。 [年度確定のSQL検証報告](../../supabase/manual-migrations/step3-sql-report.md)

## 記録にある検証範囲

### ADR-0021 段階2のDB検証（2026-12-07）

- 段階1の定義ダンプをループバックだけのWindows PostgreSQL 17.11に復元し、初回適用、編集権限の切替、ロールバック、再適用を確認した。旧画面の直接編集を許す初回適用後と、直接編集を取り消す切替後に、現行定義用の既存14本と段階2のSQLテスト1本がそれぞれ `ALL PASSED`。段階1の検証で分けた旧定義専用の2本は回帰対象外。 [適用と再現手順](../../supabase/manual-migrations/20261207170000_csv_import_background_apply.md) · [段階2のSQLテスト](../../supabase/manual-migrations/20261207170000_csv_import_background.test.sql)
- 独立接続で、11操作と受付の3順序、受付のロールバック、別期・別会社、同じ期の別バッチの受付、チャンク追加、取消と取得、年度確定・解除と本登録を確認した。ワーカーの直呼び出しでは、仕訳と成功の原子的な確定、実行中と遅延制約検査中の時間切れ、明示的な取消との区別、実行中の回収回避と接続断後の回収を確認した。専用ロールの接続時設定は5分で、時間切れの再現だけ2秒に短縮した。 [同時実行スクリプト](../../supabase/manual-migrations/20261207170000_csv_import_background_concurrency.test_local.py)
- このローカルDBに `pg_cron` はなく、Cron経由の実行と5分経過時の挙動は未確認。試用DBへの変更の適用とSQLテストの実行は行っていない。 [対象環境での確認手順](../40-decisions/ADR-0021-csv-import-background-registration.md#登録したcallの確認手順)
- 適用前の修正後も、初回適用・切替・ロールバック・再適用、切替前後のSQL各15本、独立接続のテストが通った。`lc_messages = 'en-US'` でも、注入した英語の時間切れ診断の完全一致、明示的な取消、似たメッセージの分類を確認した。中間行の両金額列では、画面と同じ文字列の保存、余分な小数桁・負数・非数値の拒否、金額と版の保持を確認した。旧読込RPCは固定スナップショットで `CSV_IMPORT_ISOLATION_REQUIRED` を返した。 [SQLテスト](../../supabase/manual-migrations/20261207170000_csv_import_background.test.sql) · [独立接続のテスト](../../supabase/manual-migrations/20261207170000_csv_import_background_concurrency.test_local.py)
- Cronの所有者・RLS・実行権限を模擬した隔離DBで、`postgres` に関数の付与権がない場合と、一時的に関数の実行権を付与する場合の両方を検証した。各経路で確認SQL、3ジョブの登録、専用ロールの権限の取り消し、ロールバック後のジョブと専用ロールの削除を確認した。ネイティブの拡張は端末のアプリケーション制御で読み込めず、実際のCronによる登録・解除と定期実行は未確認。 [適用手順](../../supabase/manual-migrations/20261207170000_csv_import_background_apply.md)

### ADR-0021 段階1ダンプでの回帰検証（2026-12-07）

フェーズE（2026-12-05）で公開の `import_staging_entries` は5引数になった。2引数版は切り戻し用に改名され、旧名を呼ぶテストは現行定義で失敗していた。現行対象の7本は、架空の中間行を `adopt_legacy_csv_import` でバッチに割り当ててから5引数版を呼ぶように更新した。実行ロールを確認する項目は準備を管理ロールで済ませてから、従来どおり `anon`・`authenticated` として本登録する。年度確定の検査では対象期を確定する前に有効なバッチを用意した。検査の実行単位と最後の例外による取り消しは従来どおり。

段階1の `supabase/schema.sql` を復元した隔離Windows PostgreSQL 17.11で `.test.sql` 15本を実行した。現行定義向けの13本はすべて `TEST RESULT: ALL PASSED`。試用DBでは今回のテストを実行していない。件数の集計を出さないファイルは、条件式または期待する拒否を1検査と数え、ロール・入力・ページの反復を含めた。準備と取り消しのための操作は件数に含めない。

| テスト | 結果 | 項目数 |
| --- | --- | ---: |
| [仕訳保存](../../supabase/manual-migrations/20261101180000_atomic_journal_save.test.sql) | 成功 | 88 |
| [貸借一致](../../supabase/manual-migrations/20261101180100_enforce_journal_balance.test.sql) | 成功 | 18 |
| [伝票番号](../../supabase/manual-migrations/20261110170000_auto_reference_number.test.sql) | 成功 | 45 |
| [会社の範囲](../../supabase/manual-migrations/20261112120000_company_support.test.sql) | 成功 | 136 |
| [会社アーカイブ](../../supabase/manual-migrations/20261112150000_company_archive.test.sql) | 成功 | 7 |
| [期首残高](../../supabase/manual-migrations/20261114180000_opening_balances.test.sql) | 成功 | 66 |
| [年度確定](../../supabase/manual-migrations/20261115120000_period_close.test.sql) | 成功 | 169 |
| [CSV複合仕訳](../../supabase/manual-migrations/20261129120000_import_staging_compound.test.sql) | 成功 | 35 |
| [仕訳の版照合](../../supabase/manual-migrations/20261130223000_journal_edit_version.test.sql) | 成功 | 17 |
| [仕訳履歴の書き込み経路](../../supabase/manual-migrations/20261203170000_close_journal_write_paths.test.sql) | 成功 | 67 |
| [仕訳履歴の読み取り](../../supabase/manual-migrations/20261204120000_journal_history_read.test.sql) | 成功 | 51 |
| [フェーズEのCSV照合](../../supabase/manual-migrations/20261205120000_csv_import_trace.test.sql) | 成功 | 88 |
| [CSV本登録の性能改善](../../supabase/manual-migrations/20261206150000_csv_import_rpc_performance.test.sql) | 成功 | 24 |
| [CSVの分割送信](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload.test.sql) | 成功 | 95 |

次の2本は当時の移行を検証するファイルとして保持した。

| テスト | 段階1ダンプでの結果と理由 |
| --- | --- |
| [補足追加](../../supabase/manual-migrations/20261104180000_add_entry_supplement.test.sql) | 20項目中5項目失敗。6引数の編集RPCと `SECURITY INVOKER` の定義・付与を検査する。現行の編集は版照合引数を持つ7引数で、仕訳書き込みRPCは `SECURITY DEFINER`。 |
| [仕訳履歴の初期移行](../../supabase/manual-migrations/20261203150000_journal_entry_versions.test.sql) | 件数の集計を持たず、`anon` での `journal_entries` への直接 `INSERT` が権限不足で中断。直接書き込みを許した2026-12-03の初期移行の定義を対象とし、後続の書き込み経路の移行で直接権限を廃止した。旧2引数版を呼ぶ箇所も当時の定義のまま保持する。 |

#### 現行契約で変わる検査の期待値

| 検査 | 変更と理由 |
| --- | --- |
| 仕訳保存 OK-6、伝票番号 G1、会社の範囲 I5、複合仕訳 A2・E2、仕訳履歴の書き込み経路のCSV本登録 | 仕訳件数は整数戻り値から JSON の `registered_entry_count` に変わった。比較する仕訳件数は維持した。 |
| 仕訳保存 NG-36 | 旧2引数版の「処理済み行の再送を拒否する」は、現行の確定済みバッチへの再送には適用できない。現行RPCは確定結果を返す。NG-36を残し、確定結果と仕訳件数が変わらないこと、別の未確定バッチに処理済み行を混ぜると `INVALID_STAGING_ROWS` になることを確認する。段階2の回帰基準として採用済み。 |
| 仕訳保存 NG-40〜42、NG-43〜58 | 仕訳内の順番・摘要・エラー別の説明を含む `DETAIL` から、元CSVの行番号に変わった。架空の元行番号を付け、NG-40〜42は2、NG-43〜58は1の `DETAIL` と従来の業務コードを確認した。 |
| 会社の範囲 I1・I3・I4 | 他社の期や存在しない期を指定すると、バッチに保存した期と一致しないため `CSV_IMPORT_PERIOD_MISMATCH` になる。旧版の `COMPANY_MISMATCH`・`PERIOD_NOT_FOUND` から変わった。拒否時に仕訳・処理済み行が残らない検査は維持した。 |
| 複合仕訳 A10 | 元CSVの行番号を保持しない旧中間行の `DETAIL` は `行番号不明`。親科目の異なる補助科目を拒否するコードは維持した。 |
| 複合仕訳 B1・B2・B4・B5 | 現行の `DETAIL` は元CSVの行番号22。貸借不一致、日付不一致、予定明細数の混在、明細順の欠番で従来のコードを返す検査を維持した。 |
| 複合仕訳 B3 | 中間行が不足する指定を、複合仕訳の詳細検査の前にバッチ全件照合で拒否するため、`DETAIL` は空になる。バッチには両行を用意して片方だけを渡し、`INVALID_STAGING_ROWS` を確認した。 |
| 複合仕訳 B6〜B8、B9・B10、D1 | 詳細説明を含む旧 `DETAIL` は、順に元CSVの行番号21、31、22に変わった。明細の金額・科目の異常、貸借が一致したままの明細欠損、後続仕訳の失敗による先行分の取り消しを同じ検査項目で確認した。 |

- 2026-12-04に利用者が試用DBへ仕訳履歴の読み取りRPC2本を適用し、読み取りテストの最後の意図的な例外 `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)` を確認した。フェーズBでは独立した検証DBを用意しないと決めた。2接続の同時実行は、2026-12-12に試用DBのpsql 2接続で確認しました。訂正・削除が未コミットの間も読み取りは待機せず、未コミットの版は見えず、全版の続きの取得に抜けや重複はありませんでした。検索のoffset方式のページ送りでは、途中の訂正で重複と抜けが起きます（[実施結果](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md#試用dbでの実施結果2026-12-12)）。 [フェーズBの適用・検証記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)

- 2026-12-03に利用者がSupabase試用DB（PostgreSQL 17.6）のSQL Editorで仕訳履歴の段階2を適用し、実効権限（対象表16行・関数3行）が期待どおりであることと、段階2専用テスト、仕訳保存88項目（88/88）、伝票番号45項目、年度確定169項目がいずれも `TEST RESULT: ALL PASSED` であることを確認した。独立した検証DBがないため、テストは試用DBで実行し、各テストは最後の意図的な例外でデータを取り消した。4,104件の仕訳すべてに `BASELINE` が1件ずつ追加され、余分な `BASELINE` は0件だった。実際の変更SQLをまたぐ `BASELINE` の検証（段階1の検証DBが必要）、残りの既存SQLテスト、切り替え時の競合と二重実行（5-1）は未実施。通常ロールでの実コミットと貸借の失敗（5-2）は、2026-12-12に試用DBのpsql 2接続で確認しました。`anon` でのRPCによる保存はコミットでき、`anon` のまま貸借を崩したトランザクションは、コミット時の遅延検査で `DEBIT_CREDIT_MISMATCH` により拒否され、版も残りませんでした（[実施結果](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md#試用dbでの実施結果2026-12-12)）。 [段階2の適用・テスト手順](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md)
- 2026-12-03に利用者がSupabase試用DBのSQL Editorで、仕訳履歴の段階1と既存の版照合の2本を実行し、いずれも `TEST RESULT: ALL PASSED` を確認しました。適用前の `created_at` のNULLは0件で、適用後の新履歴表・記録関数・一括RPCの実効権限は想定どおりでした。独立した検証DBでの再実行と残りの既存SQLテストは未実施です。2接続によるロック競合とコミット時の遅延制約は、2026-12-12に試用DBのpsql 2接続で確認しました。逆順の一括変更は待機したうえでデッドロックなしにコミットでき、貸借を崩したトランザクションは `DEBIT_CREDIT_MISMATCH` で拒否されて版も残りませんでした（[実施結果](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md#試用dbでの実施結果2026-12-12)）。 [適用・検証記録](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)

- 2026-11-30に隔離したローカルのPostgreSQL 17.12で、仕訳の版照合テストと既存の仕訳保存88項目、貸借一致18項目、伝票番号45項目、年度確定165項目が成功しました。2接続で一括変更との競合を確認し、先行した変更が保持されました。ロールバックで旧RPCのシグネチャに戻ることも確認しました。PostgREST 16.6では、版を省略した現行アプリと同じ引数と、版が一致する引数でHTTP 204になり、古い版では `P0001 / ENTRY_MODIFIED` が返りました。 [版照合の検証手順](../../supabase/manual-migrations/20261130223000_journal_edit_version_apply.md#3-適用後の確認)
- 2026-11-30に試用DBへ仕訳の版照合を適用し、検証SQLで `TEST RESULT: ALL PASSED` を確認しました。ブラウザーで確認した操作は日記帳の編集・保存と一括変更です。元帳の編集UIはローカルの模擬APIで確認しています。試用DBのPostgREST経由では、2026-12-12にanonキーで、版を省略した6キーと最新の版を指定した保存がHTTP 204、古い版が `P0001 / ENTRY_MODIFIED` になることを確認しました。独立した接続での同時実行は、2026-12-12に試用DBのpsql 2接続で確認しました。一括変更を未コミットのまま保つ間に古い版で保存すると、待機したうえで `ENTRY_MODIFIED` で拒否され、一括変更の内容が残りました（[実施結果](../../supabase/manual-migrations/20261130223000_journal_edit_version_apply.md#試用dbでの実施結果2026-12-12)）。 [適用履歴](../20-database/migrations.md#変更sqlの順序と本番適用履歴) [元帳の画面確認](manual-verification.md#元帳の仕訳編集)
- 伝票番号の通常テストは本番適用時に45項目が通過しました。同時実行テスト T1〜T5 は、2026-12-11に試用DBのpsql 2接続で実施し、すべて期待どおりでした。 [実施結果](../../supabase/manual-migrations/20261110170000_auto_reference_number_apply.md#試用dbでの実施結果2026-12-11) [本番適用履歴](../20-database/migrations.md#変更sqlの順序と本番適用履歴)・[採番の検証手順](../../supabase/manual-migrations/20261110170000_auto_reference_number_apply.md)
- ローカルのPostgreSQL 17.12では、既存7本の380項目が年度確定の適用前後で通過。年度確定の通常テスト165項目とローカル専用4項目、同時実行の17シナリオとC10、変異テスト5種も確認しました。負荷試験のC6はPostgreSQL 16でのみ実施しました。 [SQL検証報告](../../supabase/manual-migrations/step3-sql-report.md)
- 年度確定・解除の同時実行は、2026-12-11に試用DB（PostgreSQL 17.6）のpsql 2接続で、C1〜C5・C7〜C9の17シナリオとC10を実施し、すべて期待どおりでした。C2b〜dは、現行の編集・一括削除・一括日付変更のRPCで確認しました。C6（pgbench）は試用DBでは実施していません。 [実施結果](../../supabase/manual-migrations/20261115120000_period_close_concurrency.md#試用dbでの実施結果2026-12-11)
- 期首残高の明細の保存と科目の区分変更の同時実行は、2026-12-12に試用DB（PostgreSQL 17.6）のpsql 2接続で、両方の順序を実施しました。どちらも後の操作が待機したうえで `OPENING_BALANCE_INVALID_ACCOUNT` で拒否され、不正な明細は0件でした。同じ期への期首残高の同時保存・解除も同じ日に試用DBの2接続で実施しました。保存どうし（両方の順序）と、解除が先・保存が後のいずれも、後の操作がアドバイザリロックで待機したうえで成功し、後の操作の内容が残りました（後勝ち）。記録は途切れずにつながりました。 [区分変更の結果](../../supabase/manual-migrations/20261114180000_opening_balances_concurrency.md#試用dbでの実施結果2026-12-12)・[同じ期への同時保存の結果](../../supabase/manual-migrations/20261114180000_opening_balances_concurrency.md#同じ期への同時保存の試用dbでの実施結果2026-12-12)
- CSVの分割送信（ADR-0021 段階1）の2接続競合は、2026-12-11に試用DB（PostgreSQL 17.6）のpsql 2接続で、隔離DBと同じ7つの順序（送信確定と期の削除の両順、最後の追加と送信の破棄の両順、同じチャンクの追加、同じ送信の確定、送信確定後の開始の再試行）を実施し、すべて隔離DBと同じ結果でした。 [実施結果](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload_apply.md#試用dbでの2接続の競合確認2026-12-11)
- 2026-11-15の本番適用では、年度確定の165項目に加え、更新版の期首残高66項目、会社対応、アーカイブのテストが通過しました。本番の複数接続の検証は、適用時には未実施でした（2026-12-11に試用DBで実施。上記）。 [本番適用履歴](../20-database/migrations.md#変更sqlの順序と本番適用履歴)
- 2026-11-29の試用環境のSQL Editorでは、複合仕訳のCSV本登録35項目、仕訳保存88項目、貸借一致18項目、伝票番号45項目、会社の範囲136項目、年度確定165項目がすべて `ALL PASSED`。削除と本登録の同時実行は、2026-12-11に現行の破棄・本登録のRPCで、仕訳ごと除外と本登録の同時実行も同じ日に、試用DBの2接続により確認しました（[手順と結果](../../supabase/manual-migrations/20261129120000_import_staging_compound_concurrency.md)）。 [複合仕訳のテストSQL](../../supabase/manual-migrations/20261129120000_import_staging_compound.test.sql) [DB適用結果](../20-database/migrations.md#変更sqlの順序と本番適用履歴) [同時実行の手順](../../supabase/manual-migrations/20261129120000_import_staging_compound_concurrency.md)
