-- ADR-0021 段階1の定義ダンプを復元した検証DBで、ファイル全体を1回実行する。
-- 成功も失敗も最後の例外でテストデータをロールバックする。
-- 期待する結果は TEST RESULT: ALL PASSED (35/35)。それ以外のエラーは要調査。

do $test$
declare
  v_total integer := 0;
  v_fails text[] := '{}';
  v_company uuid;
  v_other_company uuid;
  v_period uuid;
  v_batch uuid;
  v_debit uuid;
  v_credit uuid;
  v_debit_sub uuid;
  v_credit_sub uuid;
  v_other_parent uuid;
  v_other_sub uuid;
  v_tax_code text := 'compound-test-' || gen_random_uuid()::text;
  v_single uuid := gen_random_uuid();
  v_legacy_valid uuid := gen_random_uuid();
  v_legacy_invalid uuid := gen_random_uuid();
  v_group uuid := gen_random_uuid();
  v_first uuid := gen_random_uuid();
  v_second uuid := gen_random_uuid();
  v_third uuid := gen_random_uuid();
  v_fourth uuid;
  v_entry uuid;
  v_bad_ids uuid[];
  v_ids uuid[];
  v_n integer;
  v_before integer;
  v_error text;
  v_role text;
  v_step text := 'テスト用会社・会計期・科目・中間行の準備';
  c record;
