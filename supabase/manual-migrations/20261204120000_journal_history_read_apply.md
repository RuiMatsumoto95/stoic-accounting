# 仕訳履歴の読み取りRPCを適用する

2026-12-04に試用DBへ適用済み。利用者1人で扱う架空データの試用環境を対象とする。 [ADR-0019](../../docs/40-decisions/ADR-0019-journal-history-view-and-fixed-id.md)

## 適用・検証記録（2026-12-04）

- 利用者が [変更SQL](20261204120000_journal_history_read.sql) を手動適用し、読み取りRPC `search_journal_entry_histories` と `get_journal_entry_history` を追加した。アプリの対象は `main` の `40fe5f6`。
- [テストSQL](20261204120000_journal_history_read.test.sql) は最後の意図的な例外 `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)` で終了し、試験データを取り消した。
- 試用DBの履歴は総4,125版・8,795明細。総版数のうち `BASELINE` は4,104版。
- 利用者は履歴検索、全版表示、履歴CSV、固定ID・入力日時の表示、日記帳の入力を画面確認した。日記帳の行内編集で変更せずに離れたときは版数が増えなかった。実際の訂正で「訂正」版が1つ増えることは2026-12-10に確認した。 [画面確認の記録](../../docs/60-testing/manual-verification.md#仕訳履歴と固定id2026-12-04)・[訂正の確認](../../docs/60-testing/manual-verification.md#試用dbでの残項目の確認2026-12-10)
- 検索所要時間の実測と、2接続の同時実行は未実施。フェーズBでは独立した検証DBを用意しない方針とし、試験は試用DBで実行した。適用後の定義ダンプとの突合は未確認。今回の `schema.sql` への反映は適用記録のコメント更新。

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
