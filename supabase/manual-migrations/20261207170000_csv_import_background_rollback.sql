-- ADR-0021 段階2を戻す。受付を停止し、処理中の受付がないことを確認してから実行する。
begin;

lock table public.csv_import_background_settings in exclusive mode;

do $rollback$
declare
  v_grant_unschedule boolean;
begin
  if public.read_csv_import_background_enabled() then
    raise exception 'Disable CSV import background registration before rollback';
  end if;
  if not pg_try_advisory_xact_lock(hashtext('stoic.csv_import_worker'), 0) then
    raise exception 'Wait for the CSV import worker before rollback';
  end if;
  if exists (select from public.csv_import_jobs where status in ('QUEUED', 'RUNNING')) then
    raise exception 'Resolve active CSV import jobs before rollback';
  end if;
  if exists (select from pg_catalog.pg_extension where extname = 'pg_cron') then
    if not pg_catalog.has_schema_privilege(current_user, 'cron', 'USAGE WITH GRANT OPTION') then
      raise exception 'Grant option for USAGE on schema cron is required for rollback';
    end if;
    v_grant_unschedule := not pg_catalog.has_function_privilege('csv_import_worker', 'cron.unschedule(text)', 'EXECUTE');
    if v_grant_unschedule then
      if not pg_catalog.has_function_privilege(current_user, 'cron.unschedule(text)', 'EXECUTE WITH GRANT OPTION') then
        raise exception 'EXECUTE on cron.unschedule is unavailable to the worker and cannot be granted for rollback';
      end if;
      execute 'grant execute on function cron.unschedule(text) to csv_import_worker';
    end if;
    execute 'grant usage on schema cron to csv_import_worker';
    execute 'set local role csv_import_worker';
    if exists (select from cron.job where username = current_user and jobname = 'csv-import-worker') then
      if not cron.unschedule('csv-import-worker') then
        raise exception 'Failed to unschedule csv-import-worker';
      end if;
    end if;
    execute 'reset role';
    if v_grant_unschedule then
      execute 'revoke execute on function cron.unschedule(text) from csv_import_worker';
    end if;
    execute 'revoke usage on schema cron from csv_import_worker';
    execute $cron$select cron.unschedule(jobid) from cron.job
      where username = current_user and jobname in ('csv-import-worker-log-cleanup', 'csv-import-upload-cleanup')$cron$;
  end if;
end;
$rollback$;

drop procedure public.csv_import_worker_tick();
drop function public.csv_import_worker_run(uuid), public.csv_import_worker_claim(), public.csv_import_worker_recover();
drop function public.csv_import_worker_holds_lock();
drop function public.csv_import_cleanup_uploads();

drop function public.import_staging_entries(uuid, uuid, uuid, uuid[], uuid);
alter function public.import_staging_entries_internal(uuid, uuid, uuid, uuid[], uuid) rename to import_staging_entries;
grant execute on function public.import_staging_entries(uuid, uuid, uuid, uuid[], uuid) to anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_entry_id uuid;
  v_ref      integer;
begin
  perform validate_journal_lines(p_lines);

  -- 最初に会計期ごとの採番ロックを取る（以降の最大値取得・重複確認・INSERT はロック保持中）
  perform lock_period_for_numbering(p_period_id);

  if p_reference_number is null then
    v_ref := next_reference_number(p_period_id);
  else
    perform check_reference_number(p_period_id, p_reference_number, null);
    v_ref := p_reference_number;
  end if;

  -- 会計期間のチェックは trg_journal_entries_check_period が行う
  insert into journal_entries (period_id, date, description, reference_number, is_opening_balance, supplement, entry_origin)
  values (p_period_id, p_date, p_description, v_ref, false, nullif(p_supplement, ''), 'MANUAL')
  returning id into v_entry_id;

  perform insert_journal_lines(v_entry_id, p_lines);
  perform public.record_journal_entry_version(v_entry_id, 'CREATE');

  return jsonb_build_object('id', v_entry_id, 'reference_number', v_ref);
end;
$$;

CREATE OR REPLACE FUNCTION public.update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL::text, p_expected_updated_at timestamp with time zone DEFAULT NULL::timestamp with time zone) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_period_id        uuid;
  v_locked_period_id uuid;
  v_is_opening       boolean;
  v_updated_at       timestamptz;
