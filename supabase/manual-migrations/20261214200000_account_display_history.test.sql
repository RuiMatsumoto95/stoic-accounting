-- 段階2aの適用後、隔離検証DBで単一のDOブロック全体を1回で実行する。
-- 期待結果は最後の TEST RESULT: ALL PASSED (account display history)。意図的な例外で架空データを取り消す。
do $test$
declare
  v_company uuid;
  v_parent_a uuid := gen_random_uuid();
  v_parent_b uuid := gen_random_uuid();
  v_account uuid := gen_random_uuid();
  v_successor uuid := gen_random_uuid();
  v_role text;
  v_start timestamptz := clock_timestamp();
  v_end timestamptz;
  v_events jsonb;
begin
  if not exists (
    select 1 from pg_class where oid = 'public.account_display_history'::regclass and relrowsecurity
  ) then
    raise exception '科目履歴表のRLSが無効です';
  end if;

  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    if has_table_privilege(v_role, 'public.account_display_history',
        'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
      or has_any_column_privilege(v_role, 'public.account_display_history', 'SELECT, INSERT, UPDATE, REFERENCES')
      or has_sequence_privilege(v_role, 'public.account_display_history_event_id_seq', 'USAGE, SELECT, UPDATE')
      or has_function_privilege(v_role, 'public.record_account_display_history()', 'EXECUTE') then
      raise exception '科目履歴に直接操作できる権限が残っています: %', v_role;
    end if;
  end loop;

  if not exists (
    select 1 from pg_proc p
    where p.oid = 'public.record_account_display_history()'::regprocedure
      and p.prosecdef and p.proowner = 'postgres'::regrole
      and not exists (
        select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
        where a.grantee = 0 and a.privilege_type = 'EXECUTE'
      )
  ) then
    raise exception '科目履歴トリガーの所有者または実行権限が想定と異なります';
  end if;

  set local role anon;
  v_company := (public.create_company('科目履歴テスト ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT',
    '2099-01-01', '2099-12-31')->>'company_id')::uuid;
  insert into public.accounts (id, company_id, name, code, type, parent_id) values
    (v_parent_a, v_company, '親科目A', '99001', 'ASSET', null),
    (v_parent_b, v_company, '親科目B', '99002', 'ASSET', null);
  insert into public.accounts (id, company_id, name, code, type, parent_id)
  values (v_account, v_company, '科目A', '99003', 'ASSET', v_parent_a);

  -- 仕訳を一切変更せず、同じ科目を A → B → C と改称する。
  update public.accounts set name = '科目B' where id = v_account;
  update public.accounts set name = '科目C' where id = v_account;
  update public.accounts set name = name, code = code, parent_id = parent_id where id = v_account;
  update public.accounts set default_tax_code = 'NONE' where id = v_account;

  begin
    perform 1 from public.account_display_history where false;
    raise exception 'anonが科目履歴表を直接参照できました';
  exception when insufficient_privilege then
    null;
  end;
  reset role;

  set local role authenticated;
  update public.accounts set code = '99004' where id = v_account;
  update public.accounts set parent_id = v_parent_b where id = v_account;
  update public.accounts set name = '親科目B改称後' where id = v_parent_b;

  begin
    update public.accounts set name = '取り消す名称' where id = v_account;
    raise exception '帳簿テストで取り消す改称' using errcode = 'P0001';
  exception when raise_exception then
    if sqlerrm <> '帳簿テストで取り消す改称' then raise; end if;
  end;
  if not exists (select 1 from public.accounts where id = v_account and name = '科目C') then
    raise exception '取り消し前の科目名が残っていません';
  end if;

  update public.accounts set id = v_successor where id = v_account;
  delete from public.accounts where id = v_successor;
  begin
    update public.account_display_history set recorded_at = recorded_at where false;
    raise exception 'authenticatedが科目履歴表を直接更新できました';
  exception when insufficient_privilege then
    null;
  end;
  reset role;
  v_end := clock_timestamp();

  if exists (
    select 1 from public.accounts a
    where a.company_id = v_company and not exists (
      select 1 from public.account_display_history h
      where h.company_id = a.company_id and h.account_id = a.id and h.operation = 'CREATE'
    )
  ) then
    raise exception '会社作成時または個別作成時の科目が記録されていません';
  end if;

  select jsonb_agg(jsonb_build_array(operation, old_name, new_name, old_code, new_code, old_parent_id, new_parent_id)
    order by event_id) into v_events
  from public.account_display_history where company_id = v_company and account_id = v_account;
  if v_events is distinct from jsonb_build_array(
    jsonb_build_array('CREATE', null, '科目A', null, '99003', null, v_parent_a),
    jsonb_build_array('UPDATE', '科目A', '科目B', '99003', '99003', v_parent_a, v_parent_a),
    jsonb_build_array('UPDATE', '科目B', '科目C', '99003', '99003', v_parent_a, v_parent_a),
    jsonb_build_array('UPDATE', '科目C', '科目C', '99003', '99004', v_parent_a, v_parent_a),
    jsonb_build_array('UPDATE', '科目C', '科目C', '99004', '99004', v_parent_a, v_parent_b),
    jsonb_build_array('DELETE', '科目C', null, '99004', null, v_parent_b, null)
  ) then
    raise exception '旧IDの作成・改称・コード変更・親変更・取り消し・終了の記録が想定と異なります';
  end if;

  select jsonb_agg(jsonb_build_array(operation, old_name, new_name, old_code, new_code, old_parent_id, new_parent_id)
    order by event_id) into v_events
  from public.account_display_history where company_id = v_company and account_id = v_successor;
  if v_events is distinct from jsonb_build_array(
    jsonb_build_array('CREATE', null, '科目C', null, '99004', null, v_parent_b),
    jsonb_build_array('DELETE', '科目C', null, '99004', null, v_parent_b, null)
  ) then
    raise exception '新IDでの記録の開始と削除時の履歴が想定と異なります';
  end if;

  if not exists (
    select 1 from public.account_display_history
    where company_id = v_company and account_id = v_parent_b and operation = 'UPDATE'
      and old_name = '親科目B' and new_name = '親科目B改称後'
  ) then
    raise exception '親科目自身の改称が記録されていません';
  end if;

  if exists (
    select 1 from public.account_display_history where company_id = v_company
      and (recorded_at not between v_start and v_end or operation = 'BASELINE')
  ) or exists (
    select 1 from public.journal_entry_versions where company_id = v_company
  ) then
    raise exception '記録時刻・移行区分・仕訳更新の有無が想定と異なります';
  end if;

  raise exception 'TEST RESULT: ALL PASSED (account display history)';
end
$test$;
