# 会社ごとの仕訳処理サイクルの適用手順

試用DB（PostgreSQL 17.6）へは2026-12-13に適用した（下の「試用DBへの適用記録」）。変更は設定表とRPC 3本の追加。既存の仕訳・版は書き換えず、会社ごとの設定は空から始める。画面との接続はフェーズ3で行う。 [ADR-0022](../../docs/40-decisions/ADR-0022-late-journal-entry-search.md)

## 準備

1. [DB変更の手順](../../docs/50-operations/db-change-procedure.md) に従い、適用先を確認し、`public` の定義とデータのバックアップを取得する。既存の履歴・会社の複合キーを含む、現行の定義を前提とする。PostgreSQL 17以降で、既存の履歴RPCと同じ所有者・アプリロールを使う。
2. 適用先で、以下の個別確認SQLを1回ずつ実行する。期待結果は全列が `true` の1行。対象環境に既存の変更がある場合や前提を満たさない場合は、状態を確認してから適用に進む。

   ```sql
   select current_user = 'postgres' as migration_role,
          current_setting('server_version_num')::integer >= 170000 as supported_version,
          to_regclass('public.company_entry_cycles') is null as table_absent,
          to_regclass('public.journal_entry_versions') is not null
            and to_regprocedure('public.get_journal_entry_history(uuid,uuid,bigint,integer)') is not null as history_ready,
          exists (
            select 1 from pg_constraint
            where conrelid = 'public.companies'::regclass and conname = 'companies_id_kind_key'
          ) as company_key_ready;
   ```

3. 変更対象と同じスキーマを復元した、架空データのみの隔離検証DBを準備する。後述の変更SQL・SQLテスト・同時実行を検証する。ロールバックと再適用を確認する場合は、設定を保存しない初期状態か、切り戻し専用に復元したDBで実施する。 [SQLテストの手順](../../docs/60-testing/sql-tests.md)

## 適用

[変更SQL](20261213180000_company_entry_cycles.sql) の `BEGIN` から `COMMIT` まで、ブロック全体を1回で実行する。期待結果はエラーなし。会社の外部キーに必要なロックを3秒以内に取得できない場合は操作を取り消す。適用元のアプリは現行のまま動作する。

## 確認

1. 以下の個別確認SQLを1回ずつ実行する。期待結果は全列が `true` の1行。初期件数、RLS、表の実効権限、RPCの実行権限を確認する。

   ```sql
   select (select count(*) = 0 from public.company_entry_cycles) as empty_at_cutover,
          (select relrowsecurity from pg_class where oid = 'public.company_entry_cycles'::regclass) as rls_enabled,
          not exists (
            select 1 from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
              and has_table_privilege(r.rolname, 'public.company_entry_cycles',
                'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
          ) as no_direct_privilege,
          (
            select count(*) = 3 and bool_and(
              p.prosecdef and p.proowner = 'postgres'::regrole
              and has_function_privilege('anon', p.oid, 'EXECUTE')
              and has_function_privilege('authenticated', p.oid, 'EXECUTE')
              and not has_function_privilege('service_role', p.oid, 'EXECUTE')
              and not exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0 and a.privilege_type = 'EXECUTE')
            )
            from pg_proc p where p.oid in (
              'public.save_company_entry_cycle(uuid,date,text,text,integer)'::regprocedure,
              'public.get_company_entry_cycles(uuid)'::regprocedure,
              'public.get_journal_entry_origins(uuid,uuid,uuid[])'::regprocedure
            )
          ) as rpc_privileges_ok;
   ```

2. 隔離検証DBで [SQLテスト](20261213180000_company_entry_cycles.test.sql) の単一 `DO` ブロック全体を1回で実行する。期待結果は最後の意図的な例外 `TEST RESULT: ALL PASSED (会社ごとの処理サイクル)`。この例外で架空データがすべて取り消される。クライアントの終了コードに加え、例外メッセージを確認する。
3. 以下の独立接続の検証を隔離検証DBで実行する。実環境への適用後は [定義ダンプをリポジトリへ収録する手順](../../docs/50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する) に従い、今回追加した表、制約、RLS、RPC、ACLを取得して `supabase/schema.sql` を更新する。

