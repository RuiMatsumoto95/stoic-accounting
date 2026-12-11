# 取込バッチの破棄・仕訳ごと除外と本登録の同時実行テスト

**2026-12-11に試用DBで実施済み（結果は末尾）。** 同じ日に、仕訳ごと除外と本登録の組み合わせも試用DBで確認した（[末尾](#仕訳ごと除外と本登録試用db2026-12-11)）。 当初（2026-11-29）は、中間表を直接DELETEする手順と、引数2つの `import_staging_entries` で書いていた。その後のフェーズE（バッチ単位の取込）とADR-0021で、アプリの破棄は `discard_csv_import_batch`、本登録は引数5つの `import_staging_entries` に変わったため、現行の定義に合わせて書き直した。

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

照合SQLの結果は期待どおり `0, 0, 0, true, true, 1, 2` だった。`exclude_csv_import_entry`（仕訳ごと除外）と本登録の組み合わせは、下の節で確認した。

## 仕訳ごと除外と本登録（試用DB・2026-12-11）

利用者が、上と同じ試用DB・接続条件（psql 17.11の2接続、`postgres`・`read committed`、プロセスIDは別）で実施した。試験データは、分割送信の競合確認と同じDOブロックで作った架空の会社の取込バッチ2つ（`…e1`・`…e2`）を使った。各バッチは、単純仕訳1行と3行の複合仕訳（借方300、貸方200・100）の4中間行で、未確定の期（2097年）に属する。作成と片付けのSQLは [分割送信の手順書](20261206222500_csv_import_chunked_upload_apply.md#試用dbでの2接続の競合確認2026-12-11) にある。一時的なトリガーなどは作っていない。

### 現行定義との照合

`exclude_csv_import_entry` と `import_staging_entries` は、どちらも `csv_import_assert_write_allowed` でバッチのゲートを共有モードで取り、そのあとバッチの行を `FOR NO KEY UPDATE` でロックする。共有のゲートどうしは互いを妨げないため、後から実行した側はバッチの行で待つ。除外は続けて中間行をID順に `FOR UPDATE` → 採番 → 期の `FOR SHARE` の順にロックし、本登録は中間行 → 採番 → ハッシュ → 期の順にロックする。

### 手順

中間行IDは、接続A・Bの両方で `\gset` を使って入れた（`:x1all`・`:x2all` は各バッチの4行を元行番号順に並べた配列、`:x1s` は `e1` の単純仕訳の行、`:x1g2`・`:x2g2` は各バッチの複合仕訳の2行目）。

1. **X1（除外が先）**：Aで `begin;` の後に `select public.exclude_csv_import_entry(:'c', :'e1', :'x1g2');` を実行する。Bで、除外前の画面から送る場合と同じく、4行すべてを指定して `select public.import_staging_entries(:'c', :'p1', :'e1', :'x1all'::uuid[], null);` を実行する。Bが待つのを確かめてから、30秒以内にAで `commit;` を実行する。続けてBで、単純仕訳の1行だけを指定して本登録をやり直す（`array[:'x1s']::uuid[]`）。
2. **X2（本登録が先）**：Aで `begin;` の後に `select public.import_staging_entries(:'c', :'p1', :'e2', :'x2all'::uuid[], null);` を実行する。Bで `select public.exclude_csv_import_entry(:'c', :'e2', :'x2g2');` を実行する。Bが待つのを確かめてから、30秒以内にAで `commit;` を実行する。

### 結果

| # | 接続A（先） | 接続B（後） | Bの待ち | 結果 |
| --- | --- | --- | ---: | --- |
| X1 | 複合仕訳の2行目を指定した仕訳ごと除外 | 4行を指定した本登録 | 4.9秒 | `INVALID_STAGING_ROWS`（`import_staging_entries_internal` の未処理行と指定行の照合）。仕訳は作られなかった |
| X1のやり直し | — | 単純仕訳1行だけを指定した本登録 | 待ちなし（0.25秒） | 成功。`registered_entry_count` 1、`success_row_count` 1、`skipped_row_count` 3、貸借差0 |
| X2 | 4行を指定した本登録（`registered_entry_count` 2） | 複合仕訳の2行目を指定した仕訳ごと除外 | 3.7秒 | `CSV_IMPORT_BATCH_NOT_PENDING`（バッチの確定済み判定。関数の例外処理で同じコードを返し直す） |

照合SQLの結果は次のとおりで、いずれも期待どおりだった。

| 項目 | X1（`e1`） | X2（`e2`） |
| --- | ---: | ---: |
| バッチの確定 | 確定済み | 確定済み |
| `staging_revision` | 1 | 0 |
| 除外した中間行 | 3 | 0 |
| 仕訳 | 1 | 2 |
| 明細 | 2 | 5 |
| 本登録結果の `SUCCESS` | 1 | 4 |
| 本登録結果の `EXCLUDED_BY_USER` | 3 | 0 |

X2では、4中間行がすべて処理済みになった。どちらの順序でも、除外と本登録が混ざった中途半端な状態にはならなかった。デッドロックはなかった。試験データは、分割送信の手順書の片付けで削除し、件数が0であることを確認した。
