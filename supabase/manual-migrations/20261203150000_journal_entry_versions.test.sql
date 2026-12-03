-- 段階1の適用後に、ファイル全体を1回で実行する。期待結果は TEST RESULT: ALL PASSED。
-- 一時的なトリガーの無効化を含むため、検証DBで postgres として実行する。
-- 最後の意図的な例外で、全データと一時的な定義変更を取り消す。
do $test$
declare
  v_company uuid;
  v_other_company uuid;
  v_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_legacy uuid;
  v_opening uuid;
  v_entry uuid;
  v_single uuid;
  v_compound uuid;
  v_stage_single uuid := gen_random_uuid();
  v_stage_debit uuid := gen_random_uuid();
  v_stage_credit uuid := gen_random_uuid();
  v_stage_good uuid := gen_random_uuid();
  v_stage_bad uuid := gen_random_uuid();
  v_group uuid := gen_random_uuid();
  v_lines jsonb;
  v_expanded jsonb;
  v_snapshot jsonb;
  v_single_snapshot jsonb;
  v_compound_snapshot jsonb;
  v_entry_snapshot jsonb;
  v_created_at timestamptz;
  v_before_insert timestamptz;
  v_updated_at timestamptz;
  v_imported integer;
  v_role text;
  v_privilege text;
