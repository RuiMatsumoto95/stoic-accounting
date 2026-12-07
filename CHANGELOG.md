# 変更履歴

## 2026-12-07（CSV本登録の受付・試用DB未適用）

- 本登録の同期・受付の切り替え、受付の状態表示と取消、未確定を確認した同期時間切れからの受付を実装した。中間行の編集をRPCへ切り替え、受付中の会計期では仕訳保存・CSV読込・同期本登録・年度確定と解除を画面で制限する。 [CSVインポート](docs/30-features/csv-import.md) · [切替の順序](supabase/manual-migrations/20261207170000_csv_import_background_apply.md)

## 2026-12-06（大量CSVの分割送信・試用DBへ適用済み）

- CSV解析結果を開始・追加・送信確定のRPCで送り、同じ内容の再送と未完了の送信の破棄に対応した。1回の追加は500中間行、1,000,000バイトまで。隔離環境で1,200仕訳の本登録と10,000仕訳の分割送信・確認画面を検証した。 [CSVインポート](docs/30-features/csv-import.md) · [適用手順と検証結果](supabase/manual-migrations/20261206222500_csv_import_chunked_upload_apply.md)
- 同じCSVの再取込を解析・送信の前に確認し、DBでも送信確定時に重複を判定する。追加の一時的な失敗では1回目の再送前に500 ms、2回目の前に1,000 ms待つ。 [CSVインポート](docs/30-features/csv-import.md)
- 試用DBへ変更SQLを適用した。内部表の権限照合とテストSQLが通過し、架空の少量CSVで送信・確認画面・本登録を確認した。`supabase/schema.sql` を適用後の定義ダンプに更新した。 [適用履歴](docs/20-database/migrations.md#変更sqlの順序と本番適用履歴)

## 2026-12-06（CSV取込RPCの性能改善・試用DBへ適用済み）

- 本登録の中間行検索・採番と、中間表への登録時の検査を効率化した。試用DBに適用し、性能改善とフェーズEのSQLテスト2本が成功した。1ファイルあたりの仕訳数に上限は設けない。CSV取込が時間切れになった場合はファイルの分割を案内し、本登録では同じバッチの確定結果を確認する。 [CSV取込](docs/30-features/csv-import.md)・[適用結果と計測](supabase/manual-migrations/20261206150000_csv_import_rpc_performance_apply.md)

## 2026-12-06（CSV取込のバッチ選択）

- 本登録や破棄の後は確認するバッチの選択を解除する。未登録バッチが残っている場合は、選択欄から選んで確認を始める。初回表示で未登録バッチが1つの場合と、アップロードまたは既存取込をまとめた直後は対象バッチを表示する。 [CSV取込](docs/30-features/csv-import.md#未処理データの確認と本登録)・[変更後の計測](docs/60-testing/manual-verification.md#e-6の変更後の計測)

## 2026-12-06（大量CSV取込の画面改善）

- 確認一覧を1ページ50仕訳にし、明細不足・科目不足・警告のある仕訳を「要確認のみ」で表示できるようにした。本登録はバッチの全仕訳を対象とする。取込警告は種類別に要約し、警告・エラーの詳細は先頭100件から表示する。 [CSV取込](docs/30-features/csv-import.md)・[変更前の計測](docs/60-testing/manual-verification.md#e-6の変更前の計測)

## 2026-12-06（日本語入力の実機確認）

- Edge + Microsoft IME、Edge + Google日本語入力、Chrome + Google日本語入力で、仕訳日記帳の入力フォームと行内編集の摘要・補足、履歴画面のキーワード欄を確認し、問題はなかった。両元帳の検索・編集欄は個別に未確認。 [確認記録](docs/60-testing/manual-verification.md#日本語入力の実機確認2026-12-06)

## 2026-12-05（CSV取込の照合・試用DBにDB変更を適用済み、画面確認前）

- 未処理CSVをファイル単位に選び、確認・除外・未登録バッチの破棄・本登録ができるようにした。同一ファイルの再取込を確認し、確定結果・照合CSVから登録時の固定IDと貸借合計を確認できる。切断後は同じバッチIDで結果を取り直す。履歴の画面とCSVに生成元を表示する。 [CSV取込](docs/30-features/csv-import.md)・[DB変更と検証手順](supabase/manual-migrations/20261205120000_csv_import_trace_apply.md)

## 2026-12-05（両元帳の検索とCSV）

- 総勘定元帳と補助元帳に日付・金額・摘要の検索と、表示中の科目・年度全体のCSVを追加した。抽出時も期首からの通し残高を表示し、出力に件数と繰越の扱いを付ける。PDFは再取得した帳票データを画面と照合する。 [総勘定元帳](docs/30-features/ledger.md)・[補助元帳](docs/30-features/subsidiary-ledger.md)
- 明細、科目一覧、帳票の期首残高は、APIの取得上限をまたいで読み、総件数と照合する。 [帳票データの取得](docs/10-architecture/pdf.md#帳票データの取得)
- 利用者が両元帳の検索・出力と仕訳編集をブラウザーで確認し、確認範囲では問題がなかった。 [実機確認の記録](docs/60-testing/manual-verification.md#利用者によるフェーズdの実機確認)

## 2026-12-04（仕訳日記帳の全件出力）

- 仕訳と明細を取得上限をまたいで読み切り、画面・印刷・PDF・CSVの検索条件を揃えた。ブラウザーの印刷ボタンとCtrl+Pで検索結果の全件を出力できる。保存後は検索結果を更新し、取得が完了するまで各出力ボタンを無効にする。 [仕訳日記帳](docs/30-features/journals.md)

## 2026-12-04（仕訳の固定IDと履歴画面）

- 仕訳日記帳・総勘定元帳・補助元帳に固定IDを表示し、印刷・PDF・仕訳日記帳CSVに全桁を掲載する。仕訳日記帳には取引日と別に入力日時を表示する。 [仕訳日記帳](docs/30-features/journals.md)・[総勘定元帳](docs/30-features/ledger.md)・[補助元帳](docs/30-features/subsidiary-ledger.md)
- 削除済みを含む仕訳履歴の検索・閲覧と、開いている仕訳の全版のCSVを追加した。2026-12-04に読み取りRPC2本を試用DBへ適用し、検証SQLが通過した。 [履歴画面](docs/30-features/journal-history.md)・[適用・検証記録](supabase/manual-migrations/20261204120000_journal_history_read_apply.md#適用検証記録2026-12-04)
- 日記帳の行内編集で、何も変更せずに行を離れた場合は保存せず、同一内容の版を履歴に作らない。元帳の編集は従来どおり変更なしを保存しない。 [仕訳日記帳](docs/30-features/journals.md)

## 2026-12-03（仕訳履歴の段階2）

- 仕訳・明細と旧履歴の直接書き込みを閉じ、同じトランザクションで現存仕訳に `BASELINE` を追加する変更SQLを用意した。段階2の適用・検証手順とロールバックを追加した。 [段階2の適用手順](supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md)
- 利用者がSupabase試用DBへ手動適用し、実効権限と4本のSQLテスト（段階2、仕訳保存、採番、年度確定）を確認した。4,104件の仕訳すべてに `BASELINE` を追加し、この時点から通常の書き込み経路の履歴が完全になる。日記帳・元帳・CSV本登録・読み取り画面は利用者が画面確認した。独立した検証DBでの `BASELINE` 検証と2接続の確認は未実施。 [適用・検証記録](supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md)

## 2026-12-03（仕訳履歴の段階1）

- 新規・CSV本登録・訂正・一括変更・削除の全明細付きの版を保存する変更SQLを追加した。新規仕訳はDBが入力日時を付け、その値を固定する。一括変更、単票・一括削除は日記帳から専用RPCを呼ぶ。 [段階1の適用手順](supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)
- 利用者がSupabase試用DBへ手動適用し、実効権限・段階1テスト・既存の版照合テストを確認した。ローカル起動のアプリで日記帳の一括変更・単票削除・一括削除、元帳の競合通知、CSV本登録を確認した。版照合と段階1の定義を `schema.sql` に反映した。 [適用・検証記録](supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)

## 2026-11-30（元帳の仕訳編集）

- 総勘定元帳・補助元帳の表で仕訳を編集できるようにした。見ている親科目または補助科目を固定し、複合仕訳の金額と相手科目は行の下に全明細を展開して編集する。保存後に残高を取り直し、競合時には最新の元帳を表示する。 [総勘定元帳](docs/30-features/ledger.md#仕訳の編集) [補助元帳](docs/30-features/subsidiary-ledger.md#仕訳の編集)

## 2026-11-30（元帳の仕訳編集の準備）

- 総勘定元帳・補助元帳で明細を全ページ取得し、全件を使って残高を計算するようにした。画面とPDFに適用する。 [総勘定元帳](docs/30-features/ledger.md) [補助元帳](docs/30-features/subsidiary-ledger.md)
- 元帳で編集する仕訳の取得、固定科目の検査、保存後の行の特定、共通の保存処理を用意した。仕訳の版照合と一括変更時の版更新は2026-11-30に試用DBへ適用し、2026-12-03に `schema.sql` へ反映した。 [適用履歴](docs/20-database/migrations.md#変更sqlの順序と本番適用履歴) [引継ぎメモ](docs/90-notes/ledger-edit-handoff.md)

## 2026-11-30（32b7220）

- 単純仕訳の行内編集で、税区分プルダウンを開くと保存・編集終了が起きてすぐ閉じる不具合を修正した。単純・複合仕訳とも、プルダウン内のEsc・Enter・Tabはプルダウン側で処理する。 [画面確認の範囲](docs/60-testing/manual-verification.md#仕訳日記帳の行内編集)

## 2026-11-30（81ab835）

- 仕訳日記帳で、複合仕訳の全明細を一覧の行内で借方を左、貸方を右に並べて編集できるようにした。フォーカスが外れても編集中の入力を保持し、入力欄のEnterまたは保存ボタンで確定、Escで取り消す。保存時は借方、貸方の順で全明細を `updateJournalEntry` に渡す。 [仕訳日記帳の訂正・複製・削除](docs/30-features/journals.md#訂正複製削除)
- 複合仕訳の複製で開く上部フォームを借方・貸方の列に分け、各側に1明細以上を残すようにした。行内編集で使う借方・貸方の分類、集計、明細の検査を `lib/journal-lines.ts` にまとめた。 [複合仕訳編集の自動テスト](docs/60-testing/vitest-and-ci.md#複合仕訳編集のテスト)

## 2026-11-29（定義ダンプ）

- `supabase/schema.sql` を、複合仕訳対応を適用した試用DBの `pg_dump`（17.11）に置き換えた。旧版の手作業の反映との差は、バージョン表記とCHECK制約の整形だけだった。 [定義ダンプの更新手順](docs/50-operations/db-change-procedure.md#定義ダンプをリポジトリへ収録する)

## 2026-11-29（d9bb195）

- 消費税集計表で同名の税区分が複数あると、行のkeyが重複してコンソールにエラーが出る不具合を修正した（85105e8）。
- 共通ナビに「勘定科目」を追加した。CSVの補助科目エラーから、同じ親の既存補助科目への置換と、別タブでの補助科目の新規登録に進める。補助科目を指す置換ルールは補助科目欄専用となり、指定した親ごとに照合する。 [CSVインポート](docs/30-features/csv-import.md#科目照合エラーの解消)

## 2026-11-29（48f33a6）

- 独自形式と弥生形式のCSVで、負の金額を反対側の正の金額へ振り替えて取り込めるようにした。元の税区分も明細と一緒に移し、変換した元CSV行を警告と完了表示で知らせる。元の行番号・借貸・金額は仕訳摘要に追記し、仕訳CSV出力にも含める。 [CSVインポート](docs/30-features/csv-import.md)
- 利用者がSupabaseを使い、独自形式と弥生形式（単純・複合）の取込、完了表示、本登録後の借貸・金額と摘要、仕訳CSV出力、入力エラーを確認した。消費税集計表の表示は未確認。 [画面確認結果](docs/60-testing/manual-verification.md#画面確認結果)

## 2026-11-29（7276fdd）

- 弥生CSVから数百件の仕訳を取り込んだ後、仕訳IDを並べた取得URLが長くなり、SupabaseがHTTP 400を返す不具合を修正した。残高試算表（貸借・損益）、補助残高一覧、消費税集計表と期末残高の取得処理で、仕訳を1,000件ずつページ分割し、明細は仕訳IDを100件ずつに分けて全ページを読む。補助残高一覧は取得後に補助科目を絞り込む。 [帳票データの取得](docs/10-architecture/pdf.md#帳票データの取得)
- 貸借の残高試算表の純資産の部に、当期損益を連動させた。個人は「控除前所得計」、法人は「当期純損益」を表示する。利益は貸方、損失は借方に計上する。 [貸借試算表](docs/30-features/trial-balance.md)
- 残高試算表の最下行を、貸借では「負債・純資産合計」、損益では個人の「控除前所得」または法人の「当期純損益」に変更した。科目別・補助科目の両タブとPDFで同じ集計を使う。 [貸借試算表](docs/30-features/trial-balance.md) [損益試算表](docs/30-features/pl-trial-balance.md)
- 残高試算表の負の期末残高を「△金額」の赤字で表示した。損益計算書・貸借対照表も、法人・個人の当期・前期の負数を画面・PDFで赤字にした。法人のPDFの科目行ではマイナス記号を使う。 [損益計算書](docs/30-features/income-statement.md) [貸借対照表](docs/30-features/balance-sheet.md)
- 模擬データでの350仕訳の集計とPDFの生成は自動テストで確認した。数百件規模のブラウザー表示、赤字表示、PDFの目視は未確認。 [自動テスト](docs/60-testing/vitest-and-ci.md#帳票取得残高試算表のテスト) [ブラウザーでの確認範囲](docs/60-testing/manual-verification.md#帳票の取得と表示)

## 2026-11-29（mainにマージ）

- 弥生CSVの複数行の振替伝票（タイプ3）を取り込み、確認画面で仕訳単位に表示・削除して本登録できるようにした。補助科目は独自形式を含む全形式と既存の未処理行で本登録に反映する。機能コミットは `30cc44b`、マージは `d2017b5`。 [CSVインポート](docs/30-features/csv-import.md)
- DB変更を2026-11-29に試用環境へ適用し、SQL Editorの対象テスト6本が成功した。架空CSVの取込・仕訳単位の削除・本登録と、仕訳日記帳での伝票番号・貸借を確認した。削除と本登録の同時実行テストは未実施。 [DB適用結果](docs/20-database/migrations.md#変更sqlの順序と本番適用履歴) [ブラウザーでの確認範囲](docs/60-testing/manual-verification.md#弥生csvの複合仕訳)

## 0.1.0（2026-11-26 ソース公開）

### 記帳と帳票

- 仕訳日記帳で、単純・複合仕訳の入力・訂正・複製、検索、一括変更・削除に対応。日本語入力を有効にしたまま日付・科目・金額をキー操作で入力できる。 [仕訳日記帳](docs/30-features/journals.md)
- 総勘定元帳、補助元帳、残高試算表、補助残高一覧、消費税集計表を追加。法人・個人向けの損益計算書と貸借対照表には前期比較があり、帳票は印刷・PDF出力に対応。 [画面別の機能](docs/30-features/README.md)
- 独自形式と弥生形式の単純仕訳を、CSVの確認一覧から本登録できる。仕訳日記帳の一覧をCSVに出力できる。 [CSVインポート](docs/30-features/csv-import.md)・[仕訳日記帳の出力](docs/30-features/journals.md#出力)

### 仕訳の整合性と年度管理

- 2026-11-01に仕訳の保存をRPCへまとめ、DBで貸借一致・会計期間などを検査するようにした。訂正・削除に伴う変更前の明細も記録する。 [DB関数とRPC](docs/20-database/functions-rpc.md)・[訂正削除履歴の設計判断](docs/40-decisions/ADR-0012-journal-change-history.md)
- 11月に会計期ごとの伝票番号の自動採番、法人・個人の新規作成と複数会社の切り替えを追加。所属会社は複合外部キーでも照合する。 [DB変更の履歴](docs/20-database/migrations.md)・[会社スコープ](docs/10-architecture/company-scope.md)
- 2026-11-14に期首残高の自動導出と手動設定、11-15に年度の確定・解除と確定後の書き込み制限を追加した。 [期首残高](docs/30-features/opening-balances.md)・[年度の確定と解除](docs/30-features/settings.md#年度の確定と解除)

### 開発と公開

- ルートから仕訳日記帳へ移動する構成にした。CIは型生成を含む型チェックとVitestを実行する。UI構成用のshadcnを開発依存に移した。 [技術スタック](docs/10-architecture/tech-stack.md)・[VitestとCI](docs/60-testing/vitest-and-ci.md)
- 仕様・設計判断・運用手順・検証範囲を `docs/` に整理し、確認したコードと参照先を記録するようにした。 [ドキュメント索引](docs/README.md)
- Apache License 2.0を採用し、ソース公開を公開デモに先行させる方針を決めた。現段階のアプリは架空データでの試用が対象。 [ライセンス](docs/40-decisions/ADR-0013-apache-license.md)・[公開の順序](docs/40-decisions/ADR-0015-source-before-hosted-demo.md)・[公開ロードマップ](docs/roadmap.md)
- 2026-11-26にソースを公開した。READMEの冒頭で、実験段階であること、認証とアクセス制御がないこと、実データを入れず公開URLに置かないことを案内している。報告窓口は不具合・提案がIssue、セキュリティの問題が非公開の報告で、Pull Requestは受け付けない。公開と同じ作業で、非公開の脆弱性報告、Secret scanning、Push protectionを有効にした。 [README](README.md)・[セキュリティ報告](SECURITY.md)・[不具合や提案の報告](CONTRIBUTING.md)・[公開の手順](docs/50-operations/release.md)
