# 元帳の仕訳編集：引継ぎメモ

総勘定元帳・補助元帳の仕訳編集の実装と検証状況を記録する。2026-11-30の編集機能の記録に、2026-12-04のフェーズBの変更を追記した。 [総勘定元帳](../30-features/ledger.md)・[補助元帳](../30-features/subsidiary-ledger.md)

## フェーズBで確認する変更

- 総勘定元帳・補助元帳では摘要の下に固定ID（仕訳UUID）を表示する。一覧は先頭8桁、詳細・コピー・印刷・PDFは全桁。元帳の行から読み取り専用の借貸全明細を直接開く導線は残課題。 [仕訳履歴の現状と残課題](../../handover/denshi-gap-report.md#残る項目)
- 日記帳の単純・複合仕訳の行内編集は、変更がない場合に保存を省略する。判定は `lib/journal-unchanged.ts` を使う。元帳は従来の `ledgerHasChanges` による判定を使う。利用者は日記帳で変更せずに行を離れたときに版が増えないことを確認した。実際の訂正で「訂正」版が1つ増えることは2026-12-10に確認した。 [日記帳の確認記録](../60-testing/manual-verification.md#仕訳履歴と固定id2026-12-04)・[訂正の確認](../60-testing/manual-verification.md#試用dbでの残項目の確認2026-12-10)
- フェーズBの引継ぎは、[ADR-0018](../40-decisions/ADR-0018-journal-entry-versions.md) → [ADR-0019](../40-decisions/ADR-0019-journal-history-view-and-fixed-id.md) → [仕訳履歴](../30-features/journal-history.md) → [適用手順と検証記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md) の順に読む。

## 1. 現在地

### 済み

- **`main` への取り込み・Push済み（2026-11-30）**
  - `db52b81` DB。仕訳の版照合と、一括変更でも版を更新するトリガーを追加した。変更SQL、検証SQL、適用手順、ロールバックSQLを含む。 [変更SQL](../../supabase/manual-migrations/20261130223000_journal_edit_version.sql)
  - `2aca8d2` 土台。両元帳の全件取得、版つきの仕訳取得、固定科目の検査、共通の保存フック、`ENTRY_MODIFIED` を追加した。
  - `80a816f` UI。総勘定元帳・補助元帳のセル編集と、複合仕訳の展開編集を追加した。
  - `8c527f3` 文書。仕様、画面確認の範囲、変更履歴、引継ぎメモを更新した。
- **試用DBでの確認（2026-11-30）**
  - 事前調査は、明細摘要のある明細が0件、版が NULL の仕訳が0件。
  - 変更SQLを適用し、`update_journal_entry` が7引数1本になり、`EXECUTE` の付与先が `anon`／`authenticated` のみであることを確認した。
  - 検証SQLが `TEST RESULT: ALL PASSED` で終了した。
  - ブラウザーでは、**日記帳**の編集・保存と一括変更がエラーなく動くことを確認した。 [適用履歴](../20-database/migrations.md#変更sqlの順序と本番適用履歴)
- **元帳の編集UIの確認（ローカル）**。Edgeのヘッドレスブラウザーと模擬APIで確認した。 [元帳の画面確認](../60-testing/manual-verification.md#元帳の仕訳編集)
- **SQLと競合の確認（ローカルの検証DB）**。既存のSQLテスト4本、PostgREST経由で版引数なしの保存、別接続の競合で `ENTRY_MODIFIED` が返ることを確認した。 [SQLテストの範囲](../60-testing/sql-tests.md#記録にある検証範囲)

2026-12-03に版照合と仕訳履歴の段階1を適用SQLから `schema.sql` へ反映し、利用者が試用DBに接続したローカルのアプリで元帳の競合通知を確認した。 [適用履歴](../20-database/migrations.md#変更sqlの順序と本番適用履歴)・[画面確認](../60-testing/manual-verification.md#仕訳履歴の段階1)

### 未了

1. 試用DBから再取得した定義ダンプと、反映済みの `supabase/schema.sql` の突合。
2. 試用DBに接続した元帳の単純・複合仕訳の保存、補助元帳の固定、確定済みの期での編集不可についての個別確認。
3. 実際の日本語IMEで、変換中のEnter／Esc／Tabが保存・取消・移動を起こさないことを確認する。
4. 印刷プレビューとPDFを目視し、編集用の要素が出ないことを確認する。
5. 試用DBでのPostgREST経由の個別確認（独立した接続での同時実行は2026-12-12に試用DBで確認済み）。 [適用後の確認手順](../../supabase/manual-migrations/20261130223000_journal_edit_version_apply.md#3-適用後の確認)

## 2. schema.sql の更新手順（`pg_dump` が使える環境で）

以下は2026-11-30に版照合を導入したときの手順。現行の試用DBから再取得する場合の比較対象は、段階2とフェーズBの読み取りRPCまで反映した `schema.sql`。フェーズB適用後のダンプとの突合は未確認。 [定義ダンプの更新手順](../50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)・[フェーズBの適用記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)

1. 変更SQL適用後の試用DBから、`pg_dump --schema=public --schema-only --no-owner` で `public` の定義を取得する。 [定義ダンプの取得手順](../50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)

2. 先頭付近の `\restrict` と末尾の `\unrestrict` の2行（と隣接する空行）を取り除く。 [定義ダンプの更新手順](../50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)
3. 既存の `supabase/schema.sql` との差分が、次の3点だけであることを確認する。
   - `update_journal_entry` が6引数から7引数（末尾に `p_expected_updated_at timestamptz DEFAULT NULL`）に変わり、本文で `updated_at = now()` の代入が消えている。権限は `anon`／`authenticated` への `EXECUTE` で、`PUBLIC` には付かない。
   - 関数 `touch_journal_entry_updated_at()` と、その権限が増える。
   - `journal_entries` に `trg_journal_entries_touch_updated_at`（BEFORE UPDATE）が増える。
4. それ以外の差分（`pg_dump` のバージョン表記や整形を除く）があれば、原因を調べてから収録する。
5. 収録後に、次を更新する。
   - [マイグレーション履歴](../20-database/migrations.md) の12番（適用・確認の欄に、スキーマ収録の日付と環境を足す）。
   - [RPCの仕様](../20-database/functions-rpc.md) と [トリガーの仕様](../20-database/triggers-constraints.md) の `verified`。
   - 手順書のメモ（適用後の `public` の定義を収録した旨）。
6. `node scripts/check-docs.mjs` と `node scripts/check-docs.mjs --drift` を実行する。

## 3. 決めたこと（元帳の編集の仕様）

編集できる項目、固定する科目、複合仕訳の展開、競合時の画面動作は各機能の仕様を参照。 [総勘定元帳の仕訳編集](../30-features/ledger.md#仕訳の編集) [補助元帳の仕訳編集](../30-features/subsidiary-ledger.md#仕訳の編集)

- **保存後の行の特定**。`update_journal_entry` は明細を全削除して挿入し直すため、保存前後で明細IDが変わる。保存後は仕訳IDと明細番号を使う。明細番号はRPCに渡す最終配列の位置（1始まり）から求める。
- **版の精度**。編集開始時の `updated_at` を文字列のまま `p_expected_updated_at` に渡す。`Date` に変換するとマイクロ秒が落ち、未更新の仕訳でも版の照合で不一致になり得る。

## 4. 編集UIの検証

- テストは `ledger-edit-ui.test.ts` に追加した。編集可否、固定科目、複合仕訳、キー操作、保存後の行の特定、競合エラーを扱う。
- ブラウザー操作の結果と未確認項目は、画面確認の記録を参照。 [元帳の仕訳編集](../60-testing/manual-verification.md#元帳の仕訳編集)

## 5. 未決・要確認

- **日記帳の行内編集への版照合**：今回は適用しなかった。日記帳の一括変更は、画面の一覧を再取得せずに更新するため、画面側の `updated_at` が古いままになる。適用するときは、一括変更後の再取得か、版の更新をあわせて設計する。
- **取得件数の上限**：両元帳の全件取得は実装済みで、1,000件を超える場合のテストもある。試用DBの `Max rows` は1,000（2026-12-04に利用者が確認）。 [利用者による実機確認](../60-testing/manual-verification.md#利用者による実機確認2026-12-04)
- 現行の並び順は日付 → 仕訳ID → 明細番号 → 明細ID。日記帳の並び（伝票番号など）に合わせるかは未決。
- 総勘定元帳の借方・貸方の合計は前期繰越込み、補助元帳では当期明細のみ。元帳の編集UIを追加する前からの挙動で、統一するかは未決。
- **既存のESLint指摘**：日記帳ページに、React Hooks の既存の違反が5件ある（今回の変更前から）。今回は対応していない。
