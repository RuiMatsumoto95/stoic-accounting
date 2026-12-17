---
status: 現行
verified: 2026-12-17 @ 2fe6734 # 基点の作業ツリーで段階2b適用後の試用DB定義と照合
code: [supabase/schema.sql, supabase/manual-migrations/20261110170000_auto_reference_number.sql, supabase/manual-migrations/20261114190000_grant_opening_balance_account_ok.sql, supabase/manual-migrations/20261203150000_journal_entry_versions.sql, supabase/manual-migrations/20261203170000_close_journal_write_paths.sql, supabase/manual-migrations/20261204120000_journal_history_read.sql, supabase/manual-migrations/20261204120000_journal_history_read.test.sql, lib/supabase.ts, lib/company-operations.ts, lib/reports/ledger.ts, lib/reports/subsidiary-ledger.ts, supabase/manual-migrations/20261207170000_csv_import_background.sql, supabase/manual-migrations/20261207170000_csv_import_background_cutover.sql, supabase/manual-migrations/20261214200000_account_display_history.sql]
related: [README.md, tables.md, functions-rpc.md, migrations.md, ADR-0018, ADR-0019]
---

# RLS と権限

[スキーマのダンプ](../../supabase/schema.sql) は段階2bを試用DBへ適用した後（2026-12-17取得）の定義を含む。29表のうち24表でRLS（行レベルセキュリティ）が有効、5表で無効。ポリシーの式による会社・利用者の所属確認はなく、行に対して使える操作はポリシーとテーブル権限で決まる。

アプリの [Supabaseクライアント](../../lib/supabase.ts) は公開用の anon キーで初期化される。会社の選択やアーカイブはアプリの表示・操作対象を切り替える。複合外部キーは書き込む参照同士の所属会社を一致させる。いずれの仕組みも、DBへのアクセス時に利用者と会社の所属を照合する機能は持たない。

## RLSとポリシー

| RLS | 対象表 |
| --- | --- |
| 有効（24表） | `account_display_history`、`accounts`、`companies`、`company_entry_cycles`、`csv_import_background_settings`、`csv_import_batches`、`csv_import_jobs`、`csv_import_result_rows`、`csv_import_upload_chunks`、`csv_import_upload_rows`、`csv_import_uploads`、`fiscal_period_close_logs`、`fiscal_periods`、`import_staging`、`journal_entries`、`journal_entry_logs`、`journal_entry_versions`、`journal_lines`、`mapping_rules`、`period_account_name_events`、`period_account_names`、`period_opening_balance_lines`、`period_opening_balance_logs`、`period_opening_balance_sets` |
| 無効（5表） | `account_aliases`、`journal_template_lines`、`journal_templates`、`system_settings`、`tax_codes` |

仕訳・明細は `anon`／`authenticated` 専用の読み取りポリシーを持つ。期首残高と年度確定の履歴は読み取り・追加、旧仕訳ログは読み取りのポリシーを持つ。主なポリシーは次のとおり。

| 表 | ポリシー |
| --- | --- |
| `account_display_history` | `account_display_history_no_direct_access`。`anon`・`authenticated`・`service_role` の操作を拒否する制限ポリシー。 |
| `accounts` | `allow_all_accounts` |
| `companies` | `allow_all_companies` |
| `fiscal_period_close_logs` | `allow_insert_fiscal_period_close_logs`、`allow_select_fiscal_period_close_logs` |
| `fiscal_periods` | `allow_all_fiscal_periods` |
| `import_staging` | `csv_import_staging_select`、`csv_import_staging_update`。切替後の直接更新可否は表・列の権限も併せて評価される。 |
| `journal_entries` | `allow_select_journal_entries` |
| `journal_entry_logs` | `allow_select_journal_entry_logs` |
| `journal_entry_versions` | なし |
| `journal_lines` | `allow_select_journal_lines` |
| `mapping_rules` | `allow_all_mapping_rules` |
| `period_account_name_events`、`period_account_names` | 各表の `*_no_direct_access`。`anon`・`authenticated`・`service_role` の操作を拒否する制限ポリシー。 |
| `period_opening_balance_lines` | `allow_all_period_opening_balance_lines` |
| `period_opening_balance_logs` | `allow_insert_period_opening_balance_logs`、`allow_select_period_opening_balance_logs` |
| `period_opening_balance_sets` | `allow_all_period_opening_balance_sets` |

## テーブル・ビューの権限

`anon` と `authenticated` には `public` スキーマの `USAGE` があり、次の表レベル権限が共通で付与されている。ここでの区分はダンプに記録された対象オブジェクトの付与内容。

