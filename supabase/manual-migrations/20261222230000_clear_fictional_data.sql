-- 運用環境の架空の会社「試験5（架空）」を消し、税区分と設定だけの状態に戻す（構築手順の段階8）。
-- 1回限り。元に戻せない。手順は 20261222230000_clear_fictional_data_apply.md。
-- 会社のIDと全表の件数が、2026-12-22に復元試験で照合した値と違えば、何も変更せずに止まる。
-- 会社が1社でも増えたDB、仕訳が1件でも増えたDB、ほかの環境では動かない。条件を緩めて使わない。
--
-- DELETE ではなく TRUNCATE を使う理由：確定済みの期の保護と、削除を履歴へ残すトリガーがあり、
-- 行ごとに消すと、保護の解除と、消した後に残る履歴の後始末が必要になる。
-- CASCADE は付けない。一覧にない表から参照されていれば、エラーで止まる。

do $clear$
declare
  -- 表の名前と、消す前の件数。
  v_before constant jsonb := '{
    "account_aliases": 320, "account_display_history": 147, "accounts": 143, "companies": 1,
    "company_entry_cycles": 0, "csv_import_background_settings": 1, "csv_import_batches": 0,
    "csv_import_jobs": 0, "csv_import_result_rows": 0, "csv_import_upload_chunks": 0,
    "csv_import_upload_rows": 0, "csv_import_uploads": 0, "fiscal_period_close_logs": 1,
    "fiscal_periods": 2, "import_staging": 0, "journal_entries": 2, "journal_entry_logs": 2,
    "journal_entry_versions": 5, "journal_lines": 5, "journal_template_lines": 0,
    "journal_templates": 0, "mapping_rules": 0, "period_account_name_events": 1,
    "period_account_names": 143, "period_opening_balance_lines": 2, "period_opening_balance_logs": 1,
    "period_opening_balance_sets": 1, "system_settings": 0, "tax_codes": 50
  }';
  -- 残す表。
  v_keep constant text[] := array['csv_import_background_settings', 'system_settings', 'tax_codes'];
  v_tables text[];
  v_table text;
  v_count bigint;
  v_expected bigint;
begin
  perform set_config('lock_timeout', '5s', true);

  select array_agg(tablename::text order by tablename) into v_tables
    from pg_catalog.pg_tables where schemaname = 'public';
  if v_tables is distinct from (select array_agg(k order by k collate "C") from jsonb_object_keys(v_before) k) then
    raise exception 'CLEAR_REFUSED: 表の一覧が想定と違います。何も変更していません。';
  end if;

  -- 件数を確かめてから消すまでの間に、書き込みが入らないようにする。
  foreach v_table in array v_tables loop
    execute format('lock table public.%I in access exclusive mode', v_table);
  end loop;

  if not exists (
    select from public.companies
     where id = '180daafe-2b70-4c0a-95c1-384396de10ab' and name = '試験5（架空）'
  ) then
    raise exception 'CLEAR_REFUSED: 架空の会社がありません。何も変更していません。';
  end if;

  foreach v_table in array v_tables loop
    execute format('select count(*) from public.%I', v_table) into v_count;
    v_expected := (v_before ->> v_table)::bigint;
    if v_count <> v_expected then
      raise exception 'CLEAR_REFUSED: % が %件です（想定は%件）。何も変更していません。', v_table, v_count, v_expected;
    end if;
  end loop;

  truncate table
    public.account_aliases,
    public.account_display_history,
    public.accounts,
    public.companies,
    public.company_entry_cycles,
    public.csv_import_batches,
    public.csv_import_jobs,
    public.csv_import_result_rows,
    public.csv_import_upload_chunks,
    public.csv_import_upload_rows,
    public.csv_import_uploads,
    public.fiscal_period_close_logs,
    public.fiscal_periods,
    public.import_staging,
    public.journal_entries,
    public.journal_entry_logs,
    public.journal_entry_versions,
    public.journal_lines,
    public.journal_template_lines,
    public.journal_templates,
    public.mapping_rules,
    public.period_account_name_events,
    public.period_account_names,
    public.period_opening_balance_lines,
    public.period_opening_balance_logs,
    public.period_opening_balance_sets
    restart identity;

  foreach v_table in array v_tables loop
    execute format('select count(*) from public.%I', v_table) into v_count;
    v_expected := case when v_table = any (v_keep) then (v_before ->> v_table)::bigint else 0 end;
    if v_count <> v_expected then
      raise exception 'CLEAR_FAILED: 消した後の % が %件です（想定は%件）。すべて取り消しました。', v_table, v_count, v_expected;
    end if;
  end loop;
end;
$clear$;
