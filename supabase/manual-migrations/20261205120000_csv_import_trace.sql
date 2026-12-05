-- フェーズE。基点は main a239e1e。適用順と確認手順は同名の _apply.md を参照。
begin;

create table public.csv_import_batches (
  id uuid primary key,
  sequence_no bigint generated always as identity unique,
  company_id uuid not null,
  period_id uuid not null,
  loaded_at timestamptz not null default clock_timestamp(),
  file_hash text,
  source_row_count integer,
  staging_row_count integer not null check (staging_row_count > 0),
  parser_skipped_rows integer[] not null default '{}',
  -- 読込時にRPCが会社とハッシュを検証する。未確定の確認対象は後から破棄できる。
  confirmed_batch_id uuid,
  reimport_of_batch_id uuid,
  committed_at timestamptz,
  registered_entry_count integer check (registered_entry_count >= 0),
  success_row_count integer check (success_row_count >= 0),
  skipped_row_count integer check (skipped_row_count >= 0),
  result_row_count integer check (result_row_count >= 0),
  before_debit numeric check (before_debit >= 0),
  before_credit numeric check (before_credit >= 0),
  after_debit numeric check (after_debit >= 0),
  after_credit numeric check (after_credit >= 0),
  constraint csv_import_batches_company_key unique (id, company_id),
  constraint csv_import_batches_period_key unique (id, company_id, period_id),
  constraint csv_import_batches_period_fk foreign key (period_id, company_id)
    references public.fiscal_periods (id, company_id),
  constraint csv_import_batches_reimport_fk foreign key (reimport_of_batch_id, company_id)
    references public.csv_import_batches (id, company_id),
  constraint csv_import_batches_source_check check (
    (file_hash is null and source_row_count is null and cardinality(parser_skipped_rows) = 0
      and confirmed_batch_id is null and reimport_of_batch_id is null)
    or (file_hash is not null and file_hash ~ '^[0-9a-f]{64}$'
      and source_row_count is not null and source_row_count > 0)
  ),
  constraint csv_import_batches_no_self_reference check (id <> confirmed_batch_id and id <> reimport_of_batch_id),
  constraint csv_import_batches_state_check check (
    (committed_at is null and registered_entry_count is null and success_row_count is null
      and skipped_row_count is null and result_row_count is null and before_debit is null
      and before_credit is null and after_debit is null and after_credit is null and reimport_of_batch_id is null)
    or (committed_at is not null and registered_entry_count is not null and result_row_count is not null
      and before_debit is not null and before_credit is not null and after_debit is not null and after_credit is not null
      and ((source_row_count is null and success_row_count is null and skipped_row_count is null)
        or (source_row_count is not null and success_row_count is not null and skipped_row_count is not null
          and source_row_count = success_row_count + skipped_row_count)))
  )
);

create index csv_import_batches_hash_idx
  on public.csv_import_batches (company_id, file_hash, committed_at, sequence_no) where file_hash is not null;
create index csv_import_batches_list_idx on public.csv_import_batches (company_id, loaded_at desc, id);

create table public.csv_import_result_rows (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null,
  company_id uuid not null,
  source_row integer check (source_row > 0),
  staging_id uuid unique,
  entry_id uuid,
  entry_date date,
  debit_amount numeric(15,2),
  credit_amount numeric(15,2),
  result text not null,
  reason_code text,
  constraint csv_import_result_rows_batch_fk foreign key (batch_id, company_id)
    references public.csv_import_batches (id, company_id),
  constraint csv_import_result_rows_values_check check (
    (result = 'SUCCESS' and reason_code is null and staging_id is not null and entry_id is not null
      and entry_date is not null and debit_amount is not null and credit_amount is not null
      and debit_amount >= 0 and credit_amount >= 0)
    or (result = 'SKIPPED' and entry_id is null and entry_date is null and debit_amount is null and credit_amount is null
      and reason_code is not null and ((reason_code = 'UNSUPPORTED_FLAG' and staging_id is null and source_row is not null)
        or (reason_code = 'EXCLUDED_BY_USER' and staging_id is not null)))
  )
);

create index csv_import_result_rows_page_idx on public.csv_import_result_rows (company_id, batch_id, id);

alter table public.csv_import_batches enable row level security;
alter table public.csv_import_result_rows enable row level security;
create policy csv_import_batches_rpc_access on public.csv_import_batches
  for all to anon, authenticated using (false) with check (false);
