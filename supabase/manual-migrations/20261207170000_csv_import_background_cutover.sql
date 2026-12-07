-- ADR-0021 段階2、2回目。新画面の編集RPCを確認した後に実行する。
-- 新画面では初回適用で追加した編集RPCが金額を変換前に検査する。
-- 受付を有効にする操作はこの変更SQLには含めない。
begin;

lock table public.csv_import_background_settings in exclusive mode;

do $cutover$
begin
  if public.read_csv_import_background_enabled() then
    raise exception 'Disable CSV import background registration before closing direct updates';
  end if;
  if not pg_try_advisory_xact_lock(hashtext('stoic.csv_import_worker'), 0) then
    raise exception 'Wait for the CSV import worker before closing direct updates';
  end if;
  if exists (select from public.csv_import_jobs where status in ('QUEUED', 'RUNNING')) then
    raise exception 'Resolve active CSV import jobs before closing direct updates';
  end if;
end;
$cutover$;

-- 旧画面の直接更新を確定させてから権限を閉じ、互換期間中に確認された未確定データの版を進める。
lock table public.csv_import_batches in share row exclusive mode;
lock table public.import_staging in share row exclusive mode;

revoke update on public.import_staging from public, anon, authenticated;
revoke update (raw_debit_amount, raw_credit_amount, predicted_account_id, counter_account_id,
  debit_sub_account_id, credit_sub_account_id, debit_tax_code_id, credit_tax_code_id)
  on public.import_staging from public, anon, authenticated;

update public.csv_import_batches set staging_revision = staging_revision + 1 where committed_at is null
  and exists (select from public.csv_import_background_settings where singleton and not direct_staging_updates_revoked);
update public.csv_import_background_settings set direct_staging_updates_revoked = true where singleton;

commit;
