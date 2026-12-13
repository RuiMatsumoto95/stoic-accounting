# 処理期限後入力のブラウザー受入と後片付け

試用DBで利用者が実施する。実施結果は操作・ブラウザー・日本語入力環境・期待結果との一致だけを記録する。試用DBの接続情報、固定ID、会社ID、CSV本体は共有しない。SQL Editorでの直接操作は架空の専用会社・期だけに限定し、通常経路の確認から区別する。

## A. 通常操作と期限後抽出

1. **架空の専用会社を用意する。** 未使用の会社名 `Phase3 処理期限検証 A` と `Phase3 処理期限検証 B` を法人として作り、日本時間の今日と7日前を含む未確定期を各社に1つ用意する。A社の設定で未設定を確認し、日次・猶予0で今日を指定すると適用開始日の理由が表示されることを確認する。明日を指定して保存し、続けてそれより後の日を保存する。期待結果は2行が新しい順に表示され、保存成功時に通知が出ること。次に、2件の成功と当日指定の結果を伝える。
2. **日次設定を過去から有効にする試験用データを用意する。** 待ち時間を避けるため、この段階だけSQL Editorの `postgres` ロールで直接INSERTし、保存RPCの適用開始日の制約を迂回する。既存の会社・期を使わない。SQL 1で確認したA社とその期のUUIDをSQL 2へ入力する。期待結果は日本時間の3日前から日次・猶予0が有効になること。次に、追加行数と直接INSERTを使ったことを伝える。
3. **期限後と期限内を比較する。** A社の日記帳に、取引日が日本時間の2日前の架空仕訳 `PHASE3-LATE` と、登録当日の架空仕訳 `PHASE3-ONTIME` を通常操作で登録する。 `PHASE3-LATE` の取引日だけを当日に訂正する。期限後検索では当初の取引日・入力日時・2日前の処理期限が保たれ、当日付で最初から登録した比較仕訳は抽出されない。現行取引日を2日前に絞ると訂正済みの行も抽出から外れる。次に、日付条件を外したときと付けたときの件数、補足で確認した期限を伝える。
4. **削除前に出力を比べる。** 日付範囲を解除した同じ期限後検索で一覧・印刷・PDF・CSVを開く。期待結果は固定IDの件数・集合と、対応する各処理期限が一致すること。件数は明細行数から算出せず、複合仕訳も固定IDごとに1件とする。通常表示に戻したCSVは従来の列構成。次に、媒体ごとの件数と、固定ID・処理期限が一致したかを伝える。
5. **削除後に当初版から辿る。** `PHASE3-LATE` を日記帳から通常操作で削除し、仕訳履歴では固定IDを入力せず、2日前の取引日の範囲を指定する。候補を開いて当初の取引日・入力日時と、A社の設定履歴から求めた処理期限を照合する。期待結果は日記帳の期限後検索から消え、履歴では当初の期限後入力を確認できること。次に、候補から当初版を開けたかを伝える。
6. **未設定の集計を確認する。** B社の設定を空のままにし、一件の架空仕訳 `PHASE3-UNCONFIGURED` を登録する。期限後検索を行うと「期限後 0件」「対象外 1件」「処理サイクル未設定」が出る。次に、件数と未設定の表示を伝える。
7. **設定画面のキー操作を確認する。** 設定画面の入力欄で、日本語入力の確定・キャンセル、Tabでの移動、選択項目や保存ボタンのEnter操作を試す。入力中の変換確定で意図しない保存が起きないことを確認する。次に、ブラウザー・日本語入力環境と操作の結果を伝える。

### SQL 1. 試験専用の会社・期を確認する

この1文を1回ずつ実行する。期待結果はA・Bの架空会社それぞれ1行で、今日と7日前が同じ未確定期に含まれること。会社・期のUUIDは手元に控え、報告には転載しない。次に、各社1行ずつだったかを伝える。

```sql
select c.name, c.id as company_id, p.id as period_id
from public.companies c
join public.fiscal_periods p on p.company_id = c.id
where c.name in ('Phase3 処理期限検証 A', 'Phase3 処理期限検証 B')
  and p.closed_at is null
  and (clock_timestamp() at time zone 'Asia/Tokyo')::date between p.start_date and p.end_date
  and (clock_timestamp() at time zone 'Asia/Tokyo')::date - 7 between p.start_date and p.end_date
order by c.name;
```

### SQL 2. A社の架空の過去設定を追加する

`<A会社UUID>` と `<A期UUID>` を手元の値に置き換え、この1文を1回ずつ実行する。期待結果は追加された適用開始日が1行。0行なら会社・期・将来設定2件の前提を再確認する。次に、直接INSERTで1行追加できたかを伝える。