create policy csv_import_result_rows_rpc_access on public.csv_import_result_rows
  for all to anon, authenticated using (false) with check (false);
revoke all on table public.csv_import_batches, public.csv_import_result_rows from public, anon, authenticated, service_role;
revoke all on sequence public.csv_import_batches_sequence_no_seq from public, anon, authenticated, service_role;

alter table public.import_staging
  add column csv_import_batch_id uuid,
  add column csv_import_excluded_at timestamptz,
  add constraint import_staging_csv_import_batch_fk foreign key (csv_import_batch_id, company_id)
    references public.csv_import_batches (id, company_id),
  add constraint import_staging_csv_import_exclusion_check check (
    csv_import_excluded_at is null or (csv_import_batch_id is not null and is_processed is true)
  );
create index import_staging_csv_import_batch_idx on public.import_staging (csv_import_batch_id, company_id, id);

alter table public.journal_entries
  add column entry_origin text,
  add column csv_import_batch_id uuid,
  add constraint journal_entries_origin_check check (
    (csv_import_batch_id is null and (entry_origin is null or entry_origin = 'MANUAL'))
    or (csv_import_batch_id is not null and entry_origin is not null and entry_origin = 'CSV_IMPORT')
  ),
  add constraint journal_entries_csv_import_batch_fk foreign key (csv_import_batch_id, company_id, period_id)
    references public.csv_import_batches (id, company_id, period_id);
create index journal_entries_csv_import_batch_idx on public.journal_entries (csv_import_batch_id)
  where csv_import_batch_id is not null;

-- 仕訳ごとに全行の日付が同じ一つの期に収まる場合だけ、期を決めて移行する。
-- 既存CSV間で元行番号が重なり得るため、元ファイルの行数は不明のまま保持する。
create temporary table phase_e_legacy_staging on commit drop as
with dated as (
  select s.id, s.company_id, coalesce(s.entry_group_id, s.id) as voucher_id,
    s.entry_group_id is not null as compound,
    case when s.raw_date ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' and pg_input_is_valid(s.raw_date, 'date')
      then s.raw_date::date end as entry_date
  from public.import_staging s where s.is_processed is not true
), vouchers as (
  select company_id, voucher_id, compound, min(entry_date) as min_date, max(entry_date) as max_date,
    count(*) = count(entry_date) as dates_valid
  from dated group by company_id, voucher_id, compound
), periods as (
  select v.*, (select case when count(*) = 1 then (array_agg(p.id))[1] end
    from public.fiscal_periods p where p.company_id = v.company_id and v.dates_valid
      and v.min_date >= p.start_date and v.max_date <= p.end_date) as period_id
  from vouchers v
)
select d.id, d.company_id, p.period_id from dated d join periods p using (company_id, voucher_id, compound);

insert into public.csv_import_batches (id, company_id, period_id, staging_row_count)
select gen_random_uuid(), company_id, period_id, count(*)::integer
from phase_e_legacy_staging where period_id is not null group by company_id, period_id;

update public.import_staging s set csv_import_batch_id = b.id
from phase_e_legacy_staging m join public.csv_import_batches b using (company_id, period_id)
where s.id = m.id and s.company_id = m.company_id;

drop policy allow_all_import_staging on public.import_staging;
create policy csv_import_staging_select on public.import_staging for select to anon, authenticated using (true);
create policy csv_import_staging_update on public.import_staging for update to anon, authenticated
  using (is_processed is not true) with check (is_processed is not true);
revoke insert, update, delete on public.import_staging from public, anon, authenticated, service_role;
grant update (predicted_account_id, debit_sub_account_id, debit_tax_code_id, raw_debit_amount,
              counter_account_id, credit_sub_account_id, credit_tax_code_id, raw_credit_amount)
  on public.import_staging to anon, authenticated;

-- 同じ会社・バイト列を直列化する。衝突時も照合条件は company_id と全ハッシュ値。
create function public.lock_csv_import_hash(p_company_id uuid, p_hash text) returns void
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_ISOLATION_REQUIRED';
  end if;
  perform pg_advisory_xact_lock(hashtext('stoic.csv_import_hash'), hashtext(p_company_id::text || ':' || p_hash));
end;
$$;

