-- 段階2。ファイル全体を1回で実行する。段階1とアプリ切り替えが前提。
begin isolation level read committed;
set local lock_timeout = '3s';
set local search_path = pg_catalog, pg_temp;

-- テーブルロックの順序はヘッダー → 明細 → 旧ログ。SELECTもコミットまで待機する。
lock table public.journal_entries, public.journal_lines, public.journal_entry_logs in access exclusive mode;

do $preflight$
begin
  if current_user <> 'postgres' then
    raise exception '段階2は postgres として実行してください';
  end if;

  if exists (
    select 1 from pg_policy
    where (polrelid, polname) in (
      ('public.journal_entries'::regclass, 'allow_select_journal_entries'),
      ('public.journal_lines'::regclass, 'allow_select_journal_lines')
    )
  ) then
    raise exception '段階2は適用済みか、適用前のポリシーが想定と異なります';
  end if;

  if to_regclass('public.journal_entry_versions') is null
     or to_regprocedure('public.record_journal_entry_version(uuid,text)') is null
     or (select count(*) from pg_policy where (polrelid, polname) in (
       ('public.journal_entries'::regclass, 'allow_all_journal_entries'),
       ('public.journal_lines'::regclass, 'allow_all_journal_lines'),
       ('public.journal_entry_logs'::regclass, 'allow_insert_journal_entry_logs')
     )) <> 3 then
    raise exception '段階1を適用した状態と一致しません';
  end if;

  if row_security_active('public.journal_entries'::regclass)
     or row_security_active('public.journal_lines'::regclass)
     or row_security_active('public.journal_entry_logs'::regclass)
     or row_security_active('public.journal_entry_versions'::regclass)
     or (select count(*) from pg_proc
         where proowner = 'postgres'::regrole and prosecdef
           and proconfig @> array['search_path=pg_catalog, public, pg_temp']
           and oid in (
             'public.create_journal_entry(uuid,date,text,integer,jsonb,text)'::regprocedure,
             'public.update_journal_entry(uuid,date,text,integer,jsonb,text,timestamptz)'::regprocedure,
             'public.import_staging_entries(uuid,uuid[])'::regprocedure,
             'public.bulk_update_journal_entries(uuid,uuid[],date,text)'::regprocedure,
             'public.bulk_delete_journal_entries(uuid,uuid[])'::regprocedure
           )) <> 5 then
    raise exception '書き込みRPCの所有者・実行モード・search_path・RLSが想定と異なります';
  end if;
end;
$preflight$;

revoke insert, update, delete on table public.journal_entries, public.journal_lines
from public, anon, authenticated, service_role;

drop policy allow_all_journal_entries on public.journal_entries;
drop policy allow_all_journal_lines on public.journal_lines;
create policy allow_select_journal_entries on public.journal_entries for select to anon, authenticated using (true);
create policy allow_select_journal_lines on public.journal_lines for select to anon, authenticated using (true);

revoke execute on function public.insert_journal_lines(uuid, jsonb), public.validate_journal_lines(jsonb),
  public.lock_period_for_numbering(uuid), public.next_reference_number(uuid), public.check_reference_number(uuid, integer, uuid)
from public, anon, authenticated;

revoke insert on table public.journal_entry_logs from public, anon, authenticated, service_role;
drop policy allow_insert_journal_entry_logs on public.journal_entry_logs;

revoke truncate, references, trigger, maintain on table public.journal_entries, public.journal_lines,
  public.journal_entry_logs, public.journal_entry_versions
from public, anon, authenticated, service_role;

do $baseline$
declare
  v_entry_id uuid;
begin
  for v_entry_id in select id from public.journal_entries order by id loop
    perform public.record_journal_entry_version(v_entry_id, 'BASELINE');
  end loop;
end;
$baseline$;

-- has_* で継承とPUBLICを含む実効権限を確認し、列付与も別に確認する。
do $verify$
declare
  v_role text;
  v_table regclass;
  v_function regprocedure;
begin
  if exists (
    select 1 from pg_class where oid in ('public.journal_entries'::regclass, 'public.journal_lines'::regclass,
      'public.journal_entry_logs'::regclass, 'public.journal_entry_versions'::regclass) and not relrowsecurity
  ) or exists (
    select 1 from pg_policy where polrelid in ('public.journal_entries'::regclass, 'public.journal_lines'::regclass,
      'public.journal_entry_logs'::regclass, 'public.journal_entry_versions'::regclass)
      and (polcmd <> 'r' or polrelid = 'public.journal_entry_versions'::regclass)
  ) then
    raise exception '対象表のRLSまたはポリシーが段階2の想定と異なります';
  end if;

  foreach v_role in array array['public', 'anon', 'authenticated', 'service_role'] loop
    foreach v_table in array array['public.journal_entries', 'public.journal_lines',
      'public.journal_entry_logs', 'public.journal_entry_versions']::regclass[] loop
      if has_table_privilege(v_role, v_table, 'INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
         or has_any_column_privilege(v_role, v_table, 'INSERT, UPDATE, REFERENCES')
         or (v_table = 'public.journal_entry_versions'::regclass and has_any_column_privilege(v_role, v_table, 'SELECT')) then
        raise exception '段階2で禁止する権限が残っています (% / %)', v_role, v_table;
      end if;
      if v_role in ('anon', 'authenticated') and v_table <> 'public.journal_entry_versions'::regclass
         and not has_table_privilege(v_role, v_table, 'SELECT') then
        raise exception '必要な SELECT 権限がありません (% / %)', v_role, v_table;
      end if;
    end loop;

    foreach v_function in array array[
      'public.insert_journal_lines(uuid,jsonb)', 'public.validate_journal_lines(jsonb)',
      'public.lock_period_for_numbering(uuid)', 'public.next_reference_number(uuid)',
      'public.check_reference_number(uuid,integer,uuid)', 'public.record_journal_entry_version(uuid,text)',
      'public.lock_journal_entries_for_batch(uuid,uuid[])'
    ]::regprocedure[] loop
      if has_function_privilege(v_role, v_function, 'EXECUTE') then
        raise exception '内部関数の EXECUTE が残っています (% / %)', v_role, v_function;
      end if;
    end loop;

    foreach v_function in array array[
      'public.create_journal_entry(uuid,date,text,integer,jsonb,text)',
      'public.update_journal_entry(uuid,date,text,integer,jsonb,text,timestamptz)',
      'public.import_staging_entries(uuid,uuid[])', 'public.bulk_update_journal_entries(uuid,uuid[],date,text)',
      'public.bulk_delete_journal_entries(uuid,uuid[])', 'public.period_assert_open(uuid)'
    ]::regprocedure[] loop
      if has_function_privilege(v_role, v_function, 'EXECUTE') is distinct from (v_role in ('anon', 'authenticated')) then
        raise exception '必要な関数の EXECUTE が想定と異なります (% / %)', v_role, v_function;
      end if;
    end loop;
  end loop;
end;
$verify$;

notify pgrst, 'reload schema';
commit;