```sql
with test_clock as (
  select (clock_timestamp() at time zone 'Asia/Tokyo')::date as today
)
insert into public.company_entry_cycles
  (company_id, company_kind, effective_from, cycle, deadline_rule, grace_days)
select c.id, c.kind, t.today - 3, 'DAILY', 'CYCLE_END_PLUS_DAYS', 0
from public.companies c
join public.fiscal_periods p on p.company_id = c.id
cross join test_clock t
where c.id = '<A会社UUID>'::uuid and c.name = 'Phase3 処理期限検証 A'
  and p.id = '<A期UUID>'::uuid and p.closed_at is null
  and t.today between p.start_date and p.end_date and t.today - 3 between p.start_date and p.end_date
  and (select count(*) from public.company_entry_cycles s where s.company_id = c.id) = 2
  and (select count(*) from public.company_entry_cycles s where s.company_id = c.id and s.effective_from > t.today) = 2
returning effective_from;
```

## B. 当初版が欠ける架空データ

A社で、取引日が適用開始日以降かつ登録当日より前の `PHASE3-NO-ORIGIN` を新規登録する。日付・摘要の訂正はせず、一覧の固定IDを手元に控える。以下のSQLで対象を確認してから、`postgres` ロールで架空の当初版1件を削除する。アプリ用ロールに履歴表の直接書き込み権限はない。

### SQL 3. 削除する架空の当初版を確認する

この1文を1回ずつ実行する。期待結果は `create_versions = 1`・`all_versions = 1`。次に、削除前の集計が一致したかを伝える。

```sql
select count(*) filter (where v.version_no = 1 and v.op = 'CREATE') as create_versions,
       count(*) as all_versions
from public.journal_entry_versions v
join public.journal_entries e on (e.id, e.company_id, e.period_id) = (v.entry_id, v.company_id, v.period_id)
join public.companies c on c.id = e.company_id
where c.name = 'Phase3 処理期限検証 A' and e.company_id = '<A会社UUID>'::uuid
  and e.period_id = '<A期UUID>'::uuid and e.id = '<架空仕訳UUID>'::uuid
  and e.description = 'PHASE3-NO-ORIGIN';
```

### SQL 4. 架空の当初版1件を削除する

この1文を1回ずつ実行する。期待結果は `deleted_versions = 1`。日記帳を再取得して期限後検索を行うと、当該仕訳は出力に出ず「判定不能（当初版なし）」に1件加わる。次に、直接DELETEを使ったことと理由別集計の結果を伝える。

```sql
with deleted as (
  delete from public.journal_entry_versions v
  using public.journal_entries e, public.companies c, public.fiscal_periods p
  where (e.id, e.company_id, e.period_id) = (v.entry_id, v.company_id, v.period_id)
    and c.id = e.company_id and c.name = 'Phase3 処理期限検証 A'
    and (p.id, p.company_id) = (e.period_id, e.company_id) and p.closed_at is null
    and e.company_id = '<A会社UUID>'::uuid and e.period_id = '<A期UUID>'::uuid
    and e.id = '<架空仕訳UUID>'::uuid and e.description = 'PHASE3-NO-ORIGIN'
    and v.version_no = 1 and v.op = 'CREATE'
    and not exists (
      select 1 from public.journal_entry_versions other
      where other.entry_id = v.entry_id and other.version_no <> v.version_no
    )
  returning 1
)
select count(*) as deleted_versions from deleted;
```

入力日時が不明な状態は自動テストで確認する。実機での再現のために入力日時の保護を変更する手順は設けない。

## C. 固定日時の自動テスト

3月31日付を5月1日（JST）に登録し、現行取引日を4月へ訂正した架空データで、期限4月30日・期限後の判定を確認する。現行取引日を3月で検索すると除外される。 [自動テスト](../__tests__/journal-full-output.test.ts)

## 後片付け

対象はA・Bの専用会社・期と、手順で指定した架空の摘要だけ。SQL 5で両社の件数を確認し、現行仕訳はSQL 6の通常の削除RPCで片付ける。続いてSQL 7で架空の版だけを、SQL 8でA社の明示した設定3行だけを削除する。会社と会計期は残す。各SQLを実行する前に、会社名、UUID、期、摘要、件数を照合する。

### SQL 5. 後片付けの件数を確認する

`<検証会社名>` にAまたはBの会社名を指定する。各社についてこの1文を1回ずつ実行する。期待結果は対象の会社・期が1行で、件数が自分の試験手順と一致すること。次に、件数だけを伝える。SQL 6の後も同じSELECTで現行仕訳が0件になったことと、版の削除予定件数を確認する。