begin
  perform validate_journal_lines(p_lines);

  -- ロック順は「採番ロック（会計期ごと）→ 仕訳行」。会計期を特定するための最初の読み取りはロックなしで行う
  select period_id into v_period_id from journal_entries where id = p_entry_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'ENTRY_NOT_FOUND',
      detail = format('entry_id = %s', p_entry_id);
  end if;

  perform lock_period_for_numbering(v_period_id);

  -- 存在確認と同時に行ロックを取り、確認後に他の処理で削除・変更される余地をなくす
  select coalesce(is_opening_balance, false), period_id, updated_at
    into v_is_opening, v_locked_period_id, v_updated_at
    from journal_entries
   where id = p_entry_id
     for update;

  if not found then
    raise exception using errcode = 'P0001', message = 'ENTRY_NOT_FOUND',
      detail = format('entry_id = %s', p_entry_id);
  end if;

  -- 最初の読み取りから仕訳行のロックまでの間に、他の処理が所属期を変えていないか再確認する
  if v_locked_period_id is distinct from v_period_id then
    raise exception using errcode = 'P0001', message = 'ENTRY_PERIOD_CHANGED',
      detail = format('entry_id = %s', p_entry_id);
  end if;

  if v_is_opening then
    raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_EDIT_FORBIDDEN';
  end if;

  if p_expected_updated_at is not null and v_updated_at is distinct from p_expected_updated_at then
    raise exception using errcode = 'P0001', message = 'ENTRY_MODIFIED';
  end if;

  perform check_reference_number(v_period_id, p_reference_number, p_entry_id);

  update journal_entries
     set date             = p_date,
         description      = p_description,
         reference_number = coalesce(p_reference_number, reference_number),
         supplement       = case when p_supplement is null then supplement else nullif(p_supplement, '') end
   where id = p_entry_id;

  if not found then
    raise exception using errcode = 'P0001', message = 'ENTRY_NOT_FOUND',
      detail = format('entry_id = %s', p_entry_id);
  end if;

  delete from journal_lines where entry_id = p_entry_id;

  perform insert_journal_lines(p_entry_id, p_lines);
  perform public.record_journal_entry_version(p_entry_id, 'UPDATE');
end;
$$;

CREATE OR REPLACE FUNCTION public.stage_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_rows jsonb, p_confirmed_batch_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
declare
  v_duplicate_id uuid;
  v_staging_count integer;
  v_distinct_source_count integer;
  v_invalid_source boolean;
