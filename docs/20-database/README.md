---
status: 現行
verified: 2026-12-04 @ 40fe5f6
code: [supabase/schema.sql, supabase/manual-migrations]
related: [../README.md, tables.md, functions-rpc.md, triggers-constraints.md, security-rls.md, migrations.md]
---

# データベース

[スキーマ](../../supabase/schema.sql) は2026-11-29に試用DBから取得した `public` の定義ダンプ（`pg_dump` 17.11、`--schema=public --schema-only --no-owner`）を基に、版照合と仕訳履歴を変更SQLから反映したもの。段階2のACL・ポリシーは2026-12-03、フェーズBの読み取りRPC2本は2026-12-04に試用DBへ適用済み。適用後の定義ダンプとの突合は未確認。18表、1ビュー、65関数、47の行トリガー、14のRLSポリシーを収録する。 [適用記録](migrations.md#変更sqlの順序と本番適用履歴)

| ページ | 内容 |
| --- | --- |
| [テーブルとビュー](tables.md) | 18表の列・キー・インデックス、会社をまたぐ参照の制約、`ledger_view` |
| [DB関数とRPC](functions-rpc.md) | 仕訳保存と採番、仕訳履歴の読み取り、会社作成、期首残高、年度確定・解除、関数一覧とエラーコード |
| [トリガーと制約](triggers-constraints.md) | 借貸一致、履歴、確定後の変更ガード、CHECK、ロック順序とトリガー一覧 |
| [RLS と権限](security-rls.md) | RLSの有効状態、全ポリシー、ロールへの付与とビューの権限 |
| [手動マイグレーション](migrations.md) | 変更SQLの適用順、環境ごとの適用履歴、テストと適用手順への索引 |

全体の構成は [ドキュメント索引](../README.md) を参照。
