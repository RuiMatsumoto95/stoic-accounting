-- 段階1。ファイル全体を1回で実行する。7引数版の版照合SQLの適用が前提。
begin;

do $preflight$
declare
  v_role name;
begin
  if current_user <> 'postgres' then
    raise exception '段階1は postgres として実行してください';
  end if;

  if to_regprocedure('public.update_journal_entry(uuid,date,text,integer,jsonb,text,timestamptz)') is null
     or to_regprocedure('public.update_journal_entry(uuid,date,text,integer,jsonb,text)') is not null
     or not exists (
       select 1 from pg_catalog.pg_trigger
       where tgrelid = 'public.journal_entries'::regclass
         and tgname = 'trg_journal_entries_touch_updated_at' and tgenabled in ('O', 'A')
     ) then
    raise exception '20261130223000_journal_edit_version.sql の適用が必要です';
  end if;

  if exists (
    select 1 from pg_catalog.pg_proc
    where oid in (
      'public.create_journal_entry(uuid, date, text, integer, jsonb, text)'::regprocedure,
      'public.update_journal_entry(uuid, date, text, integer, jsonb, text, timestamptz)'::regprocedure,
      'public.import_staging_entries(uuid, uuid[])'::regprocedure
    ) and (proowner <> 'postgres'::regrole or prosecdef or has_function_privilege('public', oid, 'EXECUTE'))
  ) then
    raise exception '既存の保存RPCの所有者、実行モード、または PUBLIC の実行権限が想定と異なります';
  end if;

  if to_regclass('public.journal_entry_versions') is not null and not exists (
    select 1 from pg_catalog.pg_class
    where oid = to_regclass('public.journal_entry_versions') and relkind = 'r'
      and relowner = 'postgres'::regrole
      and obj_description(oid, 'pg_class') = '仕訳履歴 段階1 (20261203150000)'
  ) then
    raise exception 'journal_entry_versions の既存定義を確認してください';
  end if;

  foreach v_role in array array['anon', 'authenticated', 'service_role']::name[] loop
    if pg_catalog.has_schema_privilege(v_role, 'public', 'CREATE') then
      raise exception 'public スキーマに CREATE を持つロールがあります (%).', v_role;
    end if;
    if v_role <> 'service_role' and (
      pg_catalog.has_table_privilege(v_role, 'public.journal_entries', 'TRIGGER') or
      pg_catalog.has_table_privilege(v_role, 'public.journal_lines', 'TRIGGER') or
      pg_catalog.has_table_privilege(v_role, 'public.import_staging', 'TRIGGER')
    ) then
      raise exception '保存先テーブルに TRIGGER を持つアプリロールがあります (%).', v_role;
    end if;
  end loop;
end;
$preflight$;

-- ロールバックで保全した版があれば再適用でも使う。
create table if not exists public.journal_entry_versions (
  entry_id uuid not null,
  version_no bigint not null check (version_no > 0),
  company_id uuid not null,
  period_id uuid not null,
  op text not null check (op in ('CREATE', 'CSV_IMPORT', 'UPDATE', 'BULK_UPDATE', 'DELETE', 'BASELINE')),
  recorded_at timestamptz not null default clock_timestamp(),
  snapshot jsonb not null,
  primary key (entry_id, version_no)
);

comment on table public.journal_entry_versions is '仕訳履歴 段階1 (20261203150000)';
alter table public.journal_entry_versions enable row level security;
revoke all on table public.journal_entry_versions from public, anon, authenticated, service_role;

create function public.fix_journal_entry_created_at() returns trigger
language plpgsql
set search_path to pg_catalog
as $function$
begin
  if tg_op = 'INSERT' then
    new.created_at := clock_timestamp();
  elsif new.created_at is distinct from old.created_at then
    raise exception using errcode = 'P0001', message = 'JOURNAL_CREATED_AT_IMMUTABLE';
  end if;
  return new;
end;
$function$;

revoke all on function public.fix_journal_entry_created_at() from public, anon, authenticated, service_role;

create trigger trg_journal_entries_created_at
before insert or update on public.journal_entries
for each row execute function public.fix_journal_entry_created_at();

