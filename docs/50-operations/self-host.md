---
status: 現行
verified: 2026-12-22 @ eb9d721 # 空のSupabaseへの定義の適用結果を反映
code: [README.md, .env.example, package.json, lib/supabase.ts, lib/yayoi-tax.ts, lib/tax-codes.ts, scripts/build-new-project-sql.mjs, supabase/seed/tax_codes.sql, app/layout.tsx, app/settings/page.tsx, supabase/schema.sql]
related: [README.md, new-environment.md, backup-restore.md, ../10-architecture/security.md, ../20-database/migrations.md, ../60-testing/README.md]
---

# 自己ホストの前提と確認範囲

空のSupabaseプロジェクトから画面を開くまでの手順は [新しいSupabaseに運用環境を作る](new-environment.md) にあります。2026-12-22に、架空データでの保存・帳票を含む一連の操作まで確認しました。 [確認記録](../60-testing/manual-verification.md#運用環境での架空データの確認2026-12-22)先にコードやテストを確認する場合は、DB接続なしで実行できる手順を使えます。 [VitestとCI](../60-testing/vitest-and-ci.md)

## 試用DBを用意済みの場合

現行の定義と税区分マスタを用意した、架空データでの試用専用のSupabase環境が前提です。アプリを手元で起動しても、この接続先にデータを保存します。現在の利用範囲は [リポジトリのREADME](../../README.md) を参照してください。

1. リポジトリのルートで `npm ci` を実行します。
2. `.env.example` を `.env.local` としてコピーし、試用環境の `NEXT_PUBLIC_SUPABASE_URL` と `NEXT_PUBLIC_SUPABASE_ANON_KEY` を設定します。`.env.local` はGitの追跡対象外です。 [ブラウザーとサーバーの接続](../10-architecture/security.md#ブラウザーとサーバーの接続)
3. `npm run dev`（`next dev --webpack`）を実行し、ターミナルに表示された手元のURLで `/journals` を開きます。架空データで、会社の作成、当期の選択、仕訳保存、元帳やPDFでの確認を行います。CSVと税区分を使う場合は、税区分の候補、CSV本登録、税区分別の集計も確認します。 [ブラウザーでの確認](../60-testing/manual-verification.md)

`.env.local` などにURLとanonキーの設定がない場合はDBへ接続できません。Webpackの指定は、開発環境でTurbopackが `next/font/google` を解決できなかった際に導入した回避策です。現行のアプリにはこのインポートがなく、開発サーバーをTurbopackで起動した場合の動作は未確認です。

## 空の環境から再現するときに残っていること

| 項目 | 残っている確認・整備 |
| --- | --- |
| 税区分マスタ | 完了。共通の50件を `supabase/seed/tax_codes.sql` に収録し、2026-12-22に新規プロジェクトへ投入しました。 |
| スキーマの適用 | 完了。`scripts/build-new-project-sql.mjs` で `schema.sql` から適用用のSQLを組み立て、2026-12-22に新規プロジェクトへ適用しました。 [適用手順](new-environment.md#段階3定義と税区分マスタを入れる) |
| Supabaseでの再確認 | 定義・RLS・権限は2026-12-22に `schema.sql` との一致を確認しました。アプリからの会社作成・保存・帳票も同日に確認しました。ローカルのPostgreSQLへの復元も確認しました。新規Supabaseへの復元が残っています。 [復元の確認範囲](backup-restore.md#確認できた範囲) [照合結果](new-environment.md#段階4定義と権限を照合する) |

旧検証記録では、隔離したPostgreSQLとAPI層を使い、会社作成・仕訳保存・主要帳票まで確認しました。新規Supabaseでは、会社の作成以降の操作が未確認です。 [RLSと権限](../20-database/security-rls.md)・[手動マイグレーション](../20-database/migrations.md)
