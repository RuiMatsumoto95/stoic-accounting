---
status: 現行
verified: 2026-12-22 @ 2dfd641 # 初期値と取得失敗の表示は未コミットの作業ツリーで照合
code: [app/tax-summary/page.tsx, app/api/pdf/tax-summary/route.ts, lib/reports/tax-summary.ts, lib/tax-codes.ts, components/tax-summary/TaxSummaryPanel.tsx, components/tax-summary/TaxSummaryTable.tsx, lib/report-pagination.ts, lib/csv-import.ts, lib/csv-import-yayoi.ts, lib/csv-import-negative.ts, supabase/schema.sql]
related: [README.md, journals.md, settings.md, csv-import.md, ../20-database/tables.md, ../10-architecture/pdf.md, ../60-testing/manual-verification.md]
---

# 消費税集計表

`/tax-summary` は、当期の指定日付範囲にある仕訳明細を、税区分と借方・貸方ごとに集計する。

## 集計と表示

- 開始日と終了日を指定し、「表示」で更新する。両端の日付を含み、当期に属する仕訳を対象とする。初期値は当期の開始日と終了日。当期や会社が変わると、新しい当期の範囲に戻す。
- 日付が空欄、または開始日が終了日より後の場合は、理由を表示して「表示」とPDFを止める。
- 税区分マスタか仕訳の取得に失敗した場合は、0円の表を出さずにエラーを表示する。「表示」で再取得できる。取得が終わるまで印刷ボタンは押せない。
- 税区分マスタを表示順に並べ、各税区分について借方金額合計と貸方金額合計を別々に表示する。末尾は表示した行の合計。マスタにある税区分は該当する明細がなくても0で表示する。
- 税区分の照合は明細の `tax_code` とマスタのIDで行う。税区分なし・マスタにないIDは表示行や表示合計に含まれない。表の金額は仕訳明細の金額の合計で、税率からの税額計算は行わない。

指定日付範囲の仕訳と、その仕訳の明細を全ページ取得する。 [帳票データの取得](../10-architecture/pdf.md#帳票データの取得)

**CSVの負数変換に関する注意**。取り込んだ負数は、元と同じ税区分で反対側の欄に正の金額として集計される。たとえば、元CSVで貸方にある課税売上の負数は、課税売上の借方欄に載る。借方と貸方は別々に集計する。負数変換後の集計表の画面表示は利用者が確認した。同名の税区分の行は画面から区別できず、集計ロジックは別途検討する。 [CSVの負数変換](csv-import.md#負数変換の記録と集計への影響) [画面確認の範囲](../60-testing/manual-verification.md#画面確認結果)

## 印刷・PDF

「印刷」は画面上の集計結果を印刷し、集計期間には入力欄の日付ではなく、集計した範囲を載せる。PDFは入力欄の開始日・終了日と当期IDを送って、サーバーで税区分マスタと仕訳を取得し直す。日付を入力した直後は「表示」を押すまで画面の集計表は更新されない。
