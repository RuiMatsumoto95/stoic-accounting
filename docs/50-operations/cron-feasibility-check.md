---
status: 現行
verified: 2026-12-06 @ 77f5daa
code: []
related: [README.md, ../40-decisions/ADR-0021-csv-import-background-registration.md]
---

# 大量CSV取込のCron事前確認（ADR-0021 段階0の残り）

[ADR-0021](../40-decisions/ADR-0021-csv-import-background-registration.md) の段階0のうち、ローカルのWindowsで確認できなかった項目の手順。**A・B・Dは、試用DBの定義・データを変更しない**（Dは計測の最後に全件を取り消す）。Cは、Cron拡張の有効化と、確認用のロール・ジョブの一時的な作成を含むため、利用者が実施を判断してから行う。結果はADRの「段階0の結果」に追記する。

| 区分 | 状態 |
| --- | --- |
| A. 試用環境の読み取りだけの確認 | 実施済み（2026-12-06） |
| B. Linux環境でのpg_cronの確認 | 実施済み（2026-12-06） |
| C. 試用環境でCronを有効にしての確認 | 実施済み（2026-12-06。確認用のロール・ジョブは削除済み、Cron拡張は有効のまま） |
| D. 試用DBでの5,000仕訳以上の計測 | 実施済み（2026-12-06。5,000・10,000仕訳。20,000仕訳は未実施。計測データは取り消し済み） |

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

## C. 試用環境（Supabase）でCronを有効にしての確認

Bで確かめた「`postgres` が `SET ROLE` で専用ロールに切り替えてジョブを登録する」方法が、Supabaseで使えるかを確認する。あわせて、ジョブが専用ロールで接続・認証できるか、ロールの `statement_timeout` が効くか、ジョブの中でコミットできるかを確認する。

- **確認すること**：ジョブの登録、専用ロールでの接続・認証、実行時の `session_user` と `statement_timeout`、ジョブの中でのコミット、`postgres` で別のロールを指定したときの拒否。
- **変更する範囲**：Cron拡張の有効化、確認用のロール `csv_import_cron_probe`、確認用のジョブ（10秒ごと）。表・関数は作らず、業務データには触れない。ロールとジョブは最後の手順で削除する。拡張を残すかは、結果を見て決める。
- **確認用のジョブの仕組み**：ジョブは、コミットした後に、実行ロールと時間制限を含むエラーをわざと出す。`cron.job_run_details` の `status` は `failed` になり、`return_message` に確認したい値が残る。表を作らずに値を読むための方法で、`failed` は想定どおりの結果。
- 確認用のジョブは10秒ごとに実行記録を増やすので、手順10から手順13までは、間を空けずに続けて行う。
- 2026-12-06、Bと同じLinuxの隔離DB（`postgres` は非スーパーユーザー、Supabaseと同じ付与）で、手順2〜17のSQLを `postgres` から順に実行し、期待する結果になることを確認した。pg_cronの2つの実行方式（libpqで接続し直す方式、バックグラウンドワーカー方式）の両方で、手順12の結果は同じだった。手順3は、その環境では権限がなく0行だった。Supabaseでの結果は未確認。

1. ダッシュボードで Integrations → Cron を開き、「Install integration」で有効にする。表示された画面と文言を控える。無料枠などの制限で有効にできない場合は、そこで止めて文言を控える（判断事項7へ）。

2. SQL Editorで次の1文を **1回実行する**。期待結果：`pg_cron` の行が1件。`extversion` を控える。

   ```sql
   select extname, extversion from pg_extension where extname = 'pg_cron';
   ```

3. 次の1文を **1回実行する**。期待結果：`cron.` で始まる設定の一覧。特に `cron.use_background_workers`（実行方式）、`cron.host`、`cron.database_name`、`cron.log_run` の値を控える。0行なら、`postgres` に設定を読む権限がないので、控えずに次へ進む。

   ```sql
   select name, setting from pg_settings where name like 'cron.%' order by name;
   ```

