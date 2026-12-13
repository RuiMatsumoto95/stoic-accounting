begin;

set local lock_timeout = '3s';

create table public.company_entry_cycles (
  company_id uuid not null,
  company_kind text not null,
  effective_from date not null,
  cycle text not null,
  deadline_rule text not null,
  grace_days integer not null,
  created_at timestamptz not null default clock_timestamp(),
  primary key (company_id, effective_from),
  constraint company_entry_cycles_company_fkey
    foreign key (company_id, company_kind) references public.companies (id, kind),
  constraint company_entry_cycles_effective_from_check check (isfinite(effective_from)),
  constraint company_entry_cycles_deadline_check check (
    (deadline_rule = 'CYCLE_END_PLUS_DAYS' and grace_days between 0 and
      case cycle
        when 'DAILY' then 59
        when 'WEEKLY' then 53
        when 'MONTHLY' then 29
        else -1
      end)
    or (deadline_rule = 'NEXT_MONTH_END' and cycle = 'MONTHLY' and grace_days = 0)
  )
);

alter table public.company_entry_cycles owner to postgres;
alter table public.company_entry_cycles enable row level security;
revoke all on table public.company_entry_cycles from public, anon, authenticated, service_role;
revoke truncate, references, trigger, maintain on table public.company_entry_cycles
  from public, anon, authenticated, service_role;

create function public.save_company_entry_cycle(
  p_company_id uuid,
  p_effective_from date,
  p_cycle text,
  p_deadline_rule text,
  p_grace_days integer
)
returns void
language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp
as $function$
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
$function$;

create function public.get_company_entry_cycles(p_company_id uuid)
returns table (
  effective_from date,
  cycle text,
  deadline_rule text,
  grace_days integer,
  created_at timestamptz
)
language plpgsql stable security definer
set search_path = pg_catalog, pg_temp
as $function$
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
$function$;

create function public.get_journal_entry_origins(p_company_id uuid, p_period_id uuid, p_entry_ids uuid[])
returns table (
  entry_id uuid,
  has_origin boolean,
  transaction_date date,
  created_at timestamptz
)
language plpgsql stable security definer
set search_path = pg_catalog, pg_temp
as $function$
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
$function$;

alter function public.save_company_entry_cycle(uuid, date, text, text, integer) owner to postgres;
alter function public.get_company_entry_cycles(uuid) owner to postgres;
alter function public.get_journal_entry_origins(uuid, uuid, uuid[]) owner to postgres;

revoke all on function public.save_company_entry_cycle(uuid, date, text, text, integer),
  public.get_company_entry_cycles(uuid), public.get_journal_entry_origins(uuid, uuid, uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.save_company_entry_cycle(uuid, date, text, text, integer),
  public.get_company_entry_cycles(uuid), public.get_journal_entry_origins(uuid, uuid, uuid[])
  to anon, authenticated;

commit;
