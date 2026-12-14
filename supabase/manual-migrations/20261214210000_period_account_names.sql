-- ADR-0023 段階2b。段階2aの適用後、BEGINからCOMMITまで全体を1回で実行する。
begin;

set local lock_timeout = '5s';
lock table public.fiscal_periods, public.accounts, public.journal_entries in share row exclusive mode;

create table public.period_account_name_events (
  company_id uuid not null,
  period_id uuid not null,
  version_no bigint not null check (version_no > 0),
  operation text not null,
  source text,
  closed_at timestamptz not null,
  recorded_at timestamptz not null,
  account_count integer not null check (account_count >= 0),
  primary key (company_id, period_id, version_no),
  constraint period_account_name_events_operation_check check (
    (operation = 'CLOSE' and source is not null and source in ('CLOSE', 'BASELINE'))
    or (operation = 'REOPEN' and source is null and account_count = 0)
  )
);

-- 解除済みの期や科目を後で削除しても、当時の表示と操作履歴を保全する。
create table public.period_account_names (
  company_id uuid not null,
  period_id uuid not null,
  version_no bigint not null,
  account_id uuid not null,
  name text not null,
  code text not null,
  type text not null,
  parent_id uuid,
  primary key (company_id, period_id, version_no, account_id),
  foreign key (company_id, period_id, version_no)
    references public.period_account_name_events (company_id, period_id, version_no),
  foreign key (company_id, period_id, version_no, parent_id)
    references public.period_account_names (company_id, period_id, version_no, account_id)
);

alter table public.period_account_name_events enable row level security;
alter table public.period_account_names enable row level security;
revoke all on table public.period_account_name_events, public.period_account_names
  from public, anon, authenticated, service_role;

create policy period_account_name_events_no_direct_access on public.period_account_name_events
  as restrictive for all to anon, authenticated, service_role using (false) with check (false);
create policy period_account_names_no_direct_access on public.period_account_names
  as restrictive for all to anon, authenticated, service_role using (false) with check (false);

-- 確定・解除のBEFOREトリガーで確保した会社ロックは、AFTERトリガーでも保持される。
create function public.record_period_account_names() returns trigger
language plpgsql security definer
set search_path to pg_catalog, pg_temp
as $$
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

alter function public.record_period_account_names() owner to postgres;
revoke all on function public.record_period_account_names() from public, anon, authenticated, service_role;

create trigger trg_fiscal_periods_record_account_names
after update of closed_at on public.fiscal_periods
for each row when (old.closed_at is distinct from new.closed_at)
execute function public.record_period_account_names();

-- 既存の確定済み期に当時の名称はない。確定日時を維持し、適用時点の値と採取日時を区別する。
with account_counts as (
  select a.company_id, count(*)::integer as account_count from public.accounts a group by a.company_id
), events as (
  insert into public.period_account_name_events (
    company_id, period_id, version_no, operation, source, closed_at, recorded_at, account_count
  )
  select p.company_id, p.id, 1, 'CLOSE', 'BASELINE', p.closed_at, statement_timestamp(), coalesce(c.account_count, 0)
  from public.fiscal_periods p left join account_counts c on c.company_id = p.company_id
  where p.closed_at is not null
  returning company_id, period_id, version_no
)
insert into public.period_account_names (company_id, period_id, version_no, account_id, name, code, type, parent_id)
select e.company_id, e.period_id, e.version_no, a.id, a.name, a.code, a.type, a.parent_id
from events e join public.accounts a on a.company_id = e.company_id;

create or replace function public.record_journal_entry_version(p_entry_id uuid, p_op text) returns void
language plpgsql
set search_path to pg_catalog, pg_temp
as $$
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

revoke all on function public.record_journal_entry_version(uuid, text) from public, anon, authenticated, service_role;

create function public.get_period_account_names(p_company_id uuid, p_period_id uuid) returns jsonb
language plpgsql stable security definer
set search_path to pg_catalog, pg_temp
as $$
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

alter function public.get_period_account_names(uuid, uuid) owner to postgres;
revoke all on function public.get_period_account_names(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_period_account_names(uuid, uuid) to anon, authenticated;

commit;
