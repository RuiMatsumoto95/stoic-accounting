---
status: 現行
verified: 2026-12-17 @ 2fe6734 # 基点の作業ツリーで段階2b適用後の試用DB定義と照合
code: [supabase/schema.sql, supabase/manual-migrations/20261129120000_import_staging_compound.sql, supabase/manual-migrations/20261203150000_journal_entry_versions.sql, supabase/manual-migrations/20261204120000_journal_history_read.sql, supabase/manual-migrations/20261205120000_csv_import_trace.sql, lib/reports/ledger.ts, lib/reports/subsidiary-ledger.ts, supabase/manual-migrations/20261206222500_csv_import_chunked_upload.sql, supabase/manual-migrations/20261207170000_csv_import_background.sql, supabase/manual-migrations/20261207170000_csv_import_background_cutover.sql, supabase/manual-migrations/20261214200000_account_display_history.sql]
related: [README.md, triggers-constraints.md, security-rls.md, ADR-0016, ADR-0018, ADR-0019]
---

# テーブルとビュー

`public` には29表と `ledger_view` がある。列・キーの定義は [スキーマ](../../supabase/schema.sql) に基づく。CHECK の許容値やトリガーの検査は [トリガーと制約](triggers-constraints.md) を参照。

列の「可」は `NULL` を許すことを表す。既定値の「—」は明示の既定値がない列。外部キーの削除時動作は、個別に記載したもの以外は `NO ACTION`。

## 会社・会計期間

### `companies`

法人・個人の会社マスタ。会社名は全体で一意。繰越先は同じ会社の純資産の親科目を参照する。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `name` | `text` | 不可 | — |
| `kind` | `text` | 不可 | — |
| `tax_method` | `text` | 不可 | `'EXEMPT'::text` |
| `carry_forward_account_id` | `uuid` | 可 | — |
| `created_at` | `timestamp with time zone` | 不可 | `now()` |
| `is_archived` | `boolean` | 不可 | `false` |

- 主キー `(id)`
- 一意制約 `(id, kind)`
- 一意制約 `(name)`
- 外部キー `(carry_forward_account_id, id)` → `accounts(id, company_id)`

### `fiscal_periods`

開始日と終了日は両端を含む。`closed_at` が `NULL` なら未確定。`is_current` は会社ごとに真が最大1件。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `name` | `text` | 不可 | — |
| `start_date` | `date` | 不可 | — |
| `end_date` | `date` | 不可 | — |
| `is_current` | `boolean` | 不可 | `false` |
| `company_id` | `uuid` | 不可 | — |
| `closed_at` | `timestamp with time zone` | 可 | — |

- 主キー `(id)`
- 一意制約 `(id, company_id)`
- 外部キー `(company_id)` → `companies(id)`
- 部分一意インデックス `idx_fiscal_periods_single_current` `(company_id) WHERE (is_current = true)`

### `fiscal_period_close_logs`

確定と解除の履歴。`company_id` は会社を参照し、`period_id` は操作時点の期IDを保持する。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `company_id` | `uuid` | 不可 | — |
| `period_id` | `uuid` | 不可 | — |
| `action` | `text` | 不可 | — |
| `memo` | `text` | 可 | — |
| `changed_at` | `timestamp with time zone` | 不可 | `now()` |

- 主キー `(id)`
- 外部キー `(company_id)` → `companies(id)`
- インデックス `fiscal_period_close_logs_period_idx` `(period_id, changed_at)`

## 科目・税区分

### `accounts`

勘定科目と補助科目。`parent_id` がある補助科目は、同じ会社の親から `type`・`bs_category`・`pl_category` を引き継ぐ。`default_tax_code` は税区分グループの文字列。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `code` | `text` | 不可 | — |
| `name` | `text` | 不可 | — |
| `type` | `text` | 不可 | — |
| `parent_id` | `uuid` | 可 | — |
| `default_tax_code` | `text` | 可 | — |
| `pl_category` | `text` | 可 | — |
| `bs_category` | `text` | 可 | — |
| `company_id` | `uuid` | 不可 | — |
| `company_kind` | `text` | 不可 | — |