```sql
with target as (
  select c.id as company_id, p.id as period_id
  from public.companies c join public.fiscal_periods p on p.company_id = c.id
  where c.id = '<検証会社UUID>'::uuid and p.id = '<検証期UUID>'::uuid and p.closed_at is null
    and c.name = '<検証会社名>' and c.name in ('Phase3 処理期限検証 A', 'Phase3 処理期限検証 B')
)
select
  (select count(*) from public.journal_entries e where (e.company_id, e.period_id) = (t.company_id, t.period_id)
    and e.description in ('PHASE3-LATE', 'PHASE3-ONTIME', 'PHASE3-NO-ORIGIN', 'PHASE3-UNCONFIGURED')) as entries,
  (select count(*) from public.journal_entry_versions v where (v.company_id, v.period_id) = (t.company_id, t.period_id)
    and v.snapshot -> 'entry' ->> 'description' in ('PHASE3-LATE', 'PHASE3-ONTIME', 'PHASE3-NO-ORIGIN', 'PHASE3-UNCONFIGURED')) as versions,
  (select count(*) from public.company_entry_cycles s where s.company_id = t.company_id) as settings
from target t;
```

### SQL 6. 残った架空の仕訳を削除する

各社についてこの1文を1回ずつ実行する。期待結果は、残っている架空仕訳だけが通常の削除RPCで削除されること。対象0件なら呼ばれない。SQL 5の再確認後、次に、削除した仕訳の件数だけを伝える。

```sql
select public.bulk_delete_journal_entries(e.company_id, array_agg(e.id order by e.id))
from public.journal_entries e
join public.companies c on c.id = e.company_id
join public.fiscal_periods p on (p.id, p.company_id) = (e.period_id, e.company_id)
where c.id = '<検証会社UUID>'::uuid and p.id = '<検証期UUID>'::uuid and p.closed_at is null
  and c.name = '<検証会社名>' and c.name in ('Phase3 処理期限検証 A', 'Phase3 処理期限検証 B')
  and e.description in ('PHASE3-LATE', 'PHASE3-ONTIME', 'PHASE3-NO-ORIGIN', 'PHASE3-UNCONFIGURED')
group by e.company_id;
```

### SQL 7. 架空の履歴を削除する

各社についてこの1文を1回ずつ実行する。期待結果は、SQL 5で再確認した版の数と `deleted_versions` が一致すること。次に、直接DELETEの件数を伝える。

```sql
with deleted as (
  delete from public.journal_entry_versions v
  using public.companies c, public.fiscal_periods p
  where c.id = v.company_id and (p.id, p.company_id) = (v.period_id, v.company_id)
    and c.id = '<検証会社UUID>'::uuid and p.id = '<検証期UUID>'::uuid and p.closed_at is null
    and c.name = '<検証会社名>' and c.name in ('Phase3 処理期限検証 A', 'Phase3 処理期限検証 B')
    and v.snapshot -> 'entry' ->> 'description' in ('PHASE3-LATE', 'PHASE3-ONTIME', 'PHASE3-NO-ORIGIN', 'PHASE3-UNCONFIGURED')
    and not exists (select 1 from public.journal_entries e where e.id = v.entry_id)
  returning 1
)
select count(*) as deleted_versions from deleted;
```

### SQL 8. A社の架空の設定を削除する

日付のプレースホルダーは、A社の設定履歴で確認した直接INSERTの1日と画面保存の2日を指定する。この1文を1回ずつ実行する。期待結果は `deleted_settings = 3`。SQL 5を再実行し、A・Bとも今回の件数が0であることを確認する。次に、直接DELETEの件数と後片付けの結果を伝える。

```sql
with deleted as (
  delete from public.company_entry_cycles s
  using public.companies c, public.fiscal_periods p
  where c.id = s.company_id and p.company_id = s.company_id and p.closed_at is null
    and c.name = 'Phase3 処理期限検証 A' and c.id = '<A会社UUID>'::uuid and p.id = '<A期UUID>'::uuid
    and s.cycle = 'DAILY' and s.deadline_rule = 'CYCLE_END_PLUS_DAYS' and s.grace_days = 0
    and s.effective_from in ('<過去開始日>'::date, '<画面保存日1>'::date, '<画面保存日2>'::date)
    and (select count(*) from public.company_entry_cycles only_test where only_test.company_id = c.id) = 3
    and not exists (select 1 from public.journal_entries e where e.company_id = c.id)
    and not exists (select 1 from public.journal_entry_versions v where v.company_id = c.id)
  returning 1
)
select count(*) as deleted_settings from deleted;
```

直接INSERT・DELETEで作った状態は、通常操作の確認、フェーズ2の適用手順、SQLテストの結果とは分けて記録する。

## 利用者の実機確認の結果（2026-12-13）

