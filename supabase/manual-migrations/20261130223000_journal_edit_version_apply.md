# 仕訳の版照合の適用手順

試用DBへは2026-11-30に適用済みです。事前調査（1-1〜1-3）、変更SQLの適用、適用後の定義確認と検証SQL、日記帳の保存・一括変更の確認を行いました。3-1（PostgREST経由）と3-2（独立した接続での同時実行）は、2026-12-12に試用DBで実施しました（[3-1の結果](#試用dbでのpostgrest経由の確認2026-12-12)・[3-2の結果](#試用dbでの実施結果2026-12-12)）。以下は、ほかの環境へ適用するときの手順として残します。

## 1. 適用前の確認

対象DBの定義・データをバックアップします。次のSQLは、ブロックごとに1回ずつ実行してください。結果には件数だけを記録します。 [バックアップと復元](../../docs/50-operations/backup-restore.md)

### 1-1. 明細摘要のある明細

1回実行します。期待する結果は非負の整数が1行です。0件なら、現行RPCが明細摘要にNULLを設定する挙動を前提に進めます。1件以上なら、元帳編集を有効にする前に摘要の保持方法を決めます。

```sql
select count(*) as lines_with_description
from public.journal_lines
where description is not null;
```

### 1-2. 版がNULLの仕訳

1回実行します。期待する結果は非負の整数が1行です。1件以上なら、対象行の版を補うか、元帳の編集対象外とするかを決めます。現行アプリの版を省略する保存は従来どおり使えます。

```sql
select count(*) as entries_without_version
from public.journal_entries
where updated_at is null;
```

### 1-3. 対象RPC

1回実行します。期待する結果は末尾が `text` の6引数の関数が1行です。定義と権限を確認し、差があれば適用前に調べます。

```sql
select p.oid::regprocedure as rpc,
       pg_get_functiondef(p.oid) as definition,
       p.proacl as acl
from pg_proc p
where p.pronamespace = 'public'::regnamespace
  and p.proname = 'update_journal_entry';
```

## 2. 変更SQLの適用

まず、架空データだけを使う検証DBで以下の手順を試します。対象DBで適用する場合は、書き込みが止まっている時間帯に変更SQLの全文を1回で実行します。関数の差し替え、トリガー作成、権限、PostgRESTのスキーマキャッシュ更新通知は同じトランザクションに含めています。 [変更SQL](20261130223000_journal_edit_version.sql)

## 3. 適用後の確認

1-3のSELECTを1回実行します。期待する結果は、末尾に `p_expected_updated_at timestamptz DEFAULT NULL` がある7引数の関数が1行です。次に検証SQLの全文を1回で実行します。期待する結果は `TEST RESULT: ALL PASSED` の例外です。この例外でテストデータを取り消します。 [検証SQL](20261130223000_journal_edit_version.test.sql)

隔離した検証DBで、既存の仕訳保存・伝票番号・貸借一致・年度確定のテストも、各ファイルの指示どおり全文を1回ずつ実行します。結果に `ALL PASSED` が出ることを確認します。 [SQLテスト](../../docs/60-testing/sql-tests.md)

### 3-1. PostgREST経由での互換性

検証用の会社・未確定期に架空の単純仕訳を作り、アプリと同じロールで `POST /rpc/update_journal_entry` を呼びます。現行アプリと同じ6キー（`p_entry_id`、`p_date`、`p_description`、`p_reference_number`、`p_lines`、`p_supplement`）だけを送ります。期待する結果はHTTP 204で、再取得で変更した摘要を確認できます。続けて、取得した版を `p_expected_updated_at` に文字列で渡す保存と、古い版で `P0001 / ENTRY_MODIFIED` になることを確認します。HTTPの確認は、DOブロックで行うSQLテストとは別に記録します。

#### 試用DBでのPostgREST経由の確認（2026-12-12）

利用者が、試用DBのPostgRESTに、アプリと同じanonキーでPowerShell 7.6の `Invoke-WebRequest` から要求を送った。anonキーは `.env.local` から変数に読み込み、画面には表示していない。試験データは、SQL Editorで固定ID（`5e690000-0000-4000-8000-0000000000f1`〜`f4`）と英字の名前を使い、会社・科目2件・期を作り、`create_journal_entry` で単純仕訳1件を作った。版は `ConvertFrom-Json -DateKind String` で文字列のまま受け取り、マイクロ秒まで保った。

| 手順 | 結果 |
|---|---|
| `GET /rest/v1/journal_entries` で仕訳と版を取得 | `updated_at` がマイクロ秒付きの文字列で返った |
| 版を送らない6キーで `POST /rest/v1/rpc/update_journal_entry` | HTTP 204。再取得で摘要が変わり、版が新しくなった |
| 再取得した版を `p_expected_updated_at` に文字列で渡して保存 | HTTP 204 |
| 同じ（古くなった）版を渡して保存 | HTTP 400、`{"code":"P0001","details":null,"hint":null,"message":"ENTRY_MODIFIED"}` |
| 最終状態 | 摘要は2回目の保存の値で、拒否した保存の値ではない。仕訳履歴（SQL Editorで確認）は `1 CREATE`・`2 UPDATE`・`3 UPDATE` の3版 |

片付けはSQL Editorの `DO` ブロックで、3-2と同じ順序で削除し、会社・科目・期・仕訳・仕訳履歴・旧ログの件数がすべて0であることを確認した。

### 3-2. 独立した接続での同時実行

隔離した検証DBで、同じ仕訳の `updated_at` と全明細を控えます。接続Aでトランザクションを開始し、日記帳の一括変更と同じ日付・摘要のUPDATEを実行して、コミット前に止めます。接続Bで控えた版を指定して保存RPCを実行します。

接続Bが待機することを確認してから接続Aをコミットします。期待する結果は、接続Bが `P0001 / ENTRY_MODIFIED` で終了し、再取得で接続Aの日付・摘要が残ることです。確認には使い捨ての検証DBを使います。

#### 試用DBでの実施結果（2026-12-12）

利用者が試用DB（Supabase・PostgreSQL 17.6）に、psql 17.12の2接続（Session pooler・ポート5432）でつないで実施した。2接続とも `postgres` ロールで、`read committed`。`statement_timeout` は2分で、バックエンドのプロセスIDは別だった。

2026-12-03から仕訳の直接UPDATEは閉じているため、接続Aの一括変更は日記帳と同じ `bulk_update_journal_entries` で行った。試験データは、SQL Editorで固定ID（`5e690000-0000-4000-8000-0000000000e1`〜`e4`）と英字の名前を使い、会社・科目2件・期を作り、`create_journal_entry` で単純仕訳1件（金額100）を作った。

| 手順 | 結果 |
|---|---|
| B：仕訳の `updated_at` を控える | 控えた版と現在の版が一致 |
| A：`begin` → `bulk_update_journal_entries` で日付を2099-06-01、摘要を `ZZ by A` に変更（未コミット） | 空の行が1つ返った |
| B：控えた版を `p_expected_updated_at` に指定し、日付・摘要・金額200の明細で `update_journal_entry` | 14,511 ms待機し、Aのコミット後に `ENTRY_MODIFIED` で拒否された |
| 最終状態 | 日付2099-06-01・摘要 `ZZ by A`・版は更新済み。明細は100のまま。仕訳履歴は `1 CREATE`・`2 BULK_UPDATE` の2版で、Bの保存は記録されていない |
| B：最新の版を取り直して同じ保存 | 待機せずに成功。明細は200、仕訳履歴は `3 UPDATE` が加わった |

片付けはSQL Editorの `DO` ブロックで、仕訳・旧ログ・仕訳履歴・期・科目・会社の順に削除し、件数がすべて0であることを確認した。手順は[年度確定の同時実行の片付け](20261115120000_period_close_concurrency.md#試用dbでの実施結果2026-12-11)と同じ順序（確定済みの期の解除と繰越先の解除は不要）。

## 4. ロールバック

元帳の編集を無効にして書き込みを止め、ロールバックSQLの全文を1回で実行します。適用後に保存した仕訳と更新時刻は保持します。1-3のSELECTを1回実行し、旧6引数のRPCが1行であることを確認します。現行アプリと同じHTTPリクエストも再確認します。 [ロールバックSQL](20261130223000_journal_edit_version_rollback.sql)

## 5. 適用後の定義と記録

以下が適用後の `supabase/schema.sql` で照合する差分です。定義と権限のSQLは変更SQLに含まれています。

- `update_journal_entry` の6引数の定義とACLが7引数に置き換わる。行ロック後に版が不一致なら `ENTRY_MODIFIED` を返す。ヘッダー更新から明細の全置換までの順序は維持する。
- `touch_journal_entry_updated_at()` と `journal_entries` の `BEFORE UPDATE` トリガーが増える。直前の版より新しい時刻を設定し、訂正履歴や確定・期範囲のガードの条件を変えない。
- 両関数は `anon`／`authenticated` に `EXECUTE` を付与し、`PUBLIC` から取り消す。

適用先の `public` を `pg_dump --schema=public --schema-only --no-owner` で取得し、上記を照合して `supabase/schema.sql` を更新します。RPC一覧・エラーコード、トリガー一覧・本数、適用履歴に反映し、確認した環境と結果を記録します。 [定義ダンプの更新手順](../../docs/50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する) [RPCの仕様](../../docs/20-database/functions-rpc.md) [トリガーの仕様](../../docs/20-database/triggers-constraints.md) [適用履歴](../../docs/20-database/migrations.md)
