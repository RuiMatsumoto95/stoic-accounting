# 弥生CSVの複合仕訳対応（段階1）の適用手順

2026-11-29にSupabaseの試用環境へ適用し、対象のSQLテスト6本が成功しました。パーサーと確認画面は同日 `main`（`d2017b5`）にマージ済みです。定義ダンプへの置き換えは同日に完了し、同時実行テストは、2026-12-11に現行のRPCで試用DBの2接続により実施しました（[手順と結果](20261129120000_import_staging_compound_concurrency.md)）。 [適用結果](../../docs/20-database/migrations.md#変更sqlの順序と本番適用履歴)

この変更は中間表の列・制約と本登録RPCを追加・更新します。別の環境への導入では、先にDB変更を適用・検証し、その後、弥生形式のパーサーと確認画面を同じ版で切り替えます。旧画面で複合仕訳の中間行を1行ずつ削除すると、そのグループを本登録できなくなります。

補助科目の反映は共通RPCに入るため、段階1の適用直後から独自形式を含む全形式、適用前から残っている未処理行、旧画面からの本登録にも及びます。親科目と補助科目が一致しない行は、確認画面で修正してから本登録します。

## SQL Editorでの手順

### 1. 適用前の確認

年度確定までの変更が適用済みの対象DBを開き、取り込み・編集・本登録が走らない時間帯を確保します。次のSQLはブロックごとに1回ずつ実行し、それぞれの結果を保存してください。

#### 1-1. 対象の列

期待する結果は0行です。

```sql
select column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public' and table_name = 'import_staging'
  and column_name in ('entry_group_id', 'group_seq', 'group_line_count', 'source_row', 'created_at')
order by ordinal_position;
```

#### 1-2. 中間表の件数

総件数と内訳を1行で返します。適用後の照合に使うため、結果を保存してください。

```sql
select count(*) as total,
       count(*) filter (where is_processed is false) as unprocessed,
       count(*) filter (where is_processed is true) as processed,
       count(*) filter (where is_processed is null) as status_null
from public.import_staging;
```

#### 1-3. RPCの定義と権限

期待する結果は1行です。`import_staging_entries_definition` の全文は復旧時に使うため、省略せず保存してください。

```sql
select p.oid::regprocedure as rpc,
       pg_get_function_result(p.oid) as result_type,
       p.prosecdef as security_definer,
       pg_get_functiondef(p.oid) as import_staging_entries_definition,
       has_function_privilege('anon', p.oid, 'EXECUTE') as anon_execute,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_execute,
       exists (
         select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
         where a.grantee = 0 and a.privilege_type = 'EXECUTE'
       ) as public_execute
from pg_proc p
where p.oid = to_regprocedure('public.import_staging_entries(uuid,uuid[])');
```

RPCの定義は変更前のスキーマと照合してください。列がすでにある場合や、権限の結果が想定（`anon_execute=true`、`authenticated_execute=true`、`public_execute=false`）と違う場合は、適用前に差を確認してください。

### 2. バックアップ

対象DBの定義とデータのバックアップを取得します。対象プロジェクトと取得時刻を記録し、復元に使えることを確認してください。 [DB変更の手順](../../docs/50-operations/db-change-procedure.md#適用前) [バックアップと復元](../../docs/50-operations/backup-restore.md)

### 3. 変更SQLの適用

変更SQLをSQL Editorに全文貼り付け、1回で実行します。定義変更は1トランザクションにまとめています。成功を確認してから次へ進みます。 [変更SQL](20261129120000_import_staging_compound.sql)

### 4. 適用後の確認

手順1の3つのSELECTを、もう一度ブロックごとに1回ずつ実行して結果を保存します。列は5件ですべて `is_nullable = YES`、`created_at` の既定値は `now()` です。RPCのシグネチャは `public.import_staging_entries(uuid,uuid[])`、`result_type` は `integer`、`security_definer` は `false`、権限は手順1と同じです。関数定義に新しいグループ検査、補助科目の検査と反映、仕訳件数の返却があることを確認します。

次の2つのSQLも、ブロックごとに1回ずつ実行します。手順1で記録した総件数・処理済み内訳とも照合します。

#### 4-1. 制約

期待する結果は検証済みのCHECKとUNIQUEが各1行です。

```sql
select conname, contype, convalidated, pg_get_constraintdef(oid) as definition
from pg_constraint
where conrelid = 'public.import_staging'::regclass
  and conname in ('import_staging_group_fields_check', 'import_staging_group_seq_key')
order by conname;
```

#### 4-2. 既存行の追加列

期待する結果は `rows_with_new_values = 0` です。

```sql
select count(*) filter (
         where entry_group_id is not null or group_seq is not null or group_line_count is not null
            or source_row is not null or created_at is not null
       ) as rows_with_new_values
from public.import_staging;
```

ここまでの確認を済ませてから書き込みを再開します。

### 5. 新規テストと既存の回帰テスト

各ファイルの全文をSQL Editorに貼り付けて、1ファイルずつ実行します。成功表示もテストデータを戻すための意図的なエラーです。結果に `TEST RESULT: ALL PASSED` があることを確認し、実際のチェック数を控えてください。 `FAILED`、ロールの切り替えや検証のスキップ、想定外のエラーは調査してから次へ進みます。

| テスト | 期待する結果 |
| --- | --- |
| [複合仕訳の本登録](20261129120000_import_staging_compound.test.sql) | `TEST RESULT: ALL PASSED (35/35)`。`anon` と `authenticated` ともに本登録成功 |
| [仕訳の原子的な保存](20261101180000_atomic_journal_save.test.sql) | `TEST RESULT: ALL PASSED`。変更後のエラー詳細は「n件目の仕訳」の形式 |
| [貸借一致の遅延制約](20261101180100_enforce_journal_balance.test.sql) | `TEST RESULT: ALL PASSED` |
| [伝票番号の自動採番](20261110170000_auto_reference_number.test.sql) | `TEST RESULT: ALL PASSED`（45項目） |
| [会社スコープ](20261112120000_company_support.test.sql) | `TEST RESULT: ALL PASSED` |
| [年度確定](20261115120000_period_close.test.sql) | `TEST RESULT: ALL PASSED`（165項目） |

検証結果を記録した後、適用済みDBの定義ダンプで `supabase/schema.sql` を更新します（実施済み）。同時実行テストは、現行の破棄・本登録のRPCに合わせて手順を書き直し、2026-12-11に試用DBの2接続で実施しました。 [定義ダンプの更新手順](../../docs/50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する) [同時実行の手順](20261129120000_import_staging_compound_concurrency.md)

### 6. 不具合があった場合の復旧

手順3がエラーで終わった場合は、手順1のSELECTで変更が残っていないことを確認します。変更がコミット済みの場合は、アプリで取込・編集・本登録を止めてから以下を使います。

- 段階2・3の公開済み環境では、旧アプリに戻してから実施します。
- 処理済みも含め、グループ付き中間行が1行でもあれば復旧SQLは中断します。対象データを確認して復旧方法を決めるまでは、列を落とさないでください。
- このSQLで戻すのはDBの定義です。適用後に補助科目を反映して登録した仕訳など、すでに確定したデータを戻す必要がある場合は、バックアップと適用後の操作を照合して復元範囲を決めてください。

`ここを置き換える` の1行を、手順1で保存した旧関数定義の全文（`CREATE OR REPLACE FUNCTION` から末尾まで）で置き換えます。SQL Editorで次のブロック全体を一度に実行します。

```sql
begin;
lock table public.import_staging in access exclusive mode nowait;

do $rollback$
declare
  v_previous_definition text := $previous_rpc$ここを置き換える$previous_rpc$;
begin
  if btrim(v_previous_definition) not like
       'CREATE OR REPLACE FUNCTION public.import_staging_entries(p_period_id uuid, p_staging_ids uuid[])%'
     or position('entry_group_id' in v_previous_definition) > 0 then
    raise exception '手順1で保存した適用前の import_staging_entries の定義を指定してください';
  end if;
  if exists (select 1 from public.import_staging where entry_group_id is not null) then
    raise exception '複合仕訳の中間行があるため復旧を中止しました';
  end if;
  execute v_previous_definition;
end;
$rollback$;

alter table public.import_staging
  drop constraint import_staging_group_fields_check,
  drop constraint import_staging_group_seq_key,
  drop column entry_group_id,
  drop column group_seq,
  drop column group_line_count,
  drop column source_row,
  drop column created_at;

commit;
```

復旧後は手順1のSELECTを使って旧定義、件数、権限を照合し、旧定義に対応した回帰テストを実行します。

## SQL Editorの結果を報告するときの確認項目

結果と判定だけを記録し、接続情報や業務データは含めないでください。

| 確認項目 | 実施者の記録欄 |
| --- | --- |
| 対象環境、実行日時（JST） | |
| 適用前の列件数、RPCの定義保存、EXECUTE権限 | |
| 適用前の総件数・未処理・処理済み・NULL件数 | |
| バックアップの取得日時と確認結果 | |
| 変更SQLの終了結果 | |
| 適用後の5列、2制約、RPC定義、EXECUTE権限 | |
| 適用後の総件数・未処理・処理済み・NULL件数と追加列がある既存行の件数 | |
| 新規テストの結果とチェック数、2ロールの実行結果 | |
| 既存テスト5本の結果とチェック数 | |
| 同時実行テスト（未実施の場合は未実施と記録） | |
| 復旧の有無と結果 | |
