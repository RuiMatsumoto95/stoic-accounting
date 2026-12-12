# 仕訳履歴の読み取りRPCを適用する

2026-12-04に試用DBへ適用済み。利用者1人で扱う架空データの試用環境を対象とする。 [ADR-0019](../../docs/40-decisions/ADR-0019-journal-history-view-and-fixed-id.md)

## 適用・検証記録（2026-12-04）

- 利用者が [変更SQL](20261204120000_journal_history_read.sql) を手動適用し、読み取りRPC `search_journal_entry_histories` と `get_journal_entry_history` を追加した。アプリの対象は `main` の `40fe5f6`。
- [テストSQL](20261204120000_journal_history_read.test.sql) は最後の意図的な例外 `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)` で終了し、試験データを取り消した。
- 試用DBの履歴は総4,125版・8,795明細。総版数のうち `BASELINE` は4,104版。
- 利用者は履歴検索、全版表示、履歴CSV、固定ID・入力日時の表示、日記帳の入力を画面確認した。日記帳の行内編集で変更せずに離れたときは版数が増えなかった。実際の訂正で「訂正」版が1つ増えることは2026-12-10に確認した。 [画面確認の記録](../../docs/60-testing/manual-verification.md#仕訳履歴と固定id2026-12-04)・[訂正の確認](../../docs/60-testing/manual-verification.md#試用dbでの残項目の確認2026-12-10)
- 2接続の同時実行と、psqlでの検索所要時間の実測は、2026-12-12に試用DBで行った（[結果](#試用dbでの実施結果2026-12-12)）。ブラウザーのネットワークパネルでの計測は未実施。フェーズBでは独立した検証DBを用意しない方針とし、試験は試用DBで実行した。適用後の定義ダンプとの突合は未確認。今回の `schema.sql` への反映は適用記録のコメント更新。

## 適用手順

1. 試用DBで段階2が適用済みであることを確認する。次の1文を1回ずつ実行する。期待結果は `stage2_ready` が `true` の1行。

   ```sql
   select to_regclass('public.journal_entry_versions') is not null
      and not has_table_privilege('anon', 'public.journal_entries', 'UPDATE') as stage2_ready;
   ```

2. 利用者がSQLを確認した後、SQL Editorで [変更SQL](20261204120000_journal_history_read.sql) のブロック全体を1回で実行する。期待結果はエラーなし。読み取りRPCを2本追加する。
3. [テストSQL](20261204120000_journal_history_read.test.sql) の単一の `DO` ブロック全体を1回で実行する。期待結果は最後の意図的な例外 `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)`。この例外で試験データを取り消す。ほかの例外が出た場合は失敗。
4. 実際の版数と明細数を記録する。次の1文を1回ずつ実行する。期待結果は版数・明細数・BASELINE件数が各1列の1行。

   ```sql
   select count(*) as version_count,
          coalesce(sum(jsonb_array_length(snapshot -> 'lines')), 0) as line_count,
          count(*) filter (where op = 'BASELINE') as baseline_count
   from public.journal_entry_versions;
   ```

5. ブラウザーで、固定ID・日付・伝票番号・摘要での検索、全版の表示とCSV、会社指定の照合を確認する。通常の条件と候補の多い条件の検索所要時間をネットワークパネルで計測し、計測条件と実測値をADRに記録する。適用後の定義ダンプは、既存の `schema.sql` と突合する。
6. 戻す場合は、[ロールバックSQL](20261204120000_journal_history_read_rollback.sql) のブロック全体を1回で実行する。期待結果はエラーなし。読み取りRPCがなくなり、版の記録は継続する。

## 試用DBでの実施結果（2026-12-12）

利用者が試用DB（Supabase・PostgreSQL 17.6）に、psql 17.12の2接続（Session pooler・ポート5432）でつないで、読み取りRPCと書き込みRPCの同時実行（T1〜T4）と、検索の所要時間を確かめた。2接続とも `postgres` ロールで、`read committed`。`statement_timeout` は2分で、バックエンドのプロセスIDは別だった。Aを書き込み、Bを読み取りに使った。待機は、psqlの `\timing on` と、SQL Editorの `pg_stat_activity` で確かめた。

### 現行定義との照合

- 試用DBの `search_journal_entry_histories`・`get_journal_entry_history`・`record_journal_entry_version` の本体（`prosrc`）は、`schema.sql` の本体を改行CRLFにしたものとmd5が一致した。違いは改行コードだけ。読み取り2本は `STABLE SECURITY DEFINER`、`search_path` は `pg_catalog, public, pg_temp`。記録関数は `VOLATILE`・`SECURITY INVOKER`。
- 読み取り2本は行ロックを取らない普通の `SELECT` で、1回の呼び出しは1つのスナップショットで読む。呼び出しをまたぐと別のスナップショットになる。
- 版の採番は、`record_journal_entry_version` が仕訳行を `FOR UPDATE` でロックしてから `max(version_no) + 1` で行う。`update_journal_entry`、`bulk_update_journal_entries`、`bulk_delete_journal_entries` は、版を記録する前に仕訳行のロックを取る。ロックはコミットまで続くので、同じ仕訳の版はコミット順に番号が増え、小さい番号が後からコミットされることはない。
- `journal_entry_versions` の索引は主キー `(entry_id, version_no)` だけ。`company_id` の索引と、`journal_entries` への外部キーはない。仕訳を削除しても版は残る。
- 全版の取得（`get_journal_entry_history`）は `p_after_version_no` による続きの取得で、上限は500件（アプリは200件ずつ、空のページまで読む）。検索（`search_journal_entry_histories`）は最新版の `recorded_at` の降順と `entry_id` で並べ、`p_offset` で送る。上限は200件（アプリは50件）。

### 2接続の結果

試験データは、SQL Editorで固定ID（会社 `5e690000-0000-4000-8000-000000000109`、科目 `…0110`・`…0111`、期 `…0112`）と英字の名前で作った。仕訳Xは `create_journal_entry` で作成した後に `update_journal_entry` を4回実行して5版、仕訳Y・Dは1版ずつとした。psqlでは、仕訳のIDを伝票番号（1〜3）から `\gset` で `:x`・`:y`・`:d` に入れ、明細は英字とUUIDだけのJSONを `:lines` に入れた。

| 手順 | 結果 |
|---|---|
| T1 A：`begin` → Xを訂正（`ZZ HX uncommitted`、未コミット） | A自身では6版目が見えた |
| T1 B：Xの全版・キーワード検索 | 待機せずに13.6 ms・57 msで返った。版は1〜5だけで、検索の版数も5。`pg_stat_activity` のAは `idle in transaction`（`Client`／`ClientRead`）で、`Lock` の待ちはなかった |
| T1 A：`commit` → B：全版 | 6版目が見えた |
| T2 B：2件ずつ続きを取得する途中で、Aが7版目を自動コミット、8版目を未コミットで追加 | 1・2 → 3・4 → 5・6 → 7 → 0行。未コミットの8版目は出ず、待機もなかった |
| T2 A：`commit` → B：7の続き | 8版目が返った。全版は8件・重複なし・1〜8 |
| T3 A：`begin` → `bulk_delete_journal_entries` でDを削除（未コミット） | 空の行1つ |
| T3 B：Dの全版・仕訳の件数・検索 | 版は `1 CREATE`（明細2行）だけ、仕訳は1件、検索は `CREATE`。全版は26 ms、検索は1,392 msだった |
| T3 A：`commit` → B | 版は `1 CREATE`・`2 DELETE`（どちらも明細2行）、仕訳は0件、検索は版数2・`DELETE` で出た |
| T3R 同じ状況（Yの削除を未コミット）で検索を再実行し、`rollback` | 45 msで返った。Yの版数は2のまま |
| T4 B：1件ずつoffsetで検索する途中で、AがYを訂正（自動コミット） | D → D → X。Dが重複し、Yは出なかった。訂正後の一括の検索ではY・D・Xの順、`total_count` は3 |

- 読み取りは、書き込みが未コミットの間も待機せず、未コミットの版は見えなかった。
- 全版の続きの取得では、途中で版が追加されても抜けや重複はなかった。未コミットの版が残っている間に読み終えると、その版は結果に含まれない（その時点でコミット済みの版を読む動作どおり）。
- 削除済みの仕訳は、DELETE版を含めて全版と検索に残る。
- 検索のoffset方式のページ送りは、ページをまたいで並びが変わると、重複や抜けが起きる。各呼び出しの中の結果と `total_count` は、その時点で一貫している。仕様上の性質として記録し、変更はしていない。
- T3の検索の1,392 msは、T3Rでは再現しなかった。その時の `pg_stat_activity` は見ておらず、原因は特定していない。読み取りRPCはロックを取らず、同じ間に実行した全版の取得と件数の確認はすぐに返った。

### 検索の所要時間

版の最も多い会社（6,338版・6,337仕訳・取引日2026-04-01〜2027-03-28）で、Bから計った。試用DB全体の版は11,662件、表のサイズは18 MB。画面に50行を出さないように、`count(*)` と `max(total_count)` だけを返した。関数の中の処理は同じ。ネットワークを含むpsqlの `\timing` の値で、アプリのPostgREST経由の時間ではない。

| 条件 | 件数（`total_count`） | 時間 |
|---|---:|---|
| M1 会社全体（取引日 1900-01-01〜2999-12-31） | 6,337 | 216 ms・454 ms |
| M2 1か月（2026-06） | 445 | 21 ms・27 ms |
| M3a 一致しないキーワード | 0 | 25 ms |
| M3b 件数の多いキーワード（最も多い摘要の先頭2文字。日本語のため `\gset` で渡し、表示していない） | 3,204 | 315 ms・65 ms |
| M4 伝票番号1 | 1 | 14 ms |
| M5 固定ID | 1 | 10 ms |
| M6 会社全体でoffset 6,287 | 6,337 | 81 ms・77 ms |
| M7 全版の取得（2版） | 2 | 9 ms |

- 各条件を1回または2回計った。3回目は計っていない。M1とM3bは回ごとに2倍以上の差があった。
- M1の条件で関数の中の問い合わせを直接 `EXPLAIN (ANALYZE, BUFFERS)` にかけると、`Execution Time` は73.5 ms（`Planning Time` 0.3 ms）だった。
  - 表全体を Seq Scan で読み（2,143ページ、共有バッファーにすべてあり、10 ms）、ほかの会社の5,336行を捨てている。
  - 件数の見積もりは32行で、実際は6,338行だった。条件がJSONの式のため、統計を使えない。
  - 条件に合った仕訳ごとに主キーの索引で版を読み直している（6,337回）。
  - `count(*) over ()` が `snapshot` を含む6,337行を抱えるため、一時ファイルを使った（`temp read=1826 written=998`）。
- 現行の件数では、どの条件も0.5秒未満だった。改善の候補は、`latest` の段階で `snapshot` を持ち回らないことと、`company_id` を含む索引。今回は変更していない。
- ブラウザーのネットワークパネルでの計測（手順5）は未実施。

### 片付け

psqlの2接続を終了し、SQL Editorで次のブロック全体を1回で実行した。仕訳・旧ログ・仕訳履歴・期・科目・会社の順に削除した（明細は仕訳の削除に連鎖する）。その後、会社・科目・期・仕訳・明細・旧ログ・仕訳履歴の件数がすべて0であることを確認した。

```sql
do $cleanup$
declare
  v_c uuid := '5e690000-0000-4000-8000-000000000109';
begin
  if not exists (select 1 from public.companies where id = v_c and name = 'ZZ journal history read concurrency') then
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
