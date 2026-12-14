# 科目の変更履歴の適用手順（ADR-0023 段階2a）

科目の名称・コード・親科目が変わるたびに旧値と新値を記録する。科目の作成・削除も記録する。最初の適用時に現存する科目を `BASELINE` として保存し、操作区分と記録日時で「移行時点」を識別する。適用前の名称・コード・親科目は不明のまま扱う。アプリ・仕訳の版・年度確定のスナップショットは後続段階。段階2aは2026年12月14日に試用DBへ適用済み。 [ADR-0023](../../docs/40-decisions/ADR-0023-historical-account-names.md)

## 適用前の確認

1. [DB変更の手順](../../docs/50-operations/db-change-procedure.md)に従い、同じ定義を復元した架空データの隔離検証DBで、変更SQL・専用テスト・回帰テストを確認する。試用DBの `public` の定義とデータをバックアップする。 [バックアップと復元](../../docs/50-operations/backup-restore.md)
2. 対象のSQL Editorで次の1文を1回ずつ実行する。初回の期待結果は全列が `true` の1行。 `history_absent` だけが `false` なら既に追加済みのため、適用履歴を確認してから再実行の要否を決める。

   ```sql
   select current_user = 'postgres' as migration_role,
          current_setting('server_version_num')::integer >= 170000 as supported_version,
          to_regclass('public.accounts') is not null as accounts_ready,
          to_regprocedure('public.period_lock_company(uuid,boolean)') is not null as period_lock_ready,
          to_regclass('public.account_display_history') is null as history_absent;
   ```

3. 適用時間を確保し、適用前の件数取得から適用後の照合までは、対象DBで科目の編集や会社作成など科目への書き込みを止める。次の1文を1回ずつ実行する。期待結果は科目件数が1行で返ること。適用後の照合用に件数を控える。

   ```sql
   select count(*) as accounts_before from public.accounts;
   ```

## 適用

[変更SQL](20261214200000_account_display_history.sql) の `BEGIN` から `COMMIT` までのブロック全体を1回で実行する。期待結果は最後までエラーなくコミットされること。科目テーブルへの書き込みを待機させるロックを取得し、履歴表・権限・トリガー・基点を同じトランザクションで追加する。ロックを5秒以内に取得できない場合は、処理中の科目操作が完了してから再実行する。

1. 失敗したトランザクションが開いたままの場合だけ、同じセッションで次の1文を1回ずつ実行する。期待結果は未コミットの変更が取り消されること。コミット済みの履歴に対する削除は行わない。

   ```sql
   rollback;
   ```

## 適用直後の確認

1. 次の1文を1回ずつ実行する。初回の期待結果は `accounts_after` と `baseline_rows` が適用前の `accounts_before` と一致し、`missing_or_different` が0件となる1行。再適用時は、適用後に作成された科目に `BASELINE` が追加されないことと、既存の基点件数が変わらないことを確認する。

   ```sql
   select (select count(*) from public.accounts) as accounts_after,
          (select count(*) from public.account_display_history where operation = 'BASELINE') as baseline_rows,
          (
            select count(*) from public.accounts a
            left join public.account_display_history h
              on h.company_id = a.company_id and h.account_id = a.id and h.operation = 'BASELINE'
            where h.event_id is null or (h.new_name, h.new_code, h.new_parent_id)
              is distinct from (a.name, a.code, a.parent_id)
          ) as missing_or_different;
   ```

2. 次の1文を1回ずつ実行する。期待結果は全列が `true` の1行。通常ロールの表・シーケンス・トリガー関数への直接権限がないことを確認する。

   ```sql
   select (select relrowsecurity from pg_class where oid = 'public.account_display_history'::regclass) as rls_enabled,
          exists (
            select 1 from pg_policies where schemaname = 'public' and tablename = 'account_display_history'
              and policyname = 'account_display_history_no_direct_access' and permissive = 'RESTRICTIVE'
          ) as restrictive_policy,
          not exists (
            select 1 from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
              and (has_table_privilege(r.rolname, 'public.account_display_history',
                'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
                or has_any_column_privilege(r.rolname, 'public.account_display_history', 'SELECT, INSERT, UPDATE, REFERENCES')
                or has_sequence_privilege(r.rolname, 'public.account_display_history_event_id_seq', 'USAGE, SELECT, UPDATE')
                or has_function_privilege(r.rolname, 'public.record_account_display_history()', 'EXECUTE'))
          ) as no_direct_privileges,
          exists (
            select 1 from pg_trigger where tgrelid = 'public.accounts'::regclass
              and tgname = 'trg_accounts_record_display_history' and tgenabled = 'O'
          ) as capture_enabled;
   ```

3. [段階2aの専用SQLテスト](20261214200000_account_display_history.test.sql) の単一の `DO` ブロック全体を1回で実行する。期待結果は最後の意図的な例外 `TEST RESULT: ALL PASSED (account display history)`。この例外で架空データを取り消す。科目のA→B→C、コードと親の変更、科目IDの入替、削除、ロールバック、通常ロールの権限を確認する。

