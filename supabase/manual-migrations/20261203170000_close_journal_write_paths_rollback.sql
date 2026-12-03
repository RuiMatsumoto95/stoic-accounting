-- ファイル全体を1回で実行する。段階1のACL・ポリシーを戻し、追加済みの版を保全する。
begin;
set local lock_timeout = '3s';
set local search_path = pg_catalog, pg_temp;
lock table public.journal_entries, public.journal_lines, public.journal_entry_logs in access exclusive mode;

drop policy allow_select_journal_entries on public.journal_entries;
drop policy allow_select_journal_lines on public.journal_lines;
create policy allow_all_journal_entries on public.journal_entries using (true) with check (true);
create policy allow_all_journal_lines on public.journal_lines using (true) with check (true);
create policy allow_insert_journal_entry_logs on public.journal_entry_logs for insert with check (true);

grant insert, update, delete, maintain on table public.journal_entries, public.journal_lines to anon, authenticated;
grant insert, maintain on table public.journal_entry_logs to anon, authenticated;
grant truncate, references, trigger, maintain on table public.journal_entries, public.journal_lines, public.journal_entry_logs to service_role;

grant execute on function public.insert_journal_lines(uuid, jsonb), public.validate_journal_lines(jsonb),
  public.lock_period_for_numbering(uuid), public.next_reference_number(uuid), public.check_reference_number(uuid, integer, uuid)
to anon, authenticated;

notify pgrst, 'reload schema';
commit;
