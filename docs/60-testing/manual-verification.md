---
status: 現行
verified: 2026-11-29 @ 7276fdd
code: [app/journals/page.tsx, app/settings/page.tsx, app/opening-balances/page.tsx, app/csv-import/page.tsx, app/trial-balance/page.tsx, app/pl-trial-balance/page.tsx, app/subsidiary-balance/page.tsx, app/tax-summary/page.tsx, app/income-statement/page.tsx, app/balance-sheet/page.tsx, app/api/pdf, components/journals, components/csv-import, components/financial-statements/FinancialRow.tsx, components/pdf/documents, lib/csv-import-yayoi.ts, lib/csv-import-groups.ts, lib/journal-save.ts, lib/report-pagination.ts, lib/reports/trial-balance.ts, __tests__/csv-import-groups.test.ts, __tests__/report-pagination-by-ids.test.ts, __tests__/trial-balance-net-income.test.ts, supabase/manual-migrations/20261129120000_import_staging_compound.sql]
related: [README.md, vitest-and-ci.md, sql-tests.md, ../30-features/README.md, ../30-features/csv-import.md, ../30-features/trial-balance.md, ../30-features/pl-trial-balance.md, ../50-operations/self-host.md]
---

# ブラウザーでの確認

入力方式、フォーカス、画面遷移、端末での出力は、架空データを入れた試用環境で確認します。変更した画面から、保存や出力までの該当経路を選びます。

| 確認する経路 | 観察すること |
| --- | --- |
| 仕訳を入力・訂正する | 日本語入力を有効にしたまま日付・科目・金額を入力し、TabやEnterで候補の確定と欄の移動ができること。摘要・補足は日本語を入力できること。単純・複合仕訳の保存後に一覧を取り直し、日付・伝票番号・金額を確認する。 [仕訳日記帳のキー操作](../30-features/journals.md#キーボード操作) |
| 編集・検索から一覧に戻る | 保存に失敗したときに理由が表示されること。F5で検索条件とセル位置がどこまで復元されるか、編集中や変換中に再取得しないことを確認する。 [仕訳日記帳の検索と並び順](../30-features/journals.md#一覧の検索と並び順) |
| 会社・期間を切り替える | 未保存の入力があるときの確認、切替後に表示する会社・当期、別タブ切替後の再読み込み要求を確認する。法人・個人は初期科目と帳票の様式も確認する。 [設定](../30-features/settings.md) |
| 期首残高と年度確定 | 手動期首残高を保存・解除したときの導出値と差額、確定前の警告・エラー、確定と解除の順序を確認する。確定後の仕訳・期首残高・CSVで変更が止まり、解除後に入力できることを確認する。 [期首残高](../30-features/opening-balances.md)・[年度の確定と解除](../30-features/settings.md#年度の確定と解除) |
| CSVの取込と出力 | 架空のCSVを読み込み、確認一覧と本登録後の仕訳を照合する。警告が出るデータでは、行・列・理由が分かる状態かを確認する。エクスポートは件数、列、文字化けの有無を確認する。 [CSVインポート](../30-features/csv-import.md)・[仕訳日記帳の出力](../30-features/journals.md#出力) |
| 画面・印刷・PDF | 会社、会計期、科目、比較・ゼロ科目の条件を合わせて金額を照合する。日本語の表示、改ページ、ページごとの見出し、画面とPDFで対象範囲が異なる場合の出力を確認する。 [PDF生成](../10-architecture/pdf.md) |

結果には、対象コミット、OS・ブラウザー、日本語入力の状態、使った架空データの条件、操作と観察結果を残します。別のブラウザー・入力方式・競合条件は、実行した組み合わせが分かるように記録します。

2026-11-15の利用者による確認では、Windows・Chrome・日本語入力有効の環境で、確定前チェック、確定・解除の順序、確定済みの期での仕訳変更の拒否、期首残高とCSVへの確定済み表示などを確認しています。Edge・Google日本語入力、複数タブでの同時編集、確定済みの期でのCSV本登録の拒否表示は未確認と記録されています。 [年度の確定と解除](../30-features/settings.md#年度の確定と解除)

## 弥生CSVの複合仕訳

1. ローカルの開発サーバーを試用環境のSupabaseに接続し、対象の会社と未確定の会計期を選びます。架空の単純仕訳1件と複数行の振替伝票（タイプ3）2件を用意します。一方の伝票は後続行の日付を空欄にします。
2. 弥生形式で取り込み、完了表示の仕訳件数と中間行数を照合します。確認画面で複合仕訳ごとに明細がまとまること、金額のある側だけを編集できること、日付の空欄に先頭行の日付が表示されることを確認します。
3. 一方の複合仕訳を「仕訳ごと削除」で削除し、同じ仕訳の行がすべて消え、ほかの仕訳が残ることを確認します。残った2件を本登録し、登録件数、仕訳日記帳の伝票番号の連番、借方・貸方の金額を照合します。
4. 終了フラグ `2101` がない伝票、複数行のタイプ2、先頭行と日付が違う後続行、開始フラグ `2110` がない `2101` をそれぞれ試します。取込結果に行・列付きのエラーが出て、中間表にデータが追加されないことを確認します。 [CSVインポートの仕様](../30-features/csv-import.md)

**2026-11-29の確認範囲**。ローカルの開発サーバーから試用環境のSupabaseに接続し、架空CSVで上記4種類のエラー表示を確認しました。単純仕訳1件と複合仕訳2件（中間表7行）の取込、複合仕訳のまとまり表示、日付の引き継ぎ、「仕訳ごと削除」、残り2件の本登録、仕訳日記帳での連番と貸借を確認しました。

**未実施**。補助科目を持つ会社での画面確認、税区分の警告が出るケースの画面確認、1,000件を超えるデータでの画面確認、削除と本登録の同時実行テスト。1,000件を超える取得は模擬データを使った自動テストで確認しています。 [VitestとCI](vitest-and-ci.md#確認している範囲) [同時実行の手順](../../supabase/manual-migrations/20261129120000_import_staging_compound_concurrency.md)

## 帳票の取得と表示

1. 試用環境の対象期に数百件の架空仕訳を用意する。残高試算表（貸借・損益）、補助残高一覧、消費税集計表を開き、取得エラーが出ず、同じ期間の仕訳と集計結果が一致することを確認する。
2. 残高試算表では科目別・補助科目の両タブで、貸借の当期損益の行と、貸借・損益それぞれの最下行を照合する。損失のある期では、当期借方と赤字の「△金額」が出る期末欄を確認する。 [貸借の仕様](../30-features/trial-balance.md) [損益の仕様](../30-features/pl-trial-balance.md)
3. 両方のタブから出力したPDFをPDFビューアーで開き、最下行・赤字・内訳を画面と照合する。損益計算書と貸借対照表は、法人・個人の当期と前期の負数表示を画面とPDFで確認する。

**2026-11-29の確認範囲**。最下行の変更時に、試用環境の小規模データで貸借・損益の試算表を開き、科目別・補助科目の両タブで最下行のラベルと金額を照合しました。

**未確認**。試用環境のSupabaseにある数百件規模の仕訳をブラウザーで表示する経路、負数の赤字表示、PDFを開いての目視。350仕訳の集計とPDFの生成自体は自動テストの対象です。 [帳票の自動テスト](vitest-and-ci.md#帳票取得残高試算表のテスト)
