---
status: 採用
decided: 2026-11-29
verified: 2026-11-29 @ f5c68a9 # 負数対応は未コミットの作業ツリーで確認
code: [lib/csv-amount.ts, lib/csv-import-negative.ts, lib/csv-import.ts, lib/csv-import-yayoi.ts, lib/csv-upload.ts, lib/csv-export.ts, lib/reports/tax-summary.ts, supabase/schema.sql]
related: [README.md, ADR-0016, ../30-features/csv-import.md, ../20-database/functions-rpc.md, ../60-testing/manual-verification.md]
---

# ADR-0017 CSVの負数を取込時に反対側の正数へ振り替える

## 背景

独自形式や弥生形式のCSVには、負の金額で記録した仕訳が含まれる場合がある。既存の仕訳明細と本登録RPCは、正の金額を持つ借方・貸方の明細を前提とする。

## 決定

- CSVの読み込み時に元の列で科目・補助科目・税区分を照合し、解決した値を金額とともに反対側へ移す。税区分のIDは保持する。単純仕訳は両側を同じ正の金額にそろえ、複合仕訳は明細ごとに振り替えてから伝票全体の貸借を検査する。
- 元CSVの行番号・借貸・負数は、利用者への取込警告と本登録される仕訳摘要に残す。複合仕訳の摘要は既存RPCが選ぶ明細にだけ追記する。この順序で元の摘要の優先順位を保つ。

## 検討して採らなかった案

DBに負の明細を許す案では、本登録の検査と既存帳票での金額の扱いを見直す必要がある。CSVで読み替えて正の明細を保存すれば、既存の検査と集計を使える。元の符号を専用列で保存する案は、追記した摘要を既存RPCで引き継げるため、今回は採用しない。

## 結果と影響

借方・貸方別の総額は、元CSVの符号付き集計から変わり得る。消費税集計表では振替後の側に計上する。摘要への追記は仕訳CSVにも含まれる。 [取込仕様](../30-features/csv-import.md#負数変換の記録と集計への影響)

利用者がSupabaseを使い、両形式の取込、完了表示、本登録後の仕訳と摘要、仕訳CSV出力、入力エラーを確認した。消費税集計表の表示は未確認。 [画面確認結果](../60-testing/manual-verification.md#画面確認結果)

## 根拠

変換前後の金額、元CSVの列と行番号、摘要の採用先と警告件数を架空データで検証する。 [独自形式のテスト](../../__tests__/csv-import.test.ts) [弥生形式のテスト](../../__tests__/csv-import-yayoi.test.ts) [取込経路のテスト](../../__tests__/csv-upload.test.ts)
