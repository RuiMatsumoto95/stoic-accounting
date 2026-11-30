-- 全文を1回で実行する。DB適用後、旧RPCのシグネチャと権限に戻す。
begin;

drop function public.update_journal_entry(uuid, date, text, integer, jsonb, text, timestamptz);
drop trigger trg_journal_entries_touch_updated_at on public.journal_entries;
drop function public.touch_journal_entry_updated_at();

CREATE FUNCTION public.update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_period_id        uuid;
  v_locked_period_id uuid;
  v_is_opening       boolean;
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
  select coalesce(is_opening_balance, false), period_id
    into v_is_opening, v_locked_period_id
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

  perform check_reference_number(v_period_id, p_reference_number, p_entry_id);

  update journal_entries
     set date             = p_date,
         description      = p_description,
         reference_number = coalesce(p_reference_number, reference_number),
         supplement       = case when p_supplement is null then supplement else nullif(p_supplement, '') end,
         updated_at       = now()
   where id = p_entry_id;

  if not found then
    raise exception using errcode = 'P0001', message = 'ENTRY_NOT_FOUND',
      detail = format('entry_id = %s', p_entry_id);
  end if;

  delete from journal_lines where entry_id = p_entry_id;

  perform insert_journal_lines(p_entry_id, p_lines);
end;
$$;

revoke all on function public.update_journal_entry(uuid, date, text, integer, jsonb, text) from public;
grant execute on function public.update_journal_entry(uuid, date, text, integer, jsonb, text) to anon, authenticated;

notify pgrst, 'reload schema';
commit;
