# 大量CSV取込の分割送信（ADR-0021 段階1）

2026-12-06に隔離したローカルDBで検証した。試用DBへの適用は利用者が行う。変更SQLを先に適用し、RPCの確認後にアプリを切り替える。切り替えまでは旧アプリの `stage_csv_import` が使える。

## 1. SQL Editorでの適用と確認

1. **前提確認のSQLを1回だけ実行する。** 期待結果は、実行ロールが `postgres`、分離レベルが `read committed`、`旧RPCあり` と `内部表なし` が両方 `true`。

   ```sql
   select current_user, current_setting('transaction_isolation') as isolation,
     to_regprocedure('public.stage_csv_import(uuid,uuid,uuid,text,integer,integer[],jsonb,uuid)') is not null as "旧RPCあり",
     to_regclass('public.csv_import_uploads') is null as "内部表なし";
   ```

2. **[変更SQL](20261206222500_csv_import_chunked_upload.sql)のブロック全体を1回で実行する。** 期待結果は `COMMIT`。3つの内部表、5つの公開RPC、1つの内部関数を追加し、PostgRESTのスキーマ再読込を通知する。

3. **既定権限と内部表の実効権限を照合するSQLを1回だけ実行する。** 期待結果は3表×3ロールの9行で、`rls` がすべて `true`、`can_access` がすべて `false`。`owner_defaults` は表所有者に設定された公開スキーマまたは全スキーマの既定ACLで、適用環境により異なる。

   ```sql
   select c.relname, role_name, c.relrowsecurity as rls,
     (select array_agg(d.defaclacl::text order by d.defaclnamespace)
      from pg_catalog.pg_default_acl d where d.defaclrole = c.relowner
        and d.defaclobjtype = 'r' and d.defaclnamespace in (0, c.relnamespace)) as owner_defaults,
     pg_catalog.has_table_privilege(role_name, c.oid,
       'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN') as can_access
   from pg_catalog.pg_class c cross join unnest(array['anon','authenticated','service_role']) as roles(role_name)
   where c.relnamespace = 'public'::regnamespace
     and c.relname in ('csv_import_uploads','csv_import_upload_chunks','csv_import_upload_rows')
   order by c.relname, role_name;
   ```

4. **[検証SQL](20261206222500_csv_import_chunked_upload.test.sql)の単一のDOブロック全体を1回で実行する。** 期待結果は `TEST RESULT: ALL PASSED (CSV import chunked upload)`。最後の意図的な例外で架空の検証データをすべて取り消す。これ以外の例外が返ったときはアプリ切り替えを止める。

5. アプリを切り替える。架空の少量CSVを使い、追加が1回で済むこと、送信確定してから確認画面に現れること、本登録と照合結果を確認する。その後に定義ダンプと適用履歴を更新する。

## 2. ロックと2接続での検証

開始・送信確定は、採番のアドバイザリロック、会社とハッシュのアドバイザリロック、期の `FOR SHARE` の順に取り、その後に送信の見出しを扱う。既存の `stage_csv_import` と同じ採番・ハッシュ・期の順を使う。既存の `import_staging_entries` と `discard_csv_import_batch` は公開済みバッチと中間行を先にロックしてから採番・ハッシュを取る。新経路から取得するバッチの行ロックは内部の見出しに限り、公開済みバッチの再試行は読取で判定する。追加は見出しを `FOR NO KEY UPDATE` でロックし、破棄は見出しを削除してチャンクと行を連動削除する。会計期の削除は期の行から内部の見出しへ連動する。

Windows PostgreSQL 17.12に `schema.sql` を復元し、`postgres` をオブジェクト所有者として変更SQLを適用した。復元時は `supabase_admin` 所有の既定権限だけを除き、`postgres` 所有の既定権限は復元した。段階1の単一DOと、既存の性能改善・フェーズEのSQLテストが成功した。次の順で2接続を使用し、後続の接続がロック待ちに入ったことを `pg_stat_activity` で観察してから先行の接続をコミットした。

| 先行 | 後続 | 結果 |
| --- | --- | --- |
| 送信確定 | 期の削除 | 公開済みバッチの外部キーで削除を拒否 |
| 期の削除 | 送信確定 | `PERIOD_NOT_FOUND`。内部行は連動して削除 |
| 最後の追加 | 破棄 | 追加の後にチャンクと行を連動して削除 |
| 破棄 | 最後の追加 | `CSV_IMPORT_UPLOAD_NOT_FOUND`。内部行は0件 |
| 同じチャンクを追加 | 同じチャンクを追加 | 後続は `already_received: true`。行は1件 |
| 送信確定 | 同じ送信を確定 | 両方が同じ公開済みUUIDを返す |
| 送信確定 | 同じID・同じ条件で開始を再試行 | `STAGED` を返し、送信の見出しは復活しない |

## 3. 要求本文の測定と画面検証

Windows PostgreSQL 17.12とUbuntu（WSL2）のPostgREST 16.6を使用した。取得したWindows版は端末のアプリケーション制御で起動できなかったため、Linux版を使用した。測定行には全角300文字の摘要、両側の補助科目・税区分と警告を含めた。同じ形の行を増やし、UTF-8のJSON本文を測定した。各値は1回分の実測で、開始・追加・送信確定はいずれもHTTP 200だった。

