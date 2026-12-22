// 空のSupabaseプロジェクトに1回で適用するSQLを、schema.sql と初期データから組み立てる。
// 使い方: node scripts/build-new-project-sql.mjs  → supabase/.temp/new-project.sql（Gitの追跡対象外）
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'

const root = new URL('../', import.meta.url)
const read = path => readFileSync(new URL(path, root), 'utf8').replace(/\r\n/g, '\n')

function removeLines(text, pattern, expected) {
  let removed = 0
  const kept = text.split('\n').filter(line => {
    if (!pattern.test(line)) return true
    removed++
    return false
  })
  if (removed !== expected) throw new Error(`${pattern}: ${expected}行のはずが${removed}行でした。schema.sql の変更を確認してください。`)
  return kept.join('\n')
}

let schema = read('supabase/schema.sql')
// public は新規プロジェクトに最初からある。
schema = removeLines(schema, /^CREATE SCHEMA public;$/, 1)
schema = removeLines(schema, /^COMMENT ON SCHEMA public IS /, 1)
// supabase_admin の既定権限は postgres では変更できない。
schema = removeLines(schema, /^ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin /, 12)

const before = String.raw`\encoding UTF8
\set ON_ERROR_STOP on

do $guard$
begin
  if exists (select from pg_catalog.pg_class where relnamespace = 'public'::regnamespace)
     or exists (select from pg_catalog.pg_proc where pronamespace = 'public'::regnamespace) then
    raise exception 'public schema is not empty; nothing was changed';
  end if;
end;
$guard$;

-- 初期の既定権限が残ると、作成する表・関数に schema.sql より多い権限が付く。
alter default privileges for role postgres in schema public revoke all on tables from anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke all on functions from anon, authenticated, service_role;

-- ロールは schema.sql に含まれない。設定は 20261207170000_csv_import_background.sql と同じ。
create role csv_import_worker login noinherit;
alter role csv_import_worker set statement_timeout = '5min';
grant csv_import_worker to postgres with set true, inherit false;
`

const after = String.raw`
-- schema.sql は中間行の直接更新を閉じた後の定義。受付は無効で始める。
insert into public.csv_import_background_settings (direct_staging_updates_revoked) values (true);

select
  (select count(*) from pg_catalog.pg_tables where schemaname = 'public') as tables,
  (select count(*) from pg_catalog.pg_proc where pronamespace = 'public'::regnamespace) as functions,
  (select count(*) from public.tax_codes) as tax_codes,
  (select count(*) from public.companies) as companies;
`

mkdirSync(new URL('supabase/.temp/', root), { recursive: true })
writeFileSync(new URL('supabase/.temp/new-project.sql', root), [before, schema, read('supabase/seed/tax_codes.sql'), after].join('\n'))
console.log('OK: supabase/.temp/new-project.sql')
