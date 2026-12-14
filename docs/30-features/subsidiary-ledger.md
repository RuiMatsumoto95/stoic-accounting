---
status: 現行
verified: 2026-12-14 @ 471e0e9 # 基点からの未コミットの作業ツリーで仕訳の閲覧を照合
code: [app/subsidiary-ledger/page.tsx, app/api/pdf/subsidiary-ledger/route.ts, components/ledger, components/journals/InlineCompoundEditRow.tsx, lib/ledger-edit.ts, lib/ledger-edit-ui.ts, lib/ledger-counterparts.ts, lib/journal-fetch.ts, lib/use-journal-edit-save.ts, lib/journal-save.ts, lib/reports/subsidiary-ledger.ts, lib/reports/ledger.ts, lib/report-pagination.ts, lib/ledger-search.ts, lib/ledger-output.ts, lib/pdf/ledger-route.ts, components/pdf/documents/LedgerDocument.tsx, lib/account-master.ts, lib/balance-calculator.ts, supabase/schema.sql, components/journals/FixedJournalId.tsx, contexts/CsvImportJobsContext.tsx, lib/ledger-journal-view.ts, components/ui/dialog.tsx]
related: [README.md, ledger.md, subsidiary-balance.md, opening-balances.md, ../20-database/tables.md]
---

# 補助元帳

`/subsidiary-ledger` では、選択中の会社の当期から補助科目を1つ選び、仕訳明細と残高を確認できる。

## 補助科目の選択と明細

- 候補は補助科目のみ。「親科目 › 補助科目」の形式で表示する。`ledger_view` を期IDと選択した補助科目IDで絞り、日付 → 仕訳ID → 明細番号 → 明細IDの昇順で全ページを取得する。画面とPDFは同じ取得処理を使い、全件取得後に残高を計算する。
- 画面は総勘定元帳と同じ列で、1明細を1行に表示する。相手科目は現行のビューに従い、相手が複数明細なら「先頭の科目名 ほか」と表示する。資産と費用は借方を加算し、負債・純資産・収益は貸方を加算する。反対側は減算する。
- 資産・負債・純資産の期首残高は該当の補助科目分を使う。0以外なら、当期仕訳がない場合も「前期繰越」行を表示する。

## 仕訳全体の閲覧

各明細の摘要の下にある「仕訳を表示」から、選択中の補助科目以外の相手科目も含め、仕訳の借方・貸方の全明細と貸借合計を読み取り専用で確認できる。 [総勘定元帳と共通の閲覧操作](ledger.md#仕訳全体の閲覧)

## 仕訳の編集

対象期に有効なCSV受付がある間は、仕訳編集の保存を停止して理由を表示する。 [CSV本登録の受付](csv-import.md#受付による本登録adr-0021-段階2)

摘要の下に伝票番号と別の「固定ID」を先頭8桁で表示する。ボタンで全桁を確認・コピーできる。印刷とPDFでは同じ行の摘要の下に全桁を載せる。前期繰越の集計行には仕訳の固定IDはない。 [仕訳履歴](journal-history.md)

- 日付、伝票番号、摘要、補足、自分の明細の税区分を編集できる。単純仕訳は相手科目・補助科目・税区分と、自分の明細の貸借側の金額も編集できる。変えた金額は相手側にも反映する。
- 表示中の補助科目を固定する。単純仕訳で両明細が同じ補助元帳に出る場合は、相手の科目と補助科目も読み取り専用になる。
- 複合仕訳の金額や相手科目を変えるときは行の下に全明細を展開する。表示中の補助科目に属するすべての明細で借貸・科目・補助科目を固定し、削除を制限する。セルで編集できる項目とキー操作は総勘定元帳と共通。 [総勘定元帳の編集操作](ledger.md#仕訳の編集)
- 保存後は元帳を再取得し、仕訳IDと保存後の明細番号で行を特定する。先に別の操作で更新された場合は、編集内容を破棄して最新の元帳を再取得する。ほかの保存エラーでは入力と理由を表示する。
- 前期繰越行、期首残高仕訳、確定済みの期は編集不可。編集対象の明細が再取得時に見つからない場合、版がNULLの場合、明細固有の摘要がある場合にも理由を表示する。

## 検索・出力

日付・金額・摘要の検索、抽出時の通し残高、保存後の再取得、PDFの照合は総勘定元帳と共通。条件の有無にかかわらず、借方・貸方の合計から前期繰越を除く。条件なしで当期明細がなければ、残高欄には期首残高を表示する。年度全体CSVは補助科目ごとに出し、期首残高だけの補助科目も含める。 [検索](ledger.md#検索)・[期首残高と出力](ledger.md#期首残高と出力)
