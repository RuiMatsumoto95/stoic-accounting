# CSV本登録の受付と定期実行の適用手順

ADR-0021の段階2のDB側。2026-12-08に試用DBへ初回適用・切替を行い、実ジョブの確認後に受付を有効にした。 [適用と確認の結果](../../docs/40-decisions/ADR-0021-csv-import-background-registration.md#試用dbへの適用と実ジョブの確認2026-12-08) `supabase/schema.sql` は同日に適用後の定義ダンプへ更新した。適用前に [DB変更手順](../../docs/50-operations/db-change-procedure.md) に従ってバックアップを取る。対象は段階1の分割送信が適用されたDB。

## 初回適用

1. `postgres` の接続でこの1文を **1回ずつ実行する**。期待結果は `chunk_rpc`、`sync_rpc`、`jobs_absent`、`has_cron`、`can_grant_cron_usage` がすべて `true`。登録・解除関数は、それぞれ `can_grant_*` または `*_public_execute` の少なくとも一方が `true` であることを確認する。

   ```sql
   with cron_objects as (
     select to_regnamespace('cron') as schema_oid,
            to_regprocedure('cron.schedule(text,text,text)') as schedule_oid,
            to_regprocedure('cron.unschedule(text)') as unschedule_oid
   )
   select to_regprocedure('public.commit_csv_import_upload(uuid,uuid,uuid,text,uuid)') is not null as chunk_rpc,
          to_regprocedure('public.import_staging_entries(uuid,uuid,uuid,uuid[],uuid)') is not null as sync_rpc,
          to_regclass('public.csv_import_jobs') is null as jobs_absent,
          exists (select from pg_extension where extname = 'pg_cron') as has_cron,
          has_schema_privilege(current_user, schema_oid, 'USAGE WITH GRANT OPTION') as can_grant_cron_usage,
          has_function_privilege(current_user, schedule_oid, 'EXECUTE WITH GRANT OPTION') as can_grant_schedule,
          has_function_privilege(current_user, unschedule_oid, 'EXECUTE WITH GRANT OPTION') as can_grant_unschedule,
          exists (
            select from pg_proc p cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
            where p.oid = schedule_oid and a.grantee = 0 and a.privilege_type = 'EXECUTE'
          ) as schedule_public_execute,
          exists (
            select from pg_proc p cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
            where p.oid = unschedule_oid and a.grantee = 0 and a.privilege_type = 'EXECUTE'
          ) as unschedule_public_execute
   from cron_objects;
   ```

   関数の権限を付与できない場合も、`PUBLIC` の実行権限があれば、段階0で確認したとおり専用ロールにスキーマの `USAGE` だけを一時付与し、`SET ROLE` で登録・解除できる。関数の権限を付与できず、該当する `PUBLIC` の権限もない場合や、スキーマの使用権を付与できない場合は、適用前に権限を確認する。Cronがない隔離検証DBでは専用ロールの直接 `CALL` で検証できる。試用環境への適用では先にCronを確認する。 [段階0での確認](../../docs/40-decisions/ADR-0021-csv-import-background-registration.md#試用環境supabaseでcronを有効にしての確認結果2026-12-06) · [SupabaseのCron権限](https://supabase.com/kb/troubleshooting/revoking-privileges-on-storage-pg_cron-vault-and-extension-objects-has-no-effect)

2. [初回変更SQL](20261207170000_csv_import_background.sql) の **ファイル全体を1回で実行する**。期待結果は変更全体のコミット。専用ロールの接続時タイムアウトを5分に設定し、Cronがある環境では `SET ROLE` で10秒間隔のワーカーを登録する。登録に直接の `EXECUTE` 付与が必要だった場合は取り消し、スキーマの `USAGE` も取り消す。専用ロールには登録・解除を行う権限を残さない。ログの削除は日次、送信中データの削除は毎時に `postgres` で登録する。未完了送信は受付有効化後に最終更新から7日を過ぎたものを1回100件まで削除し、処理中の送信はスキップする。

3. 受付と旧画面の互換性をこの1文で **1回ずつ確認する**。期待結果は `enabled = false`、`direct_edit = true`、`direct_settings_access = false`、`direct_job_access = false`。

   ```sql
   select public.read_csv_import_background_enabled() as enabled,
          has_column_privilege('anon', 'public.import_staging', 'raw_debit_amount', 'UPDATE') as direct_edit,
          has_table_privilege('anon', 'public.csv_import_background_settings', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN') as direct_settings_access,
          has_table_privilege('anon', 'public.csv_import_jobs', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN') as direct_job_access;
   ```

4. [検証SQL](20261207170000_csv_import_background.test.sql) の **単一のDOブロック全体を1回で実行する**。期待結果は `TEST RESULT: ALL PASSED (CSV import background registration)`。架空データや検証用トリガーは最後の例外で取り消す。適用環境での実際のCronの成功・時間切れ・接続終了後の回収は、受付無効のまま [ADRのa〜c](../../docs/40-decisions/ADR-0021-csv-import-background-registration.md#登録したcallの確認手順) で確認する。検証専用バッチの投入には所有者で `csv_import_enqueue_internal` の第8引数に `false` を渡す。

## 新画面への切り替えと2回目の適用

新画面は初回適用の完了を前提とする。初回適用で追加した編集RPCは、受付を無効にした状態でも必要。旧画面は2回目の適用まで直接更新を使うため、初回適用 → 新画面で編集を確認 → 2回目の適用 → 環境の動作確認後に受付を有効化、の順で進める。

1. 中間行の編集RPCを使う画面へ切り替える。新画面の編集を確認した後、受付が無効で、検証用受付も残っていない状態で [2回目の変更SQL](20261207170000_csv_import_background_cutover.sql) の **ファイル全体を1回で実行する**。期待結果はコミット。直接の中間行更新権限を取り消し、旧画面の互換期間中に確認済みだったデータを見直せるよう未確定バッチの版を進める。旧画面を開いたままのタブは再読込が必要。

2. この1文を **1回ずつ実行する**。期待結果は両ロールとも `direct_edit = false`、`edit_rpc = true`、`enabled = false`。`enabled` は環境ごとに管理し、上記の実ジョブ確認と画面の切り替えが完了した後だけ有効にする。今回のDB変更SQLでは受付を有効にしない。

   ```sql
   select role_name,
          has_column_privilege(role_name::name, 'public.import_staging', 'raw_debit_amount', 'UPDATE') as direct_edit,
          has_function_privilege(role_name::name, 'public.edit_csv_import_staging_row(uuid,uuid,uuid,jsonb)', 'EXECUTE') as edit_rpc,
          public.read_csv_import_background_enabled() as enabled
   from unnest(array['anon', 'authenticated']) as roles(role_name);
   ```

3. 有効化するときはこの1文を **1回実行する**。期待結果は `true` が1行。アプリでは設定の再取得と受付・照会を確認する。手順bでは、専用ロールの時間切れの `MESSAGE_TEXT` が `canceling statement due to statement timeout` と完全一致し、`CSV_IMPORT_WORKER_TIMEOUT` が記録されることを確認する。その他の `57014` は `CSV_IMPORT_WORKER_QUERY_CANCELLED` を記録する。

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

2. [ロールバックSQL](20261207170000_csv_import_background_rollback.sql) の **ファイル全体を1回で実行する**。期待結果はコミット。一時的な使用権と、必要なら `cron.unschedule(text)` の実行権を専用ロールに付与し、`SET ROLE` でワーカーを解除する。両方の付与を取り消し、`postgres` で残りの2ジョブを解除する。受付履歴を取り除き、元の同期RPC・中間行の編集権限に戻す。すでに確定した仕訳・照合結果は保持する。

3. Cronがある環境ではこの1文を **1回ずつ実行する**。期待結果は `remaining_jobs = 0`。

   ```sql
   select count(*) as remaining_jobs from cron.job
   where (username = 'csv_import_worker' and jobname = 'csv-import-worker')
      or (username = current_user and jobname in ('csv-import-worker-log-cleanup', 'csv-import-upload-cleanup'));
   ```

## ローカル再現

段階1の `supabase/schema.sql` を隔離DBに復元し、初回変更SQL、切り替えSQL、ロールバックSQL、再適用を順に確認する。現行定義向けの既存テストと段階2の検証SQLを、初回適用後と切り替え後に実行する。旧定義専用のテストは [既存SQLテストの記録](../../docs/60-testing/sql-tests.md#adr-0021-段階1ダンプでの回帰検証2026-12-07) を参照。

2接続の検証は、段階2の切り替え後の定義を持つ、空の隔離DB `csv_import_stage2_verify` で実行する。`--port` は隔離DBのループバックポートに置き換える。スクリプトは専用ロールの新規接続を使い、DBに架空データと待ち合わせ用トリガーを残すため、終了後は隔離DBごと破棄する。

```text
python supabase/manual-migrations/20261207170000_csv_import_background_concurrency.test_local.py --port 55432
```

期待結果は `TEST RESULT: ALL PASSED (CSV import concurrency and worker CALL)`。対象環境に `pg_cron` がある場合の適用検証は [ADRのa〜c](../../docs/40-decisions/ADR-0021-csv-import-background-registration.md#登録したcallの確認手順) に従う。
