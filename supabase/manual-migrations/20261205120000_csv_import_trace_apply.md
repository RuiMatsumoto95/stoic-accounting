# フェーズEのDB変更と確認手順

基点は `main` の `a239e1e`。変更SQL、ロールバックSQL、テストSQLは試用DB未適用。利用者が確定SQLを確認してから適用する。

## SQLの設計と確認事項

1. **表と権限。** `csv_import_batches` は会社・期・読込日時・SHA-256・元データ行数・中間行数・確認したバッチと実際の再取込元・確定結果を持つ。会社を含む複合外部キーで期と確定済みの再取込元を照合する。読込時に確認したバッチIDはRPCが会社とハッシュを照合して保存し、破棄可能な確認先への永続参照は設けない。`csv_import_result_rows` は元行番号と中間行ID、登録時の固定ID・日付・貸借金額・結果コードを保持する。新設表はRLSと直接アクセス不可のポリシーを置き、`PUBLIC`、`anon`、`authenticated`、`service_role` の表権限を取り消す。公開RPCは `SECURITY DEFINER` として、試用アプリで使う `anon`、`authenticated` にだけ実行権限を付与する。現行のログインなしの構成では、指定会社とバッチの一致を検証できる。利用者単位の会社所属の検証には認証と所属情報が必要になる。
2. **従来の未処理行。** 摘要やファイル名から取込元を推定する必要はない。単純仕訳・複合仕訳それぞれの全行の日付が同じ一つの会計期に収まる場合、会社・期ごとの「取込元不明（既存）」バッチへ移す。該当期ゼロ・複数、空欄・不正日付の仕訳は、既存未処理として一覧に残す。利用者が取り込む仕訳と期を確認した時点で `adopt_legacy_csv_import` がバッチを作り、本登録時に日付を検証する。複合仕訳は全行を指定する。ハッシュと元ファイル単位の行数は不明。後者は別ファイルの行番号が重なり得るため、元行の成功・スキップ件数も「不明」とする。中間行数と登録仕訳件数は取得できる。旧処理済み行・既存仕訳・履歴の埋め戻しは省く。
3. **期の確定と削除。** 新規はファイル読込時に選択会社・期を固定し、読込RPCで会社と確定状態を照合する。本登録RPCは引数の会社・期をバッチと照合し、DBの確定ガードと仕訳日付の検証を使う。取込バッチの参照により期を削除できない場合、`23503 / csv_import_batches_period_fk` を「この期にはCSV取込バッチがあるため削除できません。未登録のバッチは破棄できます」と表示する。`discard_csv_import_batch` は未登録バッチとその中間行をまとめて破棄する。期の確定後も確認用データの破棄ができる。確定済みのバッチは照合履歴として保持する。
4. **重複確認とロック。** 読込前の照会は同じ会社の登録済みバッチを優先し、登録済みがなければ読込済みバッチを示す。読込RPCも同じ照合を行い、利用者が確認したバッチIDが一致したときに新しいバッチを保存する。本登録時は他の**確定済み**バッチを再確認する。先に確認したIDがそのバッチと一致する場合は確認を引き継ぐ。別のバッチが先に確定していた場合は再確認する。実際に先行確定したバッチだけが再取込元になる。登録時の順序はバッチ行 `FOR NO KEY UPDATE` → 中間行をID順にロック → 期の採番アドバイザリロック → 会社とハッシュのアドバイザリロック → 期の `FOR SHARE`。読込では既存バッチを更新せず、採番ロック → ハッシュロック → 期の `FOR SHARE` の順。バッチへの外部キー照合の `KEY SHARE` と `NO KEY UPDATE` は両立する。同じ会社・異なる期でも同じハッシュ用ロックを使う。ロック獲得後に先行コミットを読むため、`READ COMMITTED` を前提とする。
5. **通信切断後の再取得。** `read_csv_import_batches(会社ID, バッチID)` は確定日時と確定結果を返す。読込済みが返った場合は、本登録の応答が途切れた直後に即時に失敗表示をせず、「本登録の結果を確認中」として再取得できるようにする。同じバッチIDで本登録を再試行すると、確定済みであれば前回の結果を返す。別の取込操作には新しいUUIDを割り当てる。結果取得に失敗した場合は再取得を案内し、照合CSVの出力を停止する。画面再表示後に重複確認が必要になった場合は、`find_csv_import_duplicate` にバッチIDを渡して既存バッチを照会する。
6. **結果の保存と集計。** 結果表の仕訳IDは取込時に検証して保存する。履歴と同様、削除済みの仕訳も追えるよう、結果表から現存仕訳・中間行への外部キーは設けず、読込バッチの会社を外部キーで検証する。照合CSVは成功・利用者除外では中間行ごと、解析時のスキップでは元CSV行ごとに1行を出す。集計の成功・スキップは、バッチ内の元CSV行番号を重複排除して数える。貸借の前は既存の仕訳変換処理で登録明細を組み立てた時点、後は実際の保存済み明細を独立に集計した値。単純仕訳の片側金額の補完と負数変換を反映する。差は「後−前」で計算する。金額は文字列で取得し、照合CSVの取得は安定したID順と件数の照合を使う。取得全件数はバッチ結果の明細件数とも照合する。
7. **拒否の扱い。** 読込時の全件拒否は画面内で行番号と業務コードを表示し、SQLを呼ばない。本登録で拒否された場合は、読込済みバッチと確認用データが残り、今回の確定・仕訳・履歴・結果記録が全件取り消される。確定結果の拒否件数は0件。結果画面と照合CSVの冒頭に「本登録時の行単位の拒否はありません。失敗時は全件を取り消します。読込時の拒否は読込画面にのみ表示します。」を載せる。拒否試行の永続化が必要になった場合は、会社・期、試行日時、元行番号、業務コードのみの試行記録を別トランザクションで書く案とする。
8. **ファイルの構成。** `.sql` は表・外部キー・権限・既存行の移行・RPCを1トランザクションで変更する。`.test.sql` は単一の `DO` とし、最後の例外で試験データを取り消す。`_rollback.sql` は利用開始前の定義復帰を行う。`_apply.md` は適用・テスト・複数接続・戻し条件を記録する。