## 既存SQLテストの再実行

以下は現行定義用の回帰テスト。隔離検証DBで適用前後に、各ファイルのブロック全体を別々に1回ずつ実行する。年度確定テストは冒頭の `BEGIN` と末尾の `ROLLBACK` を含めて一括実行する。各テストは最終の意図的な例外で検証データを取り消す。終了コードだけで判定せず、下記のメッセージを確認する。 [SQLテストの実行単位](../../docs/60-testing/sql-tests.md#通常のテスト)

| 順番 | 1回で実行するファイル | 期待する最後のメッセージ |
| --- | --- | --- |
| 1 | [年度確定・解除](20261115120000_period_close.test.sql) | `TEST RESULT: ALL PASSED`（チェック件数付き） |
| 2 | [仕訳の版照合](20261130223000_journal_edit_version.test.sql) | `TEST RESULT: ALL PASSED (仕訳の版照合・後方互換・権限・既存制約)` |
| 3 | [仕訳履歴の現行の書き込み・権限](20261203170000_close_journal_write_paths.test.sql) | `TEST RESULT: ALL PASSED (仕訳の履歴 段階2)` |
| 4 | [CSV本登録・複合仕訳](20261129120000_import_staging_compound.test.sql) | `TEST RESULT: ALL PASSED (35/35)` |
| 5 | [CSV本登録・照合結果](20261205120000_csv_import_trace.test.sql) | `TEST RESULT: ALL PASSED (phase E CSV import trace)` |
| 6 | [CSV本登録・受付とワーカー](20261207170000_csv_import_background.test.sql) | `TEST RESULT: ALL PASSED (CSV import background registration)` |

定義だけを復元した隔離検証DBでは、CSV受付の設定行も用意し、中間行の直接更新権限と `direct_staging_updates_revoked` を実環境と対応させる。手順6は、受付が無効で稼働中のワーカーや有効な受付のない隔離検証DBで実行する。試用DBの受付設定はこの回帰テストのために変更しない。 [CSV受付の適用と権限の切替](20261207170000_csv_import_background_apply.md)

書き込み権限切替前の[仕訳履歴の段階1用テスト](20261203150000_journal_entry_versions.test.sql)は、当時の定義を復元した検証DB向け。試用DBの現行定義では上表の3を使う。 [既存の回帰試験の整理](../../docs/60-testing/sql-tests.md#adr-0021-段階1ダンプでの回帰検証2026-12-07)

## 隔離DBで確認した範囲

PostgreSQL 17.12の隔離検証DBで、変更前の定義とCSV受付の切替に対応する設定行を用意した。移行前に作った架空の183科目すべての名称・コード・親科目IDが `BASELINE` と一致した。専用SQLテストと、回帰テスト6本の適用前後の結果は `TEST RESULT: ALL PASSED`。適用後の科目追加・改称を挟んで同じ変更SQLを再実行すると、元の基点・記録日時を含め全履歴が保持され、新しい `BASELINE` は追加されなかった。試用DBの結果は下記に記録する。

## 結果の記録と次の段階

適用日時、適用前後の件数、権限の確認結果、専用テストと回帰テストの最終メッセージを記録する。件数と結果だけを共有し、会社ID、科目データ、接続情報は含めない。不一致や失敗があれば段階2bを止め、失敗した項目を確認する。適用結果が揃った後に定義ダンプを照合し、`supabase/schema.sql` への反映を行う。 [定義ダンプの収録](../../docs/50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)

試験5は別環境で復元と帳票照合を確認するまで未実施。段階2aの適用時点では、帳簿や仕訳履歴の名称の見え方は現行どおり。 [試験5](../../docs/50-operations/denshi-books/acceptance.md#試験5旧年度の復元と提示提出)

## 試用DBへの適用結果（2026-12-14）

- 利用者の適用前確認は全列 `true`。変更SQLはエラーなくコミットした。適用前の科目は1,941件、適用直後は科目1,941件・`BASELINE` 1,941件・欠落または相違0件。
- RLS、制限ポリシー、直接権限の取り消し、捕捉トリガーの確認は全列 `true`。専用テストは最後の意図的な例外 `TEST RESULT: ALL PASSED (account display history)` まで到達した。
- 適用後の `public` の定義ダンプ（PostgreSQL 17.6、`pg_dump` 17.12）を `schema.sql` に反映した。隔離DBで生成した追加定義10件との比較ではポリシーのロール列挙順が異なった。既存オブジェクトの定義差分はなく、ダンプのヘッダーにある `pg_dump` の版表記を更新した。
- 回帰テスト6本は隔離DBの結果のみ。試用DBでの回帰テストと、画面からの実際の改称は未確認。試験5は未実施。
