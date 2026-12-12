# 期首残高: 同時実行の確認（科目の区分変更 × 期首明細の保存）

同じ期への期首残高の同時保存・解除（アドバイザリロックによる直列化）の確認は、[同じ期への同時保存の試用DBでの実施結果（2026-12-12）](#同じ期への同時保存の試用dbでの実施結果2026-12-12) を参照。

対象: `20261114180000_opening_balances.sql`（`check_opening_balance_line_account()` の `FOR SHARE`）
背景: 外部キーの `FOR KEY SHARE` は、キーを変えない UPDATE（科目の `type`・`bs_category` の変更）を止めない。そのため、明細の保存（未コミット）と科目の区分変更が同時に走ると、両方の検証をすり抜けて、損益科目などを参照した明細が残る余地があった（ChatGPT のレビュー指摘。ローカルで再現）。`FOR SHARE` で科目の行を共有ロックし、区分変更を COMMIT まで待たせる。

## ローカルでの確認結果（2026-11-14・PostgreSQL 16・psql 2接続）
| 順序 | 修正前 | 修正後 |
|---|---|---|
| A: 期首明細を保存（未コミット）→ B: 同じ科目の `bs_category` を NULL に変更 | B が成功し、不正な明細が1行残る | B は A の COMMIT を待ち、`OPENING_BALANCE_INVALID_ACCOUNT` で拒否される。不正な明細は 0 行 |
| B: 科目の区分を変更（未コミット）→ A: 期首明細を保存 | （未確認） | A は B の COMMIT を待ち、`OPENING_BALANCE_INVALID_ACCOUNT` で拒否される。不正な明細は 0 行 |

## 試用DBでの実施結果（2026-12-12）

利用者が試用DB（Supabase・PostgreSQL 17.6）に、psql 17.12の2接続（Session pooler・ポート5432）でつないで実施した。2接続とも `postgres` ロールで、`read committed`。`statement_timeout` は2分で、バックエンドのプロセスIDは別だった。どちらの順序でも、後の操作は待機したうえで `OPENING_BALANCE_INVALID_ACCOUNT` で拒否され、不正な明細は0件だった。ローカルのPostgreSQL 16の結果と同じ。

| 確認 | 先（未コミット） | 後 | 結果 |
|---|---|---|---|
| 確認1 | A：期首明細を保存（`line_count` 2） | B：同じ科目の `bs_category` を NULL に変更 | Bは4,775 ms待機し、Aのコミット後に科目側のガード（`guard_opening_balance_line_accounts`）が拒否した。科目の区分は `CURRENT_ASSETS` のまま。不正な明細は0件 |
| 確認2 | B：同じ科目の `bs_category` を NULL に変更 | A：期首明細を保存 | Aは5,020 ms待機し、Bのコミット後に明細側の検査（`check_opening_balance_line_account`）が拒否した。期首残高の明細・見出しはどちらも0件。不正な明細は0件 |

確認2の1回目は、Bで `begin` を実行しないまま区分を変更したため、変更がその場でコミットされた。Aの保存は待機せずに約20 msで拒否されたが、同時実行の試験にはならなかった。区分を戻してから、Bで `begin` を実行してやり直した。上の表はやり直したときの結果。

### 下の手順からの変更点

- **試験データ**：`create_company` による日本語名の会社は使わない。代わりに、SQL Editorで固定IDと英字の名前を使い、会社・科目2件・期を作る（下記）。日本語を含むSQLはWindowsのコンソールで化けるため、psqlではUUIDと英字だけを使う。終わったらアーカイブせずに削除する。
- **待機の確認**：psqlの `\timing on` で、後の文の所要時間を確かめた。ほかの文は10〜75 msだった。
- **片付け**：期首残高の見出し（明細は連鎖して削除）・期首残高の記録・期・科目・会社の順に削除し、件数がすべて0であることを確認した。

### 試験データ（SQL Editorで1回実行）

```sql
do $fixture$
declare
  v_c    uuid := '5e690000-0000-4000-8000-0000000000d1';
  v_cash uuid := '5e690000-0000-4000-8000-0000000000d2';
  v_eq   uuid := '5e690000-0000-4000-8000-0000000000d3';
  v_p    uuid := '5e690000-0000-4000-8000-0000000000d4';
begin
  if exists (select 1 from public.companies where id = v_c) then
    raise exception 'fixture company already exists';
  end if;
  insert into public.companies (id, name, kind) values (v_c, 'ZZ opening balance concurrency', 'CORPORATION');
  insert into public.accounts (id, company_id, code, name, type, bs_category, pl_category) values
    (v_cash, v_c, 'ZZ100', 'ZZ cash',    'ASSET',  'CURRENT_ASSETS', null),
    (v_eq,   v_c, 'ZZ300', 'ZZ capital', 'EQUITY', 'EQUITY',         null);
  insert into public.fiscal_periods (id, company_id, name, start_date, end_date) values
    (v_p, v_c, 'ZZ P', '2099-01-01', '2099-12-31');
end;
$fixture$;
```

psqlでは、A・Bの両方で `\timing on` を実行し、期IDを `\set P '5e690000-0000-4000-8000-0000000000d4'` で、明細を `\set L '[{"account_id":"5e690000-0000-4000-8000-0000000000d2","balance":"100"},{"account_id":"5e690000-0000-4000-8000-0000000000d3","balance":"-100"}]'` で入れた。保存は `select public.save_period_opening_balances(:'P', :'L'::jsonb);`、確認1と確認2の間の解除は `select public.clear_period_opening_balances(:'P');` で行った。

### 片付け（SQL Editorで1回実行）

```sql
do $cleanup$
declare
  v_c uuid := '5e690000-0000-4000-8000-0000000000d1';
begin
  if not exists (select 1 from public.companies where id = v_c and name = 'ZZ opening balance concurrency') then
    raise exception 'fixture company not found';
  end if;
  delete from public.period_opening_balance_sets where company_id = v_c;
  delete from public.period_opening_balance_logs where company_id = v_c;
  delete from public.fiscal_periods where company_id = v_c;
  delete from public.accounts where company_id = v_c;
  delete from public.companies where id = v_c;
end;
$cleanup$;
```

## 同じ期への同時保存の試用DBでの実施結果（2026-12-12）

利用者が試用DB（Supabase・PostgreSQL 17.6）に、psql 17.12の2接続（Session pooler・ポート5432）でつないで実施した。2接続とも `postgres` ロールで、`read committed`。`statement_timeout` は2分で、バックエンドのプロセスIDは別だった。

### 照合した現行の定義

`supabase/schema.sql` の定義を照合した。11/14の手順書以降、保存・解除のロック順は変わっていない。

- `save_period_opening_balances` は、まず期の会社IDをロックなしで取得する。次に、期単位のアドバイザリロック `pg_advisory_xact_lock(hashtextextended('period_opening_balance:' || 期ID, 0))` を取る。そのあと入力を検査し、変更前の内容を読む。見出しの追加・更新と明細の削除・追加では、確定のガード（`period_assert_open`）が期を `FOR SHARE` で取り、明細の科目検査が科目を `FOR SHARE` で取る。最後に記録へ `SET` を追加する。貸借の一致は、コミット時に遅延トリガーが検査する。
- `clear_period_opening_balances` も同じキーのアドバイザリロックを取る。そのあと変更前の内容を読み、記録へ `CLEAR` を追加して、見出しを削除する（明細は連鎖して削除）。
- 同じ期への保存・解除は、互いを拒否しない。後の操作はアドバイザリロックで待機し、先の操作のコミット後に成功する（後勝ち）。関数は `VOLATILE` なので、read committed では文ごとに新しいスナップショットを使う。そのため、後の操作が読む変更前の内容は、先の操作がコミットした結果になる。
- 試験の期は未確定で、科目の区分も変えない。そのため、確定のガードと科目の検査は競合しない。

### 結果

3つの確認とも、後の操作は待機したうえで成功した。最終の内容は後の操作のものになり（後勝ち）、記録は途切れずにつながった。

| 確認 | 先（未コミット） | 後 | 結果 |
|---|---|---|---|
| 確認1 | A：保存（100／−100） | B：保存（200／−200） | Bは6,086 ms待機し、Aのコミット後に `line_count` 2で成功した。明細は200／−200。記録は、未設定→100と100→200の2件 |
| 確認2 | B：保存（300／−300） | A：保存（400／−400） | Aの待機中、`pg_stat_activity` は `wait_event_type = 'Lock'`、`wait_event = 'advisory'` だった。Aは33,729 ms待機し、Bのコミット後に成功した。明細は400／−400。記録は、200→300と300→400 |
| 確認3 | B：解除 | A：保存（100／−100） | Aの待機中は `Lock`／`advisory` だった。Aは28,031 ms待機し、Bのコミット後に成功した。見出しは作り直され、明細は100／−100。記録は、`CLEAR`（400→なし）と `SET`（なし→100） |

最終の件数は、見出し1件・明細2件・記録6件で、期待どおりだった。ほかの文の所要時間は9〜48 msだった。確認1では、待ちの確認を後の文の完了後に実行した。そのため、ロックの種類は確認2・確認3でだけ確かめている。

記録の金額は入力のまま（`100`）残り、明細は `numeric(15,2)` の列なので小数第2位まで（`100.00`）になる。

### 試験データと手順

試験データは、上の「[試用DBでの実施結果（2026-12-12）](#試用dbでの実施結果2026-12-12)」と同じ構成で作った。固定IDは、会社が `5e690000-0000-4000-8000-000000000105`、科目が `…0106`（`ZZ100`・資産・流動資産）と `…0107`（`ZZ300`・純資産）、期が `…0108`（2099年）。会社名は `ZZ opening balance same period`。

psqlでは、A・Bの両方で `\timing on` と `\set VERBOSITY verbose` を実行し、期IDを `\set P`、明細を `\set L1`〜`\set L4` に入れた。`L1`〜`L4` は、科目 `…0106` と `…0107` に100〜400と同額の負数を入れた配列。保存は `select public.save_period_opening_balances(:'P', :'L1'::jsonb);`、解除は `select public.clear_period_opening_balances(:'P');` で行った。先の側は `begin;` のあとに実行し、後の文が待機している間に、SQL Editorで次を実行した。

```sql
select pid, state, wait_event_type, wait_event, left(query, 80) as query from pg_stat_activity where datname = current_database() and pid <> pg_backend_pid() and query ilike '%opening_balances%' order by backend_start;
```

各確認のあとに、期の明細・見出しの件数・記録（`action`、`before_data->'lines'`、`after_data->'lines'` を `changed_at` の順）を確認した。片付けは、上の節と同じ順序（期首残高の見出し・期首残高の記録・期・科目・会社）で削除した。会社・科目・期・見出し・明細・記録の件数がすべて0であることを確認した。

## 本番（Supabase）での確認手順
試用DBで実施するときは、上の「[試用DBでの実施結果（2026-12-12）](#試用dbでの実施結果2026-12-12)」の試験データと片付けに従う。以降は11/14時点の手順。

**架空データ（ZZOB）で行う。実データの会社では行わない。** 結果は PostgreSQL 17 で確認する。

### 接続について（重要）
- **psql を2つ起動し、それぞれ別のセッションで接続する方法を推奨する**（Supabase の接続文字列。Session pooler または direct connection）。`begin` から `commit` までが同じ接続で保たれることが保証できる。
- Supabase の SQL Editor のタブが、実行ごとに同じ接続・同じトランザクションを維持するかは**未確認**（維持しない可能性がある）。使う場合は、下の確認の「保存側」を**1回の実行にまとめ**（`begin; ...; select pg_sleep(30); commit;`）、30秒の間にもう一方のタブで更新を実行する。
- どちらの方法でも、待たされている側が本当に**ロック待ち**になっているかを、第3の接続で確認する（待ちが無ければ、競合を試せていない）:
  ```sql
  select pid, state, wait_event_type, wait_event, left(query, 80) as query
    from pg_stat_activity where datname = current_database() and pid <> pg_backend_pid()
   order by backend_start;
  -- 待たされている側は wait_event_type = 'Lock' になる
  ```
- 各接続で `select pg_backend_pid();` を実行し、確認1・確認2で、別々の接続（別の pid）を使っていることを記録する。

### 準備（接続1で実行し、`company_id`・`period_id`・科目 ID をメモする）
```sql
select public.create_company('ZZOB 同時実行', 'CORPORATION', 'EXEMPT', '2098-04-01', '2099-03-31');
-- 戻り値の company_id を <C>、period_id を <P> とする
select id from accounts where company_id = '<C>' and code = '100';   -- <CASH>
select id from accounts where company_id = '<C>' and code = '500';   -- <CAP>
```

### 確認1（保存が先）
1. 接続1: `begin;` → `select public.save_period_opening_balances('<P>', '[{"account_id":"<CASH>","balance":"100"},{"account_id":"<CAP>","balance":"-100"}]'::jsonb);`（**コミットしない**）
2. 接続2: `update accounts set bs_category = null where id = '<CASH>';` → **待たされる**（実行中のまま止まる。第3の接続で `wait_event_type = 'Lock'` を確認）
3. 接続1: `commit;`
4. 接続2: `OPENING_BALANCE_INVALID_ACCOUNT` のエラーになること。
5. 確認: 下の「不正な明細の件数」が **0**。

### 確認1と確認2の間（必須）
確認1が成功すると、科目 `<CASH>` を参照する期首明細が**保存された状態で残る**。そのまま確認2を始めると、手順1の更新が、競合を試す前に既存の明細を守るガードで拒否される。**必ず解除してから始める。**
```sql
select public.clear_period_opening_balances('<P>');
select count(*) from period_opening_balance_lines where period_id = '<P>';   -- 0 であること
select bs_category from accounts where id = '<CASH>';                        -- 'CURRENT_ASSETS'（変わっていないこと）
```

### 確認2（区分変更が先）
1. 接続2: `begin; update accounts set bs_category = null where id = '<CASH>';`（**コミットしない**）
2. 接続1: 確認1の1と同じ `select public.save_period_opening_balances(...)` を実行 → **待たされる**（第3の接続で `wait_event_type = 'Lock'` を確認）
3. 接続2: `commit;`
4. 接続1: `OPENING_BALANCE_INVALID_ACCOUNT` のエラーになること。
5. 確認: 下の「不正な明細の件数」が **0**。
6. 後片付け: 接続2の更新はコミット済みなので、`<CASH>` の `bs_category` が NULL のまま残る。**元に戻す**: `update accounts set bs_category = 'CURRENT_ASSETS' where id = '<CASH>';`（明細は無いのでガードに当たらない）。

### 不正な明細の件数（確認1・確認2の最後に実行）
```sql
select count(*) from period_opening_balance_lines l
  join accounts a on a.id = l.account_id and a.company_id = l.company_id
 where a.bs_category is null or a.type not in ('ASSET', 'LIABILITY', 'EQUITY');   -- 0 であること
```

### 後片付け
作成した ZZOB の会社は、会社の削除機能が無いため残る。名前（`ZZOB 同時実行`）で見分けて、アーカイブする（`company_archive`）。実データの集計に混ざらない運用にする。
