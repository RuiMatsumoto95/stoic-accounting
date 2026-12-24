---
status: 現行
verified: 2026-12-18 @ ae16f71 # 新規Supabaseへの復元手順は未実行
code: [supabase/schema.sql, supabase/manual-migrations/20261115120000_period_close_apply.md, supabase/manual-migrations]
related: [README.md, db-change-procedure.md, denshi-books/acceptance.md, denshi-books/test5-preparation.md, self-host.md, ../20-database/tables.md, ../60-testing/sql-tests.md]
---

# バックアップと復元

DB変更前に `public` スキーマを定義・データ込みで取得し、別のDBに復元できることを確かめます。リポジトリの `supabase/schema.sql` は定義のみです。以下は、架空データを入れたDBを対象にした取得・復元の手順です。 [年度確定の適用前の手順](../../supabase/manual-migrations/20261115120000_period_close_apply.md#0-適用前必ずやる)・[PostgreSQLの pg_dump](https://www.postgresql.org/docs/17/app-pgdump.html)

## 取得と保管

1. 対象DBを確認し、PostgreSQLの接続設定を用意します。以下の例の `stoic-backup-source` と `stoic-restore-test` は、接続元と復元先に個別に割り当てる接続サービス名です。接続サービスファイルで、接続先・DB名・ユーザーをそれぞれ設定します。認証情報やダンプは公開リポジトリに置かず、ダンプは暗号化してアクセスを制限した場所に保管します。 [PostgreSQLの接続サービスの設定](https://www.postgresql.org/docs/17/libpq-pgservice.html)
2. `pg_dump` でカスタム形式のファイルを作成します。終了コードとファイルを確認し、`pg_restore --list` で対象テーブルの定義・データと権限の項目があることを確認します。

   ```sh
   pg_dump --dbname="service=stoic-backup-source" --schema=public --format=custom --file=stoic-backup.dump
   pg_restore --list stoic-backup.dump
   ```

3. 暗号化して保管したファイルを保管先から取り出せることを確認します。取得・保管・復元それぞれの結果を記録します。

## 別のDBでの復元

1. 検証専用の空のPostgreSQLを別に用意します。取得したアーカイブが参照するロールと、権限を復元するための権限を確認します。現行の定義では `anon`・`authenticated`・`service_role`・`supabase_admin`・`csv_import_worker` が参照されます。復元先に存在しないロールは、その検証環境でログイン不可のロールとして作成します。
2. 目録に `public` スキーマの作成が含まれると、復元先に同名のスキーマがある場合に衝突します。**復元専用に作った空のDB**で、対象と中身を確認したうえで、空の `public` を `DROP SCHEMA public;` で取り除きます。復元時に元の所有者は引き継がない設定を使い、付与権限は復元の対象にします。

   ```sh
   pg_restore --exit-on-error --no-owner --dbname="service=stoic-restore-test" stoic-backup.dump
   ```

3. 終了コードを確認します。失敗した場合はエラーの原因を調べ、次の試行は空の検証DBからやり直します。成功時は表の件数・内容、制約、RLSポリシー、付与権限を取得時の記録と照合し、仕訳保存、期首残高、年度確定・解除のSQLテストを実行します。 [PostgreSQLの pg_restore](https://www.postgresql.org/docs/17/app-pgrestore.html)・[SQLテスト](../60-testing/sql-tests.md)

## 新しいSupabaseプロジェクトへの復元（未実行）

2026-12-24に試用DBの会計データをすべて削除しました。以下の手順で `stoic-trial` を取得元にする場合は、先に架空データを作り直します。 [削除の記録](../60-testing/manual-verification.md#試用dbの会計データの全削除2026-12-24)

データを失っても、アプリで帳簿を開ける状態に戻せるかを確かめる手順です。実運用の環境を決めるときに一度実施します。優良な電子帳簿の[受入手順](denshi-books/acceptance.md)の必須項目ではありません。**この手順は一度も実行していません。** 失敗した箇所は、エラーを記録して手順を直します。

2026-12-22に新規プロジェクトで作った運用環境（PostgreSQL 17.12）の定義を段階4で照合したときは、ダンプに列の `pg_attver` 設定が含まれていました。同じ日に別のPCの `pg_dump` 17.12（Windows版）で取得したダンプには含まれず、違いの原因は未確認です。取得したダンプに含まれるかを確認し、含まれる場合は復元先の版が対応しているかを先に確かめます。 [照合結果](new-environment.md#段階4定義と権限を照合する)

準備するものは次のとおりです。

- 本人が作成する、新しい空のSupabaseプロジェクト（作成できる数の上限は作成画面で確認）。実データでの復元は、アクセスを制限できる環境で行います。
- PostgreSQL 17の `pg_dump`・`pg_restore` と、接続サービス `stoic-trial`（取得元）・`stoic-restore-test`（復元先）。 [接続サービスファイル](db-change-procedure.md#定義ダンプをリポジトリへ収録する)
- リポジトリの外の、アクセスを制限したダンプの保管先。
- 取得時と同じコミットのアプリ。
- 照合用の値。件数と権限は下のSQL、帳簿は[試験5の架空データ](denshi-books/test5-preparation.md)の期待値を使えます。

### ダンプを取得する

取得してから照合が終わるまで、取得元のデータを変えません。以下はPowerShellで、ダンプを置くフォルダーに移動して1つずつ実行します。

```powershell
& "C:\Program Files\PostgreSQL\17\bin\pg_dump.exe" --dbname="service=stoic-trial" --schema=public --format=custom --password --file=stoic-backup.dump
```

```powershell
& "C:\Program Files\PostgreSQL\17\bin\pg_restore.exe" --list stoic-backup.dump | Where-Object { $_ -notmatch ' SCHEMA - public ' -and $_ -notmatch 'COMMENT - SCHEMA public' -and $_ -notmatch 'DEFAULT ACL .* supabase_admin$' } | Set-Content -Encoding ascii stoic-backup.toc
```

2つ目は、復元先に最初からある `public` の作成と、`postgres` では変更できない `supabase_admin` の既定権限を、復元の対象から外します。

### 復元先を準備する

**新しい復元先のプロジェクトでだけ**実行します。実行前にSQL Editorのプロジェクト名を確認してください。各ブロックは1回ずつ実行し、いずれも `Success. No rows returned` を期待します。

1. 取込ワーカーのロールを作ります。

```sql
CREATE ROLE csv_import_worker NOLOGIN;
```

新規プロジェクトの既定権限が残ると、復元した表に取得元より多い権限が付くため、先に取り消します。

2. 表の既定権限。

```sql
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM anon, authenticated, service_role;
```

3. シーケンスの既定権限。

```sql
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON SEQUENCES FROM anon, authenticated, service_role;
```

4. 関数の既定権限。

```sql
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM anon, authenticated, service_role;
```

### 復元して照合する

```powershell
& "C:\Program Files\PostgreSQL\17\bin\pg_restore.exe" --single-transaction --no-owner --use-list=stoic-backup.toc --dbname="service=stoic-restore-test" --password stoic-backup.dump
```

失敗した場合は全体が取り消されます。エラーを記録して、手順を直してからやり直します。

次の3つを、取得元と復元先のSQL Editorでそれぞれ1回ずつ実行し、結果が一致することを確認します。

1. 表ごとの件数。

```sql
SELECT table_name, (xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM public.%I', table_name), false, true, '')))[1]::text::bigint AS n FROM information_schema.tables WHERE table_schema = 'public' AND table_type = 'BASE TABLE' ORDER BY 1;
```

2. 表とビューの権限。

```sql
SELECT table_name, grantee, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privileges FROM information_schema.role_table_grants WHERE table_schema = 'public' AND grantee IN ('anon', 'authenticated', 'service_role', 'csv_import_worker') GROUP BY 1, 2 ORDER BY 1, 2;
```

3. 関数の権限。

```sql
SELECT oid::regprocedure::text AS function_name, coalesce(proacl::text, '(default)') AS acl FROM pg_proc WHERE pronamespace = 'public'::regnamespace ORDER BY 1;
```

拡張機能、定期実行、Supabase側の設定はダンプに含まれません。CSVの受付を使う場合は、定期実行の設定が別に必要です。

### 復元先でアプリを開く

試用環境向けの開発サーバーを止め、同じターミナルで復元先のURLとanonキーを環境変数に設定して起動します。環境変数は `.env.local` より優先され、ターミナルを閉じると消えます。

```powershell
$env:NEXT_PUBLIC_SUPABASE_URL = '<復元先のURL>'
```

```powershell
$env:NEXT_PUBLIC_SUPABASE_ANON_KEY = '<復元先のanonキー>'
```

```powershell
npm run dev
```

## 確認できた範囲

2026-12-22に、運用環境（PostgreSQL 17.12、[架空データ](../60-testing/manual-verification.md#運用環境での架空データの確認2026-12-22)入り）のダンプを、同じ17.12のローカルの使い捨てDBに復元しました。復元は `--exit-on-error --single-transaction --no-owner` でエラーなく終わりました。

- 29表の件数と内容の要約値、表・列・関数の権限、RLSとポリシー、制約、トリガーが、取得元と復元先で一致（差は0件）。
- 仕訳2件と明細5件、2026年の期首残高（現金・元入金とも104,500）、訂正・削除を含む仕訳の版5件、2025年の確定、確定時の科目名が残っている。
- 現行の定義を対象とするSQLテスト18本が、復元先の複製ですべて `ALL PASSED`。初期移行用の2本（補足追加、仕訳履歴の初期移行）は対象外。

復元先のアプリ画面での帳票の照合、新規Supabaseへの復元、暗号化した保管先からの取り出しは未実施です。ロールは復元の前に用意したため、ダンプだけでは復元できません。

2026-11-16の復元記録では、取得したアーカイブを別のPostgreSQL 17に復元し、17表の件数と内容を照合し、通常のSQLテスト8本が通過しました。ブラウザー上の帳票の照合および新規Supabaseへの復元は、この試験では未実施です。

`public` を対象とする取得範囲には、`auth` スキーマのアカウント、Supabase側の設定、DB全体に設定されるイベントトリガーは含まれません。環境全体を復旧する場合は、これらの設定とアプリの接続設定を別途用意し、復元後に確認します。 [自己ホストの前提と確認範囲](self-host.md)