4. 次の1文を **1回実行する**。期待結果：`rolsuper` が `f`、`rolcreaterole` が `t`。`rolbypassrls` の値を控える（実行記録の削除ジョブを誰が持つかの判断に使う）。

   ```sql
   select rolname, rolsuper, rolcreaterole, rolbypassrls from pg_roles where rolname = 'postgres';
   ```

5. 次の1文を **1回実行する**。期待結果：`CREATE ROLE`（確認用のロールを作る。パスワードは設定しない）。

   ```sql
   create role csv_import_cron_probe login noinherit;
   ```

6. 次の1文を **1回実行する**。期待結果：`ALTER ROLE`（実行時に見分けやすい値として7分を設定する）。

   ```sql
   alter role csv_import_cron_probe set statement_timeout = '7min';
   ```

7. 次の1文を **1回実行する**。期待結果：`GRANT`。

   ```sql
   grant usage on schema cron to csv_import_cron_probe;
   ```

8. 次の1文を **1回実行する**。期待結果：`GRANT ROLE`（`postgres` が確認用のロールに `SET ROLE` で切り替えられるようにする）。エラーになった場合は文言を控え、手順9へ進んだうえで、手順10は行わない。

   ```sql
   grant csv_import_cron_probe to postgres with set true, inherit false;
   ```

9. 次の1文を **1回実行する**。期待結果：`must be superuser to create a job for another role` のエラー（`postgres` は別のロールを指定したジョブを作れない）。万一ジョブ番号が返った場合は、その番号と、手順13で削除が必要なことを控える。

   ```sql
   select cron.schedule_in_database('csv_import_cron_probe_other', '10 seconds', 'select 1', current_database(), 'csv_import_cron_probe');
   ```

10. 次のブロックを **ブロック全体で1回実行する**（3文をまとめて実行する。`SET ROLE` の後に登録し、元に戻す）。期待結果：最後に `cron.schedule` が返したジョブ番号（数字1つ）が表示される。`permission denied to set role` などのエラーになった場合は、文言を控え、手順14へ進む。

    ```sql
    set role csv_import_cron_probe;
    select cron.schedule('csv_import_cron_probe', '10 seconds',
      $$do $p$ begin commit; raise exception 'CRON_PROBE user=% timeout=% lock_timeout=%', session_user, current_setting('statement_timeout'), current_setting('lock_timeout'); end $p$ $$);
    reset role;
    ```

11. 次の1文を **1回実行する**。期待結果：`csv_import_cron_probe` の行が1件で、`username` が `csv_import_cron_probe`、`active` が `t`。手順9でジョブができていれば、その行も表示される。

    ```sql
    select jobid, jobname, username, database, active from cron.job where jobname like 'csv_import_cron_probe%';
    ```

12. 手順10から30秒ほど待ってから、次の1文を **1回実行する**。期待結果：2〜3行で、`status` が `failed`、`return_message` が `ERROR: CRON_PROBE user=csv_import_cron_probe timeout=7min lock_timeout=...` で始まる。`return_message` と `start_time` の間隔を控える。

    ```sql
    select d.runid, d.status, d.return_message, d.start_time from cron.job_run_details d join cron.job j on j.jobid = d.jobid where j.jobname = 'csv_import_cron_probe' order by d.runid desc limit 3;
    ```

    結果の読み方：

    | 結果 | 分かること |
    | --- | --- |
    | `CRON_PROBE user=csv_import_cron_probe timeout=7min` | 専用ロールで接続・認証でき、ロールの時間制限が効き、ジョブの中でコミットできる（期待どおり） |
    | `CRON_PROBE` で、`timeout` が7分以外 | ロール別の時間制限がジョブの接続に効いていない。値を控える |
    | `invalid transaction termination` | ジョブの中でコミットできない |
    | `password authentication failed`、`no pg_hba.conf entry` など接続のエラー | 専用ロールではジョブが接続できない。`postgres` で実行する案（時間制限2分）に切り替える |
    | 0行 | ジョブがまだ動いていない。さらに30秒待って1回だけ再実行する。それでも0行なら、拡張は有効でもジョブが動かない（判断事項7へ） |

