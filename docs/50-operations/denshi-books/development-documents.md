---
status: 現行
verified: 2026-12-14 @ 6202bad
code: [supabase/schema.sql, supabase/manual-migrations, lib/journal-save.ts, lib/journal-query.ts, lib/journal-history.ts, lib/ledger-output.ts, lib/csv-export.ts, lib/reports/ledger.ts, lib/account-master.ts, components/ledger, app/journals/page.tsx, app/journal-history/page.tsx]
related: [README.md, system-overview.md, operation-manual.md, acceptance.md, ../../20-database/tables.md, ADR-0012, ADR-0018, ADR-0019, ADR-0020, ADR-0022, ADR-0023]
---

# 開発に際して作成した書類

調査基点は `6202bad` です。対応先の仕様書、設計判断、適用記録を使用版に対応させて参照します。コミットは実装や設計判断の根拠を示し、実際に使用する各版は管理表で記録します。 [備付け管理表](register-control.md)

## 設計書と実装の対応

| 項目 | 文書が説明すること | 主な根拠コミット・文書 |
| --- | --- | --- |
| データ構造 | 会社と会計期、仕訳ヘッダーと借貸明細、科目・税区分、複合外部キー、固定IDの由来 | `6202bad` 時点の定義、`40fe5f6` 固定IDの表示。 [表とビュー](../../20-database/tables.md)・[固定IDの設計（ADR-0019）](../../40-decisions/ADR-0019-journal-history-view-and-fixed-id.md) |
| 入力・取込 | 保存RPCでの貸借一致と採番、元CSVの行・取込バッチ・本登録仕訳の対応、受付と結果の確認 | `0619536` 取込元との照合、`0a2a3bd` 受付の画面。 [仕訳保存と採番](../../20-database/functions-rpc.md#仕訳保存と伝票番号)・[貸借一致（ADR-0001）](../../40-decisions/ADR-0001-deferred-journal-balance.md)・[取込の設計（ADR-0020）](../../40-decisions/ADR-0020-csv-import-trace.md)・[CSVインポート](../../30-features/csv-import.md) |
| 訂正・削除 | 旧ログの位置付け、仕訳と同時に保存する版、直接書き込みの閉鎖、版照合、履歴の読み取りとCSV | `c96e758` 版記録、`3d7b673` 書き込み経路の閉鎖、`40fe5f6` 閲覧。 [旧ログ（ADR-0012）](../../40-decisions/ADR-0012-journal-change-history.md)・[版管理（ADR-0018）](../../40-decisions/ADR-0018-journal-entry-versions.md)・[仕訳履歴](../../30-features/journal-history.md) |
| 転記・照合 | `ledger_view` の科目別明細と通し残高、補助元帳、固定IDでの関連付け、元帳から全明細を開く操作 | `e5d648e` 両元帳の検索・出力、`e441461` 仕訳全体の閲覧。 [元帳ビュー](../../20-database/tables.md#ledger_view)・[総勘定元帳](../../30-features/ledger.md)・[補助元帳](../../30-features/subsidiary-ledger.md) |
| 検索・期限後入力 | 仕訳日記帳・元帳・履歴の検索範囲、空欄の扱い、当初版と処理サイクルによる期限判定 | `629e095` 仕訳日記帳の空欄検索、`999d273` 処理サイクル、`f42de59` 期限後検索と出力。 [仕訳日記帳](../../30-features/journals.md#一覧の検索と並び順)・[仕訳履歴の検索](../../30-features/journal-history.md#検索と版の表示)・[処理期限後の入力（ADR-0022）](../../40-decisions/ADR-0022-late-journal-entry-search.md) |
| 出力 | 帳簿の印刷、PDFの再取得、CSVの対象範囲・列、履歴CSVの出力単位 | `e5d648e` 元帳出力、`40fe5f6` 履歴CSV、`f42de59` 期限後検索の出力。 [仕訳日記帳の出力](../../30-features/journals.md#出力)・[総勘定元帳の出力](../../30-features/ledger.md#期首残高と出力)・[履歴CSV](../../30-features/journal-history.md#履歴csv)・[PDF生成](../../10-architecture/pdf.md) |
| 試験・適用 | SQLの実行記録、ブラウザー確認の範囲、作業中の会社・期との照合、復元試験の範囲 | `6202bad` の記録。 [SQLテスト](../../60-testing/sql-tests.md)・[実機確認](../../60-testing/manual-verification.md)・[DB変更の適用履歴](../../20-database/migrations.md)・[バックアップと復元](../backup-restore.md) |

## 最初に記録したシステム

弥生形式のCSVにしたシステムの名称と、最初に仕訳を記録したシステムを本人が確認します。外部システムで最初に記録した仕訳がある場合は、その操作説明書と取込前の訂正・削除履歴を、使った版に対応させます。 [要件定義の書類と運用](../../70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#4利用者が整える書類と運用)

| 入力経路 | 最初に仕訳を記録したシステム・版 | 操作説明書の所在 | 訂正・削除履歴の所在 |
| --- | --- | --- | --- |
| ストイック会計で手入力 | ストイック会計（実際の版は管理表） | [操作説明書](operation-manual.md) | 「仕訳履歴」 |
| 他のシステムで記録した仕訳をCSVで取込 | （記入欄） | （記入欄） | 取込前の履歴（記入欄）。本登録後は「仕訳履歴」 |

## 要件定義第2節との対応

| 要件定義の項目 | 確認先と現時点の範囲 |
| --- | --- |
| 帳簿の法定記載事項を保存する | 仕訳のヘッダー・明細と元帳の科目別表示を確認できる。 [表とビュー](../../20-database/tables.md)・[総勘定元帳](../../30-features/ledger.md) |
| 読める帳簿を速やかに出す | 画面、印刷、PDFの仕様と確認記録がある。試験5（2026-12-18、架空データ）で紙への出力を含めて本人がOKと報告。使用した保存場所は記録がなく、備付け場所からの出力は未確認。 [操作説明書](operation-manual.md)・[実機確認](../../60-testing/manual-verification.md) |
| ダウンロードの求めに応じる | 仕訳日記帳は検索結果、元帳は表示中の科目または年度全体のCSVを出力できる。模擬の提出は試験5（2026-12-18、架空データ）で本人がOKと報告。実際の税務調査での提示・提出はない。 [提示・提出の手順](operation-manual.md#税務職員への提示提出) |
| 訂正・削除の事実と内容を確認できる | 固定IDごとに記録された全版を閲覧できる。試用DBの履歴の完全性の起点は2026年12月3日の段階2適用時点。 [版管理の権限と適用順](../../40-decisions/ADR-0018-journal-entry-versions.md#権限と適用順)・[仕訳履歴](../../30-features/journal-history.md) |
| 通常の処理期間経過後に追加された事実を確認できる | 当初の取引日・入力日時と当時の設定を用いる。判定不能・対象外も確認する。 [処理期限後の入力](../../30-features/journals.md#処理期限後の入力) |
| 関連する帳簿の記録を相互に特定できる | 両帳簿の固定IDを照合し、元帳から「仕訳を表示」で貸借の全明細を確認できる。 [仕訳全体の閲覧](../../30-features/ledger.md#仕訳全体の閲覧) |
| 帳簿に応じた基本検索ができる | 仕訳日記帳・元帳で日付・金額や摘要の空欄を検索できる。兼用帳簿の取引先名などは、実際の用途に応じて試験6で確認する。 [仕訳日記帳の検索](../../30-features/journals.md#一覧の検索と並び順)・[元帳の検索](../../30-features/ledger.md#検索)・[受入手順](acceptance.md) |
| 保存期間中、当時の帳簿を再現できる | 別のPostgreSQLへのDB復元の記録がある。改称前の科目名は記録と表示を実装し、段階2bまでのDB変更を試用DBに適用済み。画面確認は2026-12-17・18に一部実施し、補助元帳のCSVと、移行時点の名称の補助元帳・日記帳のPDF・印刷は未確認。試験5（2026-12-18）で改称前の科目名と履歴を照合した。 [ADR-0023](../../40-decisions/ADR-0023-historical-account-names.md) 新規Supabaseへの復元と復元先のブラウザー帳票の照合は未実施。 [復元の確認範囲](../backup-restore.md#確認できた範囲)・[受入手順](acceptance.md) |
| システム関係書類を備え付ける | 4種類のひな形を整備。書類の表示・書面出力は試験5で本人がOKと報告。使用版と保存先が管理表と一致するか、実際の保存場所での備付けは未確認。 [書類一覧](README.md)・[受入手順](acceptance.md) |
