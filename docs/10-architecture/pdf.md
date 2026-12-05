---
status: 現行
verified: 2026-12-05 @ cd2c22d
code: [app/api/pdf, lib/reports, lib/journal-query.ts, lib/ledger-search.ts, lib/ledger-output.ts, lib/financial-statements.ts, lib/report-pagination.ts, lib/balance-calculator.ts, lib/individual-statement-rows.ts, lib/pdf, lib/toast.tsx, components/pdf, components/print/PrintButton.tsx, components/journals/JournalPrint.tsx, app/globals.css, public/fonts, __tests__/report-scope-pdf-d.test.ts, __tests__/financial-pdf-render-d.test.ts, __tests__/report-pagination-by-ids.test.ts, __tests__/trial-balance-net-income.test.ts, __tests__/journal-fixed-id-pdf.test.ts, __tests__/ledger-search-output.test.ts]
related: [README.md, tech-stack.md, company-scope.md, error-handling.md, security.md, ../30-features/README.md, ../60-testing/vitest-and-ci.md]
---

# PDF生成

PDFは帳票の条件をもとにサーバーで仕訳などを取得し、Node.jsランタイムで生成する。ブラウザーの「印刷」は `window.print()` を呼び、画面と印刷用CSSを使う。
画面の操作ボタンと一時通知は印刷から除く。

## 生成の流れ

1. 画面が会計期・科目・日付範囲などの条件をURLに組み立てる。`PDFButton` はそのURLを `fetch` し、生成中はボタンを無効にする。
2. `app/api/pdf/` の各GETルートが必須パラメーターを確認する。[帳票の所属確認](../../lib/reports/scope.ts) で対象期の会社を求め、渡された比較期と科目がその会社に属することを確認する。期名はDBから取得する。
3. `lib/reports/` の処理が帳票のデータを組み立てる。損益計算書・貸借対照表は、対象期の会社が法人か個人かで計算と文書定義を切り替える。個人の財務諸表は見出し・科目行・小計を画面とPDFで共用する。
4. `lib/pdf/fonts.ts` が同梱のNoto Sans CJK JP Regular 2.004を登録する。フォントは `public/fonts/NotoSansJP-Regular.otf` から読み込み、モジュール内で重複登録を防ぐ。ライセンスは [SIL Open Font License 1.1](../../public/fonts/OFL.txt)。
5. `components/pdf/documents/` の文書を `renderToBuffer()` でPDFに変換し、`application/pdf` と `Content-Disposition: attachment` を返す。`PDFButton` は応答をBlobにしてブラウザーでダウンロードし、ページから渡されたファイル名を使う。

## 帳票データの取得