### 独立接続でのコミットと待機

架空データのみの使い捨て検証DBで、未設定の会社を2社用意する。各接続の分離レベルを `READ COMMITTED` とし、`検証会社AのUUID`・`検証会社BのUUID` は隔離DBで用意した会社に置き換える。実際の会社IDや接続情報は検証記録に転載しない。A・Bは同じ会社の保存が直列化されることを別の接続で確認する。Cは別会社の保存用。Aが待機中のBを解放できるよう、SQL Editorで接続を固定できない場合は独立したpsqlセッションを使う。

1. 接続Aでこの1文を1回ずつ実行する。期待結果はトランザクションを開始。

   ```sql
   begin isolation level read committed;
   ```

2. 接続Aでこの1文を1回ずつ実行する。期待結果は保存成功。トランザクションを開いたままにする。

   ```sql
   select public.save_company_entry_cycle(
     '検証会社AのUUID'::uuid, (clock_timestamp() at time zone 'Asia/Tokyo')::date + 2,
     'MONTHLY', 'NEXT_MONTH_END', 0
   );
   ```

3. 接続Bの自動コミットでこの1文を1回ずつ実行する。期待結果はAの会社行ロックで待機し、手順5のコミット後に `P0001 / ENTRY_CYCLE_EFFECTIVE_FROM_NOT_LATEST` が返る。異なる開始日を使い、主キーの重複以外でも最新設定が再検査されることを確かめる。

   ```sql
   select public.save_company_entry_cycle(
     '検証会社AのUUID'::uuid, (clock_timestamp() at time zone 'Asia/Tokyo')::date + 1,
     'DAILY', 'CYCLE_END_PLUS_DAYS', 0
   );
   ```

4. Bの待機中に接続Cの自動コミットでこの1文を1回ずつ実行する。期待結果は待機せず保存・コミット成功。

   ```sql
   select public.save_company_entry_cycle(
     '検証会社BのUUID'::uuid, (clock_timestamp() at time zone 'Asia/Tokyo')::date + 2,
     'MONTHLY', 'NEXT_MONTH_END', 0
   );
   ```

5. 接続Aでこの1文を1回ずつ実行する。期待結果はコミット成功とBの待機解除。Bの拒否コードを確認する。

   ```sql
   commit;
   ```

6. 任意の接続でこの1文を1回ずつ実行する。期待結果は会社A・Bとも、コミットされた設定が1件。

   ```sql
   select (select count(*) from public.get_company_entry_cycles('検証会社AのUUID'::uuid)) as company_a_count,
          (select count(*) from public.get_company_entry_cycles('検証会社BのUUID'::uuid)) as company_b_count;
   ```

7. まだ未設定の架空会社に置き換えて手順1〜3を繰り返し、手順5の代わりに、接続Aで次の1文を1回ずつ実行する。期待結果はBの待機解除後に保存が成功し、Bの開始日の設定だけがコミットされる。手順6の会社A側の件数と設定履歴で確認する。同日の重複は手順3の開始日を手順2と同日にして確認し、Aがコミットした場合にBが同じ業務コードで拒否されることを確かめる。

   ```sql
   rollback;
   ```

### ロック順と制約