-- ファイル選択時はハッシュで、再表示後は現在の取込バッチIDで照会する。
create function public.find_csv_import_duplicate(p_company_id uuid, p_hash text default null, p_batch_id uuid default null)
returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('id', b.id, 'period_id', b.period_id, 'loaded_at', b.loaded_at,
    'source_row_count', b.source_row_count, 'registered_entry_count', coalesce(b.registered_entry_count, 0),
    'committed_at', b.committed_at)
  from public.csv_import_batches b
  where b.company_id = p_company_id and b.id is distinct from p_batch_id
    and b.file_hash = case when p_batch_id is null then p_hash else (
      select current_batch.file_hash from public.csv_import_batches current_batch
      where current_batch.company_id = p_company_id and current_batch.id = p_batch_id
    ) end
  order by b.committed_at asc nulls last, b.sequence_no
  limit 1;
$$;

create function public.stage_csv_import(
  p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_hash text,
  p_source_row_count integer, p_skipped_rows integer[], p_rows jsonb, p_confirmed_batch_id uuid
) returns uuid
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_duplicate_id uuid;
  v_staging_count integer;
  v_distinct_source_count integer;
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

  if exists (select 1 from jsonb_to_recordset(p_rows) as r(source_row integer)
      where r.source_row is null or r.source_row <= 0 or r.source_row = any(p_skipped_rows))
     or exists (select 1 from unnest(p_skipped_rows) as n where n is null or n <= 0)
     or (select count(distinct n) from unnest(p_skipped_rows) as n) <> cardinality(p_skipped_rows) then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;

  select count(*), count(distinct r.source_row) into v_staging_count, v_distinct_source_count
  from jsonb_to_recordset(p_rows) as r(source_row integer);
  if v_distinct_source_count + cardinality(p_skipped_rows) <> p_source_row_count then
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
$$;

-- 期を一意に特定できなかった移行前の行を、利用者が選んだ期の既存バッチにする。
create function public.adopt_legacy_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[])
returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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

create function public.exclude_csv_import_entry(p_company_id uuid, p_batch_id uuid, p_staging_id uuid)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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

-- 仕訳を一度も確定していないバッチだけ、確認用の中間行と一緒に破棄する。
create function public.discard_csv_import_batch(p_company_id uuid, p_batch_id uuid)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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

-- 既存の手入力RPCには生成元だけを追加する。
create or replace function public.create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL::text) RETURNS jsonb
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

-- 既存の採番順・仕訳検証を再利用し、各仕訳の中間行と保存後明細の対応を記録する。
create function public.register_csv_import_entries(
  p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]
) returns jsonb
    language plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $_$
declare
  v_entry_count integer := 0;
  r             record;
  s             public.import_staging%rowtype;
  v_group_count integer;
  v_expected_group_count integer;
  v_date        date;
  v_raw_date    text;
  v_description text;
  v_debit       numeric;
  v_credit      numeric;
  v_lines       jsonb;
  v_entry_id    uuid;
  v_state       text;
  v_message     text;
  v_ref         integer;
  v_source_row integer;
  v_stage_map jsonb;
  v_first_line integer;
  v_before_debit numeric := 0;
  v_before_credit numeric := 0;
