---
status: 現行
verified: 2026-12-05 @ a239e1e
code: [app/journal-history/page.tsx, components/layout/NavLinks.tsx, lib/journal-history.ts, lib/journal-metadata.ts, lib/csv-export.ts, supabase/manual-migrations/20261204120000_journal_history_read.sql, supabase/manual-migrations/20261205120000_csv_import_trace.sql]
related: [README.md, journals.md, ledger.md, subsidiary-ledger.md, ADR-0019, ../20-database/functions-rpc.md]
---

# 仕訳履歴

メニューの「仕訳履歴」から、作業中の会社の仕訳を検索する。削除済みの仕訳と年度確定済みの期の仕訳も、記録済みの版と全明細を閲覧できる。読み取りRPCは2026-12-04に試用DBへ適用済み。 [適用・検証記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)

## 検索と版の表示

固定ID（UUID全桁）、取引日の範囲、伝票番号、摘要・補足の部分一致から1つ以上を指定する。複数条件は同じ版で一致したときに該当する。結果は仕訳単位で最新の記録時刻順に表示し、「開く」で一致した仕訳のすべての版を版番号順に表示する。通信が失敗した場合はエラーを表示する。

版ごとに取引日、当初の入力日時、各版の記録日時を表示する。日時は Asia/Tokyo で表示し、入力日時がNULLの場合は「入力日時不明」と表示する。科目名と税区分名は現在のマスターで解決し、名前を解決できない場合はIDを表示する。

記録済みのすべての版を表示する。画面の説明文は環境によらない内容とし、「仕訳の登録・訂正・削除の記録をすべて表示します。「移行時点の状態」と表示される記録より前の変更は、残っていない場合があります。」と示す。試用DBの履歴の完全性の起点は2026-12-03の段階2適用時点で、その時点の版が「移行時点の状態」になる。最初から現行の定義で作った運用環境には、移行時点の版がない。旧ログ（`journal_entry_logs`）は検索・表示の対象外。新しい履歴表は専用RPCを通じて読み、指定会社に属する版を返す。利用者の認証・会社への所属判定がないため、架空データを一人で扱う試用段階を対象とする。 [設計判断](../40-decisions/ADR-0019-journal-history-view-and-fixed-id.md)

期限後に入力した仕訳を訂正・削除した後は、履歴検索の取引日範囲に当初の取引日を指定して候補を開く。候補一覧には最新版の取引日が表示される。新規・CSV取込の版に残る当初の取引日と入力日時を、設定画面の当時の処理サイクルから求めた期限と照合する。 [受入手順](../../handover/late-entry-phase3-browser-check.md)

## 履歴CSV

「この仕訳の履歴CSV」は、開いている仕訳について画面に表示した全版・全明細を同じ順序で出す。1行は版の明細1行で、明細が0件の版には明細欄を空欄にしたヘッダーの記録を1行出す。固定IDは全桁。画面と履歴CSVの生成元は、版の情報に応じて「手入力」「CSV取込（取込バッチID）」「不明（既存）」を表示する。フェーズEの照合結果では、固定IDのリンクからこの画面で該当の仕訳履歴を開ける。 [CSV取込の照合結果](csv-import.md#フェーズeの照合結果仕様試用dbブラウザーで確認済み)
