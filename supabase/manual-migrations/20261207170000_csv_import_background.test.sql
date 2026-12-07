-- 隔離検証DBでブロック全体を1回で実行する。最後の例外で架空データと検証用トリガーを取り消す。
do $test$
declare
  v_company uuid;
  v_other_company uuid;
  v_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_batch uuid;
  v_first uuid;
  v_second uuid;
  v_ids uuid[];
  v_request uuid;
  v_job_id uuid;
  v_result jsonb;
  v_role text;
  v_direct boolean;
  v_base_task uuid;
  v_duplicate uuid;
  v_rows jsonb;
  v_hash text := repeat('a', 64);
  v_case record;
  v_amount_column text;
  v_invalid_amount jsonb;
begin
  create function pg_temp.expect_csv_worker_error(p_sql text, p_code text) returns void language plpgsql as $helper$
  begin
    execute p_sql;
    raise exception 'Expected % but succeeded', p_code;
  exception when sqlstate 'P0001' then
    if sqlerrm <> p_code then raise; end if;
  end;
  $helper$;

  create function pg_temp.csv_worker_fault() returns trigger language plpgsql as $helper$
  begin
    case new.description
      when 'csv-worker-deferred' then raise check_violation using message = 'fixture deferred constraint';
      when 'csv-worker-timeout' then raise query_canceled using message = 'canceling statement due to statement timeout';
      when 'csv-worker-cancel' then raise query_canceled using message = 'canceling statement due to user request';
      when 'csv-worker-other-cancel' then raise query_canceled using message = 'canceling statement due to statement timeout (fixture)';
      else null;
    end case;
    return null;
  end;
  $helper$;

  create constraint trigger csv_worker_fixture_fault after insert on public.journal_entries
    deferrable initially deferred for each row execute function pg_temp.csv_worker_fault();

  if not pg_try_advisory_xact_lock(hashtext('stoic.csv_import_worker'), 0) then
    raise exception 'Use a dedicated validation database without another CSV import worker';
  end if;
  assert not exists (select from public.csv_import_jobs where status in ('QUEUED', 'RUNNING')), '既存の有効受付';
  assert not public.read_csv_import_background_enabled(), '初期設定は無効';
  select not direct_staging_updates_revoked into v_direct from public.csv_import_background_settings;

  foreach v_role in array array['anon', 'authenticated', 'service_role', 'csv_import_worker'] loop
    assert not has_table_privilege(v_role, 'public.csv_import_jobs', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN'), '受付表の直接権限';
    assert not has_table_privilege(v_role, 'public.csv_import_background_settings', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN'), '設定表の直接権限';
    assert not has_function_privilege(v_role, 'public.import_staging_entries_internal(uuid,uuid,uuid,uuid[],uuid)', 'EXECUTE'), '共用本体の権限';
    assert has_function_privilege(v_role, 'public.csv_import_worker_tick()', 'EXECUTE') = (v_role = 'csv_import_worker'), 'ワーカーの権限';
    assert has_function_privilege(v_role, 'public.enqueue_csv_import_job(uuid,uuid,uuid,uuid[],uuid,bigint,uuid)', 'EXECUTE')
      = (v_role in ('anon', 'authenticated')), '受付の権限';
  end loop;
  assert (select bool_and(relrowsecurity) from pg_class where oid in (
    'public.csv_import_jobs'::regclass, 'public.csv_import_background_settings'::regclass)), '受付・設定のRLS';
  assert has_column_privilege('anon', 'public.import_staging', 'raw_debit_amount', 'UPDATE') = v_direct, '適用段階ごとの直接更新権限';
  if exists (select from pg_extension where extname = 'pg_cron') then
    assert not has_schema_privilege('csv_import_worker', 'cron', 'USAGE'), 'Cronスキーマの使用権は登録後に残らない';
    assert not exists (
      select from pg_proc p cross join lateral aclexplode(p.proacl) a
      where p.oid in ('cron.schedule(text,text,text)'::regprocedure, 'cron.unschedule(text)'::regprocedure)
        and a.grantee = 'csv_import_worker'::regrole and a.privilege_type = 'EXECUTE'
    ), 'Cronの登録・解除の直接EXECUTEは残らない';
  end if;

  v_company := (public.create_company('CSVワーカー検証 ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT', '2099-01-01', '2099-12-31')->>'company_id')::uuid;
  v_other_company := (public.create_company('CSVワーカー別会社 ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT', '2099-01-01', '2099-12-31')->>'company_id')::uuid;
  select id into strict v_period from public.fiscal_periods where company_id = v_company;
  select id into strict v_debit from public.accounts where company_id = v_company and code = '100';
  select id into strict v_credit from public.accounts where company_id = v_company and code = '700';
  v_first := gen_random_uuid(); v_second := gen_random_uuid();
  insert into public.import_staging (id, company_id, raw_date, raw_description, raw_debit_amount, predicted_account_id, counter_account_id, source_row)
    values (v_first, v_company, '2099-01-01', 'csv-worker-first', 10, v_debit, v_credit, 1),
           (v_second, v_company, '2099-01-01', 'csv-worker-second', 21, v_debit, v_credit, 2);
  v_ids := array[v_second, v_first];
  v_batch := public.adopt_legacy_csv_import(v_company, v_period, gen_random_uuid(), v_ids);
  v_request := gen_random_uuid();

  set local role anon;
  if v_direct then
    update public.import_staging set raw_debit_amount = 20 where id = v_second;
    assert found, '初回適用後も旧アプリの編集が成功';
  end if;
  assert public.edit_csv_import_staging_row(v_company, v_batch, v_second,
    '{"raw_debit_amount":"9999999999999.25","raw_credit_amount":"0.00"}') = 1, '画面と同じ金額文字列で編集でき、版が進む';
  foreach v_amount_column in array array['raw_debit_amount', 'raw_credit_amount'] loop
    for v_invalid_amount in
      select value from jsonb_array_elements('[1.239,"1.230",-1,"-0.01","NaN","Infinity","abc","",null,false,[1]]')
    loop
      perform pg_temp.expect_csv_worker_error(format('select public.edit_csv_import_staging_row(%L,%L,%L,%L)',
        v_company, v_batch, v_second, jsonb_build_object(v_amount_column, v_invalid_amount)), 'INVALID_STAGING_ROWS');
    end loop;
  end loop;
  assert (select raw_debit_amount = 9999999999999.25 and raw_credit_amount = 0 from public.import_staging where id = v_second),
    '有効な金額を桁まで保持し、拒否した編集では金額が変わらない';
  perform pg_temp.expect_csv_worker_error(format('select public.edit_csv_import_staging_row(%L,%L,%L,%L)',
    v_company, v_batch, v_second, '{"is_processed":true}'), 'INVALID_STAGING_ROWS');
  assert public.read_csv_import_staging_revision(v_company, v_batch) = 1, '失敗した編集で版が進まない';
  perform pg_temp.expect_csv_worker_error(format('select public.enqueue_csv_import_job(%L,%L,%L,%L::uuid[],null,1,%L)',
    v_company, v_period, v_batch, v_ids, v_request), 'CSV_IMPORT_BACKGROUND_DISABLED');
  reset role;

  -- 架空データだけを対象に公開RPCの有効時も検証する。この変更は最後の例外で取り消す。
  update public.csv_import_background_settings set direct_staging_updates_revoked = true, csv_import_background_enabled = true;

  perform pg_temp.expect_csv_worker_error(format('select public.enqueue_csv_import_job(%L,%L,%L,%L::uuid[],null,0,%L)',
    v_company, v_period, v_batch, v_ids, v_request), 'CSV_IMPORT_STAGING_CHANGED');
  perform pg_temp.expect_csv_worker_error(format('select public.enqueue_csv_import_job(%L,%L,%L,%L::uuid[],null,1,%L)',
    v_company, v_period, v_batch, array[v_first], v_request), 'INVALID_STAGING_ROWS');
  v_result := public.enqueue_csv_import_job(v_company, v_period, v_batch, v_ids, null, 1, v_request);
  v_job_id := (v_result->>'id')::uuid;
  assert v_result->>'status' = 'QUEUED' and not (v_result ? 'staging_ids'), '受付状態と公開列';
  assert public.enqueue_csv_import_job(v_company, v_period, v_batch, v_ids, null, 1, v_request) = v_result, '同じ依頼の再送';
  perform pg_temp.expect_csv_worker_error(format('select public.enqueue_csv_import_job(%L,%L,%L,%L::uuid[],null,1,%L)',
    v_company, v_period, v_batch, array[v_first, v_second], v_request), 'CSV_IMPORT_REQUEST_CONFLICT');
  perform pg_temp.expect_csv_worker_error(format('select public.enqueue_csv_import_job(%L,%L,%L,%L::uuid[],null,1,%L)',
    v_company, v_period, v_batch, v_ids, gen_random_uuid()), 'CSV_IMPORT_IN_PROGRESS');
  assert not exists (select from public.read_csv_import_jobs(v_other_company, v_batch, v_request)), '別会社の照会';
  assert public.cancel_csv_import_job(v_other_company, v_job_id) is null, '別会社の取消';
  assert public.csv_import_worker_claim() = v_job_id, '受付取得';
  assert public.cancel_csv_import_job(v_company, v_job_id)->>'status' = 'RUNNING', '処理開始後の取消拒否';
  perform public.csv_import_worker_run(v_job_id);
  set constraints all deferred;
  assert (select status = 'SUCCEEDED' and attempt_count = 1 from public.csv_import_jobs where id = v_job_id), '取込成功';
  assert (select array_agg(description order by reference_number) = array['csv-worker-second','csv-worker-first']
    from public.journal_entries where csv_import_batch_id = v_batch), '受付時の配列順で採番';
  assert (select count(*) = 2 from public.csv_import_result_rows where batch_id = v_batch), '照合結果';
  assert public.import_staging_entries(v_company, v_period, v_batch, array[v_first], null)
    = (select to_jsonb(r) from public.read_csv_import_batches(v_company, v_batch) r), 'NG-36 確定済みの同期再送';
  update public.csv_import_background_settings set csv_import_background_enabled = false;
  assert public.enqueue_csv_import_job(v_company, v_period, v_batch, v_ids, null, 1, v_request)->>'status' = 'SUCCEEDED', '無効化後の同一依頼';
  update public.csv_import_background_settings set csv_import_background_enabled = true;

  -- 同じファイルを先に中間表へ出し、確定後に検出した重複と、明示確認を引き継ぐ再受付を検証する。
  v_rows := jsonb_build_array(jsonb_build_object('source_row', 1, 'raw_date', '2099-01-02',
    'raw_debit_amount', 10, 'predicted_account_id', v_debit, 'counter_account_id', v_credit));
  v_base_task := public.stage_csv_import(v_company, v_period, gen_random_uuid(), v_hash, 1, '{}', v_rows, null);
  v_duplicate := public.stage_csv_import(v_company, v_period, gen_random_uuid(), v_hash, 1, '{}', v_rows, v_base_task);
  update public.csv_import_batches set confirmed_batch_id = null where id = v_duplicate;
  select array_agg(id) into v_ids from public.import_staging where csv_import_batch_id = v_base_task;
  perform public.import_staging_entries(v_company, v_period, v_base_task, v_ids, null);
  select array_agg(id) into v_ids from public.import_staging where csv_import_batch_id = v_duplicate;
  v_job_id := (public.enqueue_csv_import_job(v_company, v_period, v_duplicate, v_ids, null, 0, gen_random_uuid())->>'id')::uuid;
  assert public.csv_import_worker_claim() = v_job_id;
  perform public.csv_import_worker_run(v_job_id);
  assert (select status = 'FAILED' and error_code = 'CSV_IMPORT_CONFIRM_DUPLICATE' from public.csv_import_jobs where id = v_job_id);
  v_job_id := (public.enqueue_csv_import_job(v_company, v_period, v_duplicate, v_ids, v_base_task, 0, gen_random_uuid())->>'id')::uuid;
  assert public.csv_import_worker_claim() = v_job_id;
  perform public.csv_import_worker_run(v_job_id);
  assert (select status = 'SUCCEEDED' and confirmed_batch_id = v_base_task from public.csv_import_jobs where id = v_job_id);
  assert (select reimport_of_batch_id = v_base_task from public.csv_import_batches where id = v_duplicate);

  -- 実際のトップレベルCALLの時間切れ・異常終了は別接続のローカル検証で行う。
  for v_case in select * from (values
    ('csv-worker-bad-date', '2099/02/31', 'INVALID_DATE', 'P0001', 7),
    ('csv-worker-deferred', '2099-01-03', 'CSV_IMPORT_REGISTRATION_FAILED', '23514', null),
    ('csv-worker-timeout', '2099-01-03', 'CSV_IMPORT_WORKER_TIMEOUT', '57014', null),
    ('csv-worker-cancel', '2099-01-03', 'CSV_IMPORT_WORKER_QUERY_CANCELLED', '57014', null),
    ('csv-worker-other-cancel', '2099-01-03', 'CSV_IMPORT_WORKER_QUERY_CANCELLED', '57014', null)
  ) t(description, raw_date, code, state, source_row) loop
    set constraints all deferred;
    insert into public.import_staging (company_id, raw_date, raw_description, raw_debit_amount, predicted_account_id, counter_account_id, source_row)
      values (v_company, v_case.raw_date, v_case.description, 10, v_debit, v_credit, 7) returning id into v_first;
    v_batch := public.adopt_legacy_csv_import(v_company, v_period, gen_random_uuid(), array[v_first]);
    v_job_id := (public.enqueue_csv_import_job(v_company, v_period, v_batch, array[v_first], null, 0, gen_random_uuid())->>'id')::uuid;
    assert public.csv_import_worker_claim() = v_job_id;
    perform public.csv_import_worker_run(v_job_id);
    assert (select status = 'FAILED' and error_code = v_case.code
              and error_sqlstate = v_case.state and error_source_row is not distinct from v_case.source_row
            from public.csv_import_jobs where id = v_job_id), v_case.description;
    assert not exists (select from public.journal_entries where csv_import_batch_id = v_batch), '失敗した仕訳';
    assert not exists (select from public.csv_import_result_rows where batch_id = v_batch), '失敗した照合結果';
    assert (select committed_at is null from public.csv_import_batches where id = v_batch), '失敗バッチの確定';
    assert (select is_processed is not true from public.import_staging where id = v_first), '失敗中間行の処理済み状態';
  end loop;

  v_request := gen_random_uuid();
  v_job_id := (public.enqueue_csv_import_job(v_company, v_period, v_batch, array[v_first], null, 0, v_request)->>'id')::uuid;
  assert public.cancel_csv_import_job(v_company, v_job_id)->>'status' = 'CANCELLED';
  assert public.csv_import_worker_claim() is null;
  perform public.exclude_csv_import_entry(v_company, v_batch, v_first);
  assert public.read_csv_import_staging_revision(v_company, v_batch) = 1, '除外で版が進む';
  perform public.discard_csv_import_batch(v_company, v_batch);
  assert exists (select from public.read_csv_import_jobs(v_company, v_batch, v_request) j where j->>'status' = 'CANCELLED'), '破棄後の履歴';

  perform public.begin_csv_import_upload(v_company, v_period, v_batch, repeat('b', 64), 1, '{}', 1, 1);
  perform public.append_csv_import_upload_chunk(v_company, v_batch, 0, v_rows);
  update public.csv_import_uploads set updated_at = clock_timestamp() - interval '8 days' where id = v_batch;
  assert public.csv_import_cleanup_uploads() = 1, '期限切れの送信見出しを削除';
  assert not exists (select from public.csv_import_upload_rows where upload_id = v_batch), '期限切れのチャンク明細を削除';

  raise exception 'TEST RESULT: ALL PASSED (CSV import background registration)';
end;
$test$;
