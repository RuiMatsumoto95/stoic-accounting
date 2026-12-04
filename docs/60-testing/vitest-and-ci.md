---
status: 現行
verified: 2026-12-04 @ e36b1c2
code: [package.json, package-lock.json, vitest.config.mts, .github/workflows/test.yml, __tests__, lib/journal-lines.ts, components/journals/InlineCompoundEditRow.tsx, components/journals/JournalForm.tsx, lib/csv-amount.ts, lib/csv-import.ts, lib/csv-import-yayoi.ts, lib/csv-import-negative.ts, lib/csv-upload.ts, lib/report-pagination.ts, lib/reports/trial-balance.ts, components/pdf/documents/TrialBalanceDocument.tsx]
related: [README.md, sql-tests.md, manual-verification.md, ../10-architecture/pdf.md]
---

# VitestとCI

GitHub Actionsの `test` は、設定ファイルで `main` へのプッシュと `pull_request` をトリガーに指定しています。Ubuntu・Node.js 22で依存をインストールし、Vitestの実行後に型を検査します。

```sh
npm ci
npm test
npm run typecheck
```

`npm test` は `vitest run`、`npm run typecheck` は `next typegen` に続けて `tsc --noEmit` を実行します。これらにはDB接続やアプリ用の環境変数は不要です。

2026-12-04に仕訳帳の全件出力（フェーズC、`bd7547c`）のコードで `npm test` を実行し、67ファイル・1,446件が成功しました。`npm run typecheck` も成功しています。500行上限の模擬APIで1,001件以上の仕訳と1仕訳の明細が上限を超える場合を扱うテストは `__tests__/journal-full-output.test.ts` にあります。環境はWindows・Node.js 24.14.1です。

2026-11-30に `32b7220` のコードで `npm test` を実行し、57ファイル・1,399件が成功しました。同じ環境です。