| 付与 | 対象 |
| --- | --- |
| `SELECT`、`INSERT`、`UPDATE`、`DELETE`、`MAINTAIN` | `account_aliases`、`accounts`、`fiscal_periods`、`import_staging`、`journal_template_lines`、`journal_templates`、`mapping_rules`、`system_settings`、`tax_codes` |
| `SELECT`、`INSERT`、`UPDATE`、`MAINTAIN` | `companies` |
| `SELECT`、`INSERT`、`UPDATE`、`DELETE` | `period_opening_balance_lines`、`period_opening_balance_sets` |
| `SELECT` | `journal_entries`、`journal_lines`、`journal_entry_logs` |
| `SELECT`、`INSERT` | `fiscal_period_close_logs`、`period_opening_balance_logs` |
| `SELECT`、`MAINTAIN` | `ledger_view` |

- `accounts.pl_category` と `accounts.bs_category` には、表の `SELECT` に加えて列単位の `SELECT` も記録されている。
- 段階2の適用後、仕訳・明細・履歴2表について `PUBLIC`・`anon`・`authenticated`・`service_role` の `TRUNCATE`・`REFERENCES`・`TRIGGER`・`MAINTAIN` を取り消す。対象外の表とビューのACLは従来どおり。
- `postgres` が今後 `public` に作る表の既定権限には、`anon`／`authenticated`／`service_role` への `REFERENCES`・`TRIGGER`・`TRUNCATE`・`MAINTAIN` が含まれる。新規表では、表そのもののACLとRLSポリシーを確認する。
- `anon`／`authenticated` の既存表・ビューに残る `MAINTAIN` と、新規表に対するその既定付与は、権限を最小化する際の見直し項目。
- 年度確定・期首残高の履歴表は `anon`／`authenticated` に `INSERT` を許す。旧仕訳ログの直接追加は段階2の適用後に拒否する。`journal_entry_logs.changed_by` の既定値は `'user'` で、トリガーは操作者IDを設定しない。

## 関数の実行権限

仕訳保存、採番、会社作成、期首残高、年度確定・解除の公開RPCには、ダンプで `PUBLIC` への `REVOKE ALL` と `anon`／`authenticated` への実行権限の付与がある。`SECURITY INVOKER` の公開RPCから呼ぶ補助関数には呼び出し側の実行権限が必要になる。`opening_balance_account_ok` の [追加付与](migrations.md) がその例。

段階2の適用後、`insert_journal_lines`、`validate_journal_lines`、`lock_period_for_numbering`、`next_reference_number`、`check_reference_number` の `EXECUTE` は `PUBLIC`・`anon`・`authenticated` から取り消す。期首残高のトリガーも呼ぶ `period_assert_open` の権限は維持する。

フェーズBまでの定義には、`anon`／`authenticated` に対する関数の明示的な付与が27本分ある。通常関数25本、版照合トリガー用の `touch_journal_entry_updated_at`、イベントトリガー用の `rls_auto_enable`。`get_pl_data` と `rls_auto_enable` には `PUBLIC` への明示的な `REVOKE` が記録されていない。個別の関数は [DB関数とRPC](functions-rpc.md) を参照。

## 仕訳履歴の段階1と段階2

段階1では、既存表のACLとRLS、既存の内部関数の実行権限は従来どおり。旧アプリからの仕訳表の直接書き込みと旧ログの追加ポリシーは引き続き有効。新履歴表と一括RPCの実効権限は適用時に確認済み。 [適用・検証記録](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)

`journal_entry_versions` はRLS有効・ポリシーなし。`PUBLIC`・`anon`・`authenticated`・`service_role` の表権限はない。新規、訂正、CSV本登録、一括変更、一括削除のRPCは `SECURITY DEFINER` で `search_path` は `pg_catalog, public, pg_temp`。適用先では `postgres` 所有で、ダンプは従来どおり所有者情報を収録しない。一括変更・削除のRPCは `anon` と `authenticated` に実行を許す。版記録用の内部関数にアプリからの実行権限は付与しない。旧ログのトリガーはRPCの実効ロールで動く。表の所有者は定義とデータを変更できる。操作者個人の識別は行わない。

段階2は2026-12-03に試用DBへ適用済み。仕訳・明細の直接書き込みと旧ログの直接追加を閉じ、`BASELINE` を同じトランザクションで追加する。PostgreSQL 17では遅延検査が通常ロールで動くため、仕訳・明細の読み取り権限とポリシーを維持する。既設の外部キー・トリガーを使う通常操作に、外部キーを作る `REFERENCES` とトリガーを作る `TRIGGER` は必要ない。適用後の実効権限は、対象表16行・関数3行とも期待どおりだった。 [ADR-0018](../40-decisions/ADR-0018-journal-entry-versions.md)・[適用手順](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md)

