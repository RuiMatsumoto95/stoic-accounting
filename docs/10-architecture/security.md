---
status: 現行
verified: 2026-12-05 @ a239e1e # 現行定義とフェーズEの適用前SQLを照合
code: [README.md, SECURITY.md, CLAUDE.md, .env.example, .gitignore, app, actions, contexts/CompanyContext.tsx, lib/supabase.ts, lib/company-cookie.ts, lib/company-guard.ts, lib/reports/scope.ts, supabase/schema.sql, supabase/manual-migrations/20261115120000_period_close.sql, lib/journal-history.ts, supabase/manual-migrations/20261204120000_journal_history_read.sql, supabase/manual-migrations/20261205120000_csv_import_trace.sql]
related: [README.md, company-scope.md, error-handling.md, pdf.md, ../20-database/security-rls.md, ../20-database/triggers-constraints.md]
---

# セキュリティの現状

現行のアプリには利用者のログインや利用者ごとのアクセス制御がない。ルートREADMEで案内している利用範囲は、手元でのアプリ起動と架空データによる試用。アプリを手元で動かす場合も、データの保存先は設定したSupabaseのDB。公開URLへの配置と実データの投入は利用範囲外。 [利用上の警告](../../README.md)

## ブラウザーとサーバーの接続

- `NEXT_PUBLIC_SUPABASE_URL` と `NEXT_PUBLIC_SUPABASE_ANON_KEY` を `lib/supabase.ts` が読み、ブラウザーとサーバーで使うSupabaseクライアントを作る。会計期間のServer Actionsにも同じ環境変数から作るクライアントがある。いずれもanonキーを使用する。
- `.env.example` には環境変数のひな形がある。`.gitignore` は `.env.example` を除く `.env*` を追跡対象から除外する。開発ルールでは、機密値を `NEXT_PUBLIC_` 変数・コミット・ログに含めない。 [環境変数のひな形](../../.env.example) [開発ルール](../../CLAUDE.md#環境変数秘密情報)
- 画面の会社選択用Cookieは作業対象を管理する。PDFのGETルートは期と比較期・科目の所属を照合する。どちらも利用者の本人確認や所属権限を確認する処理は持たない。 [会社スコープ](company-scope.md)

## DB上の境界

| 項目 | 現行ダンプの定義 |
| --- | --- |
| RLS | 18表のうち有効13表・無効5表。14ポリシーの式には、利用者IDや会社IDで行を制限する条件がない。 |
| 表の権限 | `anon`／`authenticated` に業務データの読み書きが付与されている。実行できる操作は表の付与・ポリシー・制約に従う。 |
| 元帳ビュー | `ledger_view` に `security_invoker = true` の指定がなく、基表のアクセスとRLSはビュー所有者側で評価される。元帳画面は会計期と科目で絞り込む。 |
| 会社間の参照 | 複合外部キーなどで、仕訳と会計期・明細と科目の会社が一致することを検査する。 |
| 年度確定・履歴 | 確定済みの期の対象データをトリガーで保護する。確定解除のRPCにはanonの実行権限がある。仕訳の版を保存する `journal_entry_versions` の直接読み書きは閉じている。読み取りRPCは指定会社の版だけを返す。利用者本人と会社への所属確認は未実装。 |

付与内容、ポリシー名、ビューの制限は [RLS と権限](../20-database/security-rls.md) を参照。ダンプには自動RLS用の関数があるが、イベントトリガー自体の登録は含まれない。

## CSV取込RPCと認証導入時の設計項目

現行の本登録RPCはフェーズBで `SECURITY DEFINER` に移行した。フェーズEでも本登録の実行権限をRPCに限定し、取込バッチ・照合結果・仕訳・履歴を同じトランザクションで保存する。新しい読込・除外・破棄・結果取得も専用RPCを使う。通常ロールは照合用テーブルへ直接アクセスせず、中間表には確認画面で編集する列の更新権限を持つ。新しい公開取込RPCは `search_path = pg_catalog, pg_temp` に固定し、アプリの表・関数は `public` で修飾する。RPCが照合する会社・バッチ・会計期と実行権限は適用手順に記載する。 [フェーズEの適用手順](../../supabase/manual-migrations/20261205120000_csv_import_trace_apply.md)

認証導入時は、`auth.uid()` と会社所属・操作権限を結び付ける。対象は重複確認、読込、旧データの期指定、除外、破棄、本登録、結果・照合CSVの取得。各RPCで所属と操作権限を検証し、中間表の直接SELECT・列UPDATEにも会社所属に基づくRLSを適用する。`anon` の実行権限を取り消し、別会社のIDを指定する試験を追加する。現行の会社ID照合は、指定された会社とデータの所属が一致することを試用環境で保証する。

## 入力とエラーの扱い

- 画面からの通常のDB操作はSupabaseのクエリビルダーとRPCを使う。仕訳の借貸、会計期間、年度確定状態などの保存条件は、DBの関数・制約・トリガーでも検査する。 [トリガーと制約](../20-database/triggers-constraints.md)
- CSVはブラウザーで解析し、読込RPCで中間表へ保存する。読込時の科目照合に必要な入力は、その画面で扱う。本登録・照合画面のエラー文言は、定義済みの業務コードと、形式が一致する元CSV行番号から組み立てる。 [エラー処理](error-handling.md)
- セキュリティ上の問題の連絡方法と対応対象は、リポジトリの報告方針に記載する。 [SECURITY.md](../../SECURITY.md)
