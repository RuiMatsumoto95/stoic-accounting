---
status: 採用
decided: 2026-11-29
verified: 2026-11-29 @ d2017b5
code: [lib/csv-import-yayoi.ts, lib/csv-import-groups.ts, supabase/schema.sql, supabase/manual-migrations/20261129120000_import_staging_compound.sql, supabase/manual-migrations/20261129120000_import_staging_compound.test.sql]
related: [README.md, ADR-0001, ADR-0002, ../20-database/tables.md, ../20-database/functions-rpc.md, ../30-features/csv-import.md, ../70-ideas/backlog.md]
---

# ADR-0016 中間行をグループ化して複合仕訳を取り込む

## 背景

従来のCSV取込では、借方1明細と貸方1明細を中間表 `import_staging` の1行に保存し、確認後に本登録RPCへ行IDを渡していた。弥生形式の振替伝票では、1仕訳が複数のCSV行にまたがる。確認画面での修正や削除から本登録まで、どの明細が同じ仕訳に属するか保持する必要がある。

## 決定

- 既存の中間表に列を追加する案Aを採用する。単純仕訳は従来の行形式を使う。複合仕訳は中間行1行に借方または貸方の1明細を持ち、同じ `entry_group_id` で束ねる。`group_seq` はグループ内の明細順、`group_line_count` は分割後の予定明細数を表す。`source_row` は元CSVの行番号、`created_at` は取込の並べ替えに使う。既存の中間表、行IDとRPCの引数を再利用できる。 [弥生形式の解析](../../lib/csv-import-yayoi.ts) [変更SQL](../../supabase/manual-migrations/20261129120000_import_staging_compound.sql)
- `import_staging_entries` は、指定された行がグループ全体を含むこと、残っている行数が予定明細数と一致すること、予定明細数が全行で一致し、明細順が連続していることを検査する。同額の借方・貸方が両方欠けると、残った明細の貸借は一致し得る。`validate_journal_lines` が見られるのは渡された明細なので、この欠損の検出には予定数が必要になる。 [本登録RPC](../../supabase/manual-migrations/20261129120000_import_staging_compound.sql) [欠損のテスト](../../supabase/manual-migrations/20261129120000_import_staging_compound.test.sql)
- 補助科目は共通の本登録RPCで全形式に反映する。どちらの形式も同じ中間表に照合済みの補助科目IDを持つので、確認画面の選択を形式にかかわらず仕訳に引き継ぐ。親科目と会社が一致する補助科目を仕訳明細の科目として保存する。この変更は適用前から残っている未処理行にも及ぶ。 [中間表への保存](../../lib/csv-import.ts) [本登録RPC](../../supabase/manual-migrations/20261129120000_import_staging_compound.sql)

## 検討して採らなかった案

中間仕訳のヘッダーと明細を別表に分ける案Bでは、仕訳単位の属性をヘッダーに置ける。一方で、取込時に書き込む表、確認画面の取得・削除、既存の未処理行と本登録RPCの扱いまで見直す必要がある。今回必要なグループ化と欠損検出は、既存の中間表に列と検査を追加して実現できるため、案Aを選んだ。

## 影響・制約

- 複数行の取込は弥生形式の振替伝票（タイプ3）が対象。複数行のタイプ1・2は伝票単位の未対応エラーとし、独自形式の複合仕訳は対象外とする。本登録RPCが返す件数は仕訳単位。 [CSVの仕様](../30-features/csv-import.md)
- 複合仕訳の仕訳全体には、グループの明細順で最初の空でない摘要を使う。各行の元の摘要は中間表に保持する。確認画面での参照と将来の拡張に必要な値を残し、既存の明細保存処理が受け取る項目の変更は見送った。将来は `insert_journal_lines` が任意の `description` を読み、取込RPCが各行の摘要を渡す。 [明細の保存処理](../../supabase/schema.sql) [バックログ](../70-ideas/backlog.md#csv取込とデータの持ち出し)

## 根拠（報告書・テスト・コミット）

2026-11-29に試用環境へDB変更を適用した。機能コミットは `30cc44b`、マージコミットは `d2017b5`。貸借が一致したまま明細が欠けた場合の拒否や、補助科目を持つ既存の未処理行の本登録をSQLテストで確認した。削除と本登録の同時実行は、現行のバッチ破棄のRPCで2026-12-11に確認した（[手順と結果](../../supabase/manual-migrations/20261129120000_import_staging_compound_concurrency.md)）。 [適用記録](../20-database/migrations.md#変更sqlの順序と本番適用履歴) [複合仕訳のテストSQL](../../supabase/manual-migrations/20261129120000_import_staging_compound.test.sql)