13. 次のブロックを **ブロック全体で1回実行する**（確認用のジョブを削除する。登録したロールでないと削除できないため、切り替えて実行する）。期待結果：`unschedule` が `t`。手順10が失敗していた場合は行わない。手順9でジョブができていた場合は、同じブロックの2行目のジョブ名を `csv_import_cron_probe_other` に変えて、もう1回実行する。

    ```sql
    set role csv_import_cron_probe;
    select cron.unschedule('csv_import_cron_probe');
    reset role;
    ```

    同じブロックを2回実行すると、2回目は `could not find valid entry for job 'csv_import_cron_probe'` になる（1回目で削除済みのため）。結果が分からなくなった場合は、手順11の1文で行が0件であることと、次の1文で `last_run` が `now` より10秒以上前のまま増えないことを確かめてから、手順14へ進む。

    ```sql
    select max(start_time) as last_run, now() as now from cron.job_run_details where username = 'csv_import_cron_probe';
    ```

14. 次の1文を **1回実行する**。期待結果：`DELETE` と件数（確認用の実行記録を削除する）。手順4で `rolbypassrls` が `f` だった場合は0件になることがあり、その場合は件数を控えて次へ進む。

    ```sql
    delete from cron.job_run_details where username = 'csv_import_cron_probe';
    ```

15. 次の1文を **1回実行する**。期待結果：`REVOKE`。

    ```sql
    revoke usage on schema cron from csv_import_cron_probe;
    ```

16. 次の1文を **1回実行する**。期待結果：`DROP ROLE`。依存するものが残っているというエラーになった場合は、文言を控える。

    ```sql
    drop role csv_import_cron_probe;
    ```

17. 次の1文を **1回実行する**。期待結果：`roles` が0、`jobs` が0（確認用のロールとジョブが残っていない）。

    ```sql
    select (select count(*) from pg_roles where rolname = 'csv_import_cron_probe') as roles, (select count(*) from cron.job where jobname like 'csv_import_cron_probe%') as jobs;
    ```

18. Cron拡張を残すか、ダッシュボードで無効にするかを決める。受付の経路を実装するまで使わないので、無効にしてもよい。

控える結果：手順1の画面の文言、手順2の `extversion`、手順3の `cron.` の設定、手順4の `rolbypassrls`、手順8〜10のエラーの有無と文言、手順12の `return_message`、手順14・16の結果。これらをADRの「段階0の結果」に追記し、判断事項5・7を決める。

## D. 試用DBでの5,000仕訳以上の計測

試用DBでの本登録の時間は、1,200仕訳までしか実測がなく、5,000仕訳以上はローカルの計測からの推定（1仕訳あたり1.75 ms）にとどまる。SQL Editor（`postgres`、時間制限2分）で、5,000・10,000仕訳の本登録の時間を実測する。結果は、判断事項2（時間制限）・6（中間表の分割送信）と、処理時間の見積もりの見直しに使う。