| 追加行数 | 開始（バイト / ms） | 追加（バイト / ms） | 送信確定（バイト / ms） |
| ---: | ---: | ---: | ---: |
| 500 | 318 / 57.55 | 953,634 / 96.82 | 265 / 34.04 |
| 1,000 | 320 / 8.87 | 1,907,134 / 413.91 | 265 / 45.49 |
| 2,000 | 320 / 8.64 | 3,814,134 / 182.16 | 265 / 77.56 |

本文上限は1,000,000バイトとする。同じ測定行をチャンク番号4桁で試算すると500行は953,637バイト、600行は1,144,337バイトだった。100行刻みの上限は500中間行。摘要や警告の長さはファイルにより異なるため、アプリは行数に加えて毎回JSON本文の実サイズを判定する。試用環境の上限は未確認。

Chromiumのローカル画面から架空の独自形式CSVを読み込んだ。画面を開く時点の会社は検証用Cookieで選択した。以下はブラウザーが送った本文のバイト数と、ループバックの検証用プロキシで受信してからPostgRESTの応答本文を受け取るまでの時間。解析と画面描画の時間は含まない。アプリ内の計測は、ブラウザーのコンソールで `performance.mark('csv-import:measure-body')` を実行してから読み込むと、`csv-import:staging-begin`・`csv-import:staging-chunk`・`csv-import:staging-commit` の `detail.requestBytes` にも本文サイズを記録できる。

| RPC | 1,200仕訳（バイト / ms） | 10,000仕訳（バイト / ms） |
| --- | ---: | ---: |
| 開始 | 320 / 13.52 | 323 / 51.13 |
| 追加 1 | 307,704 / 92.97 | 308,204 / 53.30 |
| 追加 2 | 308,139 / 78.00 | 308,639 / 78.45 |
| 追加 3 | 124,134 / 334.26 | 310,634 / 30.72 |
| 追加 4 | — | 310,634 / 73.48 |
| 追加 5 | — | 310,634 / 33.75 |
| 追加 6 | — | 310,634 / 57.34 |
| 追加 7 | — | 310,634 / 33.70 |
| 追加 8 | — | 310,634 / 82.01 |
| 追加 9 | — | 310,634 / 73.54 |
| 追加 10 | — | 310,634 / 76.26 |
| 追加 11 | — | 310,635 / 76.88 |
| 追加 12 | — | 310,635 / 33.39 |
| 追加 13 | — | 310,635 / 74.29 |
| 追加 14 | — | 310,635 / 81.27 |
| 追加 15 | — | 310,635 / 75.23 |
| 追加 16 | — | 310,635 / 37.23 |
| 追加 17 | — | 310,635 / 81.75 |
| 追加 18 | — | 310,635 / 34.69 |
| 追加 19 | — | 310,635 / 85.89 |
| 追加 20 | — | 310,640 / 78.16 |
| 送信確定 | 265 / 40.69 | 265 / 314.09 |
| 同期本登録 | 47,006 / 956.91（成功） | 390,206 / 3,034.98（`57014`） |

両CSVの確認画面が表示された。1,200仕訳は本登録と貸借差0の照合表示まで確認した。10,000仕訳の通常の同期本登録は `anon` の3秒で時間切れになり、ファイルを分割する案内が表示された。失敗したバッチの仕訳・照合結果は各0件だった。別の架空バッチでは、隔離DBに一時トリガーを設け、最初の仕訳挿入時の待機と100 msの制限で `57014` を発生させた。仕訳・照合結果は各0件で、版も増えなかった。ローカルのpsqlで制限を30秒にした場合、10,000仕訳の本登録は約7.03秒で成功し、仕訳・照合結果を各10,000件確認した。

試用DBへの適用、試用環境での要求本文の上限・実時間は未確認。

## 4. ロールバック

1. 新アプリでのCSV送信を止め、旧アプリに切り戻す。送信中のデータは削除されるため、必要なCSVは旧アプリで読み直す。送信確定済みのバッチと本登録結果は既存の表に残る。

2. **送信中の件数を確認するSQLを1回だけ実行する。** 期待結果は1行。`pending_uploads` は削除される送信の件数。再読込が必要な送信がある場合は、削除前に利用者に案内する。

   ```sql
   select count(*) as pending_uploads from public.csv_import_uploads;
   ```

3. **[ロールバックSQL](20261206222500_csv_import_chunked_upload_rollback.sql)のブロック全体を1回で実行する。** 期待結果は `COMMIT`。内部表と新しいRPCを削除する。

4. **ロールバック確認SQLを1回だけ実行する。** 期待結果は `内部表なし`、`開始RPCなし`、`旧RPCあり` がすべて `true`。

   ```sql
   select to_regclass('public.csv_import_uploads') is null as "内部表なし",
     to_regprocedure('public.begin_csv_import_upload(uuid,uuid,uuid,text,integer,integer[],integer,integer)') is null as "開始RPCなし",
     to_regprocedure('public.stage_csv_import(uuid,uuid,uuid,text,integer,integer[],jsonb,uuid)') is not null as "旧RPCあり";
   ```

隔離DBでロールバックを実行し、送信中データと内部表・新規RPCが削除され、公開済みバッチの件数と本登録済みの件数が保持されること、`anon` が旧RPCを引き続き実行できることを確認した。
