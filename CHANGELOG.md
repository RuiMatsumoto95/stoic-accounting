# 変更履歴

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