begin
  -- バッチ・中間行・採番は呼び出し元でロックし、対象行の完全性もそこで確認する。
  for r in
    select id, entry_group_id, raw_description, source_row
      from (
        select st.id, st.entry_group_id, st.raw_description, st.source_row, u.ord,
               row_number() over (
                 partition by st.entry_group_id, case when st.entry_group_id is null then st.id end
                 order by u.ord
               ) as group_position
          from unnest(p_staging_ids) with ordinality as u(id, ord)
          join import_staging st on st.id = u.id
            and st.company_id = p_company_id and st.csv_import_batch_id = p_batch_id
      ) as ordered
     where group_position = 1
     order by ord
  loop
    v_entry_count := v_entry_count + 1;
    v_group_count := 0;
    v_expected_group_count := null;
    v_source_row := r.source_row;
    -- 摘要なしは空文字で保存する（journal_entries.description は NOT NULL）。
    v_description := coalesce(r.raw_description, '');
    v_lines := '[]'::jsonb;
    v_stage_map := '[]'::jsonb;

    begin
      if r.entry_group_id is not null then
        -- 元の摘要は中間表に残し、ヘッダーには単純仕訳と同じく摘要なしを空文字で保存する。
        select coalesce((
          select st.raw_description
            from import_staging st
           where st.entry_group_id = r.entry_group_id and st.id = any(p_staging_ids)
             and st.company_id = p_company_id and st.csv_import_batch_id = p_batch_id
             and nullif(btrim(st.raw_description), '') is not null
           order by st.group_seq
           limit 1
        ), '') into v_description;
      end if;

      for s in
        select st.* from import_staging st
         where st.company_id = p_company_id and st.csv_import_batch_id = p_batch_id
           and (st.id = r.id or (st.entry_group_id = r.entry_group_id and st.csv_import_excluded_at is null))
         order by st.group_seq
      loop
        v_source_row := s.source_row;
        v_debit := coalesce(s.raw_debit_amount, 0);
        v_credit := coalesce(s.raw_credit_amount, 0);

        if r.entry_group_id is not null then
          v_group_count := v_group_count + 1;
          if not (s.id = any(p_staging_ids)) then
            raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
              detail = '複合仕訳の全行を指定してください';
          end if;
          if v_group_count = 1 then
            v_expected_group_count := s.group_line_count;
          end if;
          if s.group_line_count is distinct from v_expected_group_count then
            raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
              detail = '複合仕訳の予定明細数が一致しません';
          end if;
          if s.group_seq is distinct from v_group_count then
            raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
              detail = '複合仕訳の明細順に欠番または重複があります';
          end if;
        end if;

        if v_group_count <= 1 then
          v_raw_date := s.raw_date;
          if v_raw_date is null or v_raw_date !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            or not pg_input_is_valid(v_raw_date, 'date') then
            raise exception using errcode = 'P0001', message = 'INVALID_DATE';
          end if;
          v_date := v_raw_date::date;
        elsif s.raw_date is distinct from v_raw_date then
          raise exception using errcode = 'P0001', message = 'INVALID_DATE',
            detail = '複合仕訳内の日付が一致しません';
        end if;

        if r.entry_group_id is not null then
          if not (
            (v_debit > 0 and v_debit <> 'NaN'::numeric and s.predicted_account_id is not null
             and v_credit = 0 and s.counter_account_id is null and s.credit_sub_account_id is null)
            or (v_credit > 0 and v_credit <> 'NaN'::numeric and s.counter_account_id is not null
                and v_debit = 0 and s.predicted_account_id is null and s.debit_sub_account_id is null)
          ) then
            raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
              detail = '複合仕訳の各行には片側だけに科目と正の金額が必要です';
          end if;
        else
          if s.predicted_account_id is null or s.counter_account_id is null then
            raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
              detail = '借方科目・貸方科目が設定されていません';
          end if;
          if v_debit < 0 or v_credit < 0 then
            raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES';
          end if;
          if v_debit > 0 and v_credit > 0 and v_debit <> v_credit then
            raise exception using errcode = 'P0001', message = 'DEBIT_CREDIT_MISMATCH';
          end if;
          -- 従来の単純仕訳は片側だけに金額があれば両側に同じ額を使う。
          v_debit := case when v_debit > 0 then v_debit else s.raw_credit_amount end;
          v_credit := v_debit;
        end if;

        -- 補助科目の検査と反映は、独自形式や既存の未処理行を含む全形式に共通。
        if s.debit_sub_account_id is not null and not exists (
          select 1 from accounts a where a.id = s.debit_sub_account_id and a.company_id = s.company_id
            and a.parent_id = s.predicted_account_id
        ) then
          raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
            detail = '借方補助科目が指定された親科目または会社と一致しません';
        end if;
        if s.credit_sub_account_id is not null and not exists (
          select 1 from accounts a where a.id = s.credit_sub_account_id and a.company_id = s.company_id
            and a.parent_id = s.counter_account_id
        ) then
          raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
            detail = '貸方補助科目が指定された親科目または会社と一致しません';
        end if;

        v_first_line := jsonb_array_length(v_lines) + 1;
        if r.entry_group_id is null or v_debit > 0 then
          v_lines := v_lines || jsonb_build_array(jsonb_build_object(
            'side', 'DEBIT', 'account_id', coalesce(s.debit_sub_account_id, s.predicted_account_id),
            'amount', v_debit::text, 'tax_code', s.debit_tax_code_id));
        end if;
        if r.entry_group_id is null or v_credit > 0 then
          v_lines := v_lines || jsonb_build_array(jsonb_build_object(
            'side', 'CREDIT', 'account_id', coalesce(s.credit_sub_account_id, s.counter_account_id),
            'amount', v_credit::text, 'tax_code', s.credit_tax_code_id));
        end if;
        v_stage_map := v_stage_map || jsonb_build_array(jsonb_build_object(
          'staging_id', s.id, 'source_row', case when s.source_row > 0 then s.source_row end,
          'first_line', v_first_line, 'last_line', jsonb_array_length(v_lines)));
        v_before_debit := v_before_debit + coalesce(v_debit, 0);
        v_before_credit := v_before_credit + coalesce(v_credit, 0);
      end loop;

      v_source_row := r.source_row;
      if r.entry_group_id is not null and v_group_count <> v_expected_group_count then
        raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
          detail = format('複合仕訳の明細が不足しています（予定 %s 行 / 存在 %s 行）', v_expected_group_count, v_group_count);
      end if;
      perform validate_journal_lines(v_lines);
      v_ref := next_reference_number(p_period_id);

      insert into journal_entries (period_id, date, description, reference_number, is_opening_balance,
        entry_origin, csv_import_batch_id)
      values (p_period_id, v_date, v_description, v_ref, false, 'CSV_IMPORT', p_batch_id)
      returning id into v_entry_id;

      perform insert_journal_lines(v_entry_id, v_lines);
      perform public.record_journal_entry_version(v_entry_id, 'CSV_IMPORT');

      -- 元行には、その中間行が生成した保存済み明細の金額だけを対応づける。
      insert into public.csv_import_result_rows
        (batch_id, company_id, source_row, staging_id, entry_id, entry_date, debit_amount, credit_amount, result)
      select p_batch_id, p_company_id, m.source_row, m.staging_id, e.id, e.date,
        coalesce(sum(l.amount) filter (where l.side = 'DEBIT'), 0),
        coalesce(sum(l.amount) filter (where l.side = 'CREDIT'), 0), 'SUCCESS'
      from jsonb_to_recordset(v_stage_map) m(staging_id uuid, source_row integer, first_line integer, last_line integer)
      join public.journal_entries e on e.id = v_entry_id and e.company_id = p_company_id
      join public.journal_lines l on l.entry_id = e.id and l.company_id = p_company_id
        and l.line_number between m.first_line and m.last_line
      group by m.source_row, m.staging_id, e.id, e.date;
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
      if v_state <> 'P0001' or v_message not in ('INVALID_STAGING_ROWS', 'INVALID_DATE',
        'INVALID_JOURNAL_LINES', 'DEBIT_CREDIT_MISMATCH', 'INVALID_REFERENCE_NUMBER',
        'PERIOD_CLOSED', 'PERIOD_NOT_FOUND', 'OUT_OF_PERIOD', 'COMPANY_MISMATCH') then
        v_message := 'CSV_IMPORT_REGISTRATION_FAILED';
      end if;
      raise exception using errcode = 'P0001', message = v_message,
        detail = case when v_source_row > 0 then format('元CSVの行番号 %s', v_source_row) else '行番号不明' end;
    end;
  end loop;

  return jsonb_build_object('entry_count', v_entry_count,
    'before_debit', v_before_debit, 'before_credit', v_before_credit);
