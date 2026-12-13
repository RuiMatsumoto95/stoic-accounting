-- 変更SQL適用済みの隔離検証DBで、このDOブロック全体を1回実行する。
-- 成功時にも最後の例外で、架空の仕訳・会社・設定をすべて取り消す。
do $test$
declare
  v_company uuid;
  v_other_company uuid;
  v_period uuid;
  v_other_period uuid;
  v_later_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_lines jsonb;
  v_manual uuid;
  v_csv uuid;
  v_baseline uuid;
  v_mismatched_version uuid;
  v_other_entry uuid;
  v_later_entry uuid;
  v_manual_created_at timestamptz;
  v_csv_created_at timestamptz;
  v_staging uuid := gen_random_uuid();
  v_batch uuid;
  v_today date := (clock_timestamp() at time zone 'Asia/Tokyo')::date;
  v_offset integer := 0;
  v_first date;
  v_role text;
  v_rpc regprocedure;
  v_case record;
  v_error text;
  v_constraint text;
  v_sql text;
begin
  perform set_config('plpgsql.check_asserts', 'on', true);
  assert (select relrowsecurity from pg_class where oid = 'public.company_entry_cycles'::regclass), 'RLS';
  assert not exists (select 1 from pg_policy where polrelid = 'public.company_entry_cycles'::regclass), 'RLSポリシー';
  assert not exists (
    select 1 from pg_class c cross join lateral aclexplode(c.relacl) a
    where c.oid = 'public.company_entry_cycles'::regclass and a.grantee = 0
  ), '表のPUBLIC権限';

  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    assert not has_table_privilege(v_role, 'public.company_entry_cycles',
      'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN'), '表の直接権限 ' || v_role;
  end loop;

  foreach v_rpc in array array[
    'public.save_company_entry_cycle(uuid,date,text,text,integer)'::regprocedure,
    'public.get_company_entry_cycles(uuid)'::regprocedure,
    'public.get_journal_entry_origins(uuid,uuid,uuid[])'::regprocedure
  ] loop
    assert has_function_privilege('anon', v_rpc, 'EXECUTE')
      and has_function_privilege('authenticated', v_rpc, 'EXECUTE')
      and not has_function_privilege('service_role', v_rpc, 'EXECUTE'), 'RPCの実行ロール ' || v_rpc;
    assert (select prosecdef and proowner = 'postgres'::regrole
      and proconfig @> array['search_path=pg_catalog, pg_temp'] from pg_proc where oid = v_rpc),
      'RPCの所有者と名前解決 ' || v_rpc;
    assert not exists (
      select 1 from pg_proc p cross join lateral aclexplode(p.proacl) a
      where p.oid = v_rpc and a.grantee = 0 and a.privilege_type = 'EXECUTE'
    ), 'PUBLIC EXECUTE ' || v_rpc;
  end loop;

  select (c->>'company_id')::uuid, (c->>'period_id')::uuid into v_company, v_period
  from public.create_company('処理期限テスト ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT', '2099-01-01', '2099-12-31') c;
  select (c->>'company_id')::uuid, (c->>'period_id')::uuid into v_other_company, v_other_period
  from public.create_company('処理期限テスト別会社 ' || gen_random_uuid(), 'INDIVIDUAL', 'EXEMPT', '2099-01-01', '2099-12-31') c;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
  values (v_company, '2100年', '2100-01-01', '2100-12-31') returning id into v_later_period;

  -- 例外の制約名まで確認し、会社FKや主キーによる拒否と区別する。
  for v_case in
    select * from (values
      ('DAILY', 'CYCLE_END_PLUS_DAYS', 0, true),
      ('DAILY', 'CYCLE_END_PLUS_DAYS', 59, true),
      ('DAILY', 'CYCLE_END_PLUS_DAYS', 60, false),
      ('WEEKLY', 'CYCLE_END_PLUS_DAYS', 53, true),
      ('WEEKLY', 'CYCLE_END_PLUS_DAYS', 54, false),
      ('MONTHLY', 'CYCLE_END_PLUS_DAYS', 29, true),
      ('MONTHLY', 'CYCLE_END_PLUS_DAYS', 30, false),
      ('MONTHLY', 'CYCLE_END_PLUS_DAYS', -1, false),
      ('MONTHLY', 'NEXT_MONTH_END', 0, true),
      ('MONTHLY', 'NEXT_MONTH_END', 1, false),
      ('DAILY', 'NEXT_MONTH_END', 0, false),
      ('WEEKLY', 'NEXT_MONTH_END', 0, false),
      ('YEARLY', 'CYCLE_END_PLUS_DAYS', 0, false),
      ('MONTHLY', 'UNKNOWN', 0, false)
    ) as cases(cycle, deadline_rule, grace_days, accepted)
  loop
    begin
      insert into public.company_entry_cycles (company_id, company_kind, effective_from, cycle, deadline_rule, grace_days)
      values (v_company, 'CORPORATION', v_today - 1, v_case.cycle, v_case.deadline_rule, v_case.grace_days);
      assert v_case.accepted, '範囲外の設定を保存できた';
    exception when check_violation then
      get stacked diagnostics v_constraint = constraint_name;
      assert not v_case.accepted and v_constraint = 'company_entry_cycles_deadline_check', '期限CHECKの拒否';
    end;
    if v_case.accepted then
      delete from public.company_entry_cycles where company_id = v_company and effective_from = v_today - 1;
    end if;
  end loop;

  begin
    insert into public.company_entry_cycles (company_id, company_kind, effective_from, cycle, deadline_rule, grace_days)
    values (v_other_company, 'CORPORATION', v_today + 1, 'DAILY', 'CYCLE_END_PLUS_DAYS', 0);
    raise exception '会社種別の異なる設定を直接登録できた';
  exception when foreign_key_violation then
    get stacked diagnostics v_constraint = constraint_name;
    assert v_constraint = 'company_entry_cycles_company_fkey', '会社の複合外部キー';
  end;

  select id into strict v_debit from public.accounts where company_id = v_company and code = '100';
  select id into strict v_credit from public.accounts where company_id = v_company and code = '700';
  v_lines := jsonb_build_array(
    jsonb_build_object('account_id', v_debit, 'side', 'DEBIT', 'amount', '100'),
    jsonb_build_object('account_id', v_credit, 'side', 'CREDIT', 'amount', '100')
  );
  v_manual := (public.create_journal_entry(v_period, '2099-03-31', '処理期限テスト新規', null, v_lines)->>'id')::uuid;
  v_baseline := (public.create_journal_entry(v_period, '2099-03-30', '処理期限テスト移行', null, v_lines)->>'id')::uuid;
  v_mismatched_version := (public.create_journal_entry(v_period, '2099-03-30', '処理期限テスト異なる版', null, v_lines)->>'id')::uuid;
  v_later_entry := (public.create_journal_entry(v_later_period, '2100-03-31', '処理期限テスト別期', null, v_lines)->>'id')::uuid;
  insert into public.journal_entries (period_id, date, description)
  values (v_other_period, '2099-03-31', '処理期限テスト別会社') returning id into v_other_entry;
  -- 別会社の仕訳にも貸借が合う明細を作り、テスト終盤に遅延制約を検査できるようにする。
  perform public.insert_journal_lines(v_other_entry, (
    select jsonb_agg(jsonb_build_object('account_id', id, 'side', case code when '100' then 'DEBIT' else 'CREDIT' end, 'amount', '100'))
    from public.accounts where company_id = v_other_company and code in ('100', '700')
  ));

  insert into public.import_staging
    (id, company_id, raw_date, raw_description, raw_debit_amount, predicted_account_id, counter_account_id, source_row)
  values (v_staging, v_company, '2099-03-29', '処理期限テスト取込', 10, v_debit, v_credit, 1);
  v_batch := public.adopt_legacy_csv_import(v_company, v_period, gen_random_uuid(), array[v_staging]);
  perform public.import_staging_entries(v_company, v_period, v_batch, array[v_staging], null);
  select id, created_at into strict v_csv, v_csv_created_at from public.journal_entries where csv_import_batch_id = v_batch;
  select created_at into strict v_manual_created_at from public.journal_entries where id = v_manual;
  assert v_manual_created_at is not null and v_csv_created_at is not null, '実入力日時のDB付与';

  -- 旧仕訳と不一致の版を架空データで再現する。
  delete from public.journal_entry_versions where entry_id = v_baseline;
  perform public.record_journal_entry_version(v_baseline, 'BASELINE');
  update public.journal_entry_versions
  set company_id = v_other_company
  where entry_id = v_mismatched_version and version_no = 1;
  insert into public.journal_entry_versions (entry_id, version_no, company_id, period_id, op, snapshot)
  select entry_id, 2, v_company, v_later_period, 'CSV_IMPORT', snapshot
  from public.journal_entry_versions where entry_id = v_mismatched_version and version_no = 1;

  perform public.update_journal_entry(v_manual, '2099-04-01', '処理期限テスト訂正', null, v_lines);
  assert exists (select 1 from public.journal_entries where id = v_manual and date = '2099-04-01'), '現行取引日の訂正';
  assert (select count(*) = 2
    from public.journal_entry_versions v
    where ((v.entry_id = v_manual and v.op = 'CREATE' and v.snapshot -> 'entry' ->> 'date' = '2099-03-31'
              and (v.snapshot -> 'entry' ->> 'created_at')::timestamptz = v_manual_created_at)
        or (v.entry_id = v_csv and v.op = 'CSV_IMPORT' and v.snapshot -> 'entry' ->> 'date' = '2099-03-29'
              and (v.snapshot -> 'entry' ->> 'created_at')::timestamptz = v_csv_created_at))), '当初版のopと判定項目';

  assert not exists (select 1 from public.get_company_entry_cycles(v_company)), '未設定の会社は空結果';
  foreach v_role in array array['anon', 'authenticated'] loop
    v_offset := v_offset + 10;
    v_first := v_today + v_offset;
    execute format('set local role %I', v_role);

    foreach v_sql in array array[
      'select 1 from public.company_entry_cycles',
      'insert into public.company_entry_cycles default values',
      'update public.company_entry_cycles set grace_days = 0',
      'delete from public.company_entry_cycles',
      'truncate public.company_entry_cycles'
    ] loop
      begin
        execute v_sql;
        raise exception '設定表への直接操作が成功した (%)', v_role;
      exception when insufficient_privilege then null;
      end;
    end loop;

    for v_case in
      select * from (values
        (v_today - 1, 0, 'ENTRY_CYCLE_EFFECTIVE_FROM_NOT_FUTURE'),
        (v_today, 0, 'ENTRY_CYCLE_EFFECTIVE_FROM_NOT_FUTURE'),
        (null::date, 0, 'INVALID_ENTRY_CYCLE_EFFECTIVE_FROM'),
        ('infinity'::date, 0, 'INVALID_ENTRY_CYCLE_EFFECTIVE_FROM'),
        (v_first, 1, 'INVALID_ENTRY_CYCLE_DEADLINE'),
        (v_first, null::integer, 'INVALID_ENTRY_CYCLE_DEADLINE')
      ) as cases(start_date, grace_days, expected)
    loop
      v_error := null;
      begin
        perform public.save_company_entry_cycle(v_company, v_case.start_date, 'MONTHLY', 'NEXT_MONTH_END', v_case.grace_days);
      exception when sqlstate 'P0001' then
        v_error := sqlerrm;
      end;
      assert v_error is not distinct from v_case.expected, '設定の拒否コード ' || v_case.expected;
    end loop;

    perform public.save_company_entry_cycle(v_company, v_first, 'MONTHLY', 'NEXT_MONTH_END', 0);
    perform public.save_company_entry_cycle(v_other_company, v_first, 'DAILY', 'CYCLE_END_PLUS_DAYS', 0);
    perform public.save_company_entry_cycle(v_company, v_first + 1, 'WEEKLY', 'CYCLE_END_PLUS_DAYS', 53);
    foreach v_sql in array array[
      format('select public.save_company_entry_cycle(%L,%L,''MONTHLY'',''NEXT_MONTH_END'',0)', v_company, v_first),
      format('select public.save_company_entry_cycle(%L,%L,''MONTHLY'',''NEXT_MONTH_END'',0)', v_company, v_first + 1)
    ] loop
      v_error := null;
      begin
        execute v_sql;
      exception when sqlstate 'P0001' then
        v_error := sqlerrm;
      end;
      assert v_error is not distinct from 'ENTRY_CYCLE_EFFECTIVE_FROM_NOT_LATEST', '最新の予約より前・同日を拒否';
    end loop;

    assert (select effective_from = v_first + 1 and cycle = 'WEEKLY' and grace_days = 53 and created_at is not null
      from public.get_company_entry_cycles(v_company) limit 1), '最新行が先頭にあること';
    assert (select effective_from = v_first and cycle = 'DAILY'
      from public.get_company_entry_cycles(v_other_company) limit 1), '別会社の同日設定と読み取りの範囲';

    assert (select count(*) = 4 from public.get_journal_entry_origins(
      v_company, v_period, array[v_manual, v_csv, v_baseline, v_mismatched_version])), '当初版なしを含む全件';
    assert exists (select 1 from public.get_journal_entry_origins(v_company, v_period, array[v_manual])
      where entry_id = v_manual and has_origin and transaction_date = '2099-03-31' and created_at = v_manual_created_at),
      '訂正前の当初取引日と入力日時';
    assert exists (select 1 from public.get_journal_entry_origins(v_company, v_period, array[v_csv])
      where entry_id = v_csv and has_origin and transaction_date = '2099-03-29' and created_at = v_csv_created_at),
      'CSV本登録の当初取引日と入力日時';
    assert (select count(*) = 2 from public.get_journal_entry_origins(v_company, v_period, array[v_baseline, v_mismatched_version])
      where not has_origin and transaction_date is null and created_at is null), 'BASELINEのみ・異なる会社や期の版';

    for v_case in
      select * from (values
        (v_other_company, v_period, array[v_manual], 'ENTRY_CYCLE_SCOPE_MISMATCH'),
        (v_company, v_other_period, array[v_other_entry], 'ENTRY_CYCLE_SCOPE_MISMATCH'),
        (v_company, v_period, array[v_manual, v_other_entry], 'ENTRY_CYCLE_SCOPE_MISMATCH'),
        (v_company, v_period, array[v_later_entry], 'ENTRY_CYCLE_SCOPE_MISMATCH'),
        (v_company, v_period, array[gen_random_uuid()], 'ENTRY_CYCLE_SCOPE_MISMATCH'),
        (v_company, v_period, array[v_manual, v_manual], 'INVALID_ENTRY_CYCLE_ENTRY_IDS'),
        (v_company, v_period, array[v_manual, null], 'INVALID_ENTRY_CYCLE_ENTRY_IDS'),
        (v_company, v_period, array[]::uuid[], 'INVALID_ENTRY_CYCLE_ENTRY_IDS'),
        (v_company, v_period, array_fill(v_manual, array[101]), 'INVALID_ENTRY_CYCLE_ENTRY_IDS'),
        (v_company, v_period, array_fill(v_manual, array[2, 1]), 'INVALID_ENTRY_CYCLE_ENTRY_IDS')
      ) as cases(company_id, period_id, entry_ids, expected)
    loop
      v_error := null;
      begin
        perform 1 from public.get_journal_entry_origins(v_case.company_id, v_case.period_id, v_case.entry_ids);
      exception when sqlstate 'P0001' then
        v_error := sqlerrm;
      end;
      assert v_error is not distinct from v_case.expected, '一括取得の拒否コード ' || v_case.expected;
    end loop;
    reset role;
  end loop;

  begin
    insert into public.company_entry_cycles (company_id, company_kind, effective_from, cycle, deadline_rule, grace_days)
    values (v_company, 'CORPORATION', v_first, 'DAILY', 'CYCLE_END_PLUS_DAYS', 0);
    raise exception '同じ会社・適用開始日の主キーが重複した';
  exception when unique_violation then
    get stacked diagnostics v_constraint = constraint_name;
    assert v_constraint = 'company_entry_cycles_pkey', '会社・適用開始日の主キー';
  end;
  assert (select count(*) = 6 from public.company_entry_cycles where company_id in (v_company, v_other_company)),
    '拒否した設定を含まず、2ロールで追加した設定だけが残る';

  set constraints all immediate;
  raise exception 'TEST RESULT: ALL PASSED (会社ごとの処理サイクル)';
end;
$test$;