## 仕訳履歴の読み取り（2026-12-04に試用DBへ適用済み）

`postgres` 所有の読み取りRPC2本は `STABLE SECURITY DEFINER` で、`search_path` は `pg_catalog, public, pg_temp`。実行権限は `anon` と `authenticated` に付与し、`PUBLIC` と `service_role` は取り消す。`journal_entry_versions` の直接SELECTの権限は付与しない。RPCは引数で指定された会社の版だけを返す。ログインや利用者の所属確認はなく、一人で架空データを扱う試用を対象とする。 [ADR-0019](../40-decisions/ADR-0019-journal-history-view-and-fixed-id.md)

## CSV本登録の受付（ADR-0021 段階2）

`csv_import_jobs` と `csv_import_background_settings` はRLSを有効にし、`PUBLIC`・`anon`・`authenticated`・`service_role` の直接権限を取り消す。取り消しには既定の `TRUNCATE`・`REFERENCES`・`TRIGGER` も含む。公開RPCの `EXECUTE` は `anon`・`authenticated` に付与する。共用本体は所有者だけが実行し、ワーカーの入口と取得・回収・実行用の関数は専用ロールにも付与する。専用ロールでの実行は接続時の5分の `statement_timeout` を使う。 [RPC一覧](functions-rpc.md#csvの受付と定期実行adr-0021-段階2)

専用ロールがCronの登録・解除を行うときだけ、`cron` スキーマの `USAGE` を付与する。対象関数の `PUBLIC` の実行権限を使えない場合は、その操作に必要な関数の `EXECUTE` も一時付与する。操作後は一時付与を取り消す。 [適用とロールバック](../../supabase/manual-migrations/20261207170000_csv_import_background_apply.md)

初回適用では `import_staging` の既存の列別 `UPDATE` を維持する。新画面への切り替え後、2回目で通常ロールから列別 `UPDATE` と表単位の `UPDATE` を取り消す。受付は切り替え後の環境設定で有効にする。 [切り替え手順](../../supabase/manual-migrations/20261207170000_csv_import_background_apply.md)

## 科目の変更履歴（ADR-0023 段階2a）

`account_display_history` とID採番用シーケンスへの直接権限、内部トリガー関数への実行権限を取り消した。トリガー関数は `SECURITY DEFINER` で、検索パスは `pg_catalog, pg_temp`。試用DBでRLS、制限ポリシー、直接権限の取り消し、トリガーの有効化と専用SQLテストを確認した。 [適用結果](../../supabase/manual-migrations/20261214200000_account_display_history_apply.md#試用dbへの適用結果2026-12-14)

## 期の科目名（ADR-0023 段階2b）

`period_account_name_events` と `period_account_names` はRLSと制限ポリシーを有効にし、通常ロールと `service_role` の直接権限を取り消す。内部トリガー関数には実行権限を付与しない。`get_period_account_names` は `anon`・`authenticated` から呼び出せ、指定の会社・期が一致することを検査する。試用DBへの適用直後の権限確認は全項目 `true`。2026-12-17のダンプでも、2表に付与権限がなく、トリガー関数と `record_journal_entry_version` が `PUBLIC` から取り消され、`get_period_account_names` だけが `anon`・`authenticated` に付与されていることを変更SQLと照合した。 [試用DBの適用結果](../../supabase/manual-migrations/20261214210000_period_account_names_apply.md#試用dbへの適用結果2026-12-14)

## `ledger_view`

`ledger_view` の定義に `security_invoker = true` はない。基表への権限とRLSはビュー所有者側で評価される。ダンプは所有者情報を含まないため、所有者ロール名はこの定義から特定できない。`anon`／`authenticated` に `SELECT` が付与されており、ビューには `company_id` 列や会社・利用者による絞り込み条件がない。元帳で使う期・科目の絞り込みはアプリのクエリで指定する。

`DROP VIEW` の後にビューを作り直すと、元のビューの付与権限は引き継がれない。`ledger_view` を作り直したら、アプリで必要なロールへの `GRANT SELECT` を適用し、対象ロールで読み出せることを確認する。採番の変更では `anon` と `authenticated` へ付け直した。 [採番の変更SQL](../../supabase/manual-migrations/20261110170000_auto_reference_number.sql)

## RLSを自動で有効にする関数

`rls_auto_enable()` は `SECURITY DEFINER` のイベントトリガー用関数。`CREATE TABLE`・`CREATE TABLE AS`・`SELECT INTO` のうち `public` の対象テーブルにRLSを有効化する処理を定義する。ダンプには、この関数を呼ぶ `CREATE EVENT TRIGGER` 文は含まれていない。
