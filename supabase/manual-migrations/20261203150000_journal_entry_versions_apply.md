# 仕訳履歴の段階1を適用する

段階1ではRPCが版を記録する。履歴の完全性の起点は、直接書き込みの閉鎖と `BASELINE` を行う段階2のコミット時点。段階1の旧アプリは引き続き保存でき、旧経路による操作は新履歴に含まれない。 [ADR-0018](../../docs/40-decisions/ADR-0018-journal-entry-versions.md)

## 適用・検証記録（2026-12-03）

- 利用者がSupabase試用DBのSQL Editorで段階1を手動適用した。適用前の実行ロールは `postgres`、版照合の7引数版を確認済み、既存 `created_at` のNULLは0件。
- 適用後、`anon`・`authenticated`・`service_role` の新履歴表への権限と内部の版記録関数の実行権限はいずれもなし。一括変更・削除RPCの実行は `anon`・`authenticated` のみ可能で、想定どおり。
- 試用DBで実行した段階1の新規テストと既存の版照合テストはともに `TEST RESULT: ALL PASSED`。最後の意図的な例外でテストデータを取り消した。
- 同日、利用者がローカル起動のアプリとSupabase試用DBで、日記帳の一括変更・単票削除・一括削除、元帳の競合通知、CSV本登録を確認した。 [画面確認の範囲](../../docs/60-testing/manual-verification.md#仕訳履歴の段階1)
- 独立した検証DBでの再実行と残りの既存SQLテストは、今回は見送った。2接続でのロック競合とコミット時の遅延制約（第3節）は、2026-12-12に試用DBで確認した（[結果](#試用dbでの実施結果2026-12-12)）。`schema.sql` は適用済みの2本の変更SQLから更新し、試用DBから再取得した定義ダンプとの突合は未実施。

## 1. 検証DBの準備と適用前確認

未適用の環境を検証する場合は、先に隔離した検証DBを用意する。現行の `schema.sql` には版照合と段階1を収録している。旧ダンプに版照合が含まれない場合は、[版照合の変更SQL](20261130223000_journal_edit_version.sql) 全体を1回実行する。試用DBには2026-11-30に版照合、2026-12-03に段階1を適用済み。 [適用履歴](../../docs/20-database/migrations.md)

### 1-1. 実行ロールと版照合の前提

1回ずつ実行する。期待結果は `postgres` と `true` が2列。想定と異なる場合はDBと版照合の適用状況を確認する。

```sql
select current_user,
       to_regprocedure('public.update_journal_entry(uuid,date,text,integer,jsonb,text,timestamptz)') is not null
         and to_regprocedure('public.update_journal_entry(uuid,date,text,integer,jsonb,text)') is null as version_check_ready;
```

### 1-2. 既存の入力日時のNULL件数

1回ずつ実行する。期待結果は非負の整数が1行。段階1は既存値を補完しない。件数のみを適用記録に残す。

```sql
select count(*) as entries_without_created_at
from public.journal_entries where created_at is null;
```

## 2. 適用と確認

1. 変更とテストの内容を確認する。対象DBのバックアップを取得する。 [DB変更手順](../../docs/50-operations/db-change-procedure.md)・[バックアップと復元](../../docs/50-operations/backup-restore.md)
2. SQL Editorで [変更SQL](20261203150000_journal_entry_versions.sql) のブロック全体を1回で実行する。期待結果はエラーなし。`postgres` 所有の既存RPC、`public` の `CREATE`、アプリロールの対象表の `TRIGGER` 権限を事前に確認し、想定外ならトランザクション全体が取り消される。
3. 2026-12-03は試用DBで [段階1のテストSQL](20261203150000_journal_entry_versions.test.sql) を実行した。再確認する際は単一 `DO` ブロック全体を1回で実行する。期待結果は最後の意図的な例外 `TEST RESULT: ALL PASSED (仕訳の履歴 段階1)`。他のエラーは失敗。既存NULLを再現するために一時的にトリガーを無効化し、実行先の仕訳表をロックする。段階2の旧履歴への直接INSERT、明細RPCの単独実行などの拒否は今回の検証対象外。
4. 検証DBで、[版照合](20261130223000_journal_edit_version.test.sql)、[仕訳保存](20261101180000_atomic_journal_save.test.sql)、[貸借制約](20261101180100_enforce_journal_balance.test.sql)、[仕訳補足](20261104180000_add_entry_supplement.test.sql)、[採番](20261110170000_auto_reference_number.test.sql)、[会社](20261112120000_company_support.test.sql)、[会社のアーカイブ](20261112150000_company_archive.test.sql)、[期首残高](20261114180000_opening_balances.test.sql)、[年度確定](20261115120000_period_close.test.sql)、[CSV本登録](20261129120000_import_staging_compound.test.sql) の各テストを、ファイルごとにブロック全体を1回で実行する。期待結果は各ファイルの `TEST RESULT: ALL PASSED`。以下の2接続の検証も行う。
5. 試用DBへ進む際も、先にSQLとテストを確認し、バックアップ後に利用者が変更SQLを手動適用する。アプリを切り替える前に、下記の実効権限を確認する。試用DBでテストを再実行する場合は、書き込みのない時間を選ぶ。続いてアプリを切り替え、日記帳の一括変更、単票・一括削除の通知と再表示、元帳の競合通知、CSV本登録を確認する。

### 2-1. 実効権限

1回ずつ実行する。期待結果は3行。`versions_access` と `record_execute` はすべて `false`、`bulk_execute` は `anon`・`authenticated` が `true`、`service_role` が `false`。

```sql
select role_name,
       has_table_privilege(role_name, 'public.journal_entry_versions',
         'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN') as versions_access,
       has_function_privilege(role_name, 'public.record_journal_entry_version(uuid,text)', 'EXECUTE') as record_execute,
       has_function_privilege(role_name, 'public.bulk_update_journal_entries(uuid,uuid[],date,text)', 'EXECUTE')
         and has_function_privilege(role_name, 'public.bulk_delete_journal_entries(uuid,uuid[])', 'EXECUTE') as bulk_execute
from unnest(array['anon', 'authenticated', 'service_role']) as roles(role_name);
```

## 3. 2接続での競合とコミット確認

隔離した検証DBを使い、2つの独立した接続A・Bを開く。架空の会社・未確定期を作り、日記帳から同じ期に通常仕訳 X・Y を1件ずつ登録する。以下の `COMPANY_ID`・`ENTRY_X`・`ENTRY_Y` を実際のUUIDに置き換える。複数文のブロックは記載順に1ブロックずつ全体を実行する。

### 3-1. 同じ仕訳を逆順で一括変更する

1. 接続Aでブロック全体を1回実行する。期待結果は更新の成功。トランザクションを開いたままにする。

   ```sql
   begin;
   select public.bulk_update_journal_entries('COMPANY_ID', array['ENTRY_X','ENTRY_Y']::uuid[], null, '接続A');
   ```

2. 接続Bでブロック全体を1回実行する。期待結果はAの仕訳行ロックを待つこと。

   ```sql
   begin;
   select public.bulk_update_journal_entries('COMPANY_ID', array['ENTRY_Y','ENTRY_X']::uuid[], null, '接続B');
   ```

3. 接続Aで1回ずつ実行する。期待結果はコミット成功とBの処理再開。

   ```sql
   commit;
   ```

4. 接続Bで1回ずつ実行する。期待結果はデッドロック・一意制約違反なしでコミット成功。

   ```sql
   commit;
   ```

5. 接続Aで1回ずつ実行する。期待結果は、X・Yとも最後の2版の `op` が `BULK_UPDATE`、番号が連続し、摘要が「接続A」「接続B」の順。創設直後から他の更新をしていなければ2版・3版。

   ```sql
   select entry_id, version_no, op, snapshot->'entry'->>'description' as description
   from public.journal_entry_versions
   where entry_id in ('ENTRY_X', 'ENTRY_Y') order by entry_id, version_no;
   ```

### 3-2. 失敗したコミットで版も取り消す

単純な2明細の仕訳 X を使う。

1. 接続Aでブロック全体を1回実行する。期待結果はRPCと明細更新の成功。借方だけを変更したので、貸借の遅延検査がコミットを拒否できる状態になる。

   ```sql
   begin;
   select public.bulk_update_journal_entries('COMPANY_ID', array['ENTRY_X']::uuid[], null, '取り消す摘要');
   update public.journal_lines set amount = amount + 1 where entry_id = 'ENTRY_X' and side = 'DEBIT';
   ```

2. 接続Bで1回ずつ実行する。期待結果は0件。接続Aが書いた版はコミット前なので見えない。

   ```sql
   select count(*) from public.journal_entry_versions
   where entry_id = 'ENTRY_X' and snapshot->'entry'->>'description' = '取り消す摘要';
   ```

3. 接続Aで1回ずつ実行する。期待結果は `P0001 / DEBIT_CREDIT_MISMATCH`。

   ```sql
   commit;
   ```

4. 接続Bで1回ずつ実行する。期待結果は、仕訳の摘要が「接続B」のままで借方と貸方が一致し、「取り消す摘要」の版が0件。

   ```sql
   select e.description, sum(l.amount) filter (where l.side = 'DEBIT') =
          sum(l.amount) filter (where l.side = 'CREDIT') as balanced,
          (select count(*) from public.journal_entry_versions v
           where v.entry_id = e.id and v.snapshot->'entry'->>'description' = '取り消す摘要') as rolled_back_versions
   from public.journal_entries e join public.journal_lines l on l.entry_id = e.id
   where e.id = 'ENTRY_X' group by e.id;
   ```

### 試用DBでの実施結果（2026-12-12）

利用者が試用DB（Supabase・PostgreSQL 17.6）に、psql 17.12の2接続（Session pooler・ポート5432）でつないで、3-1と3-2を実施した。2接続とも `postgres` ロールで、`read committed`。`statement_timeout` は2分で、バックエンドのプロセスIDは別だった。待機は、psqlの `\timing on` と、SQL Editorの `pg_stat_activity`（`wait_event_type = 'Lock'`）で確かめた。同じ試験データで、段階2の実コミットの確認も続けて行った（[段階2の5-2の結果](20261203170000_close_journal_write_paths_apply.md#試用dbでの実施結果2026-12-12)）。

#### 現行定義に合わせた変更点

- **一括変更**：`bulk_update_journal_entries` はSECURITY DEFINERになった。ロックは `lock_journal_entries_for_batch` が取り、渡された配列の順序によらず、仕訳IDの順に `FOR UPDATE` を取る。そのため3-1では、逆順の配列でもデッドロックせず、後の接続が待機することを確かめる。
- **試験データ**：日記帳ではなく、SQL Editorで固定ID（`5e690000-0000-4000-8000-000000000101`〜`0104`）と英字の名前を使って作った。会社・科目2件（資産・売上）・期を作り、`create_journal_entry` で単純仕訳X・Y（どちらも金額100）を作った。psqlではUUIDと英字だけを使い、X・YのIDは摘要（`ZZ X`・`ZZ Y`）から `\gset` で変数に入れた。摘要は英字（`ZZ by A`・`ZZ by B`・`ZZ rollback`）に置き換えた。
- **エラーの表示**：3-2のコミットの前に、接続Aで `\set VERBOSITY verbose` を実行し、SQLSTATEを表示させた。

#### 結果

| 手順 | 結果 |
|---|---|
| 3-1 A：`begin` → X・Yの順で一括変更（`ZZ by A`、未コミット） | 空の行が1つ返った |
| 3-1 B：`begin` → Y・Xの逆順で一括変更（`ZZ by B`） | `pg_stat_activity` でBが `Lock`／`transactionid` を待っていた。18,020 ms待機し、Aのコミット後に戻った |
| 3-1 A・Bのコミット | どちらも `COMMIT`。デッドロック・一意制約違反なし |
| 3-1 版の確認 | X・Yとも `1 CREATE`・`2 BULK_UPDATE ZZ by A`・`3 BULK_UPDATE ZZ by B` の連番 |
| 3-2 A：`begin` → Xを一括変更（`ZZ rollback`）→ 借方だけを1増やす（未コミット） | 空の行1つと `UPDATE 1` |
| 3-2 B：「ZZ rollback」の版の件数 | 待機せずに0件 |
| 3-2 A：`commit` | `P0001: DEBIT_CREDIT_MISMATCH`（`check_journal_entry_balance()`、借方101.00／貸方100.00） |
| 3-2 B：最終状態 | 摘要は `ZZ by B` のまま、貸借一致、「ZZ rollback」の版は0件、版数は3のまま |

#### 試験データ（SQL Editorで1回実行）

```sql
do $fixture$
declare
  v_c    uuid := '5e690000-0000-4000-8000-000000000101';
  v_cash uuid := '5e690000-0000-4000-8000-000000000102';
  v_rev  uuid := '5e690000-0000-4000-8000-000000000103';
  v_p    uuid := '5e690000-0000-4000-8000-000000000104';
  v_l    jsonb;
begin
  if exists (select 1 from public.companies where id = v_c) then
    raise exception 'fixture company already exists';
  end if;
  insert into public.companies (id, name, kind) values (v_c, 'ZZ journal history concurrency', 'CORPORATION');
  insert into public.accounts (id, company_id, code, name, type, bs_category, pl_category) values
    (v_cash, v_c, 'ZZ100', 'ZZ cash',  'ASSET',   'CURRENT_ASSETS', null),
    (v_rev,  v_c, 'ZZ700', 'ZZ sales', 'REVENUE', null,             'REVENUE');
  insert into public.fiscal_periods (id, company_id, name, start_date, end_date) values
    (v_p, v_c, 'ZZ P', '2099-01-01', '2099-12-31');
  v_l := jsonb_build_array(
    jsonb_build_object('side', 'DEBIT',  'account_id', v_cash, 'amount', '100'),
    jsonb_build_object('side', 'CREDIT', 'account_id', v_rev,  'amount', '100'));
  perform public.create_journal_entry(v_p, '2099-05-01', 'ZZ X', null, v_l);
  perform public.create_journal_entry(v_p, '2099-05-02', 'ZZ Y', null, v_l);
end;
$fixture$;
```

psqlでは、A・Bの両方で `\timing on` を実行し、`select id as x from public.journal_entries where company_id = '5e690000-0000-4000-8000-000000000101' and description = 'ZZ X' \gset` でXのIDを `:x` に入れた。Yも同様に `:y` に入れた。

#### 片付け（SQL Editorで1回実行）

段階2の5-2を終えてから、仕訳・旧ログ・仕訳履歴・期・科目・会社の順に削除した（明細は仕訳の削除に連鎖する）。その後、会社・科目・期・仕訳・明細・旧ログ・仕訳履歴の件数がすべて0であることを確認した。

```sql
do $cleanup$
declare
  v_c uuid := '5e690000-0000-4000-8000-000000000101';
begin
  if not exists (select 1 from public.companies where id = v_c and name = 'ZZ journal history concurrency') then
    raise exception 'fixture company not found';
  end if;
  delete from public.journal_entries where company_id = v_c;
  delete from public.journal_entry_logs where before_data->'entry'->>'company_id' = v_c::text;
  delete from public.journal_entry_versions where company_id = v_c;
  delete from public.fiscal_periods where company_id = v_c;
  delete from public.accounts where company_id = v_c;
  delete from public.companies where id = v_c;
end;
$cleanup$;
```

## 4. ロールバックと再適用

アプリを旧版へ戻した後、[ロールバックSQL](20261203150000_journal_entry_versions_rollback.sql) のブロック全体を1回で実行する。期待結果はエラーなし。7引数版の保存RPCと旧履歴は利用可能で、新RPC・新規版の記録・入力日時の固定は停止する。記録済みの `journal_entry_versions` は読み書き権限を閉じたまま保全する。再適用する場合は、保全した表の列・主キー・所有者・RLSを確認した上で変更SQL全体を1回で実行する。停止中の変更は段階1の履歴には含まれない。
