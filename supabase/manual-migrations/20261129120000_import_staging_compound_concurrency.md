# 取込バッチの破棄と本登録の同時実行テスト

**2026-12-11に試用DBで実施済み（結果は末尾）。** 当初（2026-11-29）は、中間表を直接DELETEする手順と、引数2つの `import_staging_entries` で書いていた。その後のフェーズE（バッチ単位の取込）とADR-0021で、アプリの破棄は `discard_csv_import_batch`、本登録は引数5つの `import_staging_entries` に変わったため、現行の定義に合わせて書き直した。

独立した2接続 A・B を使う。通常のテストと違い、競合後の状態を確認するためコミットする。架空データだけを使う。

## 前提

- psql など、トランザクションを開いたまま操作できる接続を2つ用意する。SQL Editorは実行ごとに接続が保たれる保証がないため使わない。
- 両接続とも `read committed` であること（`csv_import_assert_write_allowed` がそれ以外を拒否する）。`postgres` の `statement_timeout` は試用DBで2分なので、Bが待つ時間は2分未満にする。
- WindowsのコンソールではSQLに日本語を含めると文字コードの問題が起きることがあるため、SQLにはUUIDだけを書く。
- 対象の会計期で、CSV本登録の受付（`csv_import_jobs`）が `QUEUED`・`RUNNING` になっていないこと。

## 1. 準備

1. アプリで、架空データ用の会社と未確定の当期を選び、1仕訳だけの架空CSVを2本、本登録せずに取り込む。摘要は英字（例：`RACE-DISCARD-FIRST`・`RACE-REGISTER-FIRST`）にしておく。
2. SQL Editorで、2つのバッチのIDと中間行IDを確認する。

   ```sql
   select b.id as batch_id, b.company_id, b.period_id,
          array_agg(s.id order by s.source_row, s.id) as staging_ids,
          min(s.raw_description) as description
   from public.csv_import_batches b
   join public.import_staging s on s.csv_import_batch_id = b.id and s.company_id = b.company_id
   where b.committed_at is null and s.raw_description like 'RACE-%'
   group by b.id, b.company_id, b.period_id
   order by description;
   ```

3. 両接続で `select pg_backend_pid(), current_setting('transaction_isolation'), current_setting('statement_timeout');` を実行し、プロセスIDが異なることを確認する。

## 2. 破棄が先

1. 接続Aで `begin;` の後に破棄し、トランザクションを開いたままにする。

   ```sql
   select public.discard_csv_import_batch('<会社ID>'::uuid, '<破棄が先のバッチID>'::uuid);
   ```

2. 接続Bで同じバッチを本登録する。Aが保持するバッチ行のロックで待つことを確認する。

   ```sql
   select public.import_staging_entries('<会社ID>'::uuid, '<期ID>'::uuid, '<破棄が先のバッチID>'::uuid, array['<中間行ID>']::uuid[], null);
   ```

3. 接続Aで `commit;` を実行する。期待結果は、Bが `P0001 / CSV_IMPORT_BATCH_NOT_FOUND` を返し、仕訳が作られないこと。

## 3. 本登録が先

1. 接続Aで `begin;` の後に本登録し、`registered_entry_count` が1のJSONが返ることを確認して、トランザクションを開いたままにする。この間は同じ期の採番がロックされるため、アプリで同じ期の仕訳を保存しない。

   ```sql
   select public.import_staging_entries('<会社ID>'::uuid, '<期ID>'::uuid, '<本登録が先のバッチID>'::uuid, array['<中間行ID>']::uuid[], null);
   ```

2. 接続Bで同じバッチを破棄する。Aが保持するバッチ行のロックで待つことを確認する。

   ```sql
   select public.discard_csv_import_batch('<会社ID>'::uuid, '<本登録が先のバッチID>'::uuid);
   ```

3. 接続Aで `commit;` を実行する。期待結果は、Bが `P0001 / CSV_IMPORT_BATCH_NOT_PENDING` を返し、登録した仕訳が残ること。

## 4. 結果の照合

```sql
select
  (select count(*) from public.csv_import_batches where id = '<破棄が先のバッチID>') as discarded_batch,
  (select count(*) from public.import_staging where id = '<破棄が先の中間行ID>') as discarded_staging,
  (select count(*) from public.journal_entries where csv_import_batch_id = '<破棄が先のバッチID>') as discarded_entries,
  (select committed_at is not null from public.csv_import_batches where id = '<本登録が先のバッチID>') as registered_committed,
  (select is_processed from public.import_staging where id = '<本登録が先の中間行ID>') as registered_staging_processed,
  (select count(*) from public.journal_entries where csv_import_batch_id = '<本登録が先のバッチID>') as registered_entries,
  (select count(*) from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
     where e.csv_import_batch_id = '<本登録が先のバッチID>') as registered_lines;
```

期待結果は `0, 0, 0, true, true, 1, 2`。確認後、登録した架空の仕訳はアプリの仕訳日記帳から削除する（削除は履歴に記録される）。

## 結果（2026-12-11・試用DB）

利用者が、試用DB（PostgreSQL 17.6）にpsql 17.11の2接続（`postgres`・`read committed`・プロセスIDは別）でつなぎ、架空の会社の未確定の期で実施した。

| ケース | 接続Bの待機 | Aのコミット後のB | 最終状態 |
| --- | --- | --- | --- |
| 破棄が先 | 待機した | `CSV_IMPORT_BATCH_NOT_FOUND`（`import_staging_entries_internal` のバッチ行の再読込で発生） | バッチ・中間行0件、仕訳0件 |
| 本登録が先 | 待機した | `CSV_IMPORT_BATCH_NOT_PENDING`（`discard_csv_import_batch` の確定済み判定で発生） | バッチ確定、中間行は処理済み、仕訳1件・明細2行 |

照合SQLの結果は期待どおり `0, 0, 0, true, true, 1, 2` だった。`exclude_csv_import_entry`（仕訳ごと除外）と本登録の組み合わせは実施していない。どちらもバッチ行を先にロックするため、同じ順序で直列化されると想定している。
