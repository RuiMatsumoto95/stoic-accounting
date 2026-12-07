-- ADR-0021 段階2、1回目。受付は無効のまま、旧アプリの中間行更新を維持する。
begin;

alter table public.csv_import_batches
  add column staging_revision bigint not null default 0 check (staging_revision >= 0);

create table public.csv_import_background_settings (
  singleton boolean primary key default true check (singleton),
  csv_import_background_enabled boolean not null default false,
  direct_staging_updates_revoked boolean not null default false,
  constraint csv_import_background_cutover_check
    check (not csv_import_background_enabled or direct_staging_updates_revoked)
);

insert into public.csv_import_background_settings default values;

create table public.csv_import_jobs (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null,
  company_id uuid not null,
  period_id uuid not null,
  batch_id uuid not null,
  live_batch_id uuid,
  staging_ids uuid[] not null,
  staging_revision bigint not null check (staging_revision >= 0),
  confirmed_batch_id uuid,
  status text not null default 'QUEUED',
  queued_at timestamptz not null default clock_timestamp(),
  started_at timestamptz,
  finished_at timestamptz,
  attempt_count integer not null default 0,
  error_code text,
  error_sqlstate text,
  error_source_row integer check (error_source_row > 0),
  unique (company_id, request_id),
  foreign key (live_batch_id, company_id, period_id)
    references public.csv_import_batches (id, company_id, period_id) on delete set null (live_batch_id),
  check (live_batch_id is null or live_batch_id = batch_id),
  check (status not in ('QUEUED', 'RUNNING') or live_batch_id is not null),
  check (case status
    when 'QUEUED' then started_at is null and finished_at is null and attempt_count = 0
    when 'RUNNING' then started_at is not null and finished_at is null and attempt_count = 1
    when 'CANCELLED' then started_at is null and finished_at is not null and attempt_count = 0
    when 'SUCCEEDED' then started_at is not null and finished_at is not null and attempt_count = 1
    when 'FAILED' then started_at is not null and finished_at is not null and attempt_count = 1 and error_code is not null
    else false
  end),
  check (status = 'FAILED' or (error_code is null and error_sqlstate is null and error_source_row is null))
);

create unique index csv_import_jobs_active_batch_idx on public.csv_import_jobs (batch_id)
  where status in ('QUEUED', 'RUNNING');
create index csv_import_jobs_active_period_idx on public.csv_import_jobs (period_id)
  where status in ('QUEUED', 'RUNNING');
create index csv_import_jobs_queue_idx on public.csv_import_jobs (queued_at, id) where status = 'QUEUED';
create index csv_import_jobs_company_batch_idx on public.csv_import_jobs (company_id, batch_id, finished_at desc, id desc);
create index csv_import_jobs_live_batch_idx on public.csv_import_jobs (live_batch_id);
create index csv_import_uploads_cleanup_idx on public.csv_import_uploads (updated_at, id);

alter table public.csv_import_jobs enable row level security;
alter table public.csv_import_background_settings enable row level security;
revoke all on public.csv_import_jobs, public.csv_import_background_settings from public, anon, authenticated, service_role;

create function public.csv_import_assert_write_allowed(p_period_id uuid, p_batch_id uuid) returns void
language plpgsql volatile set search_path = pg_catalog, pg_temp as $$
declare
  v_period_locked boolean := true;
  v_batch_locked boolean := true;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_ISOLATION_REQUIRED';
  end if;
  if p_period_id is not null then
    v_period_locked := pg_try_advisory_xact_lock_shared(hashtext('stoic.csv_import_period_gate'), hashtext(p_period_id::text));
  end if;
  if v_period_locked and p_batch_id is not null then
    v_batch_locked := pg_try_advisory_xact_lock_shared(hashtext('stoic.csv_import_batch_gate'), hashtext(p_batch_id::text));
  end if;

  -- ロック取得とは別の文で、直前にコミットした受付も確認する。
  if exists (select from public.csv_import_jobs where period_id = p_period_id and status in ('QUEUED', 'RUNNING'))
     or exists (select from public.csv_import_jobs where batch_id = p_batch_id and status in ('QUEUED', 'RUNNING')) then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_IN_PROGRESS';
  end if;
  if not (v_period_locked and v_batch_locked) then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_OPERATION_BUSY';
  end if;
