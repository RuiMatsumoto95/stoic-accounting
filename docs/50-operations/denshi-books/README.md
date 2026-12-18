---
status: 現行
verified: 2026-12-14 @ 6202bad
code: [components/layout/NavLinks.tsx, app/journals/page.tsx, components/ledger/LedgerPage.tsx, app/journal-history/page.tsx, supabase/schema.sql, supabase/manual-migrations]
related: [../README.md, system-overview.md, development-documents.md, operation-manual.md, office-procedures.md, register-control.md, acceptance.md]
---

# 優良な電子帳簿のシステム関係書類

令和9年（2027年）分の75万円青色申告特別控除を、優良な電子帳簿の保存により目指す個人事業者向けのひな形です。調査基点は2026年12月14日の `6202bad` です。実際の備付けと、保存場所からの表示・書面出力は未確認です。試験5は架空データで実施済み、試験6は未実施です。 [要件定義](../../70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md)

| 順番 | 書類 | 確認すること |
| --- | --- | --- |
| 1 | [システム概要書](system-overview.md) | 対象帳簿、入力元、保存・閲覧環境と現行の制約 |
| 2 | [開発に際して作成した書類](development-documents.md) | 設計・実装・試験記録の所在と対応するコミット |
| 3 | [操作説明書](operation-manual.md) | 両帳簿の表示・検索・印刷・データ出力と仕訳履歴の見方 |
| 4 | [事務手続を明らかにした書類](office-procedures.md) | 本人の担当、処理日程、使用する資料、保存・提示の手順 |
| 5 | [備付け管理表](register-control.md) | 対象年、実際の使用版、備付開始日、届出期限と提出控え |
| 6 | [受入手順](acceptance.md) | 本人が行う試験5・6と合格条件 |

## 実際に使用する版との対応

本人が管理表にアプリ版・DB適用版・書類版を記入します。`verified` は各ひな形の調査基点を示します。運用版では、開発書類の対応表から参照する設計書・適用記録も、使用版に対応する状態で開けるようにします。参照先を含めて保存し、保存場所から画面表示と書面出力ができることを試験5で確認します。 [備付け管理表](register-control.md)・[一問一答の抜粋](../../70-ideas/00-denshi/電子帳簿保存法_QA抜粋_ストイック会計.md)

現行のアプリは架空データによる試用が前提です。実際の保存場所、委託の有無、使用版などは運用版で確認して記入します。 [セキュリティの現状](../../10-architecture/security.md)
