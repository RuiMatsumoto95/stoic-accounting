---
status: 現行
verified: 2026-12-14 @ 6202bad
code: [package.json, app/journals/page.tsx, components/ledger/LedgerPage.tsx, app/journal-history/page.tsx, lib/journal-query.ts, lib/journal-history.ts, lib/reports/ledger.ts, lib/account-master.ts, supabase/schema.sql, supabase/manual-migrations]
related: [README.md, development-documents.md, register-control.md, ../../10-architecture/tech-stack.md, ../../10-architecture/security.md, ../backup-restore.md]
---

# システム概要書

## 対象と入力経路

優良な電子帳簿の保存による令和9年分の75万円控除で、優良保存が求められる帳簿は事業に係る仕訳帳（画面名「仕訳日記帳」）と総勘定元帳です。その他の帳簿に関する一般の記帳・保存義務も続きます。補助元帳を売上帳・売掛金元帳などとして兼用する場合は、実際の用途に応じて記載事項・取引先名の検索などを確認します。 [要件定義の対象帳簿・検索](../../70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md)・[国税庁の追加Q&A](https://www.nta.go.jp/law/joho-zeikaishaku/sonota/jirei/pdf/otoiawase_0811.pdf#page=4)

手入力は「仕訳日記帳」、弥生形式のファイルは「CSVインポート」から行います。弥生形式は入力ファイルの書式です。実際に弥生会計などで初めて仕訳を記録する場合は、そのシステムの操作説明書と取込前の訂正・削除履歴の所在も記入します。ストイック会計の取込結果で照合できるのは、元CSVの行とストイック会計で本登録された仕訳の関係です。 [入力元の対応表](development-documents.md#最初に記録したシステム)・[CSV取込の照合結果](../../30-features/csv-import.md#フェーズeの照合結果仕様試用dbブラウザーで確認済み)・[国税庁の要件判定チェックシート](https://www.nta.go.jp/law/joho-zeikaishaku/sonota/jirei/pdf/0026011-062_01.pdf#page=2)

## データの流れ

```text
弥生形式のCSV → import_staging（確認・仕訳の選択）→ 本登録RPC
仕訳日記帳で手入力 → 仕訳保存RPC
  ↓ いずれの入力経路も仕訳と明細を登録
仕訳（journal_entries／journal_lines）
├─ ① 現行仕訳 → 仕訳日記帳・総勘定元帳
└─ ② 版の記録（journal_entry_versions）→ 仕訳履歴
```

仕訳日記帳は仕訳と明細を読み、総勘定元帳は `ledger_view` の明細を科目別に表示します。登録・訂正・削除に伴う版は同じ仕訳の固定IDでたどれます。 [表とビュー](../../20-database/tables.md)・[仕訳の版管理](../../40-decisions/ADR-0018-journal-entry-versions.md)・[CSV取込の設計](../../40-decisions/ADR-0020-csv-import-trace.md)

## 使用するソフトと保存・閲覧場所

ブラウザーでストイック会計（Next.js／React）を開き、設定済みのSupabase上のPostgreSQLに接続する構成です。調査基点 `6202bad` のNext.jsは16.4.6です。実際に使用するアプリ版・DB適用版・書類版は管理表に記入します。 [技術構成](../../10-architecture/tech-stack.md)・[試用環境](../self-host.md)・[備付け管理表](register-control.md)

| 運用版の記入項目 | 確認状況 | 記入欄 |
| --- | --- | --- |
| 法定保存場所（帳簿と書類を表示・書面出力する場所） | 未確認 | |
| 帳簿データの保存先と、書類・参照文書の保管先 | 未確認 | |
| 閲覧端末・ブラウザーと書面出力の方法 | 未確認 | |
| 委託の有無と対象工程 | 未確認 | |

法定保存場所から帳簿と書類を速やかに画面表示・書面出力できるかは、運用版で確認します。 [一問一答の抜粋](../../70-ideas/00-denshi/電子帳簿保存法_QA抜粋_ストイック会計.md)・[国税庁「適用要件」問8・問13・問20](https://www.nta.go.jp/law/joho-zeikaishaku/sonota/jirei/r0807/02.htm)

## 現行の前提と制約

- 利用者の認証と会社への所属確認は未実装です。現行の利用範囲は、手元で起動したアプリで架空データを扱う試用です。 [セキュリティの現状](../../10-architecture/security.md)
- 確定済みの帳簿は確定操作時の科目名・コード・親科目を使い、仕訳履歴は各版に記録された名称を使います。移行前に確定済みだった期は「移行時点の名称」、名称の記録がない旧い仕訳版は「当時の名称なし」と表示します。名称の保存と表示を実装し、試験5（2026-12-18、架空データ）で改称前の科目名と履歴を照合しました。別環境へ復元した帳簿の照合は未実施です。 [ADR-0023](../../40-decisions/ADR-0023-historical-account-names.md)・[試験5](acceptance.md#試験5旧年度の表示と提示提出)
- 架空データのバックアップを別のPostgreSQL 17に復元し、表の件数・内容とSQLテストを確認した記録があります。新規Supabaseへの復元と、復元先のブラウザー上での帳票照合は未実施です。 [バックアップと復元の確認範囲](../backup-restore.md#確認できた範囲)
