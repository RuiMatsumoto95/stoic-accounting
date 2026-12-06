-- ブロック全体を1回で実行する。
begin;

create table public.csv_import_uploads (
  id uuid primary key,
  company_id uuid not null,
  period_id uuid not null,
  file_hash text not null check (file_hash ~ '^[0-9a-f]{64}$'),
  source_row_count integer not null check (source_row_count > 0),
  parser_skipped_rows integer[] not null,
  expected_chunk_count integer not null check (expected_chunk_count > 0),
  expected_row_count integer not null check (expected_row_count >= expected_chunk_count),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  unique (id, company_id),
  foreign key (period_id, company_id) references public.fiscal_periods(id, company_id) on delete cascade
);

create index csv_import_uploads_period_idx on public.csv_import_uploads (period_id, company_id);
create index csv_import_uploads_list_idx on public.csv_import_uploads (company_id, updated_at desc, id);

create table public.csv_import_upload_chunks (
  upload_id uuid not null,
  company_id uuid not null,
  chunk_no integer not null check (chunk_no >= 0),
  row_count integer not null check (row_count between 1 and 5000),
  content_digest bytea not null check (octet_length(content_digest) = 32),
  primary key (upload_id, chunk_no),
  unique (upload_id, chunk_no, company_id),
  foreign key (upload_id, company_id) references public.csv_import_uploads(id, company_id) on delete cascade
);

create table public.csv_import_upload_rows (
  upload_id uuid not null,
  company_id uuid not null,
  chunk_no integer not null,
  row_no integer not null check (row_no > 0),
  entry_group_id uuid,
  group_seq integer,
  group_line_count integer,
  source_row integer,
  raw_date text,
  raw_debit_account text,
  raw_debit_sub_account text,
  raw_debit_tax_code text,
  raw_debit_amount numeric(15,2),
  raw_credit_account text,
  raw_credit_sub_account text,
  raw_credit_tax_code text,
  raw_credit_amount numeric(15,2),
  raw_description text,
  predicted_account_id uuid,
  debit_sub_account_id uuid,
  debit_tax_code_id text,
  counter_account_id uuid,
  credit_sub_account_id uuid,
  credit_tax_code_id text,
  parse_warnings text[],
  primary key (upload_id, chunk_no, row_no),
  foreign key (upload_id, chunk_no, company_id)
    references public.csv_import_upload_chunks(upload_id, chunk_no, company_id) on delete cascade
);

alter table public.csv_import_uploads enable row level security;
alter table public.csv_import_upload_chunks enable row level security;
alter table public.csv_import_upload_rows enable row level security;
revoke all on table public.csv_import_uploads, public.csv_import_upload_chunks, public.csv_import_upload_rows
  from public, anon, authenticated, service_role;

create function public.lock_csv_import_upload_target(p_company_id uuid, p_period_id uuid, p_hash text) returns void
language plpgsql
set search_path to 'pg_catalog', 'pg_temp'
as $$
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

create function public.begin_csv_import_upload(
  p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_source_row_count integer,
  p_skipped_rows integer[], p_row_count integer, p_chunk_count integer
) returns jsonb
language plpgsql security definer
set search_path to 'pg_catalog', 'pg_temp'
as $$
declare
  v_upload public.csv_import_uploads%rowtype;