- **方法**：単一の `DO` ブロックの中で、架空の計測用会社の作成、架空データの生成、中間表RPC（`stage_csv_import`）、本登録RPC（`import_staging_entries`）、遅延制約の検査（`SET CONSTRAINTS ALL IMMEDIATE`）、確定後の照合の読み取り（`read_csv_import_batches`・`read_csv_import_result_rows`）を順に行い、区間ごとの時間を `clock_timestamp()` で測る。最後に、時間を含むメッセージで意図的な例外を出し、**会社・期・科目・中間行・仕訳を含む全件を取り消す**。前回の試用DBの計測（E-6）と同じく、意図的な例外で取り消す方式。
- **データの条件**：Bの計測と同じ。単純仕訳8割・2明細の複合仕訳2割（中間行は仕訳数の1.2倍）、日付は2025-04-01〜2026-03-31、金額は1,000〜99,999円の整数、摘要は「架空の摘要＋番号」。実データは使わない。
- **試用DBに残るもの**：業務データは残らない。取り消してもシーケンス（中間表バッチの連番など）は進むため、番号に飛びが生じる。
- **時間制限**：SQL Editorの時間制限（2分）を超えると `canceling statement due to statement timeout` で止まり、このときも全件が取り消される。
- **他の操作への影響**：新しい計測用会社の期だけを使うので、既存の会社の手入力・取込は待たされない。計測中は試用DBの負荷が上がるので、ほかの作業をしていない時間に行う。
- **同じ期への手入力の待ち時間**：2つの接続を同時に使う必要があり、SQL Editorではできないので、ここでは測らない。Bの計測で「待ち時間は本登録の残り時間にほぼ等しい」と確認済みのため、本登録の時間から見積もる。
- 2026-12-06、Bと同じLinuxの隔離DBで、下記のブロックを `postgres`・時間制限2分で5,000・10,000・20,000仕訳について実行し、期待する結果になること、実行後に計測用会社・バッチが0件であること、時間制限を2秒にして止めた場合も0件であることを確認した。Supabaseでの結果は未確認。

1. SQL Editorで次の1文を **1回実行する**。期待結果：`2min`（`postgres` の時間制限。Aで控えた値と同じ）。違う値なら控える。

   ```sql
   show statement_timeout;
   ```

2. 次のブロックを **ブロック全体で1回実行する**（5,000仕訳）。期待結果：`ERROR: D_RESULT n=5000 staging_rows=6000 stage_ms=... import_ms=... deferred_ms=... reads_ms=... per_entry_ms=... entries=5000 result_rows=6000 committed=t (意図的な例外。全件を取り消した)` のエラーが表示される。このエラーは計測の結果で、想定どおり。メッセージ全体を控える。数十秒かかることがある。

   ```sql
   do $$
   declare
     v_n integer := 5000;  -- 計測する仕訳数
     v_company uuid; v_period uuid; v_batch uuid := gen_random_uuid();
     v_dr uuid[]; v_cr uuid[]; v_rows jsonb; v_row_count integer; v_ids uuid[];
     t0 timestamptz; t1 timestamptz; t2 timestamptz; t3 timestamptz; t4 timestamptz; t5 timestamptz;
     v_entries integer; v_result_rows integer; v_committed boolean;
   begin
     t0 := clock_timestamp();
     select (r->>'company_id')::uuid, (r->>'period_id')::uuid into v_company, v_period
       from (select public.create_company('計測用会社（架空・手順D）', 'CORPORATION', 'EXEMPT', '2025-04-01', '2026-03-31') r) x;
     select array_agg(id order by code) filter (where type in ('ASSET', 'EXPENSE')),
            array_agg(id order by code) filter (where type in ('REVENUE', 'LIABILITY'))
       into v_dr, v_cr from public.accounts where company_id = v_company and parent_id is null;
     -- 単純仕訳8割・2明細の複合仕訳2割（中間行は仕訳数の1.2倍）
     with e as (
       select i, (i % 5 = 0) as cmp, gen_random_uuid() as gid,
         to_char(date '2025-04-01' + (random() * 364)::int, 'YYYY-MM-DD') as d,
         (1000 + floor(random() * 99000))::numeric as amt,
         v_dr[1 + (i % 20)] as da, v_cr[1 + (i % 10)] as ca
       from generate_series(1, v_n) i
     ), lines as (
       select i, 1 as k, case when cmp then gid end as gid, case when cmp then 1 end as seq, case when cmp then 2 end as cnt,
         d, da, case when cmp then null else ca end as ca, amt as dam, case when cmp then null else amt end as cam, '架空の摘要' || i as descr
       from e
       union all
       select i, 2, gid, 2, 2, d, null, ca, null, amt, null from e where cmp
     ), numbered as (select *, row_number() over (order by i, k) as src from lines)
     select count(*), jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
       'source_row', src, 'entry_group_id', gid, 'group_seq', seq, 'group_line_count', cnt,
       'raw_date', d, 'predicted_account_id', da, 'counter_account_id', ca,
       'raw_debit_amount', dam, 'raw_credit_amount', cam, 'raw_description', descr)) order by src)
     into v_row_count, v_rows from numbered;
     t1 := clock_timestamp();
     perform public.stage_csv_import(v_company, v_period, v_batch, encode(sha256(convert_to(v_batch::text, 'UTF8')), 'hex'),
       v_row_count, '{}', v_rows, null);
     t2 := clock_timestamp();
     select array_agg(id order by source_row) into v_ids from public.import_staging where csv_import_batch_id = v_batch;
     t3 := clock_timestamp();
     perform public.import_staging_entries(v_company, v_period, v_batch, v_ids, null);
     t4 := clock_timestamp();
     set constraints all immediate;
     t5 := clock_timestamp();
     select committed_at is not null, registered_entry_count, result_row_count into v_committed, v_entries, v_result_rows
       from public.read_csv_import_batches(v_company, v_batch);
     select count(*) into v_result_rows from public.read_csv_import_result_rows(v_company, v_batch);
     raise exception 'D_RESULT n=% staging_rows=% stage_ms=% import_ms=% deferred_ms=% reads_ms=% per_entry_ms=% entries=% result_rows=% committed=% (意図的な例外。全件を取り消した)',
       v_n, v_row_count,
       round(extract(epoch from t2 - t1) * 1000), round(extract(epoch from t4 - t3) * 1000),
       round(extract(epoch from t5 - t4) * 1000), round(extract(epoch from clock_timestamp() - t5) * 1000),
       round(extract(epoch from t4 - t3) * 1000 / v_n, 2), v_entries, v_result_rows, v_committed;
   end
   $$;
   ```

   結果の読み方：

   | 項目 | 意味 |
   | --- | --- |
   | `stage_ms` | 中間表RPC（1回で送る場合）の時間 |
   | `import_ms` | 本登録RPCの時間（遅延制約を含まない） |
   | `deferred_ms` | 遅延制約（貸借一致など）の検査の時間 |
   | `reads_ms` | 確定後の照合の読み取り（バッチ情報と照合結果）の時間 |
   | `per_entry_ms` | 本登録RPCの1仕訳あたりの時間 |
   | `entries`・`result_rows`・`committed` | 5,000・6,000・`t` なら、本登録が全件成功している |

   `D_RESULT` 以外のエラー（例：`canceling statement due to statement timeout`、業務コード）が出た場合は、その文言を控えて止める。