end;
$$;

create function public.csv_import_job_result(p_job public.csv_import_jobs) returns jsonb
language sql stable set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('id', p_job.id, 'request_id', p_job.request_id,
    'company_id', p_job.company_id, 'period_id', p_job.period_id, 'batch_id', p_job.batch_id,
    'status', p_job.status, 'queued_at', p_job.queued_at, 'started_at', p_job.started_at,
    'finished_at', p_job.finished_at, 'attempt_count', p_job.attempt_count,
    'error_code', p_job.error_code, 'error_source_row', p_job.error_source_row);
$$;

create function public.read_csv_import_background_enabled() returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((select csv_import_background_enabled from public.csv_import_background_settings where singleton), false);
$$;

create function public.read_csv_import_staging_revision(p_company_id uuid, p_batch_id uuid) returns bigint
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select staging_revision from public.csv_import_batches where company_id = p_company_id and id = p_batch_id;
$$;

create function public.csv_import_existing_request(p_company_id uuid, p_period_id uuid, p_batch_id uuid,
  p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid) returns jsonb
language plpgsql volatile set search_path = pg_catalog, pg_temp as $$
declare v_job public.csv_import_jobs%rowtype;
begin
  select * into v_job from public.csv_import_jobs where company_id = p_company_id and request_id = p_request_id;
  if not found then return null; end if;
  if (v_job.period_id, v_job.batch_id, v_job.staging_ids, v_job.confirmed_batch_id, v_job.staging_revision)
      is distinct from (p_period_id, p_batch_id, p_staging_ids, p_confirmed_batch_id, p_staging_revision) then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_REQUEST_CONFLICT';
  end if;
  return public.csv_import_job_result(v_job);
end;
$$;

create function public.csv_import_enqueue_internal(p_company_id uuid, p_period_id uuid, p_batch_id uuid,
  p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid,
  p_require_enabled boolean) returns jsonb
language plpgsql volatile set search_path = pg_catalog, pg_temp as $$
declare
  v_batch public.csv_import_batches%rowtype;
  v_job public.csv_import_jobs%rowtype;
  v_result jsonb;
  v_locked boolean;
  v_enabled boolean;
  v_total integer;
  v_pending integer;
  v_matching integer;
