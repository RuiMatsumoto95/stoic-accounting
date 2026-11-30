# 元帳の仕訳編集：引継ぎメモ

総勘定元帳・補助元帳の仕訳編集の実装と検証状況を記録する。2026-11-30 時点。現行の編集仕様は各機能の文書を参照。 [総勘定元帳](../30-features/ledger.md) [補助元帳](../30-features/subsidiary-ledger.md)

## 1. 現在地

### 済み

- 実装（作業ツリーにあり、コミットは未実施）。
  - 両元帳は、`ledger_view` を全ページ取得してから残高を計算する。取得順は日付 → 仕訳ID → 明細番号 → 明細IDで固定した。PDFも同じ取得処理を使う。
  - 仕訳を1件取得して版（`updated_at`）を得る処理、元帳で見ている科目を固定する検査、保存後の行の特定、保存の共通フックを用意した。 [lib/journal-fetch.ts](../../lib/journal-fetch.ts)・[lib/ledger-edit.ts](../../lib/ledger-edit.ts)・[lib/use-journal-edit-save.ts](../../lib/use-journal-edit-save.ts)
  - 版の照合は `update_journal_entry` の追加引数 `p_expected_updated_at`（省略可）で行う。ロック取得後に不一致なら `ENTRY_MODIFIED`（`P0001`）を返す。日記帳の一括変更でも版が進むよう、`journal_entries` に BEFORE UPDATE トリガーを追加した。 [変更SQL](../../supabase/manual-migrations/20261130223000_journal_edit_version.sql)
  - 両元帳に共通の編集表を実装した。単純仕訳は行のセル内、複合仕訳の金額・相手科目は展開した全明細で編集する。同じ元帳に出る相手の科目と補助科目を読み取り専用にし、展開時には該当する全明細の科目変更と削除を制限する。 [総勘定元帳の編集仕様](../30-features/ledger.md#仕訳の編集)
- 試用DBでの確認（2026-11-30）。
  - 事前調査は、明細摘要のある明細が0件、版が NULL の仕訳が0件。
  - 変更SQLを適用し、`update_journal_entry` が7引数1本になり、権限が `anon`／`authenticated` のみであることを確認した。
  - 検証SQLが `TEST RESULT: ALL PASSED` で終了した。
  - 日記帳の仕訳の編集・保存と、一括変更がエラーなく動くことをブラウザーで確認した。
- ローカルの検証DBでの確認（ログによる。再実施していない）。既存のSQLテスト4本、PostgREST経由で版引数なしの保存が通ること、別接続の競合で `ENTRY_MODIFIED` になること。 [SQLテストの範囲](../60-testing/sql-tests.md#記録にある検証範囲)

### 未了

1. `supabase/schema.sql` の更新。この作業を行った端末では `pg_dump` が使えなかったため、未実施（手順は次の節）。
2. 試用DBでの、PostgREST経由の確認と別接続での同時実行の確認（[適用手順](../../supabase/manual-migrations/20261130223000_journal_edit_version_apply.md) の3-1・3-2）。試用DBでは、日記帳からの保存で互換性を確認するにとどめた。
3. 作業ツリーの変更のコミット。

## 2. schema.sql の更新手順（`pg_dump` が使える環境で）

1. 変更SQL適用後の試用DBから、`public` の定義を取得する。接続文字列は各自の環境の値を使い、ファイルやログに残さない。

   ```
   pg_dump --schema=public --schema-only --no-owner "<接続文字列>" > schema.sql
   ```

2. 先頭付近の `\restrict` と末尾の `\unrestrict` の2行（と隣接する空行）を取り除く。 [定義ダンプの更新手順](../50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)
3. 既存の `supabase/schema.sql` との差分が、次の3点だけであることを確認する。
   - `update_journal_entry` が6引数から7引数（末尾に `p_expected_updated_at timestamptz DEFAULT NULL`）に変わり、本文で `updated_at = now()` の代入が消えている。権限は `anon`／`authenticated` への `EXECUTE` で、`PUBLIC` には付かない。
   - 関数 `touch_journal_entry_updated_at()` と、その権限が増える。
   - `journal_entries` に `trg_journal_entries_touch_updated_at`（BEFORE UPDATE）が増える。
4. それ以外の差分（`pg_dump` のバージョン表記や整形を除く）があれば、原因を調べてから収録する。
5. 収録後に、次を更新する。
   - [マイグレーション履歴](../20-database/migrations.md) の12行目（適用・確認の欄に、スキーマ収録の日付と環境を足す）。
   - [RPCの仕様](../20-database/functions-rpc.md) と [トリガーの仕様](../20-database/triggers-constraints.md) の `verified`。
   - 手順書のメモ（適用後の `public` の定義を収録した旨）。
6. `node scripts/check-docs.mjs` と `node scripts/check-docs.mjs --drift` を実行する。

## 3. 決めたこと（元帳の編集の仕様）

- **方式**：元帳の列のまま、セルを直接編集する。1明細を1行で表示し、1行に全列を並べる。弥生会計と同様に、見ている科目は固定し、相手側だけを編集できる。
- **編集できる項目**：日付、伝票番号、摘要、補足、金額（その行の貸借の側の欄だけ）、相手科目、相手補助科目、相手税区分、自分の明細の税区分。単純仕訳で金額を変えると、相手側も同額になる。
- **固定する科目**：補助元帳は補助科目を完全に固定する。総勘定元帳は親科目を固定し、補助科目は同じ親の配下で選べる。補助科目の行からも編集できる。
- **編集できない行**：前期繰越の行、期首残高仕訳、確定済みの期。
- **複合仕訳**：単純か複合かは、仕訳全体の明細数で判定する（ビューの相手科目名では判定しない）。セルで編集できるのは、日付、伝票番号、摘要、補足、自分の明細の税区分まで。金額や相手科目は、既存の `InlineCompoundEditRow` を行の下に展開して編集する。このとき、同じ仕訳で同じ元帳に出る明細は、**該当する明細をすべて**固定し、UIと保存前の検査の両方で、科目の変更と削除を止める。
- **相手科目の表示**：現行のビューの表示（相手が複数なら「先頭の科目名 ほか」）のまま。「諸口」には変えない。
- **保存後の行の特定**：`update_journal_entry` は明細を全削除して挿入し直すため、保存前の明細IDは使えない。保存後は、`(entry_id, 保存後の line_number)` で特定する。`line_number` は、RPCへ渡す最終配列の並び（1始まり）から求める。
- **競合**：編集開始時に取得した仕訳の `updated_at` を、文字列のまま `p_expected_updated_at` に渡す（`Date` に変えるとマイクロ秒が落ちて不一致になる）。`ENTRY_MODIFIED` のときは、編集内容を破棄して最新を再読み込みし、理由を伝える。

## 4. 編集UIの検証

- テストは `ledger-edit-ui.test.ts` に追加した。編集可否、固定科目、複合仕訳、キー操作、保存後の行の特定、競合エラーを扱う。
- ブラウザー操作の結果と未確認項目は、画面確認の記録を参照。 [元帳の仕訳編集](../60-testing/manual-verification.md#元帳の仕訳編集)

## 5. 未決・要確認

- **日記帳の行内編集への版照合**：今回は適用しなかった。日記帳の一括変更は、画面の一覧を再取得せずに更新するため、画面側の `updated_at` が古いままになる。適用するときは、一括変更後の再取得か、版の更新をあわせて設計する。
- **取得件数の上限**：両元帳の全件取得は実装済みで、1,000件を超える場合のテストもある。試用DBの上限設定の実測値は未確認。
- **元帳の並び順**：日付 → 仕訳IDで、仕訳IDは意味のない順序になる。日記帳の並び（伝票番号など）に合わせるかは、今回の範囲外として未決。
- **既存のESLint指摘**：日記帳ページに、React Hooks の既存の違反が5件ある（今回の変更前から）。今回は対応していない。