create function public.record_journal_entry_version(p_entry_id uuid, p_op text) returns void
language plpgsql
set search_path to pg_catalog, pg_temp
as $function$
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

  select coalesce(jsonb_agg(to_jsonb(l) order by l.line_number, l.id), '[]'::jsonb) into v_lines
  from public.journal_lines l
  where l.entry_id = p_entry_id;

  insert into public.journal_entry_versions (entry_id, version_no, company_id, period_id, op, snapshot)
  values (p_entry_id, v_version_no, v_entry.company_id, v_entry.period_id, p_op,
          jsonb_build_object('entry', to_jsonb(v_entry), 'lines', v_lines));
end;
$function$;

revoke all on function public.record_journal_entry_version(uuid, text) from public, anon, authenticated, service_role;

-- SET search_path = public を持つ呼び出し先も固定する。
-- 設定を持たない旧ログと明細の連鎖更新は、RPC実行中の参照順を引き継ぐ。
alter function public.validate_journal_lines(jsonb) set search_path to pg_catalog, public, pg_temp;
alter function public.lock_period_for_numbering(uuid) set search_path to pg_catalog, public, pg_temp;
alter function public.next_reference_number(uuid) set search_path to pg_catalog, public, pg_temp;
alter function public.check_reference_number(uuid, integer, uuid) set search_path to pg_catalog, public, pg_temp;
alter function public.insert_journal_lines(uuid, jsonb) set search_path to pg_catalog, public, pg_temp;
alter function public.fill_journal_entry_company() set search_path to pg_catalog, public, pg_temp;
alter function public.fill_journal_line_company() set search_path to pg_catalog, public, pg_temp;
alter function public.check_journal_entry_period() set search_path to pg_catalog, public, pg_temp;
alter function public.guard_closed_period_journal_entry() set search_path to pg_catalog, public, pg_temp;
alter function public.guard_closed_period_journal_line() set search_path to pg_catalog, public, pg_temp;
alter function public.period_assert_open(uuid) set search_path to pg_catalog, public, pg_temp;
alter function public.guard_journal_line_change() set search_path to pg_catalog, public, pg_temp;
alter function public.forbid_company_id_change() set search_path to pg_catalog, public, pg_temp;
alter function public.check_journal_entry_balance() set search_path to pg_catalog, public, pg_temp;

create or replace function public.create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql
    security definer
    set search_path to pg_catalog, public, pg_temp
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

create or replace function public.update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL::text, p_expected_updated_at timestamptz DEFAULT NULL) RETURNS void
    LANGUAGE plpgsql
    security definer
    set search_path to pg_catalog, public, pg_temp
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

create or replace function public.import_staging_entries(p_period_id uuid, p_staging_ids uuid[]) RETURNS integer
    LANGUAGE plpgsql
    security definer
    set search_path to pg_catalog, public, pg_temp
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

-- 対象をすべてロックしてから書き込む。旧APIと同じく会社外・消滅済みの行は対象外。
create function public.lock_journal_entries_for_batch(p_company_id uuid, p_entry_ids uuid[]) returns uuid[]
language plpgsql
set search_path to pg_catalog, pg_temp
as $function$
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
$function$;

revoke all on function public.lock_journal_entries_for_batch(uuid, uuid[]) from public, anon, authenticated, service_role;

create function public.bulk_update_journal_entries(
  p_company_id uuid, p_entry_ids uuid[], p_date date default null, p_description text default null
) returns void
language plpgsql
security definer
set search_path to pg_catalog, public, pg_temp
as $function$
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
$function$;

create function public.bulk_delete_journal_entries(p_company_id uuid, p_entry_ids uuid[]) returns void
language plpgsql
security definer
set search_path to pg_catalog, public, pg_temp
as $function$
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
$function$;

revoke all on function public.bulk_update_journal_entries(uuid, uuid[], date, text) from public, anon, authenticated, service_role;
revoke all on function public.bulk_delete_journal_entries(uuid, uuid[]) from public, anon, authenticated, service_role;
grant execute on function public.bulk_update_journal_entries(uuid, uuid[], date, text) to anon, authenticated;
grant execute on function public.bulk_delete_journal_entries(uuid, uuid[]) to anon, authenticated;

notify pgrst, 'reload schema';
commit;