end;
$_$;

-- 結果は確定状態とともに、会社・バッチIDで再取得できる。ハッシュは返さない。
create function public.read_csv_import_batches(p_company_id uuid, p_batch_id uuid default null)
returns table (
  id uuid, company_id uuid, period_id uuid, loaded_at timestamptz, committed_at timestamptz,
  legacy boolean, is_reimport boolean, reimport_of_batch_id uuid, source_row_count integer,
  staging_row_count integer, registered_entry_count integer, success_row_count integer,
  skipped_row_count integer, rejected_row_count integer, result_row_count integer,
  before_debit text, before_credit text, after_debit text, after_credit text,
  debit_difference text, credit_difference text
) language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select b.id, b.company_id, b.period_id, b.loaded_at, b.committed_at, b.file_hash is null,
    case when b.committed_at is null then exists (
      select 1 from public.csv_import_batches confirmed where confirmed.id = b.confirmed_batch_id
        and confirmed.company_id = b.company_id and confirmed.file_hash = b.file_hash
    ) else b.reimport_of_batch_id is not null end,
    b.reimport_of_batch_id, b.source_row_count, b.staging_row_count, b.registered_entry_count,
    b.success_row_count, b.skipped_row_count, case when b.committed_at is not null then 0 end,
    b.result_row_count, b.before_debit::text, b.before_credit::text, b.after_debit::text, b.after_credit::text,
    (b.after_debit - b.before_debit)::text, (b.after_credit - b.before_credit)::text
  from public.csv_import_batches b
  where b.company_id = p_company_id and (p_batch_id is null or b.id = p_batch_id);
