---
status: 現行
verified: 2026-12-06 @ f37bdf6
code: [supabase/schema.sql, supabase/manual-migrations]
related: [../README.md, tables.md, functions-rpc.md, triggers-constraints.md, security-rls.md, migrations.md]
---

# データベース

[スキーマ](../../supabase/schema.sql) は2026-12-06に試用DBから取得した `public` の定義ダンプ（`pg_dump` 17.12、`--schema=public --schema-only --no-owner`）で、CSVの分割送信（ADR-0021 段階1）を適用した後の状態。23表、1ビュー、81関数、47の行トリガー、17のRLSポリシーを収録する。 [適用記録](migrations.md#変更sqlの順序と本番適用履歴)

| ページ | 内容 |
| --- | --- |
| [テーブルとビュー](tables.md) | 18表の列・キー・インデックス、会社をまたぐ参照の制約、`ledger_view` |
| [DB関数とRPC](functions-rpc.md) | 仕訳保存と採番、仕訳履歴の読み取り、会社作成、期首残高、年度確定・解除、関数一覧とエラーコード |
| [トリガーと制約](triggers-constraints.md) | 借貸一致、履歴、確定後の変更ガード、CHECK、ロック順序とトリガー一覧 |
| [RLS と権限](security-rls.md) | RLSの有効状態、全ポリシー、ロールへの付与とビューの権限 |
| [手動マイグレーション](migrations.md) | 変更SQLの適用順、環境ごとの適用履歴、テストと適用手順への索引 |

全体の構成は [ドキュメント索引](../README.md) を参照。
