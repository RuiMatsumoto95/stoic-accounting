--
-- PostgreSQL database dump
--

-- Dumped from database version 17.6
-- Dumped by pg_dump version 17.11

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA public;


--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'standard public schema';


--
-- Name: adopt_legacy_csv_import(uuid, uuid, uuid, uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.adopt_legacy_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]) RETURNS uuid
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


--
-- Name: append_csv_import_upload_chunk(uuid, uuid, integer, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.append_csv_import_upload_chunk(p_company_id uuid, p_upload_id uuid, p_chunk_no integer, p_rows jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: begin_csv_import_upload(uuid, uuid, uuid, text, integer, integer[], integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.begin_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_row_count integer, p_chunk_count integer) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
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
$_$;


--
-- Name: bulk_delete_journal_entries(uuid, uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bulk_delete_journal_entries(p_company_id uuid, p_entry_ids uuid[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_ids uuid[];
  v_id uuid;
begin
  v_ids := public.lock_journal_entries_for_batch(p_company_id, p_entry_ids);

  foreach v_id in array v_ids loop
    perform public.record_journal_entry_version(v_id, 'DELETE');
  end loop;

  -- 確定ガードで拒否された場合は、先に書いた版も同じトランザクションで取り消される。
  delete from public.journal_entries where id = any(v_ids);
end;
$$;


--
-- Name: bulk_update_journal_entries(uuid, uuid[], date, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bulk_update_journal_entries(p_company_id uuid, p_entry_ids uuid[], p_date date DEFAULT NULL::date, p_description text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_ids uuid[];
  v_id uuid;
begin
  if p_date is null and p_description is null then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_BULK_UPDATE';
  end if;

  v_ids := public.lock_journal_entries_for_batch(p_company_id, p_entry_ids);

  -- 摘要のみの変更では UPDATE OF date の期間チェックを発火させない。
  if p_date is null then
    update public.journal_entries set description = p_description where id = any(v_ids);
  else
    update public.journal_entries
       set date = p_date, description = coalesce(p_description, description)
     where id = any(v_ids);
  end if;

  foreach v_id in array v_ids loop
    perform public.record_journal_entry_version(v_id, 'BULK_UPDATE');
  end loop;
end;
$$;


--
-- Name: bump_parent_entry_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bump_parent_entry_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  UPDATE journal_entries
  SET updated_at = NOW()
  WHERE id = COALESCE(NEW.entry_id, OLD.entry_id);
  RETURN NULL;
END;
$$;


--
-- Name: cancel_csv_import_job(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cancel_csv_import_job(p_company_id uuid, p_job_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: check_company_carry_forward(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_company_carry_forward() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  a accounts%rowtype;
begin
  if new.carry_forward_account_id is null then
    return new;
  end if;
  select * into a from accounts where id = new.carry_forward_account_id;
  if found and (a.type <> 'EQUITY' or a.bs_category is distinct from 'EQUITY' or a.parent_id is not null) then
    raise exception using errcode = 'P0001', message = 'INVALID_CARRY_FORWARD_ACCOUNT',
      detail = format('繰越先は純資産（EQUITY）の親科目に限ります: %s %s', a.code, a.name);
  end if;
  return new;
end;
$$;


--
-- Name: check_fiscal_period_entries(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_fiscal_period_entries() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_count integer;
begin
  select count(*)
    into v_count
    from journal_entries
   where period_id = new.id
     and (date < new.start_date or date > new.end_date);

  if v_count > 0 then
    raise exception using errcode = 'P0001', message = 'PERIOD_HAS_OUTSIDE_ENTRIES',
      detail = format('変更後の期間（%s〜%s）の範囲外になる仕訳が %s 件あります', new.start_date, new.end_date, v_count);
  end if;

  return new;
end;
$$;


--
-- Name: check_journal_entry_balance(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_journal_entry_balance() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_entry_id     uuid;
  v_count        integer;
  v_debit_count  integer;
  v_credit_count integer;
  v_debit_total  numeric;
  v_credit_total numeric;
begin
  if tg_table_name = 'journal_entries' then
    v_entry_id := new.id;
  elsif tg_op = 'DELETE' then
    v_entry_id := old.entry_id;
  else
    v_entry_id := new.entry_id;
  end if;

  -- 仕訳自体が削除済みなら検証不要
  if not exists (select 1 from journal_entries where id = v_entry_id) then
    return null;
  end if;

  select count(*),
         count(*) filter (where side = 'DEBIT'),
         count(*) filter (where side = 'CREDIT'),
         coalesce(sum(amount) filter (where side = 'DEBIT'), 0),
         coalesce(sum(amount) filter (where side = 'CREDIT'), 0)
    into v_count, v_debit_count, v_credit_count, v_debit_total, v_credit_total
    from journal_lines
   where entry_id = v_entry_id;

  if v_count < 2 or v_debit_count = 0 or v_credit_count = 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
      detail = format('仕訳 %s の明細が不足しています（%s 行）', v_entry_id, v_count);
  end if;

  if v_debit_total <> v_credit_total then
    raise exception using errcode = 'P0001', message = 'DEBIT_CREDIT_MISMATCH',
      detail = format('仕訳 %s: 借方合計 %s / 貸方合計 %s', v_entry_id, v_debit_total, v_credit_total);
  end if;

  return null;
end;
$$;


--
-- Name: check_journal_entry_period(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_journal_entry_period() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_start date;
  v_end   date;
begin
  select start_date, end_date
    into v_start, v_end
    from fiscal_periods
   where id = new.period_id
     for share;

  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND',
      detail = format('period_id = %s', new.period_id);
  end if;

  if new.date < v_start or new.date > v_end then
    raise exception using errcode = 'P0001', message = 'OUT_OF_PERIOD',
      detail = format('日付 %s は会計期間 %s〜%s の範囲外です', new.date, v_start, v_end);
  end if;

  return new;
end;
$$;


--
-- Name: check_opening_balance_line_account(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_opening_balance_line_account() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  a accounts%rowtype;
begin
  -- FOR SHARE: 科目の区分変更（FOR NO KEY UPDATE）と競合させ、検証から COMMIT までの間に区分を変えられないようにする。
  -- （外部キーの FOR KEY SHARE だけでは、キーを変えない UPDATE を止められない）
  select * into a from accounts where id = new.account_id and company_id = new.company_id for share;
  if not found then
    -- 存在しない／他社の科目は複合外部キーが 23503 で拒否する
    return new;
  end if;
  if not opening_balance_account_ok(a.type, a.bs_category, a.company_kind) then
    raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_ACCOUNT',
      detail = format('期首残高に使えない科目です: %s %s', a.code, a.name);
  end if;
  return new;
end;
$$;


--
-- Name: check_opening_balance_set_balanced(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_opening_balance_set_balanced() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_periods uuid[] := '{}';
  v_period  uuid;
  v_sum     numeric;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    v_periods := array_append(v_periods, old.period_id);
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    if not (new.period_id = any(v_periods)) then
      v_periods := array_append(v_periods, new.period_id);
    end if;
  end if;

  foreach v_period in array v_periods loop
    -- ヘッダーが無い（ヘッダー削除の CASCADE など）なら検証不要
    if exists (select 1 from period_opening_balance_sets where period_id = v_period) then
      select coalesce(sum(balance), 0) into v_sum from period_opening_balance_lines where period_id = v_period;
      if v_sum <> 0 then
        raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_UNBALANCED',
          detail = format('期首残高の借方・貸方が一致しません（期 %s・差額 %s）', v_period, v_sum);
      end if;
    end if;
  end loop;
  return null;
end;
$$;


--
-- Name: check_reference_number(uuid, integer, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_reference_number(p_period_id uuid, p_reference_number integer, p_exclude_entry_id uuid DEFAULT NULL::uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
begin
  if p_reference_number is null then
    return;
  end if;

  if p_reference_number < 1 or p_reference_number > 999999999 then
    raise exception using errcode = 'P0001', message = 'INVALID_REFERENCE_NUMBER',
      detail = '伝票番号は 1 以上 999999999 以下の整数で入力してください';
  end if;

  if exists (
    select 1 from journal_entries
     where period_id = p_period_id
       and reference_number = p_reference_number
       and (p_exclude_entry_id is null or id <> p_exclude_entry_id)
  ) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE_REFERENCE_NUMBER',
      detail = format('この会計期には伝票番号 %s が既に存在します', p_reference_number);
  end if;
end;
$$;


--
-- Name: clear_period_opening_balances(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.clear_period_opening_balances(p_period_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_company uuid;
  v_before  jsonb;
begin
  select company_id into v_company from fiscal_periods where id = p_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND', detail = '会計期間が見つかりません';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('period_opening_balance:' || p_period_id::text, 0));

  select jsonb_build_object(
           'memo', s.memo,
           'lines', coalesce((select jsonb_agg(jsonb_build_object('account_id', l.account_id, 'balance', l.balance)
                                               order by l.account_id)
                                from period_opening_balance_lines l where l.period_id = p_period_id), '[]'::jsonb))
    into v_before
    from period_opening_balance_sets s
   where s.period_id = p_period_id;

  if v_before is null then
    return;
  end if;

  insert into period_opening_balance_logs (company_id, period_id, action, before_data, after_data)
  values (v_company, p_period_id, 'CLEAR', v_before, null);

  delete from period_opening_balance_sets where period_id = p_period_id;   -- 明細は CASCADE
end;
$$;


--
-- Name: close_fiscal_period(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.close_fiscal_period(p_period_id uuid, p_memo text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_closed_at timestamptz;
begin
  perform 1 from fiscal_periods where id = p_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND', detail = '会計期間が見つかりません';
  end if;

  perform set_config('stoic.close_memo', coalesce(p_memo, ''), true);
  update fiscal_periods set closed_at = now() where id = p_period_id and closed_at is null
  returning closed_at into v_closed_at;
  if not found then
    perform set_config('stoic.close_memo', '', true);
    raise exception using errcode = 'P0001', message = 'PERIOD_ALREADY_CLOSED', detail = 'この期は既に確定されています';
  end if;
  perform set_config('stoic.close_memo', '', true);

  return jsonb_build_object('period_id', p_period_id, 'closed_at', v_closed_at,
                            'warnings', to_jsonb(period_close_warnings(p_period_id)));
end;
$$;


--
-- Name: commit_csv_import_upload(uuid, uuid, uuid, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.commit_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_confirmed_batch_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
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
$_$;


--
-- Name: company_seed_accounts(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.company_seed_accounts(p_kind text) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO 'public'
    AS $_$
begin
  if p_kind = 'CORPORATION' then
    return $seed_corp$
[
{"code":"100","name":"現金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"GENKIN","normalized_alias":"genkin","alias_type":"ROMAN"},{"alias":"げんきん","normalized_alias":"げんきん","alias_type":"KANA"}]},
{"code":"101","name":"小口現金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KOGUCHI","normalized_alias":"koguchi","alias_type":"ROMAN"},{"alias":"こぐちげんきん","normalized_alias":"こぐちげんきん","alias_type":"KANA"},{"alias":"koguchigenkin","normalized_alias":"koguchigenkin","alias_type":"ROMAN"}]},
{"code":"110","name":"当座預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TOUZAYO","normalized_alias":"touzayo","alias_type":"ROMAN"},{"alias":"とうざよきん","normalized_alias":"とうざよきん","alias_type":"KANA"},{"alias":"tozayokin","normalized_alias":"tozayokin","alias_type":"ROMAN"},{"alias":"toza","normalized_alias":"toza","alias_type":"ROMAN"}]},
{"code":"115","name":"普通預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"FUTSUUYO","normalized_alias":"futsuuyo","alias_type":"ROMAN"},{"alias":"ふつうよきん","normalized_alias":"ふつうよきん","alias_type":"KANA"},{"alias":"futsuyokin","normalized_alias":"futsuyokin","alias_type":"ROMAN"},{"alias":"futsu","normalized_alias":"futsu","alias_type":"ROMAN"}]},
{"code":"124","name":"定期預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TEIKIYO","normalized_alias":"teikiyo","alias_type":"ROMAN"},{"alias":"ていきよきん","normalized_alias":"ていきよきん","alias_type":"KANA"},{"alias":"teikiyokin","normalized_alias":"teikiyokin","alias_type":"ROMAN"},{"alias":"teiki","normalized_alias":"teiki","alias_type":"ROMAN"}]},
{"code":"120","name":"通知預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TSUUCHI","normalized_alias":"tsuuchi","alias_type":"ROMAN"},{"alias":"つうちよきん","normalized_alias":"つうちよきん","alias_type":"KANA"},{"alias":"tsuchiyokin","normalized_alias":"tsuchiyokin","alias_type":"ROMAN"}]},
{"code":"128","name":"定期積金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TEIKITSU","normalized_alias":"teikitsu","alias_type":"ROMAN"},{"alias":"ていきつみきん","normalized_alias":"ていきつみきん","alias_type":"KANA"},{"alias":"teikitsumikinn","normalized_alias":"teikitsumikinn","alias_type":"ROMAN"}]},
{"code":"129","name":"別段預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"BETSUDAN","normalized_alias":"betsudan","alias_type":"ROMAN"},{"alias":"べつだんよきん","normalized_alias":"べつだんよきん","alias_type":"KANA"},{"alias":"betsudanyokin","normalized_alias":"betsudanyokin","alias_type":"ROMAN"}]},
{"code":"130","name":"郵便貯金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"YUUBIN","normalized_alias":"yuubin","alias_type":"ROMAN"},{"alias":"ゆうびんちょきん","normalized_alias":"ゆうびんちょきん","alias_type":"KANA"},{"alias":"yubinchokinn","normalized_alias":"yubinchokinn","alias_type":"ROMAN"}]},
{"code":"140","name":"受取手形","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"UKETORI","normalized_alias":"uketori","alias_type":"ROMAN"},{"alias":"うけとりてがた","normalized_alias":"うけとりてがた","alias_type":"KANA"},{"alias":"uketoritetegata","normalized_alias":"uketoritetegata","alias_type":"ROMAN"},{"alias":"tegata","normalized_alias":"tegata","alias_type":"ROMAN"}]},
{"code":"143","name":"電子記録債権","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"DENSHIKI","normalized_alias":"denshiki","alias_type":"ROMAN"},{"alias":"でんしきろくさいけん","normalized_alias":"でんしきろくさいけん","alias_type":"KANA"},{"alias":"denshikirokusaiken","normalized_alias":"denshikirokusaiken","alias_type":"ROMAN"},{"alias":"denshi","normalized_alias":"denshi","alias_type":"ROMAN"}]},
{"code":"141","name":"不渡手形","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"FUWATARI","normalized_alias":"fuwatari","alias_type":"ROMAN"},{"alias":"ふわたりてがた","normalized_alias":"ふわたりてがた","alias_type":"KANA"},{"alias":"fuwataritegata","normalized_alias":"fuwataritegata","alias_type":"ROMAN"}]},
{"code":"142","name":"売掛金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"URIKAKE","normalized_alias":"urikake","alias_type":"ROMAN"},{"alias":"うりかけきん","normalized_alias":"うりかけきん","alias_type":"KANA"},{"alias":"urikakekin","normalized_alias":"urikakekin","alias_type":"ROMAN"},{"alias":"uri","normalized_alias":"uri","alias_type":"ROMAN"}]},
{"code":"149","name":"貸倒引当金(売)","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"},{"alias":"かしだおれひきあてきん","normalized_alias":"かしだおれひきあてきん","alias_type":"KANA"},{"alias":"kashidaore","normalized_alias":"kashidaore","alias_type":"ROMAN"}]},
{"code":"150","name":"有価証券","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"YUUKASHO","normalized_alias":"yuukasho","alias_type":"ROMAN"},{"alias":"ゆうかしょうけん","normalized_alias":"ゆうかしょうけん","alias_type":"KANA"},{"alias":"yukashoken","normalized_alias":"yukashoken","alias_type":"ROMAN"}]},
{"code":"160","name":"商品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHOUHIN","normalized_alias":"shouhin","alias_type":"ROMAN"},{"alias":"しょうひん","normalized_alias":"しょうひん","alias_type":"KANA"},{"alias":"shohin","normalized_alias":"shohin","alias_type":"ROMAN"}]},
{"code":"161","name":"製品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SEIHIN","normalized_alias":"seihin","alias_type":"ROMAN"},{"alias":"せいひん","normalized_alias":"せいひん","alias_type":"KANA"}]},
{"code":"166","name":"副産物作業くず","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"FUKUSAN","normalized_alias":"fukusan","alias_type":"ROMAN"}]},
{"code":"162","name":"半製品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"HANSEIHI","normalized_alias":"hanseihi","alias_type":"ROMAN"},{"alias":"はんせいひん","normalized_alias":"はんせいひん","alias_type":"KANA"},{"alias":"hanseihin","normalized_alias":"hanseihin","alias_type":"ROMAN"}]},
{"code":"164","name":"原材料","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"GENZAIRY","normalized_alias":"genzairy","alias_type":"ROMAN"},{"alias":"げんざいりょう","normalized_alias":"げんざいりょう","alias_type":"KANA"},{"alias":"genzairyo","normalized_alias":"genzairyo","alias_type":"ROMAN"}]},
{"code":"163","name":"仕掛品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHIKAKAR","normalized_alias":"shikakar","alias_type":"ROMAN"},{"alias":"しかかりひん","normalized_alias":"しかかりひん","alias_type":"KANA"},{"alias":"shikakariin","normalized_alias":"shikakariin","alias_type":"ROMAN"}]},
{"code":"165","name":"貯蔵品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOZOUHI","normalized_alias":"chozouhi","alias_type":"ROMAN"},{"alias":"ちょぞうひん","normalized_alias":"ちょぞうひん","alias_type":"KANA"},{"alias":"chozohin","normalized_alias":"chozohin","alias_type":"ROMAN"}]},
{"code":"170","name":"前渡金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEWATAS","normalized_alias":"maewatas","alias_type":"ROMAN"},{"alias":"まえわたしきん","normalized_alias":"まえわたしきん","alias_type":"KANA"},{"alias":"maewatashikin","normalized_alias":"maewatashikin","alias_type":"ROMAN"}]},
{"code":"175","name":"前払費用","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEBARAI","normalized_alias":"maebarai","alias_type":"ROMAN"},{"alias":"まえばらいひよう","normalized_alias":"まえばらいひよう","alias_type":"KANA"},{"alias":"maebaraihiyo","normalized_alias":"maebaraihiyo","alias_type":"ROMAN"}]},
{"code":"174","name":"未収収益","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MISHUUSH","normalized_alias":"mishuush","alias_type":"ROMAN"},{"alias":"みしゅうしゅうえき","normalized_alias":"みしゅうしゅうえき","alias_type":"KANA"},{"alias":"mishuushue","normalized_alias":"mishuushue","alias_type":"ROMAN"}]},
{"code":"173","name":"短期貸付金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TANKIKAS","normalized_alias":"tankikas","alias_type":"ROMAN"},{"alias":"たんきかしつけきん","normalized_alias":"たんきかしつけきん","alias_type":"KANA"},{"alias":"tankikashitsuke","normalized_alias":"tankikashitsuke","alias_type":"ROMAN"}]},
{"code":"172","name":"未収入金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MISHUUNY","normalized_alias":"mishuuny","alias_type":"ROMAN"},{"alias":"みしゅうにゅうきん","normalized_alias":"みしゅうにゅうきん","alias_type":"KANA"},{"alias":"mishunukin","normalized_alias":"mishunukin","alias_type":"ROMAN"}]},
{"code":"171","name":"立替金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TATEKAE","normalized_alias":"tatekae","alias_type":"ROMAN"},{"alias":"たてかえきん","normalized_alias":"たてかえきん","alias_type":"KANA"},{"alias":"tatekaekin","normalized_alias":"tatekaekin","alias_type":"ROMAN"}]},
{"code":"177","name":"預け金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"AZUKEKIN","normalized_alias":"azukekin","alias_type":"ROMAN"},{"alias":"あずけきん","normalized_alias":"あずけきん","alias_type":"KANA"}]},
{"code":"176","name":"仮払金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KARIBARA","normalized_alias":"karibara","alias_type":"ROMAN"},{"alias":"かりばらいきん","normalized_alias":"かりばらいきん","alias_type":"KANA"},{"alias":"karibaraikin","normalized_alias":"karibaraikin","alias_type":"ROMAN"}]},
{"code":"180","name":"仮払消費税等","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KARIBARA","normalized_alias":"karibara","alias_type":"ROMAN"},{"alias":"かりばらいしょうひぜいとう","normalized_alias":"かりばらいしょうひぜいとう","alias_type":"KANA"},{"alias":"karibaraishohizei","normalized_alias":"karibaraishohizei","alias_type":"ROMAN"},{"alias":"karishohizei","normalized_alias":"karishohizei","alias_type":"ROMAN"}]},
{"code":"199","name":"貸倒引当金(他)","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"200","name":"建物","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"TATEMONO","normalized_alias":"tatemono","alias_type":"ROMAN"},{"alias":"たてもの","normalized_alias":"たてもの","alias_type":"KANA"}]},
{"code":"201","name":"附属設備","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"FUZOKUSE","normalized_alias":"fuzokuse","alias_type":"ROMAN"},{"alias":"ふぞくせつび","normalized_alias":"ふぞくせつび","alias_type":"KANA"},{"alias":"fuzokusetubi","normalized_alias":"fuzokusetubi","alias_type":"ROMAN"}]},
{"code":"202","name":"構築物","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KOUCHIKU","normalized_alias":"kouchiku","alias_type":"ROMAN"},{"alias":"こうちくぶつ","normalized_alias":"こうちくぶつ","alias_type":"KANA"},{"alias":"kochikubutsu","normalized_alias":"kochikubutsu","alias_type":"ROMAN"}]},
{"code":"203","name":"機械装置","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KIKAISO","normalized_alias":"kikaiso","alias_type":"ROMAN"},{"alias":"きかいそうち","normalized_alias":"きかいそうち","alias_type":"KANA"},{"alias":"kikaisouchi","normalized_alias":"kikaisouchi","alias_type":"ROMAN"},{"alias":"kikai","normalized_alias":"kikai","alias_type":"ROMAN"}]},
{"code":"204","name":"車両運搬具","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"SHARYOU","normalized_alias":"sharyou","alias_type":"ROMAN"},{"alias":"しゃりょううんぱんぐ","normalized_alias":"しゃりょううんぱんぐ","alias_type":"KANA"},{"alias":"sharyounpangu","normalized_alias":"sharyounpangu","alias_type":"ROMAN"},{"alias":"sharyo","normalized_alias":"sharyo","alias_type":"ROMAN"}]},
{"code":"205","name":"工具器具備品","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KOUGUKI","normalized_alias":"kouguki","alias_type":"ROMAN"},{"alias":"こうぐきぐびひん","normalized_alias":"こうぐきぐびひん","alias_type":"KANA"},{"alias":"kogukigubihin","normalized_alias":"kogukigubihin","alias_type":"ROMAN"},{"alias":"bihin","normalized_alias":"bihin","alias_type":"ROMAN"}]},
{"code":"208","name":"一括償却資産","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"IKKATSUS","normalized_alias":"ikkatsus","alias_type":"ROMAN"},{"alias":"いっかつしょうきゃくしさん","normalized_alias":"いっかつしょうきゃくしさん","alias_type":"KANA"},{"alias":"ikkatsu","normalized_alias":"ikkatsu","alias_type":"ROMAN"}]},
{"code":"209","name":"減価償却累計額","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"GENKARUI","normalized_alias":"genkarui","alias_type":"ROMAN"},{"alias":"げんかしょうきゃくるいけいがく","normalized_alias":"げんかしょうきゃくるいけいがく","alias_type":"KANA"},{"alias":"ruikei","normalized_alias":"ruikei","alias_type":"ROMAN"}]},
{"code":"210","name":"土地","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TOCHI","normalized_alias":"tochi","alias_type":"ROMAN"},{"alias":"とち","normalized_alias":"とち","alias_type":"KANA"}]},
{"code":"211","name":"建設仮勘定","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KENSETSU","normalized_alias":"kensetsu","alias_type":"ROMAN"},{"alias":"けんせつかりかんじょう","normalized_alias":"けんせつかりかんじょう","alias_type":"KANA"}]},
{"code":"220","name":"電話加入権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"DENWA","normalized_alias":"denwa","alias_type":"ROMAN"},{"alias":"でんわかにゅうけん","normalized_alias":"でんわかにゅうけん","alias_type":"KANA"},{"alias":"denwakanyuken","normalized_alias":"denwakanyuken","alias_type":"ROMAN"}]},
{"code":"221","name":"施設利用権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"SHISETSU","normalized_alias":"shisetsu","alias_type":"ROMAN"}]},
{"code":"222","name":"工業所有権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KOUGYOU","normalized_alias":"kougyou","alias_type":"ROMAN"}]},
{"code":"223","name":"営業権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"EIGYOU","normalized_alias":"eigyou","alias_type":"ROMAN"}]},
{"code":"224","name":"借地権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHAKUCHI","normalized_alias":"shakuchi","alias_type":"ROMAN"}]},
{"code":"225","name":"ソフトウェア","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"SOFUTO","normalized_alias":"sofuto","alias_type":"ROMAN"},{"alias":"そふとうえあ","normalized_alias":"そふとうえあ","alias_type":"KANA"},{"alias":"software","normalized_alias":"software","alias_type":"ROMAN"},{"alias":"soft","normalized_alias":"soft","alias_type":"ROMAN"}]},
{"code":"240","name":"投資有価証券","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TOUSHIYU","normalized_alias":"toushiyu","alias_type":"ROMAN"},{"alias":"とうしゆうかしょうけん","normalized_alias":"とうしゆうかしょうけん","alias_type":"KANA"},{"alias":"toshiyukashoken","normalized_alias":"toshiyukashoken","alias_type":"ROMAN"}]},
{"code":"249","name":"関係会社株式","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KANKEIGA","normalized_alias":"kankeiga","alias_type":"ROMAN"},{"alias":"かんけいがいしゃかぶしき","normalized_alias":"かんけいがいしゃかぶしき","alias_type":"KANA"}]},
{"code":"241","name":"出資金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHUSSHI","normalized_alias":"shusshi","alias_type":"ROMAN"}]},
{"code":"250","name":"関係会社出資金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KANKEIGA","normalized_alias":"kankeiga","alias_type":"ROMAN"}]},
{"code":"242","name":"敷金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHIKIKIN","normalized_alias":"shikikin","alias_type":"ROMAN"},{"alias":"しききん","normalized_alias":"しききん","alias_type":"KANA"}]},
{"code":"243","name":"差入保証金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SASHIIRE","normalized_alias":"sashiire","alias_type":"ROMAN"},{"alias":"さしいれほしょうきん","normalized_alias":"さしいれほしょうきん","alias_type":"KANA"},{"alias":"sashiirehoshokin","normalized_alias":"sashiirehoshokin","alias_type":"ROMAN"},{"alias":"hosho","normalized_alias":"hosho","alias_type":"ROMAN"}]},
{"code":"244","name":"長期貸付金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIKA","normalized_alias":"choukika","alias_type":"ROMAN"},{"alias":"ちょうきかしつけきん","normalized_alias":"ちょうきかしつけきん","alias_type":"KANA"},{"alias":"chokikashitsuke","normalized_alias":"chokikashitsuke","alias_type":"ROMAN"}]},
{"code":"245","name":"長期固定性預金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIKO","normalized_alias":"choukiko","alias_type":"ROMAN"}]},
{"code":"246","name":"長期滞留債権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKITA","normalized_alias":"choukita","alias_type":"ROMAN"}]},
{"code":"247","name":"長期前払費用","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIMA","normalized_alias":"choukima","alias_type":"ROMAN"}]},
{"code":"253","name":"前払年金費用","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEBARAI","normalized_alias":"maebarai","alias_type":"ROMAN"}]},
{"code":"248","name":"繰延税金資産","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KURINOBE","normalized_alias":"kurinobe","alias_type":"ROMAN"},{"alias":"くりのべぜいきんしさん","normalized_alias":"くりのべぜいきんしさん","alias_type":"KANA"},{"alias":"kurinobezeikin","normalized_alias":"kurinobezeikin","alias_type":"ROMAN"}]},
{"code":"251","name":"預託金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"YOTAKU","normalized_alias":"yotaku","alias_type":"ROMAN"}]},
{"code":"252","name":"貸倒引当金(投)","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"260","name":"創立費","type":"ASSET","bs_category":"DEFERRED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"SOURITSU","normalized_alias":"souritsu","alias_type":"ROMAN"}]},
{"code":"261","name":"開業費","type":"ASSET","bs_category":"DEFERRED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KAIGYOU","normalized_alias":"kaigyou","alias_type":"ROMAN"}]},
{"code":"262","name":"開発費","type":"ASSET","bs_category":"DEFERRED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KAIHATSU","normalized_alias":"kaihatsu","alias_type":"ROMAN"}]},
{"code":"400","name":"支払手形","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHIHARAI","normalized_alias":"shiharai","alias_type":"ROMAN"},{"alias":"しはらいてがた","normalized_alias":"しはらいてがた","alias_type":"KANA"},{"alias":"shiharaitegata","normalized_alias":"shiharaitegata","alias_type":"ROMAN"}]},
{"code":"401","name":"電子記録債務","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"DENSHIKI","normalized_alias":"denshiki","alias_type":"ROMAN"},{"alias":"でんしきろくさいむ","normalized_alias":"でんしきろくさいむ","alias_type":"KANA"},{"alias":"denshikirokusaimu","normalized_alias":"denshikirokusaimu","alias_type":"ROMAN"}]},
{"code":"405","name":"買掛金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KAIKAKE","normalized_alias":"kaikake","alias_type":"ROMAN"},{"alias":"かいかけきん","normalized_alias":"かいかけきん","alias_type":"KANA"},{"alias":"kaikakekin","normalized_alias":"kaikakekin","alias_type":"ROMAN"},{"alias":"kai","normalized_alias":"kai","alias_type":"ROMAN"}]},
{"code":"406","name":"設備支払手形","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SETSUBI","normalized_alias":"setsubi","alias_type":"ROMAN"}]},
{"code":"410","name":"短期借入金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TANKIKAR","normalized_alias":"tankikar","alias_type":"ROMAN"},{"alias":"たんきかりいれきん","normalized_alias":"たんきかりいれきん","alias_type":"KANA"},{"alias":"tankikariirekin","normalized_alias":"tankikariirekin","alias_type":"ROMAN"},{"alias":"tanki","normalized_alias":"tanki","alias_type":"ROMAN"}]},
{"code":"420","name":"未払金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIK","normalized_alias":"miharaik","alias_type":"ROMAN"},{"alias":"みばらいきん","normalized_alias":"みばらいきん","alias_type":"KANA"},{"alias":"mibaraikin","normalized_alias":"mibaraikin","alias_type":"ROMAN"}]},
{"code":"426","name":"未払費用","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIH","normalized_alias":"miharaih","alias_type":"ROMAN"},{"alias":"みばらいひよう","normalized_alias":"みばらいひよう","alias_type":"KANA"},{"alias":"mibaraihiyo","normalized_alias":"mibaraihiyo","alias_type":"ROMAN"}]},
{"code":"421","name":"未払配当金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIH","normalized_alias":"miharaih","alias_type":"ROMAN"}]},
{"code":"422","name":"未払役員賞与","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIY","normalized_alias":"miharaiy","alias_type":"ROMAN"}]},
{"code":"423","name":"未払法人税等","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIH","normalized_alias":"miharaih","alias_type":"ROMAN"},{"alias":"みばらいほうじんぜいとう","normalized_alias":"みばらいほうじんぜいとう","alias_type":"KANA"},{"alias":"mibaraihojinzei","normalized_alias":"mibaraihojinzei","alias_type":"ROMAN"}]},
{"code":"425","name":"未払消費税等","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIS","normalized_alias":"miharais","alias_type":"ROMAN"},{"alias":"みばらいしょうひぜいとう","normalized_alias":"みばらいしょうひぜいとう","alias_type":"KANA"},{"alias":"mibaraishohizei","normalized_alias":"mibaraishohizei","alias_type":"ROMAN"}]},
{"code":"430","name":"前受金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEUKEKI","normalized_alias":"maeukeki","alias_type":"ROMAN"},{"alias":"まえうけきん","normalized_alias":"まえうけきん","alias_type":"KANA"},{"alias":"maeukekin","normalized_alias":"maeukekin","alias_type":"ROMAN"}]},
{"code":"427","name":"預り金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"AZUKARIK","normalized_alias":"azukarik","alias_type":"ROMAN"},{"alias":"あずかりきん","normalized_alias":"あずかりきん","alias_type":"KANA"},{"alias":"azukarikin","normalized_alias":"azukarikin","alias_type":"ROMAN"}]},
{"code":"431","name":"前受収益","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEUKESH","normalized_alias":"maeukesh","alias_type":"ROMAN"}]},
{"code":"429","name":"預り保証金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"AZUKARIH","normalized_alias":"azukarih","alias_type":"ROMAN"}]},
{"code":"428","name":"仮受金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KARIUKEK","normalized_alias":"kariukek","alias_type":"ROMAN"},{"alias":"かりうけきん","normalized_alias":"かりうけきん","alias_type":"KANA"},{"alias":"kariukekin","normalized_alias":"kariukekin","alias_type":"ROMAN"}]},
{"code":"432","name":"割引手形","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"WARIBIKI","normalized_alias":"waribiki","alias_type":"ROMAN"}]},
{"code":"435","name":"裏書手形","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"URAGAKI","normalized_alias":"uragaki","alias_type":"ROMAN"}]},
{"code":"440","name":"仮受消費税等","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KARIUKES","normalized_alias":"kariukes","alias_type":"ROMAN"},{"alias":"かりうけしょうひぜいとう","normalized_alias":"かりうけしょうひぜいとう","alias_type":"KANA"},{"alias":"kariukeshohizei","normalized_alias":"kariukeshohizei","alias_type":"ROMAN"},{"alias":"karishohizei","normalized_alias":"karishohizei","alias_type":"ROMAN"}]},
{"code":"470","name":"長期借入金","type":"LIABILITY","bs_category":"FIXED_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIKA","normalized_alias":"choukika","alias_type":"ROMAN"},{"alias":"ちょうきかりいれきん","normalized_alias":"ちょうきかりいれきん","alias_type":"KANA"},{"alias":"chokikariirekin","normalized_alias":"chokikariirekin","alias_type":"ROMAN"},{"alias":"choki","normalized_alias":"choki","alias_type":"ROMAN"}]},
{"code":"475","name":"長期未払金","type":"LIABILITY","bs_category":"FIXED_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIMI","normalized_alias":"choukimi","alias_type":"ROMAN"}]},
{"code":"476","name":"繰延税金負債","type":"LIABILITY","bs_category":"FIXED_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KURINOBE","normalized_alias":"kurinobe","alias_type":"ROMAN"}]},
{"code":"490","name":"退職給付引当金","type":"LIABILITY","bs_category":"FIXED_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TAISHOKU","normalized_alias":"taishoku","alias_type":"ROMAN"},{"alias":"たいしょくきゅうふひきあてきん","normalized_alias":"たいしょくきゅうふひきあてきん","alias_type":"KANA"}]},
{"code":"500","name":"資本金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHIHONKI","normalized_alias":"shihonki","alias_type":"ROMAN"},{"alias":"しほんきん","normalized_alias":"しほんきん","alias_type":"KANA"},{"alias":"shihonkin","normalized_alias":"shihonkin","alias_type":"ROMAN"}]},
{"code":"510","name":"新株式申込証拠金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHINKABU","normalized_alias":"shinkabu","alias_type":"ROMAN"}]},
{"code":"520","name":"資本準備金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHIHONJU","normalized_alias":"shihonju","alias_type":"ROMAN"},{"alias":"しほんじゅんびきん","normalized_alias":"しほんじゅんびきん","alias_type":"KANA"},{"alias":"shihonzunbikin","normalized_alias":"shihonzunbikin","alias_type":"ROMAN"}]},
{"code":"525","name":"資本金及び準備金減少差益","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"GENSHISA","normalized_alias":"genshisa","alias_type":"ROMAN"}]},
{"code":"526","name":"自己株式処分差額","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"JIKOKABU","normalized_alias":"jikokabu","alias_type":"ROMAN"}]},
{"code":"530","name":"利益準備金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"RIEKIJUN","normalized_alias":"riekijun","alias_type":"ROMAN"},{"alias":"りえきじゅんびきん","normalized_alias":"りえきじゅんびきん","alias_type":"KANA"},{"alias":"riekijunbikin","normalized_alias":"riekijunbikin","alias_type":"ROMAN"}]},
{"code":"535","name":"別途積立金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"BETTOTSU","normalized_alias":"bettotsu","alias_type":"ROMAN"}]},
{"code":"540","name":"繰越利益","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KURIKOSH","normalized_alias":"kurikosh","alias_type":"ROMAN"},{"alias":"くりこしりえき","normalized_alias":"くりこしりえき","alias_type":"KANA"},{"alias":"kurikoshirieki","normalized_alias":"kurikoshirieki","alias_type":"ROMAN"},{"alias":"kurikoshi","normalized_alias":"kurikoshi","alias_type":"ROMAN"}]},
{"code":"550","name":"自己株式","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"JIKOKABU","normalized_alias":"jikokabu","alias_type":"ROMAN"}]},
{"code":"560","name":"自己株式申込証拠金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"JIKOKABU","normalized_alias":"jikokabu","alias_type":"ROMAN"}]},
{"code":"570","name":"その他有価証券評価差額金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SONOTAYU","normalized_alias":"sonotayu","alias_type":"ROMAN"}]},
{"code":"575","name":"繰延ヘッジ損益","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KURINOBE","normalized_alias":"kurinobe","alias_type":"ROMAN"}]},
{"code":"580","name":"土地再評価差額金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TOCHISAI","normalized_alias":"tochisai","alias_type":"ROMAN"}]},
{"code":"590","name":"新株予約権","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHINKABU","normalized_alias":"shinkabu","alias_type":"ROMAN"}]},
{"code":"700","name":"売上高","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES","aliases":[{"alias":"URIAGE","normalized_alias":"uriage","alias_type":"ROMAN"},{"alias":"うりあげだか","normalized_alias":"うりあげだか","alias_type":"KANA"}]},
{"code":"707","name":"売上値引高","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES_RETURN","aliases":[{"alias":"URIAGENE","normalized_alias":"uriagene","alias_type":"ROMAN"}]},
{"code":"708","name":"売上戻り高","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES_RETURN","aliases":[{"alias":"URIAGEMO","normalized_alias":"uriagemo","alias_type":"ROMAN"}]},
{"code":"709","name":"売上割戻し高","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES_RETURN","aliases":[{"alias":"URIAGEWA","normalized_alias":"uriagewa","alias_type":"ROMAN"}]},
{"code":"710","name":"役務収益","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES","aliases":[{"alias":"EKIMUSHU","normalized_alias":"ekimushu","alias_type":"ROMAN"},{"alias":"やくむしゅうえき","normalized_alias":"やくむしゅうえき","alias_type":"KANA"},{"alias":"yakumushueki","normalized_alias":"yakumushueki","alias_type":"ROMAN"}]},
{"code":"720","name":"期首商品棚卸高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"NONE","aliases":[{"alias":"KISHUSHO","normalized_alias":"kishusho","alias_type":"ROMAN"},{"alias":"きしゅしょうひんたなおろしだか","normalized_alias":"きしゅしょうひんたなおろしだか","alias_type":"KANA"},{"alias":"kishu","normalized_alias":"kishu","alias_type":"ROMAN"}]},
{"code":"725","name":"仕入高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"PURCHASE","aliases":[{"alias":"SHIIREDA","normalized_alias":"shiireda","alias_type":"ROMAN"},{"alias":"しいれだか","normalized_alias":"しいれだか","alias_type":"KANA"},{"alias":"shiiredaka","normalized_alias":"shiiredaka","alias_type":"ROMAN"},{"alias":"shiire","normalized_alias":"shiire","alias_type":"ROMAN"}]},
{"code":"729","name":"仕入値引高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"SHIIRENE","normalized_alias":"shiirene","alias_type":"ROMAN"}]},
{"code":"730","name":"仕入戻し高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"SHIIREMO","normalized_alias":"shiiremo","alias_type":"ROMAN"}]},
{"code":"731","name":"仕入割戻し高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"SHIIREWA","normalized_alias":"shiirewa","alias_type":"ROMAN"}]},
{"code":"739","name":"他勘定振替高(商)","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"NONE","aliases":[{"alias":"TAKANJO","normalized_alias":"takanjo","alias_type":"ROMAN"}]},
{"code":"737","name":"期末商品棚卸高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"NONE","aliases":[{"alias":"KIMATSUS","normalized_alias":"kimatsus","alias_type":"ROMAN"},{"alias":"きまつしょうひんたなおろしだか","normalized_alias":"きまつしょうひんたなおろしだか","alias_type":"KANA"},{"alias":"kimatsu","normalized_alias":"kimatsu","alias_type":"ROMAN"}]},
{"code":"740","name":"役員報酬","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"YAKUINHO","normalized_alias":"yakuinho","alias_type":"ROMAN"},{"alias":"やくいんほうしゅう","normalized_alias":"やくいんほうしゅう","alias_type":"KANA"},{"alias":"yakuinhoshu","normalized_alias":"yakuinhoshu","alias_type":"ROMAN"}]},
{"code":"790","name":"役員賞与","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"YAKUINSH","normalized_alias":"yakuinsh","alias_type":"ROMAN"}]},
{"code":"741","name":"給料手当","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"KYUURYOU","normalized_alias":"kyuuryou","alias_type":"ROMAN"},{"alias":"きゅうりょうてあて","normalized_alias":"きゅうりょうてあて","alias_type":"KANA"},{"alias":"kyuryoteate","normalized_alias":"kyuryoteate","alias_type":"ROMAN"},{"alias":"kyuryo","normalized_alias":"kyuryo","alias_type":"ROMAN"}]},
{"code":"744","name":"雑給","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"ZAKKYUU","normalized_alias":"zakkyuu","alias_type":"ROMAN"},{"alias":"ざっきゅう","normalized_alias":"ざっきゅう","alias_type":"KANA"}]},
{"code":"742","name":"賞与","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"SHOUYO","normalized_alias":"shouyo","alias_type":"ROMAN"},{"alias":"しょうよ","normalized_alias":"しょうよ","alias_type":"KANA"},{"alias":"shoyo","normalized_alias":"shoyo","alias_type":"ROMAN"}]},
{"code":"743","name":"退職金","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"TAISHOKU","normalized_alias":"taishoku","alias_type":"ROMAN"},{"alias":"たいしょくきん","normalized_alias":"たいしょくきん","alias_type":"KANA"},{"alias":"taishokukin","normalized_alias":"taishokukin","alias_type":"ROMAN"}]},
{"code":"745","name":"法定福利費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"HOUTEI","normalized_alias":"houtei","alias_type":"ROMAN"},{"alias":"ほうていふくりひ","normalized_alias":"ほうていふくりひ","alias_type":"KANA"},{"alias":"hoteifukurihi","normalized_alias":"hoteifukurihi","alias_type":"ROMAN"},{"alias":"shakai","normalized_alias":"shakai","alias_type":"ROMAN"}]},
{"code":"746","name":"福利厚生費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"FUKURI","normalized_alias":"fukuri","alias_type":"ROMAN"},{"alias":"ふくりこうせいひ","normalized_alias":"ふくりこうせいひ","alias_type":"KANA"},{"alias":"fukurikoseihi","normalized_alias":"fukurikoseihi","alias_type":"ROMAN"}]},
{"code":"747","name":"退職給付費用","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"TAISHOKU","normalized_alias":"taishoku","alias_type":"ROMAN"}]},
{"code":"749","name":"採用教育費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SAIYOU","normalized_alias":"saiyou","alias_type":"ROMAN"},{"alias":"さいようきょういくひ","normalized_alias":"さいようきょういくひ","alias_type":"KANA"},{"alias":"saiyo","normalized_alias":"saiyo","alias_type":"ROMAN"}]},
{"code":"750","name":"外注費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"GAICHUU","normalized_alias":"gaichuu","alias_type":"ROMAN"},{"alias":"がいちゅうひ","normalized_alias":"がいちゅうひ","alias_type":"KANA"},{"alias":"gaichuhi","normalized_alias":"gaichuhi","alias_type":"ROMAN"}]},
{"code":"751","name":"荷造運賃","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"NIZUKURI","normalized_alias":"nizukuri","alias_type":"ROMAN"},{"alias":"にづくりうんちん","normalized_alias":"にづくりうんちん","alias_type":"KANA"},{"alias":"nizukuriunchin","normalized_alias":"nizukuriunchin","alias_type":"ROMAN"},{"alias":"unchin","normalized_alias":"unchin","alias_type":"ROMAN"}]},
{"code":"752","name":"広告宣伝費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"KOUKOKU","normalized_alias":"koukoku","alias_type":"ROMAN"},{"alias":"こうこくせんでんひ","normalized_alias":"こうこくせんでんひ","alias_type":"KANA"},{"alias":"kokokusendenhi","normalized_alias":"kokokusendenhi","alias_type":"ROMAN"},{"alias":"kokoku","normalized_alias":"kokoku","alias_type":"ROMAN"}]},
{"code":"753","name":"交際費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"KOUSAI","normalized_alias":"kousai","alias_type":"ROMAN"},{"alias":"こうさいひ","normalized_alias":"こうさいひ","alias_type":"KANA"},{"alias":"kosaihi","normalized_alias":"kosaihi","alias_type":"ROMAN"},{"alias":"settai","normalized_alias":"settai","alias_type":"ROMAN"}]},
{"code":"754","name":"会議費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"KAIGI","normalized_alias":"kaigi","alias_type":"ROMAN"},{"alias":"かいぎひ","normalized_alias":"かいぎひ","alias_type":"KANA"},{"alias":"kaigihi","normalized_alias":"kaigihi","alias_type":"ROMAN"}]},
{"code":"755","name":"旅費交通費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"RYOHI","normalized_alias":"ryohi","alias_type":"ROMAN"},{"alias":"りょひこうつうひ","normalized_alias":"りょひこうつうひ","alias_type":"KANA"},{"alias":"ryohikotsuhi","normalized_alias":"ryohikotsuhi","alias_type":"ROMAN"},{"alias":"kotsu","normalized_alias":"kotsu","alias_type":"ROMAN"}]},
{"code":"756","name":"通信費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"TSUUSHIN","normalized_alias":"tsuushin","alias_type":"ROMAN"},{"alias":"つうしんひ","normalized_alias":"つうしんひ","alias_type":"KANA"},{"alias":"tsushinhi","normalized_alias":"tsushinhi","alias_type":"ROMAN"}]},
{"code":"757","name":"販売手数料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"HANBAITE","normalized_alias":"hanbaite","alias_type":"ROMAN"},{"alias":"はんばいてすうりょう","normalized_alias":"はんばいてすうりょう","alias_type":"KANA"},{"alias":"hanbaitesuryo","normalized_alias":"hanbaitesuryo","alias_type":"ROMAN"}]},
{"code":"758","name":"販売促進費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"HANBAISO","normalized_alias":"hanbaiso","alias_type":"ROMAN"},{"alias":"はんばいそくしんひ","normalized_alias":"はんばいそくしんひ","alias_type":"KANA"},{"alias":"hanbaisokushinhi","normalized_alias":"hanbaisokushinhi","alias_type":"ROMAN"}]},
{"code":"760","name":"消耗品費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHOUMOU","normalized_alias":"shoumou","alias_type":"ROMAN"},{"alias":"しょうもうひんひ","normalized_alias":"しょうもうひんひ","alias_type":"KANA"},{"alias":"shomohimpihi","normalized_alias":"shomohimpihi","alias_type":"ROMAN"},{"alias":"shomo","normalized_alias":"shomo","alias_type":"ROMAN"}]},
{"code":"761","name":"事務用品費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"JIMUYOU","normalized_alias":"jimuyou","alias_type":"ROMAN"},{"alias":"じむようひんひ","normalized_alias":"じむようひんひ","alias_type":"KANA"},{"alias":"jimuyohinhi","normalized_alias":"jimuyohinhi","alias_type":"ROMAN"}]},
{"code":"762","name":"修繕費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHUUZEN","normalized_alias":"shuuzen","alias_type":"ROMAN"},{"alias":"しゅうぜんひ","normalized_alias":"しゅうぜんひ","alias_type":"KANA"},{"alias":"shuzenhi","normalized_alias":"shuzenhi","alias_type":"ROMAN"}]},
{"code":"763","name":"水道光熱費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SUIDOU","normalized_alias":"suidou","alias_type":"ROMAN"},{"alias":"すいどうこうねつひ","normalized_alias":"すいどうこうねつひ","alias_type":"KANA"},{"alias":"suidokonetuhi","normalized_alias":"suidokonetuhi","alias_type":"ROMAN"},{"alias":"konetsu","normalized_alias":"konetsu","alias_type":"ROMAN"}]},
{"code":"764","name":"新聞図書費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHINBUN","normalized_alias":"shinbun","alias_type":"ROMAN"},{"alias":"しんぶんとしょひ","normalized_alias":"しんぶんとしょひ","alias_type":"KANA"},{"alias":"shinbuntoshohi","normalized_alias":"shinbuntoshohi","alias_type":"ROMAN"}]},
{"code":"765","name":"諸会費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"SHOKAIHI","normalized_alias":"shokaihi","alias_type":"ROMAN"},{"alias":"しょかいひ","normalized_alias":"しょかいひ","alias_type":"KANA"}]},
{"code":"766","name":"支払手数料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHIHARAI","normalized_alias":"shiharai","alias_type":"ROMAN"},{"alias":"しはらいてすうりょう","normalized_alias":"しはらいてすうりょう","alias_type":"KANA"},{"alias":"shiharaitesuryo","normalized_alias":"shiharaitesuryo","alias_type":"ROMAN"},{"alias":"tesuryo","normalized_alias":"tesuryo","alias_type":"ROMAN"}]},
{"code":"767","name":"車両費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHARYOU","normalized_alias":"sharyou","alias_type":"ROMAN"},{"alias":"しゃりょうひ","normalized_alias":"しゃりょうひ","alias_type":"KANA"},{"alias":"sharyohi","normalized_alias":"sharyohi","alias_type":"ROMAN"}]},
{"code":"781","name":"地代家賃","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"CHIDAI","normalized_alias":"chidai","alias_type":"ROMAN"}]},
{"code":"782","name":"賃借料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"CHINSHAK","normalized_alias":"chinshak","alias_type":"ROMAN"}]},
{"code":"768","name":"リース料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"RI-SU","normalized_alias":"ri-su","alias_type":"ROMAN"}]},
{"code":"770","name":"保険料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"HOKEN","normalized_alias":"hoken","alias_type":"ROMAN"}]},
{"code":"783","name":"租税公課","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"SOZEI","normalized_alias":"sozei","alias_type":"ROMAN"}]},
{"code":"771","name":"支払報酬料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHIHARAI","normalized_alias":"shiharai","alias_type":"ROMAN"}]},
{"code":"772","name":"寄付金","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"KIFUKIN","normalized_alias":"kifukin","alias_type":"ROMAN"}]},
{"code":"773","name":"研究開発費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"KENKYUU","normalized_alias":"kenkyuu","alias_type":"ROMAN"}]},
{"code":"780","name":"減価償却費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"GENKASHO","normalized_alias":"genkasho","alias_type":"ROMAN"}]},
{"code":"784","name":"長期前払費用償却","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"CHOUKIMA","normalized_alias":"choukima","alias_type":"ROMAN"}]},
{"code":"785","name":"繰延資産償却(販)","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"KURINOBE","normalized_alias":"kurinobe","alias_type":"ROMAN"}]},
{"code":"786","name":"貸倒損失(販)","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"787","name":"貸倒引当金繰入額(販)","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"789","name":"雑費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"ZAPPI","normalized_alias":"zappi","alias_type":"ROMAN"}]},
{"code":"800","name":"受取利息","type":"REVENUE","bs_category":null,"pl_category":"NON_OP_INCOME","default_tax_code":"NON_TAXABLE_SALES","aliases":[{"alias":"UKETORIR","normalized_alias":"uketorir","alias_type":"ROMAN"}]},
{"code":"801","name":"受取配当金","type":"REVENUE","bs_category":null,"pl_category":"NON_OP_INCOME","default_tax_code":"NONE","aliases":[{"alias":"UKETORIH","normalized_alias":"uketorih","alias_type":"ROMAN"}]},
{"code":"802","name":"仕入割引","type":"REVENUE","bs_category":null,"pl_category":"NON_OP_INCOME","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"SHIIREWA","normalized_alias":"shiirewa","alias_type":"ROMAN"}]},
{"code":"803","name":"有価証券売却益","type":"REVENUE","bs_category":null,"pl_category":"NON_OP_INCOME","default_tax_code":"NONE","aliases":[{"alias":"YUUKASHO","normalized_alias":"yuukasho","alias_type":"ROMAN"}]},
{"code":"804","name":"貸倒引当金戻入額","type":"REVENUE","bs_category":null,"pl_category":"NON_OP_INCOME","default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"816","name":"雑収入","type":"REVENUE","bs_category":null,"pl_category":"NON_OP_INCOME","default_tax_code":"SALES","aliases":[{"alias":"ZATSUSHU","normalized_alias":"zatsushu","alias_type":"ROMAN"}]},
{"code":"830","name":"支払利息","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"NONE","aliases":[{"alias":"SHIHARAI","normalized_alias":"shiharai","alias_type":"ROMAN"}]},
{"code":"831","name":"割引料","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"NONE","aliases":[{"alias":"WARIBIKI","normalized_alias":"waribiki","alias_type":"ROMAN"}]},
{"code":"837","name":"手形売却損","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"NONE","aliases":[{"alias":"TEGATABA","normalized_alias":"tegataba","alias_type":"ROMAN"}]},
{"code":"838","name":"電子記録債権売却損","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"NONE","aliases":[{"alias":"DENSHIKI","normalized_alias":"denshiki","alias_type":"ROMAN"}]},
{"code":"832","name":"貸倒損失(外)","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"833","name":"売上割引","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"SALES_RETURN","aliases":[{"alias":"URIAGEWA","normalized_alias":"uriagewa","alias_type":"ROMAN"}]},
{"code":"834","name":"有価証券売却損","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"NONE","aliases":[{"alias":"YUUKASHO","normalized_alias":"yuukasho","alias_type":"ROMAN"}]},
{"code":"835","name":"繰延資産償却(外)","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"NONE","aliases":[{"alias":"KURINOBE","normalized_alias":"kurinobe","alias_type":"ROMAN"}]},
{"code":"836","name":"貸倒引当金繰入額(外)","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"846","name":"雑損失","type":"EXPENSE","bs_category":null,"pl_category":"NON_OP_EXPENSE","default_tax_code":"PURCHASE","aliases":[{"alias":"ZATSUSON","normalized_alias":"zatsuson","alias_type":"ROMAN"}]},
{"code":"913","name":"前期損益修正益","type":"REVENUE","bs_category":null,"pl_category":"EXTRA_INCOME","default_tax_code":"NONE","aliases":[{"alias":"ZENKISON","normalized_alias":"zenkison","alias_type":"ROMAN"}]},
{"code":"900","name":"固定資産売却益","type":"REVENUE","bs_category":null,"pl_category":"EXTRA_INCOME","default_tax_code":"SALES","aliases":[{"alias":"KOTEISHI","normalized_alias":"koteishi","alias_type":"ROMAN"}]},
{"code":"901","name":"投資有価証券売却益","type":"REVENUE","bs_category":null,"pl_category":"EXTRA_INCOME","default_tax_code":"NONE","aliases":[{"alias":"TOUSHISH","normalized_alias":"toushish","alias_type":"ROMAN"}]},
{"code":"933","name":"前期損益修正損","type":"EXPENSE","bs_category":null,"pl_category":"EXTRA_LOSS","default_tax_code":"NONE","aliases":[{"alias":"ZENKISON","normalized_alias":"zenkison","alias_type":"ROMAN"}]},
{"code":"920","name":"固定資産売却損","type":"EXPENSE","bs_category":null,"pl_category":"EXTRA_LOSS","default_tax_code":"NONE","aliases":[{"alias":"KOTEISHI","normalized_alias":"koteishi","alias_type":"ROMAN"}]},
{"code":"921","name":"固定資産除却損","type":"EXPENSE","bs_category":null,"pl_category":"EXTRA_LOSS","default_tax_code":"NONE","aliases":[{"alias":"KOTEISHI","normalized_alias":"koteishi","alias_type":"ROMAN"}]},
{"code":"922","name":"投資有価証券売却損","type":"EXPENSE","bs_category":null,"pl_category":"EXTRA_LOSS","default_tax_code":"NONE","aliases":[{"alias":"TOUSHISH","normalized_alias":"toushish","alias_type":"ROMAN"}]},
{"code":"982","name":"法人税、住民税及び事業税","type":"EXPENSE","bs_category":null,"pl_category":"TAX","default_tax_code":"NONE","aliases":[{"alias":"HOUJINZE","normalized_alias":"houjinze","alias_type":"ROMAN"}]},
{"code":"980","name":"法人税等","type":"EXPENSE","bs_category":null,"pl_category":"TAX","default_tax_code":"NONE","aliases":[{"alias":"HOUJINZE","normalized_alias":"houjinze","alias_type":"ROMAN"}]},
{"code":"981","name":"法人税等調整額","type":"EXPENSE","bs_category":null,"pl_category":"TAX","default_tax_code":"NONE","aliases":[{"alias":"HOUJINZE","normalized_alias":"houjinze","alias_type":"ROMAN"}]}
]
$seed_corp$::jsonb;
  elsif p_kind = 'INDIVIDUAL' then
    return $seed_ind$
[
{"code":"100","name":"現金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"GENKIN","normalized_alias":"genkin","alias_type":"ROMAN"},{"alias":"げんきん","normalized_alias":"げんきん","alias_type":"KANA"}]},
{"code":"101","name":"小口現金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KOGUCHI","normalized_alias":"koguchi","alias_type":"ROMAN"},{"alias":"こぐちげんきん","normalized_alias":"こぐちげんきん","alias_type":"KANA"},{"alias":"koguchigenkin","normalized_alias":"koguchigenkin","alias_type":"ROMAN"}]},
{"code":"110","name":"当座預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TOUZAYO","normalized_alias":"touzayo","alias_type":"ROMAN"},{"alias":"とうざよきん","normalized_alias":"とうざよきん","alias_type":"KANA"},{"alias":"tozayokin","normalized_alias":"tozayokin","alias_type":"ROMAN"},{"alias":"toza","normalized_alias":"toza","alias_type":"ROMAN"}]},
{"code":"111","name":"普通預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"FUTSUUYO","normalized_alias":"futsuuyo","alias_type":"ROMAN"},{"alias":"ふつうよきん","normalized_alias":"ふつうよきん","alias_type":"KANA"},{"alias":"futsuyokin","normalized_alias":"futsuyokin","alias_type":"ROMAN"},{"alias":"futsu","normalized_alias":"futsu","alias_type":"ROMAN"}]},
{"code":"112","name":"通知預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TSUUCHI","normalized_alias":"tsuuchi","alias_type":"ROMAN"},{"alias":"つうちよきん","normalized_alias":"つうちよきん","alias_type":"KANA"},{"alias":"tsuchiyokin","normalized_alias":"tsuchiyokin","alias_type":"ROMAN"}]},
{"code":"113","name":"定期預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TEIKIYO","normalized_alias":"teikiyo","alias_type":"ROMAN"},{"alias":"ていきよきん","normalized_alias":"ていきよきん","alias_type":"KANA"},{"alias":"teikiyokin","normalized_alias":"teikiyokin","alias_type":"ROMAN"},{"alias":"teiki","normalized_alias":"teiki","alias_type":"ROMAN"}]},
{"code":"114","name":"定期積金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TEIKITSU","normalized_alias":"teikitsu","alias_type":"ROMAN"},{"alias":"ていきつみきん","normalized_alias":"ていきつみきん","alias_type":"KANA"},{"alias":"teikitsumikinn","normalized_alias":"teikitsumikinn","alias_type":"ROMAN"}]},
{"code":"115","name":"別段預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"BETSUDAN","normalized_alias":"betsudan","alias_type":"ROMAN"},{"alias":"べつだんよきん","normalized_alias":"べつだんよきん","alias_type":"KANA"},{"alias":"betsudanyokin","normalized_alias":"betsudanyokin","alias_type":"ROMAN"}]},
{"code":"116","name":"郵便貯金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"YUBIN","normalized_alias":"yubin","alias_type":"ROMAN"},{"alias":"ゆうびんちょきん","normalized_alias":"ゆうびんちょきん","alias_type":"KANA"},{"alias":"yubinchokinn","normalized_alias":"yubinchokinn","alias_type":"ROMAN"}]},
{"code":"117","name":"納税準備預金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"NOUZEI","normalized_alias":"nouzei","alias_type":"ROMAN"}]},
{"code":"120","name":"受取手形","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"UKETORI","normalized_alias":"uketori","alias_type":"ROMAN"},{"alias":"うけとりてがた","normalized_alias":"うけとりてがた","alias_type":"KANA"},{"alias":"uketoritetegata","normalized_alias":"uketoritetegata","alias_type":"ROMAN"},{"alias":"tegata","normalized_alias":"tegata","alias_type":"ROMAN"}]},
{"code":"122","name":"電子記録債権","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"DENSHIKI","normalized_alias":"denshiki","alias_type":"ROMAN"},{"alias":"でんしきろくさいけん","normalized_alias":"でんしきろくさいけん","alias_type":"KANA"},{"alias":"denshikirokusaiken","normalized_alias":"denshikirokusaiken","alias_type":"ROMAN"},{"alias":"denshi","normalized_alias":"denshi","alias_type":"ROMAN"}]},
{"code":"121","name":"不渡手形","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"FUWATARI","normalized_alias":"fuwatari","alias_type":"ROMAN"},{"alias":"ふわたりてがた","normalized_alias":"ふわたりてがた","alias_type":"KANA"},{"alias":"fuwataritegata","normalized_alias":"fuwataritegata","alias_type":"ROMAN"}]},
{"code":"130","name":"売掛金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"URIKAKE","normalized_alias":"urikake","alias_type":"ROMAN"},{"alias":"うりかけきん","normalized_alias":"うりかけきん","alias_type":"KANA"},{"alias":"urikakekin","normalized_alias":"urikakekin","alias_type":"ROMAN"},{"alias":"uri","normalized_alias":"uri","alias_type":"ROMAN"}]},
{"code":"140","name":"有価証券","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"YUUKASHO","normalized_alias":"yuukasho","alias_type":"ROMAN"},{"alias":"ゆうかしょうけん","normalized_alias":"ゆうかしょうけん","alias_type":"KANA"},{"alias":"yukashoken","normalized_alias":"yukashoken","alias_type":"ROMAN"}]},
{"code":"150","name":"商品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHOUHIN","normalized_alias":"shouhin","alias_type":"ROMAN"},{"alias":"しょうひん","normalized_alias":"しょうひん","alias_type":"KANA"},{"alias":"shohin","normalized_alias":"shohin","alias_type":"ROMAN"}]},
{"code":"151","name":"製品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SEIHIN","normalized_alias":"seihin","alias_type":"ROMAN"},{"alias":"せいひん","normalized_alias":"せいひん","alias_type":"KANA"}]},
{"code":"152","name":"半製品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"HANSEIHI","normalized_alias":"hanseihi","alias_type":"ROMAN"},{"alias":"はんせいひん","normalized_alias":"はんせいひん","alias_type":"KANA"},{"alias":"hanseihin","normalized_alias":"hanseihin","alias_type":"ROMAN"}]},
{"code":"153","name":"仕掛品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHIKAKAR","normalized_alias":"shikakar","alias_type":"ROMAN"},{"alias":"しかかりひん","normalized_alias":"しかかりひん","alias_type":"KANA"},{"alias":"shikakariin","normalized_alias":"shikakariin","alias_type":"ROMAN"}]},
{"code":"154","name":"原材料","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"GENZAIRY","normalized_alias":"genzairy","alias_type":"ROMAN"},{"alias":"げんざいりょう","normalized_alias":"げんざいりょう","alias_type":"KANA"},{"alias":"genzairyo","normalized_alias":"genzairyo","alias_type":"ROMAN"}]},
{"code":"155","name":"貯蔵品","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOZOUHI","normalized_alias":"chozouhi","alias_type":"ROMAN"},{"alias":"ちょぞうひん","normalized_alias":"ちょぞうひん","alias_type":"KANA"},{"alias":"chozohin","normalized_alias":"chozohin","alias_type":"ROMAN"}]},
{"code":"156","name":"副産物作業くず","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"FUKUSAN","normalized_alias":"fukusan","alias_type":"ROMAN"}]},
{"code":"160","name":"前払金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEBARAI","normalized_alias":"maebarai","alias_type":"ROMAN"}]},
{"code":"163","name":"短期貸付金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TANKIKAS","normalized_alias":"tankikas","alias_type":"ROMAN"},{"alias":"たんきかしつけきん","normalized_alias":"たんきかしつけきん","alias_type":"KANA"},{"alias":"tankikashitsuke","normalized_alias":"tankikashitsuke","alias_type":"ROMAN"}]},
{"code":"161","name":"前払費用","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEBARAI","normalized_alias":"maebarai","alias_type":"ROMAN"},{"alias":"まえばらいひよう","normalized_alias":"まえばらいひよう","alias_type":"KANA"},{"alias":"maebaraihiyo","normalized_alias":"maebaraihiyo","alias_type":"ROMAN"}]},
{"code":"162","name":"未収収益","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MISHUUSH","normalized_alias":"mishuush","alias_type":"ROMAN"},{"alias":"みしゅうしゅうえき","normalized_alias":"みしゅうしゅうえき","alias_type":"KANA"},{"alias":"mishuushue","normalized_alias":"mishuushue","alias_type":"ROMAN"}]},
{"code":"164","name":"未収入金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MISHUUNY","normalized_alias":"mishuuny","alias_type":"ROMAN"},{"alias":"みしゅうにゅうきん","normalized_alias":"みしゅうにゅうきん","alias_type":"KANA"},{"alias":"mishunukin","normalized_alias":"mishunukin","alias_type":"ROMAN"}]},
{"code":"165","name":"預け金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"AZUKEKIN","normalized_alias":"azukekin","alias_type":"ROMAN"},{"alias":"あずけきん","normalized_alias":"あずけきん","alias_type":"KANA"}]},
{"code":"166","name":"立替金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TATEKAE","normalized_alias":"tatekae","alias_type":"ROMAN"},{"alias":"たてかえきん","normalized_alias":"たてかえきん","alias_type":"KANA"},{"alias":"tatekaekin","normalized_alias":"tatekaekin","alias_type":"ROMAN"}]},
{"code":"167","name":"仮払金","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KARIBARA","normalized_alias":"karibara","alias_type":"ROMAN"},{"alias":"かりばらいきん","normalized_alias":"かりばらいきん","alias_type":"KANA"},{"alias":"karibaraikin","normalized_alias":"karibaraikin","alias_type":"ROMAN"}]},
{"code":"181","name":"仮払消費税等","type":"ASSET","bs_category":"CURRENT_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KARIBARA","normalized_alias":"karibara","alias_type":"ROMAN"},{"alias":"かりばらいしょうひぜいとう","normalized_alias":"かりばらいしょうひぜいとう","alias_type":"KANA"},{"alias":"karibaraishohizei","normalized_alias":"karibaraishohizei","alias_type":"ROMAN"},{"alias":"karishohizei","normalized_alias":"karishohizei","alias_type":"ROMAN"}]},
{"code":"200","name":"建物","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"TATEMONO","normalized_alias":"tatemono","alias_type":"ROMAN"},{"alias":"たてもの","normalized_alias":"たてもの","alias_type":"KANA"}]},
{"code":"201","name":"附属設備","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"FUZOKUSE","normalized_alias":"fuzokuse","alias_type":"ROMAN"},{"alias":"ふぞくせつび","normalized_alias":"ふぞくせつび","alias_type":"KANA"},{"alias":"fuzokusetubi","normalized_alias":"fuzokusetubi","alias_type":"ROMAN"}]},
{"code":"202","name":"構築物","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KOUCHIKU","normalized_alias":"kouchiku","alias_type":"ROMAN"},{"alias":"こうちくぶつ","normalized_alias":"こうちくぶつ","alias_type":"KANA"},{"alias":"kochikubutsu","normalized_alias":"kochikubutsu","alias_type":"ROMAN"}]},
{"code":"203","name":"機械装置","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KIKAISO","normalized_alias":"kikaiso","alias_type":"ROMAN"},{"alias":"きかいそうち","normalized_alias":"きかいそうち","alias_type":"KANA"},{"alias":"kikaisouchi","normalized_alias":"kikaisouchi","alias_type":"ROMAN"},{"alias":"kikai","normalized_alias":"kikai","alias_type":"ROMAN"}]},
{"code":"204","name":"車両運搬具","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"SHARYOU","normalized_alias":"sharyou","alias_type":"ROMAN"},{"alias":"しゃりょううんぱんぐ","normalized_alias":"しゃりょううんぱんぐ","alias_type":"KANA"},{"alias":"sharyounpangu","normalized_alias":"sharyounpangu","alias_type":"ROMAN"},{"alias":"sharyo","normalized_alias":"sharyo","alias_type":"ROMAN"}]},
{"code":"206","name":"工具器具備品","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KOUGUKI","normalized_alias":"kouguki","alias_type":"ROMAN"},{"alias":"こうぐきぐびひん","normalized_alias":"こうぐきぐびひん","alias_type":"KANA"},{"alias":"kogukigubihin","normalized_alias":"kogukigubihin","alias_type":"ROMAN"},{"alias":"bihin","normalized_alias":"bihin","alias_type":"ROMAN"}]},
{"code":"210","name":"土地","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TOCHI","normalized_alias":"tochi","alias_type":"ROMAN"},{"alias":"とち","normalized_alias":"とち","alias_type":"KANA"}]},
{"code":"211","name":"建設仮勘定","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KENSETSU","normalized_alias":"kensetsu","alias_type":"ROMAN"},{"alias":"けんせつかりかんじょう","normalized_alias":"けんせつかりかんじょう","alias_type":"KANA"}]},
{"code":"212","name":"一括償却資産","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"IKKATSUS","normalized_alias":"ikkatsus","alias_type":"ROMAN"},{"alias":"いっかつしょうきゃくしさん","normalized_alias":"いっかつしょうきゃくしさん","alias_type":"KANA"},{"alias":"ikkatsu","normalized_alias":"ikkatsu","alias_type":"ROMAN"}]},
{"code":"250","name":"電話加入権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"DENWA","normalized_alias":"denwa","alias_type":"ROMAN"},{"alias":"でんわかにゅうけん","normalized_alias":"でんわかにゅうけん","alias_type":"KANA"},{"alias":"denwakanyuken","normalized_alias":"denwakanyuken","alias_type":"ROMAN"}]},
{"code":"251","name":"施設利用権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"SHISETSU","normalized_alias":"shisetsu","alias_type":"ROMAN"}]},
{"code":"252","name":"工業所有権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KOUGYOU","normalized_alias":"kougyou","alias_type":"ROMAN"}]},
{"code":"253","name":"借地権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHAKUCHI","normalized_alias":"shakuchi","alias_type":"ROMAN"}]},
{"code":"255","name":"ソフトウェア","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"SOFUTO","normalized_alias":"sofuto","alias_type":"ROMAN"},{"alias":"そふとうえあ","normalized_alias":"そふとうえあ","alias_type":"KANA"},{"alias":"software","normalized_alias":"software","alias_type":"ROMAN"},{"alias":"soft","normalized_alias":"soft","alias_type":"ROMAN"}]},
{"code":"260","name":"投資有価証券","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TOUSHIYU","normalized_alias":"toushiyu","alias_type":"ROMAN"},{"alias":"とうしゆうかしょうけん","normalized_alias":"とうしゆうかしょうけん","alias_type":"KANA"},{"alias":"toshiyukashoken","normalized_alias":"toshiyukashoken","alias_type":"ROMAN"}]},
{"code":"261","name":"出資金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHUSSHI","normalized_alias":"shusshi","alias_type":"ROMAN"}]},
{"code":"262","name":"敷金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHIKIKIN","normalized_alias":"shikikin","alias_type":"ROMAN"},{"alias":"しききん","normalized_alias":"しききん","alias_type":"KANA"}]},
{"code":"263","name":"長期貸付金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIKA","normalized_alias":"choukika","alias_type":"ROMAN"},{"alias":"ちょうきかしつけきん","normalized_alias":"ちょうきかしつけきん","alias_type":"KANA"},{"alias":"chokikashitsuke","normalized_alias":"chokikashitsuke","alias_type":"ROMAN"}]},
{"code":"264","name":"破産更生債権","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"HASANKOU","normalized_alias":"hasankou","alias_type":"ROMAN"}]},
{"code":"265","name":"長期前払費用","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIMA","normalized_alias":"choukima","alias_type":"ROMAN"}]},
{"code":"267","name":"長期固定性預金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIKO","normalized_alias":"choukiko","alias_type":"ROMAN"}]},
{"code":"268","name":"差入保証金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SASHIIRE","normalized_alias":"sashiire","alias_type":"ROMAN"},{"alias":"さしいれほしょうきん","normalized_alias":"さしいれほしょうきん","alias_type":"KANA"},{"alias":"sashiirehoshokin","normalized_alias":"sashiirehoshokin","alias_type":"ROMAN"},{"alias":"hosho","normalized_alias":"hosho","alias_type":"ROMAN"}]},
{"code":"269","name":"預託金","type":"ASSET","bs_category":"FIXED_ASSETS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"YOTAKU","normalized_alias":"yotaku","alias_type":"ROMAN"}]},
{"code":"280","name":"開業費","type":"ASSET","bs_category":"DEFERRED_ASSETS","pl_category":null,"default_tax_code":"PURCHASE","aliases":[{"alias":"KAIGYOU","normalized_alias":"kaigyou","alias_type":"ROMAN"}]},
{"code":"291","name":"事業主貸","type":"ASSET","bs_category":"OWNER_DRAWINGS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"JIGYOU","normalized_alias":"jigyou","alias_type":"ROMAN"}]},
{"code":"292","name":"資産譲渡損","type":"ASSET","bs_category":"OWNER_DRAWINGS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHISANJO","normalized_alias":"shisanjo","alias_type":"ROMAN"}]},
{"code":"300","name":"支払手形","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHIHARAI","normalized_alias":"shiharai","alias_type":"ROMAN"},{"alias":"しはらいてがた","normalized_alias":"しはらいてがた","alias_type":"KANA"},{"alias":"shiharaitegata","normalized_alias":"shiharaitegata","alias_type":"ROMAN"}]},
{"code":"302","name":"電子記録債務","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"DENSHIKI","normalized_alias":"denshiki","alias_type":"ROMAN"},{"alias":"でんしきろくさいむ","normalized_alias":"でんしきろくさいむ","alias_type":"KANA"},{"alias":"denshikirokusaimu","normalized_alias":"denshikirokusaimu","alias_type":"ROMAN"}]},
{"code":"301","name":"買掛金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KAIKAKE","normalized_alias":"kaikake","alias_type":"ROMAN"},{"alias":"かいかけきん","normalized_alias":"かいかけきん","alias_type":"KANA"},{"alias":"kaikakekin","normalized_alias":"kaikakekin","alias_type":"ROMAN"},{"alias":"kai","normalized_alias":"kai","alias_type":"ROMAN"}]},
{"code":"320","name":"短期借入金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"TANKIKAR","normalized_alias":"tankikar","alias_type":"ROMAN"},{"alias":"たんきかりいれきん","normalized_alias":"たんきかりいれきん","alias_type":"KANA"},{"alias":"tankikariirekin","normalized_alias":"tankikariirekin","alias_type":"ROMAN"},{"alias":"tanki","normalized_alias":"tanki","alias_type":"ROMAN"}]},
{"code":"321","name":"設備支払手形","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SETSUBI","normalized_alias":"setsubi","alias_type":"ROMAN"}]},
{"code":"322","name":"未払金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIK","normalized_alias":"miharaik","alias_type":"ROMAN"},{"alias":"みばらいきん","normalized_alias":"みばらいきん","alias_type":"KANA"},{"alias":"mibaraikin","normalized_alias":"mibaraikin","alias_type":"ROMAN"}]},
{"code":"323","name":"未払費用","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIH","normalized_alias":"miharaih","alias_type":"ROMAN"},{"alias":"みばらいひよう","normalized_alias":"みばらいひよう","alias_type":"KANA"},{"alias":"mibaraihiyo","normalized_alias":"mibaraihiyo","alias_type":"ROMAN"}]},
{"code":"324","name":"前受金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEUKEKI","normalized_alias":"maeukeki","alias_type":"ROMAN"},{"alias":"まえうけきん","normalized_alias":"まえうけきん","alias_type":"KANA"},{"alias":"maeukekin","normalized_alias":"maeukekin","alias_type":"ROMAN"}]},
{"code":"325","name":"預り金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"AZUKARIK","normalized_alias":"azukarik","alias_type":"ROMAN"},{"alias":"あずかりきん","normalized_alias":"あずかりきん","alias_type":"KANA"},{"alias":"azukarikin","normalized_alias":"azukarikin","alias_type":"ROMAN"}]},
{"code":"327","name":"前受収益","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MAEUKESH","normalized_alias":"maeukesh","alias_type":"ROMAN"}]},
{"code":"330","name":"預り保証金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"AZUKARIH","normalized_alias":"azukarih","alias_type":"ROMAN"}]},
{"code":"328","name":"仮受金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KARIUKEK","normalized_alias":"kariukek","alias_type":"ROMAN"},{"alias":"かりうけきん","normalized_alias":"かりうけきん","alias_type":"KANA"},{"alias":"kariukekin","normalized_alias":"kariukekin","alias_type":"ROMAN"}]},
{"code":"331","name":"割引手形","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"WARIBIKI","normalized_alias":"waribiki","alias_type":"ROMAN"}]},
{"code":"332","name":"裏書手形","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"URAGAKI","normalized_alias":"uragaki","alias_type":"ROMAN"}]},
{"code":"333","name":"貸倒引当金","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"338","name":"未払消費税等","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MIHARAIS","normalized_alias":"miharais","alias_type":"ROMAN"},{"alias":"みばらいしょうひぜいとう","normalized_alias":"みばらいしょうひぜいとう","alias_type":"KANA"},{"alias":"mibaraishohizei","normalized_alias":"mibaraishohizei","alias_type":"ROMAN"}]},
{"code":"361","name":"仮受消費税等","type":"LIABILITY","bs_category":"CURRENT_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"KARIUKES","normalized_alias":"kariukes","alias_type":"ROMAN"},{"alias":"かりうけしょうひぜいとう","normalized_alias":"かりうけしょうひぜいとう","alias_type":"KANA"},{"alias":"kariukeshohizei","normalized_alias":"kariukeshohizei","alias_type":"ROMAN"},{"alias":"karishohizei","normalized_alias":"karishohizei","alias_type":"ROMAN"}]},
{"code":"370","name":"長期借入金","type":"LIABILITY","bs_category":"FIXED_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIKA","normalized_alias":"choukika","alias_type":"ROMAN"},{"alias":"ちょうきかりいれきん","normalized_alias":"ちょうきかりいれきん","alias_type":"KANA"},{"alias":"chokikariirekin","normalized_alias":"chokikariirekin","alias_type":"ROMAN"},{"alias":"choki","normalized_alias":"choki","alias_type":"ROMAN"}]},
{"code":"371","name":"長期未払金","type":"LIABILITY","bs_category":"FIXED_LIABILITIES","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"CHOUKIMI","normalized_alias":"choukimi","alias_type":"ROMAN"}]},
{"code":"390","name":"事業主借","type":"LIABILITY","bs_category":"OWNER_CONTRIBUTIONS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"JIGYOU","normalized_alias":"jigyou","alias_type":"ROMAN"}]},
{"code":"391","name":"受取利息","type":"LIABILITY","bs_category":"OWNER_CONTRIBUTIONS","pl_category":null,"default_tax_code":"NON_TAXABLE_SALES","aliases":[{"alias":"UKETORIR","normalized_alias":"uketorir","alias_type":"ROMAN"}]},
{"code":"392","name":"受取配当","type":"LIABILITY","bs_category":"OWNER_CONTRIBUTIONS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"UKETORIH","normalized_alias":"uketorih","alias_type":"ROMAN"}]},
{"code":"393","name":"資産売却益","type":"LIABILITY","bs_category":"OWNER_CONTRIBUTIONS","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"SHISANBA","normalized_alias":"shisanba","alias_type":"ROMAN"}]},
{"code":"400","name":"元入金","type":"EQUITY","bs_category":"EQUITY","pl_category":null,"default_tax_code":"NONE","aliases":[{"alias":"MOTOIRE","normalized_alias":"motoire","alias_type":"ROMAN"}]},
{"code":"500","name":"売上高","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES","aliases":[{"alias":"URIAGE","normalized_alias":"uriage","alias_type":"ROMAN"},{"alias":"うりあげだか","normalized_alias":"うりあげだか","alias_type":"KANA"}]},
{"code":"510","name":"売上値引高","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES_RETURN","aliases":[{"alias":"URIAGENE","normalized_alias":"uriagene","alias_type":"ROMAN"}]},
{"code":"520","name":"売上戻り高","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES_RETURN","aliases":[{"alias":"URIAGEMO","normalized_alias":"uriagemo","alias_type":"ROMAN"}]},
{"code":"530","name":"売上割戻し高","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES_RETURN","aliases":[{"alias":"URIAGEWA","normalized_alias":"uriagewa","alias_type":"ROMAN"}]},
{"code":"580","name":"事業分量配当金","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"JIGYOUBU","normalized_alias":"jigyoubu","alias_type":"ROMAN"}]},
{"code":"581","name":"仕入割引","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"SHIIREWA","normalized_alias":"shiirewa","alias_type":"ROMAN"}]},
{"code":"583","name":"家事消費等","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES","aliases":[{"alias":"KAJISHOU","normalized_alias":"kajishou","alias_type":"ROMAN"}]},
{"code":"590","name":"雑収入","type":"REVENUE","bs_category":null,"pl_category":"REVENUE","default_tax_code":"SALES","aliases":[{"alias":"ZATSUSHU","normalized_alias":"zatsushu","alias_type":"ROMAN"}]},
{"code":"600","name":"期首商品棚卸高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"NONE","aliases":[{"alias":"KISHUSHO","normalized_alias":"kishusho","alias_type":"ROMAN"},{"alias":"きしゅしょうひんたなおろしだか","normalized_alias":"きしゅしょうひんたなおろしだか","alias_type":"KANA"},{"alias":"kishu","normalized_alias":"kishu","alias_type":"ROMAN"}]},
{"code":"610","name":"仕入高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"PURCHASE","aliases":[{"alias":"SHIIREDA","normalized_alias":"shiireda","alias_type":"ROMAN"},{"alias":"しいれだか","normalized_alias":"しいれだか","alias_type":"KANA"},{"alias":"shiiredaka","normalized_alias":"shiiredaka","alias_type":"ROMAN"},{"alias":"shiire","normalized_alias":"shiire","alias_type":"ROMAN"}]},
{"code":"620","name":"仕入値引高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"SHIIRENE","normalized_alias":"shiirene","alias_type":"ROMAN"}]},
{"code":"630","name":"仕入戻し高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"SHIIREMO","normalized_alias":"shiiremo","alias_type":"ROMAN"}]},
{"code":"640","name":"仕入割戻し高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"PURCHASE_RETURN","aliases":[{"alias":"SHIIREWA","normalized_alias":"shiirewa","alias_type":"ROMAN"}]},
{"code":"650","name":"期末商品棚卸高","type":"EXPENSE","bs_category":null,"pl_category":"COGS","default_tax_code":"NONE","aliases":[{"alias":"KIMATSUS","normalized_alias":"kimatsus","alias_type":"ROMAN"},{"alias":"きまつしょうひんたなおろしだか","normalized_alias":"きまつしょうひんたなおろしだか","alias_type":"KANA"},{"alias":"kimatsu","normalized_alias":"kimatsu","alias_type":"ROMAN"}]},
{"code":"700","name":"租税公課","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"SOZEI","normalized_alias":"sozei","alias_type":"ROMAN"}]},
{"code":"701","name":"荷造運賃手数料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"NIZUKURI","normalized_alias":"nizukuri","alias_type":"ROMAN"}]},
{"code":"702","name":"運賃","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"UNCHIN","normalized_alias":"unchin","alias_type":"ROMAN"}]},
{"code":"703","name":"水道光熱費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SUIDOU","normalized_alias":"suidou","alias_type":"ROMAN"},{"alias":"すいどうこうねつひ","normalized_alias":"すいどうこうねつひ","alias_type":"KANA"},{"alias":"suidokonetuhi","normalized_alias":"suidokonetuhi","alias_type":"ROMAN"},{"alias":"konetsu","normalized_alias":"konetsu","alias_type":"ROMAN"}]},
{"code":"704","name":"旅費交通費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"RYOHI","normalized_alias":"ryohi","alias_type":"ROMAN"},{"alias":"りょひこうつうひ","normalized_alias":"りょひこうつうひ","alias_type":"KANA"},{"alias":"ryohikotsuhi","normalized_alias":"ryohikotsuhi","alias_type":"ROMAN"},{"alias":"kotsu","normalized_alias":"kotsu","alias_type":"ROMAN"}]},
{"code":"705","name":"通信費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"TSUUSHIN","normalized_alias":"tsuushin","alias_type":"ROMAN"},{"alias":"つうしんひ","normalized_alias":"つうしんひ","alias_type":"KANA"},{"alias":"tsushinhi","normalized_alias":"tsushinhi","alias_type":"ROMAN"}]},
{"code":"706","name":"広告宣伝費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"KOUKOKU","normalized_alias":"koukoku","alias_type":"ROMAN"},{"alias":"こうこくせんでんひ","normalized_alias":"こうこくせんでんひ","alias_type":"KANA"},{"alias":"kokokusendenhi","normalized_alias":"kokokusendenhi","alias_type":"ROMAN"},{"alias":"kokoku","normalized_alias":"kokoku","alias_type":"ROMAN"}]},
{"code":"707","name":"接待交際費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SETTAIKO","normalized_alias":"settaiko","alias_type":"ROMAN"},{"alias":"こうさいひ","normalized_alias":"こうさいひ","alias_type":"KANA"},{"alias":"kosaihi","normalized_alias":"kosaihi","alias_type":"ROMAN"},{"alias":"settai","normalized_alias":"settai","alias_type":"ROMAN"}]},
{"code":"708","name":"保険料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"HOKEN","normalized_alias":"hoken","alias_type":"ROMAN"}]},
{"code":"709","name":"修繕費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHUUZEN","normalized_alias":"shuuzen","alias_type":"ROMAN"},{"alias":"しゅうぜんひ","normalized_alias":"しゅうぜんひ","alias_type":"KANA"},{"alias":"shuzenhi","normalized_alias":"shuzenhi","alias_type":"ROMAN"}]},
{"code":"710","name":"消耗品費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHOUMOU","normalized_alias":"shoumou","alias_type":"ROMAN"},{"alias":"しょうもうひんひ","normalized_alias":"しょうもうひんひ","alias_type":"KANA"},{"alias":"shomohimpihi","normalized_alias":"shomohimpihi","alias_type":"ROMAN"},{"alias":"shomo","normalized_alias":"shomo","alias_type":"ROMAN"}]},
{"code":"711","name":"事務用品費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"JIMUYOU","normalized_alias":"jimuyou","alias_type":"ROMAN"},{"alias":"じむようひんひ","normalized_alias":"じむようひんひ","alias_type":"KANA"},{"alias":"jimuyohinhi","normalized_alias":"jimuyohinhi","alias_type":"ROMAN"}]},
{"code":"712","name":"減価償却費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"GENKASHO","normalized_alias":"genkasho","alias_type":"ROMAN"}]},
{"code":"713","name":"福利厚生費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"FUKURI","normalized_alias":"fukuri","alias_type":"ROMAN"},{"alias":"ふくりこうせいひ","normalized_alias":"ふくりこうせいひ","alias_type":"KANA"},{"alias":"fukurikoseihi","normalized_alias":"fukurikoseihi","alias_type":"ROMAN"}]},
{"code":"714","name":"法定福利費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"HOUTEI","normalized_alias":"houtei","alias_type":"ROMAN"},{"alias":"ほうていふくりひ","normalized_alias":"ほうていふくりひ","alias_type":"KANA"},{"alias":"hoteifukurihi","normalized_alias":"hoteifukurihi","alias_type":"ROMAN"},{"alias":"shakai","normalized_alias":"shakai","alias_type":"ROMAN"}]},
{"code":"715","name":"給料手当","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"KYUURYOU","normalized_alias":"kyuuryou","alias_type":"ROMAN"},{"alias":"きゅうりょうてあて","normalized_alias":"きゅうりょうてあて","alias_type":"KANA"},{"alias":"kyuryoteate","normalized_alias":"kyuryoteate","alias_type":"ROMAN"},{"alias":"kyuryo","normalized_alias":"kyuryo","alias_type":"ROMAN"}]},
{"code":"716","name":"賞与","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"SHOUYO","normalized_alias":"shouyo","alias_type":"ROMAN"},{"alias":"しょうよ","normalized_alias":"しょうよ","alias_type":"KANA"},{"alias":"shoyo","normalized_alias":"shoyo","alias_type":"ROMAN"}]},
{"code":"717","name":"雑給","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"ZAKKYUU","normalized_alias":"zakkyuu","alias_type":"ROMAN"},{"alias":"ざっきゅう","normalized_alias":"ざっきゅう","alias_type":"KANA"}]},
{"code":"718","name":"退職金","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"TAISHOKU","normalized_alias":"taishoku","alias_type":"ROMAN"},{"alias":"たいしょくきん","normalized_alias":"たいしょくきん","alias_type":"KANA"},{"alias":"taishokukin","normalized_alias":"taishokukin","alias_type":"ROMAN"}]},
{"code":"719","name":"退職金掛金","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"TAISHOKU","normalized_alias":"taishoku","alias_type":"ROMAN"}]},
{"code":"720","name":"外注費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"GAICHUU","normalized_alias":"gaichuu","alias_type":"ROMAN"},{"alias":"がいちゅうひ","normalized_alias":"がいちゅうひ","alias_type":"KANA"},{"alias":"gaichuhi","normalized_alias":"gaichuhi","alias_type":"ROMAN"}]},
{"code":"721","name":"支払利息","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"SHIHARAI","normalized_alias":"shiharai","alias_type":"ROMAN"}]},
{"code":"722","name":"割引料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"WARIBIKI","normalized_alias":"waribiki","alias_type":"ROMAN"}]},
{"code":"736","name":"手形売却損","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"TEGATABA","normalized_alias":"tegataba","alias_type":"ROMAN"}]},
{"code":"737","name":"電子記録債権売却損","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"DENSHIKI","normalized_alias":"denshiki","alias_type":"ROMAN"}]},
{"code":"723","name":"地代家賃","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"CHIDAI","normalized_alias":"chidai","alias_type":"ROMAN"}]},
{"code":"724","name":"貸倒損失","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"725","name":"支払手数料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHIHARAI","normalized_alias":"shiharai","alias_type":"ROMAN"},{"alias":"しはらいてすうりょう","normalized_alias":"しはらいてすうりょう","alias_type":"KANA"},{"alias":"shiharaitesuryo","normalized_alias":"shiharaitesuryo","alias_type":"ROMAN"},{"alias":"tesuryo","normalized_alias":"tesuryo","alias_type":"ROMAN"}]},
{"code":"726","name":"車両費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHARYOU","normalized_alias":"sharyou","alias_type":"ROMAN"},{"alias":"しゃりょうひ","normalized_alias":"しゃりょうひ","alias_type":"KANA"},{"alias":"sharyohi","normalized_alias":"sharyohi","alias_type":"ROMAN"}]},
{"code":"727","name":"燃料費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"NENRYOU","normalized_alias":"nenryou","alias_type":"ROMAN"}]},
{"code":"728","name":"賃借料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"CHINSHAK","normalized_alias":"chinshak","alias_type":"ROMAN"}]},
{"code":"729","name":"リース料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"RI-SU","normalized_alias":"ri-su","alias_type":"ROMAN"}]},
{"code":"730","name":"採用教育費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SAIYOU","normalized_alias":"saiyou","alias_type":"ROMAN"},{"alias":"さいようきょういくひ","normalized_alias":"さいようきょういくひ","alias_type":"KANA"},{"alias":"saiyo","normalized_alias":"saiyo","alias_type":"ROMAN"}]},
{"code":"731","name":"会議費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"KAIGI","normalized_alias":"kaigi","alias_type":"ROMAN"},{"alias":"かいぎひ","normalized_alias":"かいぎひ","alias_type":"KANA"},{"alias":"kaigihi","normalized_alias":"kaigihi","alias_type":"ROMAN"}]},
{"code":"732","name":"新聞図書費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHINBUN","normalized_alias":"shinbun","alias_type":"ROMAN"},{"alias":"しんぶんとしょひ","normalized_alias":"しんぶんとしょひ","alias_type":"KANA"},{"alias":"shinbuntoshohi","normalized_alias":"shinbuntoshohi","alias_type":"ROMAN"}]},
{"code":"733","name":"販売手数料","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"HANBAITE","normalized_alias":"hanbaite","alias_type":"ROMAN"},{"alias":"はんばいてすうりょう","normalized_alias":"はんばいてすうりょう","alias_type":"KANA"},{"alias":"hanbaitesuryo","normalized_alias":"hanbaitesuryo","alias_type":"ROMAN"}]},
{"code":"734","name":"販売促進費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"HANBAISO","normalized_alias":"hanbaiso","alias_type":"ROMAN"},{"alias":"はんばいそくしんひ","normalized_alias":"はんばいそくしんひ","alias_type":"KANA"},{"alias":"hanbaisokushinhi","normalized_alias":"hanbaisokushinhi","alias_type":"ROMAN"}]},
{"code":"735","name":"諸会費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"SHOKAIHI","normalized_alias":"shokaihi","alias_type":"ROMAN"},{"alias":"しょかいひ","normalized_alias":"しょかいひ","alias_type":"KANA"}]},
{"code":"740","name":"売上割引","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"SALES_RETURN","aliases":[{"alias":"URIAGEWA","normalized_alias":"uriagewa","alias_type":"ROMAN"}]},
{"code":"741","name":"長期前払費用償却","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"CHOUKIMA","normalized_alias":"choukima","alias_type":"ROMAN"}]},
{"code":"742","name":"繰延資産償却","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"NONE","aliases":[{"alias":"KURINOBE","normalized_alias":"kurinobe","alias_type":"ROMAN"}]},
{"code":"750","name":"雑損失","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"ZATSUSON","normalized_alias":"zatsuson","alias_type":"ROMAN"}]},
{"code":"760","name":"雑費","type":"EXPENSE","bs_category":null,"pl_category":"SGA","default_tax_code":"PURCHASE","aliases":[{"alias":"ZAPPI","normalized_alias":"zappi","alias_type":"ROMAN"}]},
{"code":"800","name":"貸倒引当金戻入","type":"REVENUE","bs_category":null,"pl_category":"RESERVE_REVERSAL","default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]},
{"code":"810","name":"専従者給与","type":"EXPENSE","bs_category":null,"pl_category":"RESERVE_PROVISION","default_tax_code":"NONE","aliases":[{"alias":"SENJUU","normalized_alias":"senjuu","alias_type":"ROMAN"}]},
{"code":"811","name":"貸倒引当金繰入","type":"EXPENSE","bs_category":null,"pl_category":"RESERVE_PROVISION","default_tax_code":"NONE","aliases":[{"alias":"KASHIDAO","normalized_alias":"kashidao","alias_type":"ROMAN"}]}
]
$seed_ind$::jsonb;
  end if;
  raise exception using errcode = 'P0001', message = 'INVALID_COMPANY',
    detail = format('会社の区分が不正です: %s', p_kind);
end;
$_$;


--
-- Name: create_company(text, text, text, date, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_company(p_name text, p_kind text, p_tax_method text, p_start_date date, p_end_date date) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_name     text := btrim(coalesce(p_name, ''));
  v_tax      text := coalesce(p_tax_method, 'EXEMPT');
  v_company  uuid;
  v_period   uuid;
  v_count    integer;
  v_carry    uuid;
begin
  if v_name = '' then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY', detail = '会社名を入力してください';
  end if;
  if p_kind is null or p_kind not in ('CORPORATION', 'INDIVIDUAL') then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY', detail = format('会社の区分が不正です: %s', p_kind);
  end if;
  if v_tax not in ('EXEMPT', 'SIMPLE', 'STANDARD_INDIVIDUAL', 'STANDARD_PROPORTIONAL') then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY', detail = format('課税方式が不正です: %s', v_tax);
  end if;
  if p_start_date is null or p_end_date is null or p_start_date > p_end_date then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY', detail = '会計期間の開始日・終了日が不正です';
  end if;
  -- 個人事業主の会計期間は暦年（1/1〜12/31）に固定
  if p_kind = 'INDIVIDUAL' and not (
       extract(month from p_start_date) = 1 and extract(day from p_start_date) = 1
       and extract(month from p_end_date) = 12 and extract(day from p_end_date) = 31
       and extract(year from p_start_date) = extract(year from p_end_date)) then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY',
      detail = '個人事業主の会計期間は、同じ年の1月1日から12月31日までにしてください';
  end if;

  insert into companies (name, kind, tax_method) values (v_name, p_kind, v_tax) returning id into v_company;

  insert into accounts (company_id, code, name, type, bs_category, pl_category, default_tax_code)
  select v_company, s.code, s.name, s.type, s.bs_category, s.pl_category, s.default_tax_code
    from jsonb_to_recordset(company_seed_accounts(p_kind))
         as s(code text, name text, type text, bs_category text, pl_category text, default_tax_code text);
  get diagnostics v_count = row_count;

  insert into account_aliases (account_id, alias, normalized_alias, alias_type, sort_order)
  select a.id, al->>'alias', al->>'normalized_alias', al->>'alias_type', 0
    from jsonb_array_elements(company_seed_accounts(p_kind)) as s(j)
    cross join lateral jsonb_array_elements(s.j->'aliases') as al
    join accounts a on a.company_id = v_company and a.code = s.j->>'code'
  on conflict (account_id, normalized_alias) do nothing;

  select id into v_carry from accounts
   where company_id = v_company and code = case when p_kind = 'CORPORATION' then '540' else '400' end;
  update companies set carry_forward_account_id = v_carry where id = v_company;

  insert into fiscal_periods (company_id, name, start_date, end_date, is_current)
  values (v_company,
          format('%s年%s月期', extract(year from p_end_date)::integer, extract(month from p_end_date)::integer),
          p_start_date, p_end_date, true)
  returning id into v_period;

  return jsonb_build_object('company_id', v_company, 'period_id', v_period, 'account_count', v_count);
end;
$$;


--
-- Name: create_journal_entry(uuid, date, text, integer, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL::text) RETURNS jsonb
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


--
-- Name: csv_import_assert_write_allowed(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_assert_write_allowed(p_period_id uuid, p_batch_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: csv_import_cleanup_uploads(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_cleanup_uploads() RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: csv_import_enqueue_internal(uuid, uuid, uuid, uuid[], uuid, bigint, uuid, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_enqueue_internal(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid, p_require_enabled boolean) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: csv_import_existing_request(uuid, uuid, uuid, uuid[], uuid, bigint, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_existing_request(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: csv_import_jobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.csv_import_jobs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    request_id uuid NOT NULL,
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    batch_id uuid NOT NULL,
    live_batch_id uuid,
    staging_ids uuid[] NOT NULL,
    staging_revision bigint NOT NULL,
    confirmed_batch_id uuid,
    status text DEFAULT 'QUEUED'::text NOT NULL,
    queued_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    started_at timestamp with time zone,
    finished_at timestamp with time zone,
    attempt_count integer DEFAULT 0 NOT NULL,
    error_code text,
    error_sqlstate text,
    error_source_row integer,
    CONSTRAINT csv_import_jobs_check CHECK (((live_batch_id IS NULL) OR (live_batch_id = batch_id))),
    CONSTRAINT csv_import_jobs_check1 CHECK (((status <> ALL (ARRAY['QUEUED'::text, 'RUNNING'::text])) OR (live_batch_id IS NOT NULL))),
    CONSTRAINT csv_import_jobs_check2 CHECK (
CASE status
    WHEN 'QUEUED'::text THEN ((started_at IS NULL) AND (finished_at IS NULL) AND (attempt_count = 0))
    WHEN 'RUNNING'::text THEN ((started_at IS NOT NULL) AND (finished_at IS NULL) AND (attempt_count = 1))
    WHEN 'CANCELLED'::text THEN ((started_at IS NULL) AND (finished_at IS NOT NULL) AND (attempt_count = 0))
    WHEN 'SUCCEEDED'::text THEN ((started_at IS NOT NULL) AND (finished_at IS NOT NULL) AND (attempt_count = 1))
    WHEN 'FAILED'::text THEN ((started_at IS NOT NULL) AND (finished_at IS NOT NULL) AND (attempt_count = 1) AND (error_code IS NOT NULL))
    ELSE false
END),
    CONSTRAINT csv_import_jobs_check3 CHECK (((status = 'FAILED'::text) OR ((error_code IS NULL) AND (error_sqlstate IS NULL) AND (error_source_row IS NULL)))),
    CONSTRAINT csv_import_jobs_error_source_row_check CHECK ((error_source_row > 0)),
    CONSTRAINT csv_import_jobs_staging_revision_check CHECK ((staging_revision >= 0))
);


--
-- Name: csv_import_job_result(public.csv_import_jobs); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_job_result(p_job public.csv_import_jobs) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
  select jsonb_build_object('id', p_job.id, 'request_id', p_job.request_id,
    'company_id', p_job.company_id, 'period_id', p_job.period_id, 'batch_id', p_job.batch_id,
    'status', p_job.status, 'queued_at', p_job.queued_at, 'started_at', p_job.started_at,
    'finished_at', p_job.finished_at, 'attempt_count', p_job.attempt_count,
    'error_code', p_job.error_code, 'error_source_row', p_job.error_source_row);
$$;


--
-- Name: csv_import_worker_claim(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_worker_claim() RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: csv_import_worker_holds_lock(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_worker_holds_lock() RETURNS boolean
    LANGUAGE sql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
  select exists (select from pg_locks where locktype = 'advisory' and pid = pg_backend_pid()
    and classid = hashtext('stoic.csv_import_worker')::oid and objid = 0 and objsubid = 2
    and mode = 'ExclusiveLock' and granted);
$$;


--
-- Name: csv_import_worker_recover(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_worker_recover() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_recovered integer;
begin
  if not public.csv_import_worker_holds_lock() then return 0; end if;
  update public.csv_import_jobs set status = 'FAILED', finished_at = clock_timestamp(), error_code = 'CSV_IMPORT_WORKER_ABORTED'
    where status = 'RUNNING';
  get diagnostics v_recovered = row_count;
  return v_recovered;
end;
$$;


--
-- Name: csv_import_worker_run(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.csv_import_worker_run(p_job_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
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
$_$;


--
-- Name: csv_import_worker_tick(); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.csv_import_worker_tick()
    LANGUAGE plpgsql
    AS $$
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


--
-- Name: discard_csv_import_batch(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.discard_csv_import_batch(p_company_id uuid, p_batch_id uuid) RETURNS void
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


--
-- Name: discard_csv_import_upload(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.discard_csv_import_upload(p_company_id uuid, p_upload_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
  delete from public.csv_import_uploads where id = p_upload_id and company_id = p_company_id;
  return found;
exception when others then
  raise exception using errcode = 'P0001', message = 'CSV_IMPORT_STAGING_FAILED';
end;
$$;


--
-- Name: edit_csv_import_staging_row(uuid, uuid, uuid, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.edit_csv_import_staging_row(p_company_id uuid, p_batch_id uuid, p_staging_id uuid, p_changes jsonb) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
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
$_$;


--
-- Name: enqueue_csv_import_job(uuid, uuid, uuid, uuid[], uuid, bigint, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enqueue_csv_import_job(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
  select public.csv_import_enqueue_internal(p_company_id, p_period_id, p_batch_id, p_staging_ids,
    p_confirmed_batch_id, p_staging_revision, p_request_id, true);
$$;


--
-- Name: exclude_csv_import_entry(uuid, uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.exclude_csv_import_entry(p_company_id uuid, p_batch_id uuid, p_staging_id uuid) RETURNS void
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


--
-- Name: fill_account_company_kind(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fill_account_company_kind() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  -- 呼び出し側が company_kind を指定しても、会社の区分で上書きする（会社が無ければ外部キーが拒否する）
  select kind into new.company_kind from companies where id = new.company_id;
  if new.company_kind is null then
    raise exception using errcode = '23503', message = 'company_id の会社が存在しません',
      detail = format('company_id = %s', new.company_id);
  end if;
  return new;
end;
$$;


--
-- Name: fill_journal_entry_company(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fill_journal_entry_company() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
begin
  if new.company_id is null then
    select company_id into new.company_id from fiscal_periods where id = new.period_id;
  end if;
  return new;
end;
$$;


--
-- Name: fill_journal_line_company(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fill_journal_line_company() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
begin
  if new.company_id is null then
    select company_id into new.company_id from journal_entries where id = new.entry_id;
  end if;
  return new;
end;
$$;


--
-- Name: fill_opening_balance_company(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fill_opening_balance_company() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.company_id is null then
    select company_id into new.company_id from fiscal_periods where id = new.period_id;
  end if;
  return new;
end;
$$;


--
-- Name: fill_template_line_company(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fill_template_line_company() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.company_id is null then
    select company_id into new.company_id from journal_templates where id = new.template_id;
  end if;
  return new;
end;
$$;


--
-- Name: find_csv_import_duplicate(uuid, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.find_csv_import_duplicate(p_company_id uuid, p_hash text DEFAULT NULL::text, p_batch_id uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: fix_journal_entry_created_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fix_journal_entry_created_at() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
begin
  if tg_op = 'INSERT' then
    new.created_at := clock_timestamp();
  elsif new.created_at is distinct from old.created_at then
    raise exception using errcode = 'P0001', message = 'JOURNAL_CREATED_AT_IMMUTABLE';
  end if;
  return new;
end;
$$;


--
-- Name: forbid_company_id_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.forbid_company_id_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
begin
  if new.company_id is distinct from old.company_id then
    raise exception using errcode = 'P0001', message = 'COMPANY_ID_IMMUTABLE',
      detail = format('%s の company_id は変更できません', tg_table_name);
  end if;
  return new;
end;
$$;


--
-- Name: forbid_company_kind_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.forbid_company_kind_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.kind is distinct from old.kind then
    raise exception using errcode = 'P0001', message = 'COMPANY_KIND_IMMUTABLE',
      detail = '会社の区分（法人／個人）は変更できません。法人成りなどは別の会社として作成してください';
  end if;
  return new;
end;
$$;


--
-- Name: forbid_opening_balance_period_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.forbid_opening_balance_period_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.period_id is distinct from old.period_id then
    raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_LINES',
      detail = '期首残高の明細・ヘッダーを別の期へ移動することはできません';
  end if;
  return new;
end;
$$;


--
-- Name: get_company_entry_cycles(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_company_entry_cycles(p_company_id uuid) RETURNS TABLE(effective_from date, cycle text, deadline_rule text, grace_days integer, created_at timestamp with time zone)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
  if not exists (select 1 from public.companies c where c.id = p_company_id) then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY';
  end if;

  return query
  select c.effective_from, c.cycle, c.deadline_rule, c.grace_days, c.created_at
  from public.company_entry_cycles c
  where c.company_id = p_company_id
  order by c.effective_from desc;
end;
$$;


--
-- Name: get_derived_opening_balances_for_period(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_derived_opening_balances_for_period(target_period_id uuid) RETURNS TABLE(account_id uuid, balance numeric)
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
#variable_conflict use_column
declare
  v_company     uuid;
  v_start       date;
  v_base_id     uuid;
  v_base_start  date;
  v_base_manual boolean;
  v_carry       uuid;
  v_bucket      numeric;
begin
  select company_id, start_date into v_company, v_start
    from fiscal_periods where id = target_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND', detail = '会計期間が見つかりません';
  end if;

  -- 基準の期: 対象より前で、ヘッダーのある最新の期。無ければ会社の最初の期
  select p.id, p.start_date into v_base_id, v_base_start
    from fiscal_periods p
    join period_opening_balance_sets s on s.period_id = p.id
   where p.company_id = v_company and p.start_date < v_start
   order by p.start_date desc
   limit 1;
  v_base_manual := v_base_id is not null;

  if v_base_id is null then
    select id, start_date into v_base_id, v_base_start
      from fiscal_periods
     where company_id = v_company
     order by start_date, id
     limit 1;
  end if;

  -- 基準が無い（ヘッダーなし）場合、基準の期首日より前の仕訳があると出発点を決められない
  if not v_base_manual and exists (
       select 1 from journal_entries e where e.company_id = v_company and e.date < v_base_start) then
    raise exception using errcode = 'P0001', message = 'OPENING_BASE_UNDETERMINED',
      detail = '会社の最初の期より前の日付の仕訳があるため、期首残高の基準を決められません';
  end if;

  -- 最初の期（対象自身が基準）で手動設定なし → 期首残高なし
  if v_base_id = target_period_id then
    return;
  end if;

  -- 畳み込む動き（損益科目・個人の事業主貸借）の合計
  select coalesce(sum(m.bal), 0) into v_bucket
    from (
      select jl.account_id,
             sum(case when jl.side = 'DEBIT' then jl.amount else -jl.amount end) as bal
        from journal_lines jl
        join journal_entries e on e.id = jl.entry_id
       where e.company_id = v_company and e.date >= v_base_start and e.date < v_start
       group by jl.account_id
    ) m
    join accounts a on a.id = m.account_id
   where a.type in ('REVENUE', 'EXPENSE') or a.bs_category in ('OWNER_DRAWINGS', 'OWNER_CONTRIBUTIONS');

  select carry_forward_account_id into v_carry from companies where id = v_company;
  if v_bucket <> 0 and v_carry is null then
    raise exception using errcode = 'P0001', message = 'CARRY_FORWARD_NOT_SET',
      detail = '繰越先の科目が設定されていないため、損益・事業主貸借を期首残高へ繰り越せません';
  end if;

  return query
    select x.account_id, sum(x.bal)::numeric
      from (
        -- 基準の期首残高（手動設定の期のみ。最初の期でヘッダーなしなら無し）
        select l.account_id, l.balance as bal
          from period_opening_balance_lines l
         where l.period_id = v_base_id
        union all
        -- 基準から期首日の前日までの動き（BS科目）
        select m.account_id, m.bal
          from (
            select jl.account_id,
                   sum(case when jl.side = 'DEBIT' then jl.amount else -jl.amount end) as bal
              from journal_lines jl
              join journal_entries e on e.id = jl.entry_id
             where e.company_id = v_company and e.date >= v_base_start and e.date < v_start
             group by jl.account_id
          ) m
          join accounts a on a.id = m.account_id
         where not (a.type in ('REVENUE', 'EXPENSE') or a.bs_category in ('OWNER_DRAWINGS', 'OWNER_CONTRIBUTIONS'))
        union all
        -- 畳み込んだ動きを繰越先へ
        select v_carry, v_bucket where v_bucket <> 0
      ) x
     group by x.account_id
    having sum(x.bal) <> 0;
end;
$$;


--
-- Name: get_journal_entry_history(uuid, uuid, bigint, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_journal_entry_history(p_company_id uuid, p_entry_id uuid, p_after_version_no bigint DEFAULT 0, p_limit integer DEFAULT 200) RETURNS TABLE(version_no bigint, op text, recorded_at timestamp with time zone, period_id uuid, snapshot jsonb)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
begin
  if p_company_id is null then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY';
  end if;
  if p_entry_id is null then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_HISTORY_ID';
  end if;
  if p_limit is null or p_limit not between 1 and 500
     or p_after_version_no is null or p_after_version_no < 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_HISTORY_PAGE';
  end if;

  return query
  select v.version_no, v.op, v.recorded_at, v.period_id, v.snapshot
  from public.journal_entry_versions v
  where v.company_id = p_company_id and v.entry_id = p_entry_id
    and v.version_no > p_after_version_no
  order by v.version_no
  limit p_limit;
end;
$$;


--
-- Name: get_journal_entry_origins(uuid, uuid, uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_journal_entry_origins(p_company_id uuid, p_period_id uuid, p_entry_ids uuid[]) RETURNS TABLE(entry_id uuid, has_origin boolean, transaction_date date, created_at timestamp with time zone)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_requested_count integer := cardinality(p_entry_ids);
  v_returned_count integer;
begin
  if p_company_id is null then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY';
  end if;
  if v_requested_count is null or v_requested_count not between 1 and 100 or array_ndims(p_entry_ids) <> 1 then
    raise exception using errcode = 'P0001', message = 'INVALID_ENTRY_CYCLE_ENTRY_IDS';
  end if;
  if (select count(distinct id) from unnest(p_entry_ids) as requested(id)) <> v_requested_count then
    raise exception using errcode = 'P0001', message = 'INVALID_ENTRY_CYCLE_ENTRY_IDS';
  end if;
  if not exists (
    select 1 from public.fiscal_periods p where p.id = p_period_id and p.company_id = p_company_id
  ) then
    raise exception using errcode = 'P0001', message = 'ENTRY_CYCLE_SCOPE_MISMATCH';
  end if;

  return query
  select e.id, origin.version_no is not null,
         (origin.entry ->> 'date')::date, (origin.entry ->> 'created_at')::timestamptz
  from unnest(p_entry_ids) with ordinality as requested(id, position)
  join public.journal_entries e
    on e.id = requested.id and e.company_id = p_company_id and e.period_id = p_period_id
  left join lateral (
    select v.version_no, v.snapshot -> 'entry' as entry
    from public.journal_entry_versions v
    where v.entry_id = e.id and v.company_id = e.company_id and v.period_id = e.period_id
      and v.op in ('CREATE', 'CSV_IMPORT')
    order by v.version_no
    limit 1
  ) origin on true
  order by requested.position;

  get diagnostics v_returned_count = row_count;
  if v_returned_count <> v_requested_count then
    raise exception using errcode = 'P0001', message = 'ENTRY_CYCLE_SCOPE_MISMATCH';
  end if;
end;
$$;


--
-- Name: get_opening_balances_for_period(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_opening_balances_for_period(target_period_id uuid) RETURNS TABLE(account_id uuid, balance numeric)
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
#variable_conflict use_column
begin
  if exists (select 1 from period_opening_balance_sets s where s.period_id = target_period_id) then
    return query
      select l.account_id, l.balance
        from period_opening_balance_lines l
       where l.period_id = target_period_id;
  else
    return query
      select d.account_id, d.balance
        from get_derived_opening_balances_for_period(target_period_id) d;
  end if;
end;
$$;


--
-- Name: get_period_account_names(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_period_account_names(p_company_id uuid, p_period_id uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_closed_at timestamptz;
  v_event public.period_account_name_events%rowtype;
  v_source text;
  v_accounts jsonb;
  v_count integer;
begin
  select p.closed_at into v_closed_at from public.fiscal_periods p
  where p.id = p_period_id and p.company_id = p_company_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND';
  end if;

  select e.* into v_event from public.period_account_name_events e
  where e.company_id = p_company_id and e.period_id = p_period_id
  order by e.version_no desc limit 1;

  if v_closed_at is null then
    if v_event.operation = 'CLOSE' then
      raise exception using errcode = 'P0001', message = 'PERIOD_ACCOUNT_NAMES_INCOMPLETE';
    end if;
    v_source := 'LIVE';
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', a.id, 'name', a.name, 'code', a.code, 'type', a.type, 'parent_id', a.parent_id
    ) order by a.code, a.id), '[]'::jsonb), count(*)::integer
    into v_accounts, v_count from public.accounts a where a.company_id = p_company_id;
  else
    if v_event.operation is distinct from 'CLOSE' or v_event.closed_at is distinct from v_closed_at then
      raise exception using errcode = 'P0001', message = 'PERIOD_ACCOUNT_NAMES_INCOMPLETE';
    end if;
    v_source := v_event.source;
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', a.account_id, 'name', a.name, 'code', a.code, 'type', a.type, 'parent_id', a.parent_id
    ) order by a.code, a.account_id), '[]'::jsonb), count(*)::integer
    into v_accounts, v_count from public.period_account_names a
    where a.company_id = p_company_id and a.period_id = p_period_id and a.version_no = v_event.version_no;
    if v_count is distinct from v_event.account_count then
      raise exception using errcode = 'P0001', message = 'PERIOD_ACCOUNT_NAMES_INCOMPLETE';
    end if;
  end if;

  return jsonb_build_object(
    'company_id', p_company_id, 'period_id', p_period_id, 'closed_at', v_closed_at,
    'source', v_source, 'version_no', v_event.version_no,
    'captured_at', case when v_closed_at is not null then v_event.recorded_at end,
    'account_count', v_count, 'accounts', v_accounts
  );
end;
$$;


--
-- Name: get_period_close_check(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_period_close_check(p_period_id uuid) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_closed timestamptz;
begin
  select closed_at into v_closed from fiscal_periods where id = p_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND', detail = '会計期間が見つかりません';
  end if;
  return jsonb_build_object(
    'closed', v_closed is not null,
    'errors', to_jsonb(period_close_errors(p_period_id)),
    'warnings', to_jsonb(period_close_warnings(p_period_id)));
end;
$$;


--
-- Name: get_pl_data(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_pl_data(target_period_id uuid) RETURNS TABLE(account_id uuid, total_debit numeric, total_credit numeric)
    LANGUAGE sql STABLE
    AS $$
  SELECT
    jl.account_id,
    COALESCE(SUM(CASE WHEN jl.side = 'DEBIT'  THEN jl.amount ELSE 0 END), 0) AS total_debit,
    COALESCE(SUM(CASE WHEN jl.side = 'CREDIT' THEN jl.amount ELSE 0 END), 0) AS total_credit
  FROM journal_lines jl
  JOIN journal_entries je ON je.id = jl.entry_id
  WHERE je.period_id = target_period_id
    AND je.is_opening_balance = FALSE
  GROUP BY jl.account_id;
$$;


--
-- Name: guard_account_in_closed_periods(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_account_in_closed_periods() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if (old.type, old.bs_category, old.pl_category, old.parent_id)
       is not distinct from (new.type, new.bs_category, new.pl_category, new.parent_id) then
    return new;
  end if;

  perform period_lock_company(old.company_id, false);

  if exists (
       select 1
         from journal_lines jl
         join journal_entries e on e.id = jl.entry_id
         join fiscal_periods p on p.id = e.period_id
        where jl.account_id = old.id and p.closed_at is not null)
     or exists (
       select 1
         from period_opening_balance_lines l
         join fiscal_periods p on p.id = l.period_id
        where l.account_id = old.id and p.closed_at is not null) then
    raise exception using errcode = 'P0001', message = 'ACCOUNT_IN_CLOSED_PERIOD',
      detail = format('確定済みの期で使われている科目は、種別・財務諸表区分・親科目を変更できません: %s %s', old.code, old.name);
  end if;
  return new;
end;
$$;


--
-- Name: guard_carry_forward_account(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_carry_forward_account() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if exists (select 1 from companies where carry_forward_account_id = old.id)
     and (new.type <> 'EQUITY' or new.bs_category is distinct from 'EQUITY' or new.parent_id is not null) then
    raise exception using errcode = 'P0001', message = 'INVALID_CARRY_FORWARD_ACCOUNT',
      detail = format('繰越先に設定されている科目は、純資産（EQUITY）の親科目のまま変更できません: %s %s', old.code, old.name);
  end if;
  return new;
end;
$$;


--
-- Name: guard_closed_carry_forward(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_closed_carry_forward() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.carry_forward_account_id is not distinct from old.carry_forward_account_id then
    return new;
  end if;
  perform period_lock_company(old.id, false);
  if exists (select 1 from fiscal_periods where company_id = old.id and closed_at is not null) then
    raise exception using errcode = 'P0001', message = 'CARRY_FORWARD_LOCKED',
      detail = '確定済みの期があるため、繰越先の科目は変更できません';
  end if;
  return new;
end;
$$;


--
-- Name: guard_closed_period_journal_entry(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_closed_period_journal_entry() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
begin
  if tg_op = 'INSERT' then
    perform period_assert_open(new.period_id);
    return new;
  elsif tg_op = 'DELETE' then
    perform period_assert_open(old.period_id);
    return old;
  end if;

  if old.period_id is not distinct from new.period_id then
    perform period_assert_open(old.period_id);
  elsif old.period_id < new.period_id then
    perform period_assert_open(old.period_id);
    perform period_assert_open(new.period_id);
  else
    perform period_assert_open(new.period_id);
    perform period_assert_open(old.period_id);
  end if;
  return new;
end;
$$;


--
-- Name: guard_closed_period_journal_line(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_closed_period_journal_line() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_entry_id  uuid;
  v_period_id uuid;
begin
  v_entry_id := case when tg_op = 'DELETE' then old.entry_id else new.entry_id end;
  select period_id into v_period_id from journal_entries where id = v_entry_id;
  if found then   -- 仕訳ごと削除（CASCADE）された場合は親が見えない。仕訳側のガードが先に判定している
    perform period_assert_open(v_period_id);
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;


--
-- Name: guard_closed_period_opening_balance(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_closed_period_opening_balance() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if tg_op = 'DELETE' then
    perform period_assert_open(old.period_id);
    return old;
  end if;
  perform period_assert_open(new.period_id);
  return new;
end;
$$;


--
-- Name: guard_fiscal_period_dates(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_fiscal_period_dates() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.start_date is not distinct from old.start_date and new.end_date is not distinct from old.end_date then
    return new;
  end if;
  if old.closed_at is not null then
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED_FIELDS',
      detail = format('期 %s は確定済みのため、期間（開始日・終了日）は変更できません', old.name);
  end if;
  perform guard_period_range(new.company_id, new.id, new.start_date);
  return new;
end;
$$;


--
-- Name: guard_fiscal_period_delete(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_fiscal_period_delete() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if old.closed_at is not null then
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED_FIELDS',
      detail = format('期 %s は確定済みのため削除できません', old.name);
  end if;
  return old;
end;
$$;


--
-- Name: guard_fiscal_period_insert(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_fiscal_period_insert() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.closed_at is not null then
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED_FIELDS',
      detail = '確定済みの状態で期を作成することはできません（期を作成してから確定してください）';
  end if;
  perform guard_period_range(new.company_id, new.id, new.start_date);
  return new;
end;
$$;


--
-- Name: guard_journal_line_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_journal_line_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_entry_id uuid;
begin
  if tg_op = 'UPDATE' and new.entry_id is distinct from old.entry_id then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
      detail = '明細を別の仕訳へ移動することはできません';
  end if;

  v_entry_id := case when tg_op = 'DELETE' then old.entry_id else new.entry_id end;

  -- 同じ仕訳への明細変更を直列化する。後から来たトランザクションは先のトランザクションの終了を待ち、
  -- その後の遅延チェックで、先に確定した変更を含めた状態を検証する。
  -- 仕訳ごと削除（CASCADE）された場合は親行が見えないので、何もロックせずに通す。
  perform 1 from journal_entries where id = v_entry_id for no key update;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;


--
-- Name: guard_opening_balance_line_accounts(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_opening_balance_line_accounts() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if exists (select 1 from period_opening_balance_lines where account_id = old.id)
     and not opening_balance_account_ok(new.type, new.bs_category, new.company_kind) then
    raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_ACCOUNT',
      detail = format('期首残高に使われている科目は、財務諸表区分のある資産・負債・純資産のまま変更できません: %s %s', old.code, old.name);
  end if;
  return new;
end;
$$;


--
-- Name: guard_period_close_state(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_period_close_state() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_errs text[];
  v_next timestamptz;
  v_next_found boolean;
begin
  if old.closed_at is not distinct from new.closed_at then
    return new;
  end if;

  -- 手順0: 確定・解除と期間の変更は別の操作にする（E1〜E5 は保存済みの行を読むため、同時変更を許すと検査と保存がずれる）
  if new.start_date is distinct from old.start_date or new.end_date is distinct from old.end_date then
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED_FIELDS',
      detail = '確定・解除と期間（開始日・終了日）の変更は同時にできません';
  end if;

  if old.closed_at is null and new.closed_at is not null then
    -- 確定。この UPDATE が期の行を既にロックしている。ロック順は「期の行 → 会社の advisory（排他）」
    perform period_lock_company(old.company_id, true);

    if period_close_prev_open(old.id) then
      raise exception using errcode = 'P0001', message = 'PERIOD_CLOSE_PREVIOUS_OPEN',
        detail = '直前の期が確定されていません（期は古い順に確定します）';
    end if;

    v_errs := period_close_errors(old.id);
    if coalesce(array_length(v_errs, 1), 0) > 0 then
      raise exception using errcode = 'P0001', message = 'PERIOD_CLOSE_CHECK_FAILED',
        detail = array_to_string(v_errs, E'\n');
    end if;

    new.closed_at := now();   -- 呼び出し側の指定値は使わない
    insert into fiscal_period_close_logs (company_id, period_id, action, memo)
    values (old.company_id, old.id, 'CLOSE', nullif(current_setting('stoic.close_memo', true), ''));

  elsif old.closed_at is not null and new.closed_at is null then
    perform period_lock_company(old.company_id, true);

    select n.closed_at, true into v_next, v_next_found
      from fiscal_periods n
     where n.company_id = old.company_id and n.start_date > old.start_date
     order by n.start_date, n.id
     limit 1;
    if coalesce(v_next_found, false) and v_next is not null then
      raise exception using errcode = 'P0001', message = 'PERIOD_REOPEN_NEXT_CLOSED',
        detail = '直後の期が確定済みのため解除できません（新しい期から順に解除してください）';
    end if;

    insert into fiscal_period_close_logs (company_id, period_id, action, memo)
    values (old.company_id, old.id, 'REOPEN', nullif(current_setting('stoic.close_memo', true), ''));

  else
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED_FIELDS',
      detail = '確定日時を書き換えることはできません（解除してから確定し直してください）';
  end if;

  return new;
end;
$$;


--
-- Name: guard_period_range(uuid, uuid, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_period_range(p_company_id uuid, p_period_id uuid, p_start date) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_max date;
begin
  perform period_lock_company(p_company_id, false);
  select max(end_date) into v_max
    from fiscal_periods
   where company_id = p_company_id and id <> p_period_id and closed_at is not null;
  if v_max is not null and p_start <= v_max then
    raise exception using errcode = 'P0001', message = 'PERIOD_OVERLAPS_CLOSED',
      detail = format('確定済みの期（%s まで）と重なる、またはそれより前になる期は作成・変更できません', v_max);
  end if;
end;
$$;


--
-- Name: import_staging_entries(uuid, uuid, uuid, uuid[], uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.import_staging_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: import_staging_entries_before_phase_e(uuid, uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.import_staging_entries_before_phase_e(p_period_id uuid, p_staging_ids uuid[]) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $_$
declare
  v_total       integer;
  v_found       integer;
  v_processed   integer;
  v_entry_count integer := 0;
  r             record;
  s             public.import_staging%rowtype;
  v_group_count integer;
  v_expected_group_count integer;
  v_group_seq   integer;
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
  v_detail      text;
begin
  v_total := coalesce(cardinality(p_staging_ids), 0);
  if v_total = 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
      detail = '登録対象の行がありません';
  end if;

  if (select count(distinct x) from unnest(p_staging_ids) as x) <> v_total
     or array_position(p_staging_ids, null) is not null then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
      detail = '登録対象の指定に重複または空の値があります';
  end if;

  -- 対象行を ID 順にロックし、並行する登録や削除と同じ行を処理しない。
  select count(*), count(*) filter (where coalesce(is_processed, false))
    into v_found, v_processed
    from (
      select id, is_processed
        from import_staging
       where id = any(p_staging_ids)
       order by id
         for update
    ) as locked;

  if v_found <> v_total then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
      detail = format('取込データが見つかりません（指定 %s 件 / 存在 %s 件）。画面を再読み込みしてください', v_total, v_found);
  end if;

  if v_processed > 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
      detail = format('登録済みの取込データが %s 件含まれています。画面を再読み込みしてください', v_processed);
  end if;

  if exists (select 1 from fiscal_periods where id = p_period_id)
     and exists (
       select 1 from import_staging
        where id = any(p_staging_ids)
          and company_id is distinct from (select company_id from fiscal_periods where id = p_period_id)
     ) then
    raise exception using errcode = 'P0001', message = 'COMPANY_MISMATCH',
      detail = '取込データの会社と、登録先の会計期間の会社が一致しません';
  end if;

  -- ロック順は中間行 → 採番ロック。期が存在しない場合も採番ロックが診断する。
  perform lock_period_for_numbering(p_period_id);

  for r in
    select id, entry_group_id, raw_description
      from (
        select st.id, st.entry_group_id, st.raw_description, u.ord,
               row_number() over (
                 partition by st.entry_group_id, case when st.entry_group_id is null then st.id end
                 order by u.ord
               ) as group_position
          from unnest(p_staging_ids) with ordinality as u(id, ord)
          join import_staging st on st.id = u.id
      ) as ordered
     where group_position = 1
     order by ord
  loop
    v_entry_count := v_entry_count + 1;
    v_group_count := 0;
    v_expected_group_count := null;
    v_group_seq := null;
    v_description := r.raw_description;
    v_lines := '[]'::jsonb;

    begin
      if r.entry_group_id is not null then
        -- 元の摘要は中間表に残し、ヘッダーには単純仕訳と同じく摘要なしを空文字で保存する。
        select coalesce((
          select st.raw_description
            from import_staging st
           where st.entry_group_id = r.entry_group_id and st.id = any(p_staging_ids)
             and nullif(btrim(st.raw_description), '') is not null
           order by st.group_seq
           limit 1
        ), '') into v_description;
      end if;

      for s in
        select st.* from import_staging st
         where st.id = r.id or st.entry_group_id = r.entry_group_id
         order by st.group_seq
      loop
        v_group_seq := s.group_seq;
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
          if v_raw_date is null or v_raw_date !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
            raise exception using errcode = 'P0001', message = 'INVALID_DATE',
              detail = format('日付を読み取れません: %s', coalesce(nullif(v_raw_date, ''), '（空）'));
          end if;
          begin
            v_date := v_raw_date::date;
          exception when others then
            raise exception using errcode = 'P0001', message = 'INVALID_DATE',
              detail = format('日付を読み取れません: %s', v_raw_date);
          end;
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
            raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
              detail = format('金額に負の値が含まれています（借方 %s / 貸方 %s）',
                              coalesce(s.raw_debit_amount::text, '空'), coalesce(s.raw_credit_amount::text, '空'));
          end if;
          if v_debit > 0 and v_credit > 0 and v_debit <> v_credit then
            raise exception using errcode = 'P0001', message = 'DEBIT_CREDIT_MISMATCH',
              detail = format('借方金額 %s と貸方金額 %s が一致しません', s.raw_debit_amount, s.raw_credit_amount);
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
      end loop;

      v_group_seq := null;
      if r.entry_group_id is not null and v_group_count <> v_expected_group_count then
        raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
          detail = format('複合仕訳の明細が不足しています（予定 %s 行 / 存在 %s 行）', v_expected_group_count, v_group_count);
      end if;
      perform validate_journal_lines(v_lines);
      v_ref := next_reference_number(p_period_id);

      insert into journal_entries (period_id, date, description, reference_number, is_opening_balance)
      values (p_period_id, v_date, v_description, v_ref, false)
      returning id into v_entry_id;

      perform insert_journal_lines(v_entry_id, v_lines);
      perform public.record_journal_entry_version(v_entry_id, 'CSV_IMPORT');
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate, v_message = message_text, v_detail = pg_exception_detail;
      raise exception using errcode = v_state, message = v_message,
        detail = format('%s件目の仕訳（%s）%s: %s', v_entry_count,
                        coalesce(nullif(btrim(v_description), ''), '摘要なし'),
                        case
                          when v_group_seq is not null then format('の%s行目', v_group_seq)
                          when r.entry_group_id is not null then format('（複合仕訳の予定1〜%s行目）', v_expected_group_count)
                          else ''
                        end,
                        coalesce(nullif(v_detail, ''), v_message));
    end;
  end loop;

  update import_staging set is_processed = true where id = any(p_staging_ids);

  return v_entry_count;
end;
$_$;


--
-- Name: import_staging_entries_internal(uuid, uuid, uuid, uuid[], uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.import_staging_entries_internal(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: inherit_parent_account_attrs(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.inherit_parent_account_attrs() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  p accounts%rowtype;
begin
  if new.parent_id is null then
    return new;
  end if;

  -- 自分自身を親にできない（複合外部キーは、自分自身の行があれば通してしまう）
  if new.parent_id = new.id then
    raise exception using errcode = 'P0001', message = 'INVALID_ACCOUNT_HIERARCHY',
      detail = '科目自身を親科目にはできません';
  end if;

  select * into p from accounts where id = new.parent_id;
  if not found then
    return new;  -- 存在しない親は外部キーが拒否する
  end if;

  if p.parent_id is not null then
    raise exception using errcode = 'P0001', message = 'INVALID_ACCOUNT_HIERARCHY',
      detail = '補助科目の下に補助科目は作れません';
  end if;

  if exists (select 1 from accounts where parent_id = new.id) then
    raise exception using errcode = 'P0001', message = 'INVALID_ACCOUNT_HIERARCHY',
      detail = '補助科目を持つ科目を、別の科目の補助科目にはできません';
  end if;

  new.type := p.type;
  new.bs_category := p.bs_category;
  new.pl_category := p.pl_category;
  return new;
end;
$$;


--
-- Name: insert_journal_lines(uuid, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.insert_journal_lines(p_entry_id uuid, p_lines jsonb) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
begin
  perform validate_journal_lines(p_lines);

  insert into journal_lines (entry_id, line_number, side, account_id, amount, tax_code, description)
  select
    p_entry_id,
    e.ordinality::integer,
    e.value->>'side',
    (e.value->>'account_id')::uuid,
    (e.value->>'amount')::numeric,
    nullif(e.value->>'tax_code', ''),
    null
  from jsonb_array_elements(p_lines) with ordinality as e(value, ordinality);
end;
$$;


--
-- Name: lock_csv_import_hash(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_csv_import_hash(p_company_id uuid, p_hash text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception using errcode = 'P0001', message = 'CSV_IMPORT_ISOLATION_REQUIRED';
  end if;
  perform pg_advisory_xact_lock(hashtext('stoic.csv_import_hash'), hashtext(p_company_id::text || ':' || p_hash));
end;
$$;


--
-- Name: lock_csv_import_upload_target(uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_csv_import_upload_target(p_company_id uuid, p_period_id uuid, p_hash text) RETURNS void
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


--
-- Name: lock_journal_entries_for_batch(uuid, uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_journal_entries_for_batch(p_company_id uuid, p_entry_ids uuid[]) RETURNS uuid[]
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_ids uuid[];
  v_has_opening boolean;
begin
  if p_company_id is null then
    raise exception using errcode = 'P0001', message = 'COMPANY_MISMATCH';
  end if;

  select array_agg(locked.id order by locked.id), bool_or(locked.is_opening_balance)
    into v_ids, v_has_opening
  from (
    select e.id, e.is_opening_balance
    from public.journal_entries e
    where e.company_id = p_company_id and e.id = any(p_entry_ids)
    order by e.id
    for update
  ) as locked;

  if v_has_opening then
    raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_EDIT_FORBIDDEN';
  end if;
  return coalesce(v_ids, '{}'::uuid[]);
end;
$$;


--
-- Name: lock_period_for_numbering(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_period_for_numbering(p_period_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
begin
  perform pg_advisory_xact_lock(hashtext('stoic.journal_reference_number'), hashtext(p_period_id::text));

  perform 1 from fiscal_periods where id = p_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND',
      detail = format('period_id = %s', p_period_id);
  end if;
end;
$$;


--
-- Name: log_journal_entry_changes(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.log_journal_entry_changes() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
  lines_snapshot JSONB;
BEGIN
  -- 直接のヘッダーUPDATE/DELETEはTrigger階層1。journal_linesのTrigger経由の連鎖更新は階層2以上
  IF TG_OP = 'UPDATE' AND pg_trigger_depth() > 1 THEN
    RETURN NEW;
  END IF;

  -- 変更前のjournal_linesを丸ごとJSONBに変換
  SELECT jsonb_agg(row_to_json(l))
  INTO lines_snapshot
  FROM journal_lines l
  WHERE l.entry_id = OLD.id;

  INSERT INTO journal_entry_logs (entry_id, action, before_data)
  VALUES (
    OLD.id,
    TG_OP,  -- 'UPDATE' または 'DELETE'
    jsonb_build_object(
      'entry', row_to_json(OLD),
      'lines', COALESCE(lines_snapshot, '[]')
    )
  );

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: next_reference_number(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.next_reference_number(p_period_id uuid) RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_next integer;
begin
  perform lock_period_for_numbering(p_period_id);

  select coalesce(max(reference_number), 0) + 1
    into v_next
    from journal_entries
   where period_id = p_period_id;

  if v_next > 999999999 then
    raise exception using errcode = 'P0001', message = 'INVALID_REFERENCE_NUMBER',
      detail = '伝票番号が上限（999999999）に達しました';
  end if;

  return v_next;
end;
$$;


--
-- Name: opening_balance_account_ok(text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.opening_balance_account_ok(p_type text, p_bs_category text, p_company_kind text) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'public'
    AS $$
  select p_type in ('ASSET', 'LIABILITY', 'EQUITY')
     and p_bs_category is not null
     and not (p_company_kind = 'INDIVIDUAL' and p_bs_category in ('OWNER_DRAWINGS', 'OWNER_CONTRIBUTIONS'));
$$;


--
-- Name: period_assert_open(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.period_assert_open(p_period_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_name   text;
  v_closed timestamptz;
begin
  select name, closed_at into v_name, v_closed
    from fiscal_periods
   where id = p_period_id
     for share;
  if found and v_closed is not null then
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED',
      detail = format('期 %s は確定済みのため、仕訳・期首残高は変更できません', v_name);
  end if;
end;
$$;


--
-- Name: period_carry_forward_amount(uuid, date); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.period_carry_forward_amount(p_company_id uuid, p_target_start date) RETURNS numeric
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_base_id    uuid;
  v_base_start date;
  v_bucket     numeric;
begin
  select p.id, p.start_date into v_base_id, v_base_start
    from fiscal_periods p
    join period_opening_balance_sets s on s.period_id = p.id
   where p.company_id = p_company_id and p.start_date < p_target_start
   order by p.start_date desc
   limit 1;

  if v_base_id is null then
    select id, start_date into v_base_id, v_base_start
      from fiscal_periods
     where company_id = p_company_id
     order by start_date, id
     limit 1;
  end if;

  if v_base_id is null then
    return 0;
  end if;

  select coalesce(sum(m.bal), 0) into v_bucket
    from (
      select jl.account_id,
             sum(case when jl.side = 'DEBIT' then jl.amount else -jl.amount end) as bal
        from journal_lines jl
        join journal_entries e on e.id = jl.entry_id
       where e.company_id = p_company_id and e.date >= v_base_start and e.date < p_target_start
       group by jl.account_id
    ) m
    join accounts a on a.id = m.account_id
   where a.type in ('REVENUE', 'EXPENSE') or a.bs_category in ('OWNER_DRAWINGS', 'OWNER_CONTRIBUTIONS');

  return v_bucket;
end;
$$;


--
-- Name: period_close_errors(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.period_close_errors(p_period_id uuid) RETURNS text[]
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  p        fiscal_periods%rowtype;
  v_errs   text[] := '{}';
  v_msg    text;
  v_list   text;
  v_carry  uuid;
begin
  select * into p from fiscal_periods where id = p_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND', detail = '会計期間が見つかりません';
  end if;

  -- E1: 直前の期が未確定
  if period_close_prev_open(p_period_id) then
    v_errs := array_append(v_errs, 'E1: 直前の期が確定されていません（期は古い順に確定します）');
  end if;

  -- E2: 期首残高を導出できない（導出関数のエラーを変換する。導出関数は変更しない）
  begin
    perform count(*) from get_derived_opening_balances_for_period(p_period_id);
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_msg = message_text;
    if v_msg in ('OPENING_BASE_UNDETERMINED', 'CARRY_FORWARD_NOT_SET') then
      v_errs := array_append(v_errs, format('E2: 期首残高を導出できません（%s）', v_msg));
    else
      raise;
    end if;
  end;

  -- E3: 次の期へ繰り越す損益・事業主貸借の動きがあるのに、繰越先が未設定
  select carry_forward_account_id into v_carry from companies where id = p.company_id;
  if v_carry is null and period_carry_forward_amount(p.company_id, p.end_date + 1) <> 0 then
    v_errs := array_append(v_errs, 'E3: 損益・事業主貸借を繰り越す先の科目（繰越先）が設定されていません');
  end if;

  -- E4: 財務諸表区分が未設定の科目に、期末日以前の明細がある（BS／PL から脱落する）
  select string_agg(distinct a.code || ' ' || a.name, ', ' order by a.code || ' ' || a.name) into v_list
    from journal_lines jl
    join journal_entries e on e.id = jl.entry_id
    join accounts a on a.id = jl.account_id
   where e.company_id = p.company_id
     and e.date <= p.end_date
     and ((a.type in ('ASSET', 'LIABILITY', 'EQUITY') and a.bs_category is null)
       or (a.type in ('REVENUE', 'EXPENSE') and a.pl_category is null));
  if v_list is not null then
    v_errs := array_append(v_errs, format('E4: 財務諸表区分が未設定の科目に仕訳があります: %s', v_list));
  end if;

  -- E5: 同じ会社の他の期と日付範囲が重なる
  select string_agg(o.name, ', ' order by o.start_date) into v_list
    from fiscal_periods o
   where o.company_id = p.company_id and o.id <> p.id
     and o.start_date <= p.end_date and o.end_date >= p.start_date;
  if v_list is not null then
    v_errs := array_append(v_errs, format('E5: 他の期と期間が重なっています: %s', v_list));
  end if;

  return v_errs;
end;
$$;


--
-- Name: period_close_prev_open(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.period_close_prev_open(p_period_id uuid) RETURNS boolean
    LANGUAGE sql
    SET search_path TO 'public'
    AS $$
  select coalesce((
    select pv.closed_at is null
      from fiscal_periods p
      join lateral (
        select q.closed_at
          from fiscal_periods q
         where q.company_id = p.company_id and q.start_date < p.start_date
         order by q.start_date desc, q.id
         limit 1
      ) pv on true
     where p.id = p_period_id
  ), false);
$$;


--
-- Name: period_close_warnings(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.period_close_warnings(p_period_id uuid) RETURNS text[]
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  p       fiscal_periods%rowtype;
  v_warns text[] := '{}';
  v_cnt   bigint;
begin
  select * into p from fiscal_periods where id = p_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND', detail = '会計期間が見つかりません';
  end if;

  -- W1: 未処理の取込行（期の情報を持たないため会社全体の件数）
  select count(*) into v_cnt
    from import_staging
   where company_id = p.company_id and not coalesce(is_processed, false);
  if v_cnt > 0 then
    v_warns := array_append(v_warns, format('W1: 未処理の取込データが %s 件あります（会社全体の件数）', v_cnt));
  end if;

  -- W3: 仕訳が 1 件も無い
  if not exists (select 1 from journal_entries where period_id = p_period_id) then
    v_warns := array_append(v_warns, 'W3: この期には仕訳が1件もありません');
  end if;

  return v_warns;
end;
$$;


--
-- Name: period_lock_company(uuid, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.period_lock_company(p_company_id uuid, p_exclusive boolean) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if p_exclusive then
    perform pg_advisory_xact_lock(hashtext('stoic.period_close'), hashtext(p_company_id::text));
  else
    perform pg_advisory_xact_lock_shared(hashtext('stoic.period_close'), hashtext(p_company_id::text));
  end if;
end;
$$;


--
-- Name: propagate_parent_account_attrs(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.propagate_parent_account_attrs() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  update accounts
     set type = new.type, bs_category = new.bs_category, pl_category = new.pl_category
   where parent_id = new.id
     and (type, bs_category, pl_category) is distinct from (new.type, new.bs_category, new.pl_category);
  return null;
end;
$$;


--
-- Name: read_csv_import_background_enabled(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.read_csv_import_background_enabled() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
  select coalesce((select csv_import_background_enabled from public.csv_import_background_settings where singleton), false);
$$;


--
-- Name: read_csv_import_batches(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.read_csv_import_batches(p_company_id uuid, p_batch_id uuid DEFAULT NULL::uuid) RETURNS TABLE(id uuid, company_id uuid, period_id uuid, loaded_at timestamp with time zone, committed_at timestamp with time zone, legacy boolean, is_reimport boolean, reimport_of_batch_id uuid, source_row_count integer, staging_row_count integer, registered_entry_count integer, success_row_count integer, skipped_row_count integer, rejected_row_count integer, result_row_count integer, before_debit text, before_credit text, after_debit text, after_credit text, debit_difference text, credit_difference text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: read_csv_import_jobs(uuid, uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.read_csv_import_jobs(p_company_id uuid, p_batch_id uuid DEFAULT NULL::uuid, p_request_id uuid DEFAULT NULL::uuid) RETURNS SETOF jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
  select public.csv_import_job_result(j) from public.csv_import_jobs j
  where j.company_id = p_company_id and (p_batch_id is null or j.batch_id = p_batch_id)
    and (case when p_request_id is not null then j.request_id = p_request_id else
      j.status in ('QUEUED', 'RUNNING') or (p_batch_id is not null and j.id = (
        select t.id from public.csv_import_jobs t where t.company_id = p_company_id and t.batch_id = p_batch_id
          and t.status in ('SUCCEEDED', 'FAILED', 'CANCELLED') order by t.finished_at desc, t.id desc limit 1)) end)
  order by j.queued_at desc, j.id desc;
$$;


--
-- Name: read_csv_import_result_rows(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.read_csv_import_result_rows(p_company_id uuid, p_batch_id uuid) RETURNS TABLE(id uuid, source_row integer, staging_id uuid, batch_id uuid, entry_id uuid, entry_date date, debit_amount text, credit_amount text, result text, reason_code text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
  select r.id, r.source_row, r.staging_id, r.batch_id, r.entry_id, r.entry_date,
    r.debit_amount::text, r.credit_amount::text, r.result, r.reason_code
  from public.csv_import_result_rows r join public.csv_import_batches b
    on b.id = r.batch_id and b.company_id = r.company_id
  where r.company_id = p_company_id and r.batch_id = p_batch_id and b.committed_at is not null;
$$;


--
-- Name: read_csv_import_staging_revision(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.read_csv_import_staging_revision(p_company_id uuid, p_batch_id uuid) RETURNS bigint
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
  select staging_revision from public.csv_import_batches where company_id = p_company_id and id = p_batch_id;
$$;


--
-- Name: read_csv_import_uploads(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.read_csv_import_uploads(p_company_id uuid) RETURNS TABLE(id uuid, period_id uuid, expected_chunk_count integer, expected_row_count integer, received_chunk_count bigint, received_row_count bigint, created_at timestamp with time zone, updated_at timestamp with time zone)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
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


--
-- Name: record_account_display_history(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_account_display_history() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_old public.accounts%rowtype;
  v_new public.accounts%rowtype;
begin
  if tg_op <> 'INSERT' then
    v_old := old;
  end if;
  if tg_op <> 'DELETE' then
    v_new := new;
  end if;

  if tg_op = 'UPDATE' and (v_old.id, v_old.name, v_old.code, v_old.parent_id)
      is not distinct from (v_new.id, v_new.name, v_new.code, v_new.parent_id) then
    return null;
  end if;

  -- 確定側の会社排他ロックと揃える。科目行を操作した後に共有ロックを取る。
  perform public.period_lock_company(coalesce(v_new.company_id, v_old.company_id), false);

  if tg_op = 'UPDATE' and v_old.id = v_new.id then
    insert into public.account_display_history (
      company_id, account_id, operation, old_name, old_code, old_parent_id, new_name, new_code, new_parent_id
    ) values (
      v_new.company_id, v_new.id, 'UPDATE', v_old.name, v_old.code, v_old.parent_id,
      v_new.name, v_new.code, v_new.parent_id
    );
  else
    -- 未参照科目のIDだけを変更した場合も、旧IDと新IDの履歴をそれぞれ残す。
    insert into public.account_display_history (
      company_id, account_id, operation, old_name, old_code, old_parent_id, new_name, new_code, new_parent_id
    )
    select company_id, account_id, operation, old_name, old_code, old_parent_id, new_name, new_code, new_parent_id
    from (values
      (v_old.company_id, v_old.id, 'DELETE', v_old.name, v_old.code, v_old.parent_id, null, null, null),
      (v_new.company_id, v_new.id, 'CREATE', null, null, null, v_new.name, v_new.code, v_new.parent_id)
    ) as event(company_id, account_id, operation, old_name, old_code, old_parent_id, new_name, new_code, new_parent_id)
    where account_id is not null;
  end if;
  return null;
end;
$$;


--
-- Name: record_journal_entry_version(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_journal_entry_version(p_entry_id uuid, p_op text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_entry public.journal_entries%rowtype;
  v_version_no bigint;
  v_lines jsonb;
begin
  select e.* into strict v_entry
  from public.journal_entries e
  where e.id = p_entry_id
  for update;

  select coalesce(max(v.version_no), 0) + 1 into v_version_no
  from public.journal_entry_versions v
  where v.entry_id = p_entry_id;

  -- 名称と親を同じSQL文で取得する。汎用プランでも仕訳ごとの科目全表走査を避ける。
  select coalesce(jsonb_agg(
    to_jsonb(l) || jsonb_build_object(
      'account_name', a.name, 'account_code', a.code,
      'parent_account_id', a.parent_id, 'parent_account_name', p.name, 'parent_account_code', p.code
    ) order by l.line_number, l.id
  ), '[]'::jsonb) into v_lines
  from public.journal_lines l
  left join lateral (
    select a.name, a.code, a.parent_id from public.accounts a
    where a.id = l.account_id and a.company_id = l.company_id limit 1
  ) a on true
  left join lateral (
    select p.name, p.code from public.accounts p
    where p.id = a.parent_id and p.company_id = l.company_id limit 1
  ) p on true
  where l.entry_id = p_entry_id;

  insert into public.journal_entry_versions (entry_id, version_no, company_id, period_id, op, snapshot)
  values (p_entry_id, v_version_no, v_entry.company_id, v_entry.period_id, p_op,
          jsonb_build_object('entry', to_jsonb(v_entry), 'lines', v_lines));
end;
$$;


--
-- Name: record_period_account_names(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_period_account_names() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_previous public.period_account_name_events%rowtype;
  v_version bigint;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception using errcode = 'P0001', message = 'PERIOD_ACCOUNT_NAMES_ISOLATION_REQUIRED',
      detail = '科目名の確定・解除を READ COMMITTED で実行してください';
  end if;

  select e.* into v_previous from public.period_account_name_events e
  where e.company_id = new.company_id and e.period_id = new.id
  order by e.version_no desc limit 1;
  v_version := coalesce(v_previous.version_no, 0) + 1;

  if new.closed_at is null then
    if v_previous.operation is distinct from 'CLOSE'
       or v_previous.closed_at is distinct from old.closed_at then
      raise exception using errcode = 'P0001', message = 'PERIOD_ACCOUNT_NAMES_INCOMPLETE';
    end if;
    insert into public.period_account_name_events (
      company_id, period_id, version_no, operation, closed_at, recorded_at, account_count
    ) values (new.company_id, new.id, v_version, 'REOPEN', old.closed_at, clock_timestamp(), 0);
    return null;
  end if;

  if v_previous.operation = 'CLOSE' then
    raise exception using errcode = 'P0001', message = 'PERIOD_ACCOUNT_NAMES_INCOMPLETE';
  end if;

  -- ロック取得より後の同一参照で、一覧と期待件数を固定する。科目行を追加ロックしない。
  with directory as materialized (
    select a.id, a.name, a.code, a.type, a.parent_id
    from public.accounts a where a.company_id = new.company_id
  ), event as (
    insert into public.period_account_name_events (
      company_id, period_id, version_no, operation, source, closed_at, recorded_at, account_count
    )
    select new.company_id, new.id, v_version, 'CLOSE', 'CLOSE', new.closed_at, clock_timestamp(), count(*)::integer
    from directory
    returning company_id, period_id, version_no
  )
  insert into public.period_account_names (company_id, period_id, version_no, account_id, name, code, type, parent_id)
  select e.company_id, e.period_id, e.version_no, a.id, a.name, a.code, a.type, a.parent_id
  from event e cross join directory a;

  return null;
end;
$$;


--
-- Name: register_csv_import_entries(uuid, uuid, uuid, uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.register_csv_import_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]) RETURNS jsonb
    LANGUAGE plpgsql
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
    v_description := case when r.entry_group_id is null then coalesce(r.raw_description, '') else '' end;
    v_lines := '[]'::jsonb;
    v_stage_map := '[]'::jsonb;

    -- 複合仕訳の先頭行が未除外ならグループ側で取得する。単純仕訳は主キーで取得する。
    for s in
      select st.* from public.import_staging st
       where st.id = r.id and st.company_id = p_company_id and st.csv_import_batch_id = p_batch_id
         and (r.entry_group_id is null or st.csv_import_excluded_at is not null)
      union all
      select st.* from public.import_staging st
       where r.entry_group_id is not null and st.entry_group_id = r.entry_group_id
         and st.company_id = p_company_id and st.csv_import_batch_id = p_batch_id
         and st.csv_import_excluded_at is null
      order by group_seq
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
        if v_description = '' and nullif(btrim(s.raw_description), '') is not null then
          v_description := s.raw_description;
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
    -- 呼び出し元の採番ロックを保持したまま、このバッチで挿入した番号の次を使う。
    if v_ref is null then
      v_ref := next_reference_number(p_period_id);
    else
      v_ref := v_ref + 1;
      if v_ref > 999999999 then
        raise exception using errcode = 'P0001', message = 'INVALID_REFERENCE_NUMBER';
      end if;
    end if;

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
  end loop;

  return jsonb_build_object('entry_count', v_entry_count,
    'before_debit', v_before_debit, 'before_credit', v_before_credit);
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
$_$;


--
-- Name: reopen_fiscal_period(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reopen_fiscal_period(p_period_id uuid, p_memo text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  perform 1 from fiscal_periods where id = p_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND', detail = '会計期間が見つかりません';
  end if;

  perform set_config('stoic.close_memo', coalesce(p_memo, ''), true);
  update fiscal_periods set closed_at = null where id = p_period_id and closed_at is not null;
  if not found then
    perform set_config('stoic.close_memo', '', true);
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_CLOSED', detail = 'この期は確定されていません';
  end if;
  perform set_config('stoic.close_memo', '', true);

  return jsonb_build_object('period_id', p_period_id, 'closed_at', null);
end;
$$;


--
-- Name: rls_auto_enable(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.rls_auto_enable() RETURNS event_trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
  cmd record;
BEGIN
  FOR cmd IN
    SELECT *
    FROM pg_event_trigger_ddl_commands()
    WHERE command_tag IN ('CREATE TABLE', 'CREATE TABLE AS', 'SELECT INTO')
      AND object_type IN ('table','partitioned table')
  LOOP
     IF cmd.schema_name IS NOT NULL AND cmd.schema_name IN ('public') AND cmd.schema_name NOT IN ('pg_catalog','information_schema') AND cmd.schema_name NOT LIKE 'pg_toast%' AND cmd.schema_name NOT LIKE 'pg_temp%' THEN
      BEGIN
        EXECUTE format('alter table if exists %s enable row level security', cmd.object_identity);
        RAISE LOG 'rls_auto_enable: enabled RLS on %', cmd.object_identity;
      EXCEPTION
        WHEN OTHERS THEN
          RAISE LOG 'rls_auto_enable: failed to enable RLS on %', cmd.object_identity;
      END;
     ELSE
        RAISE LOG 'rls_auto_enable: skip % (either system schema or not in enforced list: %.)', cmd.object_identity, cmd.schema_name;
     END IF;
  END LOOP;
END;
$$;


--
-- Name: save_company_entry_cycle(uuid, date, text, text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.save_company_entry_cycle(p_company_id uuid, p_effective_from date, p_cycle text, p_deadline_rule text, p_grace_days integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
  v_company_kind text;
  v_today date;
  v_latest date;
  v_constraint text;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception using errcode = 'P0001', message = 'ENTRY_CYCLE_ISOLATION_REQUIRED';
  end if;
  if p_effective_from is null or not isfinite(p_effective_from) then
    raise exception using errcode = 'P0001', message = 'INVALID_ENTRY_CYCLE_EFFECTIVE_FROM';
  end if;
  if p_cycle is null or p_deadline_rule is null or p_grace_days is null then
    raise exception using errcode = 'P0001', message = 'INVALID_ENTRY_CYCLE_DEADLINE';
  end if;

  -- 同じ会社の保存を直列化し、外部キーの FOR KEY SHARE を妨げない。
  select c.kind into v_company_kind
  from public.companies c
  where c.id = p_company_id
  for no key update;
  if not found then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY';
  end if;

  -- 待機後の時刻と、先行トランザクションが確定した最新行を読む。
  v_today := (clock_timestamp() at time zone 'Asia/Tokyo')::date;
  select max(c.effective_from) into v_latest
  from public.company_entry_cycles c
  where c.company_id = p_company_id;

  if p_effective_from <= v_today then
    raise exception using errcode = 'P0001', message = 'ENTRY_CYCLE_EFFECTIVE_FROM_NOT_FUTURE';
  end if;
  if p_effective_from <= v_latest then
    raise exception using errcode = 'P0001', message = 'ENTRY_CYCLE_EFFECTIVE_FROM_NOT_LATEST';
  end if;

  begin
    insert into public.company_entry_cycles (company_id, company_kind, effective_from, cycle, deadline_rule, grace_days)
    values (p_company_id, v_company_kind, p_effective_from, p_cycle, p_deadline_rule, p_grace_days);
  exception when check_violation then
    get stacked diagnostics v_constraint = constraint_name;
    if v_constraint = 'company_entry_cycles_deadline_check' then
      raise exception using errcode = 'P0001', message = 'INVALID_ENTRY_CYCLE_DEADLINE';
    end if;
    raise;
  end;
end;
$$;


--
-- Name: save_period_opening_balances(uuid, jsonb, text, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.save_period_opening_balances(p_period_id uuid, p_lines jsonb, p_memo text DEFAULT NULL::text, p_auto_balance boolean DEFAULT false) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $_$
declare
  v_company   uuid;
  v_carry     uuid;
  v_elem      jsonb;
  v_acc       uuid;
  v_txt       text;
  v_bal       numeric;
  v_accs      uuid[] := '{}';   -- 重複検出用（0 の行も含む）
  v_acc_arr   uuid[] := '{}';
  v_bal_arr   numeric[] := '{}';
  v_idx       integer;
  v_sum       numeric;
  v_adj       numeric := 0;
  v_before    jsonb;
  v_after     jsonb;
  v_line_cnt  integer;
begin
  select company_id into v_company from fiscal_periods where id = p_period_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'PERIOD_NOT_FOUND', detail = '会計期間が見つかりません';
  end if;

  -- 同じ期への同時保存を直列化する（fiscal_periods は FOR UPDATE で握らない）
  perform pg_advisory_xact_lock(hashtextextended('period_opening_balance:' || p_period_id::text, 0));

  if p_lines is null or jsonb_typeof(p_lines) <> 'array' then
    raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_LINES',
      detail = '明細は配列で指定してください';
  end if;

  for v_elem in select * from jsonb_array_elements(p_lines) loop
    if jsonb_typeof(v_elem) <> 'object' then
      raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_LINES', detail = '明細の形式が不正です';
    end if;
    begin
      v_acc := (v_elem->>'account_id')::uuid;
    exception when others then
      v_acc := null;
    end;
    if v_acc is null then
      raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_LINES', detail = '科目が不正です';
    end if;
    if v_acc = any(v_accs) then
      raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_LINES', detail = '同じ科目が重複しています';
    end if;
    v_accs := array_append(v_accs, v_acc);

    -- 数値以外（NaN・指数表記・空）は拒否。小数第3位以下は丸めずに拒否
    v_txt := v_elem->>'balance';
    if v_txt is null or v_txt !~ '^-?[0-9]+(\.[0-9]+)?$' then
      raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_LINES', detail = '金額が数値ではありません';
    end if;
    v_bal := v_txt::numeric;
    if v_bal <> round(v_bal, 2) then
      raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_LINES', detail = '金額は小数第2位までで入力してください';
    end if;
    if abs(v_bal) >= 10000000000000 then
      raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_INVALID_LINES', detail = '金額の桁数が大きすぎます';
    end if;

    if v_bal <> 0 then
      v_acc_arr := array_append(v_acc_arr, v_acc);
      v_bal_arr := array_append(v_bal_arr, v_bal);
    end if;
  end loop;

  -- 科目が期の会社のものか（他社・存在しない科目は拒否）
  if (select count(*) from accounts where id = any(v_accs) and company_id = v_company) <> coalesce(array_length(v_accs, 1), 0) then
    raise exception using errcode = 'P0001', message = 'REFERENCE_NOT_FOUND_OR_OTHER_COMPANY',
      detail = '存在しない科目、または別の会社の科目が含まれています';
  end if;

  -- 貸借合計
  select coalesce(sum(x), 0) into v_sum from unnest(v_bal_arr) as x;
  if v_sum <> 0 then
    -- p_auto_balance が null のときは false として扱う（null のまま `not` を評価すると真にならず、自動調整に進んでしまう）
    if not coalesce(p_auto_balance, false) then
      raise exception using errcode = 'P0001', message = 'OPENING_BALANCE_UNBALANCED',
        detail = format('期首残高の借方・貸方が一致しません（差額 %s）', v_sum);
    end if;
    select carry_forward_account_id into v_carry from companies where id = v_company;
    if v_carry is null then
      raise exception using errcode = 'P0001', message = 'CARRY_FORWARD_NOT_SET',
        detail = '繰越先の科目が設定されていないため、差額を集計できません';
    end if;
    v_adj := -v_sum;
    v_idx := array_position(v_acc_arr, v_carry);
    if v_idx is null then
      v_acc_arr := array_append(v_acc_arr, v_carry);
      v_bal_arr := array_append(v_bal_arr, v_adj);
    else
      v_bal_arr[v_idx] := v_bal_arr[v_idx] + v_adj;
    end if;
  end if;

  -- 変更前の内容
  select jsonb_build_object(
           'memo', s.memo,
           'lines', coalesce((select jsonb_agg(jsonb_build_object('account_id', l.account_id, 'balance', l.balance)
                                               order by l.account_id)
                                from period_opening_balance_lines l where l.period_id = p_period_id), '[]'::jsonb))
    into v_before
    from period_opening_balance_sets s
   where s.period_id = p_period_id;

  insert into period_opening_balance_sets (company_id, period_id, memo)
  values (v_company, p_period_id, p_memo)
  on conflict (period_id) do update set memo = excluded.memo, updated_at = now();

  delete from period_opening_balance_lines where period_id = p_period_id;

  insert into period_opening_balance_lines (company_id, period_id, account_id, balance)
  select v_company, p_period_id, t.a, t.b
    from unnest(v_acc_arr, v_bal_arr) as t(a, b)
   where t.b <> 0;
  get diagnostics v_line_cnt = row_count;

  select jsonb_build_object(
           'memo', p_memo,
           'lines', coalesce((select jsonb_agg(jsonb_build_object('account_id', t.a, 'balance', t.b) order by t.a)
                                from unnest(v_acc_arr, v_bal_arr) as t(a, b) where t.b <> 0), '[]'::jsonb))
    into v_after;

  insert into period_opening_balance_logs (company_id, period_id, action, before_data, after_data)
  values (v_company, p_period_id, 'SET', v_before, v_after);

  return jsonb_build_object(
    'period_id', p_period_id,
    'line_count', v_line_cnt,
    'auto_balanced', v_adj <> 0,
    'adjustment', v_adj);
end;
$_$;


--
-- Name: search_journal_entry_histories(uuid, uuid, date, date, integer, text, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.search_journal_entry_histories(p_company_id uuid, p_entry_id uuid DEFAULT NULL::uuid, p_date_from date DEFAULT NULL::date, p_date_to date DEFAULT NULL::date, p_reference_number integer DEFAULT NULL::integer, p_keyword text DEFAULT NULL::text, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0) RETURNS TABLE(entry_id uuid, period_id uuid, version_count bigint, first_recorded_at timestamp with time zone, last_op text, date date, description text, reference_number integer, total_count bigint)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
declare
  v_keyword text := nullif(btrim(p_keyword), '');
  v_escape text := chr(92);
begin
  if p_company_id is null then
    raise exception using errcode = 'P0001', message = 'INVALID_COMPANY';
  end if;
  if p_limit is null or p_limit not between 1 and 200 or p_offset is null or p_offset < 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_HISTORY_PAGE';
  end if;
  if (p_date_from is not null and not isfinite(p_date_from))
     or (p_date_to is not null and not isfinite(p_date_to))
     or p_date_from > p_date_to then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_HISTORY_DATES';
  end if;
  if p_reference_number not between 1 and 999999999 then
    raise exception using errcode = 'P0001', message = 'INVALID_REFERENCE_NUMBER';
  end if;
  if p_entry_id is null and p_date_from is null and p_date_to is null
     and p_reference_number is null and v_keyword is null then
    raise exception using errcode = 'P0001', message = 'JOURNAL_HISTORY_FILTER_REQUIRED';
  end if;

  v_keyword := '%' || replace(replace(replace(v_keyword,
    v_escape, v_escape || v_escape), '%', v_escape || '%'), '_', v_escape || '_') || '%';

  return query
  with matched as (
    select distinct v.entry_id
    from public.journal_entry_versions v
    where v.company_id = p_company_id
      and (p_entry_id is null or v.entry_id = p_entry_id)
      and (p_date_from is null or (v.snapshot -> 'entry' ->> 'date')::date >= p_date_from)
      and (p_date_to is null or (v.snapshot -> 'entry' ->> 'date')::date <= p_date_to)
      and (p_reference_number is null or (v.snapshot -> 'entry' ->> 'reference_number')::integer = p_reference_number)
      and (v_keyword is null
        or v.snapshot -> 'entry' ->> 'description' ilike v_keyword escape v_escape
        or v.snapshot -> 'entry' ->> 'supplement' ilike v_keyword escape v_escape)
  ), latest as (
    select distinct on (v.entry_id)
      v.entry_id, v.period_id, v.op, v.recorded_at, v.snapshot,
      count(*) over (partition by v.entry_id) as version_count,
      min(v.recorded_at) over (partition by v.entry_id) as first_recorded_at
    from matched m
    join public.journal_entry_versions v on v.entry_id = m.entry_id
    where v.company_id = p_company_id
    order by v.entry_id, v.version_no desc
  )
  select l.entry_id, l.period_id, l.version_count, l.first_recorded_at, l.op,
    (l.snapshot -> 'entry' ->> 'date')::date,
    l.snapshot -> 'entry' ->> 'description',
    (l.snapshot -> 'entry' ->> 'reference_number')::integer,
    count(*) over ()
  from latest l
  order by l.recorded_at desc, l.entry_id
  limit p_limit offset p_offset;
end;
$$;


--
-- Name: stage_csv_import(uuid, uuid, uuid, text, integer, integer[], jsonb, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stage_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_rows jsonb, p_confirmed_batch_id uuid) RETURNS uuid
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


--
-- Name: touch_journal_entry_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.touch_journal_entry_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
begin
  -- now() は同じトランザクション中に変わらない。連続更新でも保存前の版を再利用しない。
  new.updated_at := greatest(clock_timestamp(), old.updated_at + interval '1 microsecond');
  return new;
end;
$$;


--
-- Name: update_journal_entry(uuid, date, text, integer, jsonb, text, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL::text, p_expected_updated_at timestamp with time zone DEFAULT NULL::timestamp with time zone) RETURNS void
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


--
-- Name: validate_journal_lines(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_journal_lines(p_lines jsonb) RETURNS void
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $_$
declare
  v_line   jsonb;
  v_idx    integer;
  v_amount numeric;
  v_debit_total  numeric := 0;
  v_credit_total numeric := 0;
  v_debit_count  integer := 0;
  v_credit_count integer := 0;
begin
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
      detail = '明細が配列ではありません';
  end if;

  if jsonb_array_length(p_lines) < 2 then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
      detail = '明細は2行以上必要です';
  end if;

  for v_line, v_idx in
    select e.value, e.ordinality::integer
    from jsonb_array_elements(p_lines) with ordinality as e(value, ordinality)
  loop
    if jsonb_typeof(v_line) <> 'object' then
      raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
        detail = format('%s行目: 明細の形式が不正です', v_idx);
    end if;

    if coalesce(v_line->>'side', '') not in ('DEBIT', 'CREDIT') then
      raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
        detail = format('%s行目: 借方・貸方の指定が不正です', v_idx);
    end if;

    if jsonb_typeof(v_line->'account_id') is distinct from 'string'
       or (v_line->>'account_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
        detail = format('%s行目: 勘定科目が指定されていません', v_idx);
    end if;

    if jsonb_typeof(v_line->'amount') is distinct from 'string'
       or (v_line->>'amount') !~ '^[0-9]{1,13}(\.[0-9]{1,2})?$' then
      raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
        detail = format('%s行目: 金額は小数第2位までの正の数で入力してください', v_idx);
    end if;

    v_amount := (v_line->>'amount')::numeric;
    if v_amount <= 0 then
      raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
        detail = format('%s行目: 金額は0より大きい値を入力してください', v_idx);
    end if;

    if v_line ? 'tax_code' and jsonb_typeof(v_line->'tax_code') not in ('string', 'null') then
      raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
        detail = format('%s行目: 税区分の形式が不正です', v_idx);
    end if;

    if v_line->>'side' = 'DEBIT' then
      v_debit_total := v_debit_total + v_amount;
      v_debit_count := v_debit_count + 1;
    else
      v_credit_total := v_credit_total + v_amount;
      v_credit_count := v_credit_count + 1;
    end if;
  end loop;

  if v_debit_count = 0 or v_credit_count = 0 then
    raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
      detail = '借方・貸方それぞれ1行以上必要です';
  end if;

  if v_debit_total <> v_credit_total then
    raise exception using errcode = 'P0001', message = 'DEBIT_CREDIT_MISMATCH',
      detail = format('借方合計 %s / 貸方合計 %s', v_debit_total, v_credit_total);
  end if;
end;
$_$;


--
-- Name: account_aliases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_aliases (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    alias text NOT NULL,
    normalized_alias text NOT NULL,
    alias_type text DEFAULT 'OTHER'::text NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT account_aliases_type_check CHECK ((alias_type = ANY (ARRAY['KANA'::text, 'ROMAN'::text, 'ABBREV'::text, 'OTHER'::text])))
);


--
-- Name: account_display_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_display_history (
    event_id bigint NOT NULL,
    company_id uuid NOT NULL,
    account_id uuid NOT NULL,
    operation text NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    old_name text,
    old_code text,
    old_parent_id uuid,
    new_name text,
    new_code text,
    new_parent_id uuid,
    CONSTRAINT account_display_history_operation_check CHECK ((((operation = ANY (ARRAY['BASELINE'::text, 'CREATE'::text])) AND (old_name IS NULL) AND (old_code IS NULL) AND (old_parent_id IS NULL) AND (new_name IS NOT NULL) AND (new_code IS NOT NULL)) OR ((operation = 'UPDATE'::text) AND (old_name IS NOT NULL) AND (old_code IS NOT NULL) AND (new_name IS NOT NULL) AND (new_code IS NOT NULL) AND (((old_name IS DISTINCT FROM new_name) OR (old_code IS DISTINCT FROM new_code)) OR (old_parent_id IS DISTINCT FROM new_parent_id))) OR ((operation = 'DELETE'::text) AND (old_name IS NOT NULL) AND (old_code IS NOT NULL) AND (new_name IS NULL) AND (new_code IS NULL) AND (new_parent_id IS NULL))))
);


--
-- Name: account_display_history_event_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.account_display_history ALTER COLUMN event_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.account_display_history_event_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    code text NOT NULL,
    name text NOT NULL,
    type text NOT NULL,
    parent_id uuid,
    default_tax_code text,
    pl_category text,
    bs_category text,
    company_id uuid NOT NULL,
    company_kind text NOT NULL,
    CONSTRAINT accounts_bs_category_check CHECK (((bs_category IS NULL) OR (bs_category = ANY (ARRAY['CURRENT_ASSETS'::text, 'FIXED_ASSETS'::text, 'DEFERRED_ASSETS'::text, 'OWNER_DRAWINGS'::text, 'CURRENT_LIABILITIES'::text, 'FIXED_LIABILITIES'::text, 'OWNER_CONTRIBUTIONS'::text, 'EQUITY'::text])))),
    CONSTRAINT accounts_category_by_kind_check CHECK ((((company_kind = 'CORPORATION'::text) AND (COALESCE(bs_category, ''::text) <> ALL (ARRAY['OWNER_DRAWINGS'::text, 'OWNER_CONTRIBUTIONS'::text])) AND (COALESCE(pl_category, ''::text) <> ALL (ARRAY['RESERVE_REVERSAL'::text, 'RESERVE_PROVISION'::text]))) OR ((company_kind = 'INDIVIDUAL'::text) AND (COALESCE(pl_category, ''::text) <> ALL (ARRAY['NON_OP_INCOME'::text, 'NON_OP_EXPENSE'::text, 'EXTRA_INCOME'::text, 'EXTRA_LOSS'::text, 'TAX'::text]))))),
    CONSTRAINT accounts_category_by_type_check CHECK ((((bs_category IS NULL) OR (((type = 'ASSET'::text) AND (bs_category = ANY (ARRAY['CURRENT_ASSETS'::text, 'FIXED_ASSETS'::text, 'DEFERRED_ASSETS'::text, 'OWNER_DRAWINGS'::text]))) OR ((type = 'LIABILITY'::text) AND (bs_category = ANY (ARRAY['CURRENT_LIABILITIES'::text, 'FIXED_LIABILITIES'::text, 'OWNER_CONTRIBUTIONS'::text]))) OR ((type = 'EQUITY'::text) AND (bs_category = 'EQUITY'::text)))) AND ((pl_category IS NULL) OR (((type = 'REVENUE'::text) AND (pl_category = ANY (ARRAY['REVENUE'::text, 'NON_OP_INCOME'::text, 'EXTRA_INCOME'::text, 'RESERVE_REVERSAL'::text]))) OR ((type = 'EXPENSE'::text) AND (pl_category = ANY (ARRAY['COGS'::text, 'SGA'::text, 'NON_OP_EXPENSE'::text, 'EXTRA_LOSS'::text, 'TAX'::text, 'RESERVE_PROVISION'::text]))))))),
    CONSTRAINT accounts_default_tax_code_check CHECK (((default_tax_code IS NULL) OR (default_tax_code = ANY (ARRAY['NONE'::text, 'SALES'::text, 'SALES_RETURN'::text, 'PURCHASE'::text, 'PURCHASE_RETURN'::text, 'NON_TAXABLE_SALES'::text])))),
    CONSTRAINT accounts_pl_category_check CHECK (((pl_category IS NULL) OR (pl_category = ANY (ARRAY['REVENUE'::text, 'NON_OP_INCOME'::text, 'EXTRA_INCOME'::text, 'RESERVE_REVERSAL'::text, 'COGS'::text, 'SGA'::text, 'NON_OP_EXPENSE'::text, 'EXTRA_LOSS'::text, 'TAX'::text, 'RESERVE_PROVISION'::text])))),
    CONSTRAINT accounts_type_check CHECK ((type = ANY (ARRAY['ASSET'::text, 'LIABILITY'::text, 'EQUITY'::text, 'REVENUE'::text, 'EXPENSE'::text])))
);


--
-- Name: companies; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.companies (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    kind text NOT NULL,
    tax_method text DEFAULT 'EXEMPT'::text NOT NULL,
    carry_forward_account_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    is_archived boolean DEFAULT false NOT NULL,
    CONSTRAINT companies_kind_check CHECK ((kind = ANY (ARRAY['CORPORATION'::text, 'INDIVIDUAL'::text]))),
    CONSTRAINT companies_name_not_blank CHECK ((btrim(name) <> ''::text)),
    CONSTRAINT companies_tax_method_check CHECK ((tax_method = ANY (ARRAY['EXEMPT'::text, 'SIMPLE'::text, 'STANDARD_INDIVIDUAL'::text, 'STANDARD_PROPORTIONAL'::text])))
);


--
-- Name: company_entry_cycles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.company_entry_cycles (
    company_id uuid NOT NULL,
    company_kind text NOT NULL,
    effective_from date NOT NULL,
    cycle text NOT NULL,
    deadline_rule text NOT NULL,
    grace_days integer NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT company_entry_cycles_deadline_check CHECK ((((deadline_rule = 'CYCLE_END_PLUS_DAYS'::text) AND ((grace_days >= 0) AND (grace_days <=
CASE cycle
    WHEN 'DAILY'::text THEN 59
    WHEN 'WEEKLY'::text THEN 53
    WHEN 'MONTHLY'::text THEN 29
    ELSE '-1'::integer
END))) OR ((deadline_rule = 'NEXT_MONTH_END'::text) AND (cycle = 'MONTHLY'::text) AND (grace_days = 0)))),
    CONSTRAINT company_entry_cycles_effective_from_check CHECK (isfinite(effective_from))
);


--
-- Name: csv_import_background_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.csv_import_background_settings (
    singleton boolean DEFAULT true NOT NULL,
    csv_import_background_enabled boolean DEFAULT false NOT NULL,
    direct_staging_updates_revoked boolean DEFAULT false NOT NULL,
    CONSTRAINT csv_import_background_cutover_check CHECK (((NOT csv_import_background_enabled) OR direct_staging_updates_revoked)),
    CONSTRAINT csv_import_background_settings_singleton_check CHECK (singleton)
);


--
-- Name: csv_import_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.csv_import_batches (
    id uuid NOT NULL,
    sequence_no bigint NOT NULL,
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    loaded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    file_hash text,
    source_row_count integer,
    staging_row_count integer NOT NULL,
    parser_skipped_rows integer[] DEFAULT '{}'::integer[] NOT NULL,
    confirmed_batch_id uuid,
    reimport_of_batch_id uuid,
    committed_at timestamp with time zone,
    registered_entry_count integer,
    success_row_count integer,
    skipped_row_count integer,
    result_row_count integer,
    before_debit numeric,
    before_credit numeric,
    after_debit numeric,
    after_credit numeric,
    staging_revision bigint DEFAULT 0 NOT NULL,
    CONSTRAINT csv_import_batches_after_credit_check CHECK ((after_credit >= (0)::numeric)),
    CONSTRAINT csv_import_batches_after_debit_check CHECK ((after_debit >= (0)::numeric)),
    CONSTRAINT csv_import_batches_before_credit_check CHECK ((before_credit >= (0)::numeric)),
    CONSTRAINT csv_import_batches_before_debit_check CHECK ((before_debit >= (0)::numeric)),
    CONSTRAINT csv_import_batches_no_self_reference CHECK (((id <> confirmed_batch_id) AND (id <> reimport_of_batch_id))),
    CONSTRAINT csv_import_batches_registered_entry_count_check CHECK ((registered_entry_count >= 0)),
    CONSTRAINT csv_import_batches_result_row_count_check CHECK ((result_row_count >= 0)),
    CONSTRAINT csv_import_batches_skipped_row_count_check CHECK ((skipped_row_count >= 0)),
    CONSTRAINT csv_import_batches_source_check CHECK ((((file_hash IS NULL) AND (source_row_count IS NULL) AND (cardinality(parser_skipped_rows) = 0) AND (confirmed_batch_id IS NULL) AND (reimport_of_batch_id IS NULL)) OR ((file_hash IS NOT NULL) AND (file_hash ~ '^[0-9a-f]{64}$'::text) AND (source_row_count IS NOT NULL) AND (source_row_count > 0)))),
    CONSTRAINT csv_import_batches_staging_revision_check CHECK ((staging_revision >= 0)),
    CONSTRAINT csv_import_batches_staging_row_count_check CHECK ((staging_row_count > 0)),
    CONSTRAINT csv_import_batches_state_check CHECK ((((committed_at IS NULL) AND (registered_entry_count IS NULL) AND (success_row_count IS NULL) AND (skipped_row_count IS NULL) AND (result_row_count IS NULL) AND (before_debit IS NULL) AND (before_credit IS NULL) AND (after_debit IS NULL) AND (after_credit IS NULL) AND (reimport_of_batch_id IS NULL)) OR ((committed_at IS NOT NULL) AND (registered_entry_count IS NOT NULL) AND (result_row_count IS NOT NULL) AND (before_debit IS NOT NULL) AND (before_credit IS NOT NULL) AND (after_debit IS NOT NULL) AND (after_credit IS NOT NULL) AND (((source_row_count IS NULL) AND (success_row_count IS NULL) AND (skipped_row_count IS NULL)) OR ((source_row_count IS NOT NULL) AND (success_row_count IS NOT NULL) AND (skipped_row_count IS NOT NULL) AND (source_row_count = (success_row_count + skipped_row_count))))))),
    CONSTRAINT csv_import_batches_success_row_count_check CHECK ((success_row_count >= 0))
);


--
-- Name: csv_import_batches_sequence_no_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.csv_import_batches ALTER COLUMN sequence_no ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.csv_import_batches_sequence_no_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: csv_import_result_rows; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.csv_import_result_rows (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_id uuid NOT NULL,
    company_id uuid NOT NULL,
    source_row integer,
    staging_id uuid,
    entry_id uuid,
    entry_date date,
    debit_amount numeric(15,2),
    credit_amount numeric(15,2),
    result text NOT NULL,
    reason_code text,
    CONSTRAINT csv_import_result_rows_source_row_check CHECK ((source_row > 0)),
    CONSTRAINT csv_import_result_rows_values_check CHECK ((((result = 'SUCCESS'::text) AND (reason_code IS NULL) AND (staging_id IS NOT NULL) AND (entry_id IS NOT NULL) AND (entry_date IS NOT NULL) AND (debit_amount IS NOT NULL) AND (credit_amount IS NOT NULL) AND (debit_amount >= (0)::numeric) AND (credit_amount >= (0)::numeric)) OR ((result = 'SKIPPED'::text) AND (entry_id IS NULL) AND (entry_date IS NULL) AND (debit_amount IS NULL) AND (credit_amount IS NULL) AND (reason_code IS NOT NULL) AND (((reason_code = 'UNSUPPORTED_FLAG'::text) AND (staging_id IS NULL) AND (source_row IS NOT NULL)) OR ((reason_code = 'EXCLUDED_BY_USER'::text) AND (staging_id IS NOT NULL))))))
);


--
-- Name: csv_import_upload_chunks; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.csv_import_upload_chunks (
    upload_id uuid NOT NULL,
    company_id uuid NOT NULL,
    chunk_no integer NOT NULL,
    row_count integer NOT NULL,
    content_digest bytea NOT NULL,
    CONSTRAINT csv_import_upload_chunks_chunk_no_check CHECK ((chunk_no >= 0)),
    CONSTRAINT csv_import_upload_chunks_content_digest_check CHECK ((octet_length(content_digest) = 32)),
    CONSTRAINT csv_import_upload_chunks_row_count_check CHECK (((row_count >= 1) AND (row_count <= 5000)))
);


--
-- Name: csv_import_upload_rows; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.csv_import_upload_rows (
    upload_id uuid NOT NULL,
    company_id uuid NOT NULL,
    chunk_no integer NOT NULL,
    row_no integer NOT NULL,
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
    CONSTRAINT csv_import_upload_rows_row_no_check CHECK ((row_no > 0))
);


--
-- Name: csv_import_uploads; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.csv_import_uploads (
    id uuid NOT NULL,
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    file_hash text NOT NULL,
    source_row_count integer NOT NULL,
    parser_skipped_rows integer[] NOT NULL,
    expected_chunk_count integer NOT NULL,
    expected_row_count integer NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT csv_import_uploads_check CHECK ((expected_row_count >= expected_chunk_count)),
    CONSTRAINT csv_import_uploads_expected_chunk_count_check CHECK ((expected_chunk_count > 0)),
    CONSTRAINT csv_import_uploads_file_hash_check CHECK ((file_hash ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT csv_import_uploads_source_row_count_check CHECK ((source_row_count > 0))
);


--
-- Name: fiscal_period_close_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.fiscal_period_close_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    action text NOT NULL,
    memo text,
    changed_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT fiscal_period_close_logs_action_check CHECK ((action = ANY (ARRAY['CLOSE'::text, 'REOPEN'::text])))
);


--
-- Name: fiscal_periods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.fiscal_periods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    start_date date NOT NULL,
    end_date date NOT NULL,
    is_current boolean DEFAULT false NOT NULL,
    company_id uuid NOT NULL,
    closed_at timestamp with time zone,
    CONSTRAINT fiscal_periods_date_order CHECK ((start_date <= end_date))
);


--
-- Name: import_staging; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.import_staging (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    raw_date text,
    raw_debit_amount numeric(15,2),
    raw_credit_amount numeric(15,2),
    raw_description text,
    predicted_account_id uuid,
    counter_account_id uuid,
    is_processed boolean DEFAULT false,
    raw_debit_account text,
    raw_debit_sub_account text,
    raw_debit_tax_code text,
    raw_credit_account text,
    raw_credit_sub_account text,
    raw_credit_tax_code text,
    debit_sub_account_id uuid,
    credit_sub_account_id uuid,
    debit_tax_code_id text,
    credit_tax_code_id text,
    parse_warnings text[],
    company_id uuid NOT NULL,
    entry_group_id uuid,
    group_seq integer,
    group_line_count integer,
    source_row integer,
    created_at timestamp with time zone DEFAULT now(),
    csv_import_batch_id uuid,
    csv_import_excluded_at timestamp with time zone,
    CONSTRAINT import_staging_csv_import_exclusion_check CHECK (((csv_import_excluded_at IS NULL) OR ((csv_import_batch_id IS NOT NULL) AND (is_processed IS TRUE)))),
    CONSTRAINT import_staging_group_fields_check CHECK ((((entry_group_id IS NULL) AND (group_seq IS NULL) AND (group_line_count IS NULL)) OR ((entry_group_id IS NOT NULL) AND (group_seq IS NOT NULL) AND (group_line_count IS NOT NULL) AND (group_seq >= 1) AND (group_line_count >= 2) AND (group_seq <= group_line_count))))
);


--
-- Name: journal_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.journal_entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    period_id uuid NOT NULL,
    date date NOT NULL,
    description text NOT NULL,
    reference_number integer,
    is_opening_balance boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    supplement text,
    company_id uuid NOT NULL,
    entry_origin text,
    csv_import_batch_id uuid,
    CONSTRAINT journal_entries_origin_check CHECK ((((csv_import_batch_id IS NULL) AND ((entry_origin IS NULL) OR (entry_origin = 'MANUAL'::text))) OR ((csv_import_batch_id IS NOT NULL) AND (entry_origin IS NOT NULL) AND (entry_origin = 'CSV_IMPORT'::text)))),
    CONSTRAINT journal_entries_reference_number_range CHECK (((reference_number >= 1) AND (reference_number <= 999999999)))
);


--
-- Name: journal_entry_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.journal_entry_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    entry_id uuid NOT NULL,
    action text NOT NULL,
    changed_at timestamp with time zone DEFAULT now(),
    changed_by text DEFAULT 'user'::text,
    before_data jsonb NOT NULL,
    CONSTRAINT journal_entry_logs_action_check CHECK ((action = ANY (ARRAY['UPDATE'::text, 'DELETE'::text])))
);


--
-- Name: journal_entry_versions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.journal_entry_versions (
    entry_id uuid NOT NULL,
    version_no bigint NOT NULL,
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    op text NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    snapshot jsonb NOT NULL,
    CONSTRAINT journal_entry_versions_op_check CHECK ((op = ANY (ARRAY['CREATE'::text, 'CSV_IMPORT'::text, 'UPDATE'::text, 'BULK_UPDATE'::text, 'DELETE'::text, 'BASELINE'::text]))),
    CONSTRAINT journal_entry_versions_version_no_check CHECK ((version_no > 0))
);


--
-- Name: TABLE journal_entry_versions; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.journal_entry_versions IS '仕訳履歴 段階1 (20261203150000)';


--
-- Name: journal_lines; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.journal_lines (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    entry_id uuid NOT NULL,
    line_number integer NOT NULL,
    side text NOT NULL,
    account_id uuid NOT NULL,
    amount numeric(15,2) NOT NULL,
    tax_code text,
    description text,
    company_id uuid NOT NULL,
    CONSTRAINT journal_lines_amount_positive CHECK (((amount > (0)::numeric) AND (amount <> 'NaN'::numeric))),
    CONSTRAINT journal_lines_side_check CHECK ((side = ANY (ARRAY['DEBIT'::text, 'CREDIT'::text])))
);


--
-- Name: journal_template_lines; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.journal_template_lines (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    template_id uuid NOT NULL,
    line_number integer NOT NULL,
    side text NOT NULL,
    account_id uuid,
    amount numeric,
    tax_code text,
    description text,
    company_id uuid NOT NULL,
    CONSTRAINT journal_template_lines_side_check CHECK ((side = ANY (ARRAY['DEBIT'::text, 'CREDIT'::text])))
);


--
-- Name: journal_templates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.journal_templates (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    default_description text,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    company_id uuid NOT NULL
);


--
-- Name: ledger_view; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.ledger_view AS
 SELECT jl.id,
    jl.entry_id,
    jl.line_number,
    jl.side,
    jl.account_id,
    jl.amount,
    jl.tax_code,
    jl.description AS line_description,
    je.date,
    je.description AS entry_description,
    je.reference_number,
    je.period_id,
    je.is_opening_balance,
        CASE
            WHEN (( SELECT count(DISTINCT opp.id) AS count
               FROM public.journal_lines opp
              WHERE ((opp.entry_id = jl.entry_id) AND (opp.side <> jl.side))) = 1) THEN ( SELECT ac.name
               FROM (public.journal_lines opp
                 JOIN public.accounts ac ON ((opp.account_id = ac.id)))
              WHERE ((opp.entry_id = jl.entry_id) AND (opp.side <> jl.side))
             LIMIT 1)
            ELSE (( SELECT ac.name
               FROM (public.journal_lines opp
                 JOIN public.accounts ac ON ((opp.account_id = ac.id)))
              WHERE ((opp.entry_id = jl.entry_id) AND (opp.side <> jl.side))
              ORDER BY opp.line_number
             LIMIT 1) || ' ほか'::text)
        END AS counter_account_name
   FROM (public.journal_lines jl
     JOIN public.journal_entries je ON ((jl.entry_id = je.id)));


--
-- Name: mapping_rules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.mapping_rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    keyword text NOT NULL,
    account_id uuid NOT NULL,
    priority integer DEFAULT 0,
    company_id uuid NOT NULL
);


--
-- Name: period_account_name_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.period_account_name_events (
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    version_no bigint NOT NULL,
    operation text NOT NULL,
    source text,
    closed_at timestamp with time zone NOT NULL,
    recorded_at timestamp with time zone NOT NULL,
    account_count integer NOT NULL,
    CONSTRAINT period_account_name_events_account_count_check CHECK ((account_count >= 0)),
    CONSTRAINT period_account_name_events_operation_check CHECK ((((operation = 'CLOSE'::text) AND (source IS NOT NULL) AND (source = ANY (ARRAY['CLOSE'::text, 'BASELINE'::text]))) OR ((operation = 'REOPEN'::text) AND (source IS NULL) AND (account_count = 0)))),
    CONSTRAINT period_account_name_events_version_no_check CHECK ((version_no > 0))
);


--
-- Name: period_account_names; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.period_account_names (
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    version_no bigint NOT NULL,
    account_id uuid NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    type text NOT NULL,
    parent_id uuid
);


--
-- Name: period_opening_balance_lines; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.period_opening_balance_lines (
    period_id uuid NOT NULL,
    account_id uuid NOT NULL,
    company_id uuid NOT NULL,
    balance numeric(15,2) NOT NULL,
    CONSTRAINT period_opening_balance_lines_balance_check CHECK (((balance <> (0)::numeric) AND (balance <> 'NaN'::numeric)))
);


--
-- Name: period_opening_balance_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.period_opening_balance_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    action text NOT NULL,
    before_data jsonb,
    after_data jsonb,
    changed_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT period_opening_balance_logs_action_check CHECK ((action = ANY (ARRAY['SET'::text, 'CLEAR'::text])))
);


--
-- Name: period_opening_balance_sets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.period_opening_balance_sets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    company_id uuid NOT NULL,
    period_id uuid NOT NULL,
    memo text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: system_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.system_settings (
    key text NOT NULL,
    value text NOT NULL
);


--
-- Name: tax_codes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tax_codes (
    id text NOT NULL,
    name text NOT NULL,
    short_name text,
    search_key text,
    tax_type text NOT NULL,
    rate numeric(6,4),
    applies_to text[] DEFAULT '{ALL}'::text[] NOT NULL,
    is_current boolean DEFAULT true NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    CONSTRAINT tax_codes_tax_type_check CHECK ((tax_type = ANY (ARRAY['SALES'::text, 'PURCHASE'::text, 'BOTH'::text, 'NONE'::text])))
);


--
-- Name: account_aliases account_aliases_account_id_normalized_alias_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_aliases
    ADD CONSTRAINT account_aliases_account_id_normalized_alias_key UNIQUE (account_id, normalized_alias);


--
-- Name: account_aliases account_aliases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_aliases
    ADD CONSTRAINT account_aliases_pkey PRIMARY KEY (id);


--
-- Name: account_display_history account_display_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_display_history
    ADD CONSTRAINT account_display_history_pkey PRIMARY KEY (event_id);


--
-- Name: accounts accounts_company_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_company_code_key UNIQUE (company_id, code);


--
-- Name: accounts accounts_id_company_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_id_company_key UNIQUE (id, company_id);


--
-- Name: accounts accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);


--
-- Name: companies companies_id_kind_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.companies
    ADD CONSTRAINT companies_id_kind_key UNIQUE (id, kind);


--
-- Name: companies companies_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.companies
    ADD CONSTRAINT companies_name_key UNIQUE (name);


--
-- Name: companies companies_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.companies
    ADD CONSTRAINT companies_pkey PRIMARY KEY (id);


--
-- Name: company_entry_cycles company_entry_cycles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.company_entry_cycles
    ADD CONSTRAINT company_entry_cycles_pkey PRIMARY KEY (company_id, effective_from);


--
-- Name: csv_import_background_settings csv_import_background_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_background_settings
    ADD CONSTRAINT csv_import_background_settings_pkey PRIMARY KEY (singleton);


--
-- Name: csv_import_batches csv_import_batches_company_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_batches
    ADD CONSTRAINT csv_import_batches_company_key UNIQUE (id, company_id);


--
-- Name: csv_import_batches csv_import_batches_period_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_batches
    ADD CONSTRAINT csv_import_batches_period_key UNIQUE (id, company_id, period_id);


--
-- Name: csv_import_batches csv_import_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_batches
    ADD CONSTRAINT csv_import_batches_pkey PRIMARY KEY (id);


--
-- Name: csv_import_batches csv_import_batches_sequence_no_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_batches
    ADD CONSTRAINT csv_import_batches_sequence_no_key UNIQUE (sequence_no);


--
-- Name: csv_import_jobs csv_import_jobs_company_id_request_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_jobs
    ADD CONSTRAINT csv_import_jobs_company_id_request_id_key UNIQUE (company_id, request_id);


--
-- Name: csv_import_jobs csv_import_jobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_jobs
    ADD CONSTRAINT csv_import_jobs_pkey PRIMARY KEY (id);


--
-- Name: csv_import_result_rows csv_import_result_rows_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_result_rows
    ADD CONSTRAINT csv_import_result_rows_pkey PRIMARY KEY (id);


--
-- Name: csv_import_result_rows csv_import_result_rows_staging_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_result_rows
    ADD CONSTRAINT csv_import_result_rows_staging_id_key UNIQUE (staging_id);


--
-- Name: csv_import_upload_chunks csv_import_upload_chunks_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_upload_chunks
    ADD CONSTRAINT csv_import_upload_chunks_pkey PRIMARY KEY (upload_id, chunk_no);


--
-- Name: csv_import_upload_chunks csv_import_upload_chunks_upload_id_chunk_no_company_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_upload_chunks
    ADD CONSTRAINT csv_import_upload_chunks_upload_id_chunk_no_company_id_key UNIQUE (upload_id, chunk_no, company_id);


--
-- Name: csv_import_upload_rows csv_import_upload_rows_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_upload_rows
    ADD CONSTRAINT csv_import_upload_rows_pkey PRIMARY KEY (upload_id, chunk_no, row_no);


--
-- Name: csv_import_uploads csv_import_uploads_id_company_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_uploads
    ADD CONSTRAINT csv_import_uploads_id_company_id_key UNIQUE (id, company_id);


--
-- Name: csv_import_uploads csv_import_uploads_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_uploads
    ADD CONSTRAINT csv_import_uploads_pkey PRIMARY KEY (id);


--
-- Name: fiscal_period_close_logs fiscal_period_close_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fiscal_period_close_logs
    ADD CONSTRAINT fiscal_period_close_logs_pkey PRIMARY KEY (id);


--
-- Name: fiscal_periods fiscal_periods_id_company_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fiscal_periods
    ADD CONSTRAINT fiscal_periods_id_company_key UNIQUE (id, company_id);


--
-- Name: fiscal_periods fiscal_periods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fiscal_periods
    ADD CONSTRAINT fiscal_periods_pkey PRIMARY KEY (id);


--
-- Name: import_staging import_staging_group_seq_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_group_seq_key UNIQUE (entry_group_id, group_seq);


--
-- Name: import_staging import_staging_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_pkey PRIMARY KEY (id);


--
-- Name: journal_entries journal_entries_id_company_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entries
    ADD CONSTRAINT journal_entries_id_company_key UNIQUE (id, company_id);


--
-- Name: journal_entries journal_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entries
    ADD CONSTRAINT journal_entries_pkey PRIMARY KEY (id);


--
-- Name: journal_entry_logs journal_entry_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entry_logs
    ADD CONSTRAINT journal_entry_logs_pkey PRIMARY KEY (id);


--
-- Name: journal_entry_versions journal_entry_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entry_versions
    ADD CONSTRAINT journal_entry_versions_pkey PRIMARY KEY (entry_id, version_no);


--
-- Name: journal_lines journal_lines_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_lines
    ADD CONSTRAINT journal_lines_pkey PRIMARY KEY (id);


--
-- Name: journal_template_lines journal_template_lines_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_template_lines
    ADD CONSTRAINT journal_template_lines_pkey PRIMARY KEY (id);


--
-- Name: journal_template_lines journal_template_lines_template_id_line_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_template_lines
    ADD CONSTRAINT journal_template_lines_template_id_line_number_key UNIQUE (template_id, line_number);


--
-- Name: journal_templates journal_templates_id_company_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_templates
    ADD CONSTRAINT journal_templates_id_company_key UNIQUE (id, company_id);


--
-- Name: journal_templates journal_templates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_templates
    ADD CONSTRAINT journal_templates_pkey PRIMARY KEY (id);


--
-- Name: mapping_rules mapping_rules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mapping_rules
    ADD CONSTRAINT mapping_rules_pkey PRIMARY KEY (id);


--
-- Name: period_account_name_events period_account_name_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_account_name_events
    ADD CONSTRAINT period_account_name_events_pkey PRIMARY KEY (company_id, period_id, version_no);


--
-- Name: period_account_names period_account_names_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_account_names
    ADD CONSTRAINT period_account_names_pkey PRIMARY KEY (company_id, period_id, version_no, account_id);


--
-- Name: period_opening_balance_lines period_opening_balance_lines_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_lines
    ADD CONSTRAINT period_opening_balance_lines_pkey PRIMARY KEY (period_id, account_id);


--
-- Name: period_opening_balance_logs period_opening_balance_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_logs
    ADD CONSTRAINT period_opening_balance_logs_pkey PRIMARY KEY (id);


--
-- Name: period_opening_balance_sets period_opening_balance_sets_period_company_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_sets
    ADD CONSTRAINT period_opening_balance_sets_period_company_key UNIQUE (period_id, company_id);


--
-- Name: period_opening_balance_sets period_opening_balance_sets_period_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_sets
    ADD CONSTRAINT period_opening_balance_sets_period_key UNIQUE (period_id);


--
-- Name: period_opening_balance_sets period_opening_balance_sets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_sets
    ADD CONSTRAINT period_opening_balance_sets_pkey PRIMARY KEY (id);


--
-- Name: system_settings system_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.system_settings
    ADD CONSTRAINT system_settings_pkey PRIMARY KEY (key);


--
-- Name: tax_codes tax_codes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tax_codes
    ADD CONSTRAINT tax_codes_pkey PRIMARY KEY (id);


--
-- Name: account_display_history_account_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX account_display_history_account_idx ON public.account_display_history USING btree (company_id, account_id, event_id);


--
-- Name: account_display_history_baseline_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX account_display_history_baseline_key ON public.account_display_history USING btree (company_id, account_id) WHERE (operation = 'BASELINE'::text);


--
-- Name: csv_import_batches_hash_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_batches_hash_idx ON public.csv_import_batches USING btree (company_id, file_hash, committed_at, sequence_no) WHERE (file_hash IS NOT NULL);


--
-- Name: csv_import_batches_list_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_batches_list_idx ON public.csv_import_batches USING btree (company_id, loaded_at DESC, id);


--
-- Name: csv_import_jobs_active_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX csv_import_jobs_active_batch_idx ON public.csv_import_jobs USING btree (batch_id) WHERE (status = ANY (ARRAY['QUEUED'::text, 'RUNNING'::text]));


--
-- Name: csv_import_jobs_active_period_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_jobs_active_period_idx ON public.csv_import_jobs USING btree (period_id) WHERE (status = ANY (ARRAY['QUEUED'::text, 'RUNNING'::text]));


--
-- Name: csv_import_jobs_company_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_jobs_company_batch_idx ON public.csv_import_jobs USING btree (company_id, batch_id, finished_at DESC, id DESC);


--
-- Name: csv_import_jobs_live_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_jobs_live_batch_idx ON public.csv_import_jobs USING btree (live_batch_id);


--
-- Name: csv_import_jobs_queue_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_jobs_queue_idx ON public.csv_import_jobs USING btree (queued_at, id) WHERE (status = 'QUEUED'::text);


--
-- Name: csv_import_result_rows_page_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_result_rows_page_idx ON public.csv_import_result_rows USING btree (company_id, batch_id, id);


--
-- Name: csv_import_uploads_cleanup_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_uploads_cleanup_idx ON public.csv_import_uploads USING btree (updated_at, id);


--
-- Name: csv_import_uploads_list_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_uploads_list_idx ON public.csv_import_uploads USING btree (company_id, updated_at DESC, id);


--
-- Name: csv_import_uploads_period_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX csv_import_uploads_period_idx ON public.csv_import_uploads USING btree (period_id, company_id);


--
-- Name: fiscal_period_close_logs_period_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX fiscal_period_close_logs_period_idx ON public.fiscal_period_close_logs USING btree (period_id, changed_at);


--
-- Name: idx_account_aliases_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_account_aliases_account_id ON public.account_aliases USING btree (account_id);


--
-- Name: idx_account_aliases_normalized; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_account_aliases_normalized ON public.account_aliases USING btree (normalized_alias);


--
-- Name: idx_fiscal_periods_single_current; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_fiscal_periods_single_current ON public.fiscal_periods USING btree (company_id) WHERE (is_current = true);


--
-- Name: idx_journal_entries_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_journal_entries_date ON public.journal_entries USING btree (date);


--
-- Name: idx_journal_entries_period_company; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_journal_entries_period_company ON public.journal_entries USING btree (period_id, company_id);


--
-- Name: idx_journal_entry_logs_changed_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_journal_entry_logs_changed_at ON public.journal_entry_logs USING btree (changed_at);


--
-- Name: idx_journal_entry_logs_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_journal_entry_logs_entry_id ON public.journal_entry_logs USING btree (entry_id);


--
-- Name: idx_journal_lines_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_journal_lines_account_id ON public.journal_lines USING btree (account_id);


--
-- Name: idx_journal_lines_amount; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_journal_lines_amount ON public.journal_lines USING btree (amount);


--
-- Name: idx_journal_lines_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_journal_lines_entry_id ON public.journal_lines USING btree (entry_id);


--
-- Name: import_staging_csv_import_batch_group_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX import_staging_csv_import_batch_group_idx ON public.import_staging USING btree (csv_import_batch_id, entry_group_id, group_seq) WHERE ((entry_group_id IS NOT NULL) AND (csv_import_excluded_at IS NULL));


--
-- Name: import_staging_csv_import_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX import_staging_csv_import_batch_idx ON public.import_staging USING btree (csv_import_batch_id, company_id, id);


--
-- Name: journal_entries_csv_import_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX journal_entries_csv_import_batch_idx ON public.journal_entries USING btree (csv_import_batch_id) WHERE (csv_import_batch_id IS NOT NULL);


--
-- Name: period_opening_balance_logs_period_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX period_opening_balance_logs_period_idx ON public.period_opening_balance_logs USING btree (period_id, changed_at);


--
-- Name: uq_journal_entries_period_reference_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_journal_entries_period_reference_number ON public.journal_entries USING btree (period_id, reference_number) WHERE (reference_number IS NOT NULL);


--
-- Name: accounts trg_accounts_a_fill_company_kind; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_accounts_a_fill_company_kind BEFORE INSERT OR UPDATE OF company_id ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.fill_account_company_kind();


--
-- Name: accounts trg_accounts_b_inherit_parent; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_accounts_b_inherit_parent BEFORE INSERT OR UPDATE OF parent_id, type, bs_category, pl_category ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.inherit_parent_account_attrs();


--
-- Name: accounts trg_accounts_c_guard_opening_lines; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_accounts_c_guard_opening_lines BEFORE UPDATE OF type, bs_category, parent_id ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.guard_opening_balance_line_accounts();


--
-- Name: accounts trg_accounts_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_accounts_company_immutable BEFORE UPDATE OF company_id ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: accounts trg_accounts_d_guard_closed_periods; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_accounts_d_guard_closed_periods BEFORE UPDATE OF type, bs_category, pl_category, parent_id ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.guard_account_in_closed_periods();


--
-- Name: accounts trg_accounts_guard_carry_forward; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_accounts_guard_carry_forward BEFORE UPDATE OF type, bs_category, parent_id ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.guard_carry_forward_account();


--
-- Name: accounts trg_accounts_propagate_to_children; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_accounts_propagate_to_children AFTER UPDATE OF type, bs_category, pl_category ON public.accounts FOR EACH ROW WHEN ((new.parent_id IS NULL)) EXECUTE FUNCTION public.propagate_parent_account_attrs();


--
-- Name: accounts trg_accounts_record_display_history; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_accounts_record_display_history AFTER INSERT OR DELETE OR UPDATE OF id, name, code, parent_id ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.record_account_display_history();


--
-- Name: companies trg_companies_check_carry_forward; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_companies_check_carry_forward BEFORE INSERT OR UPDATE OF carry_forward_account_id ON public.companies FOR EACH ROW EXECUTE FUNCTION public.check_company_carry_forward();


--
-- Name: companies trg_companies_guard_closed_carry_forward; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_companies_guard_closed_carry_forward BEFORE UPDATE OF carry_forward_account_id ON public.companies FOR EACH ROW EXECUTE FUNCTION public.guard_closed_carry_forward();


--
-- Name: companies trg_companies_kind_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_companies_kind_immutable BEFORE UPDATE OF kind ON public.companies FOR EACH ROW EXECUTE FUNCTION public.forbid_company_kind_change();


--
-- Name: fiscal_periods trg_fiscal_periods_check_entries; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fiscal_periods_check_entries BEFORE UPDATE OF start_date, end_date ON public.fiscal_periods FOR EACH ROW EXECUTE FUNCTION public.check_fiscal_period_entries();


--
-- Name: fiscal_periods trg_fiscal_periods_close_state; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fiscal_periods_close_state BEFORE UPDATE OF closed_at ON public.fiscal_periods FOR EACH ROW EXECUTE FUNCTION public.guard_period_close_state();


--
-- Name: fiscal_periods trg_fiscal_periods_closed_dates; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fiscal_periods_closed_dates BEFORE UPDATE OF start_date, end_date ON public.fiscal_periods FOR EACH ROW EXECUTE FUNCTION public.guard_fiscal_period_dates();


--
-- Name: fiscal_periods trg_fiscal_periods_closed_delete; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fiscal_periods_closed_delete BEFORE DELETE ON public.fiscal_periods FOR EACH ROW EXECUTE FUNCTION public.guard_fiscal_period_delete();


--
-- Name: fiscal_periods trg_fiscal_periods_closed_insert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fiscal_periods_closed_insert BEFORE INSERT ON public.fiscal_periods FOR EACH ROW EXECUTE FUNCTION public.guard_fiscal_period_insert();


--
-- Name: fiscal_periods trg_fiscal_periods_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fiscal_periods_company_immutable BEFORE UPDATE OF company_id ON public.fiscal_periods FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: fiscal_periods trg_fiscal_periods_record_account_names; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fiscal_periods_record_account_names AFTER UPDATE OF closed_at ON public.fiscal_periods FOR EACH ROW WHEN ((old.closed_at IS DISTINCT FROM new.closed_at)) EXECUTE FUNCTION public.record_period_account_names();


--
-- Name: import_staging trg_import_staging_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_import_staging_company_immutable BEFORE UPDATE OF company_id ON public.import_staging FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: journal_entries trg_journal_entries_a_fill_company; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_entries_a_fill_company BEFORE INSERT ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.fill_journal_entry_company();


--
-- Name: journal_entries trg_journal_entries_balance; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_journal_entries_balance AFTER INSERT ON public.journal_entries DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_journal_entry_balance();


--
-- Name: journal_entries trg_journal_entries_check_period; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_entries_check_period BEFORE INSERT OR UPDATE OF date, period_id ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.check_journal_entry_period();


--
-- Name: journal_entries trg_journal_entries_closed_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_entries_closed_guard BEFORE INSERT OR DELETE OR UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.guard_closed_period_journal_entry();


--
-- Name: journal_entries trg_journal_entries_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_entries_company_immutable BEFORE UPDATE OF company_id ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: journal_entries trg_journal_entries_created_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_entries_created_at BEFORE INSERT OR UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.fix_journal_entry_created_at();


--
-- Name: journal_entries trg_journal_entries_touch_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_entries_touch_updated_at BEFORE UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.touch_journal_entry_updated_at();


--
-- Name: journal_entries trg_journal_entry_changes; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_entry_changes BEFORE DELETE OR UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.log_journal_entry_changes();


--
-- Name: journal_lines trg_journal_lines_a_fill_company; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_lines_a_fill_company BEFORE INSERT ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.fill_journal_line_company();


--
-- Name: journal_lines trg_journal_lines_balance; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_journal_lines_balance AFTER INSERT OR DELETE OR UPDATE ON public.journal_lines DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_journal_entry_balance();


--
-- Name: journal_lines trg_journal_lines_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_lines_company_immutable BEFORE UPDATE OF company_id ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: journal_lines trg_journal_lines_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_lines_guard BEFORE INSERT OR DELETE OR UPDATE ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.guard_journal_line_change();


--
-- Name: journal_lines trg_journal_lines_z_closed_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_lines_z_closed_guard BEFORE INSERT OR DELETE OR UPDATE ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.guard_closed_period_journal_line();


--
-- Name: journal_template_lines trg_journal_template_lines_a_fill_company; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_template_lines_a_fill_company BEFORE INSERT ON public.journal_template_lines FOR EACH ROW EXECUTE FUNCTION public.fill_template_line_company();


--
-- Name: journal_template_lines trg_journal_template_lines_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_template_lines_company_immutable BEFORE UPDATE OF company_id ON public.journal_template_lines FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: journal_templates trg_journal_templates_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_templates_company_immutable BEFORE UPDATE OF company_id ON public.journal_templates FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: journal_lines trg_lines_changes_bump_parent; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_lines_changes_bump_parent AFTER INSERT OR DELETE OR UPDATE ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.bump_parent_entry_updated_at();


--
-- Name: mapping_rules trg_mapping_rules_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_mapping_rules_company_immutable BEFORE UPDATE OF company_id ON public.mapping_rules FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: period_opening_balance_lines trg_pob_lines_a_fill_company; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_lines_a_fill_company BEFORE INSERT ON public.period_opening_balance_lines FOR EACH ROW EXECUTE FUNCTION public.fill_opening_balance_company();


--
-- Name: period_opening_balance_lines trg_pob_lines_balanced; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_pob_lines_balanced AFTER INSERT OR DELETE OR UPDATE ON public.period_opening_balance_lines DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_opening_balance_set_balanced();


--
-- Name: period_opening_balance_lines trg_pob_lines_check_account; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_lines_check_account BEFORE INSERT OR UPDATE OF account_id ON public.period_opening_balance_lines FOR EACH ROW EXECUTE FUNCTION public.check_opening_balance_line_account();


--
-- Name: period_opening_balance_lines trg_pob_lines_closed_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_lines_closed_guard BEFORE INSERT OR DELETE OR UPDATE ON public.period_opening_balance_lines FOR EACH ROW EXECUTE FUNCTION public.guard_closed_period_opening_balance();


--
-- Name: period_opening_balance_lines trg_pob_lines_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_lines_company_immutable BEFORE UPDATE OF company_id ON public.period_opening_balance_lines FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: period_opening_balance_lines trg_pob_lines_period_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_lines_period_immutable BEFORE UPDATE OF period_id ON public.period_opening_balance_lines FOR EACH ROW EXECUTE FUNCTION public.forbid_opening_balance_period_change();


--
-- Name: period_opening_balance_logs trg_pob_logs_a_fill_company; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_logs_a_fill_company BEFORE INSERT ON public.period_opening_balance_logs FOR EACH ROW EXECUTE FUNCTION public.fill_opening_balance_company();


--
-- Name: period_opening_balance_logs trg_pob_logs_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_logs_company_immutable BEFORE UPDATE OF company_id ON public.period_opening_balance_logs FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: period_opening_balance_sets trg_pob_sets_a_fill_company; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_sets_a_fill_company BEFORE INSERT ON public.period_opening_balance_sets FOR EACH ROW EXECUTE FUNCTION public.fill_opening_balance_company();


--
-- Name: period_opening_balance_sets trg_pob_sets_closed_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_sets_closed_guard BEFORE INSERT OR DELETE OR UPDATE ON public.period_opening_balance_sets FOR EACH ROW EXECUTE FUNCTION public.guard_closed_period_opening_balance();


--
-- Name: period_opening_balance_sets trg_pob_sets_company_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_sets_company_immutable BEFORE UPDATE OF company_id ON public.period_opening_balance_sets FOR EACH ROW EXECUTE FUNCTION public.forbid_company_id_change();


--
-- Name: period_opening_balance_sets trg_pob_sets_period_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pob_sets_period_immutable BEFORE UPDATE OF period_id ON public.period_opening_balance_sets FOR EACH ROW EXECUTE FUNCTION public.forbid_opening_balance_period_change();


--
-- Name: account_aliases account_aliases_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_aliases
    ADD CONSTRAINT account_aliases_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: accounts accounts_company_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_company_fkey FOREIGN KEY (company_id) REFERENCES public.companies(id);


--
-- Name: accounts accounts_company_kind_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_company_kind_fkey FOREIGN KEY (company_id, company_kind) REFERENCES public.companies(id, kind);


--
-- Name: accounts accounts_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_parent_id_fkey FOREIGN KEY (parent_id, company_id) REFERENCES public.accounts(id, company_id);


--
-- Name: companies companies_carry_forward_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.companies
    ADD CONSTRAINT companies_carry_forward_fkey FOREIGN KEY (carry_forward_account_id, id) REFERENCES public.accounts(id, company_id);


--
-- Name: company_entry_cycles company_entry_cycles_company_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.company_entry_cycles
    ADD CONSTRAINT company_entry_cycles_company_fkey FOREIGN KEY (company_id, company_kind) REFERENCES public.companies(id, kind);


--
-- Name: csv_import_batches csv_import_batches_period_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_batches
    ADD CONSTRAINT csv_import_batches_period_fk FOREIGN KEY (period_id, company_id) REFERENCES public.fiscal_periods(id, company_id);


--
-- Name: csv_import_batches csv_import_batches_reimport_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_batches
    ADD CONSTRAINT csv_import_batches_reimport_fk FOREIGN KEY (reimport_of_batch_id, company_id) REFERENCES public.csv_import_batches(id, company_id);


--
-- Name: csv_import_jobs csv_import_jobs_live_batch_id_company_id_period_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_jobs
    ADD CONSTRAINT csv_import_jobs_live_batch_id_company_id_period_id_fkey FOREIGN KEY (live_batch_id, company_id, period_id) REFERENCES public.csv_import_batches(id, company_id, period_id) ON DELETE SET NULL (live_batch_id);


--
-- Name: csv_import_result_rows csv_import_result_rows_batch_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_result_rows
    ADD CONSTRAINT csv_import_result_rows_batch_fk FOREIGN KEY (batch_id, company_id) REFERENCES public.csv_import_batches(id, company_id);


--
-- Name: csv_import_upload_chunks csv_import_upload_chunks_upload_id_company_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_upload_chunks
    ADD CONSTRAINT csv_import_upload_chunks_upload_id_company_id_fkey FOREIGN KEY (upload_id, company_id) REFERENCES public.csv_import_uploads(id, company_id) ON DELETE CASCADE;


--
-- Name: csv_import_upload_rows csv_import_upload_rows_upload_id_chunk_no_company_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_upload_rows
    ADD CONSTRAINT csv_import_upload_rows_upload_id_chunk_no_company_id_fkey FOREIGN KEY (upload_id, chunk_no, company_id) REFERENCES public.csv_import_upload_chunks(upload_id, chunk_no, company_id) ON DELETE CASCADE;


--
-- Name: csv_import_uploads csv_import_uploads_period_id_company_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.csv_import_uploads
    ADD CONSTRAINT csv_import_uploads_period_id_company_id_fkey FOREIGN KEY (period_id, company_id) REFERENCES public.fiscal_periods(id, company_id) ON DELETE CASCADE;


--
-- Name: fiscal_period_close_logs fiscal_period_close_logs_company_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fiscal_period_close_logs
    ADD CONSTRAINT fiscal_period_close_logs_company_id_fkey FOREIGN KEY (company_id) REFERENCES public.companies(id);


--
-- Name: fiscal_periods fiscal_periods_company_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fiscal_periods
    ADD CONSTRAINT fiscal_periods_company_fkey FOREIGN KEY (company_id) REFERENCES public.companies(id);


--
-- Name: import_staging import_staging_company_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_company_fkey FOREIGN KEY (company_id) REFERENCES public.companies(id);


--
-- Name: import_staging import_staging_counter_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_counter_account_id_fkey FOREIGN KEY (counter_account_id, company_id) REFERENCES public.accounts(id, company_id);


--
-- Name: import_staging import_staging_credit_sub_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_credit_sub_account_id_fkey FOREIGN KEY (credit_sub_account_id, company_id) REFERENCES public.accounts(id, company_id) ON DELETE SET NULL (credit_sub_account_id);


--
-- Name: import_staging import_staging_credit_tax_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_credit_tax_code_id_fkey FOREIGN KEY (credit_tax_code_id) REFERENCES public.tax_codes(id) ON DELETE SET NULL;


--
-- Name: import_staging import_staging_csv_import_batch_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_csv_import_batch_fk FOREIGN KEY (csv_import_batch_id, company_id) REFERENCES public.csv_import_batches(id, company_id);


--
-- Name: import_staging import_staging_debit_sub_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_debit_sub_account_id_fkey FOREIGN KEY (debit_sub_account_id, company_id) REFERENCES public.accounts(id, company_id) ON DELETE SET NULL (debit_sub_account_id);


--
-- Name: import_staging import_staging_debit_tax_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_debit_tax_code_id_fkey FOREIGN KEY (debit_tax_code_id) REFERENCES public.tax_codes(id) ON DELETE SET NULL;


--
-- Name: import_staging import_staging_predicted_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_staging
    ADD CONSTRAINT import_staging_predicted_account_id_fkey FOREIGN KEY (predicted_account_id, company_id) REFERENCES public.accounts(id, company_id);


--
-- Name: journal_entries journal_entries_csv_import_batch_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entries
    ADD CONSTRAINT journal_entries_csv_import_batch_fk FOREIGN KEY (csv_import_batch_id, company_id, period_id) REFERENCES public.csv_import_batches(id, company_id, period_id);


--
-- Name: journal_entries journal_entries_period_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entries
    ADD CONSTRAINT journal_entries_period_id_fkey FOREIGN KEY (period_id, company_id) REFERENCES public.fiscal_periods(id, company_id);


--
-- Name: journal_lines journal_lines_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_lines
    ADD CONSTRAINT journal_lines_account_id_fkey FOREIGN KEY (account_id, company_id) REFERENCES public.accounts(id, company_id);


--
-- Name: journal_lines journal_lines_entry_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_lines
    ADD CONSTRAINT journal_lines_entry_id_fkey FOREIGN KEY (entry_id, company_id) REFERENCES public.journal_entries(id, company_id) ON DELETE CASCADE;


--
-- Name: journal_template_lines journal_template_lines_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_template_lines
    ADD CONSTRAINT journal_template_lines_account_id_fkey FOREIGN KEY (account_id, company_id) REFERENCES public.accounts(id, company_id) ON DELETE SET NULL (account_id);


--
-- Name: journal_template_lines journal_template_lines_template_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_template_lines
    ADD CONSTRAINT journal_template_lines_template_id_fkey FOREIGN KEY (template_id, company_id) REFERENCES public.journal_templates(id, company_id) ON DELETE CASCADE;


--
-- Name: journal_templates journal_templates_company_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_templates
    ADD CONSTRAINT journal_templates_company_fkey FOREIGN KEY (company_id) REFERENCES public.companies(id);


--
-- Name: mapping_rules mapping_rules_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mapping_rules
    ADD CONSTRAINT mapping_rules_account_id_fkey FOREIGN KEY (account_id, company_id) REFERENCES public.accounts(id, company_id);


--
-- Name: mapping_rules mapping_rules_company_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mapping_rules
    ADD CONSTRAINT mapping_rules_company_fkey FOREIGN KEY (company_id) REFERENCES public.companies(id);


--
-- Name: period_account_names period_account_names_company_id_period_id_version_no_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_account_names
    ADD CONSTRAINT period_account_names_company_id_period_id_version_no_fkey FOREIGN KEY (company_id, period_id, version_no) REFERENCES public.period_account_name_events(company_id, period_id, version_no);


--
-- Name: period_account_names period_account_names_company_id_period_id_version_no_paren_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_account_names
    ADD CONSTRAINT period_account_names_company_id_period_id_version_no_paren_fkey FOREIGN KEY (company_id, period_id, version_no, parent_id) REFERENCES public.period_account_names(company_id, period_id, version_no, account_id);


--
-- Name: period_opening_balance_lines period_opening_balance_lines_account_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_lines
    ADD CONSTRAINT period_opening_balance_lines_account_fkey FOREIGN KEY (account_id, company_id) REFERENCES public.accounts(id, company_id);


--
-- Name: period_opening_balance_lines period_opening_balance_lines_set_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_lines
    ADD CONSTRAINT period_opening_balance_lines_set_fkey FOREIGN KEY (period_id, company_id) REFERENCES public.period_opening_balance_sets(period_id, company_id) ON DELETE CASCADE;


--
-- Name: period_opening_balance_logs period_opening_balance_logs_company_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_logs
    ADD CONSTRAINT period_opening_balance_logs_company_fkey FOREIGN KEY (company_id) REFERENCES public.companies(id);


--
-- Name: period_opening_balance_sets period_opening_balance_sets_company_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_sets
    ADD CONSTRAINT period_opening_balance_sets_company_fkey FOREIGN KEY (company_id) REFERENCES public.companies(id);


--
-- Name: period_opening_balance_sets period_opening_balance_sets_period_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.period_opening_balance_sets
    ADD CONSTRAINT period_opening_balance_sets_period_fkey FOREIGN KEY (period_id, company_id) REFERENCES public.fiscal_periods(id, company_id);


--
-- Name: account_display_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.account_display_history ENABLE ROW LEVEL SECURITY;

--
-- Name: account_display_history account_display_history_no_direct_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY account_display_history_no_direct_access ON public.account_display_history AS RESTRICTIVE TO authenticated, anon, service_role USING (false) WITH CHECK (false);


--
-- Name: accounts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.accounts ENABLE ROW LEVEL SECURITY;

--
-- Name: accounts allow_all_accounts; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_all_accounts ON public.accounts USING (true) WITH CHECK (true);


--
-- Name: companies allow_all_companies; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_all_companies ON public.companies USING (true) WITH CHECK (true);


--
-- Name: fiscal_periods allow_all_fiscal_periods; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_all_fiscal_periods ON public.fiscal_periods USING (true) WITH CHECK (true);


--
-- Name: mapping_rules allow_all_mapping_rules; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_all_mapping_rules ON public.mapping_rules USING (true) WITH CHECK (true);


--
-- Name: period_opening_balance_lines allow_all_period_opening_balance_lines; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_all_period_opening_balance_lines ON public.period_opening_balance_lines USING (true) WITH CHECK (true);


--
-- Name: period_opening_balance_sets allow_all_period_opening_balance_sets; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_all_period_opening_balance_sets ON public.period_opening_balance_sets USING (true) WITH CHECK (true);


--
-- Name: fiscal_period_close_logs allow_insert_fiscal_period_close_logs; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_insert_fiscal_period_close_logs ON public.fiscal_period_close_logs FOR INSERT WITH CHECK (true);


--
-- Name: period_opening_balance_logs allow_insert_period_opening_balance_logs; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_insert_period_opening_balance_logs ON public.period_opening_balance_logs FOR INSERT WITH CHECK (true);


--
-- Name: fiscal_period_close_logs allow_select_fiscal_period_close_logs; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_select_fiscal_period_close_logs ON public.fiscal_period_close_logs FOR SELECT USING (true);


--
-- Name: journal_entries allow_select_journal_entries; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_select_journal_entries ON public.journal_entries FOR SELECT TO authenticated, anon USING (true);


--
-- Name: journal_entry_logs allow_select_journal_entry_logs; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_select_journal_entry_logs ON public.journal_entry_logs FOR SELECT USING (true);


--
-- Name: journal_lines allow_select_journal_lines; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_select_journal_lines ON public.journal_lines FOR SELECT TO authenticated, anon USING (true);


--
-- Name: period_opening_balance_logs allow_select_period_opening_balance_logs; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY allow_select_period_opening_balance_logs ON public.period_opening_balance_logs FOR SELECT USING (true);


--
-- Name: companies; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.companies ENABLE ROW LEVEL SECURITY;

--
-- Name: company_entry_cycles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.company_entry_cycles ENABLE ROW LEVEL SECURITY;

--
-- Name: csv_import_background_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.csv_import_background_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: csv_import_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.csv_import_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: csv_import_batches csv_import_batches_rpc_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY csv_import_batches_rpc_access ON public.csv_import_batches TO authenticated, anon USING (false) WITH CHECK (false);


--
-- Name: csv_import_jobs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.csv_import_jobs ENABLE ROW LEVEL SECURITY;

--
-- Name: csv_import_result_rows; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.csv_import_result_rows ENABLE ROW LEVEL SECURITY;

--
-- Name: csv_import_result_rows csv_import_result_rows_rpc_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY csv_import_result_rows_rpc_access ON public.csv_import_result_rows TO authenticated, anon USING (false) WITH CHECK (false);


--
-- Name: import_staging csv_import_staging_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY csv_import_staging_select ON public.import_staging FOR SELECT TO authenticated, anon USING (true);


--
-- Name: import_staging csv_import_staging_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY csv_import_staging_update ON public.import_staging FOR UPDATE TO authenticated, anon USING ((is_processed IS NOT TRUE)) WITH CHECK ((is_processed IS NOT TRUE));


--
-- Name: csv_import_upload_chunks; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.csv_import_upload_chunks ENABLE ROW LEVEL SECURITY;

--
-- Name: csv_import_upload_rows; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.csv_import_upload_rows ENABLE ROW LEVEL SECURITY;

--
-- Name: csv_import_uploads; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.csv_import_uploads ENABLE ROW LEVEL SECURITY;

--
-- Name: fiscal_period_close_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.fiscal_period_close_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: fiscal_periods; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.fiscal_periods ENABLE ROW LEVEL SECURITY;

--
-- Name: import_staging; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.import_staging ENABLE ROW LEVEL SECURITY;

--
-- Name: journal_entries; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.journal_entries ENABLE ROW LEVEL SECURITY;

--
-- Name: journal_entry_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.journal_entry_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: journal_entry_versions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.journal_entry_versions ENABLE ROW LEVEL SECURITY;

--
-- Name: journal_lines; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.journal_lines ENABLE ROW LEVEL SECURITY;

--
-- Name: mapping_rules; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.mapping_rules ENABLE ROW LEVEL SECURITY;

--
-- Name: period_account_name_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.period_account_name_events ENABLE ROW LEVEL SECURITY;

--
-- Name: period_account_name_events period_account_name_events_no_direct_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY period_account_name_events_no_direct_access ON public.period_account_name_events AS RESTRICTIVE TO authenticated, anon, service_role USING (false) WITH CHECK (false);


--
-- Name: period_account_names; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.period_account_names ENABLE ROW LEVEL SECURITY;

--
-- Name: period_account_names period_account_names_no_direct_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY period_account_names_no_direct_access ON public.period_account_names AS RESTRICTIVE TO authenticated, anon, service_role USING (false) WITH CHECK (false);


--
-- Name: period_opening_balance_lines; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.period_opening_balance_lines ENABLE ROW LEVEL SECURITY;

--
-- Name: period_opening_balance_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.period_opening_balance_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: period_opening_balance_sets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.period_opening_balance_sets ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA public TO postgres;
GRANT USAGE ON SCHEMA public TO anon;
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT USAGE ON SCHEMA public TO service_role;
GRANT USAGE ON SCHEMA public TO csv_import_worker;


--
-- Name: FUNCTION adopt_legacy_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.adopt_legacy_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.adopt_legacy_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]) TO anon;
GRANT ALL ON FUNCTION public.adopt_legacy_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]) TO authenticated;


--
-- Name: FUNCTION append_csv_import_upload_chunk(p_company_id uuid, p_upload_id uuid, p_chunk_no integer, p_rows jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.append_csv_import_upload_chunk(p_company_id uuid, p_upload_id uuid, p_chunk_no integer, p_rows jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.append_csv_import_upload_chunk(p_company_id uuid, p_upload_id uuid, p_chunk_no integer, p_rows jsonb) TO anon;
GRANT ALL ON FUNCTION public.append_csv_import_upload_chunk(p_company_id uuid, p_upload_id uuid, p_chunk_no integer, p_rows jsonb) TO authenticated;


--
-- Name: FUNCTION begin_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_row_count integer, p_chunk_count integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.begin_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_row_count integer, p_chunk_count integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.begin_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_row_count integer, p_chunk_count integer) TO anon;
GRANT ALL ON FUNCTION public.begin_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_row_count integer, p_chunk_count integer) TO authenticated;


--
-- Name: FUNCTION bulk_delete_journal_entries(p_company_id uuid, p_entry_ids uuid[]); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.bulk_delete_journal_entries(p_company_id uuid, p_entry_ids uuid[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.bulk_delete_journal_entries(p_company_id uuid, p_entry_ids uuid[]) TO anon;
GRANT ALL ON FUNCTION public.bulk_delete_journal_entries(p_company_id uuid, p_entry_ids uuid[]) TO authenticated;


--
-- Name: FUNCTION bulk_update_journal_entries(p_company_id uuid, p_entry_ids uuid[], p_date date, p_description text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.bulk_update_journal_entries(p_company_id uuid, p_entry_ids uuid[], p_date date, p_description text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.bulk_update_journal_entries(p_company_id uuid, p_entry_ids uuid[], p_date date, p_description text) TO anon;
GRANT ALL ON FUNCTION public.bulk_update_journal_entries(p_company_id uuid, p_entry_ids uuid[], p_date date, p_description text) TO authenticated;


--
-- Name: FUNCTION cancel_csv_import_job(p_company_id uuid, p_job_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.cancel_csv_import_job(p_company_id uuid, p_job_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.cancel_csv_import_job(p_company_id uuid, p_job_id uuid) TO anon;
GRANT ALL ON FUNCTION public.cancel_csv_import_job(p_company_id uuid, p_job_id uuid) TO authenticated;


--
-- Name: FUNCTION check_company_carry_forward(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_company_carry_forward() FROM PUBLIC;


--
-- Name: FUNCTION check_fiscal_period_entries(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_fiscal_period_entries() FROM PUBLIC;


--
-- Name: FUNCTION check_journal_entry_balance(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_journal_entry_balance() FROM PUBLIC;


--
-- Name: FUNCTION check_journal_entry_period(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_journal_entry_period() FROM PUBLIC;


--
-- Name: FUNCTION check_opening_balance_line_account(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_opening_balance_line_account() FROM PUBLIC;


--
-- Name: FUNCTION check_opening_balance_set_balanced(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_opening_balance_set_balanced() FROM PUBLIC;


--
-- Name: FUNCTION check_reference_number(p_period_id uuid, p_reference_number integer, p_exclude_entry_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_reference_number(p_period_id uuid, p_reference_number integer, p_exclude_entry_id uuid) FROM PUBLIC;


--
-- Name: FUNCTION clear_period_opening_balances(p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.clear_period_opening_balances(p_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.clear_period_opening_balances(p_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.clear_period_opening_balances(p_period_id uuid) TO authenticated;


--
-- Name: FUNCTION close_fiscal_period(p_period_id uuid, p_memo text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.close_fiscal_period(p_period_id uuid, p_memo text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.close_fiscal_period(p_period_id uuid, p_memo text) TO anon;
GRANT ALL ON FUNCTION public.close_fiscal_period(p_period_id uuid, p_memo text) TO authenticated;


--
-- Name: FUNCTION commit_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_confirmed_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.commit_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_confirmed_batch_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.commit_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_confirmed_batch_id uuid) TO anon;
GRANT ALL ON FUNCTION public.commit_csv_import_upload(p_company_id uuid, p_period_id uuid, p_upload_id uuid, p_hash text, p_confirmed_batch_id uuid) TO authenticated;


--
-- Name: FUNCTION company_seed_accounts(p_kind text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.company_seed_accounts(p_kind text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.company_seed_accounts(p_kind text) TO anon;
GRANT ALL ON FUNCTION public.company_seed_accounts(p_kind text) TO authenticated;


--
-- Name: FUNCTION create_company(p_name text, p_kind text, p_tax_method text, p_start_date date, p_end_date date); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.create_company(p_name text, p_kind text, p_tax_method text, p_start_date date, p_end_date date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.create_company(p_name text, p_kind text, p_tax_method text, p_start_date date, p_end_date date) TO anon;
GRANT ALL ON FUNCTION public.create_company(p_name text, p_kind text, p_tax_method text, p_start_date date, p_end_date date) TO authenticated;


--
-- Name: FUNCTION create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text) TO anon;
GRANT ALL ON FUNCTION public.create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text) TO authenticated;


--
-- Name: FUNCTION csv_import_assert_write_allowed(p_period_id uuid, p_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_assert_write_allowed(p_period_id uuid, p_batch_id uuid) FROM PUBLIC;


--
-- Name: FUNCTION csv_import_cleanup_uploads(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_cleanup_uploads() FROM PUBLIC;


--
-- Name: FUNCTION csv_import_enqueue_internal(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid, p_require_enabled boolean); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_enqueue_internal(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid, p_require_enabled boolean) FROM PUBLIC;


--
-- Name: FUNCTION csv_import_existing_request(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_existing_request(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid) FROM PUBLIC;


--
-- Name: FUNCTION csv_import_job_result(p_job public.csv_import_jobs); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_job_result(p_job public.csv_import_jobs) FROM PUBLIC;


--
-- Name: FUNCTION csv_import_worker_claim(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_worker_claim() FROM PUBLIC;
GRANT ALL ON FUNCTION public.csv_import_worker_claim() TO csv_import_worker;


--
-- Name: FUNCTION csv_import_worker_holds_lock(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_worker_holds_lock() FROM PUBLIC;
GRANT ALL ON FUNCTION public.csv_import_worker_holds_lock() TO csv_import_worker;


--
-- Name: FUNCTION csv_import_worker_recover(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_worker_recover() FROM PUBLIC;
GRANT ALL ON FUNCTION public.csv_import_worker_recover() TO csv_import_worker;


--
-- Name: FUNCTION csv_import_worker_run(p_job_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.csv_import_worker_run(p_job_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.csv_import_worker_run(p_job_id uuid) TO csv_import_worker;


--
-- Name: PROCEDURE csv_import_worker_tick(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON PROCEDURE public.csv_import_worker_tick() FROM PUBLIC;
GRANT ALL ON PROCEDURE public.csv_import_worker_tick() TO csv_import_worker;


--
-- Name: FUNCTION discard_csv_import_batch(p_company_id uuid, p_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.discard_csv_import_batch(p_company_id uuid, p_batch_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.discard_csv_import_batch(p_company_id uuid, p_batch_id uuid) TO anon;
GRANT ALL ON FUNCTION public.discard_csv_import_batch(p_company_id uuid, p_batch_id uuid) TO authenticated;


--
-- Name: FUNCTION discard_csv_import_upload(p_company_id uuid, p_upload_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.discard_csv_import_upload(p_company_id uuid, p_upload_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.discard_csv_import_upload(p_company_id uuid, p_upload_id uuid) TO anon;
GRANT ALL ON FUNCTION public.discard_csv_import_upload(p_company_id uuid, p_upload_id uuid) TO authenticated;


--
-- Name: FUNCTION edit_csv_import_staging_row(p_company_id uuid, p_batch_id uuid, p_staging_id uuid, p_changes jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.edit_csv_import_staging_row(p_company_id uuid, p_batch_id uuid, p_staging_id uuid, p_changes jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.edit_csv_import_staging_row(p_company_id uuid, p_batch_id uuid, p_staging_id uuid, p_changes jsonb) TO anon;
GRANT ALL ON FUNCTION public.edit_csv_import_staging_row(p_company_id uuid, p_batch_id uuid, p_staging_id uuid, p_changes jsonb) TO authenticated;


--
-- Name: FUNCTION enqueue_csv_import_job(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.enqueue_csv_import_job(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.enqueue_csv_import_job(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid) TO anon;
GRANT ALL ON FUNCTION public.enqueue_csv_import_job(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid, p_staging_revision bigint, p_request_id uuid) TO authenticated;


--
-- Name: FUNCTION exclude_csv_import_entry(p_company_id uuid, p_batch_id uuid, p_staging_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.exclude_csv_import_entry(p_company_id uuid, p_batch_id uuid, p_staging_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.exclude_csv_import_entry(p_company_id uuid, p_batch_id uuid, p_staging_id uuid) TO anon;
GRANT ALL ON FUNCTION public.exclude_csv_import_entry(p_company_id uuid, p_batch_id uuid, p_staging_id uuid) TO authenticated;


--
-- Name: FUNCTION fill_account_company_kind(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fill_account_company_kind() FROM PUBLIC;


--
-- Name: FUNCTION fill_journal_entry_company(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fill_journal_entry_company() FROM PUBLIC;


--
-- Name: FUNCTION fill_journal_line_company(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fill_journal_line_company() FROM PUBLIC;


--
-- Name: FUNCTION fill_opening_balance_company(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fill_opening_balance_company() FROM PUBLIC;


--
-- Name: FUNCTION fill_template_line_company(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fill_template_line_company() FROM PUBLIC;


--
-- Name: FUNCTION find_csv_import_duplicate(p_company_id uuid, p_hash text, p_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.find_csv_import_duplicate(p_company_id uuid, p_hash text, p_batch_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.find_csv_import_duplicate(p_company_id uuid, p_hash text, p_batch_id uuid) TO anon;
GRANT ALL ON FUNCTION public.find_csv_import_duplicate(p_company_id uuid, p_hash text, p_batch_id uuid) TO authenticated;


--
-- Name: FUNCTION fix_journal_entry_created_at(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fix_journal_entry_created_at() FROM PUBLIC;


--
-- Name: FUNCTION forbid_company_id_change(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.forbid_company_id_change() FROM PUBLIC;


--
-- Name: FUNCTION forbid_company_kind_change(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.forbid_company_kind_change() FROM PUBLIC;


--
-- Name: FUNCTION forbid_opening_balance_period_change(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.forbid_opening_balance_period_change() FROM PUBLIC;


--
-- Name: FUNCTION get_company_entry_cycles(p_company_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_company_entry_cycles(p_company_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_company_entry_cycles(p_company_id uuid) TO anon;
GRANT ALL ON FUNCTION public.get_company_entry_cycles(p_company_id uuid) TO authenticated;


--
-- Name: FUNCTION get_derived_opening_balances_for_period(target_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_derived_opening_balances_for_period(target_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_derived_opening_balances_for_period(target_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.get_derived_opening_balances_for_period(target_period_id uuid) TO authenticated;


--
-- Name: FUNCTION get_journal_entry_history(p_company_id uuid, p_entry_id uuid, p_after_version_no bigint, p_limit integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_journal_entry_history(p_company_id uuid, p_entry_id uuid, p_after_version_no bigint, p_limit integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_journal_entry_history(p_company_id uuid, p_entry_id uuid, p_after_version_no bigint, p_limit integer) TO anon;
GRANT ALL ON FUNCTION public.get_journal_entry_history(p_company_id uuid, p_entry_id uuid, p_after_version_no bigint, p_limit integer) TO authenticated;


--
-- Name: FUNCTION get_journal_entry_origins(p_company_id uuid, p_period_id uuid, p_entry_ids uuid[]); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_journal_entry_origins(p_company_id uuid, p_period_id uuid, p_entry_ids uuid[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_journal_entry_origins(p_company_id uuid, p_period_id uuid, p_entry_ids uuid[]) TO anon;
GRANT ALL ON FUNCTION public.get_journal_entry_origins(p_company_id uuid, p_period_id uuid, p_entry_ids uuid[]) TO authenticated;


--
-- Name: FUNCTION get_opening_balances_for_period(target_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_opening_balances_for_period(target_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_opening_balances_for_period(target_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.get_opening_balances_for_period(target_period_id uuid) TO authenticated;


--
-- Name: FUNCTION get_period_account_names(p_company_id uuid, p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_period_account_names(p_company_id uuid, p_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_period_account_names(p_company_id uuid, p_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.get_period_account_names(p_company_id uuid, p_period_id uuid) TO authenticated;


--
-- Name: FUNCTION get_period_close_check(p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_period_close_check(p_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_period_close_check(p_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.get_period_close_check(p_period_id uuid) TO authenticated;


--
-- Name: FUNCTION get_pl_data(target_period_id uuid); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.get_pl_data(target_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.get_pl_data(target_period_id uuid) TO authenticated;


--
-- Name: FUNCTION guard_account_in_closed_periods(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_account_in_closed_periods() FROM PUBLIC;


--
-- Name: FUNCTION guard_carry_forward_account(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_carry_forward_account() FROM PUBLIC;


--
-- Name: FUNCTION guard_closed_carry_forward(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_closed_carry_forward() FROM PUBLIC;


--
-- Name: FUNCTION guard_closed_period_journal_entry(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_closed_period_journal_entry() FROM PUBLIC;


--
-- Name: FUNCTION guard_closed_period_journal_line(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_closed_period_journal_line() FROM PUBLIC;


--
-- Name: FUNCTION guard_closed_period_opening_balance(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_closed_period_opening_balance() FROM PUBLIC;


--
-- Name: FUNCTION guard_fiscal_period_dates(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_fiscal_period_dates() FROM PUBLIC;


--
-- Name: FUNCTION guard_fiscal_period_delete(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_fiscal_period_delete() FROM PUBLIC;


--
-- Name: FUNCTION guard_fiscal_period_insert(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_fiscal_period_insert() FROM PUBLIC;


--
-- Name: FUNCTION guard_journal_line_change(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_journal_line_change() FROM PUBLIC;


--
-- Name: FUNCTION guard_opening_balance_line_accounts(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_opening_balance_line_accounts() FROM PUBLIC;


--
-- Name: FUNCTION guard_period_close_state(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_period_close_state() FROM PUBLIC;


--
-- Name: FUNCTION guard_period_range(p_company_id uuid, p_period_id uuid, p_start date); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.guard_period_range(p_company_id uuid, p_period_id uuid, p_start date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.guard_period_range(p_company_id uuid, p_period_id uuid, p_start date) TO anon;
GRANT ALL ON FUNCTION public.guard_period_range(p_company_id uuid, p_period_id uuid, p_start date) TO authenticated;


--
-- Name: FUNCTION import_staging_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.import_staging_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.import_staging_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid) TO anon;
GRANT ALL ON FUNCTION public.import_staging_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid) TO authenticated;


--
-- Name: FUNCTION import_staging_entries_before_phase_e(p_period_id uuid, p_staging_ids uuid[]); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.import_staging_entries_before_phase_e(p_period_id uuid, p_staging_ids uuid[]) FROM PUBLIC;


--
-- Name: FUNCTION import_staging_entries_internal(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.import_staging_entries_internal(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[], p_confirmed_batch_id uuid) FROM PUBLIC;


--
-- Name: FUNCTION inherit_parent_account_attrs(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.inherit_parent_account_attrs() FROM PUBLIC;


--
-- Name: FUNCTION insert_journal_lines(p_entry_id uuid, p_lines jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.insert_journal_lines(p_entry_id uuid, p_lines jsonb) FROM PUBLIC;


--
-- Name: FUNCTION lock_csv_import_hash(p_company_id uuid, p_hash text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.lock_csv_import_hash(p_company_id uuid, p_hash text) FROM PUBLIC;


--
-- Name: FUNCTION lock_csv_import_upload_target(p_company_id uuid, p_period_id uuid, p_hash text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.lock_csv_import_upload_target(p_company_id uuid, p_period_id uuid, p_hash text) FROM PUBLIC;


--
-- Name: FUNCTION lock_journal_entries_for_batch(p_company_id uuid, p_entry_ids uuid[]); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.lock_journal_entries_for_batch(p_company_id uuid, p_entry_ids uuid[]) FROM PUBLIC;


--
-- Name: FUNCTION lock_period_for_numbering(p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.lock_period_for_numbering(p_period_id uuid) FROM PUBLIC;


--
-- Name: FUNCTION next_reference_number(p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.next_reference_number(p_period_id uuid) FROM PUBLIC;


--
-- Name: FUNCTION opening_balance_account_ok(p_type text, p_bs_category text, p_company_kind text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.opening_balance_account_ok(p_type text, p_bs_category text, p_company_kind text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.opening_balance_account_ok(p_type text, p_bs_category text, p_company_kind text) TO anon;
GRANT ALL ON FUNCTION public.opening_balance_account_ok(p_type text, p_bs_category text, p_company_kind text) TO authenticated;


--
-- Name: FUNCTION period_assert_open(p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.period_assert_open(p_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.period_assert_open(p_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.period_assert_open(p_period_id uuid) TO authenticated;


--
-- Name: FUNCTION period_carry_forward_amount(p_company_id uuid, p_target_start date); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.period_carry_forward_amount(p_company_id uuid, p_target_start date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.period_carry_forward_amount(p_company_id uuid, p_target_start date) TO anon;
GRANT ALL ON FUNCTION public.period_carry_forward_amount(p_company_id uuid, p_target_start date) TO authenticated;


--
-- Name: FUNCTION period_close_errors(p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.period_close_errors(p_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.period_close_errors(p_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.period_close_errors(p_period_id uuid) TO authenticated;


--
-- Name: FUNCTION period_close_prev_open(p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.period_close_prev_open(p_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.period_close_prev_open(p_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.period_close_prev_open(p_period_id uuid) TO authenticated;


--
-- Name: FUNCTION period_close_warnings(p_period_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.period_close_warnings(p_period_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.period_close_warnings(p_period_id uuid) TO anon;
GRANT ALL ON FUNCTION public.period_close_warnings(p_period_id uuid) TO authenticated;


--
-- Name: FUNCTION period_lock_company(p_company_id uuid, p_exclusive boolean); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.period_lock_company(p_company_id uuid, p_exclusive boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.period_lock_company(p_company_id uuid, p_exclusive boolean) TO anon;
GRANT ALL ON FUNCTION public.period_lock_company(p_company_id uuid, p_exclusive boolean) TO authenticated;


--
-- Name: FUNCTION propagate_parent_account_attrs(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.propagate_parent_account_attrs() FROM PUBLIC;


--
-- Name: FUNCTION read_csv_import_background_enabled(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.read_csv_import_background_enabled() FROM PUBLIC;
GRANT ALL ON FUNCTION public.read_csv_import_background_enabled() TO anon;
GRANT ALL ON FUNCTION public.read_csv_import_background_enabled() TO authenticated;


--
-- Name: FUNCTION read_csv_import_batches(p_company_id uuid, p_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.read_csv_import_batches(p_company_id uuid, p_batch_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.read_csv_import_batches(p_company_id uuid, p_batch_id uuid) TO anon;
GRANT ALL ON FUNCTION public.read_csv_import_batches(p_company_id uuid, p_batch_id uuid) TO authenticated;


--
-- Name: FUNCTION read_csv_import_jobs(p_company_id uuid, p_batch_id uuid, p_request_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.read_csv_import_jobs(p_company_id uuid, p_batch_id uuid, p_request_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.read_csv_import_jobs(p_company_id uuid, p_batch_id uuid, p_request_id uuid) TO anon;
GRANT ALL ON FUNCTION public.read_csv_import_jobs(p_company_id uuid, p_batch_id uuid, p_request_id uuid) TO authenticated;


--
-- Name: FUNCTION read_csv_import_result_rows(p_company_id uuid, p_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.read_csv_import_result_rows(p_company_id uuid, p_batch_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.read_csv_import_result_rows(p_company_id uuid, p_batch_id uuid) TO anon;
GRANT ALL ON FUNCTION public.read_csv_import_result_rows(p_company_id uuid, p_batch_id uuid) TO authenticated;


--
-- Name: FUNCTION read_csv_import_staging_revision(p_company_id uuid, p_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.read_csv_import_staging_revision(p_company_id uuid, p_batch_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.read_csv_import_staging_revision(p_company_id uuid, p_batch_id uuid) TO anon;
GRANT ALL ON FUNCTION public.read_csv_import_staging_revision(p_company_id uuid, p_batch_id uuid) TO authenticated;


--
-- Name: FUNCTION read_csv_import_uploads(p_company_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.read_csv_import_uploads(p_company_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.read_csv_import_uploads(p_company_id uuid) TO anon;
GRANT ALL ON FUNCTION public.read_csv_import_uploads(p_company_id uuid) TO authenticated;


--
-- Name: FUNCTION record_account_display_history(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.record_account_display_history() FROM PUBLIC;


--
-- Name: FUNCTION record_journal_entry_version(p_entry_id uuid, p_op text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.record_journal_entry_version(p_entry_id uuid, p_op text) FROM PUBLIC;


--
-- Name: FUNCTION record_period_account_names(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.record_period_account_names() FROM PUBLIC;


--
-- Name: FUNCTION register_csv_import_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.register_csv_import_entries(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]) FROM PUBLIC;


--
-- Name: FUNCTION reopen_fiscal_period(p_period_id uuid, p_memo text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.reopen_fiscal_period(p_period_id uuid, p_memo text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.reopen_fiscal_period(p_period_id uuid, p_memo text) TO anon;
GRANT ALL ON FUNCTION public.reopen_fiscal_period(p_period_id uuid, p_memo text) TO authenticated;


--
-- Name: FUNCTION rls_auto_enable(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.rls_auto_enable() TO anon;
GRANT ALL ON FUNCTION public.rls_auto_enable() TO authenticated;
GRANT ALL ON FUNCTION public.rls_auto_enable() TO service_role;


--
-- Name: FUNCTION save_company_entry_cycle(p_company_id uuid, p_effective_from date, p_cycle text, p_deadline_rule text, p_grace_days integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.save_company_entry_cycle(p_company_id uuid, p_effective_from date, p_cycle text, p_deadline_rule text, p_grace_days integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.save_company_entry_cycle(p_company_id uuid, p_effective_from date, p_cycle text, p_deadline_rule text, p_grace_days integer) TO anon;
GRANT ALL ON FUNCTION public.save_company_entry_cycle(p_company_id uuid, p_effective_from date, p_cycle text, p_deadline_rule text, p_grace_days integer) TO authenticated;


--
-- Name: FUNCTION save_period_opening_balances(p_period_id uuid, p_lines jsonb, p_memo text, p_auto_balance boolean); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.save_period_opening_balances(p_period_id uuid, p_lines jsonb, p_memo text, p_auto_balance boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.save_period_opening_balances(p_period_id uuid, p_lines jsonb, p_memo text, p_auto_balance boolean) TO anon;
GRANT ALL ON FUNCTION public.save_period_opening_balances(p_period_id uuid, p_lines jsonb, p_memo text, p_auto_balance boolean) TO authenticated;


--
-- Name: FUNCTION search_journal_entry_histories(p_company_id uuid, p_entry_id uuid, p_date_from date, p_date_to date, p_reference_number integer, p_keyword text, p_limit integer, p_offset integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.search_journal_entry_histories(p_company_id uuid, p_entry_id uuid, p_date_from date, p_date_to date, p_reference_number integer, p_keyword text, p_limit integer, p_offset integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.search_journal_entry_histories(p_company_id uuid, p_entry_id uuid, p_date_from date, p_date_to date, p_reference_number integer, p_keyword text, p_limit integer, p_offset integer) TO anon;
GRANT ALL ON FUNCTION public.search_journal_entry_histories(p_company_id uuid, p_entry_id uuid, p_date_from date, p_date_to date, p_reference_number integer, p_keyword text, p_limit integer, p_offset integer) TO authenticated;


--
-- Name: FUNCTION stage_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_rows jsonb, p_confirmed_batch_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.stage_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_rows jsonb, p_confirmed_batch_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.stage_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_rows jsonb, p_confirmed_batch_id uuid) TO anon;
GRANT ALL ON FUNCTION public.stage_csv_import(p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_hash text, p_source_row_count integer, p_skipped_rows integer[], p_rows jsonb, p_confirmed_batch_id uuid) TO authenticated;


--
-- Name: FUNCTION touch_journal_entry_updated_at(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.touch_journal_entry_updated_at() FROM PUBLIC;
GRANT ALL ON FUNCTION public.touch_journal_entry_updated_at() TO anon;
GRANT ALL ON FUNCTION public.touch_journal_entry_updated_at() TO authenticated;


--
-- Name: FUNCTION update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text, p_expected_updated_at timestamp with time zone); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text, p_expected_updated_at timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text, p_expected_updated_at timestamp with time zone) TO anon;
GRANT ALL ON FUNCTION public.update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text, p_expected_updated_at timestamp with time zone) TO authenticated;


--
-- Name: FUNCTION validate_journal_lines(p_lines jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.validate_journal_lines(p_lines jsonb) FROM PUBLIC;


--
-- Name: TABLE account_aliases; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.account_aliases TO anon;
GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.account_aliases TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.account_aliases TO service_role;


--
-- Name: TABLE accounts; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.accounts TO anon;
GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.accounts TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.accounts TO service_role;


--
-- Name: COLUMN accounts.pl_category; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT(pl_category) ON TABLE public.accounts TO anon;
GRANT SELECT(pl_category) ON TABLE public.accounts TO authenticated;


--
-- Name: COLUMN accounts.bs_category; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT(bs_category) ON TABLE public.accounts TO anon;
GRANT SELECT(bs_category) ON TABLE public.accounts TO authenticated;


--
-- Name: TABLE companies; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,MAINTAIN,UPDATE ON TABLE public.companies TO anon;
GRANT SELECT,INSERT,MAINTAIN,UPDATE ON TABLE public.companies TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.companies TO service_role;


--
-- Name: TABLE fiscal_period_close_logs; Type: ACL; Schema: public; Owner: -
--

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.fiscal_period_close_logs TO service_role;
GRANT SELECT,INSERT ON TABLE public.fiscal_period_close_logs TO anon;
GRANT SELECT,INSERT ON TABLE public.fiscal_period_close_logs TO authenticated;


--
-- Name: TABLE fiscal_periods; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.fiscal_periods TO anon;
GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.fiscal_periods TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.fiscal_periods TO service_role;


--
-- Name: TABLE import_staging; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,MAINTAIN ON TABLE public.import_staging TO anon;
GRANT SELECT,MAINTAIN ON TABLE public.import_staging TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.import_staging TO service_role;


--
-- Name: TABLE journal_entries; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.journal_entries TO anon;
GRANT SELECT ON TABLE public.journal_entries TO authenticated;


--
-- Name: TABLE journal_entry_logs; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.journal_entry_logs TO anon;
GRANT SELECT ON TABLE public.journal_entry_logs TO authenticated;


--
-- Name: TABLE journal_lines; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.journal_lines TO anon;
GRANT SELECT ON TABLE public.journal_lines TO authenticated;


--
-- Name: TABLE journal_template_lines; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.journal_template_lines TO anon;
GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.journal_template_lines TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.journal_template_lines TO service_role;


--
-- Name: TABLE journal_templates; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.journal_templates TO anon;
GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.journal_templates TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.journal_templates TO service_role;


--
-- Name: TABLE ledger_view; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,MAINTAIN ON TABLE public.ledger_view TO anon;
GRANT SELECT,MAINTAIN ON TABLE public.ledger_view TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.ledger_view TO service_role;


--
-- Name: TABLE mapping_rules; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.mapping_rules TO anon;
GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.mapping_rules TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.mapping_rules TO service_role;


--
-- Name: TABLE period_opening_balance_lines; Type: ACL; Schema: public; Owner: -
--

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.period_opening_balance_lines TO service_role;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.period_opening_balance_lines TO anon;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.period_opening_balance_lines TO authenticated;


--
-- Name: TABLE period_opening_balance_logs; Type: ACL; Schema: public; Owner: -
--

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.period_opening_balance_logs TO service_role;
GRANT SELECT,INSERT ON TABLE public.period_opening_balance_logs TO anon;
GRANT SELECT,INSERT ON TABLE public.period_opening_balance_logs TO authenticated;


--
-- Name: TABLE period_opening_balance_sets; Type: ACL; Schema: public; Owner: -
--

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.period_opening_balance_sets TO service_role;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.period_opening_balance_sets TO anon;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.period_opening_balance_sets TO authenticated;


--
-- Name: TABLE system_settings; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.system_settings TO anon;
GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.system_settings TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.system_settings TO service_role;


--
-- Name: TABLE tax_codes; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.tax_codes TO anon;
GRANT SELECT,INSERT,DELETE,MAINTAIN,UPDATE ON TABLE public.tax_codes TO authenticated;
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE public.tax_codes TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT UPDATE ON SEQUENCES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT UPDATE ON SEQUENCES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT UPDATE ON SEQUENCES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO postgres;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO service_role;


--
-- PostgreSQL database dump complete
--