- 主キー `(id)`
- 一意制約 `(company_id, code)`
- 一意制約 `(id, company_id)`
- 外部キー `(company_id)` → `companies(id)`
- 外部キー `(company_id, company_kind)` → `companies(id, kind)`
- 外部キー `(parent_id, company_id)` → `accounts(id, company_id)`

### `account_display_history`

科目の表示属性の追記専用履歴。`event_id` が主キーで、会社ID・科目ID、`operation`、`recorded_at`、旧値・新値の `name`、`code`、`parent_id` を保存する。`CREATE` は新値、`UPDATE` は旧値と新値、`DELETE` は旧値を保存する。移行時点の値は `BASELINE` とし、会社・科目につき1件まで。削除済みの科目の記録を保持するため、現行マスターへの外部キーは持たない。

2026年12月14日に段階2aを試用DBへ適用し、既存1,941科目の基点を照合した。適用前の値は不明。 [科目履歴（ADR-0023）](../40-decisions/ADR-0023-historical-account-names.md)・[適用結果](../../supabase/manual-migrations/20261214200000_account_display_history_apply.md#試用dbへの適用結果2026-12-14)

### `period_account_name_events` と `period_account_names`

段階2bで追加した。イベントのキーは会社ID・期ID・版番号。`CLOSE` で同じ版に科目ID・名称・コード・親科目ID・区分を保存し、親の表示も同じ版から解決する。解除時は `REOPEN` を追記し、過去の明細を保持する。適用時点の確定済み4期は `BASELINE` として初期化した。仕訳版の新規記録は科目・親科目の名称とコード、親科目IDを明細JSONに持つ。既存の仕訳版JSONは保持する。試用DBへの変更は2026-12-14に適用済みで、2026-12-17に取得した定義ダンプを `schema.sql` に収録した。 [段階2bの変更SQLと適用結果](migrations.md#変更sqlの順序と本番適用履歴)

### `account_aliases`

科目検索用の別名。同一科目の正規化済み別名は一意。所属会社は参照先の科目から決まる。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `account_id` | `uuid` | 不可 | — |
| `alias` | `text` | 不可 | — |
| `normalized_alias` | `text` | 不可 | — |
| `alias_type` | `text` | 不可 | `'OTHER'::text` |
| `sort_order` | `integer` | 不可 | `0` |
| `created_at` | `timestamp with time zone` | 不可 | `now()` |

- 主キー `(id)`
- 一意制約 `(account_id, normalized_alias)`
- 外部キー `(account_id)` → `accounts(id)`、削除時 `CASCADE`
- インデックス `idx_account_aliases_account_id` `(account_id)`
- インデックス `idx_account_aliases_normalized` `(normalized_alias)`

### `tax_codes`

税区分マスタ。CSV取り込みの中間表がIDを参照する。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `text` | 不可 | — |
| `name` | `text` | 不可 | — |
| `short_name` | `text` | 可 | — |
| `search_key` | `text` | 可 | — |
| `tax_type` | `text` | 不可 | — |
| `rate` | `numeric(6,4)` | 可 | — |
| `applies_to` | `text[]` | 不可 | `'{ALL}'::text[]` |
| `is_current` | `boolean` | 不可 | `true` |
| `sort_order` | `integer` | 不可 | `0` |

- 主キー `(id)`

## 仕訳・訂正削除履歴

### `journal_entries`

仕訳ヘッダー。伝票番号の一意性は同じ期の非NULLの番号に適用する。補足は仕訳単位。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `period_id` | `uuid` | 不可 | — |
| `date` | `date` | 不可 | — |
| `description` | `text` | 不可 | — |
| `reference_number` | `integer` | 可 | — |
| `is_opening_balance` | `boolean` | 可 | `false` |
| `created_at` | `timestamp with time zone` | 可 | `now()` |
| `updated_at` | `timestamp with time zone` | 可 | `now()` |
| `supplement` | `text` | 可 | — |
| `company_id` | `uuid` | 不可 | — |

`created_at` の列既定値は `now()`。実際の挿入値は `BEFORE INSERT` トリガーが `clock_timestamp()` に設定し、`BEFORE UPDATE` で値の変更を拒否する。既存のNULLは維持する。`updated_at` は仕訳の版照合に使い、更新時に別のトリガーが進める。 [仕訳のトリガー](triggers-constraints.md#仕訳の整合性と訂正削除履歴)

- 主キー `(id)`
- 一意制約 `(id, company_id)`
- 外部キー `(period_id, company_id)` → `fiscal_periods(id, company_id)`
- インデックス `idx_journal_entries_date` `(date)`
- インデックス `idx_journal_entries_period_company` `(period_id, company_id)`
- 部分一意インデックス `uq_journal_entries_period_reference_number` `(period_id, reference_number) WHERE (reference_number IS NOT NULL)`

### `journal_lines`

仕訳明細。所属会社は仕訳・科目と一致する。`tax_code` は外部キーのない文字列。`(entry_id, line_number)` に一意制約はない。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `entry_id` | `uuid` | 不可 | — |
| `line_number` | `integer` | 不可 | — |
| `side` | `text` | 不可 | — |
| `account_id` | `uuid` | 不可 | — |
| `amount` | `numeric(15,2)` | 不可 | — |
| `tax_code` | `text` | 可 | — |
| `description` | `text` | 可 | — |
| `company_id` | `uuid` | 不可 | — |

- 主キー `(id)`
- 外部キー `(account_id, company_id)` → `accounts(id, company_id)`
- 外部キー `(entry_id, company_id)` → `journal_entries(id, company_id)`、削除時 `CASCADE`
- インデックス `idx_journal_lines_account_id` `(account_id)`
- インデックス `idx_journal_lines_amount` `(amount)`
- インデックス `idx_journal_lines_entry_id` `(entry_id)`

### `journal_entry_logs`

ヘッダー更新・削除時の変更前スナップショット。`before_data` は `entry` と `lines` を持つ。`entry_id` は仕訳を削除した後も保持する。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `entry_id` | `uuid` | 不可 | — |
| `action` | `text` | 不可 | — |
| `changed_at` | `timestamp with time zone` | 可 | `now()` |
| `changed_by` | `text` | 可 | `'user'::text` |
| `before_data` | `jsonb` | 不可 | — |

- 主キー `(id)`
- インデックス `idx_journal_entry_logs_changed_at` `(changed_at)`
- インデックス `idx_journal_entry_logs_entry_id` `(entry_id)`

### `journal_entry_versions`（段階1）

| カラム | 型 | 内容 |
| --- | --- | --- |
| `entry_id` | `uuid` | 仕訳ID。`version_no` と複合主キー |
| `version_no` | `bigint` | 仕訳ごとの1始まりの番号 |
| `company_id` | `uuid` | 記録時点の会社ID |
| `period_id` | `uuid` | 記録時点の会計期ID |
| `op` | `text` | `CREATE`、`CSV_IMPORT`、`UPDATE`、`BULK_UPDATE`、`DELETE`、`BASELINE`。段階1では `BASELINE` を作成しない |
| `recorded_at` | `timestamptz` | 版の記録時刻。既定値 `clock_timestamp()` |
| `snapshot` | `jsonb` | `entry` にヘッダー、`lines` に `line_number, id` 順の全明細。削除は直前の状態 |

全列 `NOT NULL`。`version_no` は正の整数で、`(entry_id, version_no)` が主キー。現行仕訳・会社・会計期への外部キーを持たないため、元データの削除後も参照できる。補足や税区分、入力日時を含む行全体を保存する。RLSは有効でポリシーはなく、`PUBLIC`・`anon`・`authenticated`・`service_role` への表権限はない。 [ADR-0018](../40-decisions/ADR-0018-journal-entry-versions.md)・[変更SQL](../../supabase/manual-migrations/20261203150000_journal_entry_versions.sql)・[RLSと権限](security-rls.md#仕訳履歴の段階1と段階2)

2026-12-03に試用DBへ適用した段階2では、期首残高仕訳と既存の版がある仕訳を含む現存仕訳の全件に、`BASELINE` を次の `version_no` として追加した（適用時点で4,104件、余分な `BASELINE` は0件）。権限の取消と同じトランザクションで確定し、そのコミット時点を履歴の完全性の起点とする。 [段階2の適用手順](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md)

アプリは、2026-12-04に試用DBへ適用した読み取りRPCで、指定会社の版だけを検索・取得する。 [仕訳履歴の読み取り](functions-rpc.md#仕訳履歴の読み取り2026-12-04に試用dbへ適用済み)

## 期首残高

### `period_opening_balance_sets`

手動設定のヘッダー。1期に最大1件で、明細が0件でもヘッダーがあれば手動設定が有効になる。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `company_id` | `uuid` | 不可 | — |
| `period_id` | `uuid` | 不可 | — |
| `memo` | `text` | 可 | — |
| `created_at` | `timestamp with time zone` | 不可 | `now()` |
| `updated_at` | `timestamp with time zone` | 不可 | `now()` |

- 主キー `(id)`
- 一意制約 `(period_id, company_id)`
- 一意制約 `(period_id)`
- 外部キー `(company_id)` → `companies(id)`
- 外部キー `(period_id, company_id)` → `fiscal_periods(id, company_id)`

### `period_opening_balance_lines`

手動設定の明細。1期・1科目につき1行。借方を正、貸方を負で保存する。残高の合計は遅延制約で検査する。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `period_id` | `uuid` | 不可 | — |
| `account_id` | `uuid` | 不可 | — |
| `company_id` | `uuid` | 不可 | — |
| `balance` | `numeric(15,2)` | 不可 | — |

- 主キー `(period_id, account_id)`
- 外部キー `(account_id, company_id)` → `accounts(id, company_id)`
- 外部キー `(period_id, company_id)` → `period_opening_balance_sets(period_id, company_id)`、削除時 `CASCADE`

### `period_opening_balance_logs`

手動設定・解除の履歴。`before_data` と `after_data` は、該当する設定があればメモと明細を保持する。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `company_id` | `uuid` | 不可 | — |
| `period_id` | `uuid` | 不可 | — |
| `action` | `text` | 不可 | — |
| `before_data` | `jsonb` | 可 | — |
| `after_data` | `jsonb` | 可 | — |
| `changed_at` | `timestamp with time zone` | 不可 | `now()` |

- 主キー `(id)`
- 外部キー `(company_id)` → `companies(id)`
- インデックス `period_opening_balance_logs_period_idx` `(period_id, changed_at)`

## テンプレート・CSV取り込み・設定

### `journal_templates`

会社別の仕訳テンプレートのヘッダー。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `name` | `text` | 不可 | — |
| `default_description` | `text` | 可 | — |
| `sort_order` | `integer` | 不可 | `0` |
| `created_at` | `timestamp with time zone` | 不可 | `now()` |
| `updated_at` | `timestamp with time zone` | 不可 | `now()` |
| `company_id` | `uuid` | 不可 | — |

- 主キー `(id)`
- 一意制約 `(id, company_id)`
- 外部キー `(company_id)` → `companies(id)`

### `journal_template_lines`

テンプレートの明細。科目未指定・金額未指定を許す。テンプレート内で行番号が一意。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `template_id` | `uuid` | 不可 | — |
| `line_number` | `integer` | 不可 | — |
| `side` | `text` | 不可 | — |
| `account_id` | `uuid` | 可 | — |
| `amount` | `numeric` | 可 | — |
| `tax_code` | `text` | 可 | — |
| `description` | `text` | 可 | — |
| `company_id` | `uuid` | 不可 | — |

- 主キー `(id)`
- 一意制約 `(template_id, line_number)`
- 外部キー `(account_id, company_id)` → `accounts(id, company_id)`、削除時 `SET NULL (account_id)`
- 外部キー `(template_id, company_id)` → `journal_templates(id, company_id)`、削除時 `CASCADE`

### `import_staging`

CSV取り込みの中間データ。元の文字列、科目・税区分の照合結果、警告、処理済みフラグを保持する。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `raw_date` | `text` | 可 | — |
| `raw_debit_amount` | `numeric(15,2)` | 可 | — |
| `raw_credit_amount` | `numeric(15,2)` | 可 | — |
| `raw_description` | `text` | 可 | — |
| `predicted_account_id` | `uuid` | 可 | — |
| `counter_account_id` | `uuid` | 可 | — |
| `is_processed` | `boolean` | 可 | `false` |
| `raw_debit_account` | `text` | 可 | — |
| `raw_debit_sub_account` | `text` | 可 | — |
| `raw_debit_tax_code` | `text` | 可 | — |
| `raw_credit_account` | `text` | 可 | — |
| `raw_credit_sub_account` | `text` | 可 | — |
| `raw_credit_tax_code` | `text` | 可 | — |
| `debit_sub_account_id` | `uuid` | 可 | — |
| `credit_sub_account_id` | `uuid` | 可 | — |
| `debit_tax_code_id` | `text` | 可 | — |
| `credit_tax_code_id` | `text` | 可 | — |
| `parse_warnings` | `text[]` | 可 | — |
| `company_id` | `uuid` | 不可 | — |

- 主キー `(id)`
- 外部キー `(company_id)` → `companies(id)`
- 外部キー `(counter_account_id, company_id)` → `accounts(id, company_id)`
- 外部キー `(credit_sub_account_id, company_id)` → `accounts(id, company_id)`、削除時 `SET NULL (credit_sub_account_id)`
- 外部キー `(credit_tax_code_id)` → `tax_codes(id)`、削除時 `SET NULL`
- 外部キー `(debit_sub_account_id, company_id)` → `accounts(id, company_id)`、削除時 `SET NULL (debit_sub_account_id)`
- 外部キー `(debit_tax_code_id)` → `tax_codes(id)`、削除時 `SET NULL`
- 外部キー `(predicted_account_id, company_id)` → `accounts(id, company_id)`

#### 複合仕訳の取込列

| 列 | 型 | NULL | 既定値 | 用途 |
| --- | --- | --- | --- | --- |
| `entry_group_id` | `uuid` | 可 | — | 弥生形式の複合仕訳をまとめるID |
| `group_seq` | `integer` | 可 | — | グループ内の明細順。1始まり |
| `group_line_count` | `integer` | 可 | — | 借方・貸方を分割した後の予定中間行数 |
| `source_row` | `integer` | 可 | — | 元CSVの行番号。同じ行から分割した中間行では同じ値 |
| `created_at` | `timestamptz` | 可 | `now()` | 並べ替え用の取込時刻。既存行はNULL |

グループ用の最初の3列はすべて指定するか、すべてNULLとする。`(entry_group_id, group_seq)` は一意。予定は2行以上で、明細順は1から予定数まで。複合仕訳の中間行は借方または貸方の1明細を持つ。元の摘要は各中間行の `raw_description` に保持する。本登録では予定数と実際の行数を比較して欠損を検出する。DB変更は2026-11-29にSupabaseの試用環境へ適用済み。 [変更SQL](../../supabase/manual-migrations/20261129120000_import_staging_compound.sql) [適用記録](migrations.md#変更sqlの順序と本番適用履歴)

#### フェーズEの取込バッチと照合結果（DB適用済み・画面確認前）

| 対象 | 変更 |
| --- | --- |
| `csv_import_batches` | ファイル単位のUUID、会社・期、読込日時、SHA-256、元行数と中間行数、再取込元、確定日時、件数、本登録前後の借方・貸方合計を保存する。既存未処理行のバッチはハッシュと元ファイルの行数をNULLにする。 |
| `csv_import_result_rows` | 照合明細のUUID、バッチ・会社、元CSV行番号、中間行ID、登録時点の仕訳ID・日付・貸借金額、結果と理由コードを保存する。元CSVの本文やファイル名は保存項目に含めない。仕訳削除後も取込時の記録を参照できる。 |
| `import_staging` | `csv_import_batch_id` と `csv_import_excluded_at` を追加する。除外した行は本登録対象の一覧から外れ、確定結果に残る。 |
| `journal_entries` と `journal_entry_versions` | `journal_entries` に `entry_origin` と `csv_import_batch_id` を追加する。新規仕訳の版はこの値を `snapshot.entry` に記録する。既存の生成元が不明な仕訳はNULLを保持する。 |

複合外部キーは、期・バッチ・仕訳の所属会社と、仕訳とバッチの期が一致することを検証する。通常ロールは新設の2表を専用RPC経由で扱う。 [フェーズEの適用手順](../../supabase/manual-migrations/20261205120000_csv_import_trace_apply.md)

#### 分割送信用の内部表（ADR-0021 段階1・2026-12-06に試用DBへ適用済み）

| 表 | 保持するデータ |
| --- | --- |
| `csv_import_uploads` | 送信のUUID・会社・期・ファイルのハッシュ、予定チャンク数と中間行数、元行数・スキップ行番号、開始・更新日時。期の削除時に連動して削除する。 |
| `csv_import_upload_chunks` | 送信UUID・会社・0始まりのチャンク番号・行数・受信内容のSHA-256。見出しの削除時に連動して削除する。 |
| `csv_import_upload_rows` | 送信UUID・会社・チャンク番号・チャンク内の行番号と型付きの中間データ。チャンクの削除時に連動して削除する。 |

3表はRLSを有効にし、通常ロールには表権限を付与しない。送信確定時に既存の `csv_import_batches` と `import_staging` に行を追加し、内部表の送信データを同じトランザクションで削除する。旧アプリや本登録は既存の表を使用する。 [変更SQLと適用手順](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload_apply.md)

#### 本登録の受付表（ADR-0021 段階2）

| 表 | 内容 |
| --- | --- |
| `csv_import_jobs` | 会社と依頼UUIDで再送を識別し、1バッチにつき `QUEUED` または `RUNNING` を1件まで持つ。順序付き中間行ID、重複確認ID、確認した版、状態・各時刻・試行回数・失敗情報を保存する。存在するバッチへの会社・期を含む参照は、終了後にバッチを破棄したとき解除される。履歴用のバッチIDは残る。 |
| `csv_import_background_settings` | 環境ごとに1行。受付を初期値 `false` にし、中間行の直接更新権限を閉じるまで有効化できない。 |

`csv_import_batches.staging_revision` は、専用RPCでの中間行の編集・除外と同じトランザクションで進む。直接更新を閉じる切り替え時に未確定バッチの版も進む。更新のない未完了送信は、受付有効化後に最終更新から7日で定期削除の対象になる。 [変更SQLと適用手順](../../supabase/manual-migrations/20261207170000_csv_import_background_apply.md)

### `mapping_rules`

CSVの科目マッピングに使う会社別のルール。`priority` の既定値は `0`。`keyword` に一意制約はない。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `id` | `uuid` | 不可 | `gen_random_uuid()` |
| `keyword` | `text` | 不可 | — |
| `account_id` | `uuid` | 不可 | — |
| `priority` | `integer` | 可 | `0` |
| `company_id` | `uuid` | 不可 | — |

- 主キー `(id)`
- 外部キー `(account_id, company_id)` → `accounts(id, company_id)`
- 外部キー `(company_id)` → `companies(id)`

### `system_settings`

キーと値を文字列で保持する設定。

| 列 | 型 | NULL | 既定値 |
| --- | --- | --- | --- |
| `key` | `text` | 不可 | — |
| `value` | `text` | 不可 | — |

- 主キー `(key)`

## 会社をまたぐ参照の制約

複合外部キーは参照先IDと `company_id` を組にして、別会社の会計期間・仕訳・科目・テンプレートなどへの参照を拒否する。例えば `journal_lines` は `(entry_id, company_id)` と `(account_id, company_id)` の両方を照合する。`accounts` の `(company_id, company_kind)` は会社マスタの区分とも一致する。科目への任意参照で `SET NULL` を使う場合は科目ID列だけを空にし、明細や取込行の `company_id` を保持する。

`journal_entry_logs.entry_id` と、`period_opening_balance_logs.period_id`・`fiscal_period_close_logs.period_id` は外部キーを持たない。後者2表は `company_id` の外部キーを持つ。アクセス権は [RLS と権限](security-rls.md) を参照。

## `ledger_view`

`journal_lines.entry_id = journal_entries.id` で結合する総勘定元帳・補助元帳向けのビュー。行は仕訳明細単位。

| 参照元 | ビューの列 |
| --- | --- |
| 明細 | `id`、`entry_id`、`line_number`、`side`、`account_id`、`amount`、`tax_code`、`line_description`（明細の `description`） |
| ヘッダー | `date`、`entry_description`（ヘッダーの `description`）、`reference_number`、`period_id`、`is_opening_balance` |
| 相手科目 | `counter_account_name`。反対側の明細が1行ならその科目名、複数行なら反対側の先頭行（`line_number` 順）の科目名に「 ほか」を付ける。該当行がなければ `NULL`。 |

ビューに `company_id` 列はない。元帳の取得処理は `period_id` と対象の `account_id` で絞り込む。権限については [ビューの実行権限](security-rls.md#ledger_view) を参照。