同じ環境で、2026-11-29の負数変換を含む作業ツリー（基点 `f5c68a9`）では55ファイル・1,383件、帳票対応時の `7276fdd` では55ファイル・1,344件、弥生CSVの複合仕訳対応時は53ファイル・1,326件の `npm test` が成功しました。弥生CSVの複合仕訳対応時は `npm run typecheck` と `npm run build` も成功しています。 [SQLテスト](sql-tests.md#記録にある検証範囲) [ブラウザーでの確認](manual-verification.md)

## 確認している範囲

`vitest.config.mts` はNode環境で `__tests__/**/*.test.ts` を実行します。入力・変換・集計のテストに加え、DBクライアントなどを模擬した処理のテストがあります。

| 観点 | 確認の例 |
| --- | --- |
| 入力・操作の判定 | 日付・金額・科目のキー処理、借貸金額のコピー、一覧の並び順と表示範囲。 [キー入力のテスト](../../__tests__/ime-free-input.test.ts) |
| CSV | 独自形式・弥生形式の解析、金額と税区分、保存用の値、エクスポート。複合仕訳は、1,000行を超える模擬の一覧取得と、ページをまたぐ明細のグループ化も確認する。 [独自形式のテスト](../../__tests__/csv-import.test.ts) [弥生形式のテスト](../../__tests__/csv-import-yayoi.test.ts) [複合仕訳の取得テスト](../../__tests__/csv-import-groups.test.ts) |
| CSVの負数変換 | 半角マイナスの書式、両形式の借貸振替と税区分、弥生の複合仕訳の貸借一致、元CSVの行番号、摘要の追記先、変換行数の重複排除、入力エラー時のファイル全体の挿入抑止を確認する。 [金額のテスト](../../__tests__/csv-amount.test.ts) [独自形式のテスト](../../__tests__/csv-import.test.ts) [弥生形式のテスト](../../__tests__/csv-import-yayoi.test.ts) [取込経路のテスト](../../__tests__/csv-upload.test.ts) |
| 会社と会計期 | 取得や書き込みの対象会社、帳票の所属会社エラー、確定済みの期の保存エラー。 [会社の書き込みガード](../../__tests__/company-write-guard.test.ts)・[年度確定のエラー](../../__tests__/period-close-write-errors.test.ts) |
| 仕訳履歴と固定ID | 版の分割取得、会社切り替え、履歴CSV、固定IDと入力日時、変更なしの行内編集の判定、帳簿PDFの改ページ。 [仕訳履歴](../../__tests__/journal-history.test.ts)・[固定IDと入力日時](../../__tests__/journal-metadata.test.ts)・[行内編集の差分判定](../../__tests__/journal-unchanged.test.ts)・[PDFの改ページ](../../__tests__/journal-fixed-id-pdf.test.ts) |
| 帳票とPDF | 法人・個人の損益計算書・貸借対照表の集計と、同梱フォントを使ったNode上のPDF生成。 [集計のテスト](../../__tests__/financial-statements-d.test.ts)・[PDF生成のテスト](../../__tests__/financial-pdf-render-d.test.ts) |

`現行挙動・要改善` などの名前が付いたテストは、変更前の挙動を記録するものです。改善時は、修正する範囲の期待結果とテスト名を新しい仕様に合わせます。 [CSVの日付・照合テスト](../../__tests__/csv-import-helpers.test.ts)

## 複合仕訳編集のテスト

| テスト | 確認範囲 |
| --- | --- |
| [journal-lines.test.ts](../../__tests__/journal-lines.test.ts) | 各側の順序を保った借方、貸方の保存順、小数第2位までの合計、各側の必要明細数、科目と金額の入力、貸借一致を確認する。 |
| [journal-compound-inline-ui.test.ts](../../__tests__/journal-compound-inline-ui.test.ts) | 行内編集の保存コールバックに渡す明細順、貸借不一致の拒否、空の明細の追加後の検査、Escと変換中のEscの扱い、保存失敗時のメッセージと再試行を確認する。行内編集と上部フォームで各側の最後の1明細を削除できないこと、上部フォームで明細が借方・貸方に分かれることも確認する。 |

UIの自動テストはDOMを使わず、コンポーネントのハンドラーと描画データを調べる。実際のフォーカス、IME、見た目、税区分プルダウンの確認範囲は画面確認の記録を参照。 [仕訳日記帳の行内編集](manual-verification.md#仕訳日記帳の行内編集)

## 帳票取得・残高試算表のテスト

| テスト | 確認範囲 |
| --- | --- |
| [report-pagination-by-ids.test.ts](../../__tests__/report-pagination-by-ids.test.ts) | 250 IDを100・100・50に分け、各組で1,000行を取得したときは次の空ページまで読む。IDが空のときは問い合わせず、取得エラーは呼び出し元に返す。 |
| [trial-balance-net-income.test.ts](../../__tests__/trial-balance-net-income.test.ts) | 模擬の350仕訳が貸借・損益の最下行に反映されること、当期損益の連動と法人・個人のラベル、利益・損失、表示行が空の区分、補助科目の二重計上防止を確認する。PDFは貸借・損益の両表示モードと損失ケースで生成し、出力がPDF形式であることを確認する。 |

分割取得のテストは通信を模擬する。実際のSupabaseに接続したブラウザーでの数百件規模の表示、負の金額の赤字、PDFを開いたときの体裁は目視による確認が残っている。 [帳票のブラウザー確認](manual-verification.md#帳票の取得と表示)

## 別途確認する項目

CIの対象はVitestと型チェックです。接続設定を使う `npm run build`、`npm run lint`、DBに対するSQL、実際のブラウザーでの操作は、必要な環境で実行します。PDF生成のテストはPDFバッファの生成を確認するもので、レイアウトや印刷の見た目はブラウザーやPDFビューアーで確認します。 [CI設定](../../.github/workflows/test.yml)・[SQLテスト](sql-tests.md)・[ブラウザーでの確認](manual-verification.md)
