# 仕訳履歴の読み取りRPCを適用する

状態は試用DBへ適用予定。利用者1人で扱う架空データの試用環境を対象とする。 [ADR-0019](../../docs/40-decisions/ADR-0019-journal-history-view-and-fixed-id.md)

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

5. ブラウザーで、固定ID・日付・伝票番号・摘要での検索、全版の表示とCSV、会社指定の照合を確認する。件数を記録した時点で、通常の条件と候補の多い条件の検索所要時間をネットワークパネルで計測し、ADRの見積りを実測に更新する。適用後の定義をダンプし、`schema.sql` と仕様の適用予定の表記を更新する。
6. 戻す場合は、[ロールバックSQL](20261204120000_journal_history_read_rollback.sql) のブロック全体を1回で実行する。期待結果はエラーなし。読み取りRPCがなくなり、版の記録は継続する。
