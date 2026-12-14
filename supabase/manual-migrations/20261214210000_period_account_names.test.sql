-- 段階2bの適用後、単一のDOブロック全体を1回で実行する。
-- TEST RESULT: ALL PASSED (period account names) は意図的な例外。架空のデータと変更をすべて取り消す。
do $test$
declare
  v_company uuid;
  v_other_company uuid;
  v_period uuid;
  v_parent_a uuid;
  v_parent_b uuid;
  v_credit uuid;
  v_child uuid := gen_random_uuid();
  v_entry uuid;
  v_lines jsonb;
  v_version timestamptz;
  v_display jsonb;
  v_child_display jsonb;
  v_first_line jsonb;
  v_second_line jsonb;
  v_batch uuid := gen_random_uuid();
  v_staging_ids uuid[];
  v_role text;
  v_table text;
begin
  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    foreach v_table in array array['public.period_account_name_events', 'public.period_account_names'] loop
      if has_table_privilege(v_role, v_table,
         'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_any_column_privilege(v_role, v_table, 'SELECT, INSERT, UPDATE, REFERENCES') then
        raise exception '科目スナップショットに直接操作できる権限が残っています: %, %', v_role, v_table;
      end if;
    end loop;
    if has_function_privilege(v_role, 'public.record_period_account_names()', 'EXECUTE')
      or has_function_privilege(v_role, 'public.record_journal_entry_version(uuid,text)', 'EXECUTE')
      or has_function_privilege(v_role, 'public.get_period_account_names(uuid,uuid)', 'EXECUTE')
        is distinct from (v_role in ('anon', 'authenticated')) then
      raise exception '科目名関連の関数の実行権限が想定と異なります: %', v_role;
    end if;
  end loop;
  if (select count(*) from pg_class where relrowsecurity and oid in (
      'public.period_account_name_events'::regclass, 'public.period_account_names'::regclass)) <> 2
    or exists (
      select 1 from pg_proc p
      cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
      where p.oid in ('public.record_period_account_names()'::regprocedure,
        'public.get_period_account_names(uuid,uuid)'::regprocedure)
        and a.grantee = 0 and a.privilege_type = 'EXECUTE'
    ) then
    raise exception 'RLSまたは関数のPUBLIC権限が想定と異なります';
  end if;

  v_company := (public.create_company('確定時の科目名テスト ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT',
    '2099-01-01', '2099-12-31')->>'company_id')::uuid;
  v_other_company := (public.create_company('別会社テスト ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT',
    '2099-01-01', '2099-12-31')->>'company_id')::uuid;
  select id into strict v_period from public.fiscal_periods where company_id = v_company;
  select id into strict v_parent_a from public.accounts where company_id = v_company and code = '100';
  select id into strict v_parent_b from public.accounts where company_id = v_company and code = '101';
  select id into strict v_credit from public.accounts where company_id = v_company and code = '700';
  update public.accounts set name = '親科目A' where id = v_parent_a;
  update public.accounts set name = '親科目B' where id = v_parent_b;
  insert into public.accounts (id, company_id, code, name, parent_id, type)
  values (v_child, v_company, '99001', '補助科目A', v_parent_a, 'ASSET');

  v_lines := jsonb_build_array(
    jsonb_build_object('side', 'DEBIT', 'account_id', v_child, 'amount', '123'),
    jsonb_build_object('side', 'CREDIT', 'account_id', v_credit, 'amount', '123')
  );
  set local role anon;
  v_entry := (public.create_journal_entry(v_period, '2099-01-02', '科目名確認', null, v_lines, null)->>'id')::uuid;
  select updated_at into strict v_version from public.journal_entries where id = v_entry;
  update public.accounts set name = '補助科目B', code = '99002', parent_id = v_parent_b where id = v_child;
  perform public.update_journal_entry(v_entry, '2099-01-02', '改称後の版', null, v_lines, null, v_version);
  v_display := public.get_period_account_names(v_company, v_period);
  if v_display->>'source' is distinct from 'LIVE' or v_display->>'version_no' is not null then
    raise exception '未確定期の表示元が想定と異なります';
  end if;

  begin
    perform public.get_period_account_names(v_other_company, v_period);
    raise exception '会社が異なる期の科目を取得できました';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'PERIOD_NOT_FOUND' then raise; end if;
  end;

  -- RPCを通らない確定も、既存のガードと新しいAFTERトリガーを通る。
  update public.fiscal_periods set closed_at = now() where id = v_period;
  update public.accounts set name = '補助科目C', code = '99003' where id = v_child;
  update public.accounts set name = '親科目C' where id = v_parent_b;
  v_display := public.get_period_account_names(v_company, v_period);
  select a into strict v_child_display from jsonb_array_elements(v_display->'accounts') a where a->>'id' = v_child::text;
  if v_display->>'source' is distinct from 'CLOSE' or v_display->>'version_no' is distinct from '1'
    or v_child_display->>'name' is distinct from '補助科目B'
    or v_child_display->>'code' is distinct from '99002'
    or v_child_display->>'parent_id' is distinct from v_parent_b::text
    or not exists (select 1 from jsonb_array_elements(v_display->'accounts') a
      where a->>'id' = v_parent_b::text and a->>'name' = '親科目B') then
    raise exception '確定版の名称・コード・親科目を保持できていません';
  end if;

  perform public.reopen_fiscal_period(v_period, null);
  v_display := public.get_period_account_names(v_company, v_period);
  if v_display->>'source' is distinct from 'LIVE' or v_display->>'version_no' is distinct from '2'
    or not exists (select 1 from jsonb_array_elements(v_display->'accounts') a
      where a->>'id' = v_child::text and a->>'name' = '補助科目C' and a->>'code' = '99003') then
    raise exception '解除後に現在の名称へ切り替わりません';
  end if;
  perform public.close_fiscal_period(v_period, null);
  v_display := public.get_period_account_names(v_company, v_period);
  if v_display->>'source' is distinct from 'CLOSE' or v_display->>'version_no' is distinct from '3'
    or not exists (select 1 from jsonb_array_elements(v_display->'accounts') a
      where a->>'id' = v_child::text and a->>'name' = '補助科目C' and a->>'code' = '99003') then
    raise exception '再確定後に新しい確定版へ切り替わりません';
  end if;
  reset role;

  if not exists (
    select 1 from public.period_account_names a
    where a.company_id = v_company and a.period_id = v_period and a.version_no = 1
      and a.account_id = v_child and a.name = '補助科目B' and a.code = '99002'
  ) or not exists (
    select 1 from public.period_account_name_events e where e.company_id = v_company
      and e.period_id = v_period and e.version_no = 2 and e.operation = 'REOPEN'
  ) then
    raise exception '解除または再確定で過去の状態が失われました';
  end if;

  select snapshot->'lines'->0 into strict v_first_line from public.journal_entry_versions
  where entry_id = v_entry and version_no = 1;
  select snapshot->'lines'->0 into strict v_second_line from public.journal_entry_versions
  where entry_id = v_entry and version_no = 2;
  if v_first_line->>'account_name' is distinct from '補助科目A'
    or v_first_line->>'account_code' is distinct from '99001'
    or v_first_line->>'parent_account_id' is distinct from v_parent_a::text
    or v_first_line->>'parent_account_name' is distinct from '親科目A'
    or v_first_line->>'parent_account_code' is distinct from '100'
    or v_second_line->>'account_name' is distinct from '補助科目B'
    or v_second_line->>'account_code' is distinct from '99002'
    or v_second_line->>'parent_account_name' is distinct from '親科目B' then
    raise exception '仕訳版ごとに操作時の名称が記録されていません';
  end if;

  begin
    delete from public.period_account_names where company_id = v_company and period_id = v_period
      and version_no = 3 and account_id = v_child;
    perform public.get_period_account_names(v_company, v_period);
    raise exception '一部欠落した版が現在名で補われました';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'PERIOD_ACCOUNT_NAMES_INCOMPLETE' then raise; end if;
  end;

  -- 再確定後も、解除を経て記帳・削除・CSV本登録でき、版にその時点の表示が残る。
  set local role authenticated;
  update public.fiscal_periods set closed_at = null where id = v_period;
  perform public.bulk_delete_journal_entries(v_company, array[v_entry]);
  perform public.stage_csv_import(v_company, v_period, v_batch, repeat('c', 64), 1, '{}'::integer[],
    jsonb_build_array(jsonb_build_object('source_row', 1, 'raw_date', '2099-01-03',
      'raw_debit_amount', 123, 'raw_credit_amount', 0,
      'predicted_account_id', v_child, 'counter_account_id', v_credit)), null);
  select array_agg(id) into v_staging_ids from public.import_staging where csv_import_batch_id = v_batch;
  perform public.import_staging_entries(v_company, v_period, v_batch, v_staging_ids, null);
  reset role;

  if not exists (
    select 1 from public.journal_entry_versions v where v.entry_id = v_entry and v.op = 'DELETE'
      and v.snapshot->'lines'->0->>'account_name' = '補助科目C'
  ) or not exists (
    select 1 from public.journal_entry_versions v where v.company_id = v_company and v.op = 'CSV_IMPORT'
      and v.snapshot->'lines'->0->>'account_code' = '99003'
      and v.snapshot->'lines'->0->>'parent_account_name' = '親科目C'
  ) then
    raise exception '削除またはCSV本登録の版に科目名が記録されていません';
  end if;

  raise exception 'TEST RESULT: ALL PASSED (period account names)';
end
$test$;
