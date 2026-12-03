begin;

drop function public.get_journal_entry_history(uuid, uuid, bigint, integer);
drop function public.search_journal_entry_histories(uuid, uuid, date, date, integer, text, integer, integer);

commit;
