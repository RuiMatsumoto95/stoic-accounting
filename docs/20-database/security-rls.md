---
status: 現行
verified: 2026-12-03 @ 76c9a92 # 版照合と段階1を作業ツリーの定義と照合
code: [supabase/schema.sql, supabase/manual-migrations/20261110170000_auto_reference_number.sql, supabase/manual-migrations/20261114190000_grant_opening_balance_account_ok.sql, supabase/manual-migrations/20261203150000_journal_entry_versions.sql, lib/supabase.ts, lib/company-operations.ts, lib/reports/ledger.ts, lib/reports/subsidiary-ledger.ts]
related: [README.md, tables.md, functions-rpc.md, migrations.md, ADR-0018]
---

# RLS と権限

[スキーマのダンプ](../../supabase/schema.sql) では18表のうち13表で RLS（行レベルセキュリティ）が有効、5表で無効。ポリシーは15件。ポリシーの式には会社や利用者による絞り込みがなく、行に対して使える操作は下記のポリシーとテーブル権限で決まる。

アプリの [Supabaseクライアント](../../lib/supabase.ts) は公開用の anon キーで初期化される。会社の選択やアーカイブはアプリの表示・操作対象を切り替える。複合外部キーは書き込む参照同士の所属会社を一致させる。いずれの仕組みも、DBへのアクセス時に利用者と会社の所属を照合する機能は持たない。

## RLSとポリシー

| RLS | 対象表 |
| --- | --- |
| 有効（13表） | `accounts`、`companies`、`fiscal_period_close_logs`、`fiscal_periods`、`import_staging`、`journal_entries`、`journal_entry_logs`、`journal_entry_versions`、`journal_lines`、`mapping_rules`、`period_opening_balance_lines`、`period_opening_balance_logs`、`period_opening_balance_sets` |
| 無効（5表） | `account_aliases`、`journal_template_lines`、`journal_templates`、`system_settings`、`tax_codes` |

全15件で `TO` を省略しており、適用先は `PUBLIC`。通常の9件は `FOR ALL`（既定値）で `USING (true) WITH CHECK (true)`。履歴表3つは `SELECT` の `USING (true)` と `INSERT` の `WITH CHECK (true)` を1件ずつ持つ。

| 表 | ポリシー |
| --- | --- |
| `accounts` | `allow_all_accounts` |
| `companies` | `allow_all_companies` |
| `fiscal_period_close_logs` | `allow_insert_fiscal_period_close_logs`、`allow_select_fiscal_period_close_logs` |
| `fiscal_periods` | `allow_all_fiscal_periods` |
| `import_staging` | `allow_all_import_staging` |
| `journal_entries` | `allow_all_journal_entries` |
| `journal_entry_logs` | `allow_insert_journal_entry_logs`、`allow_select_journal_entry_logs` |
| `journal_entry_versions` | なし |
| `journal_lines` | `allow_all_journal_lines` |
| `mapping_rules` | `allow_all_mapping_rules` |
| `period_opening_balance_lines` | `allow_all_period_opening_balance_lines` |
| `period_opening_balance_logs` | `allow_insert_period_opening_balance_logs`、`allow_select_period_opening_balance_logs` |
| `period_opening_balance_sets` | `allow_all_period_opening_balance_sets` |

## テーブル・ビューの権限

`anon` と `authenticated` には `public` スキーマの `USAGE` があり、次の表レベル権限が共通で付与されている。ここでの区分はダンプに記録された対象オブジェクトの付与内容。

| 付与 | 対象 |
| --- | --- |
| `SELECT`、`INSERT`、`UPDATE`、`DELETE`、`MAINTAIN` | `account_aliases`、`accounts`、`fiscal_periods`、`import_staging`、`journal_entries`、`journal_lines`、`journal_template_lines`、`journal_templates`、`mapping_rules`、`system_settings`、`tax_codes` |
| `SELECT`、`INSERT`、`UPDATE`、`MAINTAIN` | `companies` |
| `SELECT`、`INSERT`、`UPDATE`、`DELETE` | `period_opening_balance_lines`、`period_opening_balance_sets` |
| `SELECT`、`INSERT`、`MAINTAIN` | `journal_entry_logs` |
| `SELECT`、`INSERT` | `fiscal_period_close_logs`、`period_opening_balance_logs` |
| `SELECT`、`MAINTAIN` | `ledger_view` |

