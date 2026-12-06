-- DOブロック全体を1回で実行する。最後の TEST RESULT: ALL PASSED で全データを取り消す。
do $test$
declare
  v_company uuid;
  v_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_batch uuid := gen_random_uuid();
  v_bad_batch uuid := gen_random_uuid();
  v_overflow_batch uuid := gen_random_uuid();
  v_group uuid := gen_random_uuid();
  v_rows jsonb;
  v_ids uuid[];
  v_reverse_ids uuid[];
  v_result jsonb;
  v_message text;
  v_detail text;
  v_role text;
  v_rpc regprocedure;
begin
  perform set_config('plpgsql.check_asserts', 'on', true);
  insert into public.companies (name, kind) values ('CSV RPC Test ' || v_batch, 'CORPORATION') returning id into v_company;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
    values (v_company, 'CSV RPC Test', '2099-01-01', '2099-12-31') returning id into v_period;
  insert into public.accounts (company_id, code, name, type) values (v_company, 'A1', 'Debit', 'ASSET') returning id into v_debit;
  insert into public.accounts (company_id, code, name, type) values (v_company, 'A2', 'Credit', 'REVENUE') returning id into v_credit;

  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    assert not has_function_privilege(v_role, 'public.register_csv_import_entries(uuid,uuid,uuid,uuid[])', 'EXECUTE'), '内部関数の権限';
  end loop;
  foreach v_rpc in array array[
    'public.stage_csv_import(uuid,uuid,uuid,text,integer,integer[],jsonb,uuid)'::regprocedure,
    'public.import_staging_entries(uuid,uuid,uuid,uuid[],uuid)'::regprocedure
  ] loop
    assert has_function_privilege('anon', v_rpc, 'EXECUTE') and has_function_privilege('authenticated', v_rpc, 'EXECUTE')
      and not has_function_privilege('service_role', v_rpc, 'EXECUTE'), '公開RPCの権限';
    assert not exists (select 1 from pg_proc p cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
      where p.oid = v_rpc and a.grantee = 0 and a.privilege_type = 'EXECUTE'), 'PUBLICの実行権限';
  end loop;

  v_rows := jsonb_build_array(
    jsonb_build_object('source_row', 1, 'raw_date', '2099-01-01', 'raw_debit_amount', 100, 'raw_credit_amount', 100,
      'predicted_account_id', v_debit, 'counter_account_id', v_credit, 'raw_description', ''),
    jsonb_build_object('source_row', 2, 'raw_date', '2099-01-01', 'raw_debit_amount', 60, 'raw_credit_amount', 0,
      'predicted_account_id', v_debit, 'entry_group_id', v_group, 'group_seq', 1, 'group_line_count', 2, 'raw_description', '  '),
    jsonb_build_object('source_row', 3, 'raw_date', '2099-01-02', 'raw_debit_amount', 0, 'raw_credit_amount', 60,
      'counter_account_id', v_credit, 'entry_group_id', v_group, 'group_seq', 2, 'group_line_count', 2, 'raw_description', '複合仕訳の摘要')
  );

  set local role anon;
  begin
    perform public.stage_csv_import(v_company, v_period, v_bad_batch, repeat('a', 64), 4, array[2], v_rows, null);
    assert false, 'スキップ行と中間行が重複している入力を受理した';
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_message = message_text, v_detail = pg_exception_detail;
    assert v_message = 'INVALID_CSV_IMPORT_BATCH' and v_detail = '', '中間表の業務コードとDETAIL';
  end;
  assert not exists (select from public.read_csv_import_batches(v_company, v_bad_batch)), '拒否したバッチが残った';

  perform public.stage_csv_import(v_company, v_period, v_batch, repeat('b', 64), 4, array[4], v_rows, null);
  select array_agg(id order by source_row), array_agg(id order by source_row desc) into v_ids, v_reverse_ids
    from public.import_staging where csv_import_batch_id = v_batch;
  begin
    perform public.import_staging_entries(v_company, v_period, v_batch, v_ids, null);
    assert false, '複合仕訳の後続行の日付不一致を受理した';
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_message = message_text, v_detail = pg_exception_detail;
    assert v_message = 'INVALID_DATE' and v_detail = '元CSVの行番号 3', '後続明細の業務コードとDETAIL';
  end;
  assert exists (select from public.read_csv_import_batches(v_company, v_batch) where committed_at is null), '失敗したバッチが確定した';
  assert (select count(*) = 3 from public.import_staging where csv_import_batch_id = v_batch and is_processed is not true), '失敗後の未処理行';

  reset role;
  assert not exists (select from public.journal_entries where period_id = v_period), '先行仕訳がロールバックされなかった';
  assert not exists (select from public.journal_entry_logs where before_data #>> '{entry,company_id}' = v_company::text), '履歴がロールバックされなかった';
  assert not exists (select from public.journal_entry_versions where company_id = v_company), '版がロールバックされなかった';
  assert not exists (select from public.csv_import_result_rows where batch_id = v_batch), '照合行がロールバックされなかった';
  update public.import_staging set raw_date = '2099-01-01' where id = v_ids[3];

  set local role anon;
  v_result := public.import_staging_entries(v_company, v_period, v_batch, v_reverse_ids, null);
  assert (v_result->>'registered_entry_count')::int = 2 and (v_result->>'result_row_count')::int = 4, '本登録と照合の件数';
  assert (v_result->>'after_debit')::numeric = 160 and (v_result->>'after_credit')::numeric = 160, '本登録後の貸借合計';
  assert public.import_staging_entries(v_company, v_period, v_batch, v_reverse_ids, null) = v_result, '同じバッチを再送した結果';
  reset role;
  assert (select array_agg(description order by reference_number) from public.journal_entries where csv_import_batch_id = v_batch)
    = array['複合仕訳の摘要', ''], '入力順の採番、明細順の摘要、空の摘要';
  assert (select count(*) = 2 from public.journal_entry_versions where company_id = v_company and op = 'CSV_IMPORT'), '本登録の版';
  set constraints all immediate;
  set constraints all deferred;

  set local role anon;
  perform public.create_journal_entry(v_period, '2099-01-01', '採番上限テストの先行仕訳', 999999998, jsonb_build_array(
    jsonb_build_object('side', 'DEBIT', 'account_id', v_debit, 'amount', '10'),
    jsonb_build_object('side', 'CREDIT', 'account_id', v_credit, 'amount', '10')));
  perform public.stage_csv_import(v_company, v_period, v_overflow_batch, repeat('c', 64), 2, '{}',
    jsonb_build_array(v_rows->0, (v_rows->0) || '{"source_row": 2}'::jsonb), null);
  select array_agg(id order by source_row) into v_ids from public.import_staging where csv_import_batch_id = v_overflow_batch;
  begin
    perform public.import_staging_entries(v_company, v_period, v_overflow_batch, v_ids, null);
    assert false, '採番上限を超えたバッチを確定した';
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_message = message_text, v_detail = pg_exception_detail;
    assert v_message = 'INVALID_REFERENCE_NUMBER' and v_detail = '元CSVの行番号 2', '採番失敗の業務コードとDETAIL';
  end;
  reset role;
  assert not exists (select from public.journal_entries where csv_import_batch_id = v_overflow_batch), '採番失敗で先行仕訳が残った';
  assert (select max(reference_number) from public.journal_entries where period_id = v_period) = 999999998, '採番失敗で番号が進んだ';

  raise exception 'TEST RESULT: ALL PASSED (CSV import RPC performance)';
end;
$test$;