仕訳日記帳の画面とPDFは共通の取得処理で、対象の仕訳ヘッダーと、対象IDを100件ずつに分けた明細を読む。APIから返った行数だけ取得位置を進め、正確な総件数と一意ID数を照合する。ブラウザー印刷は、確定した検索結果の全件を専用の表に描画する。 [仕訳日記帳の出力](../30-features/journals.md#出力)

総勘定元帳と補助元帳は、科目一覧、`ledger_view`、期首残高RPCを総件数付きでページ取得する。金額検索では仕訳IDを100件ずつに分けて借貸の全明細を取得し、明細額と借方合計を判定する。PDFは取得結果を画面の指紋と照合してから描画する。 [元帳の検索と出力](../30-features/ledger.md#検索)

元帳と試算表、補助残高一覧の期首残高は、同じRPCを科目ID順に読み切って同じ会社の科目一覧と照合する。期首残高や科目一覧の取得に失敗したときはエラーにする。 [期首残高](../30-features/opening-balances.md)

残高試算表（貸借・損益）、補助残高一覧、消費税集計表は、画面とPDFで同じ取得・集計処理を使う。これらの帳票と `getClosingBalance()` は、次の手順で仕訳と明細を取得する。

1. 対象期の `journal_entries` のIDを `order('id')` で並べ、`readAllPages` で1ページ1,000件ずつ取得する。消費税集計表はここで指定の日付範囲に絞る。
2. `readAllPagesByIds` は仕訳IDを既定で100件ずつに分ける。取得側はその単位で `journal_lines.entry_id` を絞り、`order('id')` で並べた全ページを読む。これにより、仕訳IDを1リクエストのURLに並べたときのHTTP 400と、1ページ分だけを集計したときの漏れを防ぐ。
3. 補助残高一覧は取得した明細をアプリ側で補助科目IDに照合する。これでURLに補助科目IDの一覧を加えずに済む。

損益計算書・貸借対照表の仕訳取得は、従来から `lib/financial-statements.ts` で仕訳IDを100件ずつに分けて全ページを取得している。取得処理と集計のテスト範囲は検証文書に記載する。 [ページ分割の実装](../../lib/report-pagination.ts) [期末残高の取得](../../lib/balance-calculator.ts) [帳票の自動テスト](../60-testing/vitest-and-ci.md#帳票取得残高試算表のテスト)

## ルート一覧

全ルートで `periodId` が必須。下表は帳票の生成条件で、共通の所属確認は、比較期の `prevPeriodId` や科目の `accountId` が指定されたときに全ルートで実行する。

| PDFのルート | 期ID以外の生成条件 | 文書 |
| --- | --- | --- |
| [`/api/pdf/journal`](../../app/api/pdf/journal/route.ts) | 任意の `dateFrom`、`dateTo`、`keyword`、`accountId`、`amountMin`、`amountMax` | `JournalDocument` |
| [`/api/pdf/ledger`](../../app/api/pdf/ledger/route.ts) | `accountId` と `digest` が必須。日付・金額・摘要の検索条件は任意 | `LedgerDocument` |
| [`/api/pdf/trial-balance`](../../app/api/pdf/trial-balance/route.ts) | `filterTypes=bs` で資産・負債・純資産に限定。`tab` で補助科目の表示を切り替え | `TrialBalanceDocument` |
| [`/api/pdf/pl-trial-balance`](../../app/api/pdf/pl-trial-balance/route.ts) | 収益・費用に固定。`tab` で補助科目の表示を切り替え | `TrialBalanceDocument` |
| [`/api/pdf/subsidiary-ledger`](../../app/api/pdf/subsidiary-ledger/route.ts) | `accountId` と `digest` が必須。日付・金額・摘要の検索条件は任意 | `LedgerDocument`（補助元帳） |
| [`/api/pdf/subsidiary-balance`](../../app/api/pdf/subsidiary-balance/route.ts) | 追加条件なし | `SubsidiaryBalanceDocument` |
| [`/api/pdf/tax-summary`](../../app/api/pdf/tax-summary/route.ts) | `startDate`、`endDate` が必須 | `TaxSummaryDocument` |
| [`/api/pdf/income-statement`](../../app/api/pdf/income-statement/route.ts) | 任意の `prevPeriodId`。`showPrev=true`、`hideZero=true` で表示を切り替え | `PLDocument`／`IndividualPLDocument` |
| [`/api/pdf/balance-sheet`](../../app/api/pdf/balance-sheet/route.ts) | 任意の `prevPeriodId`。`showPrev=true`、`hideZero=true` で表示を切り替え | `BSDocument`／`IndividualBSDocument` |

## 表示と制約

- 文書はA4。仕訳日記帳・総勘定元帳・補助元帳は横向き。共通ヘッダーは表題と期名を、共通フッターはページ番号と総ページ数を表示する。
- 残高試算表（貸借・損益）の画面とPDFは、`TrialBalanceReport.summaryRow` を最下行に使う。従来の `grandOpening`・`grandDebit`・`grandCredit`・`grandClosing` はこの型から外した。補助残高一覧と消費税集計表はそれぞれの帳票の合計値を引き続き使う。
- 仕訳日記帳は表題・期名・検索条件・列見出しを各ページに繰り返し、各表示行を改ページで分断しない。描画を250表示行ずつに分け、分割した範囲内は行の実際の高さで改ページする。ページ番号は文書全体で通す。金額範囲は検索に適用するが、検索条件欄には印字しない。補足もPDFには含まない。
- 仕訳日記帳・総勘定元帳・補助元帳では、摘要の下に固定IDの全桁を表示し、摘要とIDが同じページに収まるよう行をまとめる。仕訳日記帳では入力日時も表示し、複合仕訳の継続行にも固定IDを載せる。 [PDFの改ページテスト](../../__tests__/journal-fixed-id-pdf.test.ts)
- 総勘定元帳と補助元帳は、レスポンスヘッダーのファイル名に使う科目名を `encodeURIComponent` でエンコードする。他のルートは固定ファイル名を返す。
- 仕訳日記帳は、指定された金額範囲を `Number()` で変換し、有限値であることを確認する。元帳2ルートは日付・金額・摘要の条件を画面と同じ規則で検証し、科目種別をDBの科目から決める。帳票の指紋が変わっていれば409で再検索を案内する。
- 入力不足は400。別会社の比較期は400、存在しない期や対象期の会社にない科目は404。捕捉したエラーはその内容をJSONの `error` で返す。描画時のエラーをJSONに変換する処理は一部のルートにあり、損益計算書・貸借対照表・残高試算表2本には専用の捕捉処理がない。

[ルートの所属確認テスト](../../__tests__/report-scope-pdf-d.test.ts) は描画器を差し替えて9本を確認する。[描画のテスト](../../__tests__/financial-pdf-render-d.test.ts) は、同梱フォントで法人・個人の損益計算書と貸借対照表を生成する。
