# 期の科目スナップショットと仕訳版の名称の適用手順（ADR-0023 段階2b）

段階2aを適用したDBが前提。年度確定・解除に伴う版の記録、仕訳版への科目・親科目の名称とコードの格納、会社・期を指定する読み取りRPCを追加する。既存の確定済み期は適用時の値を `BASELINE`（移行時点の名称）として保存する。既存の仕訳版は元のJSONを保持する。段階2bは2026年12月14日に試用DBへ適用済み。 [ADR-0023](../../docs/40-decisions/ADR-0023-historical-account-names.md)

## 適用前

1. [DB変更の手順](../../docs/50-operations/db-change-procedure.md)に従い、同じ定義の隔離検証DBで変更SQL・専用テスト・回帰テスト・2接続の確認を行う。試用DBの `public` の定義とデータをバックアップする。適用前の計測から初期化の照合まで、科目・会社・会計期・仕訳・CSV取込への書き込みを止め、実行中の受付がないことを確認する。 [バックアップと復元](../../docs/50-operations/backup-restore.md)
2. 対象のSQL Editorで次の1文を1回実行する。期待結果は `closed_periods_before` が件数、その他がすべて `true` の1行。件数を控える。

   ```sql
   select current_user = 'postgres' as migration_role,
          current_setting('server_version_num')::integer >= 170000 as supported_version,
          current_setting('transaction_isolation') = 'read committed' as read_committed,
          to_regclass('public.account_display_history') is not null as stage_2a_ready,
          (to_regclass('public.period_account_name_events') is null
            and to_regclass('public.period_account_names') is null
            and to_regprocedure('public.get_period_account_names(uuid,uuid)') is null) as stage_2b_absent,
          not exists (select 1 from public.csv_import_jobs where status in ('QUEUED', 'RUNNING')) as no_active_csv_job,
          (select count(*) from public.fiscal_periods where closed_at is not null) as closed_periods_before;
   ```

3. 下記「1,200仕訳のCSV本登録の計測」の同じブロックを使い、適用前の各回の時間を控える。タイムアウトや件数不一致があれば、値を欠測として理由を先に確認する。

## 適用と直後の確認

1. [変更SQL](20261214210000_period_account_names.sql) の `BEGIN` から `COMMIT` までを全体で1回実行する。期待結果はエラーなくコミットされること。ロックを5秒以内に得られなければ、未コミットの変更を取り消し、ほかの処理の完了を確認する。既にコミットした場合は同じ変更SQLの再実行より先に適用状態を確認する。
2. 次の1文を1回実行する。期待結果は `closed_periods_after`、`baseline_events` がともに適用前の `closed_periods_before` と一致し、`missing_or_different` が0件となる1行。書き込み再開前に確認する。

   ```sql
   select (select count(*) from public.fiscal_periods where closed_at is not null) as closed_periods_after,
          (select count(*) from public.period_account_name_events where source = 'BASELINE') as baseline_events,
          (
            select count(*) from public.fiscal_periods p
            left join public.period_account_name_events e
              on e.company_id = p.company_id and e.period_id = p.id and e.version_no = 1 and e.source = 'BASELINE'
            where p.closed_at is not null and (
              e.version_no is null or e.closed_at is distinct from p.closed_at
              or e.account_count is distinct from (select count(*)::integer from public.accounts a where a.company_id = p.company_id)
              or e.account_count is distinct from (select count(*)::integer from public.period_account_names s
                where s.company_id = p.company_id and s.period_id = p.id and s.version_no = e.version_no)
              or exists (
                select 1 from public.accounts a
                left join public.period_account_names s on s.company_id = a.company_id and s.account_id = a.id
                  and s.period_id = p.id and s.version_no = e.version_no
                where a.company_id = p.company_id and (a.name, a.code, a.type, a.parent_id)
                  is distinct from (s.name, s.code, s.type, s.parent_id)
              )
            )
          ) as missing_or_different;
   ```