3. 手順2のブロックの `v_n integer := 5000;` の行（3行目）の `5000` を `10000` に変えて、**ブロック全体で1回実行する**（10,000仕訳）。期待結果：手順2と同じ形で、`n=10000`、`staging_rows=12000`、`entries=10000`、`result_rows=12000`、`committed=t`。メッセージ全体を控える。時間切れになった場合は、それも結果として控え、手順4は行わない。

4. （任意）手順3で `import_ms` と `deferred_ms` の合計が45秒未満だった場合だけ（20,000仕訳は約2倍かかり、2分に収まる見込みのとき）、同じ箇所を `20000` に変えて、**ブロック全体で1回実行する**（20,000仕訳）。期待結果：`n=20000`、`entries=20000`、`committed=t`。時間切れになった場合は、それも結果として控える。

5. 次の1文を **1回実行する**。期待結果：`companies` が0、`batches` が0（計測用会社とバッチが残っていない）。

   ```sql
   select (select count(*) from public.companies where name = '計測用会社（架空・手順D）') as companies,
          (select count(*) from public.csv_import_batches b join public.companies c on c.id = b.company_id where c.name = '計測用会社（架空・手順D）') as batches;
   ```

控える結果：手順1の値、手順2〜4のメッセージ全体（または時間切れなどの文言）、手順5の結果。これらをADRの「段階0の結果」に追記し、処理時間の見積もりと判断事項2・6を見直す。
