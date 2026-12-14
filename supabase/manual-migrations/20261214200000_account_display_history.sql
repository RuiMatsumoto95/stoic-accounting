-- ADR-0023 段階2a。BEGIN から COMMIT まで全体を1回で実行する。
begin;

set local lock_timeout = '5s';

-- トリガーを設置して既存行を記録する間、科目への書き込みを待機させる。
lock table public.accounts in share row exclusive mode;

create table if not exists public.account_display_history (
  event_id bigint generated always as identity primary key,
  company_id uuid not null,
  account_id uuid not null,
  operation text not null,
  recorded_at timestamptz not null default pg_catalog.clock_timestamp(),
  old_name text,
  old_code text,
  old_parent_id uuid,
  new_name text,
  new_code text,
  new_parent_id uuid,
  constraint account_display_history_operation_check check (
    (operation in ('BASELINE', 'CREATE')
      and old_name is null and old_code is null and old_parent_id is null
      and new_name is not null and new_code is not null)
    or (operation = 'UPDATE'
      and old_name is not null and old_code is not null
      and new_name is not null and new_code is not null
      and (old_name, old_code, old_parent_id) is distinct from (new_name, new_code, new_parent_id))
    or (operation = 'DELETE'
      and old_name is not null and old_code is not null
      and new_name is null and new_code is null and new_parent_id is null)
  )
);

-- 過去の科目や親科目が消えても履歴は保持するため、現行マスターへの外部キーは設けない。
create index if not exists account_display_history_account_idx
  on public.account_display_history (company_id, account_id, event_id);
create unique index if not exists account_display_history_baseline_key
  on public.account_display_history (company_id, account_id) where operation = 'BASELINE';

alter table public.account_display_history enable row level security;
revoke all on table public.account_display_history from public, anon, authenticated, service_role;
revoke all on sequence public.account_display_history_event_id_seq from public, anon, authenticated, service_role;

drop policy if exists account_display_history_no_direct_access on public.account_display_history;
create policy account_display_history_no_direct_access on public.account_display_history
  as restrictive for all to anon, authenticated, service_role using (false) with check (false);

create or replace function public.record_account_display_history() returns trigger
language plpgsql security definer
set search_path to pg_catalog, pg_temp
as $$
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

alter function public.record_account_display_history() owner to postgres;
revoke all on function public.record_account_display_history() from public, anon, authenticated, service_role;

drop trigger if exists trg_accounts_record_display_history on public.accounts;
create trigger trg_accounts_record_display_history
after insert or update of id, name, code, parent_id or delete on public.accounts
for each row execute function public.record_account_display_history();

-- 再適用では、初回適用後に作成・変更した科目を移行時点の科目として扱わない。
insert into public.account_display_history (
  company_id, account_id, operation, recorded_at, new_name, new_code, new_parent_id
)
select a.company_id, a.id, 'BASELINE', pg_catalog.statement_timestamp(), a.name, a.code, a.parent_id
from public.accounts a
where not exists (
  select 1 from public.account_display_history h where h.company_id = a.company_id and h.account_id = a.id
);

commit;
