# ステップ3: 同時実行の確認手順（psql 2接続）

SQL Editor は1回の実行を自動コミットするため使えない。psql を2つ開く（接続文字列は環境変数 `$SUPABASE_DB_URL` で渡し、貼らない）。
**本番では、テスト用の会社を `create_company` で作ってから行い、終わったら会社ごとアーカイブする**（会社は削除できない）。既存の本番データの期は確定しない。
試用DBで実施するときは、下の「[試用DBでの実施結果（2026-12-11）](#試用dbでの実施結果2026-12-11)」の試験データ・変更点・片付けに従う。以降の手順は11/15時点のもので、C2b〜dは現行ではRPCに置き換える。

## 準備（接続A・Bの両方で最初に実行）

テスト用の会社 `CC`（3期: P1=2025・P2=2026・P3=2027、各期に科目 100/700 の仕訳）を作っておく。変数は psql の `\gset`。

```sql
select id as p1 from fiscal_periods where name='P1' and company_id=(select id from companies where name='CC') \gset
select id as p2 from fiscal_periods where name='P2' and company_id=(select id from companies where name='CC') \gset
select id as p3 from fiscal_periods where name='P3' and company_id=(select id from companies where name='CC') \gset
```

以降、「先」は接続Aで `begin;` のあと実行して**コミットしない**。「後」は接続Bで実行する。Bが止まる（待つ）ことを `\timing on` か、別窓の
`select pid, state, wait_event_type, wait_event, left(query,60) from pg_stat_activity where datname=current_database();` で確認してから、Aで `commit;`（または `rollback;`）する。

## 結果（ローカル PostgreSQL 16.15・2接続・先に4秒保持。すべて期待どおり）

| # | 先（A・未コミット） | 後（B） | 結果 |
|---|---|---|---|
| C1 | `create_journal_entry(p1, …)` | `close_fiscal_period(p1)` | Bは A の commit まで待ち（約2.5秒）、成功。新しい仕訳は確定した期に含まれた |
| C2a | `close_fiscal_period(p1)` | `create_journal_entry(p1, …)` | Bは待ち、A の commit 後に `PERIOD_CLOSED` |
| C2b | 同上 | 仕訳ヘッダーの直接 UPDATE | 待ち → `PERIOD_CLOSED` |
| C2c | 同上 | 仕訳の直接 DELETE | 待ち → `PERIOD_CLOSED` |
| C2d | 同上 | 日付の一括変更（`update … where id = any(…)`） | 待ち → `PERIOD_CLOSED` |
| C3 | 科目の区分変更（確定済みの使用なし） | `close_fiscal_period(p1)` | Bは待ち、成功 |
| C4 | `close_fiscal_period(p1)` | その期の明細を持つ科目の区分変更 | Bは待ち → `ACCOUNT_IN_CLOSED_PERIOD` |
| C5a | `close_fiscal_period(p1)` | `close_fiscal_period(p2)` | Bは待ち、A の commit 後に成功（P1・P2 とも確定） |
| C5b | 同上（A を ROLLBACK） | 同上 | Bは待ち → `PERIOD_CLOSE_PREVIOUS_OPEN`（どちらも未確定のまま） |
| C7a | `close_fiscal_period(p1)` | 確定対象と重なる期の INSERT | Bは待ち → `PERIOD_OVERLAPS_CLOSED` |
| C7b | 同上 | P2 の開始日を P1 の内側へ UPDATE | Bは待ち → `PERIOD_OVERLAPS_CLOSED` |
| C8 | **重なる期の INSERT（未コミット）** | `close_fiscal_period(p1)` | Bは待ち、A の commit 後に `PERIOD_CLOSE_CHECK_FAILED`（E5: 重なる期 OV） |
| C9a | P1 の終了日の UPDATE | `close_fiscal_period(p1)`（RPC） | **デッドロックなし**。Bは待ち、成功（新しい日付で評価） |
| C9b | 同上 | `update fiscal_periods set closed_at = now()`（直接） | 同上 |
| C9c | `close_fiscal_period(p1)` | P1 の終了日の UPDATE | Bは待ち → `PERIOD_CLOSED_FIELDS` |
| C9d | 直接 UPDATE で確定 | P1 の終了日の UPDATE | Bは待ち → `PERIOD_CLOSED_FIELDS` |
| C9e | P1 の終了日の UPDATE（ROLLBACK） | `close_fiscal_period(p1)` | Bは待ち、成功 |

各シナリオは、毎回DBを作り直して実行した。PostgreSQL 17.12 では C1〜C5・C7〜C9 と C10 を実行済み。C6（pgbench）は PG16 のみ。試用DB（PostgreSQL 17.6）では、2026-12-11にC6以外を実施した（下記）。 [SQLテストの記録](../../docs/60-testing/sql-tests.md#記録にある検証範囲)

## 試用DBでの実施結果（2026-12-11）

利用者が試用DB（Supabase・PostgreSQL 17.6）に、psql 17.11の2接続でつないで実施した。2接続とも `postgres` ロールで、`read committed`。`idle_in_transaction_session_timeout` は0、`statement_timeout` は2分、`deadlock_timeout` は1秒で、バックエンドのプロセスIDは別だった。各シナリオでは、Aの未コミットの操作がある間にBを実行した。Bが待つのを確かめてから、30秒以内にAをcommitまたはrollbackした。C1〜C5・C7〜C9の17シナリオとC10は、すべて期待どおりの結果になった。C6（pgbench）は、試用DBに大量の仕訳・履歴・確定ログが残るため、利用者の判断で実施していない。

### 現行定義に合わせた変更点

11/15時点の手順を、現行の `supabase/schema.sql` と照合して次のように変えた。確定・解除のロック順は11/15時点と同じで、変わっていない。確定・解除は、UPDATEで期の行をロックしてから、`guard_period_close_state` で会社のadvisoryロックを排他モードで取る。期の追加・期間の変更・科目区分の変更は、ガードで同じadvisoryロックを共有モードで取る。仕訳側のガードは `period_assert_open` で期の行を `FOR SHARE` でロックする。

- **接続と試験データ**：接続はローカルのサービス名で行い、`create_company` による会社 `CC` は使わない。代わりに、SQL Editorで固定IDと英字の名前を使い、会社・科目・期を作る（下記）。日本語を含むSQLはWindowsのコンソールで化けるため、psqlではUUIDと英字だけを使う。終わったらアーカイブせずに削除する。
- **日付**：P1=2097年、P2=2098年、P3=2099年とし、手順の日付も同じだけずらした。
- **繰越先**：P1の売上の仕訳があると、繰越先が未設定ではE3で確定できない。そのため、純資産の科目を繰越先に設定した。
- **C2b〜d**：2026-12-03から、通常ロールは仕訳の直接UPDATE・DELETEができない。アプリと同じ専用RPCで確かめた。C2bは `update_journal_entry`、C2cは `bulk_delete_journal_entries`、C2dは `bulk_update_journal_entries` を使った。どのRPCも仕訳の行を `FOR UPDATE` でロックしてから、ガードで期の `FOR SHARE` を待つ。
- **INS1**：`create_journal_entry` はSECURITY DEFINERになり、CSV取込ゲートの確認・採番ロック・仕訳履歴の記録が加わった。期の行の `FOR SHARE` で待つ点は変わらない。
- **片付け**：確定済みの期は削除も仕訳の削除もできない。そのため、新しい期から解除し、繰越先を外してから削除する。削除の対象に `journal_entry_versions` と `fiscal_period_close_logs` を加えた。

### 試験データ（SQL Editorで1回実行）

```sql
do $fixture$
declare
  v_c    uuid := '5e690000-0000-4000-8000-0000000000b1';
  v_p1   uuid := '5e690000-0000-4000-8000-0000000000b2';
  v_p2   uuid := '5e690000-0000-4000-8000-0000000000b3';
  v_p3   uuid := '5e690000-0000-4000-8000-0000000000b4';
  v_cash uuid := '5e690000-0000-4000-8000-0000000000b5';
  v_rev  uuid := '5e690000-0000-4000-8000-0000000000b6';
  v_eq   uuid := '5e690000-0000-4000-8000-0000000000b7';
  v_l    jsonb;
begin
  if exists (select 1 from public.companies where id = v_c) then
    raise exception 'fixture company already exists';
  end if;
  insert into public.companies (id, name, kind) values (v_c, 'ZZ period close concurrency', 'CORPORATION');
  insert into public.accounts (id, company_id, code, name, type, bs_category, pl_category) values
    (v_cash, v_c, 'ZZ100', 'ZZ cash',     'ASSET',   'CURRENT_ASSETS', null),
    (v_rev,  v_c, 'ZZ700', 'ZZ sales',    'REVENUE', null,             'REVENUE'),
    (v_eq,   v_c, 'ZZ300', 'ZZ retained', 'EQUITY',  'EQUITY',         null);
  update public.companies set carry_forward_account_id = v_eq where id = v_c;
  insert into public.fiscal_periods (id, company_id, name, start_date, end_date) values
    (v_p1, v_c, 'ZZ P1', '2097-01-01', '2097-12-31'),
    (v_p2, v_c, 'ZZ P2', '2098-01-01', '2098-12-31'),
    (v_p3, v_c, 'ZZ P3', '2099-01-01', '2099-12-31');
  v_l := jsonb_build_array(
    jsonb_build_object('side', 'DEBIT',  'account_id', v_cash, 'amount', '100'),
    jsonb_build_object('side', 'CREDIT', 'account_id', v_rev,  'amount', '100'));
  perform public.create_journal_entry(v_p1, '2097-05-01', 'ZZ E1', null, v_l);
  perform public.create_journal_entry(v_p2, '2098-05-01', 'ZZ E2', null, v_l);
  perform public.create_journal_entry(v_p3, '2099-05-01', 'ZZ E3', null, v_l);
end;
$fixture$;
```

psqlでは、A・Bの両方で `\timing on` を実行し、変数を2つ用意した。1つは、P1の仕訳 `ZZ E1` のIDを `\gset` で入れた `:e1`。もう1つは、科目IDを埋め込んだ明細の `:L`（`\set L '[{"side":"DEBIT","account_id":"…b5","amount":"1"},{"side":"CREDIT","account_id":"…b6","amount":"1"}]'`）。シナリオの合間には、確定した期を新しい期から `reopen_fiscal_period` で解除し、追加した期の削除と期間の変更の戻しも行った。

### 結果

「Bの待ち」は、Bの文にpsqlが表示した `時間:` の値。

| # | 接続A（先） | 接続B（後） | Bの待ち | 結果 |
|---|---|---|---:|---|
| C1 | `create_journal_entry`（P1） | `close_fiscal_period`（P1） | 5.5秒 | 成功。P1の仕訳はAの分を含めて2件で確定した |
| C2a | P1の確定 | `create_journal_entry`（P1） | 4.1秒 | `PERIOD_CLOSED`（INSERTのガード） |
| C2b | 同上 | `update_journal_entry`（e1） | 3.8秒 | `PERIOD_CLOSED`。摘要・明細は変わらない |
| C2c | 同上 | `bulk_delete_journal_entries`（e1） | 4.6秒 | `PERIOD_CLOSED`。e1は残り、DELETEの版は0件 |
| C2d | 同上 | `bulk_update_journal_entries`（e1の日付） | 5.4秒 | `PERIOD_CLOSED`。日付は変わらず、BULK_UPDATEの版は0件 |
| C3 | 科目の区分変更 | P1の確定 | 5.9秒 | 成功。区分は変更後の値 |
| C4 | P1の確定 | 同じ科目の区分変更 | 4.0秒 | `ACCOUNT_IN_CLOSED_PERIOD`。区分は変わらない |
| C5a | P1の確定 | P2の確定 | 3.4秒 | 成功。P1・P2とも確定 |
| C5b | P1の確定（rollback） | P2の確定 | 3.4秒 | `PERIOD_CLOSE_PREVIOUS_OPEN`。3期とも未確定 |
| C7a | P1の確定 | P1の末日と重なる期のINSERT | 3.9秒 | `PERIOD_OVERLAPS_CLOSED`（期の追加のガード） |
| C7b | 同上 | P2の開始日を2097-12-01へUPDATE | 3.2秒 | `PERIOD_OVERLAPS_CLOSED`（期間の変更のガード）。開始日は変わらない |
| C8 | P1の内側に重なる期のINSERT | P1の確定 | 3.4秒 | `PERIOD_CLOSE_CHECK_FAILED`（`E5: … ZZ OV`） |
| C9a | P1の終了日のUPDATE | `close_fiscal_period`（P1） | 3.1秒 | デッドロックなしで成功。終了日2097-12-30のまま確定 |
| C9b | 同上 | `closed_at` の直接UPDATE | 3.9秒 | デッドロックなしで成功。メモなしの確定ログを記録 |
| C9c | P1の確定 | P1の終了日のUPDATE | 3.8秒 | `PERIOD_CLOSED_FIELDS`。終了日は変わらない |
| C9d | `closed_at` の直接UPDATE | 同上 | 6.2秒 | `PERIOD_CLOSED_FIELDS`。終了日は変わらない |
| C9e | P1の終了日のUPDATE（rollback） | P1の確定 | 4.5秒 | 成功。終了日は元のまま |
| C10 | P1の確定 → 続けてP2の確定 | P2の終了日のUPDATE | 5.3秒 | Aの2期目の確定が約1.1秒後に `deadlock detected`（40P01）で中断され、BのUPDATEが通った。両方をrollbackし、3期とも未確定・日付は元のまま |

操作の取り違えが2回あったため、そのシナリオはやり直した。上表はやり直した後の結果。

- **C4の1回目**：AがP1を確定したトランザクションのまま、Bと同じ科目の区分変更も実行した。Bは科目の行をロックしたまま会社のadvisoryロックを待ち、Aはその科目の行を待った。そのため約1秒で `deadlock detected` になり、Aが中断された。続けてBの区分変更が通った。これは、確定と科目の変更を1つのトランザクションで続けて行った場合に起こる。C10と同じく、複数の操作を同じトランザクションで扱う場合の制限で、確定・解除をRPC 1回で行う通常の操作では起きない。
- **C9bの1回目**：Aで実行するはずの終了日の変更を、Bが自動コミットで実行した。競合が起きず、確認にならなかった。

片付けはSQL Editorで次の `DO` ブロックを1回実行し、会社・科目・期・確定ログ・仕訳・明細・旧ログ・仕訳履歴の件数がすべて0であることを確認した。

```sql
do $cleanup$
declare
  v_c uuid := '5e690000-0000-4000-8000-0000000000b1';
  r record;
begin
  if not exists (select 1 from public.companies where id = v_c and name = 'ZZ period close concurrency') then
    raise exception 'fixture company not found';
  end if;
  for r in select id from public.fiscal_periods
           where company_id = v_c and closed_at is not null order by start_date desc loop
    update public.fiscal_periods set closed_at = null where id = r.id;
  end loop;
  update public.companies set carry_forward_account_id = null where id = v_c;
  delete from public.journal_entries where company_id = v_c;
  delete from public.journal_entry_logs where before_data->'entry'->>'company_id' = v_c::text;
  delete from public.journal_entry_versions where company_id = v_c;
  delete from public.fiscal_period_close_logs where company_id = v_c;
  delete from public.fiscal_periods where company_id = v_c;
  delete from public.accounts where company_id = v_c;
  delete from public.companies where id = v_c;
end;
$cleanup$;
```

## 手順（C1〜C9 すべて）

以降の SQL は、準備で `\gset` した `:p1`・`:p2`・`:p3` と、次の2つの変数を使う（接続A・Bの両方で）。

```sql
select company_id as c from fiscal_periods where id = :'p1' \gset
select id as cash from accounts where company_id = :'c' and code = '100' \gset
select id as rev  from accounts where company_id = :'c' and code = '700' \gset
select id as e1 from journal_entries where period_id = :'p1' order by created_at limit 1 \gset   -- P1 の仕訳（C2b〜d 用）
```

仕訳の INSERT（`INS1` と呼ぶ。P1 向け）:
```sql
select create_journal_entry(:'p1','2025-05-01','c',null,
  jsonb_build_array(jsonb_build_object('side','DEBIT','account_id',:'cash','amount','1','tax_code',null),
                    jsonb_build_object('side','CREDIT','account_id',:'rev','amount','1','tax_code',null)),null);
```
確定（`CL1`）: `select close_fiscal_period(:'p1','test');`　P2 の確定（`CL2`）: `select close_fiscal_period(:'p2','test');`

各シナリオは「接続A: `begin;` → 『先』を実行（commit しない）／ 接続B: 『後』を実行（止まることを確認）／ 接続A: `commit;`（C5b と C9e は `rollback;`）」。毎回、結果を確認したら次のシナリオの前に状態を戻す（確定した期は `reopen_fiscal_period`、追加した期は削除）。

| # | 接続A（先） | 接続B（後） | 期待 |
|---|---|---|---|
| C1 | `INS1` | `CL1` | Bは待ち、commit 後に成功 |
| C2a | `CL1` | `INS1` | Bは待ち、commit 後 `PERIOD_CLOSED` |
| C2b | `CL1` | `update journal_entries set description='x' where id=:'e1';` | 待ち → `PERIOD_CLOSED` |
| C2c | `CL1` | `delete from journal_entries where id=:'e1';` | 待ち → `PERIOD_CLOSED` |
| C2d | `CL1` | `update journal_entries set date='2025-03-02' where id = any(array[:'e1']::uuid[]);` | 待ち → `PERIOD_CLOSED` |
| C3 | `update accounts set bs_category = case when bs_category='FIXED_ASSETS' then 'CURRENT_ASSETS' else 'FIXED_ASSETS' end where id=:'cash';` | `CL1` | Bは待ち、成功 |
| C4 | `CL1` | 上と同じ科目の区分変更 | 待ち → `ACCOUNT_IN_CLOSED_PERIOD` |
| C5a | `CL1` | `CL2` | Bは待ち、commit 後に成功 |
| C5b | `CL1`（`rollback`） | `CL2` | Bは待ち → `PERIOD_CLOSE_PREVIOUS_OPEN` |
| C7a | `CL1` | `insert into fiscal_periods (company_id,name,start_date,end_date) values (:'c','OV','2025-12-31','2026-01-05');` | 待ち → `PERIOD_OVERLAPS_CLOSED` |
| C7b | `CL1` | `update fiscal_periods set start_date='2025-12-01' where id=:'p2';` | 待ち → `PERIOD_OVERLAPS_CLOSED` |
| C8 | `insert into fiscal_periods (company_id,name,start_date,end_date) values (:'c','OV','2025-06-01','2025-09-30');` | `CL1` | Bは待ち、commit 後 `PERIOD_CLOSE_CHECK_FAILED`（E5） |
| C9a | `update fiscal_periods set end_date='2025-12-30' where id=:'p1';` | `CL1` | **デッドロックなし**。待ち → 成功 |
| C9b | 同上 | `update fiscal_periods set closed_at=now() where id=:'p1';` | 同上 |
| C9c | `CL1` | `update fiscal_periods set end_date='2025-12-30' where id=:'p1';` | 待ち → `PERIOD_CLOSED_FIELDS` |
| C9d | `update fiscal_periods set closed_at=now() where id=:'p1';` | 同上の日付変更 | 待ち → `PERIOD_CLOSED_FIELDS` |
| C9e | 日付変更（`rollback`） | `CL1` | Bは待ち、成功 |
| **C10** | `begin; CL1;`（P1 を確定。**commit せず**、続けて下の `CL2` を実行する） | `begin; update fiscal_periods set end_date='2026-12-30' where id=:'p2';`（P2 の行を持ったまま、会社の advisory ロックを待つ） | **デッドロックする**（`40P01`）。PostgreSQL が片方を中断し、データは壊れない。**1トランザクションで複数期を確定・解除してはいけない**（下記） |

**C10（複数期を同じトランザクションで扱う場合・既知の制限）**: 確定・解除は「期の行 → 会社の advisory ロック」の順で取るが、1つのトランザクションが先に advisory ロックを持ったまま別の期の行を取りにいくと、他のトランザクションの「期の行 → advisory」と循環する。接続Aで P1 の確定後に P2 の確定（`CL2`）を実行すると、Aが P2 の行を待つ側に回り、`deadlock detected` が起きる（ローカルで再現。Aが中断された）。通常の操作（1回の RPC＝1期）では起きない。**確定・解除は1トランザクションにつき1期**とし、将来の一括確定を実装するときにロック設計を見直す。

待ちの確認（別窓）: `select pid, wait_event_type, wait_event, left(query,60) from pg_stat_activity where datname = current_database() and state = 'active';`
デッドロックの有無: Bが `deadlock detected` で失敗しないこと（失敗した場合は、そのシナリオを報告する）。

ローカルでは、同じ表を2接続の自動スクリプト（Aが `begin` → 実行 → 4秒待機 → `commit`、Bが1.5秒後に実行）で実行した。

## C6（pgbench）

ローカルの PostgreSQL 16.15 で実施。書き込みクライアント6 ＋ 確定・解除クライアント1（別の pgbench で実行。確定→50ms→解除→20ms の繰り返し）。
書き込みは作成（RPC）・編集（RPC）・日付の一括 UPDATE・一括 DELETE。各クライアントは**自分の仕訳だけ**を操作する（IDが重ならない）。
「確定済みの期への書き込みの成功」は、**確定の commit 後に開始し、解除の開始前に完了した、行を変更した書き込み**で数える（確定中に待たされて解除後に通った書き込みは含めない。行を変更しない一括 UPDATE／DELETE は除く）。