begin
  if p_batch_id is null or p_hash is null or p_hash !~ '^[0-9a-f]{64}$'
     or p_source_row_count is null or p_source_row_count <= 0
     or p_skipped_rows is null or coalesce(array_ndims(p_skipped_rows), 1) <> 1
     or jsonb_typeof(p_rows) is distinct from 'array' then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  if jsonb_array_length(p_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;

  if not exists (select 1 from public.fiscal_periods where id = p_period_id and company_id = p_company_id) then
    raise exception using errcode = 'P0001', message = 'COMPANY_MISMATCH';
  end if;
  perform public.lock_period_for_numbering(p_period_id);
  perform public.lock_csv_import_hash(p_company_id, p_hash);
  perform public.period_assert_open(p_period_id);

  if exists (select 1 from public.csv_import_batches where id = p_batch_id) then
    if exists (select 1 from public.csv_import_batches where id = p_batch_id and company_id = p_company_id
      and period_id = p_period_id and file_hash = p_hash) then
      return p_batch_id;
    end if;
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;

  select (public.find_csv_import_duplicate(p_company_id, p_hash)->>'id')::uuid into v_duplicate_id;
  if v_duplicate_id is distinct from p_confirmed_batch_id then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_CONFIRM_DUPLICATE';
  end if;

  select count(*), count(distinct r.source_row),
         bool_or(r.source_row is null or r.source_row <= 0 or r.source_row = any(p_skipped_rows))
    into v_staging_count, v_distinct_source_count, v_invalid_source
    from jsonb_to_recordset(p_rows) as r(source_row integer);
  if v_invalid_source
     or exists (select 1 from unnest(p_skipped_rows) as n where n is null or n <= 0)
     or (select count(distinct n) from unnest(p_skipped_rows) as n) <> cardinality(p_skipped_rows)
     or v_distinct_source_count + cardinality(p_skipped_rows) <> p_source_row_count then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;

  insert into public.csv_import_batches
    (id, company_id, period_id, file_hash, source_row_count, staging_row_count, parser_skipped_rows, confirmed_batch_id)
  values (p_batch_id, p_company_id, p_period_id, p_hash, p_source_row_count, v_staging_count, p_skipped_rows, p_confirmed_batch_id);

  insert into public.import_staging
    (company_id, csv_import_batch_id, entry_group_id, group_seq, group_line_count, source_row,
     raw_date, raw_debit_account, raw_debit_sub_account, raw_debit_tax_code, raw_debit_amount,
     raw_credit_account, raw_credit_sub_account, raw_credit_tax_code, raw_credit_amount, raw_description,
     predicted_account_id, debit_sub_account_id, debit_tax_code_id, counter_account_id, credit_sub_account_id,
     credit_tax_code_id, parse_warnings, is_processed)
  select p_company_id, p_batch_id, r.entry_group_id, r.group_seq, r.group_line_count, r.source_row,
     r.raw_date, r.raw_debit_account, r.raw_debit_sub_account, r.raw_debit_tax_code, r.raw_debit_amount,
     r.raw_credit_account, r.raw_credit_sub_account, r.raw_credit_tax_code, r.raw_credit_amount, r.raw_description,
     r.predicted_account_id, r.debit_sub_account_id, r.debit_tax_code_id, r.counter_account_id, r.credit_sub_account_id,
     r.credit_tax_code_id, r.parse_warnings, false
  from jsonb_populate_recordset(null::public.import_staging, p_rows) r;

  if exists (select s.source_row from public.import_staging s
    where s.company_id = p_company_id and s.csv_import_batch_id = p_batch_id
    group by s.source_row
    having count(distinct (s.entry_group_id is not null, coalesce(s.entry_group_id, s.id))) > 1) then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  return p_batch_id;
exception when others then
  if sqlerrm in ('INVALID_CSV_IMPORT_BATCH', 'COMPANY_MISMATCH', 'CSV_IMPORT_CONFIRM_DUPLICATE',
    'CSV_IMPORT_ISOLATION_REQUIRED', 'PERIOD_CLOSED') then
    raise exception using errcode = 'P0001', message = sqlerrm;
  end if;
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$_$;

CREATE OR REPLACE FUNCTION public.adopt_legacy_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_count integer;
begin
  if p_batch_id is null or coalesce(cardinality(p_staging_ids), 0) = 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;
  if not exists (select 1 from public.fiscal_periods where id = p_period_id and company_id = p_company_id) then
    raise exception using errcode = 'P0001', message = 'COMPANY_MISMATCH';
  end if;
  select count(*) into v_count from (
    select s.id from public.import_staging s where s.id = any(p_staging_ids) and s.company_id = p_company_id
      and s.csv_import_batch_id is null and s.is_processed is not true order by s.id for update
  ) locked;
  if v_count <> cardinality(p_staging_ids) or exists (
    select 1 from public.import_staging picked join public.import_staging companion
      on companion.entry_group_id = picked.entry_group_id
    where picked.id = any(p_staging_ids) and (companion.company_id <> p_company_id
      or companion.is_processed is true or (companion.id = any(p_staging_ids)) is not true)
  ) then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;
  perform public.lock_period_for_numbering(p_period_id);
  perform public.period_assert_open(p_period_id);
  insert into public.csv_import_batches (id, company_id, period_id, staging_row_count)
    values (p_batch_id, p_company_id, p_period_id, v_count);
  update public.import_staging set csv_import_batch_id = p_batch_id
    where id = any(p_staging_ids) and company_id = p_company_id;
  return p_batch_id;
exception when others then
  if sqlerrm in ('INVALID_STAGING_ROWS', 'COMPANY_MISMATCH', 'PERIOD_CLOSED') then
    raise exception using errcode = 'P0001', message = sqlerrm;
  end if;
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$$;

CREATE OR REPLACE FUNCTION public.lock_csv_import_upload_target(p_company_id uuid, p_period_id uuid, p_hash text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_company_id uuid;
begin
  perform public.lock_period_for_numbering(p_period_id);
  perform public.lock_csv_import_hash(p_company_id, p_hash);
  select company_id into v_company_id from public.fiscal_periods where id = p_period_id for share;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND';
  end if;
  if v_company_id is distinct from p_company_id then
    raise exception using errcode = 'P0001', message = 'COMPANY_MISMATCH';
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION public.discard_csv_import_batch(p_company_id uuid, p_batch_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_batch public.csv_import_batches%rowtype;
begin
  select * into v_batch from public.csv_import_batches
    where id = p_batch_id and company_id = p_company_id for no key update;
  if not found then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_FOUND';
  end if;
  if v_batch.committed_at is not null then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_PENDING';
  end if;

  perform s.id from public.import_staging s
    where s.company_id = p_company_id and s.csv_import_batch_id = p_batch_id order by s.id for update;
  perform public.lock_period_for_numbering(v_batch.period_id);
  if v_batch.file_hash is not null then
    perform public.lock_csv_import_hash(p_company_id, v_batch.file_hash);
  end if;
  delete from public.import_staging where company_id = p_company_id and csv_import_batch_id = p_batch_id;
  delete from public.csv_import_batches where company_id = p_company_id and id = p_batch_id;
end;
$$;

CREATE OR REPLACE FUNCTION public.exclude_csv_import_entry(p_company_id uuid, p_batch_id uuid, p_staging_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_batch public.csv_import_batches%rowtype;
  v_group_id uuid;
  v_now timestamptz := clock_timestamp();
begin
  select * into v_batch from public.csv_import_batches
    where id = p_batch_id and company_id = p_company_id for no key update;
  if not found or v_batch.committed_at is not null then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_PENDING';
  end if;
  select entry_group_id into v_group_id from public.import_staging
    where id = p_staging_id and csv_import_batch_id = p_batch_id and company_id = p_company_id and is_processed is not true;
  if not found then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;
  perform s.id from public.import_staging s where s.company_id = p_company_id and s.csv_import_batch_id = p_batch_id
    and (s.id = p_staging_id or s.entry_group_id = v_group_id) order by s.id for update;
  perform public.lock_period_for_numbering(v_batch.period_id);
  perform public.period_assert_open(v_batch.period_id);
  update public.import_staging set csv_import_excluded_at = v_now, is_processed = true
    where company_id = p_company_id and csv_import_batch_id = p_batch_id and is_processed is not true
      and (id = p_staging_id or entry_group_id = v_group_id);
exception when others then
  if sqlerrm in ('CSV_IMPORT_BATCH_NOT_PENDING', 'INVALID_STAGING_ROWS', 'PERIOD_CLOSED') then
    raise exception using errcode = 'P0001', message = sqlerrm;
  end if;
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$$;

drop function public.edit_csv_import_staging_row(uuid, uuid, uuid, jsonb);
drop function public.cancel_csv_import_job(uuid, uuid), public.read_csv_import_jobs(uuid, uuid, uuid);
drop function public.enqueue_csv_import_job(uuid, uuid, uuid, uuid[], uuid, bigint, uuid);
drop function public.csv_import_enqueue_internal(uuid, uuid, uuid, uuid[], uuid, bigint, uuid, boolean);
drop function public.csv_import_existing_request(uuid, uuid, uuid, uuid[], uuid, bigint, uuid);
drop function public.read_csv_import_staging_revision(uuid, uuid), public.read_csv_import_background_enabled();
drop function public.csv_import_job_result(public.csv_import_jobs), public.csv_import_assert_write_allowed(uuid, uuid);
drop table public.csv_import_jobs, public.csv_import_background_settings;
drop index public.csv_import_uploads_cleanup_idx;
alter table public.csv_import_batches drop column staging_revision;

grant update (raw_debit_amount, raw_credit_amount, predicted_account_id, counter_account_id,
  debit_sub_account_id, credit_sub_account_id, debit_tax_code_id, credit_tax_code_id)
  on public.import_staging to anon, authenticated;
revoke usage on schema public from csv_import_worker;
drop role csv_import_worker;

commit;
