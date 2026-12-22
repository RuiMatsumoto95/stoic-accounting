---
status: 現行
verified: 2026-12-22 @ eb9d721 # 段階1〜6を新規Supabaseで実施。段階7はローカルへの復元まで、段階8は実施済み
code: [scripts/build-new-project-sql.mjs, supabase/seed/tax_codes.sql, supabase/schema.sql, .env.example, package.json, lib/supabase.ts]
related: [README.md, self-host.md, backup-restore.md, db-change-procedure.md, denshi-books/acceptance.md, ../10-architecture/security.md, ../90-notes/production-environment-handoff.md]
---

# 新しいSupabaseに運用環境を作る

試用環境とは別の、空のSupabaseプロジェクトにアプリの定義を入れ、手元のPCだけで使う環境を作る手順です。段階1〜5は2026-12-22に、無料プランの新規プロジェクト（東京、PostgreSQL 17.12）で実施しました。段階6は同日に架空データで実施し、段階7は同じ版のローカルのPostgreSQLへの復元まで確認しました。段階8の架空データの消去は実施済みで、段階9は未実施です。 [現在地と引継ぎ](../90-notes/production-environment-handoff.md)

## 前提

- 認証がないため、接続先のURLと公開用キーを知った人は帳簿を読み書きできます。アプリを公開せず、URL・キー・DBパスワードをリポジトリや問い合わせに書きません。 [セキュリティの現状](../10-architecture/security.md)
- 試用と運用は、Supabaseプロジェクト、アプリのフォルダー、接続サービス名、開くアドレスをすべて分けます。
- 無料プランは、利用が少ない状態が続くと一時停止します。バックアップは自分で取得します。 [無料プロジェクトの一時停止](https://supabase.com/docs/guides/platform/free-project-pausing)・[料金](https://supabase.com/pricing)

## 段階1　プロジェクトを作る

本人がSupabaseのダッシュボードで作成します。DBパスワードは試用と別のものを生成し、パスワード管理ソフトに保存します。リージョンは「Need a specific region?」から東京を選べます。

| Data access の項目 | 設定 | 理由 |
| --- | --- | --- |
| Enable Data API | 有効 | アプリがこのAPIを使う。 |
| Grant API access to new tables automatically | 無効 | 権限は `schema.sql` の定義で付ける。 |
| Enable RLS on new tables automatically | 無効 | RLSも `schema.sql` の定義で設定する。有効にしたときの適用は未確認。 |

## 段階2　接続サービスを登録する

「Connect」の **Session pooler**（ポート `5432`）のホスト名とユーザー名を、接続サービスファイルに試用とは別の名前で登録します。以下は `stoic-prod` とした例です。ユーザー名は `postgres.` にプロジェクトの識別子が続く形で、`postgres` だけでは `Invalid format for user or db_name` になります。 [接続サービスファイル](db-change-procedure.md#接続先の調べ方と取得コマンド)

次を実行し、`postgres`、`17` で始まる版、`0` が1行で出ることを確認します。

```powershell
& "C:\Program Files\PostgreSQL\17\bin\psql.exe" "service=stoic-prod" --password -c "select current_user, current_setting('server_version') as version, (select count(*) from information_schema.tables where table_schema = 'public') as public_tables;"
```

## 段階3　定義と税区分マスタを入れる

適用用のSQLを `supabase/.temp/new-project.sql`（Gitの対象外）に組み立てます。

```powershell
node scripts/build-new-project-sql.mjs
```

スクリプトは `schema.sql` から、新規プロジェクトで適用できない `public` の作成・コメントと `supabase_admin` の既定権限を除きます。初期の既定権限の取り消し、専用ロール `csv_import_worker`、税区分50件、CSV受付の設定行（受付は無効）を加えます。

リポジトリのフォルダーで、**全体を1回で実行**します。

```powershell
& "C:\Program Files\PostgreSQL\17\bin\psql.exe" "service=stoic-prod" --password -X -q --single-transaction -f supabase/.temp/new-project.sql
```

`tables` 29、`functions` 104、`tax_codes` 50、`companies` 0 が期待する結果です。失敗すると全体が取り消されます。`public` に表や関数がある場合は、何も変えずに停止します。件数は `eb9d721` 時点の定義のものです。

## 段階4　定義と権限を照合する

運用環境の定義を書き出し、`schema.sql` と比べます。

```powershell
& "C:\Program Files\PostgreSQL\17\bin\pg_dump.exe" --dbname="service=stoic-prod" --schema=public --schema-only --no-owner --password --file=supabase/.temp/prod-schema.sql
```

2026-12-22の照合では、表・関数・RLS・権限が一致しました。違いは次の2つです。

- `account_display_history_operation_check` の括弧の書き方。意味は同じ。
- 全273列の `SET (pg_attver=…)`。PostgreSQLの[属性の版管理](http://www.mail-archive.com/pgsql-committers@lists.postgresql.org/msg51353.html)で、ダンプに出力される。この設定を知らない版のPostgreSQLには復元できない可能性がある。段階7で別のPCの `pg_dump` 17.12が取得したダンプには含まれず、この設定を含むダンプの復元は未確認。 [確認できた範囲](backup-restore.md#確認できた範囲)

## 段階5　アプリを接続して起動する

1. 開発用とは別のフォルダーにリポジトリを複製し、`npm ci` を実行します。
2. そのフォルダーの `.env.local` に、運用環境のURLと **Publishable key**（`sb_publishable_…`）を設定します。変数名は `.env.example` のままです。Secret key（`sb_secret_…`）は使いません。
3. `npm run build` を実行します。
4. 次の指定で起動します。`-H 127.0.0.1` を付けると、待ち受けは起動したPCだけになります。PowerShellでは `npm` の代わりに `npm.cmd` を使うと、`--` 以降の指定が確実に渡ります。

```powershell
npm.cmd run start -- -H 127.0.0.1 -p 3100
```

5. `http://127.0.0.1:3100` を開きます。会社が0件なら「選択できる会社がありません」と会社の作成欄が出ます。

2026-12-22に、公開用キーで税区分50件と会社0件を読み取り、会社の作成欄が表示されることを確認しました。公開用キーでの保存とPDFの生成は段階6で確認しました。

## 段階6　架空データで確認する

架空の会社で、保存・訂正・削除・履歴・帳票・年度確定を確認します。2026-12-22に[試験5の架空データ](denshi-books/test5-preparation.md)で実施し、期待値と一致しました。 [確認記録](../60-testing/manual-verification.md#運用環境での架空データの確認2026-12-22)

## 段階7以降

1. バックアップを取得し、別の環境への復元を試す（ローカルのPostgreSQLへの復元は2026-12-22に実施済み。新規Supabaseへの復元は未実施）。 [バックアップと復元](backup-restore.md)
2. 架空データを消し、税区分と設定だけの状態に戻す。2026-12-22に実施済み。 [消す手順と結果](../../supabase/manual-migrations/20261222230000_clear_fictional_data_apply.md)
3. 実際の会社、会計期、科目、期首残高、処理サイクルを登録する。
4. 備付け管理表とシステム関係書類の記入欄を埋め、試験6を行う。 [受入手順](denshi-books/acceptance.md#試験6備付開始前の運用確認)

## 必要になったときに設定するもの

大量のCSVをDB内で本登録する受付は、新規プロジェクトでは無効です。使う場合は `pg_cron` を有効にし、定期実行の登録と動作確認が別に必要です。通常のCSV取込は同期の本登録を使います。運用環境での取込は未確認です。 [CSV受付の適用手順](../../supabase/manual-migrations/20261207170000_csv_import_background_apply.md)

## 適用前の検証

2026-12-22に、Supabaseと同じ名前のロールを用意したローカルのPostgreSQL 17.11で、段階3のSQLを先に適用しました。再取得した定義は、並び順・括弧の書き方・ダンプの版表記を除いて `schema.sql` と一致しました。SQLテスト20本のうち現行定義向けの18本が `ALL PASSED` で、残る2本は旧定義専用のテストです。運用環境ではSQLテストを実行していません。 [旧定義専用のテスト](../60-testing/sql-tests.md)
