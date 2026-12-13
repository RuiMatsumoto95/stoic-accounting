begin;

set local lock_timeout = '3s';
lock table public.company_entry_cycles in access exclusive mode;

do $rollback$
begin
  if exists (select 1 from public.company_entry_cycles) then
    raise exception '処理サイクルの設定履歴があります。履歴を保全し、切り戻しの方針を確認してください。';
  end if;
end;
$rollback$;

drop function public.get_journal_entry_origins(uuid, uuid, uuid[]);
drop function public.get_company_entry_cycles(uuid);
drop function public.save_company_entry_cycle(uuid, date, text, text, integer);
drop table public.company_entry_cycles;

commit;
