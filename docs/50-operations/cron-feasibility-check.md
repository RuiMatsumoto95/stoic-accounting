---
status: 提案
verified: 2026-12-06 @ 77f5daa
code: []
related: [README.md, ../40-decisions/ADR-0021-csv-import-background-registration.md]
---

# 大量CSV取込のCron事前確認（ADR-0021 段階0の残り）

[ADR-0021](../40-decisions/ADR-0021-csv-import-background-registration.md) の段階0のうち、ローカルのWindowsで確認できなかった項目の手順。**どの確認も、試用DBの定義・データを変更しない。** 結果はADRの「段階0の結果」に追記する。

## A. 試用環境（Supabase）での確認

1. Supabaseのダッシュボードで、Integrations → Cron（または Database → Extensions の `pg_cron`）を開き、**有効にできる状態か**を確認する。有効化はしない。無料枠で制限が表示される場合は、その文言を控える。
2. SQL Editorで次の1文を **1回実行する**。期待結果：`pg_cron` の行が0件（未有効）または1件（有効）。どちらでも、結果を控える。

   ```sql
   select name, default_version, installed_version from pg_available_extensions where name = 'pg_cron';
   ```

3. 次の1文を **1回実行する**。期待結果：`postgres` ロールの `rolsuper` が `f`、`rolconfig` に時間制限が含まれるかどうか。値を控える。

   ```sql
   select rolname, rolsuper, rolcanlogin, rolconfig from pg_roles
   where rolname in ('postgres', 'anon', 'authenticated', 'authenticator', 'service_role') order by rolname;
   ```

4. 次の1文を **1回実行する**。期待結果：現在の接続（SQL Editor）の `statement_timeout`。値を控える。

   ```sql
   show statement_timeout;
   ```

## B. Linux環境（デスクトップPC）でのpg_cronの確認

PostgreSQL 17とpg_cronを入れた**隔離したローカルDB**を使う（試用DBに接続しない）。`shared_preload_libraries = 'pg_cron'` と `cron.database_name` を設定する。ローカルのスキーマは `supabase/schema.sql` を復元し、`anon`・`authenticated`・`service_role`・`authenticator` のロールを先に作る。架空データだけを使う。

確認項目（結果はADRに追記する）:

1. 専用ロール（`LOGIN`、`statement_timeout` を長く設定）で、ジョブを**そのロール自身で登録**できるか。`postgres` に相当するスーパーユーザーでない通常のロールで、別のロールを指定したジョブを登録できるか。
2. ジョブの実行時に、実行ロールと `show statement_timeout` の実効値を記録できるか。ロール別の設定が `cron` の接続に効くか。
3. 途中でコミットするプロシージャ（権限指定・`SET` 句なし）を `cron.schedule` から呼べるか。
4. 本登録の最中にプロセスを異常終了させたとき、受付行が `RUNNING` で残り、セッション単位のアドバイザリロックが解放され、回収処理が「失敗」にできるか。
5. 10秒間隔で、前回のジョブが実行中のときに次のジョブが重複して動かないか。
6. `cron.job_run_details` の増え方と、7日より古い記録を削除するジョブ。
7. 5,000・10,000・20,000仕訳で、本登録・最終照合・同じ期の手入力の待ち時間を測る（計測用の架空データの生成SQLは、段階0のローカル計測と同じ条件）。
