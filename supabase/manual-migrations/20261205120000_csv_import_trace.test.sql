-- フェーズEの検証SQL。ブロック全体を1回で実行する。
-- 期待結果は最後の TEST RESULT: ALL PASSED (phase E CSV import trace)。例外により検証データを取り消す。
do $test$
declare
  v_company uuid;
  v_other_company uuid;
  v_period uuid;
  v_other_period uuid;
  v_later_period uuid;
  v_discard_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_other_debit uuid;
  v_other_credit uuid;
  v_carry uuid;
  v_batch uuid := gen_random_uuid();
  v_duplicate uuid := gen_random_uuid();
  v_other_batch uuid := gen_random_uuid();
  v_later_batch uuid := gen_random_uuid();
  v_failure_batch uuid := gen_random_uuid();
  v_rejected_batch uuid := gen_random_uuid();
  v_legacy_batch uuid := gen_random_uuid();
  v_legacy_row uuid := gen_random_uuid();
  v_discard_batch uuid := gen_random_uuid();
  v_after_discard_batch uuid := gen_random_uuid();
  v_compound uuid := gen_random_uuid();
  v_hash text := repeat('a', 64);
  v_description text := 'PHASE_E_TEST_RAW_DESCRIPTION';
  v_rows jsonb;
  v_simple jsonb;
  v_lines jsonb;
  v_result jsonb;
  v_old_result jsonb;
  v_ids uuid[];
  v_bad_ids uuid[];
  v_edited uuid;
  v_manual uuid;
  v_detail text;
  v_constraint text;
  v_role text;
  v_rpc regprocedure;