- `accounts.pl_category` と `accounts.bs_category` には、表の `SELECT` に加えて列単位の `SELECT` も記録されている。
- ダンプの表とビューのACLには、`anon`／`authenticated` に対する `TRUNCATE`・`REFERENCES`・`TRIGGER` の付与がない。`service_role` には段階1より前の17表とビューに対する `REFERENCES`・`TRIGGER`・`TRUNCATE`・`MAINTAIN` が明示される。新履歴表には付与されない。
- `postgres` が今後 `public` に作る表の既定権限には、`anon`／`authenticated`／`service_role` への `REFERENCES`・`TRIGGER`・`TRUNCATE`・`MAINTAIN` が含まれる。新規表では、表そのもののACLとRLSポリシーを確認する。
- `anon`／`authenticated` の既存表・ビューに残る `MAINTAIN` と、新規表に対するその既定付与は、権限を最小化する際の見直し項目。
- 履歴3表は `anon`／`authenticated` に `INSERT` を許す。履歴の追加自体から操作の真正性を保証することはできない。`journal_entry_logs.changed_by` の既定値は `'user'` で、トリガーは操作者IDを設定しない。

## 関数の実行権限

仕訳保存、採番、会社作成、期首残高、年度確定・解除の公開RPCには、ダンプで `PUBLIC` への `REVOKE ALL` と `anon`／`authenticated` への実行権限の付与がある。`SECURITY INVOKER` の公開RPCから呼ぶ補助関数には呼び出し側の実行権限が必要になる。`opening_balance_account_ok` の [追加付与](migrations.md) がその例。

`insert_journal_lines` と `validate_journal_lines` は仕訳保存の補助関数で、`public` スキーマにあり `anon`／`authenticated` に `EXECUTE` が付与されている。PostgREST が `public` を公開している構成では、保存RPCの外からも呼び出せる。公開範囲の見直しは未対応。

ダンプには `anon`／`authenticated` に対する関数の明示的な付与が30本分ある。通常関数28本、版照合トリガー用の `touch_journal_entry_updated_at`、イベントトリガー用の `rls_auto_enable`。`get_pl_data` と `rls_auto_enable` には `PUBLIC` への明示的な `REVOKE` が記録されていない。個別の関数は [DB関数とRPC](functions-rpc.md) を参照。

## 仕訳履歴の段階1と段階2

段階1では、既存表のACLとRLS、既存の内部関数の実行権限は従来どおり。旧アプリからの仕訳表の直接書き込みと旧ログの追加ポリシーは引き続き有効。新履歴表と一括RPCの実効権限は適用時に確認済み。 [適用・検証記録](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)

`journal_entry_versions` はRLS有効・ポリシーなし。`PUBLIC`・`anon`・`authenticated`・`service_role` の表権限はない。新規、訂正、CSV本登録、一括変更、一括削除のRPCは `SECURITY DEFINER` で `search_path` は `pg_catalog, public, pg_temp`。適用先では `postgres` 所有で、ダンプは従来どおり所有者情報を収録しない。一括変更・削除のRPCは `anon` と `authenticated` に実行を許す。版記録用の内部関数にアプリからの実行権限は付与しない。旧ログのトリガーはRPCの実効ロールで動く。表の所有者は定義とデータを変更できる。操作者個人の識別は行わない。

段階2では、通常ロールの仕訳表・明細表への直接書き込みと明細用RPCの実行を閉じ、旧ログの直接INSERT権限とポリシーを取り消す。対象表の `service_role` の `TRUNCATE`・`REFERENCES`・`TRIGGER` と通常ロールの `MAINTAIN` を見直す。仕訳表・明細表の `TRUNCATE` も閉じる。 [ADR-0018](../40-decisions/ADR-0018-journal-entry-versions.md)

## `ledger_view`

`ledger_view` の定義に `security_invoker = true` はない。基表への権限とRLSはビュー所有者側で評価される。ダンプは所有者情報を含まないため、所有者ロール名はこの定義から特定できない。`anon`／`authenticated` に `SELECT` が付与されており、ビューには `company_id` 列や会社・利用者による絞り込み条件がない。元帳で使う期・科目の絞り込みはアプリのクエリで指定する。

`DROP VIEW` の後にビューを作り直すと、元のビューの付与権限は引き継がれない。`ledger_view` を作り直したら、アプリで必要なロールへの `GRANT SELECT` を適用し、対象ロールで読み出せることを確認する。採番の変更では `anon` と `authenticated` へ付け直した。 [採番の変更SQL](../../supabase/manual-migrations/20261110170000_auto_reference_number.sql)

## RLSを自動で有効にする関数

`rls_auto_enable()` は `SECURITY DEFINER` のイベントトリガー用関数。`CREATE TABLE`・`CREATE TABLE AS`・`SELECT INTO` のうち `public` の対象テーブルにRLSを有効化する処理を定義する。ダンプには、この関数を呼ぶ `CREATE EVENT TRIGGER` 文は含まれていない。