## 既存機能への影響

| 対象 | 変更 |
| --- | --- |
| 仕訳・履歴 | 手入力とCSVの新規仕訳だけ生成元を設定する。既存の履歴記録関数がヘッダーをJSON化するため、新しい版には生成元とバッチIDが含まれる。版の検索RPC・日記帳・元帳の取得SQLは従来の定義を使う。履歴画面・CSVは `snapshot.entry` から生成元を表示する。 |
| CSVの読込・編集・本登録 | 読込は `stage_csv_import`、除外は `exclude_csv_import_entry`、未登録バッチの破棄は `discard_csv_import_batch`、本登録は引数を拡張した `import_staging_entries` へ切り替える。通常ロールの中間表への直接INSERT・DELETEを閉じ、科目・補助科目・税区分・金額の編集権限を列単位で残す。旧本登録RPCは名前を変え、通常ロールの実行権限を閉じる。採番は既存の表示順のID配列と既存関数を使う。 |
| 会計期 | 確定済み期への変更はDBで拒否する。期の削除に取込バッチの参照制約が加わる。 |
| フェーズEの結果・エラー・ログ | 元CSV本文、ファイル名、摘要、ハッシュは結果出力に含めない。失敗時の文言は行番号と許可した業務コードから組み立てる。レスポンスや例外オブジェクトをそのままログへ書く箇所は実装時に確認する。 |

## RPCの実行権限と照合条件

複合仕訳対応の時点では本登録RPCは `SECURITY INVOKER` だった。フェーズBの `20261203150000_journal_entry_versions.sql` で `SECURITY DEFINER` に変わり、旧RPCは現在もこの定義を使う。フェーズEではこの方式を継続し、通常ロールの中間表への直接INSERT・DELETEと照合表への直接アクセスを閉じたうえで、バッチと明細をまとめて保存・照会する。

以下の8本はすべて `search_path = pg_catalog, pg_temp` に固定し、アプリの表・関数を `public` で修飾する。所有者は適用者の `postgres`。`PUBLIC` と `service_role` の実行権限を取り消し、`anon` と `authenticated` に付与する。仕訳保存の内部関数とハッシュロック関数は公開権限を持たない。履歴記録の既存 `create_journal_entry` は現行の固定 `search_path` と権限を使う。