begin
  if p_company_id is null or p_period_id is null or p_upload_id is null or p_hash is null or p_hash !~ '^[0-9a-f]{64}$'
     or p_source_row_count is null or p_source_row_count <= 0
     or p_skipped_rows is null or coalesce(array_ndims(p_skipped_rows), 1) <> 1
     or p_row_count is null or p_chunk_count is null or p_chunk_count <= 0 or p_row_count < p_chunk_count then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;

  perform public.lock_csv_import_upload_target(p_company_id, p_period_id, p_hash);
  if exists (select 1 from public.csv_import_batches b where b.id = p_upload_id) then
    if exists (select 1 from public.csv_import_batches b where b.id = p_upload_id
      and b.company_id = p_company_id and b.period_id = p_period_id and b.file_hash = p_hash) then
      return jsonb_build_object('id', p_upload_id, 'state', 'STAGED', 'received_chunks', '[]'::jsonb);
    end if;
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  perform public.period_assert_open(p_period_id);

  insert into public.csv_import_uploads (id, company_id, period_id, file_hash, source_row_count,
    parser_skipped_rows, expected_row_count, expected_chunk_count)
  values (p_upload_id, p_company_id, p_period_id, p_hash, p_source_row_count, p_skipped_rows, p_row_count, p_chunk_count)
  on conflict (id) do nothing;

  select * into v_upload from public.csv_import_uploads where id = p_upload_id for no key update;
  -- 異なる期・ハッシュで同じIDを渡す呼び出しは、採番・ハッシュロックを共有しない。
  if not found or v_upload.company_id <> p_company_id or v_upload.period_id <> p_period_id or v_upload.file_hash <> p_hash
     or v_upload.source_row_count <> p_source_row_count or v_upload.parser_skipped_rows <> p_skipped_rows
     or v_upload.expected_row_count <> p_row_count or v_upload.expected_chunk_count <> p_chunk_count
     or exists (select 1 from public.csv_import_batches b where b.id = p_upload_id) then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  return jsonb_build_object('id', p_upload_id, 'state', 'UPLOADING', 'received_chunks',
    array(select c.chunk_no from public.csv_import_upload_chunks c where c.upload_id = p_upload_id order by c.chunk_no));
exception when raise_exception then
  raise;
when others then
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$$;

create function public.append_csv_import_upload_chunk(p_company_id uuid, p_upload_id uuid, p_chunk_no integer, p_rows jsonb)
returns jsonb
language plpgsql security definer
set search_path to 'pg_catalog', 'pg_temp'
as $$
declare
  v_chunk_limit integer;
  v_count integer;
  v_digest bytea;
  v_chunk public.csv_import_upload_chunks%rowtype;
begin
  select expected_chunk_count into v_chunk_limit from public.csv_import_uploads
    where id = p_upload_id and company_id = p_company_id for no key update;
  if not found then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_UPLOAD_NOT_FOUND';
  end if;
  if p_chunk_no is null or p_chunk_no < 0 or p_chunk_no >= v_chunk_limit or jsonb_typeof(p_rows) is distinct from 'array' then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  v_count := jsonb_array_length(p_rows);
  if v_count not between 1 and 5000 then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  v_digest := sha256(convert_to(p_rows::text, 'UTF8'));
  select * into v_chunk from public.csv_import_upload_chunks where upload_id = p_upload_id and chunk_no = p_chunk_no;
  if found then
    if v_chunk.content_digest <> v_digest then
      raise exception using errcode = 'P0001', message = 'CSV_IMPORT_UPLOAD_CHUNK_CONFLICT';
    end if;
    return jsonb_build_object('chunk_no', p_chunk_no, 'row_count', v_chunk.row_count, 'already_received', true);
  end if;

  insert into public.csv_import_upload_chunks (upload_id, company_id, chunk_no, row_count, content_digest)
  values (p_upload_id, p_company_id, p_chunk_no, v_count, v_digest);
  insert into public.csv_import_upload_rows
    (upload_id, company_id, chunk_no, row_no, entry_group_id, group_seq, group_line_count, source_row,
     raw_date, raw_debit_account, raw_debit_sub_account, raw_debit_tax_code, raw_debit_amount,
     raw_credit_account, raw_credit_sub_account, raw_credit_tax_code, raw_credit_amount, raw_description,
     predicted_account_id, debit_sub_account_id, debit_tax_code_id, counter_account_id, credit_sub_account_id,
     credit_tax_code_id, parse_warnings)
  select p_upload_id, p_company_id, p_chunk_no, a.ord, r.entry_group_id, r.group_seq, r.group_line_count, r.source_row,
     r.raw_date, r.raw_debit_account, r.raw_debit_sub_account, r.raw_debit_tax_code, r.raw_debit_amount,
     r.raw_credit_account, r.raw_credit_sub_account, r.raw_credit_tax_code, r.raw_credit_amount, r.raw_description,
     r.predicted_account_id, r.debit_sub_account_id, r.debit_tax_code_id, r.counter_account_id, r.credit_sub_account_id,
     r.credit_tax_code_id, r.parse_warnings
  from jsonb_array_elements(p_rows) with ordinality as a(value, ord)
  cross join lateral jsonb_populate_record(null::public.import_staging, a.value) as r;

  update public.csv_import_uploads set updated_at = clock_timestamp() where id = p_upload_id;
  return jsonb_build_object('chunk_no', p_chunk_no, 'row_count', v_count, 'already_received', false);
