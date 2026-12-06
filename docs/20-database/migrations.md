---
status: 現行
verified: 2026-12-06 @ f37bdf6
code: [supabase/schema.sql, supabase/manual-migrations]
related: [README.md, functions-rpc.md, triggers-constraints.md, security-rls.md, ../60-testing/manual-verification.md, ../60-testing/sql-tests.md]
---

# 手動マイグレーション

[手動マイグレーション](../../supabase/manual-migrations/) には61ファイルがある。変更SQLが19本（修正パッチと権限の追加付与を含む）、テストSQLが17本（うち1本はローカル専用）、ロールバック専用SQLが7本、適用手順・同時実行手順・検証報告が18本。

変更SQLは既存DBに対してSupabase SQL Editorで手動適用し、Supabase CLIのマイグレーション履歴には登録しない。[スキーマ](../../supabase/schema.sql) は2026-12-06に試用DBから取得した `public` の定義ダンプ（`pg_dump` 17.12、サーバー17.6）で置き換えた。フェーズE、CSV取込RPCの性能改善、CSVの分割送信（ADR-0021 段階1）を反映済み。収録時に改行をLFへそろえた。段階2の切り替え検証には段階1のダンプを使う。 [定義ダンプの更新手順](../50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)

## 変更SQLの順序と本番適用履歴

変更SQLを適用順に並べる。適用日と結果は下の表に記録する。変更内容や検証方法は各SQL・適用手順・検証報告を参照。ファイル名の時刻は適用日時の証跡としては扱わない。 [DB変更の手順](../50-operations/db-change-procedure.md)

