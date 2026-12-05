-- フェーズEのロールバック。適用前のRPC、権限、列構成に戻す。
begin;

lock table public.csv_import_batches, public.import_staging, public.journal_entries,
  public.journal_entry_versions in access exclusive mode;

do $guard$
begin
  if exists (select 1 from public.csv_import_batches where file_hash is not null or committed_at is not null)
    or exists (select 1 from public.import_staging where csv_import_excluded_at is not null)
    or exists (select 1 from public.journal_entries where entry_origin is not null)
    or exists (select 1 from public.journal_entry_versions where snapshot->'entry'->>'entry_origin' is not null) then
    raise exception 'PHASE_E_DATA_EXISTS';
  end if;
end;
$guard$;

drop function public.import_staging_entries(uuid, uuid, uuid, uuid[], uuid);
drop function public.read_csv_import_result_rows(uuid, uuid);
drop function public.read_csv_import_batches(uuid, uuid);
drop function public.stage_csv_import(uuid, uuid, uuid, text, integer, integer[], jsonb, uuid);
drop function public.adopt_legacy_csv_import(uuid, uuid, uuid, uuid[]);
drop function public.exclude_csv_import_entry(uuid, uuid, uuid);
drop function public.discard_csv_import_batch(uuid, uuid);
drop function public.find_csv_import_duplicate(uuid, text, uuid);
drop function public.register_csv_import_entries(uuid, uuid, uuid, uuid[]);
drop function public.lock_csv_import_hash(uuid, text);

alter function public.import_staging_entries_before_phase_e(uuid, uuid[]) rename to import_staging_entries;
grant execute on function public.import_staging_entries(uuid, uuid[]) to anon, authenticated;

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
  insert into journal_entries (period_id, date, description, reference_number, is_opening_balance, supplement)
  values (p_period_id, p_date, p_description, v_ref, false, nullif(p_supplement, ''))
  returning id into v_entry_id;

  perform insert_journal_lines(v_entry_id, p_lines);
  perform public.record_journal_entry_version(v_entry_id, 'CREATE');

  return jsonb_build_object('id', v_entry_id, 'reference_number', v_ref);
end;
$$;

drop policy csv_import_staging_select on public.import_staging;
drop policy csv_import_staging_update on public.import_staging;
create policy allow_all_import_staging on public.import_staging using (true) with check (true);
revoke update (predicted_account_id, debit_sub_account_id, debit_tax_code_id, raw_debit_amount,
               counter_account_id, credit_sub_account_id, credit_tax_code_id, raw_credit_amount)
  on public.import_staging from anon, authenticated;
grant insert, update, delete on public.import_staging to anon, authenticated;

alter table public.import_staging drop column csv_import_batch_id, drop column csv_import_excluded_at;
alter table public.journal_entries drop column entry_origin, drop column csv_import_batch_id;
drop table public.csv_import_result_rows;
drop table public.csv_import_batches;

notify pgrst, 'reload schema';
commit;
