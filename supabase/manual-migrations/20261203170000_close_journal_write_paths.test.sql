-- ADR-0021 段階1の定義ダンプを復元した検証DBで、DOブロック全体を1回で実行する。
-- 仕訳履歴の段階2を検査し、最後の意図的な例外で取り消す。
do $test$
declare
  v_role text;
  v_company uuid;
  v_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_entry uuid;
  v_csv uuid;
  v_other uuid;
  v_stage uuid;
  v_batch uuid;
  v_lines jsonb;
  v_expanded jsonb;
  v_created timestamptz;
  v_before_create timestamptz;
  v_token timestamptz;
  v_changed timestamptz;
  v_before_delete jsonb;
  v_csv_before_delete jsonb;
  v_other_before_delete jsonb;
  v_sql text;
begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'journal_entries'
                 and policyname = 'allow_select_journal_entries') then
    raise exception '段階2の変更SQLを先に適用してください';
  end if;

  create function pg_temp.stage2_snapshot(p_id uuid) returns jsonb language sql stable as $fn$
    select jsonb_build_object('entry', to_jsonb(e), 'lines', (
      -- 科目表示の段階2b適用後も、全明細と記録時点の科目情報を比較する。
      select jsonb_agg((to_jsonb(l) || case
        when to_regprocedure('public.get_period_account_names(uuid,uuid)') is not null then jsonb_build_object(
          'account_name', a.name, 'account_code', a.code,
          'parent_account_id', a.parent_id, 'parent_account_name', p.name, 'parent_account_code', p.code
        ) else '{}'::jsonb end) order by l.line_number, l.id)
      from public.journal_lines l
      left join public.accounts a on (a.company_id, a.id) = (l.company_id, l.account_id)
      left join public.accounts p on (p.company_id, p.id) = (a.company_id, a.parent_id)
      where l.entry_id = e.id
    )) from public.journal_entries e where e.id = p_id;
  $fn$;

  create function pg_temp.stage2_version(p_id uuid, p_no bigint, p_op text, p_expected jsonb) returns void
  language plpgsql as $fn$
  begin
    if p_expected is null or not exists (
      select 1 from public.journal_entry_versions
      where entry_id = p_id and version_no = p_no and op = p_op and snapshot = p_expected
        and company_id = (p_expected->'entry'->>'company_id')::uuid
        and period_id = (p_expected->'entry'->>'period_id')::uuid
    ) or (select count(*) from public.journal_entry_versions where entry_id = p_id) <> p_no then
      raise exception '件数・版番号・種別・ヘッダー・全明細が不一致 (% / % / %)', p_id, p_no, p_op;
    end if;
  end;
  $fn$;

  if exists (
    select 1 from unnest(array['public.journal_entries', 'public.journal_lines', 'public.journal_entry_logs',
      'public.journal_entry_versions']) as t(name)
    where has_table_privilege('service_role', t.name, 'TRUNCATE')
  ) then
    raise exception 'service_role の TRUNCATE 権限が残っています';
  end if;

  foreach v_role in array array['anon', 'authenticated'] loop
    v_company := (public.create_company('仕訳履歴段階2 ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT',
      '2099-01-01', '2099-12-31')->>'company_id')::uuid;
    select id into strict v_period from public.fiscal_periods where company_id = v_company;
    select id into strict v_debit from public.accounts where company_id = v_company and code = '100';
    select id into strict v_credit from public.accounts where company_id = v_company and code = '101';
    v_lines := jsonb_build_array(
      jsonb_build_object('side', 'DEBIT', 'account_id', v_debit, 'amount', '123.45'),
      jsonb_build_object('side', 'CREDIT', 'account_id', v_credit, 'amount', '123.45')
    );
    v_expanded := jsonb_build_array(
      jsonb_build_object('side', 'DEBIT', 'account_id', v_debit, 'amount', '100.25', 'tax_code', 'NONE'),
      jsonb_build_object('side', 'DEBIT', 'account_id', v_credit, 'amount', '50.75'),
      jsonb_build_object('side', 'CREDIT', 'account_id', v_credit, 'amount', '151.00')
    );
    insert into public.import_staging (company_id, raw_date, raw_debit_amount, raw_description, predicted_account_id, counter_account_id)
    values (v_company, '2099-03-05', 41, 'CSV本登録', v_debit, v_credit) returning id into v_stage;
    v_batch := public.adopt_legacy_csv_import(v_company, v_period, gen_random_uuid(), array[v_stage]);

    v_before_create := clock_timestamp();
    execute format('set local role %I', v_role);
    v_entry := (public.create_journal_entry(v_period, '2099-03-01', '新規', 10, v_lines, '補足')->>'id')::uuid;
    -- PostgreSQL 17 では遅延検査に通常ロールの読み取りが必要。ロールを戻す前にイベントを処理する。
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance immediate;
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance deferred;

    select created_at, updated_at into strict v_created, v_token from public.journal_entries where id = v_entry;
    if (v_created between v_before_create and clock_timestamp()) is not true
       or (select array_agg(amount order by line_number) from public.journal_lines where entry_id = v_entry)
          is distinct from array[123.45, 123.45] then
      raise exception '新規後の入力日時または通常ロールでの明細SELECT (%)', v_role;
    end if;

    foreach v_sql in array array[
      format('insert into public.journal_entries (period_id, date, description) values (%L, %L, %L)', v_period, '2099-03-01', '直接追加'),
      format('update public.journal_entries set description = %L where id = %L', '直接更新', v_entry),
      format('delete from public.journal_entries where id = %L', v_entry),
      format('insert into public.journal_lines (entry_id, line_number, side, account_id, amount) values (%L, 99, %L, %L, 5)', v_entry, 'DEBIT', v_debit),
      format('update public.journal_lines set amount = 99 where entry_id = %L', v_entry),
      format('delete from public.journal_lines where entry_id = %L', v_entry),
      format('select public.insert_journal_lines(%L, %L)', v_entry, v_lines),
      format('select public.validate_journal_lines(%L)', v_lines),
      format('select public.lock_period_for_numbering(%L)', v_period),
      format('select public.next_reference_number(%L)', v_period),
      format('select public.check_reference_number(%L, 11, %L)', v_period, v_entry),
      format('insert into public.journal_entry_logs (entry_id, action, before_data) values (%L, %L, %L)', v_entry, 'UPDATE', '{}'),
      format('insert into public.journal_entry_versions (entry_id, version_no, company_id, period_id, op, snapshot) values (%L, 2, %L, %L, %L, %L)',
        v_entry, v_company, v_period, 'UPDATE', '{}')
    ] loop
      begin
        execute v_sql;
        raise exception '拒否されるべき操作が成功しました (% / %)', v_role, v_sql;
      exception when sqlstate '42501' then
        null;
      end;
    end loop;
    reset role;
    perform pg_temp.stage2_version(v_entry, 1, 'CREATE', pg_temp.stage2_snapshot(v_entry));
    if exists (select 1 from public.journal_entry_logs where entry_id = v_entry) then
      raise exception '拒否された操作で旧ログが増えた';
    end if;

    -- 行内編集は版を省略し、元帳編集は保存前の版を渡す。
    execute format('set local role %I', v_role);
    perform public.update_journal_entry(v_entry, '2099-03-02', '行内編集', 11, v_expanded);
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance immediate;
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance deferred;
    select updated_at into strict v_changed from public.journal_entries where id = v_entry;
    begin
      perform public.update_journal_entry(v_entry, '2099-03-03', '古い版', null, v_lines, null, v_token);
      raise exception '古い版の元帳編集が成功した';
    exception when sqlstate 'P0001' then
      if sqlerrm <> 'ENTRY_MODIFIED' then raise; end if;
    end;
    reset role;
    perform pg_temp.stage2_version(v_entry, 2, 'UPDATE', pg_temp.stage2_snapshot(v_entry));
    if (v_changed > v_token) is not true or
       (select array_agg(amount order by line_number) from public.journal_lines where entry_id = v_entry)
         is distinct from array[100.25, 50.75, 151.00] then
      raise exception '行内編集で版が進まない、または複合明細の順序・値が異なる';
    end if;

    execute format('set local role %I', v_role);
    perform public.update_journal_entry(v_entry, '2099-03-03', '元帳編集', null, v_lines, null, v_changed);
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance immediate;
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance deferred;
    reset role;
    perform pg_temp.stage2_version(v_entry, 3, 'UPDATE', pg_temp.stage2_snapshot(v_entry));
    if not exists (select 1 from public.journal_entry_logs where entry_id = v_entry and action = 'UPDATE'
      and before_data->'entry'->>'description' = '行内編集' and jsonb_array_length(before_data->'lines') = 3) then
      raise exception '旧トリガーの訂正ログがない、または変更前の全明細が異なる';
    end if;

    -- 不一致の仕訳を一時的に用意し、アプリロールで遅延検査が実際に拒否することも確かめる。
    begin
      update public.journal_lines set amount = amount + 1 where entry_id = v_entry and side = 'DEBIT';
      execute format('set local role %I', v_role);
      set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance immediate;
      raise exception '通常ロールでの遅延検査が不一致を見逃した';
    exception when sqlstate 'P0001' then
      if sqlerrm <> 'DEBIT_CREDIT_MISMATCH' then raise; end if;
    end;

    execute format('set local role %I', v_role);
    perform public.bulk_update_journal_entries(v_company, array[v_entry], '2099-03-04', '一括変更');
    if (public.import_staging_entries(v_company, v_period, v_batch, array[v_stage], null)->>'registered_entry_count')::integer
       is distinct from 1 then raise exception 'CSV本登録の件数'; end if;
    v_other := (public.create_journal_entry(v_period, '2099-03-06', '一括削除用', null, v_lines)->>'id')::uuid;
    select id into strict v_csv from public.journal_entries where period_id = v_period and description = 'CSV本登録';
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance immediate;
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance deferred;
    reset role;
    v_before_delete := pg_temp.stage2_snapshot(v_entry);
    v_csv_before_delete := pg_temp.stage2_snapshot(v_csv);
    v_other_before_delete := pg_temp.stage2_snapshot(v_other);
    perform pg_temp.stage2_version(v_entry, 4, 'BULK_UPDATE', v_before_delete);
    perform pg_temp.stage2_version(v_csv, 1, 'CSV_IMPORT', v_csv_before_delete);
    perform pg_temp.stage2_version(v_other, 1, 'CREATE', v_other_before_delete);
    if v_before_delete->'entry'->>'date' is distinct from '2099-03-04'
       or v_before_delete->'entry'->>'description' is distinct from '一括変更'
       or v_csv_before_delete->'entry'->>'created_at' is null
       or (select array_agg(amount order by line_number) from public.journal_lines where entry_id = v_csv)
          is distinct from array[41::numeric, 41::numeric] then
      raise exception '一括変更またはCSV本登録の内容が異なる';
    end if;

    execute format('set local role %I', v_role);
    perform public.bulk_delete_journal_entries(v_company, array[v_entry]);
    perform public.bulk_delete_journal_entries(v_company, array[v_other, v_csv]);
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance immediate;
    set constraints public.trg_journal_entries_balance, public.trg_journal_lines_balance deferred;
    reset role;
    perform pg_temp.stage2_version(v_entry, 5, 'DELETE', v_before_delete);
    perform pg_temp.stage2_version(v_csv, 2, 'DELETE', v_csv_before_delete);
    perform pg_temp.stage2_version(v_other, 2, 'DELETE', v_other_before_delete);
    if exists (select 1 from public.journal_entries where id in (v_entry, v_csv, v_other))
       or exists (select 1 from public.journal_lines where entry_id in (v_entry, v_csv, v_other))
       or (select count(*) from public.journal_entry_logs where entry_id in (v_entry, v_csv, v_other) and action = 'DELETE') <> 3
       or exists (select 1 from public.journal_entry_versions where entry_id = v_entry
                  and (snapshot->'entry'->>'created_at')::timestamptz is distinct from v_created) then
      raise exception '削除、旧ログ、または全版の入力日時が異なる';
    end if;

    -- 確定済みの期への書き込みは、公開RPCでも業務上の理由で拒否される。
    v_entry := (public.create_journal_entry(v_period, '2099-04-01', '確定用', null, v_lines)->>'id')::uuid;
    set constraints all immediate;
    perform public.close_fiscal_period(v_period);
    set constraints all deferred;
    execute format('set local role %I', v_role);
    begin
      perform public.bulk_delete_journal_entries(v_company, array[v_entry]);
      raise exception '確定済み仕訳が削除された';
    exception when sqlstate 'P0001' then
      if sqlerrm <> 'PERIOD_CLOSED' then raise; end if;
    end;
    reset role;
    perform pg_temp.stage2_version(v_entry, 1, 'CREATE', pg_temp.stage2_snapshot(v_entry));
  end loop;

  raise exception 'TEST RESULT: ALL PASSED (仕訳の履歴 段階2)';
end;
$test$;