exception when raise_exception then
  raise;
when others then
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$$;

create function public.commit_csv_import_upload(
  p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_confirmed_batch_id uuid
) returns uuid
language plpgsql security definer
set search_path to 'pg_catalog', 'pg_temp'
as $$
declare
  v_upload public.csv_import_uploads%rowtype;
  v_duplicate_id uuid;
  v_chunks bigint;
  v_chunk_rows bigint;
  v_last_chunk integer;
  v_rows bigint;
  v_source_rows bigint;
  v_invalid_source boolean;
begin
  if p_company_id is null or p_period_id is null or p_upload_id is null or p_hash is null or p_hash !~ '^[0-9a-f]{64}$' then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;

  perform public.lock_csv_import_upload_target(p_company_id, p_period_id, p_hash);
  select * into v_upload from public.csv_import_uploads
    where id = p_upload_id and company_id = p_company_id for no key update;
  if not found then
    if exists (select 1 from public.csv_import_batches b where b.id = p_upload_id
      and b.company_id = p_company_id and b.period_id = p_period_id and b.file_hash = p_hash) then
      return p_upload_id;
    end if;
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_UPLOAD_NOT_FOUND';
  end if;
  if v_upload.period_id <> p_period_id or v_upload.file_hash <> p_hash then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  perform public.period_assert_open(p_period_id);

  select count(*), sum(row_count), max(chunk_no) into v_chunks, v_chunk_rows, v_last_chunk
    from public.csv_import_upload_chunks where upload_id = p_upload_id;
  if v_chunks <> v_upload.expected_chunk_count or v_chunk_rows <> v_upload.expected_row_count
     or v_last_chunk <> v_upload.expected_chunk_count - 1 then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_UPLOAD_INCOMPLETE';
  end if;

  select count(*), count(distinct source_row), bool_or(source_row is null or source_row <= 0)
  into v_rows, v_source_rows, v_invalid_source from public.csv_import_upload_rows where upload_id = p_upload_id;
  if v_rows <> v_upload.expected_row_count then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_UPLOAD_INCOMPLETE';
  end if;
  if v_invalid_source or v_source_rows + cardinality(v_upload.parser_skipped_rows) <> v_upload.source_row_count
     or exists (select 1 from unnest(v_upload.parser_skipped_rows) as n where n is null or n <= 0)
     or (select count(distinct n) from unnest(v_upload.parser_skipped_rows) as n) <> cardinality(v_upload.parser_skipped_rows)
     or exists (select 1 from public.csv_import_upload_rows r
       join unnest(v_upload.parser_skipped_rows) as skipped(source_row) using (source_row) where r.upload_id = p_upload_id)
     or exists (select 1 from public.csv_import_upload_rows r where r.upload_id = p_upload_id
       group by r.source_row having count(distinct r.entry_group_id) > 1 or (count(*) > 1 and bool_or(r.entry_group_id is null)))
     or exists (select 1 from public.csv_import_upload_rows r where r.upload_id = p_upload_id
       and r.entry_group_id is null and (r.group_seq is not null or r.group_line_count is not null)) then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;
  if exists (select 1 from public.csv_import_upload_rows r where r.upload_id = p_upload_id and r.entry_group_id is not null
     group by r.entry_group_id
     having count(*) < 2 or count(*) <> count(r.group_line_count) or min(r.group_line_count) <> count(*)
        or max(r.group_line_count) <> count(*) or count(distinct r.group_seq) <> count(*)
        or min(r.group_seq) <> 1 or max(r.group_seq) <> count(*)) then
    raise exception using errcode = 'P0001', message = 'INVALID_CSV_IMPORT_BATCH';
  end if;

  select (public.find_csv_import_duplicate(p_company_id, p_hash)->>'id')::uuid into v_duplicate_id;
  if v_duplicate_id is distinct from p_confirmed_batch_id then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_CONFIRM_DUPLICATE';
  end if;

  insert into public.csv_import_batches
    (id, company_id, period_id, file_hash, source_row_count, staging_row_count, parser_skipped_rows, confirmed_batch_id)
  values (p_upload_id, p_company_id, p_period_id, p_hash, v_upload.source_row_count, v_upload.expected_row_count,
    v_upload.parser_skipped_rows, p_confirmed_batch_id);

  -- created_at の既定値は同一トランザクション内で一定。既存画面は同日内を元行番号順に並べる。
  insert into public.import_staging
    (company_id, csv_import_batch_id, entry_group_id, group_seq, group_line_count, source_row,
     raw_date, raw_debit_account, raw_debit_sub_account, raw_debit_tax_code, raw_debit_amount,
     raw_credit_account, raw_credit_sub_account, raw_credit_tax_code, raw_credit_amount, raw_description,
     predicted_account_id, debit_sub_account_id, debit_tax_code_id, counter_account_id, credit_sub_account_id,
     credit_tax_code_id, parse_warnings, is_processed)
  select r.company_id, r.upload_id, r.entry_group_id, r.group_seq, r.group_line_count, r.source_row,
     r.raw_date, r.raw_debit_account, r.raw_debit_sub_account, r.raw_debit_tax_code, r.raw_debit_amount,
     r.raw_credit_account, r.raw_credit_sub_account, r.raw_credit_tax_code, r.raw_credit_amount, r.raw_description,
     r.predicted_account_id, r.debit_sub_account_id, r.debit_tax_code_id, r.counter_account_id, r.credit_sub_account_id,
     r.credit_tax_code_id, r.parse_warnings, false
  from public.csv_import_upload_rows r where r.upload_id = p_upload_id order by r.chunk_no, r.row_no;

  delete from public.csv_import_uploads where id = p_upload_id;
  return p_upload_id;