begin
  create function pg_temp.journal_snapshot(p_id uuid) returns jsonb
  language sql stable as $helper$
    select jsonb_build_object('entry', to_jsonb(e), 'lines', (
      select jsonb_agg(to_jsonb(l) order by l.line_number, l.id)
      from public.journal_lines l where l.entry_id = e.id
    )) from public.journal_entries e where e.id = p_id;
  $helper$;

  create function pg_temp.expect_journal_version(p_id uuid, p_no bigint, p_op text, p_snapshot jsonb) returns void
  language plpgsql as $helper$
  begin
    if p_snapshot is null or not exists (
      select 1 from public.journal_entry_versions
      where entry_id = p_id and version_no = p_no and op = p_op and snapshot = p_snapshot
        and company_id = (p_snapshot->'entry'->>'company_id')::uuid
        and period_id = (p_snapshot->'entry'->>'period_id')::uuid
        and (p_snapshot->'entry'->>'id')::uuid = p_id
    ) or (select count(*) from public.journal_entry_versions where entry_id = p_id) <> p_no then
      raise exception '履歴の件数・番号・種別・スナップショットの不一致 (% / % / %)', p_id, p_no, p_op;
    end if;
  end;
  $helper$;

  create function pg_temp.expect_journal_error(p_sql text, p_message text) returns void
  language plpgsql as $helper$
  begin
    execute p_sql;
    raise exception '期待したエラーが発生しなかった (%)', p_message;
  exception when sqlstate 'P0001' then
    if sqlerrm <> p_message then raise; end if;
  end;
  $helper$;

  select (public.create_company('仕訳履歴 ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT',
    '2099-01-01', '2099-12-31')->>'company_id')::uuid into v_company;
  insert into public.companies (name, kind) values ('別会社 ' || gen_random_uuid(), 'CORPORATION') returning id into v_other_company;
  select id into strict v_period from public.fiscal_periods where company_id = v_company;
  select id into strict v_debit from public.accounts where company_id = v_company and code = '100';
  select id into strict v_credit from public.accounts where company_id = v_company and code = '101';

  v_lines := jsonb_build_array(
    jsonb_build_object('side', 'DEBIT', 'account_id', v_debit, 'amount', '123.45'),
    jsonb_build_object('side', 'CREDIT', 'account_id', v_credit, 'amount', '123.45')
  );
  v_expanded := jsonb_build_array(
    jsonb_build_object('side', 'DEBIT', 'account_id', v_debit, 'amount', '100.25', 'tax_code', 'NONE'),
    jsonb_build_object('side', 'DEBIT', 'account_id', v_credit, 'amount', '50.75'),
    jsonb_build_object('side', 'CREDIT', 'account_id', v_credit, 'amount', '151.00')
  );

  -- 移行前に存在したNULLを再現。貸借を検査してからトリガーを復元する。
  alter table public.journal_entries disable trigger trg_journal_entries_created_at;
  insert into public.journal_entries (period_id, date, description, created_at)
  values (v_period, '2099-03-01', '旧仕訳', null) returning id into v_legacy;
  perform public.insert_journal_lines(v_legacy, v_lines);
  set constraints all immediate;
  alter table public.journal_entries enable trigger trg_journal_entries_created_at;
  set constraints all deferred;

  -- 新規の入力日時は呼び出し側の指定を使わず、旧アプリの直接書き込みも維持する。
  v_before_insert := clock_timestamp();
  set local role anon;
  insert into public.journal_entries (period_id, date, description, created_at, is_opening_balance)
  values (v_period, '2099-03-01', '旧アプリによる登録', '2000-01-01', true)
  returning id into v_opening;
  perform public.insert_journal_lines(v_opening, v_lines);
  update public.journal_entries set description = '旧アプリによる変更' where id = v_opening;
  reset role;
  if not exists (select 1 from public.journal_entries where id = v_opening and created_at between v_before_insert and clock_timestamp())
     or not exists (select 1 from public.journal_entry_logs where entry_id = v_opening and action = 'UPDATE')
     or exists (select 1 from public.journal_entry_versions where entry_id = v_opening) then
    raise exception '旧経路の書き込み・旧ログ・入力日時';
  end if;

  v_before_insert := clock_timestamp();
  set local role anon;
  v_entry := (public.create_journal_entry(v_period, '2099-03-02', '新規', 10, v_lines, '補足')->>'id')::uuid;
  reset role;
  v_snapshot := pg_temp.journal_snapshot(v_entry);
  v_created_at := (v_snapshot->'entry'->>'created_at')::timestamptz;
  perform pg_temp.expect_journal_version(v_entry, 1, 'CREATE', v_snapshot);
  if (v_created_at between v_before_insert and clock_timestamp()) is not true
     or v_snapshot->'entry'->>'description' is distinct from '新規'
     or v_snapshot->'entry'->>'supplement' is distinct from '補足'
     or exists (select 1 from public.journal_entry_logs where entry_id = v_entry) then
    raise exception '新規のヘッダー、入力日時または旧ログ';
  end if;

  -- 行内編集は版引数を省略し、複合仕訳に置き換える。
  set local role anon;
  perform public.update_journal_entry(v_entry, '2099-03-03', '行内編集', 11, v_expanded);
  reset role;
  v_snapshot := pg_temp.journal_snapshot(v_entry);
  perform pg_temp.expect_journal_version(v_entry, 2, 'UPDATE', v_snapshot);
  if (select jsonb_agg(jsonb_build_array(l->'line_number', l->'side', l->'account_id', l->'amount', l->'tax_code') order by ord)
      from jsonb_array_elements(v_snapshot->'lines') with ordinality as items(l, ord)) is distinct from
     jsonb_build_array(jsonb_build_array(1, 'DEBIT', v_debit, 100.25, 'NONE'),
                       jsonb_build_array(2, 'DEBIT', v_credit, 50.75, null),
                       jsonb_build_array(3, 'CREDIT', v_credit, 151.00, null))
     or (v_snapshot->'entry'->>'reference_number')::integer is distinct from 11 then
    raise exception '行内編集の明細値・順序・伝票番号';
  end if;

  -- 元帳編集は最新の版を指定して保存し、古い版では0件。
  select updated_at into strict v_updated_at from public.journal_entries where id = v_entry;
  set local role authenticated;
  perform public.update_journal_entry(v_entry, '2099-03-04', '元帳編集', null, v_lines, null, v_updated_at);
  reset role;
  v_snapshot := pg_temp.journal_snapshot(v_entry);
  perform pg_temp.expect_journal_version(v_entry, 3, 'UPDATE', v_snapshot);
  if ((v_snapshot->'entry'->>'updated_at')::timestamptz > v_updated_at) is not true
     or (select count(*) from public.journal_entry_logs where entry_id = v_entry and action = 'UPDATE') <> 2
     or not exists (select 1 from public.journal_entry_logs where entry_id = v_entry and action = 'UPDATE'
                    and before_data->'entry'->>'description' = '行内編集' and jsonb_array_length(before_data->'lines') = 3) then
    raise exception '元帳編集の版照合または従来の変更前ログ';
  end if;
  perform pg_temp.expect_journal_error(format('select public.update_journal_entry(%L, %L, %L, null, %L, null, %L)',
    v_entry, '2099-03-05', '古い版', v_lines, v_updated_at), 'ENTRY_MODIFIED');
  perform pg_temp.expect_journal_error(format('select public.update_journal_entry(%L, %L, %L, null, %L)',
    v_entry, '2099-03-05', '明細不足', '[]'), 'INVALID_JOURNAL_LINES');
  perform pg_temp.expect_journal_version(v_entry, 3, 'UPDATE', v_snapshot);

  -- 一括変更。会社が違う場合は対象外。同じIDを指定しても各仕訳1件だけ記録する。
  set local role anon;
  perform public.bulk_update_journal_entries(v_other_company, array[v_entry], null, '対象外');
  perform public.bulk_update_journal_entries(v_company, array[v_legacy, v_entry, v_entry], '2099-03-06', '一括変更');
  reset role;
  v_entry_snapshot := pg_temp.journal_snapshot(v_entry);
  perform pg_temp.expect_journal_version(v_entry, 4, 'BULK_UPDATE', v_entry_snapshot);
  perform pg_temp.expect_journal_version(v_legacy, 1, 'BULK_UPDATE', pg_temp.journal_snapshot(v_legacy));
  if v_entry_snapshot->'entry'->>'date' is distinct from '2099-03-06'
     or v_entry_snapshot->'entry'->>'description' is distinct from '一括変更'
     or v_entry_snapshot->'lines' is distinct from v_snapshot->'lines'
     or (select created_at from public.journal_entries where id = v_legacy) is not null
     or exists (select 1 from public.journal_entry_versions where entry_id = v_legacy and snapshot->'entry'->'created_at' is distinct from 'null'::jsonb) then
    raise exception '一括変更後のヘッダー・全明細または既存NULLの保持';
  end if;

  perform pg_temp.expect_journal_error(format('update public.journal_entries set created_at = null where id = %L', v_entry),
    'JOURNAL_CREATED_AT_IMMUTABLE');
  perform pg_temp.expect_journal_error(format('update public.journal_entries set created_at = clock_timestamp() where id = %L', v_legacy),
    'JOURNAL_CREATED_AT_IMMUTABLE');
  perform pg_temp.expect_journal_error(format('select public.bulk_update_journal_entries(%L, array[%L,%L]::uuid[], %L)',
    v_company, v_entry, v_legacy, '2100-01-01'), 'OUT_OF_PERIOD');
  perform pg_temp.expect_journal_error(format('select public.bulk_delete_journal_entries(%L, array[%L,%L]::uuid[])',
    v_company, v_entry, v_opening), 'OPENING_BALANCE_EDIT_FORBIDDEN');
  perform pg_temp.expect_journal_version(v_entry, 4, 'BULK_UPDATE', v_entry_snapshot);

  set local role anon;
  perform public.bulk_delete_journal_entries(v_company, array[v_entry]);
  reset role;
  perform pg_temp.expect_journal_version(v_entry, 5, 'DELETE', v_entry_snapshot);
  if exists (select 1 from public.journal_entries where id = v_entry)
     or exists (select 1 from public.journal_lines where entry_id = v_entry)
     or (select count(*) from public.journal_entry_logs where entry_id = v_entry and action = 'DELETE') <> 1
     or exists (select 1 from public.journal_entry_versions where entry_id = v_entry
                and (snapshot->'entry'->>'created_at')::timestamptz is distinct from v_created_at) then
    raise exception '単票削除・連鎖削除・旧ログ・全版での当初入力日時';
  end if;

  insert into public.import_staging (id, company_id, raw_date, raw_debit_amount, raw_credit_amount,
    raw_description, predicted_account_id, counter_account_id, entry_group_id, group_seq, group_line_count)
  values
    (v_stage_single, v_company, '2099-03-07', 41, null, 'CSV単純', v_debit, v_credit, null, null, null),
    (v_stage_credit, v_company, '2099-03-07', null, 83, 'CSV複合', null, v_credit, v_group, 1, 2),
    (v_stage_debit, v_company, '2099-03-07', 83, null, '', v_debit, null, v_group, 2, 2),
    (v_stage_good, v_company, '2099-03-07', 11, null, 'CSV失敗時の先行行', v_debit, v_credit, null, null, null),
    (v_stage_bad, v_company, '不正な日付', 11, null, 'CSV失敗時の後続行', v_debit, v_credit, null, null, null);

  v_before_insert := clock_timestamp();
  set local role authenticated;
  v_imported := public.import_staging_entries(v_period, array[v_stage_single, v_stage_debit, v_stage_credit]);
  reset role;
  if v_imported is distinct from 2 then raise exception 'CSV本登録の件数'; end if;
  select id into strict v_single from public.journal_entries where period_id = v_period and description = 'CSV単純';
  select id into strict v_compound from public.journal_entries where period_id = v_period and description = 'CSV複合';
  v_single_snapshot := pg_temp.journal_snapshot(v_single);
  v_compound_snapshot := pg_temp.journal_snapshot(v_compound);
  perform pg_temp.expect_journal_version(v_single, 1, 'CSV_IMPORT', v_single_snapshot);
  perform pg_temp.expect_journal_version(v_compound, 1, 'CSV_IMPORT', v_compound_snapshot);
  if ((v_single_snapshot->'entry'->>'created_at')::timestamptz between v_before_insert and clock_timestamp()) is not true
     or ((v_compound_snapshot->'entry'->>'created_at')::timestamptz between v_before_insert and clock_timestamp()) is not true
     or v_single_snapshot->'lines'->0->>'side' is distinct from 'DEBIT'
     or v_compound_snapshot->'lines'->0->>'side' is distinct from 'CREDIT'
     or (v_compound_snapshot->'lines'->1->>'amount')::numeric is distinct from 83 then
    raise exception 'CSV取込の実入力日時または明細順・明細値';
  end if;

  perform pg_temp.expect_journal_error(format('select public.import_staging_entries(%L, array[%L,%L]::uuid[])',
    v_period, v_stage_good, v_stage_bad), 'INVALID_DATE');
  if exists (select 1 from public.journal_entries where period_id = v_period and description like 'CSV失敗時%')
     or exists (select 1 from public.journal_entry_versions where period_id = v_period and snapshot->'entry'->>'description' like 'CSV失敗時%')
     or exists (select 1 from public.import_staging where id in (v_stage_good, v_stage_bad) and is_processed) then
    raise exception 'CSV全体失敗で仕訳・版・中間表が残った';
  end if;

  set local role authenticated;
  perform public.bulk_delete_journal_entries(v_company, array[v_compound, v_single]);
  reset role;
  perform pg_temp.expect_journal_version(v_single, 2, 'DELETE', v_single_snapshot);
  perform pg_temp.expect_journal_version(v_compound, 2, 'DELETE', v_compound_snapshot);
  if exists (select 1 from public.journal_lines where entry_id in (v_single, v_compound)) then
    raise exception '一括削除の連鎖削除';
  end if;

  -- 確定期の削除は、先に追加した削除版も取り消す。INSERT・DELETEの遅延検査を先に実行する。
  set local role anon;
  delete from public.journal_entries where id = v_opening;
  reset role;
  set constraints all immediate;
  perform public.close_fiscal_period(v_period);
  perform pg_temp.expect_journal_error(format('select public.bulk_delete_journal_entries(%L, array[%L]::uuid[])',
    v_company, v_legacy), 'PERIOD_CLOSED');
  perform pg_temp.expect_journal_version(v_legacy, 1, 'BULK_UPDATE', pg_temp.journal_snapshot(v_legacy));
  if not exists (select 1 from public.journal_entry_logs where entry_id = v_opening and action = 'DELETE')
     or exists (select 1 from public.journal_entry_versions where entry_id = v_opening or (period_id = v_period and op = 'BASELINE')) then
    raise exception '段階1での旧経路またはBASELINEの扱い';
  end if;

  if not (select relrowsecurity from pg_class where oid = 'public.journal_entry_versions'::regclass) then
    raise exception '新履歴表でRLSが無効';
  end if;
  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    foreach v_privilege in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN'] loop
      if has_table_privilege(v_role, 'public.journal_entry_versions', v_privilege) then
        raise exception '新履歴表に不要な権限 (% / %)', v_role, v_privilege;
      end if;
    end loop;
    if has_function_privilege(v_role, 'public.record_journal_entry_version(uuid,text)', 'EXECUTE') then
      raise exception '内部の履歴記録関数に不要な権限 (%)', v_role;
    end if;
  end loop;

  raise exception 'TEST RESULT: ALL PASSED (仕訳の履歴 段階1)';
end;
$test$;
