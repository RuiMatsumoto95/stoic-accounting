<!-- BEGIN:nextjs-agent-rules -->
# This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` before writing any code. Heed deprecation notices.
<!-- END:nextjs-agent-rules -->

## Supabase SQL Editor

- 個別に確認するSQLは1文ずつ番号を付け、別々のコードブロックに分ける。各ブロックに「1回ずつ実行する」ことと、期待する結果を添える。
- マイグレーション、ロールバック、単一の `DO` ブロックで行うテストなど、一括実行が必要な箇所はまとめて提示し、ブロック全体を1回で実行するよう明記する。