$$;

create function public.read_csv_import_result_rows(p_company_id uuid, p_batch_id uuid)
returns table (
  id uuid, source_row integer, staging_id uuid, batch_id uuid, entry_id uuid, entry_date date,
  debit_amount text, credit_amount text, result text, reason_code text
) language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.id, r.source_row, r.staging_id, r.batch_id, r.entry_id, r.entry_date,
    r.debit_amount::text, r.credit_amount::text, r.result, r.reason_code
  from public.csv_import_result_rows r join public.csv_import_batches b
    on b.id = r.batch_id and b.company_id = r.company_id
  where r.company_id = p_company_id and r.batch_id = p_batch_id and b.committed_at is not null;
$$;

-- 旧アプリの呼び出しを閉じる。定義は未使用時のロールバック用に保存する。
alter function public.import_staging_entries(uuid, uuid[]) rename to import_staging_entries_before_phase_e;
revoke all on function public.import_staging_entries_before_phase_e(uuid, uuid[])
  from public, anon, authenticated, service_role;

create function public.import_staging_entries(
  p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid
) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_batch public.csv_import_batches%rowtype;
  v_duplicate_id uuid;
  v_total integer;
  v_pending integer;
  v_matching integer;
  v_written jsonb;
  v_entries integer;
  v_result_rows integer;
  v_success_records integer;
  v_success_source integer;
  v_skipped_source integer;
  v_after_debit numeric;
  v_after_credit numeric;
  v_result_debit numeric;
  v_result_credit numeric;
