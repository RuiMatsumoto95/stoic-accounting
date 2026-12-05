---
status: 現行
verified: 2026-12-05 @ cd2c22d
code: [app/trial-balance/page.tsx, app/api/pdf/trial-balance/route.ts, lib/reports/trial-balance.ts, lib/reports/scope.ts, lib/report-pagination.ts, components/pdf/documents/TrialBalanceDocument.tsx, lib/pdf/pdf-utils.ts, lib/balance-calculator.ts, __tests__/trial-balance-net-income.test.ts]
related: [README.md, pl-trial-balance.md, subsidiary-balance.md, opening-balances.md, ../10-architecture/pdf.md]
---

# 残高試算表（貸借）

`/trial-balance` は、当期の資産・負債・純資産を、期首残高と当期の借方・貸方の合計から確認する画面。当期が設定されていない場合はメッセージを表示する。

## 表とタブ

- 「科目別」は親科目行を表示する。補助科目の期首残高と当期明細は対応する親科目に合算する。
- 期首残高はAPIの上限をまたいで取得し、件数と科目を照合する。 [期首残高](opening-balances.md#保存と解除)
- 「補助科目」は同じ親科目行の下に、内訳として補助科目を表示する。内訳はタブを開いた時に取得する。会計期が変わると「科目別」に戻る。小計・合計は親科目行を集計するため、内訳は二重計上しない。
- コード、勘定科目、期首残高、当期借方、当期貸方、期末残高を表示する。期末残高は期首残高に、資産なら借方－貸方、負債・純資産なら貸方－借方を加えた値。期首残高・当期借方・当期貸方がすべて0の科目は表示しない。
- 資産・負債・純資産に限定した貸借の表示では、収益の期末残高から費用の期末残高を引いた当期損益を純資産の部に加える。個人は「控除前所得計」、法人は「当期純損益」と表示する。利益は当期貸方、損失は絶対値を当期借方に計上し、期末には符号付きの当期損益を表示する。当期損益が0の場合や、損益科目の区分を含めて集計する場合は、この行を省く。
- 最下行の「負債・純資産合計」は、負債と純資産（当期損益の行を含む）の期首・借方・貸方・期末を列ごとに足す。負債と純資産の表示行がどちらも空なら、最下行を省く。
- 科目行・補助科目行・区分小計・最下行では、負の期末残高を「△金額」の赤字、0を「-」で表示する。両タブとPDFで共通。

仕訳と明細は、[帳票データの取得](../10-architecture/pdf.md#帳票データの取得) に沿って全ページを取得する。

## 印刷・PDF

「印刷」は選択中のタブを印刷する。PDFは会計期と選択中のタブに応じて、貸借の区分と補助科目の表示を指定して生成する。画面の両タブとPDFは共通の `TrialBalanceReport.summaryRow` を最下行に使う。