| 順 | 変更SQL | 変更内容 | 適用・確認 | 関連ファイル |
| --- | --- | --- | --- | --- |
| 1 | [20261101000000_suppress_chained_update_logs.sql](../../supabase/manual-migrations/20261101000000_suppress_chained_update_logs.sql) | 仕訳明細による連鎖UPDATEを訂正履歴から除外し、既存表から不要な権限を剥奪。 | 2026-11-01。訂正履歴の修正と権限の剥奪が完了。 | — |
| 2 | [20261101180000_atomic_journal_save.sql](../../supabase/manual-migrations/20261101180000_atomic_journal_save.sql) | 仕訳の新規・編集・CSV本登録をRPC化。仕訳明細の金額・期の範囲を検査。 | 2026-11-01。適用後にアプリをRPC呼び出しへ切り替え。 | [テストSQL](../../supabase/manual-migrations/20261101180000_atomic_journal_save.test.sql) |
| 3 | [20261101180100_enforce_journal_balance.sql](../../supabase/manual-migrations/20261101180100_enforce_journal_balance.sql) | 借貸を検査する遅延制約トリガーと同一仕訳への明細変更の直列化。 | 2026-11-01。アプリの保存経路をRPCに切り替えた後に適用。 | [テストSQL](../../supabase/manual-migrations/20261101180100_enforce_journal_balance.test.sql)・[同時実行](../../supabase/manual-migrations/20261101180100_concurrency_test.md) |
| 4 | [20261104180000_add_entry_supplement.sql](../../supabase/manual-migrations/20261104180000_add_entry_supplement.sql) | 仕訳補足列と新規・編集RPCの末尾引数を追加。 | 2026-11-04。テスト20項目が通過。 | [テストSQL](../../supabase/manual-migrations/20261104180000_add_entry_supplement.test.sql) |
| 5 | [20261110170000_auto_reference_number.sql](../../supabase/manual-migrations/20261110170000_auto_reference_number.sql) | 伝票番号を整数に変更し、会計期単位の採番・一意性を追加。元帳のビューを再作成。 | 2026-11-11までに適用。本番テスト45項目が通過。 | [テストSQL](../../supabase/manual-migrations/20261110170000_auto_reference_number.test.sql)・[適用・同時実行](../../supabase/manual-migrations/20261110170000_auto_reference_number_apply.md) |
| 6 | [20261112120000_company_support.sql](../../supabase/manual-migrations/20261112120000_company_support.sql) | 会社・初期科目・複合外部キーを追加し、既存データに所属会社を設定。 | 2026-11-12。本番適用時のテスト135項目が通過。 | [テストSQL](../../supabase/manual-migrations/20261112120000_company_support.test.sql)・[適用](../../supabase/manual-migrations/20261112120000_company_support_apply.md) |
| 7 | [20261112150000_company_archive.sql](../../supabase/manual-migrations/20261112150000_company_archive.sql) | 会社のアーカイブフラグを追加。 | 2026-11-13の本番ダンプ照合で列を確認。11-14の本番再検証でテスト7項目が通過。 | [テストSQL](../../supabase/manual-migrations/20261112150000_company_archive.test.sql)・[適用](../../supabase/manual-migrations/20261112150000_company_archive_apply.md) |
| 8 | [20261114180000_opening_balances.sql](../../supabase/manual-migrations/20261114180000_opening_balances.sql) | 手動期首残高3表、導出・繰越・手動設定のRPCを追加。 | 2026-11-14。本番適用時のテスト52項目が通過。 | [テストSQL](../../supabase/manual-migrations/20261114180000_opening_balances.test.sql)・[適用](../../supabase/manual-migrations/20261114180000_opening_balances_apply.md)・[同時実行](../../supabase/manual-migrations/20261114180000_opening_balances_concurrency.md) |
| 9 | [20261114190000_grant_opening_balance_account_ok.sql](../../supabase/manual-migrations/20261114190000_grant_opening_balance_account_ok.sql) | 明細トリガーから呼ぶ `opening_balance_account_ok` の `EXECUTE` を `anon`／`authenticated` に付与。 | 2026-11-14。付与漏れの修正として本番へ手動適用。本体の変更SQLにも反映済み。 | — |
| 10 | [20261115120000_period_close.sql](../../supabase/manual-migrations/20261115120000_period_close.sql) | 年度確定・解除、確定前チェック、変更ガードと確定履歴を追加。 | 2026-11-15。本番テスト165項目が通過し、同日の本番ダンプで定義を確認。 | [テストSQL](../../supabase/manual-migrations/20261115120000_period_close.test.sql)・[ローカル専用テストSQL](../../supabase/manual-migrations/20261115120000_period_close.test_local.sql)・[適用](../../supabase/manual-migrations/20261115120000_period_close_apply.md)・[同時実行](../../supabase/manual-migrations/20261115120000_period_close_concurrency.md)・[SQL検証報告](../../supabase/manual-migrations/step3-sql-report.md) |
| 11 | [20261129120000_import_staging_compound.sql](../../supabase/manual-migrations/20261129120000_import_staging_compound.sql) | 弥生形式の複合仕訳を本登録するための中間表とRPCを変更し、補助科目の本登録を全形式で反映する。 | 2026-11-29にSupabaseの試用環境（テストデータのみ）に適用。結果は下記。 | [テストSQL](../../supabase/manual-migrations/20261129120000_import_staging_compound.test.sql)・[適用](../../supabase/manual-migrations/20261129120000_import_staging_compound_apply.md)・[同時実行](../../supabase/manual-migrations/20261129120000_import_staging_compound_concurrency.md) |
| 12 | [20261130223000_journal_edit_version.sql](../../supabase/manual-migrations/20261130223000_journal_edit_version.sql) | 編集時の版照合を追加し、ヘッダーの一括変更でも版を更新する。 | ローカルの検証DBで確認済み。2026-11-30に試用DBへ適用し、7引数の関数と権限、検証SQLの通過、日記帳の保存・一括変更を確認。2026-12-03に `schema.sql` へ反映済み。 | [テストSQL](../../supabase/manual-migrations/20261130223000_journal_edit_version.test.sql)・[適用、事前調査、同時実行](../../supabase/manual-migrations/20261130223000_journal_edit_version_apply.md)・[ロールバックSQL](../../supabase/manual-migrations/20261130223000_journal_edit_version_rollback.sql)・[ローカルでの結果](../60-testing/sql-tests.md#記録にある検証範囲) |
| 13 | [20261203150000_journal_entry_versions.sql](../../supabase/manual-migrations/20261203150000_journal_entry_versions.sql) | 仕訳履歴の段階1。版の記録、一括変更・削除のRPC、入力日時の固定を追加。 | 2026-12-03に利用者が試用DBへ手動適用。実効権限、段階1と既存の版照合のSQLテスト、5操作の画面確認を記録。`schema.sql` へ反映済み。 | [テストSQL](../../supabase/manual-migrations/20261203150000_journal_entry_versions.test.sql)・[適用記録と同時実行手順](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)・[ロールバック](../../supabase/manual-migrations/20261203150000_journal_entry_versions_rollback.sql) |
| 14 | [20261203170000_close_journal_write_paths.sql](../../supabase/manual-migrations/20261203170000_close_journal_write_paths.sql) | 仕訳履歴の段階2。直接書き込み権限を閉じ、現存仕訳の `BASELINE` を追加。 | 2026-12-03に利用者が試用DB（PostgreSQL 17.6）へ手動適用。実効権限（対象表16行・関数3行）が期待どおりで、段階2・仕訳保存88項目・採番45項目・年度確定169項目のSQLテストが `ALL PASSED`。4,104件すべてに `BASELINE` を1件ずつ追加（余分0件）。日記帳の一括変更・単票削除・一括削除、元帳編集と競合通知、CSV本登録、読み取り系の画面は利用者が画面確認。独立した検証DBでの実移行をまたぐ `BASELINE` 検証と2接続の確認は未実施。`schema.sql` へ反映済み。 | [テストSQL](../../supabase/manual-migrations/20261203170000_close_journal_write_paths.test.sql)・[適用・切り替え検証](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md)・[ロールバック](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_rollback.sql) |
| 15 | [20261204120000_journal_history_read.sql](../../supabase/manual-migrations/20261204120000_journal_history_read.sql) | 指定会社の仕訳履歴を検索・分割取得する読み取りRPC2本。 | 2026-12-04に利用者が試用DBへ手動適用。テストSQLが `TEST RESULT: ALL PASSED (仕訳履歴の読み取り)` で終了。総4,125版・8,795明細、うち `BASELINE` 4,104版。 | [テストSQL](../../supabase/manual-migrations/20261204120000_journal_history_read.test.sql)・[適用・検証記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)・[ロールバック](../../supabase/manual-migrations/20261204120000_journal_history_read_rollback.sql) |
| 16 | [20261205120000_csv_import_trace.sql](../../supabase/manual-migrations/20261205120000_csv_import_trace.sql) | ファイル単位のバッチと照合結果、再取込確認、仕訳の生成元を追加。 | 2026-12-05に利用者が試用DBへ手動適用（コミット `0619536` 版の変更SQL）。直後のテストSQLが本登録の摘要NULLで失敗したため、同日に修正パッチ [20261205120100_csv_import_trace_fix_description.sql](../../supabase/manual-migrations/20261205120100_csv_import_trace_fix_description.sql) を適用し、修正済みのテストSQLが `TEST RESULT: ALL PASSED (phase E CSV import trace)` で終了。2026-12-06に、手順4の移行結果の確認、2接続の同時実行、アプリ切替後のブラウザー確認を実施し、いずれも想定どおりだった（[検証記録](../60-testing/manual-verification.md#フェーズeの実機同時実行の確認2026-12-06)）。同日に `schema.sql` をダンプで置き換えた。日本語IME（Edge・Google日本語入力）は2026-12-06に別途確認した。 | [テストSQL](../../supabase/manual-migrations/20261205120000_csv_import_trace.test.sql)・[適用](../../supabase/manual-migrations/20261205120000_csv_import_trace_apply.md)・[ロールバック](../../supabase/manual-migrations/20261205120000_csv_import_trace_rollback.sql) |
| 17 | [20261206150000_csv_import_rpc_performance.sql](../../supabase/manual-migrations/20261206150000_csv_import_rpc_performance.sql) | 中間行の検索・集計、バッチ内採番と例外処理を効率化する。 | 2026-12-06に利用者が試用DBに適用し、性能改善とフェーズEのSQLテスト2本が成功。索引と新しい採番処理の存在、適用前後の `statement_timeout` 一致を確認。適用後の定義ダンプを `schema.sql` に収録し、変更した関数2本と追加索引1本を照合した。 | [テストSQL](../../supabase/manual-migrations/20261206150000_csv_import_rpc_performance.test.sql)・[適用・計測](../../supabase/manual-migrations/20261206150000_csv_import_rpc_performance_apply.md)・[ロールバック](../../supabase/manual-migrations/20261206150000_csv_import_rpc_performance_rollback.sql) |
| 18 | [20261206222500_csv_import_chunked_upload.sql](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload.sql) | CSV取込の中間表への登録を分割送信にする（ADR-0021 段階1）。送信中の内部表3つと、開始・追加・送信確定・破棄・一覧のRPCを追加。 | 2026-12-06に利用者が試用DBへ手動適用。前提確認、内部表3つの実効権限（3表×3ロールで `rls` が `true`、`can_access` が `false`）、テストSQLの `TEST RESULT: ALL PASSED (CSV import chunked upload)` を確認。アプリ切り替え後に架空の少量CSVで、追加1回での送信、送信確定後の確認画面、本登録と照合結果の表示を利用者が画面確認。適用後の定義ダンプを `schema.sql` に収録し、追加分（表3・関数6・制約・索引・RLS・権限）と `pg_dump` の版表記以外に差分がないことを照合した。試用DBでの2接続の競合確認と、同じファイルを2回続けて選んだときの事前の重複確認は未実施。 | [テストSQL](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload.test.sql)・[適用・計測](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload_apply.md)・[ロールバック](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload_rollback.sql) |

### 弥生CSV複合仕訳のDB適用結果（2026-11-29）

- SQL Editorの結果は、新規テスト35/35、`atomic_journal_save` 88/88、`enforce_journal_balance` 18/18、`auto_reference_number` 45項目、`company_support` 136項目、`period_close` 165項目で、いずれも `ALL PASSED`。
- 適用後の中間表は42行（未処理2、処理済み40）。既存行の追加5列はすべてNULL。適用前の件数は記録がなく、前後比較はできない（検証不可のため対象外とした）。
- `schema.sql` は適用後のDBの `pg_dump` に置き換え済み。削除と本登録の同時実行テストは未実施。架空CSVの画面確認は別途実施した。 [ブラウザーでの確認範囲](../60-testing/manual-verification.md#弥生csvの複合仕訳)

## 適用順の前提

- 仕訳の変更は、連鎖UPDATEのログ除外 → 原子化（A） → アプリの全保存経路をRPCに切り替えて確認 → 借貸一致の遅延制約（B）の順。Bの適用後、ヘッダーだけの挿入はコミットできない。
- 会社のアーカイブは会社対応の後、期首残高は繰越先を持つ会社対応後のスキーマに適用する。初回の期首残高適用後、補助関数の実行権限不足で `anon` の保存に失敗したため、同日に追加の `GRANT` を適用した。期首残高の更新版テスト66項目は、11-15の年度確定適用後にも本番で通過した。
- 年度確定は期首残高と繰越の導入後に適用する。11-15の記録では適用前後の件数を照合し、年度確定に加えて会社対応・アーカイブ・期首残高のテストが通過した。SQL検証報告にある本番適用保留の記載は、適用前の検証段階の記録。
- 弥生CSVの複合仕訳対応を導入するときは、DB変更の適用と確認を先に済ませ、パーサーと確認画面を同じ版で切り替える。補助科目の反映はDB変更の適用後から全形式に及ぶ。パーサーと確認画面は2026-11-29に `main`（`d2017b5`）へマージ済み。 [適用手順](../../supabase/manual-migrations/20261129120000_import_staging_compound_apply.md)
- 仕訳履歴の段階1は版照合の後にDBへ適用し、その後で日記帳の一括変更・削除をRPCへ切り替える。直接書き込みの閉鎖と `BASELINE` の段階2は、アプリ切り替えの確認後に適用した。 [段階1の適用手順](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)

## テストSQLと同時実行確認

- 通常の `.test.sql` はDOブロックで検証し、最後に意図的に例外を発生させてロールバックする。成功の判定は例外メッセージ内の `ALL PASSED`。遅延制約の対象テストは `SET CONSTRAINTS … IMMEDIATE` で判定を前倒しする。
- 年度確定の `.test_local.sql` はローカル検証用。`session_replication_role = replica` を使うため、本番では通常の `.test.sql` を使う。
- 同時実行の手順は、通常のテストSQLと別に複数接続で確認する。年度確定の同時実行手順はローカル検証の記録があり、本番では未実施と記録されている。
