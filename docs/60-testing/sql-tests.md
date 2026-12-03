---
status: 現行
verified: 2026-12-04 @ 40fe5f6
code: [supabase/schema.sql, supabase/manual-migrations, .github/workflows/test.yml]
related: [README.md, manual-verification.md, ../20-database/migrations.md, ../20-database/triggers-constraints.md, ../50-operations/db-change-procedure.md]
---

# SQLテスト

`supabase/manual-migrations/` には通常の `.test.sql` が10本、ローカル専用の `.test_local.sql` が1本あります。通常のテストは、仕訳保存と版照合、貸借一致、補足、伝票番号、会社の範囲、アーカイブ、期首残高、年度確定、複合仕訳のCSV本登録を確認します。CIでは実行せず、対象の変更を適用した検証DBで手動実行します。 [変更とテストSQLの一覧](../20-database/migrations.md)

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

- 2026-12-04に利用者が試用DBへ仕訳履歴の読み取りRPC2本を適用し、読み取りテストの最後の意図的な例外 `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)` を確認した。フェーズBでは独立した検証DBを用意しないと決めた。2接続の同時実行は未実施。 [フェーズBの適用・検証記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)

- 2026-12-03に利用者がSupabase試用DB（PostgreSQL 17.6）のSQL Editorで仕訳履歴の段階2を適用し、実効権限（対象表16行・関数3行）が期待どおりであることと、段階2専用テスト、仕訳保存88項目（88/88）、伝票番号45項目、年度確定169項目がいずれも `TEST RESULT: ALL PASSED` であることを確認した。独立した検証DBがないため、テストは試用DBで実行し、各テストは最後の意図的な例外でデータを取り消した。4,104件の仕訳すべてに `BASELINE` が1件ずつ追加され、余分な `BASELINE` は0件だった。実際の変更SQLをまたぐ `BASELINE` の検証（段階1の検証DBが必要）、残りの既存SQLテスト、2接続での競合と実コミット時の遅延検査は未実施。 [段階2の適用・テスト手順](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md)
- 2026-12-03に利用者がSupabase試用DBのSQL Editorで、仕訳履歴の段階1と既存の版照合の2本を実行し、いずれも `TEST RESULT: ALL PASSED` を確認しました。適用前の `created_at` のNULLは0件で、適用後の新履歴表・記録関数・一括RPCの実効権限は想定どおりでした。独立した検証DBでの再実行、残りの既存SQLテスト、2接続によるロック競合・コミット時の遅延制約は未実施です。 [適用・検証記録](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)

- 2026-11-30に隔離したローカルのPostgreSQL 17.12で、仕訳の版照合テストと既存の仕訳保存88項目、貸借一致18項目、伝票番号45項目、年度確定165項目が成功しました。2接続で一括変更との競合を確認し、先行した変更が保持されました。ロールバックで旧RPCのシグネチャに戻ることも確認しました。PostgREST 16.6では、版を省略した現行アプリと同じ引数と、版が一致する引数でHTTP 204になり、古い版では `P0001 / ENTRY_MODIFIED` が返りました。 [版照合の検証手順](../../supabase/manual-migrations/20261130223000_journal_edit_version_apply.md#3-適用後の確認)
- 2026-11-30に試用DBへ仕訳の版照合を適用し、検証SQLで `TEST RESULT: ALL PASSED` を確認しました。ブラウザーで確認した操作は日記帳の編集・保存と一括変更です。元帳の編集UIはローカルの模擬APIで確認しています。試用DBでのPostgREST経由の個別確認と独立した接続での同時実行確認は未実施です。 [適用履歴](../20-database/migrations.md#変更sqlの順序と本番適用履歴) [元帳の画面確認](manual-verification.md#元帳の仕訳編集)
- 伝票番号の通常テストは本番適用時に45項目が通過しました。本番での同時実行テスト T1〜T5 は、確認できた検証記録では未実施です。 [本番適用履歴](../20-database/migrations.md#変更sqlの順序と本番適用履歴)・[採番の検証手順](../../supabase/manual-migrations/20261110170000_auto_reference_number_apply.md)
- ローカルのPostgreSQL 17.12では、既存7本の380項目が年度確定の適用前後で通過。年度確定の通常テスト165項目とローカル専用4項目、同時実行の17シナリオとC10、変異テスト5種も確認しました。負荷試験のC6はPostgreSQL 16でのみ実施しました。 [SQL検証報告](../../supabase/manual-migrations/step3-sql-report.md)
- 2026-11-15の本番適用では、年度確定の165項目に加え、更新版の期首残高66項目、会社対応、アーカイブのテストが通過しました。本番の複数接続の検証は未実施と記録されています。 [本番適用履歴](../20-database/migrations.md#変更sqlの順序と本番適用履歴)
- 2026-11-29の試用環境のSQL Editorでは、複合仕訳のCSV本登録35項目、仕訳保存88項目、貸借一致18項目、伝票番号45項目、会社の範囲136項目、年度確定165項目がすべて `ALL PASSED`。削除と本登録の同時実行テストは未実施です。 [複合仕訳のテストSQL](../../supabase/manual-migrations/20261129120000_import_staging_compound.test.sql) [DB適用結果](../20-database/migrations.md#変更sqlの順序と本番適用履歴) [同時実行の手順](../../supabase/manual-migrations/20261129120000_import_staging_compound_concurrency.md)