begin
  create function pg_temp.compound_expect_error(
    p_sql text, p_state text, p_message_or_constraint text, p_detail_like text default null
  ) returns text language plpgsql as $f$
  declare
    v_state text;
    v_message text;
    v_constraint text;
    v_detail text;
  begin
    execute p_sql;
    return format('期待 [%s] %s / エラーにならなかった', p_state, p_message_or_constraint);
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text,
      v_constraint = constraint_name, v_detail = pg_exception_detail;
    if v_state = p_state and p_message_or_constraint in (v_message, v_constraint)
       and (p_detail_like is null or coalesce(v_detail, '') like p_detail_like) then
      return null;
    end if;
    return format('期待 [%s] %s / 実際 [%s] %s %s %s',
      p_state, p_message_or_constraint, v_state, v_message, v_constraint, v_detail);
  end;
  $f$;

  -- 異常系は既存行の引き継ぎごと取り消し、後続の検査で同じ行を使えるようにする。
  create function pg_temp.compound_import_fixture(p_company uuid, p_period uuid, p_ids uuid[])
  returns jsonb language plpgsql as $f$
  declare
    v_fixture_batch uuid;
  begin
    v_fixture_batch := public.adopt_legacy_csv_import(p_company, p_period, gen_random_uuid(), p_ids);
    return public.import_staging_entries(p_company, p_period, v_fixture_batch, p_ids, null);
  end;
  $f$;

  insert into public.companies (name, kind) values ('複合仕訳テスト ' || gen_random_uuid(), 'CORPORATION')
  returning id into v_company;
  insert into public.companies (name, kind) values ('別会社テスト ' || gen_random_uuid(), 'CORPORATION')
  returning id into v_other_company;
  insert into public.fiscal_periods (company_id, name, start_date, end_date, is_current)
  values (v_company, '複合仕訳検証期', '2099-01-01', '2099-12-31', false)
  returning id into v_period;
  insert into public.accounts (company_id, code, name, type) values
    (v_company, 'T1', '検証借方', 'ASSET') returning id into v_debit;
  insert into public.accounts (company_id, code, name, type) values
    (v_company, 'T2', '検証貸方', 'REVENUE') returning id into v_credit;
  insert into public.accounts (company_id, code, name, type, parent_id) values
    (v_company, 'T1A', '検証借方補助', 'ASSET', v_debit) returning id into v_debit_sub;
  insert into public.accounts (company_id, code, name, type, parent_id) values
    (v_company, 'T2A', '検証貸方補助', 'REVENUE', v_credit) returning id into v_credit_sub;
  insert into public.accounts (company_id, code, name, type) values
    (v_other_company, 'T1', '別会社の検証借方', 'ASSET') returning id into v_other_parent;
  insert into public.accounts (company_id, code, name, type, parent_id) values
    (v_other_company, 'T1A', '別会社の検証補助', 'ASSET', v_other_parent) returning id into v_other_sub;
  insert into public.tax_codes (id, name, tax_type) values (v_tax_code, '検証税区分', 'NONE');

  -- 既存の未処理行を再現する。共通RPCの補助科目反映は、取込の形式を問わない。
  insert into public.import_staging
    (id, company_id, raw_date, raw_description, raw_debit_amount, raw_credit_amount,
     predicted_account_id, counter_account_id, debit_sub_account_id, credit_sub_account_id, created_at)
  values
    (v_single, v_company, '2099-04-01', '単純仕訳', 41, null, v_debit, v_credit, null, null, null),
    (v_legacy_valid, v_company, '2099-04-01', '既存の補助科目付き', 43, 43,
     v_debit, v_credit, v_debit_sub, v_credit_sub, null),
    (v_legacy_invalid, v_company, '2099-04-01', '既存の親科目相違', 47, 47,
     v_debit, v_credit, v_credit_sub, null, null);

  -- 弥生の複合仕訳を再現する。中間行2・3は同じ元CSV行から分割された明細。
  insert into public.import_staging
    (id, company_id, raw_date, raw_description, raw_debit_amount, raw_credit_amount,
     predicted_account_id, counter_account_id, debit_sub_account_id, debit_tax_code_id,
     entry_group_id, group_seq, group_line_count, source_row)
  values
    (v_first, v_company, '2099-04-01', '', 0, 83, null, v_credit, null, null, v_group, 1, 3, 8),
    (v_second, v_company, '2099-04-01', 'グループの摘要', 52, 0, v_debit, null, v_debit_sub, v_tax_code, v_group, 2, 3, 9),
    (v_third, v_company, '2099-04-01', '個別の摘要', 31, 0, v_debit, null, null, null, v_group, 3, 3, 9);

  v_total := v_total + 1;
  if (select count(*) from public.import_staging where entry_group_id = v_group and created_at = now()) <> 3
     or (select count(*) from public.import_staging where id in (v_single, v_legacy_valid, v_legacy_invalid)
           and entry_group_id is null and source_row is null and created_at is null) <> 3 then
    v_fails := array_append(v_fails, 'A1 取込時刻の既定値と旧形式のNULL');
  end if;

  -- 仕訳の位置はグループの最初の入力位置、明細の順序は group_seq。
  v_step := 'A2〜A10 複合仕訳と単純仕訳の本登録';
  v_ids := array[v_third, v_single, v_second, v_first, v_legacy_valid];
  v_batch := public.adopt_legacy_csv_import(v_company, v_period, gen_random_uuid(), v_ids);
  v_n := (public.import_staging_entries(v_company, v_period, v_batch, v_ids, null)->>'registered_entry_count')::integer;
  v_total := v_total + 1;
  if v_n is distinct from 3 then v_fails := array_append(v_fails, 'A2 混在した5行の戻り値は仕訳3件'); end if;
  v_total := v_total + 1;
  if (select array_agg(description order by reference_number) from public.journal_entries where period_id = v_period)
     is distinct from array['グループの摘要', '単純仕訳', '既存の補助科目付き']
     or (select array_agg(reference_number order by reference_number) from public.journal_entries where period_id = v_period)
     is distinct from array[1, 2, 3] then
    v_fails := array_append(v_fails, 'A3 採番順と最初の空でない摘要');
  end if;
  select id into v_entry from public.journal_entries where period_id = v_period and reference_number = 1;
  v_total := v_total + 1;
  if (select array_agg(side order by line_number) from public.journal_lines where entry_id = v_entry)
       is distinct from array['CREDIT', 'DEBIT', 'DEBIT']
     or (select array_agg(amount order by line_number) from public.journal_lines where entry_id = v_entry)
       is distinct from array[83, 52, 31]::numeric[]
     or (select sum(amount) filter (where side = 'DEBIT') = sum(amount) filter (where side = 'CREDIT')
           from public.journal_lines where entry_id = v_entry) is not true then
    v_fails := array_append(v_fails, 'A4 group_seq順の3明細と貸借一致');
  end if;
  v_total := v_total + 1;
  if (select array_agg(account_id order by line_number) from public.journal_lines where entry_id = v_entry)
       is distinct from array[v_credit, v_debit_sub, v_debit]
     or (select tax_code from public.journal_lines where entry_id = v_entry and line_number = 2)
       is distinct from v_tax_code then
    v_fails := array_append(v_fails, 'A5 複合仕訳の補助科目と税区分');
  end if;
  v_total := v_total + 1;
  if exists (select 1 from public.journal_lines where entry_id = v_entry and description is not null)
     or (select raw_description from public.import_staging where id = v_third) is distinct from '個別の摘要' then
    v_fails := array_append(v_fails, 'A6 行ごとの摘要は中間表に保持');
  end if;
  v_total := v_total + 1;
  if (select array_agg(l.amount order by l.line_number) from public.journal_lines l
        join public.journal_entries e on e.id = l.entry_id where e.period_id = v_period and e.reference_number = 2)
       is distinct from array[41, 41]::numeric[] then
    v_fails := array_append(v_fails, 'A7 単純仕訳の片側金額は従来どおり');
  end if;
  v_total := v_total + 1;
  if (select array_agg(l.account_id order by l.line_number) from public.journal_lines l
        join public.journal_entries e on e.id = l.entry_id where e.period_id = v_period and e.reference_number = 3)
       is distinct from array[v_debit_sub, v_credit_sub] then
    v_fails := array_append(v_fails, 'A8 既存の未処理行の借方・貸方補助科目');
  end if;
  v_total := v_total + 1;
  if (select count(*) from public.import_staging
        where id in (v_first, v_second, v_third, v_single, v_legacy_valid) and is_processed) <> 5 then
    v_fails := array_append(v_fails, 'A9 成功した5行の処理済みフラグ');
  end if;
  v_total := v_total + 1;
  v_error := pg_temp.compound_expect_error(
    format('select pg_temp.compound_import_fixture(%L, %L, %L::uuid[])', v_company, v_period, array[v_legacy_invalid]),
    'P0001', 'INVALID_JOURNAL_LINES', '行番号不明');
  if v_error is not null then v_fails := array_append(v_fails, 'A10 既存の未処理行の親科目不一致: ' || v_error); end if;

  -- 各行の制約を満たす入力でも、グループ全体の条件によって拒否される。
  for c in select * from (values
    ('B1 貸借不一致',       2, 2, 2, 69, 0, 68, '2099-04-01', false, 'DEBIT_CREDIT_MISMATCH', '元CSVの行番号 22'),
    ('B2 日付の相違',       2, 2, 2, 69, 0, 69, '2099-04-02', false, 'INVALID_DATE', '元CSVの行番号 22'),
    ('B3 一部だけを指定',   2, 2, 2, 69, 0, 69, '2099-04-01', true,  'INVALID_STAGING_ROWS', ''),
    ('B4 予定数2と3が混在', 2, 2, 3, 69, 0, 69, '2099-04-01', false, 'INVALID_STAGING_ROWS', '元CSVの行番号 22'),
    ('B5 明細順に欠番',     3, 3, 3, 69, 0, 69, '2099-04-01', false, 'INVALID_STAGING_ROWS', '元CSVの行番号 22'),
    ('B6 両側に金額と科目', 2, 2, 2, 69, 1, 69, '2099-04-01', false, 'INVALID_JOURNAL_LINES', '元CSVの行番号 21'),
    ('B7 両側に金額なし',   2, 2, 2,  0, 0, 69, '2099-04-01', false, 'INVALID_JOURNAL_LINES', '元CSVの行番号 21'),
    ('B8 反対側が負の金額', 2, 2, 2, 69,-1, 69, '2099-04-01', false, 'INVALID_JOURNAL_LINES', '元CSVの行番号 21')
  ) as cases(label, second_seq, first_count, second_count, debit, first_credit, second_credit, second_date,
             only_first_row, err_code, detail_like)
  loop
    v_step := c.label;
    v_group := gen_random_uuid();
    v_first := gen_random_uuid();
    v_second := gen_random_uuid();
    insert into public.import_staging
      (id, company_id, raw_date, raw_description, raw_debit_amount, raw_credit_amount,
       predicted_account_id, counter_account_id, entry_group_id, group_seq, group_line_count, source_row)
    values
      (v_first, v_company, '2099-04-01', c.label, c.debit, c.first_credit,
       case when c.debit > 0 then v_debit end, case when c.first_credit > 0 then v_credit end,
       v_group, 1, c.first_count, 21),
      (v_second, v_company, c.second_date, null, 0, c.second_credit, null, v_credit,
       v_group, c.second_seq, c.second_count, 22);
    v_ids := array[v_second, v_first];
    if c.err_code = 'DEBIT_CREDIT_MISMATCH' then v_bad_ids := v_ids; end if;
    v_total := v_total + 1;
    if c.only_first_row then
      v_batch := public.adopt_legacy_csv_import(v_company, v_period, gen_random_uuid(), v_ids);
      v_error := pg_temp.compound_expect_error(
        format('select public.import_staging_entries(%L, %L, %L, %L::uuid[], null)',
          v_company, v_period, v_batch, array[v_first]), 'P0001', c.err_code, c.detail_like);
    else
      v_error := pg_temp.compound_expect_error(
        format('select pg_temp.compound_import_fixture(%L, %L, %L::uuid[])', v_company, v_period, v_ids),
        'P0001', c.err_code, c.detail_like);
    end if;
    if v_error is not null then v_fails := array_append(v_fails, c.label || ': ' || v_error); end if;
  end loop;

  v_step := 'B9〜B11 欠損グループと別会社の補助科目';
  v_group := gen_random_uuid();
  v_first := gen_random_uuid(); v_second := gen_random_uuid();
  v_third := gen_random_uuid(); v_fourth := gen_random_uuid();
  insert into public.import_staging
    (id, company_id, raw_date, raw_debit_amount, raw_credit_amount,
     predicted_account_id, counter_account_id, entry_group_id, group_seq, group_line_count, source_row)
  values
    (v_first, v_company, '2099-04-01', 71, 0, v_debit, null, v_group, 1, 4, 31),
    (v_second, v_company, '2099-04-01', 0, 71, null, v_credit, v_group, 2, 4, 32),
    (v_third, v_company, '2099-04-01', 17, 0, v_debit, null, v_group, 3, 4, 33),
    (v_fourth, v_company, '2099-04-01', 0, 17, null, v_credit, v_group, 4, 4, 34);
  delete from public.import_staging where id in (v_third, v_fourth);
  v_total := v_total + 1;
  v_error := pg_temp.compound_expect_error(
    format('select pg_temp.compound_import_fixture(%L, %L, %L::uuid[])', v_company, v_period, array[v_first, v_second]),
    'P0001', 'INVALID_STAGING_ROWS', '元CSVの行番号 31');
  if v_error is not null then v_fails := array_append(v_fails, 'B9 貸借が一致したまま2明細が欠損: ' || v_error); end if;
  delete from public.import_staging where id = v_second;
  v_total := v_total + 1;
  v_error := pg_temp.compound_expect_error(
    format('select pg_temp.compound_import_fixture(%L, %L, %L::uuid[])', v_company, v_period, array[v_first]),
    'P0001', 'INVALID_STAGING_ROWS', '元CSVの行番号 31');
  if v_error is not null then v_fails := array_append(v_fails, 'B10 実際の明細が2行未満: ' || v_error); end if;

  v_total := v_total + 1;
  v_error := pg_temp.compound_expect_error(
    format('update public.import_staging set debit_sub_account_id = %L where id = %L', v_other_sub, v_first),
    '23503', 'import_staging_debit_sub_account_id_fkey');
  if v_error is not null then v_fails := array_append(v_fails, 'B11 別会社の補助科目は既存の外部キーが拒否: ' || v_error); end if;

  for c in select * from (values
    ('C1 グループIDだけ', true,  null::integer, null::integer, '23514', 'import_staging_group_fields_check'),
    ('C2 明細順と予定数だけ', false, 1, 2, '23514', 'import_staging_group_fields_check'),
    ('C3 予定数なし', true, 2, null, '23514', 'import_staging_group_fields_check'),
    ('C4 明細順なし', true, null, 2, '23514', 'import_staging_group_fields_check'),
    ('C5 予定が1行', true, 1, 1, '23514', 'import_staging_group_fields_check'),
    ('C6 明細順が0', true, 0, 4, '23514', 'import_staging_group_fields_check'),
    ('C7 明細順が予定数を超える', true, 5, 4, '23514', 'import_staging_group_fields_check'),
    ('C8 明細順の重複', true, 1, 4, '23505', 'import_staging_group_seq_key')
  ) as cases(label, include_group, seq, planned, err_state, constraint_id)
  loop
    v_step := c.label;
    v_total := v_total + 1;
    v_error := pg_temp.compound_expect_error(
      format('insert into public.import_staging (company_id, entry_group_id, group_seq, group_line_count) values (%L,%L,%L,%L)',
        v_company, case when c.include_group then v_group end, c.seq, c.planned),
      c.err_state, c.constraint_id);
    if v_error is not null then v_fails := array_append(v_fails, c.label || ': ' || v_error); end if;
  end loop;

  -- 先に保存できる単純仕訳を渡し、複合仕訳で失敗しても全件が戻ることを確認する。
  v_step := 'D1〜D2 一括本登録の取り消し';
  insert into public.import_staging
    (company_id, raw_date, raw_description, raw_debit_amount, predicted_account_id, counter_account_id)
  values (v_company, '2099-04-01', '取消対象の単純仕訳', 73, v_debit, v_credit) returning id into v_single;
  select count(*) into v_before from public.journal_entries where period_id = v_period;
  v_ids := array[v_single] || v_bad_ids;
  v_total := v_total + 1;
  v_error := pg_temp.compound_expect_error(
    format('select pg_temp.compound_import_fixture(%L, %L, %L::uuid[])', v_company, v_period, v_ids),
    'P0001', 'DEBIT_CREDIT_MISMATCH', '元CSVの行番号 22');
  if v_error is not null then v_fails := array_append(v_fails, 'D1 後続の複合仕訳で失敗: ' || v_error); end if;
  v_total := v_total + 1;
  if (select count(*) from public.journal_entries where period_id = v_period) <> v_before
     or (select count(*) from public.import_staging where id = any(v_ids) and not is_processed) <> 3 then
    v_fails := array_append(v_fails, 'D2 先行した本登録も取り消され全行が未処理');
  end if;

  v_step := 'E1 PUBLIC の実行権限';
  v_total := v_total + 1;
  if exists (
    select 1
      from pg_proc p
      cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
     where p.oid = 'public.import_staging_entries(uuid,uuid,uuid,uuid[],uuid)'::regprocedure
       and a.grantee = 0 and a.privilege_type = 'EXECUTE'
  ) then v_fails := array_append(v_fails, 'E1 PUBLIC に EXECUTE がない'); end if;

  foreach v_role in array array['anon', 'authenticated']
  loop
    v_step := 'E2 ' || v_role || ' による本登録';
    v_group := gen_random_uuid();
    v_first := gen_random_uuid(); v_second := gen_random_uuid();
    insert into public.import_staging
      (id, company_id, raw_date, raw_debit_amount, raw_credit_amount, predicted_account_id, counter_account_id,
       credit_sub_account_id, entry_group_id, group_seq, group_line_count)
    values
      (v_first, v_company, '2099-04-01', 79, 0, v_debit, null, null, v_group, 1, 2),
      (v_second, v_company, '2099-04-01', 0, 79, null, v_credit, v_credit_sub, v_group, 2, 2);
    v_batch := public.adopt_legacy_csv_import(v_company, v_period, gen_random_uuid(), array[v_first, v_second]);
    v_total := v_total + 1;
    begin
      execute format('set local role %I', v_role);
      v_n := (public.import_staging_entries(v_company, v_period, v_batch, array[v_first, v_second], null)->>'registered_entry_count')::integer;
      reset role;
      if v_n is distinct from 1 then
        v_fails := array_append(v_fails, format('E2 %s の戻り値が仕訳1件でない', v_role));
      end if;
    exception when others then
      v_fails := array_append(v_fails, format('E2 %s による本登録: [%s] %s', v_role, sqlstate, sqlerrm));
    end;
  end loop;

  v_step := 'E3 遅延制約の検証';
  v_total := v_total + 1;
  begin
    set constraints all immediate;
  exception when others then
    v_fails := array_append(v_fails, format('E3 遅延制約の検証: [%s] %s', sqlstate, sqlerrm));
  end;

  if cardinality(v_fails) = 0 then
    raise exception 'TEST RESULT: ALL PASSED (%/%)', v_total, v_total;
  end if;
  raise exception 'TEST RESULT: FAILED (%/%)', cardinality(v_fails), v_total
    using detail = array_to_string(v_fails, E'\n');
exception when others then
  if sqlerrm like 'TEST RESULT:%' then
    raise;
  end if;
  raise exception 'TEST RESULT: FAILED (%): [%] %', v_step, sqlstate, sqlerrm;
end;
$test$;
