begin;

create function public.search_journal_entry_histories(
  p_company_id uuid,
  p_entry_id uuid default null,
  p_date_from date default null,
  p_date_to date default null,
  p_reference_number integer default null,
  p_keyword text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns table (
  entry_id uuid,
  period_id uuid,
  version_count bigint,
  first_recorded_at timestamptz,
  last_op text,
  date date,
  description text,
  reference_number integer,
  total_count bigint
)
language plpgsql stable security definer
set search_path = pg_catalog, public, pg_temp
as $function$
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
$function$;

create function public.get_journal_entry_history(
  p_company_id uuid,
  p_entry_id uuid,
  p_after_version_no bigint default 0,
  p_limit integer default 200
)
returns table (
  version_no bigint,
  op text,
  recorded_at timestamptz,
  period_id uuid,
  snapshot jsonb
)
language plpgsql stable security definer
set search_path = pg_catalog, public, pg_temp
as $function$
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
$function$;

alter function public.search_journal_entry_histories(uuid, uuid, date, date, integer, text, integer, integer) owner to postgres;
alter function public.get_journal_entry_history(uuid, uuid, bigint, integer) owner to postgres;

revoke all on function public.search_journal_entry_histories(uuid, uuid, date, date, integer, text, integer, integer),
  public.get_journal_entry_history(uuid, uuid, bigint, integer) from public, anon, authenticated, service_role;
grant execute on function public.search_journal_entry_histories(uuid, uuid, date, date, integer, text, integer, integer),
  public.get_journal_entry_history(uuid, uuid, bigint, integer) to anon, authenticated;

commit;
