# 仕訳履歴の段階2の適用手順

2026-12-03に試用DBへ適用済み。対象の仕訳の書き込みを専用RPCに限り、現存する全仕訳に `BASELINE` を次の版として追加する。段階2がコミットした時点から、通常の書き込み経路を使った履歴の完全性を扱う。旧ログは従来形式の変更前ログとして残る。 [ADR-0018](../../docs/40-decisions/ADR-0018-journal-entry-versions.md)

## 適用・検証記録（2026-12-03）

- 利用者がSupabase SQL Editorで変更SQLを手動適用した。適用前の実行ロールは `postgres`、PostgreSQLは17.6で、段階1の前提（記録関数と旧ログのINSERTポリシー）が `true` であることを確認した。
- 適用後の実効権限は、対象表16行の `write_or_maintenance` がすべて `false`。`anon`・`authenticated` は仕訳・明細・旧ログを読め、新履歴表は全ロールで読めない。関数3行は、補助関数が全ロールで実行不可、公開RPCと `period_assert_open` は `anon`・`authenticated` のみ実行可で、期待どおりだった。
- 次のSQLテストを試用DBで実行し、いずれも最後の意図的な例外で `TEST RESULT: ALL PASSED` を確認した。段階2のテスト、仕訳保存（88/88）、伝票番号（45項目）、年度確定（169項目）。独立した検証DBがないため、第2節の手順2は検証DBでなく試用DBで実行した。
- `BASELINE` は仕訳4,104件のすべてに1件ずつ追加され、余分な `BASELINE` は0件だった。
- 利用者が、日記帳の一括変更・単票削除・一括削除、元帳の編集と競合通知、CSV本登録、日記帳・元帳・帳票の読み取りを画面で確認し、問題はなかった。
- 未実施：第3節の実際の変更SQLをまたぐ `BASELINE` 検証、第5節の5-1（切り替え時の競合と二重実行）、残りの既存SQLテスト、適用後の定義ダンプの再取得と `schema.sql` の突合、ロールバックと再適用。
- 第5節の5-2（通常ロールでの実コミットと貸借の失敗）は、2026-12-12に試用DBで確認した（[結果](#試用dbでの実施結果2026-12-12)）。

## 1. 前提とロック

- 全利用者が段階1のアプリへ切り替わっていることを確認する。旧アプリを開いたままの画面からは、切り替え後に直接の一括変更・削除が拒否されるため、画面を再読み込みする。
- SQLとテストの内容を確認してから、利用者が試用DBへ手動適用する。適用先でバックアップを取り、利用・定期処理を止められる時間に実行する。 [バックアップと復元](../../docs/50-operations/backup-restore.md)
- 適用トランザクションの先頭で `journal_entries` → `journal_lines` → `journal_entry_logs` を `ACCESS EXCLUSIVE` でロックする。ポリシーの置き換えも同じロックを要するので、この間に行う。コミットまでは通常の `SELECT` も待機する。ロックの取得が `lock_timeout = '3s'` を超えると全体が失敗し、権限と履歴の変更は確定しない。3秒はロックの待ち時間で、全件の版記録にかかる時間とは別。 [ロック取得順序](../../docs/20-database/triggers-constraints.md#段階2適用時のテーブルロック)・[PostgreSQLのロック](https://www.postgresql.org/docs/17/explicit-locking.html)
- 利用者による確認では試用DBは PostgreSQL 17.6。書き込みRPCは `postgres` の権限で動く。17系の遅延トリガーは実行時のロールで動くため、アプリロールからの仕訳・明細の `SELECT` と読み取りポリシーを維持する。適用後の実コミットでの検証は、2026-12-12に試用DBで行った（[5-2の結果](#試用dbでの実施結果2026-12-12)）。 [PostgreSQLの18系への変更](https://www.postgresql.org/message-id/E1tb0y4-0037sb-1e@gemulon.postgresql.org)
- `insert_journal_lines`、`validate_journal_lines`、`lock_period_for_numbering`、`next_reference_number`、`check_reference_number` は専用RPCの内部でのみ使う。`period_assert_open` は期首残高のトリガーも呼ぶので維持する。`REFERENCES` は参照する外部キーの作成、`TRIGGER` はトリガーの作成に必要な権限であり、通常の仕訳操作は既設の制約とトリガーを使う。対象4表から両権限を取り消す。 [PostgreSQLの権限](https://www.postgresql.org/docs/17/ddl-priv.html)

### 1-1. PostgreSQLの版

次の1文を1回ずつ実行する。期待結果はPostgreSQLの版が1行で、確認時の試用DBは17.6。

```sql
select version();
```

### 1-2. 段階1の前提

次の1文を1回ずつ実行する。期待結果は `postgres`、`true`、`true` が1行。

```sql
select current_user,
       to_regprocedure('public.record_journal_entry_version(uuid,text)') is not null as stage1_ready,
       exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'journal_entry_logs'
               and policyname = 'allow_insert_journal_entry_logs') as stage1_policy_present;
```

## 2. 適用と確認

1. [変更SQL](20261203170000_close_journal_write_paths.sql) のブロック全体を1回で実行する。期待結果はエラーなし。ACL・RLS・版の追加をまとめて確定する。対象表・内部関数の実効権限に `PUBLIC`、ロール継承、列単位の付与による余分な権限が残る場合は例外で取り消す。
2. 下の権限確認を実行する。隔離した検証DBで [段階2のテストSQL](20261203170000_close_journal_write_paths.test.sql) の単一 `DO` ブロック全体を1回で実行する。期待結果は最後の意図的な例外 `TEST RESULT: ALL PASSED (仕訳の履歴 段階2)`。両アプリロールで拒否・保存経路・貸借の遅延検査を確認する。
3. 日記帳の一括変更・単票削除・一括削除、元帳編集と競合通知、CSV本登録、日記帳・両元帳・帳票の読み取りを確認する。

### 2-1. 対象表の実効権限

次の1文を1回ずつ実行する。期待結果は16行。`write_or_maintenance` は全行 `false`。`can_read` は `anon`・`authenticated` の仕訳・明細・旧ログで `true`、新履歴表では全行 `false`。

```sql
select r.role_name, t.table_name,
       has_table_privilege(r.role_name, t.table_name, 'SELECT') as can_read,
       has_table_privilege(r.role_name, t.table_name, 'INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
         or has_any_column_privilege(r.role_name, t.table_name, 'INSERT, UPDATE, REFERENCES') as write_or_maintenance
from unnest(array['public', 'anon', 'authenticated', 'service_role']) as r(role_name)
cross join unnest(array['public.journal_entries', 'public.journal_lines', 'public.journal_entry_logs',
                         'public.journal_entry_versions']) as t(table_name);
```

### 2-2. 関数の実効権限

次の1文を1回ずつ実行する。期待結果は3行。`helper_execute` は全行 `false`。`rpc_and_period_guard_execute` は `anon`・`authenticated` が `true`、`service_role` が `false`。

```sql
select r.role_name,
       bool_or(has_function_privilege(r.role_name, f.signature, 'EXECUTE')) filter (where f.internal) as helper_execute,
       bool_and(has_function_privilege(r.role_name, f.signature, 'EXECUTE')) filter (where not f.internal) as rpc_and_period_guard_execute
from unnest(array['anon', 'authenticated', 'service_role']) as r(role_name)
cross join (values
  ('public.insert_journal_lines(uuid,jsonb)', true), ('public.validate_journal_lines(jsonb)', true),
  ('public.lock_period_for_numbering(uuid)', true), ('public.next_reference_number(uuid)', true),
  ('public.check_reference_number(uuid,integer,uuid)', true), ('public.record_journal_entry_version(uuid,text)', true),
  ('public.create_journal_entry(uuid,date,text,integer,jsonb,text)', false),
  ('public.update_journal_entry(uuid,date,text,integer,jsonb,text,timestamptz)', false),
  ('public.import_staging_entries(uuid,uuid[])', false), ('public.bulk_update_journal_entries(uuid,uuid[],date,text)', false),
  ('public.bulk_delete_journal_entries(uuid,uuid[])', false), ('public.period_assert_open(uuid)', false)
) as f(signature, internal)
group by r.role_name;
```

## 3. 実際の変更SQLをまたぐBASELINEの検証

架空データだけを使う隔離した段階1の検証DBで実施する。段階2を含む現行 `schema.sql` から復元した環境は段階2のACLが設定済みなので、切り替えの検証には段階1の `schema.sql`（`31b9b91`）を使う。以下の準備ブロックは検証データをコミットする。

1. 段階1で、次の `DO` ブロック全体を1回で実行する。期待結果はエラーなし。旧経路で明細を書き換えた仕訳、複数版の仕訳、期首残高仕訳の全明細と直前の版数を保存する。

   ```sql
   do $fixture$
   declare
     v_company uuid;
     v_period uuid;
     v_debit uuid;
     v_credit uuid;
     v_legacy uuid;
     v_multiple uuid;
     v_opening uuid;
     v_lines jsonb;
   begin
     if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'journal_entry_logs'
                    and policyname = 'allow_insert_journal_entry_logs') then
       raise exception '段階1の検証DBを使ってください';
     end if;
     create schema journal_stage2_test;
     create table journal_stage2_test.expected (entry_id uuid primary key, prior_version bigint not null, snapshot jsonb not null);
     v_company := (public.create_company('BASELINE検証 ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT',
       '2099-01-01', '2099-12-31')->>'company_id')::uuid;
     select id into strict v_period from public.fiscal_periods where company_id = v_company;
     select id into strict v_debit from public.accounts where company_id = v_company and code = '100';
     select id into strict v_credit from public.accounts where company_id = v_company and code = '101';
     v_lines := jsonb_build_array(jsonb_build_object('side','DEBIT','account_id',v_debit,'amount','100'),
                                jsonb_build_object('side','CREDIT','account_id',v_credit,'amount','100'));
     v_legacy := (public.create_journal_entry(v_period, '2099-03-01', '旧経路', null, v_lines)->>'id')::uuid;
     v_multiple := (public.create_journal_entry(v_period, '2099-03-02', '複数版', null, v_lines)->>'id')::uuid;
     perform public.update_journal_entry(v_multiple, '2099-03-02', '複数版の訂正', null, v_lines);
     insert into public.journal_entries(period_id, date, description, is_opening_balance)
     values (v_period, '2099-01-01', '期首残高仕訳', true) returning id into v_opening;
     perform public.insert_journal_lines(v_opening, v_lines);

     set local role anon;
     update public.journal_lines set amount = 123 where entry_id = v_legacy;
     set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance immediate;
     reset role;

     insert into journal_stage2_test.expected
     select e.id,
            (select count(*) from public.journal_entry_versions v where v.entry_id = e.id),
            jsonb_build_object('entry', to_jsonb(e), 'lines',
              (select jsonb_agg(to_jsonb(l) order by l.line_number, l.id) from public.journal_lines l where l.entry_id = e.id))
     from public.journal_entries e where e.id in (v_legacy, v_multiple, v_opening);
     if (select array_agg(prior_version order by prior_version) from journal_stage2_test.expected)
          is distinct from array[0::bigint, 1::bigint, 2::bigint] then
       raise exception '適用前の版数が想定と異なります';
     end if;
   end;
   $fixture$;
   ```

2. 同じDBに [段階2の変更SQL](20261203170000_close_journal_write_paths.sql) 全体を1回で実行する。期待結果はエラーなし。
3. 次の `DO` ブロック全体を1回で実行する。期待結果は最後の意図的な例外 `TEST RESULT: ALL PASSED (実移行のBASELINE)`。3件それぞれに版が1件増え、切り替え直前のヘッダーと全明細が一致する。旧経路から変更した仕訳のRPC更新は次の版となり、例外で当該更新だけを取り消す。

   ```sql
   do $verify_baseline$
   declare
     v_test record;
     v_role_case journal_stage2_test.expected%rowtype;
     v_company uuid;
   begin
     if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'journal_entries'
                    and policyname = 'allow_select_journal_entries') then
       raise exception '実際の段階2の変更SQLを適用してください';
     end if;
     if (select count(*) from journal_stage2_test.expected) <> 3 then raise exception '検証データが不足'; end if;
     for v_test in select * from journal_stage2_test.expected loop
       if (select count(*) from public.journal_entry_versions where entry_id = v_test.entry_id) <> v_test.prior_version + 1
          or not exists (select 1 from public.journal_entry_versions where entry_id = v_test.entry_id
                         and version_no = v_test.prior_version + 1 and op = 'BASELINE' and snapshot = v_test.snapshot) then
         raise exception '実移行の BASELINE 不一致 (%)', v_test.entry_id;
       end if;
     end loop;
     select * into strict v_role_case from journal_stage2_test.expected where prior_version = 1;
     v_company := (v_role_case.snapshot->'entry'->>'company_id')::uuid;
     set local role anon;
     perform public.bulk_update_journal_entries(v_company, array[v_role_case.entry_id], null, '切り替え後');
     reset role;
     if (select count(*) from public.journal_entry_versions where entry_id = v_role_case.entry_id) <> v_role_case.prior_version + 2
        or not exists (select 1 from public.journal_entry_versions where entry_id = v_role_case.entry_id
                       and version_no = v_role_case.prior_version + 2 and op = 'BULK_UPDATE'
                       and snapshot->'lines' = v_role_case.snapshot->'lines'
                       and snapshot->'entry'->>'description' = '切り替え後'
                       and snapshot->'entry'->'created_at' = v_role_case.snapshot->'entry'->'created_at') then
       raise exception '切り替え後のRPC更新の版が不一致';
     end if;
     raise exception 'TEST RESULT: ALL PASSED (実移行のBASELINE)';
   end;
   $verify_baseline$;
   ```

## 4. 既存テストの適用範囲

各ファイルを全体で1回ずつ実行する。期待結果は各テストの `TEST RESULT: ALL PASSED`。

| ファイル | 段階2での確認 |
| --- | --- |
| [段階1専用テスト](20261203150000_journal_entry_versions.test.sql) | 段階1のみ。旧経路の直接DMLが成功する当時の契約を確認する。 |
| [仕訳保存](20261101180000_atomic_journal_save.test.sql)・[採番](20261110170000_auto_reference_number.test.sql) | 公開RPCの実行権限は維持。名称で判定した段階2では、明細・検証・採番の内部関数の `EXECUTE` は拒否を期待する。内部関数や貸借の振る舞いは `postgres` または公開RPCの既存の確認を維持。 |
| [年度確定](20261115120000_period_close.test.sql) | 段階2では通常ロールの直接DMLを `42501` で拒否し、一括変更・削除の `PERIOD_CLOSED` は公開RPCで確認する。期の付け替えのガードは `postgres` で引き続き検査する。未確定期の一括変更は公開RPCへ切り替える。 |
| [貸借](20261101180100_enforce_journal_balance.test.sql)・[版照合](20261130223000_journal_edit_version.test.sql)・[CSV](20261129120000_import_staging_compound.test.sql)・[期首残高](20261114180000_opening_balances.test.sql) | 従来の期待値で実行する。残りの既存テストは [段階1の適用手順](20261203150000_journal_entry_versions_apply.md#2-適用と確認) に沿う。 |

## 5. 独立した2接続の検証

隔離した検証DBを使い、A・Bは独立した接続で実行する。複数文のブロックは全体を1回で実行する。実施結果は適用記録に残す。

### 5-1. 切り替え時の競合と二重実行

1. 段階1の接続Aで次のブロック全体を1回で実行する。期待結果はテーブルロック取得。Aのトランザクションを開いたままにする。

   ```sql
   begin;
   lock table public.journal_entries in access share mode;
   ```

2. 接続Bで [変更SQL](20261203170000_close_journal_write_paths.sql) 全体を1回で実行する。期待結果はロック待ちのタイムアウト（`55P03`）。Bで未終了のトランザクションがあれば取り消す。手順1-2の事前確認が引き続き `true` になることを確認する。
3. 接続Aで次の1文を1回ずつ実行する。期待結果はロックの解放。

   ```sql
   rollback;
   ```

4. Bで変更SQL全体を1回で実行する。期待結果は成功。もう一度ブロック全体を1回で実行し、適用済みの例外が出て新たな `BASELINE` が増えないことを確認する。

### 5-2. 通常ロールでの実コミットと貸借の失敗

段階2の検証DBで、未確定期に単純仕訳を1件作る。`COMPANY_ID` と `ENTRY_ID` はその仕訳のUUIDへ置き換える。

1. 接続Aで次のブロック全体を1回で実行する。期待結果はコミット成功。

   ```sql
   begin;
   set local role anon;
   select public.update_journal_entry(e.id, e.date, '段階2のコミット', null,
            jsonb_agg(jsonb_build_object('side', l.side, 'account_id', l.account_id,
              'amount', l.amount::text, 'tax_code', l.tax_code) order by l.line_number, l.id), null, e.updated_at)
   from public.journal_entries e join public.journal_lines l on l.entry_id = e.id
   where e.id = 'ENTRY_ID' and e.company_id = 'COMPANY_ID' group by e.id;
   commit;
   ```

2. 接続Bで次の1文を1回ずつ実行する。期待結果は摘要「段階2のコミット」の版が1件。

   ```sql
   select count(*) from public.journal_entry_versions
   where entry_id = 'ENTRY_ID' and snapshot->'entry'->>'description' = '段階2のコミット';
   ```

3. 接続Aで次のブロック全体を1回で実行する。期待結果は最後の `COMMIT` で `P0001 / DEBIT_CREDIT_MISMATCH`。検証用の不一致を `postgres` で作り、`anon` のままコミットを試す。

   ```sql
   begin;
   set local role anon;
   select public.bulk_update_journal_entries('COMPANY_ID', array['ENTRY_ID']::uuid[], null, '取り消す版');
   reset role;
   update public.journal_lines set amount = amount + 1 where entry_id = 'ENTRY_ID' and side = 'DEBIT';
   set local role anon;
   commit;
   ```

4. 接続Bで次の1文を1回ずつ実行する。期待結果は摘要「段階2のコミット」、貸借一致 `true`、「取り消す版」0件。

   ```sql
   select e.description,
          sum(l.amount) filter (where l.side = 'DEBIT') = sum(l.amount) filter (where l.side = 'CREDIT') as balanced,
          (select count(*) from public.journal_entry_versions v
           where v.entry_id = e.id and v.snapshot->'entry'->>'description' = '取り消す版') as rolled_back_versions
   from public.journal_entries e join public.journal_lines l on l.entry_id = e.id
   where e.id = 'ENTRY_ID' group by e.id;
   ```

### 試用DBでの実施結果（2026-12-12）

利用者が試用DB（Supabase・PostgreSQL 17.6）に、psql 17.12の2接続（Session pooler・ポート5432）でつないで、5-2を実施した。2接続とも接続時のロールは `postgres` で、`read committed`。`statement_timeout` は2分で、バックエンドのプロセスIDは別だった。試験データ・片付け・psqlの変数は、同じ日に続けて行った[段階1の第3節](20261203150000_journal_entry_versions_apply.md#試用dbでの実施結果2026-12-12)と共通。5-2には、段階1の3-1・3-2を終えた単純仕訳Y（版3件）を使った。摘要は英字（`ZZ commit`・`ZZ anon rollback`）に置き換えた。

5-1は、段階1の状態から段階2へ切り替えるときの競合と二重実行の試験である。試用DBは段階2を適用済みで、この切り替えを再現できないため、実施していない。

#### 現行定義との照合

保存・一括変更のRPCはSECURITY DEFINERになり、内部は `postgres` の権限で動く。一方、貸借の遅延検査 `check_journal_entry_balance()` はSECURITY INVOKERのままである。PostgreSQL 17ではコミットした時点のロールで動くので、`set local role anon` のままコミットすると `anon` で検査される。`anon` から仕訳・明細が見えないと、検査は仕訳が削除済みと判断して通してしまう。`anon` から見えているのは、`TO anon, authenticated` の読み取りポリシー（`allow_select_journal_entries`・`allow_select_journal_lines`）があるからである。5-2で、この経路での検査と拒否を確かめた。`update_journal_entry` の冒頭にCSV取込ゲート（`csv_import_assert_write_allowed`）が加わったが、試験用の会社には取込ジョブがなく、影響はない。

#### 結果

| 手順 | 結果 |
|---|---|
| A：`begin` → `set local role anon` → `anon` で読んだ版を渡して `update_journal_entry`（摘要 `ZZ commit`）→ `commit` | コミットが確定した。Bから見たYの版は `4 UPDATE ZZ commit` が加わった4件 |
| A：`begin` → `anon` で一括変更（`ZZ anon rollback`）→ `reset role` で借方だけを1増やす → `set local role anon` | `RESET`・`UPDATE 1`・`SET`。コミット直前の `current_user` は `anon` |
| A：`commit` | `P0001: DEBIT_CREDIT_MISMATCH`（`check_journal_entry_balance()`、借方101.00／貸方100.00） |
| B：最終状態 | 摘要は `ZZ commit`、貸借一致、「ZZ anon rollback」の版は0件、版数は4のまま |

接続Aの画面の記録には、1件目のコミット（`SET`・RPCの結果・`current_user`・`COMMIT`）の部分が含まれていない。コミットが成功したことは、接続Bから見た4件目の版で確認した。

## 6. ロールバックと再適用

[ロールバックSQL](20261203170000_close_journal_write_paths_rollback.sql) のブロック全体を1回で実行する。期待結果はエラーなしで、段階1のACLとポリシーが戻る。段階2で追加済みの `BASELINE` とその後の版を保全する。ロールバック後に段階2を再適用すると、現存する全仕訳に新しい `BASELINE` を次の版として追加し、完全性の起点を新しいコミット時点に設定し直す。試用DBへの適用は2026-12-03に実施済み。ロールバックと再適用は未実施。
