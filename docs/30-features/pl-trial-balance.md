---
status: 現行
verified: 2026-12-05 @ cd2c22d
code: [app/pl-trial-balance/page.tsx, app/api/pdf/pl-trial-balance/route.ts, lib/reports/trial-balance.ts, lib/reports/scope.ts, lib/report-pagination.ts, components/pdf/documents/TrialBalanceDocument.tsx, lib/pdf/pdf-utils.ts, lib/balance-calculator.ts, __tests__/trial-balance-net-income.test.ts]
related: [README.md, trial-balance.md, income-statement.md, ../10-architecture/pdf.md]
---

# 残高試算表（損益）

`/pl-trial-balance` は、当期の収益・費用を科目別に確認する画面。当期が設定されていない場合はメッセージを表示する。

## 表とタブ

- 「科目別」は親科目の行を表示し、補助科目の仕訳明細を親科目に合算する。「補助科目」は親科目行の下にその内訳を表示する。補助科目の内訳はタブを開いた時に取得する。期が変わると「科目別」に戻る。
- 期首残高の欄はダッシュ。期末残高の元になる増減は、収益では貸方－借方、費用では借方－貸方。区分内の小計は親科目単位で集計する。
- 借方・貸方の両方が0の科目は表示しない。借方・貸方が相殺して残高が0になった科目は、取引があれば表示する。
- 最下行は個人の「控除前所得」、法人の「当期純損益」。収益の期末小計から費用の期末小計を引く。利益は当期貸方と期末に表示する。損失は絶対値を当期借方に、符号付きの金額を期末に表示する。収益と費用の表示行がどちらも空なら、最下行を省く。
- 科目行・補助科目行・区分小計・最下行では、負の期末残高を「△金額」の赤字、0を「-」で表示する。両タブとPDFで共通。

仕訳と明細は、[帳票データの取得](../10-architecture/pdf.md#帳票データの取得) に沿って全ページを取得する。

## 印刷・PDF

「印刷」は選択中のタブを印刷する。PDFは損益の区分を固定し、選択中のタブに応じて補助科目の内訳を表示する。画面の両タブとPDFは共通の `TrialBalanceReport.summaryRow` を最下行に使う。
