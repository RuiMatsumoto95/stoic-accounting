# CSV取込RPCの性能改善を適用する

フェーズEと摘要の修正SQLを適用済みの試用DBが対象。試用DBへの適用とブラウザーでの再計測は未実施。

公開RPC `stage_csv_import` と `import_staging_entries` の呼び出し権限は `anon`・`authenticated`。`PUBLIC` と `service_role` に `EXECUTE` を付与しない。内部関数 `register_csv_import_entries` は所有者の実行経路から呼び、これらのロールには付与しない。バッチ登録、仕訳・明細、照合、履歴、版はそれぞれのRPCのトランザクション内で確定する。バッチ → 中間行の `FOR UPDATE` → 採番ロック → 仕訳の順を維持する。

## SQL Editorでの適用と確認

1. 次の1文を **1回実行する**。`anon` は `statement_timeout=3s`、`authenticated` と `authenticator` は `statement_timeout=8s` が期待値。値は適用前後で維持する。

   ```sql
   select rolname, setting
   from pg_roles cross join lateral unnest(rolconfig) as config(setting)
   where rolname in ('anon', 'authenticated', 'authenticator') and setting like 'statement_timeout=%'
   order by rolname;
   ```

2. [変更SQL](20261206150000_csv_import_rpc_performance.sql)の **ブロック全体を1回で実行する**。期待結果は `COMMIT`。索引作成は中間表への書き込みと競合するため、CSV取込が進行していない時間帯に適用する。

3. 次の1文を **1回実行する**。期待結果は `t`。複合仕訳の取得用索引が作成されていることを確認する。

   ```sql
   select to_regclass('public.import_staging_csv_import_batch_group_idx') is not null as group_index_exists;
   ```

4. [性能改善のテストSQL](20261206150000_csv_import_rpc_performance.test.sql)の **単一のDOブロック全体を1回で実行する**。期待結果は `TEST RESULT: ALL PASSED (CSV import RPC performance)`。最後の意図的な例外で確認データを取り消す。

5. [フェーズEの回帰テストSQL](20261205120000_csv_import_trace.test.sql)の **単一のDOブロック全体を1回で実行する**。期待結果は `TEST RESULT: ALL PASSED (phase E CSV import trace)`。最後の意図的な例外で確認データを取り消す。

6. 手順1の1文を **1回実行する**。期待結果は手順1と同じ3件。

## 試用DBでの再計測

1. 計測専用の会社と未確定の会計期を用意する。既存仕訳のない会計期を使い、同じCSVの取込済みハッシュがない会社を選ぶ。ハッシュによる再取込判定は会社単位なので、会計期だけを変えると同じ会社の取込履歴に当たることがある。繰り返し測る場合も、初回と同じ条件になる計測用の会社・期を使う。
2. Webpack本番ビルド、Chromeシークレットウィンドウ、試用DBで、E-6と同じ1,200仕訳・中間表1,599行の架空CSVを読み込む。CSVの日付が計測先の会計期に含まれることを確認する。
3. DevToolsのPerformanceを記録し、CSVをアップロードして確認一覧から本登録する。登録結果を確認したら記録を止め、Timingsの `csv-import:staging-rpc` と `csv-import:register-rpc`、登録仕訳件数、成否を控える。失敗時はレスポンスのエラーコードも控える。CSVの内容や認証情報は記録に含めない。
4. 試用DBの複数回の結果を記録し、通常条件で3秒までの余裕を確認する。適用日、SQLテストとブラウザー確認の結果を適用履歴に追記し、試用DBから `supabase/schema.sql` を採取する。 [E-6の変更後の計測](../../docs/60-testing/manual-verification.md#e-6の変更後の計測)・[定義ダンプの収録手順](../../docs/50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)

## ローカルの比較結果

Windowsの隔離DBに現行の定義ダンプを復元し、PostgreSQL 17.11で `SET ROLE anon` の接続から実行した。各試行で新しい会社と会計期を使い、約3分の1を2明細の複合仕訳とした。下表はローカルpsqlの自動コミットによる各3回の中央値（ms）。ファイル解析やHTTP経由の待ち時間は含まない。3秒を超えるケースも比較するため、表の計測ではローカル接続の制限を設けなかった。

| 仕訳数 | 中間行数 | 中間表RPC 前 → 後 | 本登録RPC 前 → 後 |
| ---: | ---: | ---: | ---: |
| 1,200 | 1,599 | 420 → 377 | 1,768 → 819 |
| 3,000 | 3,999 | 793 → 763 | 11,556 → 1,975 |
| 5,000 | 6,666 | 1,173 → 631 | 11,627 → 5,461 |

変更前は別の隔離DBで `clock_timestamp()` を挿入して関数内の区間を計測した。採番ロック取得後の各仕訳の採番を「採番」に、仕訳・明細とトリガーおよび版の記録を「仕訳保存」に含めた。「遅延制約」はRPCの後、同じトランザクションで `SET CONSTRAINTS ALL IMMEDIATE` を実行した時間。表の関数内区間には外側のロック取得、照合の集計、バッチ確定は含まない。計測コードは変更SQLに含めていない。

| 仕訳数 | 中間行・摘要取得 | 検証・明細組立 | 採番 | 仕訳保存 | 照合行の挿入 | 遅延制約 | 制約確認後のコミット |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,200 | 964 | 287 | 95 | 1,336 | 317 | 117 | 3 |
| 3,000 | 1,812 | 351 | 104 | 1,781 | 407 | 150 | 5 |
| 5,000 | 5,257 | 755 | 213 | 3,516 | 786 | 463 | 4 |

中間行取得を主キーと複合仕訳用索引の経路に分け、摘要は取得した明細から選ぶ。採番はバッチで最初の番号を確定してから、同じロック下で表示順に進める。例外ブロックをまとめることで、失敗した行番号を維持しながら仕訳ごとのサブトランザクションを省く。中間表RPCは元行番号の検査と件数集計を同じ走査で行う。

**上限の暫定案は1ファイル1,200仕訳。** ローカル接続に3秒の制限を設定した追加3回は、中間表RPCが677〜730 ms、本登録RPCが740〜1,176 msで全回成功した。3,000仕訳では制限なしでも本登録が最大2,388 ms、5,000仕訳では中央値が3秒を超えた。試用DBでの反復測定と、複合明細が多い場合の所要時間を見て値を決定する。アプリに上限による拒否は実装していない。

## ロールバック

1. [ロールバックSQL](20261206150000_csv_import_rpc_performance_rollback.sql)の **ブロック全体を1回で実行する**。期待結果は `COMMIT`。変更前の関数と実行権限に戻り、追加索引が削除される。
2. [フェーズEの回帰テストSQL](20261205120000_csv_import_trace.test.sql)の **単一のDOブロック全体を1回で実行する**。期待結果は `TEST RESULT: ALL PASSED (phase E CSV import trace)`。

隔離DBでは、ロールバック後の両関数の定義・権限を変更前と照合し、追加索引が消えたこととフェーズEの回帰テストの通過を確認した。
