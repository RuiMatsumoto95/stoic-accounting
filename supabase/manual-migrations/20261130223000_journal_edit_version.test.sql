-- 変更SQLの適用後、ファイル全体を1回で実行する。
-- 期待する結果は TEST RESULT: ALL PASSED。最後の意図的な例外で架空データを取り消す。
do $test$
declare
  v_company uuid;
  v_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_entry uuid;
  v_legacy uuid;
  v_lines jsonb;
  v_original_version timestamptz;
  v_version timestamptz;
  v_next_version timestamptz;
  v_snapshot jsonb;
  v_proc regprocedure;
  v_role text;
begin
  select (create_company('版照合テスト ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT', '2099-01-01', '2099-12-31')->>'company_id')::uuid
    into v_company;
  select id into strict v_period from fiscal_periods where company_id = v_company;
  select id into strict v_debit from accounts where company_id = v_company and code = '100';
  select id into strict v_credit from accounts where company_id = v_company and code = '101';
  v_lines := jsonb_build_array(
    jsonb_build_object('side', 'DEBIT', 'account_id', v_debit, 'amount', '123.45'),
    jsonb_build_object('side', 'CREDIT', 'account_id', v_credit, 'amount', '123.45')
  );
  v_entry := (create_journal_entry(v_period, '2099-04-01', '変更前', null, v_lines, '補足')->>'id')::uuid;
  select updated_at into strict v_original_version from journal_entries where id = v_entry;

  perform update_journal_entry(v_entry, '2099-04-02', '版一致', null, v_lines, null, v_original_version);
  select updated_at into strict v_version from journal_entries where id = v_entry and description = '版一致';
  if v_version is null or v_version <= v_original_version then
    raise exception '版一致での保存後に版が進んでいない';
  end if;
  select before_data into strict v_snapshot from journal_entry_logs where entry_id = v_entry and action = 'UPDATE';
  if v_snapshot->'entry'->>'description' is distinct from '変更前'
      or jsonb_array_length(v_snapshot->'lines') is distinct from 2
      or (v_snapshot->'entry'->>'updated_at')::timestamptz is distinct from v_original_version then
    raise exception '変更前のヘッダーと明細の履歴を確認できない';
  end if;

  begin
    perform update_journal_entry(v_entry, '2099-04-03', '古い版', null, v_lines, null, v_original_version);
    raise exception '古い版が保存された';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'ENTRY_MODIFIED' then raise; end if;
  end;

  -- 日記帳の一括変更と同じく、版を指定せず日付と摘要だけをUPDATEする。
  update journal_entries set date = '2099-04-03', description = '一括変更'
   where id = v_entry and company_id = v_company
   returning updated_at into strict v_next_version;
  if v_next_version is null or v_next_version <= v_version then raise exception '一括変更で版が進まない'; end if;
  begin
    perform update_journal_entry(v_entry, '2099-04-02', '一括変更の上書き', null, v_lines, null, v_version);
    raise exception '一括変更前の版が保存された';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'ENTRY_MODIFIED' then raise; end if;
  end;
  if not exists (select 1 from journal_entries where id = v_entry and updated_at = v_next_version
                   and date = '2099-04-03' and description = '一括変更') then
    raise exception '競合した保存で先行変更が失われた';
  end if;

  perform update_journal_entry(v_entry, '2099-04-03', 'NULL指定', null, v_lines, null, null);
  -- 版を省略するSQLの呼び出し。HTTP経由の確認は適用手順に従い別途行う。
  perform update_journal_entry(v_entry, '2099-04-03', '版省略', null, v_lines, null);
  perform update_journal_entry(v_entry, '2099-04-03', '補足と版を省略', null, v_lines);
  if not exists (select 1 from journal_entries where id = v_entry and description = '補足と版を省略' and supplement = '補足') then
    raise exception '省略時の既存動作が保たれていない';
  end if;

  -- NULLの旧データを再現する。明細の挿入トリガーが版を更新するため、先にヘッダーを作る。
  insert into journal_entries (company_id, period_id, date, description, updated_at)
  values (v_company, v_period, '2099-05-01', '旧データ', null) returning id into v_legacy;
  begin
    perform update_journal_entry(v_legacy, '2099-05-01', '非NULL版で更新', null, v_lines, null, v_next_version);
    raise exception 'NULLの版に非NULLの版が一致した';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'ENTRY_MODIFIED' then raise; end if;
  end;
  perform update_journal_entry(v_legacy, '2099-05-01', '旧データ更新', null, v_lines, null, null);
  if not exists (select 1 from journal_entries where id = v_legacy and updated_at is not null) then
    raise exception 'NULLの版が更新後もNULLになっている';
  end if;

  if to_regprocedure('public.update_journal_entry(uuid,date,text,integer,jsonb,text)') is not null then
    raise exception '旧RPCが残っている';
  end if;
  foreach v_proc in array array[
    'public.update_journal_entry(uuid,date,text,integer,jsonb,text,timestamptz)'::regprocedure,
    'public.touch_journal_entry_updated_at()'::regprocedure
  ] loop
    if not has_function_privilege('anon', v_proc, 'EXECUTE')
       or not has_function_privilege('authenticated', v_proc, 'EXECUTE')
       or exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                  where p.oid = v_proc and a.grantee = 0 and a.privilege_type = 'EXECUTE') then
      raise exception 'EXECUTE 権限が想定と異なる: %', v_proc;
    end if;
  end loop;
  foreach v_role in array array['anon', 'authenticated'] loop
    execute format('set local role %I', v_role);
    perform update_journal_entry(v_entry, '2099-04-03', 'アプリロールの保存', null, v_lines, null);
    execute 'reset role';
  end loop;

  begin
    perform update_journal_entry(v_entry, '2100-01-01', '会計期外', null, v_lines, null);
    raise exception '会計期外の日付で保存された';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'OUT_OF_PERIOD' then raise; end if;
  end;
  set constraints all immediate;
  perform close_fiscal_period(v_period);
  begin
    update journal_entries set description = '確定後の一括変更' where id = v_entry;
    raise exception '確定済みの期で一括変更できた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'PERIOD_CLOSED' then raise; end if;
  end;
  begin
    perform update_journal_entry(v_entry, '2099-04-03', '確定後の保存', null, v_lines, null);
    raise exception '確定済みの期でRPC保存できた';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'PERIOD_CLOSED' then raise; end if;
  end;

  raise exception 'TEST RESULT: ALL PASSED (仕訳の版照合・後方互換・権限・既存制約)';
end;
$test$;