| RPC | 照合条件 |
| --- | --- |
| `find_csv_import_duplicate` | 指定会社のハッシュで検索する。バッチIDで照会する場合は、照会元のバッチも同じ会社であることを検証する。 |
| `stage_csv_import` | 期と会社、再試行時のバッチID・会社・期・ハッシュ、確認先の会社・ハッシュを照合する。中間行にはDBで会社とバッチIDを設定する。 |
| `adopt_legacy_csv_import` | 期と会社、未所属かつ未処理の中間行の会社と複合仕訳全行を照合する。 |
| `exclude_csv_import_entry` | バッチIDと会社、未登録状態、中間行IDとバッチ・会社を照合する。 |
| `discard_csv_import_batch` | バッチIDと会社、未登録状態を照合し、同じ会社・バッチの中間行を対象にする。 |
| `import_staging_entries` | バッチID・会社・期、指定中間行の全件、既存の再取込元と確認IDを照合する。 |
| `read_csv_import_batches` | 指定会社を必須の絞り込みに使い、指定された場合はバッチIDも照合する。 |
| `read_csv_import_result_rows` | 指定会社とバッチIDで確定済み結果の明細を取得する。 |

認証導入時の会社所属による認可は [セキュリティの設計項目](../../docs/10-architecture/security.md#csv取込rpcと認証導入時の設計項目) を参照。

## 呼び出し元の検索結果とアプリ切替条件

基点 `a239e1e` とアプリ切替後の実行経路を `rg` と `git grep` で照合した。確認コマンドは `rg -n 'import_staging_entries|importStagingEntries|import_staging|mapping_rules' app components lib actions`。

| 対象 | 検索結果と切替 |
| --- | --- |
| 旧本登録RPC | 基点のアプリ呼び出しは `app/csv-import/page.tsx` → `lib/journal-save.ts` の1経路。現在は同じラッパーから会社・期・バッチ・中間行・確認したバッチIDを渡す。旧署名を呼ぶ既存SQLテストは従来定義の確認用。年度確定、重複検査、会社照合、原子性、採番の新RPCでの確認はこの変更のテストで行う。 |
| 直接INSERT・DELETE | `CsvUploader` → `stageCsvRows` → `lib/csv-import.ts` の読込は `stage_csv_import`、`StagingTable.tsx` の行操作は `exclude_csv_import_entry` へ切り替えた。アプリの `import_staging` 直接呼出は一覧SELECTと列UPDATEの2経路になった。 |
| 直接SELECT・UPDATE | 未処理一覧のSELECTは `lib/csv-import.ts`。確認画面の科目・補助科目・税区分・金額のUPDATEは `StagingTable.tsx`。会社・バッチで表示を絞り、編集は列単位のUPDATEを使う。DBの年度確定前警告は引き続き中間表を読み取る。 |
| マッピングルール | 参照は `lib/csv-import.ts` と `app/csv-import/page.tsx`、追加は `lib/mapping-rules.ts`、削除は `app/csv-import/page.tsx`。いずれも別表 `mapping_rules` が対象。既存のCSV再読込時にルールが反映されることをブラウザーで確認する。 |

旧アプリでは、専用RPCへの切替前にSQLを適用すると読込・除外・本登録が使えなくなる。適用時はアプリ側の3経路を切替済みであることを確認し、両方を同じ作業時間内に切り替える。

## 未登録バッチを破棄する場合

CSV取込画面では、作業中の会社と、選択したバッチの期・読込日時を確認できる。「未登録バッチを破棄」を選ぶと確認が表示される。管理者が確定SQLの適用後にSQL Editorで確認する場合は、次の手順を使う。

1. **会社ID・バッチIDを指定し、以下の1文を1回実行する。** 期待結果は対象の会社・期・バッチが1行表示され、`committed_at` がNULLであること。

   ```sql
   select id, company_id, period_id, loaded_at, committed_at
   from public.read_csv_import_batches('<会社ID>'::uuid, '<取込バッチID>'::uuid);
   ```

2. **破棄するバッチを確認したうえで、以下の1文を1回実行する。** 期待結果はRPCが正常終了し、手順1を再実行すると0行になること。対象が確定済みなら `P0001 / CSV_IMPORT_BATCH_NOT_PENDING` が返る。

   ```sql
   select public.discard_csv_import_batch('<会社ID>'::uuid, '<取込バッチID>'::uuid);
   ```

## 承認後の適用と確認

利用者1人・架空データの試用DBを対象とする。独立した検証DBは作らない。適用前に対象DBのバックアップを取得し、旧アプリからの取込操作を止めた状態でDB変更とアプリの切替を続けて行う。

1. **適用前のDB確認。以下の1文を1回だけ実行する。** 期待結果は、SQL Editorの実行者が `postgres`、ダンプ基準の PostgreSQL 17 系、`read committed`、旧RPCあり、新バッチ表なし。

   ```sql
   select current_user, current_setting('server_version'), current_setting('transaction_isolation'),
     to_regprocedure('public.import_staging_entries(uuid,uuid[])') is not null as old_rpc_exists,
     to_regclass('public.csv_import_batches') is null as phase_e_table_absent;
   ```

2. **適用前の件数を控える。以下の1文を1回だけ実行する。** 期待結果は、既存仕訳・履歴・全中間行と未処理行の基準件数が返ること。

   ```sql
   select (select count(*) from public.journal_entries) as entries,
     (select count(*) from public.journal_entry_versions) as versions,
     (select count(*) from public.import_staging) as staging,
     (select count(*) from public.import_staging where is_processed is not true) as pending;
   ```

3. **変更SQLはファイル全体を1回で実行する。** 期待結果は `COMMIT` まで完了し、Phase Eの表・RPCが存在すること。
   - 修正前の版（コミット `0619536`）を適用済みのDBには、変更SQLを再実行せず、`20261205120100_csv_import_trace_fix_description.sql`（摘要なしの単純仕訳で `description` のNOT NULL違反になる不具合の修正）をファイル全体で1回実行する。これから適用するDBは、修正済みの変更SQLだけでよい。
4. **移行結果を確認する。以下の1文を1回だけ実行する。** 期待結果は `entries`、`versions`、`staging` が適用前と同じで、`assigned_pending + unassigned_pending` が適用前の `pending` と同じであること。

   ```sql
   select (select count(*) from public.journal_entries) as entries,
     (select count(*) from public.journal_entry_versions) as versions,
     count(*) as staging,
     count(*) filter (where is_processed is not true and csv_import_batch_id is not null) as assigned_pending,
     count(*) filter (where is_processed is not true and csv_import_batch_id is null) as unassigned_pending
   from public.import_staging;
   ```

5. **テストSQLの `DO` ブロック全体を1回で実行する。** 期待結果は最後の意図的な例外 `TEST RESULT: ALL PASSED (phase E CSV import trace)`。本登録前から残る確認データと、本登録処理だけが取り消されることを区別する。貸借の遅延制約は下記の独立接続でも確認する。
6. アプリ切替後に、独自形式と弥生形式のテストを行う。成功とスキップを含むCSV、読込時に全件拒否されるCSV、本登録が失敗するバッチは別々に試す。解析エラーによるRPC未呼出はアプリテストで検証する。負数変換・複合仕訳を含む1,001件以上で、画面と照合CSVの出力件数、途中ページ失敗、不一致の扱いを確認する。確定結果の拒否0件とその説明が画面・照合CSVの両方に出ることを確認する。
7. **既存の確認画面をブラウザーで確認する。** 移行した未処理データを開き、科目・補助科目・税区分・金額を編集し、再読込して値が残ることを確認する。複合仕訳の除外で全行が除外されること、マッピングルールを追加・削除した結果がCSVの再読込に反映されることも確認する。未登録バッチがある最新の未確定・非当期期を削除しようとして日本語の理由が出ること、バッチを破棄した後に同じ期を削除できること、確定済みのバッチが破棄対象に出ないことを確認する。

## 独立した2接続での試験

同じ会社で「同じ会計期」と「別の会計期」を1回ずつ実施する。各ケースとも接続AとBは接続を維持できるSQLクライアントを使い、どちらも `READ COMMITTED`。接続を毎回作り直す実行方式では、ステートメントをまたいでトランザクションを保持できる方式を使う。

1. **試験データ作成用の `DO` ブロックを1回で実行する。** 期待結果は検証専用会社、会計期、2件の未確定バッチが作られ、2件の中間行IDも確定すること。同じ期のケースでは `v_cross_period := false`、別の期では `true` にする。別の期のケースでは、それぞれの日付を対象期内に置き、同じハッシュをSQLから明示的に渡して会計期をまたぐハッシュ用ロックを検証する。

   ```sql
   do $fixture$
   declare
     v_company uuid := '5e690000-0000-4000-8000-000000000001';
     v_period_a uuid := '5e690000-0000-4000-8000-000000000011';
     v_period_b uuid := '5e690000-0000-4000-8000-000000000012';
     v_batch_a uuid := '5e690000-0000-4000-8000-000000000021';
     v_batch_b uuid := '5e690000-0000-4000-8000-000000000022';
     v_cross_period boolean := false;
     v_debit uuid;
     v_credit uuid;
     v_rows jsonb;
   begin
     insert into public.companies (id, name, kind) values (v_company, 'Phase E concurrency fixture', 'CORPORATION');
     insert into public.fiscal_periods (id, company_id, name, start_date, end_date) values
       (v_period_a, v_company, 'Phase E fixture A', '2099-01-01', '2099-12-31'),
       (v_period_b, v_company, 'Phase E fixture B', '2100-01-01', '2100-12-31');
     insert into public.accounts (company_id, code, name, type)
       values (v_company, 'EA', 'Phase E 借方', 'ASSET') returning id into v_debit;
     insert into public.accounts (company_id, code, name, type)
       values (v_company, 'EB', 'Phase E 貸方', 'REVENUE') returning id into v_credit;
     v_rows := jsonb_build_array(jsonb_build_object('source_row', 1, 'raw_date', '2099-04-01',
       'raw_debit_amount', 100, 'raw_credit_amount', 100, 'predicted_account_id', v_debit, 'counter_account_id', v_credit));
     perform public.stage_csv_import(v_company, v_period_a, v_batch_a, repeat('e', 64), 1, '{}', v_rows, null);
     if v_cross_period then v_rows := jsonb_set(v_rows, '{0,raw_date}', '"2100-04-01"'); end if;
     perform public.stage_csv_import(v_company, case when v_cross_period then v_period_b else v_period_a end,
       v_batch_b, repeat('e', 64), 1, '{}', v_rows, v_batch_a);
     -- 古い事前確認に相当する未確認の状態を作り、本登録の競合だけを試験する。
     update public.csv_import_batches set confirmed_batch_id = null where id = v_batch_b;
   end;
   $fixture$;
   ```

2. **接続Aで1回実行する。** 期待結果はトランザクションが始まり、以降の操作が同じ接続に留まること。

   ```sql
   begin isolation level read committed;
   ```

3. **接続Aで1回実行する。** 期待結果はAの登録件数が1件。ここではコミットを待つ。

   ```sql
   select public.import_staging_entries(
     b.company_id, b.period_id, b.id,
     array(select s.id from public.import_staging s where s.csv_import_batch_id = b.id), null)
   from public.read_csv_import_batches('5e690000-0000-4000-8000-000000000001', '5e690000-0000-4000-8000-000000000021') b;
   ```

4. **接続Bで1回実行する。** 期待結果はAのコミットまで待機し、コミット後に `P0001 / CSV_IMPORT_CONFIRM_DUPLICATE` が返ること。

   ```sql
   select public.import_staging_entries(
     b.company_id, b.period_id, b.id,
     array(select s.id from public.import_staging s where s.csv_import_batch_id = b.id), null)
   from public.read_csv_import_batches('5e690000-0000-4000-8000-000000000001', '5e690000-0000-4000-8000-000000000022') b;
   ```

5. **Bの待機中に、接続Aで1回実行する。** 期待結果は遅延貸借制約を通過してコミットすること。

   ```sql
   commit;
   ```

6. **AかBで以下を1回実行する。** 期待結果はAが確定済みで登録仕訳1件、Bが未確定で登録件数がNULLになること。

   ```sql
   select id, committed_at, registered_entry_count
   from public.read_csv_import_batches('5e690000-0000-4000-8000-000000000001') order by id;
   ```

7. **片付けは以下の `DO` ブロック全体を1回で実行する。** 対象は固定IDと専用名称が一致する試験会社。期待結果は試験データの削除が完了し、同じ固定IDで次のケースの準備ができること。

   ```sql
   do $cleanup$
   declare v_company uuid := '5e690000-0000-4000-8000-000000000001';
   begin
     if not exists (select 1 from public.companies where id = v_company and name = 'Phase E concurrency fixture') then
       raise exception 'Phase E fixture company not found';
     end if;
     delete from public.journal_entries where company_id = v_company;
     delete from public.journal_entry_logs where before_data->'entry'->>'company_id' = v_company::text;
     delete from public.journal_entry_versions where company_id = v_company;
     delete from public.csv_import_result_rows where company_id = v_company;
     delete from public.import_staging where company_id = v_company;
     delete from public.csv_import_batches where company_id = v_company;
     delete from public.fiscal_periods where company_id = v_company;
     delete from public.accounts where company_id = v_company;
     delete from public.companies where id = v_company;
   end;
   $cleanup$;
   ```

8. **遅延制約が失敗するケースでは1〜3を試験会社で再実行し、接続Aで次の1文を1回実行する。** 期待結果はDMLが1行更新し、貸借の不整合がコミットまで保留されること。

   ```sql
   update public.journal_lines l set amount = l.amount + 1
   from public.journal_entries e
   where e.id = l.entry_id and e.company_id = l.company_id and l.side = 'DEBIT'
     and e.company_id = '5e690000-0000-4000-8000-000000000001'
     and e.csv_import_batch_id = '5e690000-0000-4000-8000-000000000021';
   ```

9. **接続Aで手順5の `commit` を1回実行する。** 期待結果は `P0001 / DEBIT_CREDIT_MISMATCH` とトランザクションの取り消し。
10. **接続Bで以下を1回実行する。** 期待結果はAの読込データが未確定の状態で残り、本登録結果・仕訳・履歴の件数がすべて0になること。確認後、手順7で片付ける。

    ```sql
    select b.committed_at,
      (select count(*) from public.read_csv_import_result_rows(b.company_id, b.id)) as result_rows,
      (select count(*) from public.journal_entries e where e.csv_import_batch_id = b.id) as entries,
      (select count(*) from public.journal_entry_versions v
        where v.company_id = b.company_id and v.snapshot->'entry'->>'csv_import_batch_id' = b.id::text) as versions
    from public.read_csv_import_batches('5e690000-0000-4000-8000-000000000001', '5e690000-0000-4000-8000-000000000021') b;
    ```

## ロールバック

旧アプリへ戻す場合は変更を止め、`_rollback.sql` のファイル全体を1回で実行する。期待結果は新規データがない場合に旧本登録RPCと元の権限が戻り、既存中間行、仕訳、履歴の件数が保たれること。取込バッチの読込・確定、既存行の除外、生成元つき仕訳または履歴がある場合は、`PHASE_E_DATA_EXISTS` で取り消す。この場合は照合記録を保全したうえで修正版の適用を検討する。

## ローカル検証記録（2026-12-05）

`codex/csv-import-trace`、Windows PowerShell、Next.js 16.4.6。基点は `a239e1e`。

| 検証 | 結果 |
| --- | --- |
| `npm test` | 71ファイル・1,535件が通過。SHA-256、再取込の警告とキャンセル、通信切断後の再取得、結果の表示・CSV、取得失敗時のCSV停止、摘要やファイル名などの非出力、履歴の生成元を確認。 |
| 取得上限の模擬試験 | 1回500行の応答で1,001件を取得し、CSVの明細数を照合した。途中失敗、重複ID、件数変化・不足、別バッチの混在は失敗として扱った。 |
| `npm run typecheck` | 通過。 |
| `npm run build` | Turbopackが `@react-pdf/renderer` のジャンクションを作成する際に、Windowsのアクセス拒否（OS error 5）で停止。アプリ切替前の確認と同じエラー。 |
| `npm run build -- --webpack` | 成功。26ページを生成した。 |
| `node scripts/check-docs.mjs`・`--drift` | 72文書とも検査を通過。関連文書の `verified` と `code` を更新し、残る候補は既存の51件。 |

試用DBは未適用。SQL実行・実コミット、同一ハッシュの同時取込、DB接続ありのブラウザー確認、1,001行以上の実環境での取込と出力、日本語IME（Edge・Google日本語入力）は未確認。

## 変更ファイル一覧

ブランチの差分は41ファイル。SQL本体・SQLテスト・ロールバックは、アプリ実装前に確認した内容を使用する。

- **画面** `app/csv-import/page.tsx`、`app/journal-history/page.tsx`、`components/csv-import/CsvUploader.tsx`、`components/csv-import/StagingTable.tsx`、`components/csv-import/CsvDuplicateNotice.tsx`、`components/csv-import/CsvImportResult.tsx`
- **アプリのデータ処理** `lib/csv-import-yayoi.ts`、`lib/csv-import.ts`、`lib/csv-upload.ts`、`lib/errors.ts`、`lib/journal-history.ts`、`lib/journal-save.ts`、`lib/supabase-error-handler.ts`、`lib/csv-import-batches.ts`、`lib/csv-import-output.ts`
- **自動テストとテスト用データ** `__tests__/company-create-scope.test.ts`、`__tests__/company-write-guard.test.ts`、`__tests__/csv-import-groups.test.ts`、`__tests__/csv-import-yayoi.test.ts`、`__tests__/csv-upload.test.ts`、`__tests__/helpers/fake-supabase.ts`、`__tests__/journal-history.test.ts`、`__tests__/journal-save.test.ts`、`__tests__/journal-target-company.test.ts`、`__tests__/period-close-ui.test.ts`、`__tests__/supabase-error-handler.test.ts`、`__tests__/csv-import-batches.test.ts`、`__tests__/helpers/csv-import.ts`
- **仕様・設計判断・変更履歴** `CHANGELOG.md`、`docs/10-architecture/security.md`、`docs/20-database/functions-rpc.md`、`docs/20-database/migrations.md`、`docs/20-database/tables.md`、`docs/30-features/csv-import.md`、`docs/30-features/journal-history.md`、`docs/40-decisions/README.md`、`docs/40-decisions/ADR-0020-csv-import-trace.md`
- **手動マイグレーション一式** `supabase/manual-migrations/20261205120000_csv_import_trace.sql`、`supabase/manual-migrations/20261205120000_csv_import_trace.test.sql`、`supabase/manual-migrations/20261205120000_csv_import_trace_apply.md`、`supabase/manual-migrations/20261205120000_csv_import_trace_rollback.sql`

## 試用DBへの適用記録（2026-12-05）

利用者がSQL Editorで実行した結果。DBは試用環境（架空データのみ）。

| 手順 | 結果 |
| --- | --- |
| 1 適用前のDB確認 | `postgres`、`read committed`、旧RPCあり、新バッチ表なし。 |
| 2 適用前の件数 | 仕訳5,257、履歴5,292、中間行7,294、未処理1,148。 |
| 3 変更SQL | コミット `0619536` 版を適用した（実行時の出力は未記録）。 |
| 5 テストSQL（1回目） | 本登録で `CSV_IMPORT_REGISTRATION_FAILED`（元CSVの行番号 5）。摘要なしの単純仕訳で `journal_entries.description`（NOT NULL）に NULL を入れていた。許可外のエラーを業務コードにまとめる仕様のため、原因が隠れた。 |
| 修正 | 変更SQLを `coalesce(r.raw_description, '')` に修正し、適用済みDB用に `20261205120100_csv_import_trace_fix_description.sql`（`register_csv_import_entries` の `create or replace`）を実行した。 |
| 5 テストSQL（2回目） | 期の確定（284行目付近）が、検証会社に財務諸表区分と繰越先がないため `PERIOD_CLOSE_CHECK_FAILED`（E3・E4）。テストSQLの前提不足で、変更SQLの不具合ではない。 |
| 5 テストSQL（3回目） | 区分と繰越先の設定を加えたテストSQLが `TEST RESULT: ALL PASSED (phase E CSV import trace)` で終了。 |

**2026-12-06に実施。** 手順4（移行結果の件数は適用前と一致）、独立した2接続の同時実行（同じ会社の同じ期・別の期、貸借の遅延制約の失敗）、アプリ切替後のブラウザー確認（独自形式・弥生形式、再取込の警告、照合CSV、削除後の履歴、生成元表示、中間行の編集、期の削除）、1,200仕訳の取込。いずれも想定どおりだった。1,200仕訳の取込は待ち時間が長くブラウザーが固まった。詳細は [検証記録](../../docs/60-testing/manual-verification.md#フェーズeの実機同時実行の確認2026-12-06) を参照。

`schema.sql` は、同日に試用DBの定義ダンプで置き換えた。

**日本語IME（Edge・Google日本語入力）。** 2026-12-06に別途確認した。取込画面に日本語を打つ欄はなく、仕訳日記帳と履歴画面の入力欄で確認した。 [検証記録](../../docs/60-testing/manual-verification.md#日本語入力の実機確認2026-12-06)

**修正前の版を適用する場合の注意。** 修正前の版を適用済みのDBでは、変更SQLを再実行せず修正パッチだけを実行する。これから適用するDBは、修正後の変更SQLだけでよい。