3. 次の1文を1回実行する。期待結果は全列が `true` の1行。

   ```sql
   select (select count(*) = 2 from pg_class where relrowsecurity and oid in
             ('public.period_account_name_events'::regclass, 'public.period_account_names'::regclass)) as rls_enabled,
          (select count(*) = 2 from pg_policy where not polpermissive and (polrelid, polname) in
             (('public.period_account_name_events'::regclass, 'period_account_name_events_no_direct_access'),
              ('public.period_account_names'::regclass, 'period_account_names_no_direct_access'))) as restrictive_policies,
          not exists (
            select 1 from pg_roles r cross join (values
              ('public.period_account_name_events'), ('public.period_account_names')) t(name)
            where r.rolname in ('anon', 'authenticated', 'service_role')
              and (has_table_privilege(r.rolname, t.name, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
                or has_any_column_privilege(r.rolname, t.name, 'SELECT, INSERT, UPDATE, REFERENCES'))
          ) as no_direct_privileges,
          (has_function_privilege('anon', 'public.get_period_account_names(uuid,uuid)', 'EXECUTE')
            and has_function_privilege('authenticated', 'public.get_period_account_names(uuid,uuid)', 'EXECUTE')
            and not has_function_privilege('service_role', 'public.get_period_account_names(uuid,uuid)', 'EXECUTE')
            and not has_function_privilege('anon', 'public.record_period_account_names()', 'EXECUTE')) as rpc_privileges_ok,
          exists (select 1 from pg_trigger where tgrelid = 'public.fiscal_periods'::regclass
            and tgname = 'trg_fiscal_periods_record_account_names' and tgenabled = 'O') as capture_enabled,
          (position('parent_account_name' in pg_get_functiondef('public.record_journal_entry_version(uuid,text)'::regprocedure)) > 0)
            as journal_labels_enabled;
   ```

4. [段階2bの専用SQLテスト](20261214210000_period_account_names.test.sql) の単一の `DO` ブロック全体を1回実行する。期待結果は最後の意図的な例外 `TEST RESULT: ALL PASSED (period account names)`。確定・解除・再確定、名称の固定、記録時点の仕訳版、権限と欠落検出を検証し、架空データは例外で取り消す。
5. 適用前と同じ条件で1,200仕訳の計測を繰り返す。下記の回帰テストと2接続の結果も確認する。相違があれば段階2cを保留し、件数・エラーメッセージ・実行条件を確認する。

適用前の状態に戻す必要がある場合は、書き込みを停止し、適用後に記録された科目・確定イベント・仕訳版を含むバックアップを確保する。適用直後で書き込みを再開していなければ、適用前のバックアップを別DBへ復元し、段階2aの記録を照合してから接続先の切り戻しを判断する。既に書き込みを再開していた場合は後続の変更も保全し、切り戻す範囲を決めるまで適用後のDBを保持する。 [バックアップと復元](../../docs/50-operations/backup-restore.md)

## 1,200仕訳のCSV本登録の計測

同じDB・同じ接続方法・同じタイムアウト設定で、**適用前と適用後にそれぞれ3回**実施する。初回と2・3回目を分けて記録する。各回は次の単一の `DO` ブロック全体を1回実行する。期待結果は意図的な例外 `BENCHMARK: 1200 entries / 2400 lines / 1200 versions; ... ms`。同期の本登録RPCだけを `clock_timestamp()` で計り、CSV解析、確認用バッチの準備と、受付待ち・ブラウザーの表示時間は測定から外す。仕訳の貸借遅延検査は計測の内側で確定させる。架空の会社・バッチ・仕訳は例外で取り消す。