Chrome・日本語入力（IME。種類は報告なし）、試用DBに接続したローカル起動のアプリ。利用者の報告に基づく。報告は各手順の期待結果との一致で、画面の内容は私は一部（設定履歴、日記帳の一覧、期限後検索の件数表示）をスクリーンショットで見た。

| 手順 | 結果 |
| --- | --- |
| A-1 設定画面 | 架空会社A・Bを作成。設定の保存は明日・明後日で成功し、新しい順に2行が並んだ。当日指定の拒否は、利用者が期待どおりと報告した（画面は私は未確認）。 |
| A-2 直接INSERT | SQL 1でA・B各1行を確認し、SQL 2で日次・猶予0・3日前開始の設定を**直接INSERT**で1行追加した（保存RPCの適用開始日の制約は迂回）。設定履歴は3行になった。 |
| A-3 登録と期限後検索 | 取引日が2日前の `PHASE3-LATE` と当日の `PHASE3-ONTIME` を登録し、`PHASE3-LATE` の取引日だけを当日に訂正した。期限後検索で `PHASE3-LATE` だけが抽出され、当初の取引日・処理期限の補足が出た。現行取引日で2日前に絞ると抽出から外れた。 |
| A-4 出力の照合 | 一覧・印刷・PDF・CSVで、固定ID・件数・処理期限が一致したと報告を受けた。通常表示のCSVは従来の列構成。 |
| A-5 削除後の履歴確認 | `PHASE3-LATE` を通常の削除操作で削除し、仕訳履歴で固定IDを入力せず当初の取引日の範囲から候補を開いて、当初版と訂正・削除の版を確認し、設定履歴から期限後入力だったと照合できた。 |
| A-6 未設定の会社 | B社で設定が空のまま架空仕訳を登録し、期限後検索で未設定の集計表示を確認した。A社の履歴が混ざらなかった。 |
| A-7 設定画面の操作 | Chrome・日本語入力で、Tab・Shift+Tab、選択項目の操作、日本語入力の変換確定・取消、保存ボタンの操作が期待どおりで、意図しない保存はなく、履歴の行数も変わらなかった。 |
| B 当初版なし | `PHASE3-NO-ORIGIN` を登録し、`postgres` ロールの**直接DELETE**で `CREATE` の版1件だけを削除した（`deleted_versions = 1`）。期限後には出ず、集計は「期限後 0件／判定不能（当初版なし）1件／判定不能（入力日時が不明）0件／対象外 0件」だった（スクリーンショットで確認）。 |
| C 自動テスト | 3月31日→5月1日の例は固定日時の自動テストで確認した。ブラウザー確認の代わりではない。 |

後片付けは、上のSQL 5〜8の代わりに次の方法で行った。残りの3件の架空仕訳（`PHASE3-ONTIME`・`PHASE3-NO-ORIGIN`・B社の `PHASE3-UNCONFIGURED`）を日記帳の通常の削除操作で削除し、A社の設定3行は `postgres` ロールで、3行ちょうどのときだけ削除する1文により**直接DELETE**した（`deleted_settings = 3`、設定画面は未設定に戻った）。通常の削除で記録された版と、直接DELETEしなかった架空の版は履歴として残っている。架空の会社A・Bと会計期も残した。

直接INSERT・DELETEを使った状態（A-2の設定、Bの当初版なし）は、通常操作の確認、フェーズ2の適用手順、SQLテストの結果とは区別する。

未確認：入力日時が不明の状態の実機再現（自動テストのみ）、`lateEntry` 検索の性能、大量データ、実環境の同時実行、Edge・Google日本語入力、日本語入力の種類の特定、印刷・PDFの画面の目視（利用者の報告は件数・固定ID・処理期限の一致のみ）。

## フェーズ3のローカル検証

2026-12-13、Windows・Node.js 24.14.1・npm 11.11.0・Next.js 16.4.6 で実行。

| 確認 | 結果 |
| --- | --- |
| `npm test` | 79ファイル、1,683件が成功。Supabase応答は差し替え、PDFはローカルで生成して固定IDと期限の対応を照合した。 |
| `npm run typecheck` | 成功。 |
| `npm run build` | 初回はサンドボックスでTurbopackのジャンクション作成が拒否された。ダミーのループバックURLを指定し、サンドボックス外で再実行して成功した。 |
| `node scripts/check-docs.mjs` | 76ファイルを検査し、終了コード0。 |
| `node scripts/check-docs.mjs --drift` | 終了コード0。既存コミットに対する差分候補60件。今回の未コミット差分は検査対象外。関連文書の `verified` は変更がコミットに入った時点で更新する。 |

試用DBのPostgREST経由の動作、ブラウザーと印刷・PDFの目視、一括取得の性能、実環境の同時実行、Edge・Google日本語入力は確認待ち。上のSQLは利用者が専用の架空データで実行する手順として用意した。