begin
  perform set_config('plpgsql.check_asserts', 'on', true);
  insert into public.companies (name, kind) values ('E CSV A ' || gen_random_uuid(), 'CORPORATION') returning id into v_company;
  insert into public.companies (name, kind) values ('E CSV B ' || gen_random_uuid(), 'CORPORATION') returning id into v_other_company;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
    values (v_company, 'E CSV 検証期1', '2099-01-01', '2099-12-31') returning id into v_period;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
    values (v_company, 'E CSV 検証期2', '2100-01-01', '2100-12-31') returning id into v_later_period;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
    values (v_other_company, 'E CSV 検証期', '2099-01-01', '2099-12-31') returning id into v_other_period;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
    values (v_company, 'E CSV 破棄試験期', '2101-01-01', '2101-12-31') returning id into v_discard_period;
  insert into public.accounts (company_id, code, name, type) values (v_company, 'T1', 'E CSV 借方', 'ASSET') returning id into v_debit;
  insert into public.accounts (company_id, code, name, type) values (v_company, 'T2', 'E CSV 貸方', 'REVENUE') returning id into v_credit;
  -- 期の確定（手順の最後）に必要な財務諸表区分と繰越先を、検証会社に設定する。
  update public.accounts set bs_category = 'CURRENT_ASSETS' where id = v_debit;
  update public.accounts set pl_category = 'REVENUE' where id = v_credit;
  insert into public.accounts (company_id, code, name, type, bs_category)
    values (v_company, 'T3', 'E CSV 繰越先', 'EQUITY', 'EQUITY') returning id into v_carry;
  update public.companies set carry_forward_account_id = v_carry where id = v_company;
  insert into public.accounts (company_id, code, name, type) values (v_other_company, 'T1', 'E CSV 借方', 'ASSET') returning id into v_other_debit;
  insert into public.accounts (company_id, code, name, type) values (v_other_company, 'T2', 'E CSV 貸方', 'REVENUE') returning id into v_other_credit;

  v_rows := jsonb_build_array(
    jsonb_build_object('source_row', 2, 'entry_group_id', v_compound, 'group_seq', 1, 'group_line_count', 3,
      'raw_date', '2099-02-01', 'raw_debit_amount', 70, 'raw_credit_amount', 0, 'predicted_account_id', v_debit,
      'raw_description', v_description, 'parse_warnings', jsonb_build_array('負数変換済みの模擬入力')),
    jsonb_build_object('source_row', 2, 'entry_group_id', v_compound, 'group_seq', 2, 'group_line_count', 3,
      'raw_date', '2099-02-01', 'raw_debit_amount', 0, 'raw_credit_amount', 20, 'counter_account_id', v_credit),
    jsonb_build_object('source_row', 3, 'entry_group_id', v_compound, 'group_seq', 3, 'group_line_count', 3,
      'raw_date', '2099-02-01', 'raw_debit_amount', 0, 'raw_credit_amount', 50, 'counter_account_id', v_credit),
    jsonb_build_object('source_row', 5, 'raw_date', '2099-02-01', 'raw_debit_amount', 30, 'raw_credit_amount', 0,
      'predicted_account_id', v_debit, 'counter_account_id', v_credit));
  v_simple := v_rows->3;

  foreach v_role in array array['anon', 'authenticated'] loop
    assert not has_table_privilege(v_role, 'public.csv_import_batches', 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER'),
      'バッチ表の直接権限';
    assert not has_table_privilege(v_role, 'public.csv_import_result_rows', 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER'),
      '結果表の直接権限';
    assert not has_table_privilege(v_role, 'public.import_staging', 'INSERT, DELETE'), '中間表に直接INSERTまたはDELETEできる';
    assert not has_function_privilege(v_role, 'public.import_staging_entries_before_phase_e(uuid,uuid[])', 'EXECUTE'), '旧RPCが実行可能';
    assert not has_function_privilege(v_role, 'public.register_csv_import_entries(uuid,uuid,uuid,uuid[])', 'EXECUTE'), '内部RPCが実行可能';
    assert not has_column_privilege(v_role, 'public.import_staging', 'csv_import_batch_id', 'UPDATE'), 'バッチID列が更新可能';
    if to_regclass('public.csv_import_background_settings') is null then
      assert has_column_privilege(v_role, 'public.import_staging', 'raw_debit_amount', 'UPDATE'), '金額の修正権限がない';
    else
      assert has_column_privilege(v_role, 'public.import_staging', 'raw_debit_amount', 'UPDATE')
        = (select not direct_staging_updates_revoked from public.csv_import_background_settings), '適用段階ごとの金額の修正権限';
    end if;
  end loop;

  foreach v_rpc in array array[
    'public.find_csv_import_duplicate(uuid,text,uuid)'::regprocedure,
    'public.stage_csv_import(uuid,uuid,uuid,text,integer,integer[],jsonb,uuid)'::regprocedure,
    'public.adopt_legacy_csv_import(uuid,uuid,uuid,uuid[])'::regprocedure,
    'public.exclude_csv_import_entry(uuid,uuid,uuid)'::regprocedure,
    'public.discard_csv_import_batch(uuid,uuid)'::regprocedure,
    'public.import_staging_entries(uuid,uuid,uuid,uuid[],uuid)'::regprocedure,
    'public.read_csv_import_batches(uuid,uuid)'::regprocedure,
    'public.read_csv_import_result_rows(uuid,uuid)'::regprocedure
  ] loop
    assert exists (select 1 from pg_proc p where p.oid = v_rpc and p.prosecdef
      and p.proconfig @> array['search_path=pg_catalog, pg_temp']), '公開RPCの実行権限またはsearch_path: ' || v_rpc;
    assert has_function_privilege('anon', v_rpc, 'EXECUTE') and has_function_privilege('authenticated', v_rpc, 'EXECUTE')
      and not has_function_privilege('service_role', v_rpc, 'EXECUTE'), '公開RPCのロール: ' || v_rpc;
    assert not exists (select 1 from pg_proc p, lateral aclexplode(p.proacl) a
      where p.oid = v_rpc and a.grantee = 0 and a.privilege_type = 'EXECUTE'), 'PUBLIC EXECUTE: ' || v_rpc;
  end loop;

  execute 'set local role anon';

  -- ブラウザーで全件拒否した場合はRPC未呼び出し。DBにも不完全な入力で直書きできない。
  begin
    perform public.stage_csv_import(v_company, v_period, v_rejected_batch, repeat('b', 64), 2, '{}',
      jsonb_build_array(v_simple), null);
    raise exception '全件拒否のはずのデータが保存された';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'INVALID_CSV_IMPORT_BATCH' then raise; end if;
  end;
  assert not exists (select 1 from public.read_csv_import_batches(v_company, v_rejected_batch)), '拒否したバッチが残った';
  assert not exists (select 1 from public.import_staging where csv_import_batch_id = v_rejected_batch), '拒否した中間行が残った';

  assert public.find_csv_import_duplicate(v_company, v_hash) is null, '新規ハッシュは警告不要';
  perform public.stage_csv_import(v_company, v_period, v_batch, v_hash, 4, array[6], v_rows, null);
  select array_agg(id order by source_row, group_seq nulls first, id) into v_ids
    from public.import_staging where csv_import_batch_id = v_batch;
  assert cardinality(v_ids) = 4, '中間行数';
  assert (select committed_at is null from public.read_csv_import_batches(v_company, v_batch)), '読込と本登録が分離されていない';

  begin
    perform public.import_staging_entries(v_company, v_later_period, v_batch, v_ids, null);
    raise exception '異なる期を指定できた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'CSV_IMPORT_PERIOD_MISMATCH' then raise; end if;
  end;
  begin
    perform public.import_staging_entries(v_other_company, v_other_period, v_batch, v_ids, null);
    raise exception '他社バッチを本登録できた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'CSV_IMPORT_BATCH_NOT_FOUND' then raise; end if;
  end;
  begin
    perform public.import_staging_entries(v_company, v_period, v_batch, v_ids[1:3] || gen_random_uuid(), null);
    raise exception '異なるバッチの中間行を本登録できた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'INVALID_STAGING_ROWS' then raise; end if;
  end;

  v_result := public.import_staging_entries(v_company, v_period, v_batch, v_ids, null);
  assert (v_result->>'source_row_count')::integer = 4 and (v_result->>'staging_row_count')::integer = 4
    and (v_result->>'registered_entry_count')::integer = 2 and (v_result->>'success_row_count')::integer = 3
    and (v_result->>'skipped_row_count')::integer = 1 and (v_result->>'rejected_row_count')::integer = 0
    and (v_result->>'result_row_count')::integer = 5, '件数の単位または結果件数';
  assert (v_result->>'before_debit')::numeric = 100 and (v_result->>'before_credit')::numeric = 100
    and (v_result->>'after_debit')::numeric = 100 and (v_result->>'after_credit')::numeric = 100
    and (v_result->>'debit_difference')::numeric = 0 and (v_result->>'credit_difference')::numeric = 0, '取込前後の貸借合計';
  assert (select count(*) = 3 and count(distinct entry_id) = 1 and count(distinct source_row) = 2
      and sum(debit_amount::numeric) = 70 and sum(credit_amount::numeric) = 70
    from public.read_csv_import_result_rows(v_company, v_batch) where source_row in (2, 3)), '複合仕訳の元行と金額';
  assert exists (select 1 from public.read_csv_import_result_rows(v_company, v_batch)
    where source_row = 6 and staging_id is null and entry_id is null and reason_code = 'UNSUPPORTED_FLAG'), 'スキップ記録';
  assert (select to_jsonb(b) = v_result from public.read_csv_import_batches(v_company, v_batch) b), '応答切断後の再取得';
  assert public.import_staging_entries(v_company, v_period, v_batch, v_ids, null) = v_result, '同じバッチの再試行';
  assert not exists (select 1 from public.read_csv_import_batches(v_other_company, v_batch)), '他社バッチの概要';
  assert not exists (select 1 from public.read_csv_import_result_rows(v_other_company, v_batch)), '他社バッチの結果明細';
  assert v_result::text not like '%' || v_description || '%' and v_result::text not like '%' || v_hash || '%', '結果概要に生データ';
  assert not exists (select 1 from public.read_csv_import_result_rows(v_company, v_batch) r
    where to_jsonb(r)::text like '%' || v_description || '%' or to_jsonb(r)::text like '%' || v_hash || '%'), '結果明細に生データ';
  begin
    perform public.discard_csv_import_batch(v_company, v_batch);
    raise exception '確定済みバッチを破棄できた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'CSV_IMPORT_BATCH_NOT_PENDING' then raise; end if;
  end;

  perform public.stage_csv_import(v_company, v_discard_period, v_discard_batch, repeat('d', 64), 1, '{}',
    jsonb_build_array(v_simple || jsonb_build_object('raw_date', '2101-01-01')), null);
  perform public.stage_csv_import(v_company, v_discard_period, v_after_discard_batch, repeat('d', 64), 1, '{}',
    jsonb_build_array(v_simple || jsonb_build_object('raw_date', '2101-01-01')), v_discard_batch);
  begin
    delete from public.fiscal_periods where id = v_discard_period and company_id = v_company;
    raise exception '読込済みバッチのある期を削除できた';
  exception when foreign_key_violation then
    get stacked diagnostics v_constraint = constraint_name;
    assert v_constraint = 'csv_import_batches_period_fk', '会計期削除の外部キー名';
  end;
  begin
    perform public.discard_csv_import_batch(v_other_company, v_discard_batch);
    raise exception '他社バッチを破棄できた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'CSV_IMPORT_BATCH_NOT_FOUND' then raise; end if;
  end;
  perform public.discard_csv_import_batch(v_company, v_discard_batch);
  assert not exists (select 1 from public.import_staging where csv_import_batch_id = v_discard_batch), '破棄した中間行が残った';
  assert not exists (select 1 from public.read_csv_import_batches(v_company, v_discard_batch)), '破棄したバッチが残った';
  assert (select not is_reimport from public.read_csv_import_batches(v_company, v_after_discard_batch)), '破棄済み確認先の表示';
  perform public.discard_csv_import_batch(v_company, v_after_discard_batch);
  delete from public.fiscal_periods where id = v_discard_period and company_id = v_company;
  assert found, '未登録バッチの破棄後に会計期を削除できない';

  -- 先に1件保存し、2件目の日付で失敗させる。先に書いた仕訳・版・結果も同時に戻る。
  perform public.stage_csv_import(v_company, v_period, v_failure_batch, repeat('c', 64), 2, '{}',
    jsonb_build_array(v_simple, v_simple || jsonb_build_object('source_row', 7, 'raw_date', v_description)), null);
  select array_agg(id order by source_row) into v_bad_ids from public.import_staging where csv_import_batch_id = v_failure_batch;
  begin
    perform public.import_staging_entries(v_company, v_period, v_failure_batch, v_bad_ids, null);
    raise exception '異常日付のバッチが確定された';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'INVALID_DATE' then raise; end if;
    get stacked diagnostics v_detail = pg_exception_detail;
    assert v_detail = '元CSVの行番号 7', '例外DETAILに行番号以外の入力値';
  end;
  assert (select committed_at is null and result_row_count is null
    from public.read_csv_import_batches(v_company, v_failure_batch)), '失敗した本登録の確定状態';
  assert not exists (select 1 from public.import_staging where csv_import_batch_id = v_failure_batch and is_processed), '失敗した中間行が登録済み';
  assert not exists (select 1 from public.read_csv_import_result_rows(v_company, v_failure_batch)), '失敗した結果が返る';

  begin
    perform public.stage_csv_import(v_company, v_later_period, v_later_batch, v_hash, 1, '{}', jsonb_build_array(v_simple), null);
    raise exception '同じ会社の別の期で警告されなかった';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'CSV_IMPORT_CONFIRM_DUPLICATE' then raise; end if;
  end;
  assert public.find_csv_import_duplicate(v_other_company, v_hash) is null, '別会社への重複警告';
  perform public.stage_csv_import(v_other_company, v_other_period, v_other_batch, v_hash, 1, '{}',
    jsonb_build_array(v_simple || jsonb_build_object('predicted_account_id', v_other_debit, 'counter_account_id', v_other_credit)), null);
  select array_agg(id) into v_bad_ids from public.import_staging where csv_import_batch_id = v_other_batch;
  begin
    perform public.import_staging_entries(v_other_company, v_other_period, v_other_batch, array[v_ids[1]], null);
    raise exception '他社の中間行に差し替えられた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'INVALID_STAGING_ROWS' then raise; end if;
  end;
  v_old_result := public.import_staging_entries(v_other_company, v_other_period, v_other_batch, v_bad_ids, null);
  assert (v_old_result->>'is_reimport')::boolean is false, '別会社の初回登録';

  -- 同一ファイル再読込時は新しい複合仕訳IDを全明細に付ける。
  v_compound := gen_random_uuid();
  select jsonb_agg(case when r.value ? 'entry_group_id'
    then jsonb_set(r.value, '{entry_group_id}', to_jsonb(v_compound)) else r.value end order by r.ord)
    into v_rows from jsonb_array_elements(v_rows) with ordinality as r(value, ord);
  perform public.stage_csv_import(v_company, v_period, v_duplicate, v_hash, 4, array[6], v_rows, v_batch);
  execute 'reset role';
  select array_agg(id order by source_row, group_seq nulls first, id) into v_ids
    from public.import_staging where csv_import_batch_id = v_duplicate;
  update public.csv_import_batches set confirmed_batch_id = null where id = v_duplicate;
  execute 'set local role authenticated';
  begin
    perform public.import_staging_entries(v_company, v_period, v_duplicate, v_ids, null);
    raise exception '本登録で重複確認が強制されなかった';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'CSV_IMPORT_CONFIRM_DUPLICATE' then raise; end if;
  end;
  assert (public.find_csv_import_duplicate(v_company, p_batch_id => v_duplicate)->>'id')::uuid = v_batch,
    'ハッシュなしで再取込元を取得できない';
  v_old_result := public.import_staging_entries(v_company, v_period, v_duplicate, v_ids, v_batch);
  assert (v_old_result->>'reimport_of_batch_id')::uuid = v_batch, '再取込元バッチID';
  assert not exists (select 1 from public.read_csv_import_result_rows(v_company, v_batch) a
    join public.read_csv_import_result_rows(v_company, v_duplicate) b using (entry_id)), '別仕訳として登録されなかった';

  select entry_id, to_jsonb(r) into v_edited, v_old_result from public.read_csv_import_result_rows(v_company, v_batch) r where source_row = 5;
  v_lines := jsonb_build_array(jsonb_build_object('side', 'DEBIT', 'account_id', v_debit, 'amount', '88'),
    jsonb_build_object('side', 'CREDIT', 'account_id', v_credit, 'amount', '88'));
  v_manual := (public.create_journal_entry(v_period, date '2099-03-01', 'E CSV 手入力', null, v_lines)->>'id')::uuid;
  perform public.update_journal_entry(v_edited, date '2099-03-02', 'E CSV 訂正後', null, v_lines);
  perform public.bulk_delete_journal_entries(v_company, array[v_edited]);
  assert (select to_jsonb(r) = v_old_result from public.read_csv_import_result_rows(v_company, v_batch) r where source_row = 5),
    '訂正・削除後に取込時の結果が変わった';
  assert exists (select 1 from public.get_journal_entry_history(v_company, v_edited, 0, 10) v
    where v.op = 'DELETE' and v.snapshot->'entry'->>'entry_origin' = 'CSV_IMPORT'
      and (v.snapshot->'entry'->>'csv_import_batch_id')::uuid = v_batch), '削除版から生成元を参照できない';
  assert exists (select 1 from public.get_journal_entry_history(v_company, v_manual, 0, 10) v
    where v.op = 'CREATE' and v.snapshot->'entry'->>'entry_origin' = 'MANUAL'), '手入力の生成元';

  execute 'reset role';
  assert not exists (select 1 from public.journal_entries where csv_import_batch_id = v_failure_batch), '失敗した仕訳が残った';
  assert not exists (select 1 from public.journal_entry_versions
    where snapshot->'entry'->>'csv_import_batch_id' = v_failure_batch::text), '失敗した履歴が残った';
  assert not exists (select 1 from public.csv_import_result_rows where batch_id = v_failure_batch), '失敗した結果記録が残った';
  assert (select count(*) = 2 from public.journal_entry_versions
    where op = 'CSV_IMPORT' and snapshot->'entry'->>'csv_import_batch_id' = v_batch::text), '初版の生成元';

  insert into public.import_staging (id, company_id, raw_date, predicted_account_id, counter_account_id, raw_debit_amount, raw_credit_amount)
    values (v_legacy_row, v_company, '2100-01-03', v_debit, v_credit, 10, 10);
  execute 'set local role authenticated';
  perform public.adopt_legacy_csv_import(v_company, v_later_period, v_legacy_batch, array[v_legacy_row]);
  assert (select legacy and source_row_count is null and period_id = v_later_period
    from public.read_csv_import_batches(v_company, v_legacy_batch)), '既存の未処理行の期選択';
  perform public.exclude_csv_import_entry(v_company, v_legacy_batch, v_legacy_row);
  v_old_result := public.import_staging_entries(v_company, v_later_period, v_legacy_batch, '{}', null);
  assert (v_old_result->>'registered_entry_count')::integer = 0
    and exists (select 1 from public.read_csv_import_result_rows(v_company, v_legacy_batch)
      where reason_code = 'EXCLUDED_BY_USER' and staging_id = v_legacy_row), '利用者が除外した行の照合';
  perform public.close_fiscal_period(v_period, 'E CSV 検証');
  select array_agg(id order by source_row) into v_bad_ids from public.import_staging where csv_import_batch_id = v_failure_batch;
  begin
    perform public.import_staging_entries(v_company, v_period, v_failure_batch, v_bad_ids, null);
    raise exception '確定済み期のバッチを本登録できた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'PERIOD_CLOSED' then raise; end if;
  end;
  perform public.discard_csv_import_batch(v_company, v_failure_batch);
  assert not exists (select 1 from public.read_csv_import_batches(v_company, v_failure_batch)), '確定済み期の未登録バッチを破棄できない';
  execute 'reset role';

  raise exception 'TEST RESULT: ALL PASSED (phase E CSV import trace)';
end;
$test$;
