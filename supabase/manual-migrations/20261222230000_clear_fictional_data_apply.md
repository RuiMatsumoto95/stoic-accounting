# 運用環境の架空データを消す手順

[新しいSupabaseに運用環境を作る手順](../../docs/50-operations/new-environment.md)の段階8で、1回だけ使う。架空の会社「試験5（架空）」と、その仕訳・版・科目の履歴を消し、税区分50件とCSV受付の設定1行を残す。定義と権限は変えない。

**元に戻せない。実データを入れた後は使わない。** 会社のIDと全29表の件数が、2026-12-22の[復元試験](../../docs/50-operations/backup-restore.md#確認できた範囲)で照合した値と違えば、何も変更せずに止まる。止まったときは条件を緩めず、違いの理由を先に調べる。

状態：**2026-12-22に運用環境で実行済み。再実行しない。** [実行結果](#運用環境での実行結果2026-12-22)

## 実行前

1. 運用環境につないだアプリをすべて閉じる。
2. 復元試験に使ったバックアップが残っていることを確認する。
3. SQL Editorで**運用環境のプロジェクト名**を確認し、次の1文を1回実行する。期待する結果は、`company` が `試験5（架空）`、`companies` が1、`periods` が2、`entries` が2、`versions` が5、`tax_codes` が50の1行。

   ```sql
   select (select string_agg(name, ', ') from public.companies) as company,
          (select count(*) from public.companies) as companies,
          (select count(*) from public.fiscal_periods) as periods,
          (select count(*) from public.journal_entries) as entries,
          (select count(*) from public.journal_entry_versions) as versions,
          (select count(*) from public.tax_codes) as tax_codes;
   ```

4. 結果を本人が確認し、消してよいかを決める。

## 実行

[消去SQL](20261222230000_clear_fictional_data.sql) の全体を貼り付け、ブロック全体を1回で実行する。期待する結果は `Success. No rows returned`。データを消すSQLなので、SQL Editorが確認を求めることがある。

- `CLEAR_REFUSED` で始まるエラー：想定と違うため、何も変更していない。
- `lock timeout` のエラー：ほかの接続が使用中で、何も変更していない。アプリを閉じたことを確認する。

## 実行後

次の1文を1回実行する。期待する結果は、`companies`・`accounts`・`entries`・`versions`・`histories` が0、`tax_codes` が50、`settings` が1の1行。

```sql
select (select count(*) from public.companies) as companies,
       (select count(*) from public.accounts) as accounts,
       (select count(*) from public.journal_entries) as entries,
       (select count(*) from public.journal_entry_versions) as versions,
       (select count(*) from public.account_display_history) as histories,
       (select count(*) from public.tax_codes) as tax_codes,
       (select count(*) from public.csv_import_background_settings) as settings;
```

その後、アプリを開き、会社の作成欄が表示されることを確認する。

## 使い捨てDBでの試験（2026-12-22）

運用環境のバックアップを復元したローカルのPostgreSQL 17.12で、架空データだけを使って確認した。

| 条件 | 結果 |
| --- | --- |
| 正常 | 26表が0件になり、税区分・設定の内容と、権限・RLS・制約・トリガーは変化なし |
| 2回目の実行、架空の会社がない環境 | `CLEAR_REFUSED` |
| 仕訳が1件多い、会社が1社多い、科目の別名が1件少ない、想定外の表がある | `CLEAR_REFUSED`。内容は変化なし |
| 別の接続が書き込み中 | 5秒で `lock timeout`。内容は変化なし |
| 消した後の利用 | `anon` で会社の作成と仕訳の保存ができ、伝票番号と科目履歴の連番は1から始まる。現行の定義向けのSQLテスト18本が `ALL PASSED` |

SQL Editorからの実行は未確認。

## 運用環境での実行結果（2026-12-22）

利用者が `psql`（17.12）から実行した。上の手順のSQL Editorの代わりに、`-c "\encoding UTF8" -f` で消去SQLを渡した。

| 確認 | 会社 | 会計期 | 科目 | 仕訳 | 仕訳の版 | 科目の履歴 | 税区分 | 設定 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 実行前 | 1 | 2 | 143 | 2 | 5 | 147 | 50 | 1 |
| 実行後 | 0 | 0 | 0 | 0 | 0 | 0 | 50 | 1 |

結果は `DO` でエラーなし。その後アプリを開き、会社がない旨と会社の作成欄が表示され、コンソールにエラーがないことを確認した。
