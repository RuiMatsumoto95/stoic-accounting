---
status: 現行
verified: 2026-11-26 @ 361f869
code: [README.md, CLAUDE.md, .github/workflows/test.yml, supabase/schema.sql, supabase/manual-migrations]
related: [cron-feasibility-check.md, db-change-procedure.md, backup-restore.md, self-host.md, new-environment.md, release.md, denshi-books/README.md, ../60-testing/README.md]
---

# 運用手順

| 作業 | 手順 |
| --- | --- |
| 既存DBの定義を変更する | [DB変更の手順](db-change-procedure.md) |
| データを保全し、戻せるか確かめる | [バックアップと復元](backup-restore.md) |
| 試用環境を準備する | [自己ホストの前提と確認範囲](self-host.md) |
| 試用とは別の運用環境を新しく作る（一部未実施） | [新しいSupabaseに運用環境を作る](new-environment.md) |
| ソースの公開・リリースを準備する | [ソースを公開する手順](release.md) |
| 優良な電子帳簿の備付けを準備する | [システム関係書類・管理表・受入手順](denshi-books/README.md) |
| 大量CSV取込のCron事前確認（提案） | [Cron事前確認](cron-feasibility-check.md) |

現行アプリは架空データによる手元での試用が対象です。認証・利用者ごとのアクセス制御は未実装です。試用環境の準備や復元では、接続先とデータの範囲を先に確認してください。 [セキュリティの現状](../10-architecture/security.md)・[利用上の注意](../../README.md)

変更内容に応じた検証は [テストの考え方](../60-testing/README.md) を参照してください。