begin
  -- NO KEY UPDATE は同じバッチの確定を直列化し、参照外部キーの KEY SHARE と両立する。
  select * into v_batch from public.csv_import_batches
    where id = p_batch_id and company_id = p_company_id for no key update;
  if not found then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_BATCH_NOT_FOUND';
  end if;
  if v_batch.period_id is distinct from p_period_id then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_PERIOD_MISMATCH';
  end if;
  if v_batch.committed_at is not null then
    return (select to_jsonb(b) from public.read_csv_import_batches(p_company_id, p_batch_id) b);
  end if;

  if p_staging_ids is null or coalesce(array_ndims(p_staging_ids), 1) <> 1
    or cardinality(p_staging_ids) <> (select count(distinct n) from unnest(p_staging_ids) as n) then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;

  select count(*), count(*) filter (where is_processed is not true),
    count(*) filter (where is_processed is not true and id = any(p_staging_ids))
  into v_total, v_pending, v_matching from (
    select s.id, s.is_processed from public.import_staging s
    where s.company_id = p_company_id and s.csv_import_batch_id = p_batch_id order by s.id for update
  ) locked;
  if v_total <> v_batch.staging_row_count or v_matching <> v_pending or v_matching <> cardinality(p_staging_ids) then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS';
  end if;

  perform public.lock_period_for_numbering(p_period_id);
  if v_batch.file_hash is not null then
    perform public.lock_csv_import_hash(p_company_id, v_batch.file_hash);
    select b.id into v_duplicate_id from public.csv_import_batches b
    where b.company_id = p_company_id and b.file_hash = v_batch.file_hash and b.id <> p_batch_id
      and b.committed_at is not null order by b.committed_at, b.sequence_no limit 1;
    if v_duplicate_id is not null and v_duplicate_id is distinct from p_confirmed_batch_id
      and v_duplicate_id is distinct from v_batch.confirmed_batch_id then
      raise exception using errcode = 'P0001', message = 'CSV_IMPORT_CONFIRM_DUPLICATE';
    end if;
  end if;

  begin
    perform public.period_assert_open(p_period_id);
  exception when raise_exception then
    if sqlerrm = 'PERIOD_CLOSED' then
      raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED';
    end if;
    raise;
  end;

  v_written := public.register_csv_import_entries(p_company_id, p_period_id, p_batch_id, p_staging_ids);
  v_entries := (v_written->>'entry_count')::integer;

  insert into public.csv_import_result_rows (batch_id, company_id, source_row, result, reason_code)
    select p_batch_id, p_company_id, n, 'SKIPPED', 'UNSUPPORTED_FLAG' from unnest(v_batch.parser_skipped_rows) as n;
  insert into public.csv_import_result_rows (batch_id, company_id, source_row, staging_id, result, reason_code)
    select p_batch_id, p_company_id, case when s.source_row > 0 then s.source_row end,
      s.id, 'SKIPPED', 'EXCLUDED_BY_USER' from public.import_staging s
    where s.company_id = p_company_id and s.csv_import_batch_id = p_batch_id and s.csv_import_excluded_at is not null;

  select count(*), count(*) filter (where result = 'SUCCESS'),
    count(distinct source_row) filter (where result = 'SUCCESS'),
    count(distinct source_row) filter (where result = 'SKIPPED'),
    coalesce(sum(debit_amount), 0), coalesce(sum(credit_amount), 0)
  into v_result_rows, v_success_records, v_success_source, v_skipped_source, v_result_debit, v_result_credit
  from public.csv_import_result_rows where company_id = p_company_id and batch_id = p_batch_id;
  if v_success_records <> v_pending or v_result_rows <> v_total + cardinality(v_batch.parser_skipped_rows)
    or (v_batch.source_row_count is not null and v_batch.source_row_count <> v_success_source + v_skipped_source) then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_RESULTS_INCOMPLETE';
  end if;

  select coalesce(sum(l.amount) filter (where l.side = 'DEBIT'), 0),
    coalesce(sum(l.amount) filter (where l.side = 'CREDIT'), 0)
  into v_after_debit, v_after_credit from public.journal_entries e join public.journal_lines l
    on l.entry_id = e.id and l.company_id = e.company_id
  where e.company_id = p_company_id and e.csv_import_batch_id = p_batch_id;
  if v_result_debit <> v_after_debit or v_result_credit <> v_after_credit then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_RESULTS_INCOMPLETE';
  end if;

  update public.import_staging set is_processed = true
    where company_id = p_company_id and csv_import_batch_id = p_batch_id and is_processed is not true;

  update public.csv_import_batches set
    committed_at = clock_timestamp(), reimport_of_batch_id = v_duplicate_id,
    registered_entry_count = v_entries, result_row_count = v_result_rows,
    success_row_count = case when source_row_count is not null then v_success_source end,
    skipped_row_count = case when source_row_count is not null then v_skipped_source end,
    before_debit = (v_written->>'before_debit')::numeric, before_credit = (v_written->>'before_credit')::numeric,
    after_debit = v_after_debit, after_credit = v_after_credit
  where id = p_batch_id and company_id = p_company_id;

  return (select to_jsonb(b) from public.read_csv_import_batches(p_company_id, p_batch_id) b);
end;
$$;

revoke all on function public.lock_csv_import_hash(uuid, text),
  public.register_csv_import_entries(uuid, uuid, uuid, uuid[]) from public, anon, authenticated, service_role;
revoke all on function public.find_csv_import_duplicate(uuid, text, uuid),
  public.stage_csv_import(uuid, uuid, uuid, text, integer, integer[], jsonb, uuid),
  public.adopt_legacy_csv_import(uuid, uuid, uuid, uuid[]),
  public.exclude_csv_import_entry(uuid, uuid, uuid),
  public.discard_csv_import_batch(uuid, uuid),
  public.import_staging_entries(uuid, uuid, uuid, uuid[], uuid),
  public.read_csv_import_batches(uuid, uuid), public.read_csv_import_result_rows(uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.find_csv_import_duplicate(uuid, text, uuid),
  public.stage_csv_import(uuid, uuid, uuid, text, integer, integer[], jsonb, uuid),
  public.adopt_legacy_csv_import(uuid, uuid, uuid, uuid[]),
  public.exclude_csv_import_entry(uuid, uuid, uuid),
  public.discard_csv_import_batch(uuid, uuid),
  public.import_staging_entries(uuid, uuid, uuid, uuid[], uuid),
  public.read_csv_import_batches(uuid, uuid), public.read_csv_import_result_rows(uuid, uuid)
  to anon, authenticated;

notify pgrst, 'reload schema';
commit;
