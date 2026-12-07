-- DOブロック全体を1回で実行する。最後の TEST RESULT: ALL PASSED で全データを取り消す。
do $test$
declare
  v_direct_updates boolean := true;
  v_company uuid;
  v_other_company uuid;
  v_period uuid;
  v_deletable_period uuid;
  v_closed_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_batch uuid := gen_random_uuid();
  v_bad uuid;
  v_deleted uuid := gen_random_uuid();
  v_duplicate uuid := gen_random_uuid();
  v_group uuid := gen_random_uuid();
  v_duplicate_group uuid := gen_random_uuid();
  v_hash text := repeat('a', 64);
  v_base jsonb;
  v_chunks jsonb[];
  v_bad_rows jsonb;
  v_ids uuid[];
  v_result jsonb;
  v_table regclass;
  v_proc regprocedure;
  v_role text;
  v_case record;
begin
  if to_regclass('public.csv_import_background_settings') is not null then
    select not direct_staging_updates_revoked into strict v_direct_updates from public.csv_import_background_settings;
  end if;
  perform set_config('plpgsql.check_asserts', 'on', true);
  insert into public.companies (name, kind) values ('分割送信試験 ' || v_batch, 'CORPORATION') returning id into v_company;
  insert into public.companies (name, kind) values ('分割送信試験 別会社 ' || v_batch, 'CORPORATION') returning id into v_other_company;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
    values (v_company, '送信試験', '2099-01-01', '2099-12-31') returning id into v_period;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
    values (v_company, '削除試験', '2100-01-01', '2100-12-31') returning id into v_deletable_period;
  insert into public.fiscal_periods (company_id, name, start_date, end_date)
    values (v_other_company, '確定試験', '2099-01-01', '2099-12-31') returning id into v_closed_period;
  insert into public.accounts (company_id, code, name, type) values (v_company, 'A1', '借方試験', 'ASSET') returning id into v_debit;
  insert into public.accounts (company_id, code, name, type) values (v_company, 'A2', '貸方試験', 'REVENUE') returning id into v_credit;
  perform public.close_fiscal_period(v_closed_period);

  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    assert not has_function_privilege(v_role, 'public.lock_csv_import_upload_target(uuid,uuid,text)', 'EXECUTE'), '内部関数の実行権限';
    foreach v_table in array array['public.csv_import_uploads'::regclass, 'public.csv_import_upload_chunks'::regclass,
      'public.csv_import_upload_rows'::regclass] loop
      assert (select relrowsecurity from pg_class where oid = v_table), '内部表のRLS';
      assert not exists (select 1 from pg_policy where polrelid = v_table), '内部表のポリシー';
      assert not has_table_privilege(v_role, v_table, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN'), '内部表の権限';
    end loop;
  end loop;
  foreach v_proc in array array[
    'public.begin_csv_import_upload(uuid,uuid,uuid,text,integer,integer[],integer,integer)'::regprocedure,
    'public.append_csv_import_upload_chunk(uuid,uuid,integer,jsonb)'::regprocedure,
    'public.commit_csv_import_upload(uuid,uuid,uuid,text,uuid)'::regprocedure,
    'public.discard_csv_import_upload(uuid,uuid)'::regprocedure,
    'public.read_csv_import_uploads(uuid)'::regprocedure
  ] loop
    assert has_function_privilege('anon', v_proc, 'EXECUTE') and has_function_privilege('authenticated', v_proc, 'EXECUTE')
      and not has_function_privilege('service_role', v_proc, 'EXECUTE'), '公開RPCの実行権限';
    assert not exists (select 1 from pg_proc p cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
      where p.oid = v_proc and a.grantee = 0 and a.privilege_type = 'EXECUTE'), 'PUBLICの実行権限';
  end loop;

  v_base := jsonb_build_object('raw_date', '2099-01-01', 'raw_debit_amount', 10, 'raw_credit_amount', 10,
    'predicted_account_id', v_debit, 'counter_account_id', v_credit, 'raw_description', '取込試験');
  v_chunks := array[
    jsonb_build_array(v_base || jsonb_build_object('source_row', 9),
      v_base || jsonb_build_object('source_row', 5, 'entry_group_id', v_group, 'group_seq', 1, 'group_line_count', 2,
        'raw_credit_amount', 0, 'counter_account_id', null)),
    jsonb_build_array(v_base || jsonb_build_object('source_row', 5, 'entry_group_id', v_group, 'group_seq', 2, 'group_line_count', 2,
      'raw_debit_amount', 0, 'predicted_account_id', null),
      v_base || jsonb_build_object('source_row', 2))
  ];

  set local role anon;
  assert public.begin_csv_import_upload(v_company, v_period, v_batch, v_hash, 4, array[7], 4, 2)
    = jsonb_build_object('id', v_batch, 'state', 'UPLOADING', 'received_chunks', '[]'::jsonb), '開始';
  assert not (public.append_csv_import_upload_chunk(v_company, v_batch, 0, v_chunks[1])->>'already_received')::boolean, '初回追加';
  assert (public.append_csv_import_upload_chunk(v_company, v_batch, 0, v_chunks[1])->>'already_received')::boolean, '同じチャンクの再送';
  assert public.begin_csv_import_upload(v_company, v_period, v_batch, v_hash, 4, array[7], 4, 2)->'received_chunks' = '[0]'::jsonb, '受信済み番号';
  assert not exists (select from public.read_csv_import_batches(v_company, v_batch)), '送信中は通常一覧の対象外';
  assert public.find_csv_import_duplicate(v_company, v_hash) is null, '送信中は重複判定の対象外';
  assert not exists (select from public.import_staging where csv_import_batch_id = v_batch), '中間表に現れない';
  if v_direct_updates then
    update public.import_staging set raw_debit_amount = 1 where csv_import_batch_id = v_batch;
    assert not found, '中間表から編集できる行がある';
  else
    begin
      update public.import_staging set raw_debit_amount = 1 where csv_import_batch_id = v_batch;
      raise exception '中間行の直接編集ができる';
    exception when insufficient_privilege then null;
    end;
  end if;
  assert (select received_chunk_count = 1 and received_row_count = 2 from public.read_csv_import_uploads(v_company) where id = v_batch), '送信中専用の一覧';
  assert not exists (select from public.read_csv_import_uploads(v_other_company)), '別会社の一覧';
  assert not public.discard_csv_import_upload(v_other_company, v_batch), '別会社から破棄';

  for v_case in select * from (values
    ('チャンクが不足', 'CSV_IMPORT_UPLOAD_INCOMPLETE', 'commit'),
    ('同番号を異なる内容で再送', 'CSV_IMPORT_UPLOAD_CHUNK_CONFLICT', 'conflict'),
    ('別会社から追加', 'CSV_IMPORT_UPLOAD_NOT_FOUND', 'append_other'),
    ('別会社の期として開始', 'COMPANY_MISMATCH', 'begin_other'),
    ('同IDの開始条件を変更', 'INVALID_CSV_IMPORT_BATCH', 'begin_changed'),
    ('送信中の本登録', 'CSV_IMPORT_BATCH_NOT_FOUND', 'register'),
    ('確定済みの期への開始', 'PERIOD_CLOSED', 'closed')
  ) as cases(label, expected, operation) loop
    begin
      case v_case.operation
        when 'commit' then perform public.commit_csv_import_upload(v_company, v_period, v_batch, v_hash, null);
        when 'conflict' then perform public.append_csv_import_upload_chunk(v_company, v_batch, 0, v_chunks[2]);
        when 'append_other' then perform public.append_csv_import_upload_chunk(v_other_company, v_batch, 0, v_chunks[1]);
        when 'begin_other' then perform public.begin_csv_import_upload(v_other_company, v_period, v_batch, v_hash, 4, array[7], 4, 2);
        when 'begin_changed' then perform public.begin_csv_import_upload(v_company, v_period, v_batch, v_hash, 4, array[7], 5, 2);
        when 'register' then perform public.import_staging_entries(v_company, v_period, v_batch, '{}'::uuid[], null);
        when 'closed' then perform public.begin_csv_import_upload(v_other_company, v_closed_period, gen_random_uuid(), v_hash, 1, '{}', 1, 1);
      end case;
      assert false, v_case.label || ' を受理した';
    exception when sqlstate 'P0001' then
      assert sqlerrm = v_case.expected, v_case.label || ': ' || sqlerrm;
    end;
  end loop;

  perform public.append_csv_import_upload_chunk(v_company, v_batch, 1, v_chunks[2]);
  assert public.commit_csv_import_upload(v_company, v_period, v_batch, v_hash, null) = v_batch, '送信確定';
  assert public.commit_csv_import_upload(v_company, v_period, v_batch, v_hash, null) = v_batch, '確定の再試行';
  assert public.begin_csv_import_upload(v_company, v_period, v_batch, v_hash, 4, array[7], 4, 2)->>'state' = 'STAGED', '公開後の開始再試行';
  assert not exists (select from public.read_csv_import_uploads(v_company)), '確定で送信中データを削除';
  assert (select count(distinct created_at) = 1 and array_agg(source_row order by raw_date, created_at, source_row, id) = array[2,5,5,9]
    from public.import_staging where csv_import_batch_id = v_batch), '同日付の中間行は元行番号順';

  -- 同じハッシュの別バッチは確認までは内部表に残り、確認後に追加の再送なしで確定できる。
  perform public.begin_csv_import_upload(v_company, v_period, v_duplicate, v_hash, 4, array[7], 4, 2);
  perform public.append_csv_import_upload_chunk(v_company, v_duplicate, 0,
    jsonb_set(v_chunks[1], '{1,entry_group_id}', to_jsonb(v_duplicate_group)));
  perform public.append_csv_import_upload_chunk(v_company, v_duplicate, 1,
    jsonb_set(v_chunks[2], '{0,entry_group_id}', to_jsonb(v_duplicate_group)));
  begin
    perform public.commit_csv_import_upload(v_company, v_period, v_duplicate, v_hash, null);
    assert false, '確認なしで重複を公開した';
  exception when sqlstate 'P0001' then
    assert sqlerrm = 'CSV_IMPORT_CONFIRM_DUPLICATE', sqlerrm;
  end;
  assert public.commit_csv_import_upload(v_company, v_period, v_duplicate, v_hash, v_batch) = v_duplicate, '重複確認後の送信確定';
  perform public.discard_csv_import_batch(v_company, v_duplicate);

  for v_case in select * from (values
    ('件数不一致', 5, 4, array[7], v_chunks[2], 'CSV_IMPORT_UPLOAD_INCOMPLETE'),
    ('スキップの重複', 4, 5, array[7,7], v_chunks[2], 'INVALID_CSV_IMPORT_BATCH'),
    ('スキップと元行番号の重複', 4, 4, array[5], v_chunks[2], 'INVALID_CSV_IMPORT_BATCH'),
    ('別仕訳で元行番号を共有', 4, 4, array[7], jsonb_set(v_chunks[2], '{1,source_row}', '5'), 'INVALID_CSV_IMPORT_BATCH'),
    ('グループの明細不足', 3, 4, array[7], jsonb_build_array(v_chunks[2]->1), 'INVALID_CSV_IMPORT_BATCH'),
    ('グループの連番重複', 4, 4, array[7], jsonb_set(v_chunks[2], '{0,group_seq}', '1'), 'INVALID_CSV_IMPORT_BATCH')
  ) as cases(label, row_count, source_count, skipped, second_chunk, expected) loop
    v_bad := gen_random_uuid();
    v_bad_rows := v_case.second_chunk;
    perform public.begin_csv_import_upload(v_company, v_period, v_bad, repeat('b', 64), v_case.source_count, v_case.skipped, v_case.row_count, 2);
    perform public.append_csv_import_upload_chunk(v_company, v_bad, 0, v_chunks[1]);
    perform public.append_csv_import_upload_chunk(v_company, v_bad, 1, v_bad_rows);
    begin
      perform public.commit_csv_import_upload(v_company, v_period, v_bad, repeat('b', 64), null);
      assert false, v_case.label || ' を受理した';
    exception when sqlstate 'P0001' then
      assert sqlerrm = v_case.expected, v_case.label || ': ' || sqlerrm;
    end;
    assert not exists (select from public.read_csv_import_batches(v_company, v_bad)), '検査失敗後に公開された';
    assert public.discard_csv_import_upload(v_company, v_bad), '送信中データを破棄';
    assert not public.discard_csv_import_upload(v_company, v_bad), '破棄済みの再試行';
  end loop;

  perform public.begin_csv_import_upload(v_company, v_deletable_period, v_deleted, repeat('c', 64), 4, array[7], 4, 2);
  perform public.append_csv_import_upload_chunk(v_company, v_deleted, 0, v_chunks[1]);
  delete from public.fiscal_periods where id = v_deletable_period and company_id = v_company;
  assert found, '送信中データがあっても期を削除できる';
  assert not exists (select from public.read_csv_import_uploads(v_company)), '期の削除に見出しが連動';

  select array_agg(id order by raw_date, created_at, source_row, id) into v_ids from public.import_staging where csv_import_batch_id = v_batch;
  v_result := public.import_staging_entries(v_company, v_period, v_batch, v_ids, null);
  assert (v_result->>'registered_entry_count')::int = 3 and (v_result->>'result_row_count')::int = 5, '本登録と照合の件数';
  reset role;
  assert not exists (select from public.csv_import_upload_chunks where upload_id = v_deleted), '期の削除にチャンクが連動';
  assert not exists (select from public.csv_import_upload_rows where upload_id = v_deleted), '期の削除に中間行が連動';
  assert (select count(*) from public.journal_entries where csv_import_batch_id = v_batch) = 3, '仕訳が全件登録された';
  set constraints all immediate;

  raise exception 'TEST RESULT: ALL PASSED (CSV import chunked upload)';
end;
$test$;