設定の保存RPCは会社行を `FOR NO KEY UPDATE` で取得し、次の文で最新設定を読む。外部キーのキー共有ロックと両立する。仕訳行、会計期の行ロック、採番用と年度確定用のアドバイザリロックは取得しない。検証では上記の接続Aを開いた間に、架空の同じ会社で既存の仕訳保存・CSV本登録・未確定期の確定を各々独立接続から行い、設定保存の会社行ロックの解放を待たずにコミットできることを確認する。既存操作のロック取得順とコミット検証は既存手順を使う。 [ロック取得順序](../../docs/20-database/triggers-constraints.md#ロック取得順序)・[PostgreSQLの行ロック](https://www.postgresql.org/docs/17/explicit-locking.html#LOCKING-ROWS)

新規の主キー・複合外部キー・CHECKは即時制約。手順5と6でトランザクションを実際にコミットし、別接続からの最終状態を確認する。`DO` テストの `SET CONSTRAINTS ALL IMMEDIATE` は、架空の検証用仕訳の既存の遅延制約も検査するために使う。

## ロールバック

設定が未登録でRPCを利用するアプリがない状態で [ロールバックSQL](20261213180000_company_entry_cycles_rollback.sql) の `BEGIN` から `COMMIT` までを一括で1回実行する。期待結果はRPC 3本と空の表が削除され、準備手順2の確認SQLが再びすべて `true` となること。既存仕訳と版には影響しない。設定履歴がある場合、ロールバックSQLは変更を取り消す。履歴が必要な状態ではDBを保全し、利用中のアプリと切り戻し方針を確認する。

## フェーズ2の検証記録

2026-12-13に確認した。フェーズ1で利用者が試用DBで集計した当初版なしの現存仕訳は4,096件。件数は利用者の報告値で、フェーズ2では試用DBへの接続・SQL実行・適用を行っていない。

| 検証 | 結果 |
| --- | --- |
| 隔離DB | Windowsのループバック専用 PostgreSQL 17.11 にリポジトリの定義を復元。変更SQL、今回の単一 `DO` テスト、既存の仕訳履歴読み取りテストは成功。空の設定のロールバック、再適用、設定ありでのロールバック拒否を確認した。 |
| 独立接続での設定保存 | 先行の保存がコミットされるまで後続が待機し、先行より前・同日の開始日が業務コードで拒否された。先行をロールバックすると後続がコミットできた。待機中も別会社の保存がコミットできた。固定スナップショットでの保存を拒否することも確認した。 |
| 既存処理との独立接続 | 同じ会社の設定保存で会社行をロック中に、仕訳保存・CSV本登録・年度確定が別接続でコミットできた。 |
| `npm test` | Node.js 24.14.1。77ファイル、1,667件すべて成功。期限の境界、400年分の暦、DBのCHECKとの照合、業務エラーの変換を含む。 |
| `npm run typecheck` | 成功。 |
| `npm run build` | 1回目はサンドボックスでTurbopackのジャンクション作成が拒否された。ローカルのダミー接続設定を用い、サンドボックス外の再実行で成功。 |
| `node scripts/check-docs.mjs` | 76ファイルを検査し、終了コード0。 |
| `node scripts/check-docs.mjs --drift` | 終了コード0。差分候補はフェーズ1と同じ57件で、ADR-0022の指摘は0件。 |

試用DBのPostgREST経由の動作、ブラウザー表示、実データでの一括取得の性能は未確認。

## 試用DBへの適用記録（2026-12-13）

利用者が試用DBのSQL Editorとpsqlで実施した。実データの件数・IDは記録しない。

| 手順 | 結果 |
| --- | --- |
| 適用前のバックアップ | `pg_dump` のカスタム形式で `public` を取得し、`pg_restore --list` で主要な表のデータと `journal_entry_versions` を確認した。ダンプはリポジトリ外に保管した。 |
| 適用前の確認SQL（準備2） | 5列すべて `true`。 |
| 変更SQLの適用 | ブロック全体を1回で実行し、エラーなく成功した。 |
| 適用後の確認SQL | 設定表は空、RLS有効、アプリ用ロールの表権限なし、RPC 3本の所有者と実行権限が期待どおり（4列すべて `true`）。 |
| SQLテスト | 試用DBで単一 `DO` ブロックを1回実行し、最後の例外 `TEST RESULT: ALL PASSED (会社ごとの処理サイクル)` に到達した。架空データはすべて取り消された。 |
| 定義ダンプ | `pg_dump --schema-only` で取得し、`supabase/schema.sql` に反映した。差分は設定表・制約・RLS・RPC 3本・権限の追加207行のみで、既存の定義に変更はなかった。 |

未確認：試用DBのPostgREST経由の呼び出し、2接続の同時実行（独立接続の手順）、ブラウザー表示、実データでの一括取得の性能。画面はフェーズ3で接続する。
