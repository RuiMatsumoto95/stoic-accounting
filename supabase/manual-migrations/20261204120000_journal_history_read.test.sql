do $test$
declare
  v_company_a uuid := gen_random_uuid();
  v_company_b uuid := gen_random_uuid();
  v_period uuid := gen_random_uuid();
  v_entry uuid := gen_random_uuid();
  v_other uuid := gen_random_uuid();
  v_role text;
  v_case record;
  v_error text;
  v_versions bigint[];
  v_page bigint[];
  v_after bigint;
begin
  insert into public.journal_entry_versions (entry_id, company_id, period_id, version_no, op, snapshot)
  select v_entry, v_company_a, v_period, n,
    case n when 1 then 'BASELINE' when 1002 then 'DELETE' else 'UPDATE' end,
    jsonb_build_object('entry', jsonb_build_object(
      'date', case n when 1 then '2099-01-03' else '2099-02-07' end,
      'reference_number', case n when 1 then 51 else 82 end,
      'description', case n when 1 then '移行時の摘要' else '新版の摘要' end,
      'supplement', case n when 1 then '補足%' || chr(92) || '_' else '' end,
      'created_at', '2099-02-08T02:00:00Z'),
      'lines', jsonb_build_array(
        jsonb_build_object('line_number', 1, 'side', 'DEBIT', 'amount', 100),
        jsonb_build_object('line_number', 2, 'side', 'CREDIT', 'amount', 100)))
  from generate_series(1, 1002) n;

  insert into public.journal_entry_versions (entry_id, company_id, period_id, version_no, op, snapshot)
  select v_other, v_company_b, v_period, 1, 'CREATE', snapshot
  from public.journal_entry_versions where entry_id = v_entry and version_no = 1;

  foreach v_role in array array['anon', 'authenticated'] loop
    execute format('set local role %I', v_role);

    begin
      perform 1 from public.journal_entry_versions limit 1;
      raise exception '直接SELECTが成功しました (%)', v_role;
    exception when insufficient_privilege then null;
    end;

    if exists (select 1 from public.search_journal_entry_histories(v_company_a, v_other))
       or exists (select 1 from public.get_journal_entry_history(v_company_a, v_other))
       or not exists (select 1 from public.get_journal_entry_history(v_company_b, v_other)) then
      raise exception '指定会社の照合に失敗しました (%)', v_role;
    end if;

    for v_case in
      select * from (values
        (v_entry, null::date, null::date, null::integer, null::text),
        (null, date '2099-01-03', date '2099-01-03', null, null),
        (null, date '2099-02-07', date '2099-02-07', null, null),
        (null, null, null, 51, null),
        (null, null, null, null, '新版の摘要'),
        (null, null, null, null, '補足%' || chr(92) || '_')
      ) as c(entry_id, date_from, date_to, reference_number, keyword)
    loop
      if (select count(*) from public.search_journal_entry_histories(v_company_a,
            v_case.entry_id, v_case.date_from, v_case.date_to, v_case.reference_number, v_case.keyword)
          where entry_id = v_entry and version_count = 1002 and total_count = 1
            and last_op = 'DELETE' and date = '2099-02-07' and reference_number = 82) <> 1 then
        raise exception '検索条件の結果が一致しません (%)', v_role;
      end if;
    end loop;

    if exists (select 1 from public.search_journal_entry_histories(v_company_a,
          p_date_from => '2099-01-03', p_date_to => '2099-01-03', p_keyword => '新版の摘要'))
       or exists (select 1 from public.search_journal_entry_histories(v_company_a, p_keyword => '摘要_')) then
      raise exception '同じ版の条件またはリテラル検索に失敗しました (%)', v_role;
    end if;

    if not exists (select 1 from public.get_journal_entry_history(v_company_a, v_entry, 0, 1)
                   where version_no = 1 and op = 'BASELINE' and jsonb_array_length(snapshot -> 'lines') = 2)
       or not exists (select 1 from public.get_journal_entry_history(v_company_a, v_entry, 1001, 1)
                   where version_no = 1002 and op = 'DELETE' and jsonb_array_length(snapshot -> 'lines') = 2) then
      raise exception '移行版と削除版の読み取りに失敗しました (%)', v_role;
    end if;

    v_after := 0;
    v_versions := array[]::bigint[];
    loop
      select array(select h.version_no
        from public.get_journal_entry_history(v_company_a, v_entry, v_after, 500) h) into v_page;
      exit when cardinality(v_page) = 0;
      if v_page[1] <= v_after then
        raise exception 'ページの開始位置が進みません (%)', v_role;
      end if;
      v_versions := v_versions || v_page;
      v_after := v_page[cardinality(v_page)];
    end loop;
    if v_versions <> array(select n::bigint from generate_series(1, 1002) n) then
      raise exception '版の欠落・重複または順序の異常 (%)', v_role;
    end if;

    for v_case in
      select * from (values
        ('search', 201, 0, 'INVALID_JOURNAL_HISTORY_PAGE'),
        ('search', 0, 0, 'INVALID_JOURNAL_HISTORY_PAGE'),
        ('search', null, 0, 'INVALID_JOURNAL_HISTORY_PAGE'),
        ('search', 50, -1, 'INVALID_JOURNAL_HISTORY_PAGE'),
        ('detail', 501, 0, 'INVALID_JOURNAL_HISTORY_PAGE'),
        ('detail', 200, -1, 'INVALID_JOURNAL_HISTORY_PAGE'),
        ('empty', 50, 0, 'JOURNAL_HISTORY_FILTER_REQUIRED'),
        ('dates', 50, 0, 'INVALID_JOURNAL_HISTORY_DATES'),
        ('company', 50, 0, 'INVALID_COMPANY'),
        ('entry', 50, 0, 'INVALID_JOURNAL_HISTORY_ID'),
        ('reference', 50, 0, 'INVALID_REFERENCE_NUMBER')
      ) as c(kind, page_size, start_no, expected)
    loop
      v_error := null;
      begin
        case v_case.kind
          when 'search' then perform 1 from public.search_journal_entry_histories(v_company_a, v_entry, p_limit => v_case.page_size, p_offset => v_case.start_no);
          when 'detail' then perform 1 from public.get_journal_entry_history(v_company_a, v_entry, v_case.start_no, v_case.page_size);
          when 'empty' then perform 1 from public.search_journal_entry_histories(v_company_a, p_keyword => ' ');
          when 'dates' then perform 1 from public.search_journal_entry_histories(v_company_a, p_date_from => '2099-02-07', p_date_to => '2099-01-03');
          when 'company' then perform 1 from public.search_journal_entry_histories(null, v_entry);
          when 'entry' then perform 1 from public.get_journal_entry_history(v_company_a, null);
          when 'reference' then perform 1 from public.search_journal_entry_histories(v_company_a, p_reference_number => -1);
        end case;
      exception when sqlstate 'P0001' then
        get stacked diagnostics v_error = message_text;
      end;
      if v_error is distinct from v_case.expected then
        raise exception '不正引数の結果が異なります (%, %, %)', v_role, v_case.kind, v_error;
      end if;
    end loop;
    reset role;
  end loop;

  if has_function_privilege('service_role', 'public.search_journal_entry_histories(uuid,uuid,date,date,integer,text,integer,integer)', 'execute')
     or has_function_privilege('service_role', 'public.get_journal_entry_history(uuid,uuid,bigint,integer)', 'execute') then
    raise exception 'service_role に不要な実行権限があります';
  end if;
  raise exception 'TEST RESULT: ALL PASSED (仕訳履歴の読み取り)';
end;
$test$;
