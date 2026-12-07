# CSV本登録の受付と定期実行の適用手順

ADR-0021の段階2のDB側。試用DBには未適用。適用前に [DB変更手順](../../docs/50-operations/db-change-procedure.md) に従ってバックアップを取る。対象は段階1の分割送信が適用されたDB。

## 初回適用

1. `postgres` の接続でこの1文を **1回ずつ実行する**。期待結果は `chunk_rpc = true`、`sync_rpc = true`、`jobs_absent = true`、`has_cron = true`。`has_cron = false` の場合は、隔離検証DBなら専用ロールの直接 `CALL` を使える。試用環境への適用では先にCronを確認する。

   ```sql
   select to_regprocedure('public.commit_csv_import_upload(uuid,uuid,uuid,text,uuid)') is not null as chunk_rpc,
          to_regprocedure('public.import_staging_entries(uuid,uuid,uuid,uuid[],uuid)') is not null as sync_rpc,
          to_regclass('public.csv_import_jobs') is null as jobs_absent,
          exists (select from pg_extension where extname = 'pg_cron') as has_cron;
   ```

2. [初回変更SQL](20261207170000_csv_import_background.sql) の **ファイル全体を1回で実行する**。期待結果は変更全体のコミット。専用ロールの接続時タイムアウトを5分に設定し、Cronがある環境では `SET ROLE` で10秒間隔のワーカーを登録する。ログの削除は日次、送信中データの削除は毎時に `postgres` で登録する。未完了送信は受付有効化後に最終更新から7日を過ぎたものを1回100件まで削除し、処理中の送信はスキップする。

3. 受付と旧画面の互換性をこの1文で **1回ずつ確認する**。期待結果は `enabled = false`、`direct_edit = true`、`direct_settings_access = false`、`direct_job_access = false`。

   ```sql
   select public.read_csv_import_background_enabled() as enabled,
          has_column_privilege('anon', 'public.import_staging', 'raw_debit_amount', 'UPDATE') as direct_edit,
          has_table_privilege('anon', 'public.csv_import_background_settings', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN') as direct_settings_access,
          has_table_privilege('anon', 'public.csv_import_jobs', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN') as direct_job_access;
   ```

4. [検証SQL](20261207170000_csv_import_background.test.sql) の **単一のDOブロック全体を1回で実行する**。期待結果は `TEST RESULT: ALL PASSED (CSV import background registration)`。架空データや検証用トリガーは最後の例外で取り消す。適用環境での実際のCronの成功・時間切れ・接続終了後の回収は、受付無効のまま [ADRのa〜c](../../docs/40-decisions/ADR-0021-csv-import-background-registration.md#登録したcallの確認手順) で確認する。検証専用バッチの投入には所有者で `csv_import_enqueue_internal` の第8引数に `false` を渡す。

## 新画面への切り替えと2回目の適用

1. 中間行の編集RPCを使う画面へ切り替える。新画面の編集を確認した後、受付が無効で、検証用受付も残っていない状態で [2回目の変更SQL](20261207170000_csv_import_background_cutover.sql) の **ファイル全体を1回で実行する**。期待結果はコミット。直接の中間行更新権限を取り消し、旧画面の互換期間中に確認済みだったデータを見直せるよう未確定バッチの版を進める。旧画面を開いたままのタブは再読込が必要。

2. この1文を **1回ずつ実行する**。期待結果は両ロールとも `direct_edit = false`、`edit_rpc = true`、`enabled = false`。`enabled` は環境ごとに管理し、上記の実ジョブ確認と画面の切り替えが完了した後だけ有効にする。今回のDB変更SQLでは受付を有効にしない。

   ```sql
   select role_name,
          has_column_privilege(role_name::name, 'public.import_staging', 'raw_debit_amount', 'UPDATE') as direct_edit,
          has_function_privilege(role_name::name, 'public.edit_csv_import_staging_row(uuid,uuid,uuid,jsonb)', 'EXECUTE') as edit_rpc,
          public.read_csv_import_background_enabled() as enabled
   from unnest(array['anon', 'authenticated']) as roles(role_name);
   ```

3. 有効化するときはこの1文を **1回実行する**。期待結果は `true` が1行。アプリでは設定の再取得と受付・照会を確認する。本登録が時間切れで失敗した場合に分割を案内するため、対象環境の専用ロールの実効 `lc_messages` と診断を手順bで確認する。現行実装は `C` と確認済みの時間切れ診断の完全一致を判別に使用する。

   ```sql
   update public.csv_import_background_settings set csv_import_background_enabled = true
   where singleton returning csv_import_background_enabled;
   ```

## ロールバック

1. 受付を閉じるときはこの1文を **1回実行する**。期待結果は `false` が1行。`QUEUED` の取消または完了、`RUNNING` の終了を待つ。照会結果を保存する必要があれば先にバックアップする。

   ```sql
   update public.csv_import_background_settings set csv_import_background_enabled = false
   where singleton returning csv_import_background_enabled;
   ```

2. [ロールバックSQL](20261207170000_csv_import_background_rollback.sql) の **ファイル全体を1回で実行する**。期待結果はコミット。段階2のジョブと受付履歴を取り除き、元の同期RPC・中間行の編集権限に戻す。すでに確定した仕訳・照合結果は保持する。

## ローカル再現

段階1の `supabase/schema.sql` を隔離DBに復元し、初回変更SQL、切り替えSQL、ロールバックSQL、再適用を順に確認する。現行定義向けの既存テストと段階2の検証SQLを、初回適用後と切り替え後に実行する。旧定義専用のテストは [既存SQLテストの記録](../../docs/60-testing/sql-tests.md#adr-0021-段階1ダンプでの回帰検証2026-12-07) を参照。

2接続の検証は、段階2の切り替え後の定義を持つ、空の隔離DB `csv_import_stage2_verify` で実行する。`--port` は隔離DBのループバックポートに置き換える。スクリプトは専用ロールの新規接続を使い、DBに架空データと待ち合わせ用トリガーを残すため、終了後は隔離DBごと破棄する。

```text
python supabase/manual-migrations/20261207170000_csv_import_background_concurrency.test_local.py --port 55432
```

期待結果は `TEST RESULT: ALL PASSED (CSV import concurrency and worker CALL)`。対象環境に `pg_cron` がある場合の適用検証は [ADRのa〜c](../../docs/40-decisions/ADR-0021-csv-import-background-registration.md#登録したcallの確認手順) に従う。