begin
  if p_company_id is null or p_period_id is null or p_batch_id is null or p_request_id is null
     or p_staging_revision is null or p_staging_revision < 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_ISOLATION_REQUIRED';
  end if;

  v_result := public.csv_import_existing_request(p_company_id, p_period_id, p_batch_id, p_staging_ids,
    p_confirmed_batch_id, p_staging_revision, p_request_id);
  if v_result is not null then return v_result; end if;

  if p_require_enabled then
    -- 受付無効化が確定した後に新規受付が残らないよう、設定行をコミットまで共有する。
    select csv_import_background_enabled into v_enabled from public.csv_import_background_settings
      where singleton for share;
    if v_enabled is not true then
      raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BACKGROUND_DISABLED';
    end if;
  end if;
  select * into v_batch from public.csv_import_batches where id = p_batch_id and company_id = p_company_id;
  if not found then raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_FOUND'; end if;
  if v_batch.period_id <> p_period_id then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_PERIOD_MISMATCH';
  end if;

  v_locked := pg_try_advisory_xact_lock(hashtext('stoic.csv_import_period_gate'), hashtext(p_period_id::text));
  if v_locked then
    v_locked := pg_try_advisory_xact_lock(hashtext('stoic.csv_import_batch_gate'), hashtext(p_batch_id::text));
  end if;
  v_result := public.csv_import_existing_request(p_company_id, p_period_id, p_batch_id, p_staging_ids,
    p_confirmed_batch_id, p_staging_revision, p_request_id);
  if v_result is not null then return v_result; end if;

  if exists (select from public.csv_import_jobs where batch_id = p_batch_id and status in ('QUEUED', 'RUNNING')) then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_IN_PROGRESS';
  end if;
  if not v_locked then raise exception using errcode = 'P0001', message = 'CSV_IMPORT_OPERATION_BUSY'; end if;

  select * into v_batch from public.csv_import_batches where id = p_batch_id and company_id = p_company_id for no key update;
  if not found then raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_FOUND'; end if;
  if v_batch.period_id <> p_period_id then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_PERIOD_MISMATCH';
  end if;
  if v_batch.committed_at is not null then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_PENDING';
  end if;
  if v_batch.staging_revision <> p_staging_revision then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_CHANGED';
  end if;

  if p_staging_ids is null or coalesce(array_ndims(p_staging_ids), 1) <> 1
     or coalesce(array_lower(p_staging_ids, 1), 1) <> 1
     or cardinality(p_staging_ids) <> (select count(distinct id) from unnest(p_staging_ids) as ids(id)) then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;
  select count(*), count(*) filter (where is_processed is not true),
    count(*) filter (where is_processed is not true and id = any(p_staging_ids))
    into v_total, v_pending, v_matching
  from public.import_staging where company_id = p_company_id and csv_import_batch_id = p_batch_id;
  if v_total <> v_batch.staging_row_count or v_matching <> v_pending or v_matching <> cardinality(p_staging_ids) then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;

  perform public.period_assert_open(p_period_id);
  insert into public.csv_import_jobs (request_id, company_id, period_id, batch_id, live_batch_id,
    staging_ids, confirmed_batch_id, staging_revision)
  values (p_request_id, p_company_id, p_period_id, p_batch_id, p_batch_id,
    p_staging_ids, p_confirmed_batch_id, p_staging_revision)
  on conflict (company_id, request_id) do nothing returning * into v_job;
  if found then return public.csv_import_job_result(v_job); end if;
  return public.csv_import_existing_request(p_company_id, p_period_id, p_batch_id, p_staging_ids,
    p_confirmed_batch_id, p_staging_revision, p_request_id);
end;
$$;

create function public.enqueue_csv_import_job(p_company_id uuid, p_period_id uuid, p_batch_id uuid,
  p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid) returns jsonb
language sql volatile security definer set search_path = pg_catalog, pg_temp as $$
  select public.csv_import_enqueue_internal(p_company_id, p_period_id, p_batch_id, p_staging_ids,
    p_confirmed_batch_id, p_staging_revision, p_request_id, true);
$$;

create function public.read_csv_import_jobs(p_company_id uuid, p_batch_id uuid default null, p_request_id uuid default null)
returns setof jsonb language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select public.csv_import_job_result(j) from public.csv_import_jobs j
  where j.company_id = p_company_id and (p_batch_id is null or j.batch_id = p_batch_id)
    and (case when p_request_id is not null then j.request_id = p_request_id else
      j.status in ('QUEUED', 'RUNNING') or (p_batch_id is not null and j.id = (
        select t.id from public.csv_import_jobs t where t.company_id = p_company_id and t.batch_id = p_batch_id
          and t.status in ('SUCCEEDED', 'FAILED', 'CANCELLED') order by t.finished_at desc, t.id desc limit 1)) end)
  order by j.queued_at desc, j.id desc;
$$;

