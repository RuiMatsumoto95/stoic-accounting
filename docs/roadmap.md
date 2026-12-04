---
status: 現行
verified: 2026-12-04 @ e36b1c2
code: [README.md, SECURITY.md, CONTRIBUTING.md, LICENSE, package.json, .github/workflows/test.yml, app, lib, supabase/schema.sql, supabase/manual-migrations]
related: [README.md, ../CHANGELOG.md, 30-features/csv-import.md, 40-decisions/ADR-0015-source-before-hosted-demo.md, 50-operations/release.md, 70-ideas/backlog.md]
---

# 公開ロードマップ

ソースの公開を先に進め、公開デモ、帳票の拡充、自己ホストと共同利用を段階的に検討します。ソースは2026-11-26に公開しました。表は現段階の状態と次の目標を示します。以降の段階の公開日や着手日は未定です。 [ソース公開とデモの設計判断](40-decisions/ADR-0015-source-before-hosted-demo.md)

| 段階 | 状態 | 現在地・次の目標 |
| --- | --- | --- |
| ソース公開 | 公開済み（2026-11-26） | Apache License 2.0、利用範囲、報告窓口、CI、仕様・設計判断・手順を用意して公開。公開前に追跡ファイルと履歴を点検し、公開と同じ作業で非公開の脆弱性報告・Secret scanning・Push protectionを有効にした。現段階の利用範囲は架空データでの試用。以後の更新でも公開前の確認を行う。 [公開の手順](50-operations/release.md) |
| 閲覧専用デモ | 未実装 | 架空データで仕訳や帳票を閲覧できる環境と、DBまで含めた読み取り専用の権限を整える。初回の画面案内、実装済みの仕訳履歴のデモへの掲載、決算書CSVも候補。 [バックログ](70-ideas/backlog.md) |
| 優良な電子帳簿の対応 | 一部実装 | 訂正・削除の版記録、固定IDと入力日時の表示、仕訳履歴の画面とCSVを実装した。履歴の読み取りRPCは2026-12-04に試用DBへ適用済み。仕訳帳の全件取得と、画面・印刷・PDF・CSVの出力条件の統一は2026-12-04に実装し、試用DBの実機で確認した。取込元の照合、総勘定元帳の全件取得と出力条件の統一などが残る。 [仕訳履歴](30-features/journal-history.md)・[残課題](../handover/denshi-gap-report.md#残る項目) |
| 帳票とデータ持ち出し | 一部実装 | 損益計算書と貸借対照表の前期比較、仕訳CSV、帳票PDFは実装済み。残高試算表の最下行と帳票の取得方式を更新した。帳簿チェック、月次推移、比較対象・帳票の拡大、会社単位と弥生形式のエクスポートを検討する。 [変更履歴](../CHANGELOG.md#2026-11-297276fdd) [会計期と帳票](70-ideas/backlog.md#会計期と帳票) [CSV取込とデータの持ち出し](70-ideas/backlog.md#csv取込とデータの持ち出し) |
| CSV取込 | 一部実装 | 単純仕訳に加え、弥生形式の複数行の振替伝票（タイプ3）を実装。2026-11-29に `main` にマージし、DB変更は試用環境に適用済み。複数行の入金・出金伝票、独自形式の複合仕訳、再取込の重複確認は今後の候補。 [CSVインポート](30-features/csv-import.md) [バックログ](70-ideas/backlog.md#csv取込とデータの持ち出し) |
| 自己ホスト | 構築手順を準備中 | 既存の試用DBに接続する方法を記載済み。空のSupabaseでの定義と税区分マスタの初期化、アプリでの一連の確認、SQLテストの自動実行が残る。 [自己ホストの前提](50-operations/self-host.md) |
| 認証と共同利用 | 未実装 | 利用者ごとの会社と操作の権限、PDFのアクセス制御、履歴に残す操作者と変更の扱いを整える。招待制で入力できる環境はこれらの検証後の候補。 [セキュリティの現状](10-architecture/security.md) |
| 試用・公開デモの環境構成 | 提案・未承認 | 試用と公開デモをそれぞれ別のSupabaseプロジェクトに分ける2プロジェクト構成は検討案。 |

決算整理仕訳、既存CSVの取り込み精度、大量データを扱う帳票の検証などの候補は、現行実装との差分とともにバックログに記録します。実装・変更済みの内容は変更履歴を参照してください。 [アイデアのバックログ](70-ideas/backlog.md)・[変更履歴](../CHANGELOG.md)
