---
status: 現行
verified: 2026-11-29 @ 7276fdd
code: [package.json, package-lock.json, vitest.config.mts, .github/workflows/test.yml, __tests__, lib/report-pagination.ts, lib/reports/trial-balance.ts, components/pdf/documents/TrialBalanceDocument.tsx]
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

2026-11-29に `7276fdd` の `npm test` をWindows・Node.js 24.14.1で実行し、55ファイル・1,344件が成功しました。弥生CSVの複合仕訳対応時は、同じ環境で53ファイル・1,326件の `npm test` と `npm run typecheck`、`npm run build` が成功しました。SQLと画面の検証範囲は別に記録しています。 [SQLテスト](sql-tests.md#記録にある検証範囲) [ブラウザーでの確認](manual-verification.md)

## 確認している範囲

`vitest.config.mts` はNode環境で `__tests__/**/*.test.ts` を実行します。入力・変換・集計のテストに加え、DBクライアントなどを模擬した処理のテストがあります。

| 観点 | 確認の例 |
| --- | --- |
| 入力・操作の判定 | 日付・金額・科目のキー処理、借貸金額のコピー、一覧の並び順と表示範囲。 [キー入力のテスト](../../__tests__/ime-free-input.test.ts) |
| CSV | 独自形式・弥生形式の解析、金額と税区分、保存用の値、エクスポート。複合仕訳は、1,000行を超える模擬の一覧取得と、ページをまたぐ明細のグループ化も確認する。 [独自形式のテスト](../../__tests__/csv-import.test.ts) [弥生形式のテスト](../../__tests__/csv-import-yayoi.test.ts) [複合仕訳の取得テスト](../../__tests__/csv-import-groups.test.ts) |
| 会社と会計期 | 取得や書き込みの対象会社、帳票の所属会社エラー、確定済みの期の保存エラー。 [会社の書き込みガード](../../__tests__/company-write-guard.test.ts)・[年度確定のエラー](../../__tests__/period-close-write-errors.test.ts) |
| 帳票とPDF | 法人・個人の損益計算書・貸借対照表の集計と、同梱フォントを使ったNode上のPDF生成。 [集計のテスト](../../__tests__/financial-statements-d.test.ts)・[PDF生成のテスト](../../__tests__/financial-pdf-render-d.test.ts) |

`現行挙動・要改善` などの名前が付いたテストは、変更前の挙動を記録するものです。改善時は、修正する範囲の期待結果とテスト名を新しい仕様に合わせます。 [CSVの日付・照合テスト](../../__tests__/csv-import-helpers.test.ts)

## 帳票取得・残高試算表のテスト

| テスト | 確認範囲 |
| --- | --- |
| [report-pagination-by-ids.test.ts](../../__tests__/report-pagination-by-ids.test.ts) | 250 IDを100・100・50に分け、各組で1,000行を取得したときは次の空ページまで読む。IDが空のときは問い合わせず、取得エラーは呼び出し元に返す。 |
| [trial-balance-net-income.test.ts](../../__tests__/trial-balance-net-income.test.ts) | 模擬の350仕訳が貸借・損益の最下行に反映されること、当期損益の連動と法人・個人のラベル、利益・損失、表示行が空の区分、補助科目の二重計上防止を確認する。PDFは貸借・損益の両表示モードと損失ケースで生成し、出力がPDF形式であることを確認する。 |

分割取得のテストは通信を模擬する。実際のSupabaseに接続したブラウザーでの数百件規模の表示、負の金額の赤字、PDFを開いたときの体裁は目視による確認が残っている。 [帳票のブラウザー確認](manual-verification.md#帳票の取得と表示)

## 別途確認する項目

CIの対象はVitestと型チェックです。接続設定を使う `npm run build`、`npm run lint`、DBに対するSQL、実際のブラウザーでの操作は、必要な環境で実行します。PDF生成のテストはPDFバッファの生成を確認するもので、レイアウトや印刷の見た目はブラウザーやPDFビューアーで確認します。 [CI設定](../../.github/workflows/test.yml)・[SQLテスト](sql-tests.md)・[ブラウザーでの確認](manual-verification.md)