create function public.cancel_csv_import_job(p_company_id uuid, p_job_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = pg_catalog, pg_temp as $$
declare v_job public.csv_import_jobs%rowtype;
begin
  update public.csv_import_jobs set status = 'CANCELLED', finished_at = clock_timestamp()
    where company_id = p_company_id and id = p_job_id and status = 'QUEUED' returning * into v_job;
  if not found then
    select * into v_job from public.csv_import_jobs where company_id = p_company_id and id = p_job_id;
  end if;
  if not found then return null; end if;
  return public.csv_import_job_result(v_job);
end;
$$;

create function public.edit_csv_import_staging_row(p_company_id uuid, p_batch_id uuid, p_staging_id uuid, p_changes jsonb)
returns bigint language plpgsql volatile security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_period_id uuid;
  v_revision bigint;
begin
  if jsonb_typeof(p_changes) is distinct from 'object' or p_changes = '{}'::jsonb then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;
  if exists (select from jsonb_object_keys(p_changes) as keys(key) where key not in (
    'raw_debit_amount', 'raw_credit_amount', 'predicted_account_id', 'counter_account_id',
    'debit_sub_account_id', 'credit_sub_account_id', 'debit_tax_code_id', 'credit_tax_code_id')) then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;
  if exists (select from public.csv_import_batches where id = p_batch_id and company_id = p_company_id) then
    perform public.csv_import_assert_write_allowed(null, p_batch_id);
  end if;
  select period_id into v_period_id from public.csv_import_batches
    where id = p_batch_id and company_id = p_company_id and committed_at is null for no key update;
  if not found then raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_PENDING'; end if;

  -- numeric(15,2) に変換する前に、画面と同じ形式で検査する。
  if exists (
    select from jsonb_each_text(p_changes) as changes(key, value)
    where key in ('raw_debit_amount', 'raw_credit_amount')
      and (value is null or value !~ '^[0-9]{1,13}([.][0-9]{1,2})?$')
  ) then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;

  update public.import_staging s set (
    raw_debit_amount, raw_credit_amount, predicted_account_id, counter_account_id,
    debit_sub_account_id, credit_sub_account_id, debit_tax_code_id, credit_tax_code_id
  ) = (select v.raw_debit_amount, v.raw_credit_amount, v.predicted_account_id, v.counter_account_id,
    v.debit_sub_account_id, v.credit_sub_account_id, v.debit_tax_code_id, v.credit_tax_code_id
    from jsonb_populate_record(s, p_changes) v)
  where s.company_id = p_company_id and s.csv_import_batch_id = p_batch_id and s.id = p_staging_id and s.is_processed is not true;
  if not found then raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS'; end if;
  perform public.period_assert_open(v_period_id);
  update public.csv_import_batches set staging_revision = staging_revision + 1 where id = p_batch_id
    returning staging_revision into v_revision;
  return v_revision;
end;
$$;

-- 既存の本体は変更せず、同期用入口とワーカーの実行権限を分ける。
alter function public.import_staging_entries(uuid, uuid, uuid, uuid[], uuid) rename to import_staging_entries_internal;

create function public.import_staging_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid,
  p_staging_ids uuid[], p_confirmed_batch_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = pg_catalog, pg_temp as $$
declare v_batch public.csv_import_batches%rowtype;
begin
  select * into v_batch from public.csv_import_batches where id = p_batch_id and company_id = p_company_id;
  if not found then raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_FOUND'; end if;
  if v_batch.period_id is distinct from p_period_id then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_PERIOD_MISMATCH';
  end if;
  -- 確定済みバッチへの再送は書き込みを行わず、従来の結果を返す。
  if v_batch.committed_at is not null then
    return (select to_jsonb(b) from public.read_csv_import_batches(p_company_id, p_batch_id) b);
  end if;
  perform public.csv_import_assert_write_allowed(p_period_id, p_batch_id);
  return public.import_staging_entries_internal(p_company_id, p_period_id, p_batch_id, p_staging_ids, p_confirmed_batch_id);
end;
$$;

-- 旧RPCの本体は既存のロック順と業務コードを保ち、排他検査だけを先に行う。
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
  if exists (select from public.fiscal_periods where id = p_period_id) then
    perform public.csv_import_assert_write_allowed(p_period_id, null);
  end if;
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

  perform public.csv_import_assert_write_allowed(v_period_id, null);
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
  perform public.csv_import_assert_write_allowed(p_period_id, null);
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
  if sqlerrm in ('CSV_IMPORT_IN_PROGRESS', 'CSV_IMPORT_OPERATION_BUSY', 'INVALID_CSV_IMPORT_BATCH', 'COMPANY_MISMATCH', 'CSV_IMPORT_CONFIRM_DUPLICATE',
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
  perform public.csv_import_assert_write_allowed(p_period_id, null);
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
  if sqlerrm in ('CSV_IMPORT_IN_PROGRESS', 'CSV_IMPORT_OPERATION_BUSY', 'INVALID_STAGING_ROWS', 'COMPANY_MISMATCH', 'PERIOD_CLOSED', 'CSV_IMPORT_ISOLATION_REQUIRED') then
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
  if exists (select from public.fiscal_periods where id = p_period_id and company_id = p_company_id) then
    perform public.csv_import_assert_write_allowed(p_period_id, null);
  end if;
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
  if exists (select from public.csv_import_batches where id = p_batch_id and company_id = p_company_id) then
    perform public.csv_import_assert_write_allowed(null, p_batch_id);
  end if;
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
  if exists (select from public.csv_import_batches where id = p_batch_id and company_id = p_company_id) then
    perform public.csv_import_assert_write_allowed(null, p_batch_id);
  end if;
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
  update public.csv_import_batches set staging_revision = staging_revision + 1 where id = p_batch_id;
exception when others then
  if sqlerrm in ('CSV_IMPORT_IN_PROGRESS', 'CSV_IMPORT_OPERATION_BUSY', 'CSV_IMPORT_BATCH_NOT_PENDING', 'INVALID_STAGING_ROWS', 'PERIOD_CLOSED', 'CSV_IMPORT_ISOLATION_REQUIRED') then
    raise exception using errcode = 'P0001', message = sqlerrm;
  end if;
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$$;

create function public.csv_import_worker_holds_lock() returns boolean
language sql volatile set search_path = pg_catalog, pg_temp as $$
  select exists (select from pg_locks where locktype = 'advisory' and pid = pg_backend_pid()
    and classid = hashtext('stoic.csv_import_worker')::oid and objid = 0 and objsubid = 2
    and mode = 'ExclusiveLock' and granted);
$$;

create function public.csv_import_worker_recover() returns integer
language plpgsql volatile security definer set search_path = pg_catalog, pg_temp as $$
declare v_recovered integer;
begin
  if not public.csv_import_worker_holds_lock() then return 0; end if;
  update public.csv_import_jobs set status = 'FAILED', finished_at = clock_timestamp(), error_code = 'CSV_IMPORT_WORKER_ABORTED'
    where status = 'RUNNING';
  get diagnostics v_recovered = row_count;
  return v_recovered;
end;
$$;

create function public.csv_import_worker_claim() returns uuid
language plpgsql volatile security definer set search_path = pg_catalog, pg_temp as $$
declare v_job_id uuid;
begin
  if not public.csv_import_worker_holds_lock() then return null; end if;
  with next_job as (
    select id from public.csv_import_jobs where status = 'QUEUED'
    order by queued_at, id limit 1 for update skip locked
  )
  update public.csv_import_jobs j set status = 'RUNNING', started_at = clock_timestamp(), attempt_count = attempt_count + 1
    from next_job n where j.id = n.id returning j.id into v_job_id;
  return v_job_id;
end;
$$;

create function public.csv_import_worker_run(p_job_id uuid) returns void
language plpgsql volatile security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_job public.csv_import_jobs%rowtype;
  v_state text;
  v_message text;
  v_detail text;
  v_code text;
  v_source_row integer;
begin
  if not public.csv_import_worker_holds_lock() then return; end if;
  select * into v_job from public.csv_import_jobs where id = p_job_id and status = 'RUNNING';
  if not found then return; end if;

  begin
    perform public.import_staging_entries_internal(v_job.company_id, v_job.period_id, v_job.batch_id,
      v_job.staging_ids, v_job.confirmed_batch_id);
    set constraints all immediate;
    update public.csv_import_jobs set status = 'SUCCEEDED', finished_at = clock_timestamp() where id = p_job_id;
    return;
  exception when query_canceled then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
    v_code := case when v_message collate "C" = 'canceling statement due to statement timeout' then 'CSV_IMPORT_WORKER_TIMEOUT'
      else 'CSV_IMPORT_WORKER_QUERY_CANCELLED' end;
  when others then
    get stacked diagnostics v_state = returned_sqlstate, v_message = message_text, v_detail = pg_exception_detail;
    v_code := case when v_state = 'P0001' and v_message in (
      'CSV_IMPORT_BATCH_NOT_FOUND', 'CSV_IMPORT_PERIOD_MISMATCH', 'CSV_IMPORT_CONFIRM_DUPLICATE',
      'CSV_IMPORT_RESULTS_INCOMPLETE', 'CSV_IMPORT_REGISTRATION_FAILED', 'CSV_IMPORT_ISOLATION_REQUIRED',
      'INVALID_STAGING_ROWS', 'INVALID_DATE', 'INVALID_JOURNAL_LINES', 'DEBIT_CREDIT_MISMATCH',
      'INVALID_REFERENCE_NUMBER', 'PERIOD_CLOSED', 'PERIOD_NOT_FOUND', 'OUT_OF_PERIOD', 'COMPANY_MISMATCH')
      then v_message else 'CSV_IMPORT_REGISTRATION_FAILED' end;
    if v_state = 'P0001' then
      v_source_row := substring(v_detail from '^元CSVの行番号 ([1-9][0-9]{0,9})$')::int;
    end if;
  end;

  update public.csv_import_jobs set status = 'FAILED', finished_at = clock_timestamp(),
    error_code = v_code, error_sqlstate = v_state, error_source_row = v_source_row where id = p_job_id;
end;
$$;

create procedure public.csv_import_worker_tick()
language plpgsql security invoker as $$
declare v_job_id uuid;
begin
  -- 前回の CALL が同じ接続で中断され、既にロックを持っている場合は重ねて取得しない。
  if not public.csv_import_worker_holds_lock()
     and not pg_catalog.pg_try_advisory_lock(pg_catalog.hashtext('stoic.csv_import_worker'), 0) then
    return;
  end if;
  perform public.csv_import_worker_recover();
  v_job_id := public.csv_import_worker_claim();
  commit;

  if v_job_id is not null then
    perform public.csv_import_worker_run(v_job_id);
    commit;
  end if;
  perform pg_catalog.pg_advisory_unlock(pg_catalog.hashtext('stoic.csv_import_worker'), 0);
end;
$$;

create function public.csv_import_cleanup_uploads() returns integer
language plpgsql volatile set search_path = pg_catalog, pg_temp as $$
declare v_deleted integer;
begin
  -- 旧画面への互換期間は自動削除を行わない。更新中の送信は次回に回す。
  if not public.read_csv_import_background_enabled() then return 0; end if;
  with expired as (
    select id from public.csv_import_uploads where updated_at < statement_timestamp() - interval '7 days'
    order by updated_at, id limit 100 for update skip locked
  )
  delete from public.csv_import_uploads u using expired e where u.id = e.id;
  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$$;

create role csv_import_worker login noinherit;
alter role csv_import_worker set statement_timeout = '5min';
grant csv_import_worker to postgres with set true, inherit false;
grant usage on schema public to csv_import_worker;

revoke all on function
  public.csv_import_assert_write_allowed(uuid, uuid), public.csv_import_job_result(public.csv_import_jobs),
  public.csv_import_existing_request(uuid, uuid, uuid, uuid[], uuid, bigint, uuid),
  public.csv_import_enqueue_internal(uuid, uuid, uuid, uuid[], uuid, bigint, uuid, boolean),
  public.import_staging_entries_internal(uuid, uuid, uuid, uuid[], uuid), public.csv_import_cleanup_uploads(),
  public.csv_import_worker_holds_lock(), public.csv_import_worker_recover(), public.csv_import_worker_claim(),
  public.csv_import_worker_run(uuid),
  public.read_csv_import_background_enabled(), public.read_csv_import_staging_revision(uuid, uuid),
  public.enqueue_csv_import_job(uuid, uuid, uuid, uuid[], uuid, bigint, uuid),
  public.read_csv_import_jobs(uuid, uuid, uuid), public.cancel_csv_import_job(uuid, uuid),
  public.edit_csv_import_staging_row(uuid, uuid, uuid, jsonb),
  public.import_staging_entries(uuid, uuid, uuid, uuid[], uuid)
  from public, anon, authenticated, service_role;
revoke all on procedure public.csv_import_worker_tick() from public, anon, authenticated, service_role;

grant execute on function
  public.read_csv_import_background_enabled(), public.read_csv_import_staging_revision(uuid, uuid),
  public.enqueue_csv_import_job(uuid, uuid, uuid, uuid[], uuid, bigint, uuid),
  public.read_csv_import_jobs(uuid, uuid, uuid), public.cancel_csv_import_job(uuid, uuid),
  public.edit_csv_import_staging_row(uuid, uuid, uuid, jsonb), public.import_staging_entries(uuid, uuid, uuid, uuid[], uuid)
  to anon, authenticated;
grant execute on function public.csv_import_worker_holds_lock(), public.csv_import_worker_recover(),
  public.csv_import_worker_claim(), public.csv_import_worker_run(uuid) to csv_import_worker;
grant execute on procedure public.csv_import_worker_tick() to csv_import_worker;

-- 拡張のない隔離検証DBでは専用ロールの直接 CALL で検証する。
do $migration$
declare
  v_grant_schedule boolean;
begin
  if not exists (select from pg_catalog.pg_extension where extname = 'pg_cron') then
    raise notice 'pg_cron unavailable; CSV import jobs were not scheduled';
    return;
  end if;
  if not pg_catalog.has_schema_privilege(current_user, 'cron', 'USAGE WITH GRANT OPTION') then
    raise exception 'Grant option for USAGE on schema cron is required';
  end if;
  v_grant_schedule := not pg_catalog.has_function_privilege('csv_import_worker', 'cron.schedule(text,text,text)', 'EXECUTE');
  if v_grant_schedule and not pg_catalog.has_function_privilege(current_user, 'cron.schedule(text,text,text)', 'EXECUTE WITH GRANT OPTION') then
    raise exception 'EXECUTE on cron.schedule is unavailable to the worker and cannot be granted';
  end if;
  if not pg_catalog.has_function_privilege('csv_import_worker', 'cron.unschedule(text)', 'EXECUTE')
     and not pg_catalog.has_function_privilege(current_user, 'cron.unschedule(text)', 'EXECUTE WITH GRANT OPTION') then
    raise exception 'EXECUTE on cron.unschedule is unavailable to the worker and cannot be granted for rollback';
  end if;

  execute 'grant usage on schema cron to csv_import_worker';
  if v_grant_schedule then
    execute 'grant execute on function cron.schedule(text, text, text) to csv_import_worker';
  end if;
  execute 'set local role csv_import_worker';
  execute $cron$select cron.schedule('csv-import-worker', '10 seconds', 'CALL public.csv_import_worker_tick()')$cron$;
  execute 'reset role';
  if v_grant_schedule then
    execute 'revoke execute on function cron.schedule(text, text, text) from csv_import_worker';
  end if;
  -- PUBLIC の EXECUTE は他の用途でも使うため、専用ロールのスキーマ使用権を閉じる。
  execute 'revoke usage on schema cron from csv_import_worker';
  if pg_catalog.has_schema_privilege('csv_import_worker', 'cron', 'USAGE') then
    raise exception 'The CSV import worker still has effective USAGE on schema cron';
  end if;
  execute $cron$select cron.schedule('csv-import-worker-log-cleanup', '17 3 * * *',
    $$delete from cron.job_run_details where start_time < now() - interval '7 days'$$)$cron$;
  execute $cron$select cron.schedule('csv-import-upload-cleanup', '37 * * * *', 'select public.csv_import_cleanup_uploads()')$cron$;
end;
$migration$;

commit;