```sql
do $benchmark$
declare
  v_fixture jsonb;
  v_company uuid;
  v_period uuid;
  v_debit uuid;
  v_credit uuid;
  v_batch uuid := gen_random_uuid();
  v_rows jsonb;
  v_staging_ids uuid[];
  v_start timestamptz;
  v_elapsed numeric;
  v_entries integer;
  v_lines integer;
  v_versions integer;
begin
  v_fixture := public.create_company('科目版CSV性能確認 ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT',
    '2099-01-01', '2099-12-31');
  v_company := (v_fixture->>'company_id')::uuid;
  v_period := (v_fixture->>'period_id')::uuid;
  select id into strict v_debit from public.accounts where company_id = v_company and code = '100';
  select id into strict v_credit from public.accounts where company_id = v_company and code = '700';
  select jsonb_agg(jsonb_build_object('source_row', n, 'raw_date', '2099-01-03',
    'raw_debit_amount', 100, 'raw_credit_amount', 0, 'raw_description', '架空のCSV性能確認',
    'predicted_account_id', v_debit, 'counter_account_id', v_credit) order by n)
  into v_rows from generate_series(1, 1200) as row(n);
  set local role anon;
  perform public.stage_csv_import(v_company, v_period, v_batch, repeat('d', 64), 1200, '{}'::integer[], v_rows, null);
  select array_agg(id order by source_row, id) into v_staging_ids
  from public.import_staging where csv_import_batch_id = v_batch;
  v_start := clock_timestamp();
  perform public.import_staging_entries(v_company, v_period, v_batch, v_staging_ids, null);
  set constraints all immediate;
  v_elapsed := round(extract(epoch from clock_timestamp() - v_start) * 1000, 1);
  reset role;
  select count(*) into v_entries from public.journal_entries where company_id = v_company;
  select count(*) into v_lines from public.journal_lines where company_id = v_company;
  select count(*) into v_versions from public.journal_entry_versions where company_id = v_company and op = 'CSV_IMPORT';
  if (v_entries, v_lines, v_versions) is distinct from (1200, 2400, 1200) then
    raise exception '件数不一致: 仕訳 %, 明細 %, 版 %', v_entries, v_lines, v_versions;
  end if;
  raise exception 'BENCHMARK: % entries / % lines / % versions; % ms', v_entries, v_lines, v_versions, v_elapsed;
end
$benchmark$;
```