exception when raise_exception then
  raise;
when others then
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$$;

create function public.discard_csv_import_upload(p_company_id uuid, p_upload_id uuid) returns boolean
language plpgsql security definer
set search_path to 'pg_catalog', 'pg_temp'
as $$
begin
  delete from public.csv_import_uploads where id = p_upload_id and company_id = p_company_id;
  return found;
exception when others then
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$$;

create function public.read_csv_import_uploads(p_company_id uuid)
returns table (id uuid, period_id uuid, expected_chunk_count integer, expected_row_count integer,
  received_chunk_count bigint, received_row_count bigint, created_at timestamptz, updated_at timestamptz)
language sql stable security definer
set search_path to 'pg_catalog', 'pg_temp'
as $$
  select u.id, u.period_id, u.expected_chunk_count, u.expected_row_count,
    stats.chunk_count, stats.row_count, u.created_at, u.updated_at
  from public.csv_import_uploads u
  cross join lateral (
    select count(*) as chunk_count, coalesce(sum(c.row_count), 0) as row_count
    from public.csv_import_upload_chunks c where c.upload_id = u.id
  ) stats
  where u.company_id = p_company_id
  order by u.updated_at desc, u.id;
$$;

revoke all on function public.lock_csv_import_upload_target(uuid, uuid, text) from public, anon, authenticated, service_role;
revoke all on function
  public.begin_csv_import_upload(uuid, uuid, uuid, text, integer, integer[], integer, integer),
  public.append_csv_import_upload_chunk(uuid, uuid, integer, jsonb),
  public.commit_csv_import_upload(uuid, uuid, uuid, text, uuid),
  public.discard_csv_import_upload(uuid, uuid), public.read_csv_import_uploads(uuid)
  from public, anon, authenticated, service_role;
grant execute on function
  public.begin_csv_import_upload(uuid, uuid, uuid, text, integer, integer[], integer, integer),
  public.append_csv_import_upload_chunk(uuid, uuid, integer, jsonb),
  public.commit_csv_import_upload(uuid, uuid, uuid, text, uuid),
  public.discard_csv_import_upload(uuid, uuid), public.read_csv_import_uploads(uuid)
  to anon, authenticated;

notify pgrst, 'reload schema';
commit;