3回の値と中央値、適用後の中央値から適用前の中央値を引いた差を記録する。既存の1,200仕訳のブラウザー計測は別のデータ・計測区間を使っているため、今回の前後差の基準には使わない。 [既存の計測記録](../../docs/60-testing/manual-verification.md#e-6のrpc改善適用後の計測)

## 確定と改称の2接続確認

段階2bを適用した、架空データ専用の隔離検証DBで行う。A・Bは2つの独立したpsql接続を使う。SQL Editorを使う場合も分けた接続であることを確認する。待機している接続に次の文を入力せず、先行接続でコミットする。作成した架空データは隔離検証DBとともに管理し、実データのあるDBにはこの手順の会社を作らない。

### 準備

1. Aで次の1文を1回実行する。期待結果は架空の会社・期・科目が1組作られ、3つのIDが返ること。以下の `会社ID`、`期ID`、`科目ID` に控えた値を入れる。通常の自動コミットで実行する。

   ```sql
   with fixture as materialized (
     select public.create_company('科目名ロック確認 ' || gen_random_uuid(), 'CORPORATION', 'EXEMPT',
       '2099-01-01', '2099-12-31') as created
   ), account as (
     insert into public.accounts (company_id, name, code, type, bs_category)
     select (created->>'company_id')::uuid, '帳簿名A', '99001', 'ASSET', 'CURRENT_ASSETS' from fixture
     returning company_id, id
   )
   select a.company_id, f.created->>'period_id' as period_id, a.id as account_id from fixture f cross join account a;
   ```

### 確定が先

1. Aで次の1文を1回実行する。期待結果はトランザクション開始。

   ```sql
   begin isolation level read committed;
   ```

2. Aで次の1文を1回実行する。期待結果は確定成功。コミットせずに待つ。

   ```sql
   select public.close_fiscal_period('期ID'::uuid, '確定先行の検証');
   ```

3. Bの自動コミットで次の1文を1回実行する。期待結果はAの排他ロックのため待機し、手順4の後に1行の改称が成功すること。

   ```sql
   update public.accounts set name = '帳簿名B' where id = '科目ID'::uuid and company_id = '会社ID'::uuid;
   ```

4. Bが待機した状態で、Aで次の1文を1回実行する。期待結果は確定のコミットとBの改称の完了。

   ```sql
   commit;
   ```

5. Aで次の1文を1回実行する。期待結果は `frozen_name` が `帳簿名A`、`current_name` が `帳簿名B` の1行。

   ```sql
   select s.name as frozen_name, a.name as current_name
   from public.period_account_names s join public.accounts a on a.company_id = s.company_id and a.id = s.account_id
   where s.company_id = '会社ID'::uuid and s.period_id = '期ID'::uuid
     and s.account_id = '科目ID'::uuid and s.version_no = 1;
   ```

### 改称が先

1. Aの自動コミットで次の1文を1回実行する。期待結果は解除成功。手順の前に「確定が先」を完了しておく。

   ```sql
   select public.reopen_fiscal_period('期ID'::uuid, '改称先行の準備');
   ```

2. Bで次の1文を1回実行する。期待結果はトランザクション開始。

   ```sql
   begin isolation level read committed;
   ```

3. Bで次の1文を1回実行する。期待結果は1行の更新。コミットせずに待つ。

   ```sql
   update public.accounts set name = '帳簿名C' where id = '科目ID'::uuid and company_id = '会社ID'::uuid;
   ```

4. Aの自動コミットで次の1文を1回実行する。期待結果はBの共有ロックのため待機し、手順5の後に確定が成功すること。

   ```sql
   select public.close_fiscal_period('期ID'::uuid, '改称先行の検証');
   ```

5. Aが待機した状態で、Bで次の1文を1回実行する。期待結果は改称のコミットとAの確定の完了。

   ```sql
   commit;
   ```

6. Bで次の1文を1回実行する。期待結果は版1 `CLOSE` が `帳簿名A`、版2 `REOPEN` は名称なし、版3 `CLOSE` が `帳簿名C` の3行。

   ```sql
   select e.version_no, e.operation, s.name
   from public.period_account_name_events e left join public.period_account_names s
     on (s.company_id, s.period_id, s.version_no) = (e.company_id, e.period_id, e.version_no)
     and s.account_id = '科目ID'::uuid
   where e.company_id = '会社ID'::uuid and e.period_id = '期ID'::uuid order by e.version_no;
   ```

7. 先行した改称を取り消す場合も確認するときは、この節の手順1〜6を繰り返す。手順3の名称を `帳簿名D` とし、手順5だけ次の1文を1回実行する。期待結果は改称が取り消されてAの確定が完了し、手順6の結果に版4 `REOPEN` と版5 `CLOSE` が加わること。版5には `帳簿名C` が残る。

   ```sql
   rollback;
   ```

予期しないエラーで明示トランザクションが残った接続では次の1文を1回実行する。期待結果は未コミットの操作が取り消され、相手の待機が解除されること。

```sql
rollback;
```

## 既存SQLテストの再実行

各ファイルを別々に**全体で1回ずつ**実行する。年度確定テストは冒頭の `BEGIN` と末尾の `ROLLBACK` を含む。受付テストはCSV受付が無効で稼働中のワーカーや有効受付のない隔離DBで実行し、定義だけを復元したDBでは段階2aと同様にACLに対応する設定行を用意する。 [段階2aの回帰テストの前提](20261214200000_account_display_history_apply.md#既存sqlテストの再実行)

| 順 | ファイル | 期待する最終メッセージ |
| --- | --- | --- |
| 1 | [年度確定・解除](20261115120000_period_close.test.sql) | `TEST RESULT: ALL PASSED`（件数付き） |
| 2 | [仕訳の版照合](20261130223000_journal_edit_version.test.sql) | `TEST RESULT: ALL PASSED (仕訳の版照合・後方互換・権限・既存制約)` |
| 3 | [仕訳版の書き込みと権限](20261203170000_close_journal_write_paths.test.sql) | `TEST RESULT: ALL PASSED (仕訳の履歴 段階2)` |
| 4 | [CSV本登録・複合仕訳](20261129120000_import_staging_compound.test.sql) | `TEST RESULT: ALL PASSED (35/35)` |
| 5 | [CSV本登録・照合結果](20261205120000_csv_import_trace.test.sql) | `TEST RESULT: ALL PASSED (phase E CSV import trace)` |
| 6 | [CSV本登録・受付とワーカー](20261207170000_csv_import_background.test.sql) | `TEST RESULT: ALL PASSED (CSV import background registration)` |
| 7 | [仕訳履歴の読み取り](20261204120000_journal_history_read.test.sql) | `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)` |
| 8 | [科目の変更履歴（段階2a）](20261214200000_account_display_history.test.sql) | `TEST RESULT: ALL PASSED (account display history)` |

「仕訳版の書き込みと権限」のテストは、段階2b適用後のJSONに追加された科目・親科目の5項目も期待値に含める。適用前は従来のJSONの形を比較する。いずれも全明細・順序・版番号・ヘッダーの照合を続ける。

## 隔離DBでの検証結果（2026-12-14）

- PostgreSQL 17.12で、段階2a適用後の試用DBの定義ダンプと架空データを使った。既存の確定済み1期を `BASELINE` として初期化し、適用前後の件数と名称の不一致0件、権限の確認全項目 `true`、既存の仕訳版JSONの一致を確認した。専用SQLテスト1本と回帰テスト8本は `ALL PASSED`。回帰8本は適用前も通過した。
- 2接続では、確定が先と改称が先の両方で会社のアドバイザリロックによる待機を確認した。先行した改称の取り消しでは改称前の名称を保存した。`REPEATABLE READ` での確定解除は拒否され、確定版が変わらなかった。
- 1,200仕訳の各回で2,400明細・1,200版を確認した。以下は隔離DBでの同期の本登録RPCと遅延制約の検査時間。

  | 計測 | 1回目 | 2回目 | 3回目 | 中央値 |
  | --- | ---: | ---: | ---: | ---: |
  | 適用前 | 2,055.9 ms | 2,178.1 ms | 1,330.9 ms | 2,055.9 ms |
  | 適用後 | 2,281.7 ms | 2,512.1 ms | 2,623.6 ms | 2,512.1 ms |

  中央値の差は +456.2 ms（約22%）。

## 試用DBへの適用結果（2026-12-14）

- 適用前の全確認が `true`。変更SQLはエラーなくコミットした。確定済み期は適用前後とも4期、移行版は4件、欠落または相違は0件。
- RLS、制限ポリシー、直接権限の取り消し、RPC権限、捕捉トリガー、仕訳版への名称格納の全確認が `true`。専用SQLテストは `TEST RESULT: ALL PASSED (period account names)` まで到達した。
- 1,200仕訳の同期本登録RPCの計測は次のとおり。初回は適用前後とも2・3回目より長かった。隔離DBで観測した中央値の約22%増は試用DBの3回の計測では再現しなかった。

  | 計測 | 1回目 | 2回目 | 3回目 | 中央値 |
  | --- | ---: | ---: | ---: | ---: |
  | 適用前 | 4,002.4 ms | 2,501.0 ms | 2,521.5 ms | 2,521.5 ms |
  | 適用後 | 3,238.1 ms | 2,270.3 ms | 2,415.1 ms | 2,415.1 ms |

  中央値の差は −106.4 ms。

- 回帰8本と2接続の結果は隔離DBで確認済み。試用DBでの回帰、画面からの確定・解除・改称は未確認。定義ダンプは2026-12-17に取得し（`pg_dump` 17.11、サーバー17.6）、`schema.sql` に反映した。表2つ・RLS・制限ポリシー・直接権限なし、3関数の本体、`get_period_account_names` の付与先、トリガー1本が本ファイルの変更SQLと一致することを照合した。別環境への復元と照合を含む試験5は未実施。

## 結果の共有

適用前後の確定済み期と移行版の件数、不一致の件数、権限の確認結果、SQLテストの最終メッセージ、1,200仕訳の適用前後の各所要時間と中央値、2接続での待機と確定版の名称を控える。実データ・接続情報は共有せず、2接続の値は上記の架空データに限る。定義ダンプは2026-12-17に取得済み。試験5は別環境への復元と帳票照合まで未実施とする。 [定義ダンプの収録](../../docs/50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)・[試験5](../../docs/50-operations/denshi-books/acceptance.md#試験5旧年度の復元と提示提出)
