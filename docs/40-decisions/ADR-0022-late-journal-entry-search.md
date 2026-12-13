---
status: 提案
decided: 2026-12-13
verified: 2026-12-13 @ f42de59 # フェーズ3の実装と試用DBでの受入結果を照合。ステータスは利用者の確認後に決める
code: [supabase/schema.sql, supabase/manual-migrations/20261203150000_journal_entry_versions.sql, supabase/manual-migrations/20261203170000_close_journal_write_paths.sql, supabase/manual-migrations/20261204120000_journal_history_read.sql, supabase/manual-migrations/20261213180000_company_entry_cycles.sql, supabase/manual-migrations/20261213180000_company_entry_cycles.test.sql, app/api/pdf/journal/route.ts, app/journals/page.tsx, app/settings/page.tsx, components/settings/EntryCycleSettings.tsx, lib/entry-cycle-rpc.ts, lib/use-entry-cycle-settings.ts, lib/journal-query.ts, lib/journal-search.ts, lib/journal-history.ts, lib/journal-late-entry.ts, lib/reports/journal.ts, lib/csv-export.ts, lib/entry-cycle.ts, __tests__/entry-cycle.test.ts]
related: [README.md, ADR-0004, ADR-0018, ADR-0019, ADR-0021, ../30-features/journal-history.md, ../30-features/journals.md, ../50-operations/db-change-procedure.md, ../../handover/denshi-gap-report.md]
---

# ADR-0022 通常の処理期間を過ぎた仕訳入力を抽出する

`decided` は提案の記録日。フェーズ2で初回設定の適用日を決定し、DB変更SQL・テスト、期限計算と判定の純粋関数を用意した。試用DBへは2026-12-13に適用した。フェーズ3で設定画面、検索、一覧と各出力に接続した。ブラウザー受入は確認待ち。 [適用手順と検証記録](../../supabase/manual-migrations/20261213180000_company_entry_cycles_apply.md)・[フェーズ3の受入手順](../../handover/late-entry-phase3-browser-check.md)

## 背景

事務処理規程で定めた通常の処理期間を過ぎて仕訳を入力した事実を確認できるようにする。仕訳日記帳・印刷・PDF・CSVで共通の条件を使い、訂正後も当初の入力が期限後だったかを確認できるようにする。取引日から暦で2か月を上限とする検査は製品側の設定制約とする。国税庁の最長2か月の説明は、通常の業務処理サイクルについての取扱いである。期限を過ぎた仕訳は登録し、確認できるようにする。 [要件定義 27行](../70-ideas/00-denshi/電子帳簿保存法_ストイック会計の要件定義.md#L27)・[国税庁一問一答・帳簿 問28〜30](https://www.nta.go.jp/law/joho-zeikaishaku/sonota/jirei/r0807/02.htm)

## 現行の事実確認

| 項目 | リポジトリで確認した結果と根拠 |
| --- | --- |
| 当初の取引日と入力日時 | 記録関数は仕訳ヘッダーの全列を `snapshot.entry` に保存する。現行定義のヘッダーは `date` とNULL可の `created_at` を含む。段階1のトリガーはINSERT時に `clock_timestamp()` を付け、UPDATEでの書換えを拒否する。読取りRPCは検索で `snapshot.entry.date` を参照し、詳細ではスナップショット全体を返す。 `recorded_at` は版の記録時刻として別に保存される。 [版記録SQL 59〜91・93〜117行](../../supabase/manual-migrations/20261203150000_journal_entry_versions.sql#L59)・[現行の仕訳ヘッダー 4459行](../../supabase/schema.sql#L4459)・[読取りSQL 54〜82・115〜120行](../../supabase/manual-migrations/20261204120000_journal_history_read.sql#L54) |
| 新規・CSV本登録 | 新規・複製は `CREATE`、CSV本登録は `CSV_IMPORT` を仕訳ごとに記録する。現行のCSVの同期登録と受付後の実行は共通の本登録関数を呼ぶ。取引日はCSVから取り込み、入力日時には仕訳INSERT時のDB時刻が入る。 [版記録SQL 163〜169行](../../supabase/manual-migrations/20261203150000_journal_entry_versions.sql#L163)・[同 452〜464行](../../supabase/manual-migrations/20261203150000_journal_entry_versions.sql#L452)・[現行の受付経路 1454行](../../supabase/schema.sql#L1454)・[同期経路 2421行](../../supabase/schema.sql#L2421)・[共通の本登録 3595〜3600行](../../supabase/schema.sql#L3595) |
| 当初版が欠ける経路 | 段階1より前の登録や段階1で残っていた直接INSERTの旧経路は、当初版が欠け得る。段階1で旧経路から更新・削除した場合は、その操作の版も欠け得る。段階2は通常ロールの旧経路を閉じ、すでに版がある仕訳にも現存仕訳すべてに `BASELINE` を追記した。履歴の完全性を扱う起点は段階2の適用時点である。したがって `BASELINE` の存在だけでは当初版の有無を判定できない。段階2より前に削除されて新履歴に版が一切記録されなかった仕訳は、現行の履歴検索で候補にできない。 [ADR-0018 21〜37・43〜48行](ADR-0018-journal-entry-versions.md#L21)・[段階2 SQL 54〜78行](../../supabase/manual-migrations/20261203170000_close_journal_write_paths.sql#L54) |
| 日記帳の日付範囲 | 選択会社・期の現行ヘッダー `journal_entries.date` にかかる。摘要などのヘッダー条件の後、科目・金額は明細取得後に同じ明細で照合する。 [日記帳のクエリ 29〜48・65〜89行](../../lib/journal-query.ts#L29) |
| 履歴の日付範囲 | 対象会社のどの版でも、その版の取引日が範囲と一致すれば仕訳を候補にする。複数条件は同じ版で照合する。候補一覧に表示する日付・状態は最新版の値で、「開く」と一致した仕訳の全版を参照できる。削除済みも候補に含まれる。詳細RPCは固定IDを1件ずつ受け取る。 [履歴の仕様 10〜16行](../30-features/journal-history.md#L10)・[読取りSQL 54〜120行](../../supabase/manual-migrations/20261204120000_journal_history_read.sql#L54) |
| 出力と会社の照合 | 印刷・CSVは取得済みの確定一覧を使い、PDFは共通処理で生成時に仕訳を読み直す。既存の履歴RPCは会社IDで結果を限定する。現在は一人で架空データを扱う試用を対象とし、認証済み利用者の会社所属を照合する機構はない。 [日記帳の出力仕様 62〜70行](../30-features/journals.md#L62)・[履歴RPCの権限 74〜76行](../20-database/security-rls.md#L74) |

試用DBの集計結果は検証記録で扱う。試用データで当初版が欠ける仕訳は、当初版なしとして扱う。 [適用手順と検証記録](../../supabase/manual-migrations/20261213180000_company_entry_cycles_apply.md#フェーズ2の検証記録)

## 会社ごとの設定と期限

- 初期状態は未設定。設定画面にサイクル、期限方式、必要に応じて猶予日数、適用開始日、設定履歴を表示する。「月次・翌月末まで」を標準候補とし、各社が事務処理規程を確認して保存した適用開始日から適用する。
- 設定表 `company_entry_cycles` は追記専用とする。`company_id`、`effective_from`（日付）、`cycle`、`deadline_rule`、`grace_days`、DBが付与する `created_at` を持つ。`(company_id, effective_from)` を主キーとする。会社への複合外部キーは、既存の `companies(id, kind)` を参照する `(company_id, company_kind)` とし、`company_kind` は保存RPCが取得する。会社種別は現行DBで変更不可で、期限計算にも使わない。 [現行の参照先キー 4734行](../../supabase/schema.sql#L4734)・[会社種別の変更防止 5297行](../../supabase/schema.sql#L5297)
- RLSを有効にし、アプリの表への直接権限を取り消す。会社IDを照合する読み取り・保存RPCを使い、対象ロールに必要な `EXECUTE` だけを付与する。会社IDの照合は対象行の整合性を保つために行う。表・関数の既定権限、RLS、アプリロールでの動作を確認する。 [DB変更手順](../50-operations/db-change-procedure.md#権限変更で確認する点)

| `cycle` | サイクル末日 | `CYCLE_END_PLUS_DAYS` の `grace_days` | `NEXT_MONTH_END` |
| --- | --- | --- | --- |
| `DAILY` | 取引日 | 0〜59日 | 使用不可 |
| `WEEKLY` | 月曜始まりの週の日曜日 | 0〜53日 | 使用不可 |
| `MONTHLY` | 取引月の末日 | 0〜29日 | 使用可。猶予日数は0 |

`CYCLE_END_PLUS_DAYS` は末日に整数日を加える。0日はその末日とする。`NEXT_MONTH_END` は翌月に移ってからその月の末日を取る。たとえば平年の2月28日と、うるう年の2月29日はともに3月31日、3月31日は4月30日が期限となる。休日も暦日で数える。期限日当日の日本時間中は期限内とし、入力日時を Asia/Tokyo の日付に変換して、期限日より後なら期限後とする。

上限日は、取引日から暦で2か月後の同日とし、対象月に同日がなければその月の末日とする。日次は任意の取引日と上限日の差が最短59日、週次はサイクル末日まで最大6日なので猶予53日までとする。月次の末日と上限日の差が最短となるのは、翌月が平年の2月で取引日が月初の場合で29日。翌月末は常に上限日の月の前月末に当たり、上限を満たす。これらをDBの行単位のCHECKで強制し、保存RPCは同じ制約に従って検証エラーを返す。日付によって同じ設定の可否が変わらない。設計値はグレゴリオ暦の400年分で確認した。DBとアプリの実装結果の照合は後続試験とする。

### 適用開始日と初回登録

案Aを採用する。初回・通常変更とも、適用開始日は日本時間の翌日以降。設定がすでにあれば、将来予約も含めた最新設定の適用開始日より後であることを保存RPCで強制する。たとえばJSTで6月に、最新設定が1月1日の会社へ4月1日付の設定を追加する操作は拒否する。適用される行は、当初の取引日以前で適用開始日が最も新しい設定。適用開始日は事務処理規程と合わせて事前に登録する。

### RPCとロック取得順序

- `save_company_entry_cycle` は会社行を `FOR NO KEY UPDATE` で取得し、次の文でDB時刻から日本の日付と最新設定日を取得する。 `READ COMMITTED` を要求し、待機後に先行する保存がコミットした設定を読めるようにする。固定スナップショットでは別の開始日の先行設定を読めず、主キーだけでは日付の逆順を防げない。検査とINSERTは同一トランザクションで行う。 [PostgreSQLの関数の揮発性とスナップショット](https://www.postgresql.org/docs/17/xfunc-volatility.html)
- 現行の仕訳保存は採番用アドバイザリロック → 仕訳行 → 期の `FOR SHARE`、年度確定・解除は期の更新行 → 会社単位のアドバイザリロック。設定の保存は会社行と設定行を使い、仕訳行・期の行・アドバイザリロックを取得しない。会社を参照する既存の外部キーの `FOR KEY SHARE` と、この会社行ロックは両立する。現行経路の取得順を読み合わせ、逆順となる取得を追加していないことを確認した。 [現行のロック取得順序](../20-database/triggers-constraints.md#ロック取得順序)・[PostgreSQLの行ロック](https://www.postgresql.org/docs/17/explicit-locking.html#LOCKING-ROWS)
- 保存、設定履歴の取得、一括取得はいずれも、既存の履歴RPCと同じく `postgres` 所有の `SECURITY DEFINER` とする。表への直接権限を付与せずに必要な書き込み・読み取りだけを許可するため。関数は `pg_catalog, pg_temp` に名前解決を固定し、対象表をスキーマ修飾する。 `EXECUTE` は `anon` と `authenticated` に明示付与する。 [既存の履歴RPCの権限](../20-database/security-rls.md#仕訳履歴の段階1と段階2)・[変更SQL](../../supabase/manual-migrations/20261213180000_company_entry_cycles.sql)

## 判定と検索結果

日記帳の現行仕訳に対して、同じ固定IDの `CREATE` または `CSV_IMPORT` の `snapshot.entry.date` と `snapshot.entry.created_at` を使う。訂正でこれらの当初値は変わらない。旧ログ・`BASELINE`・現行ヘッダーから当初の取引日を推定する処理は範囲外。CSV本登録は実際に仕訳をINSERTした日時で判定する。導入前の移行CSVは取引日が適用開始日前の分が対象外となり、適用開始日以降の取引は実入力日時と期限で判定する。

| 結果 | 決め方。上から順に評価する |
| --- | --- |
| 対象外 | 会社に設定が1件もない、または当初の取引日が分かり、その日より後にしか設定がない。 |
| 判定不能（当初版なし） | `CREATE`／`CSV_IMPORT` の版が見つからない、または版から当初の取引日を確定できない。 |
| 判定不能（入力日時が不明） | 当初の取引日と適用される設定はあるが、当初版の入力日時がNULL。 |
| 期限後 | 日本時間での入力日が期限日より後。 |
| 期限内 | 日本時間での入力日が期限日以前。 |

- 日記帳の検索の日付範囲は現行取引日にかかる。3月の取引日で登録した仕訳を4月の取引日へ訂正すると、当初の期限後判定を保ったまま日記帳の3月検索から外れる。当初の3月の日付から探す場合は履歴検索を使う。
- 母集団は、期限後の条件を外し、会社・期・現行日付・摘要・伝票番号・科目・明細金額など現在の他の検索条件をすべて満たす現行仕訳。科目と金額は同じ明細に適用する。母集団のうち期限後の固定IDを抽出し、同じ母集団から判定不能を「当初版なし」「入力日時が不明」に分けて集計し、対象外も別に数える。会社の設定が空なら未設定も表示する。
- 訂正や削除の行為は既存の訂正・削除履歴で扱う。削除済みの仕訳は履歴画面の日付範囲から探す。固定IDは入力せず、候補を開いて当初の版の取引日・入力日時と、設定履歴から求めた当時の期限を照合する。削除済み用の専用フィルターは初版の範囲外とする。

## 実装

1. `lib/entry-cycle.ts` に設定の選択・期限計算・判定を行う純粋関数を置く。日記帳とPDFから同じ関数を使う。
2. `get_journal_entry_origins` で、現在の会社・期に属する固定IDの当初版を一括取得する。1回あたり重複・NULLのない固定IDを1〜100件受け付ける。現在の仕訳と版の会社・期・固定IDを照合し、一致する `CREATE`／`CSV_IMPORT` のうち版番号が最小のものを選ぶ。固定ID、当初版の有無、当初の取引日・入力日時に絞り、当初版が欠けるIDも含めて要求順に返す。他社・別期・存在しないIDが混ざる場合は要求全体を拒否する。取得失敗は日記帳でもエラーとして扱う。
3. `lib/journal-search.ts` に `lateEntry=only` の読取り・検証・URL組み立てを追加する。`lib/journal-query.ts` では空欄検索と同様に、ヘッダー取得後・明細取得前に判定する。期限後指定時に科目・金額条件があれば、判定不能・対象外の候補も明細まで照合して件数に入れる。出力する仕訳の明細は既存どおり全明細とする。
4. 日記帳の期限後行に印を付け、画面・印刷・PDF・CSVで、固定IDごとに当初の取引日・入力日時・処理期限を示す。日付訂正後も現行の取引日と判定に使った取引日は区別できる欄名にする。一覧・印刷・PDFの条件欄に処理期限後の入力と判定不能・対象外の件数を表示する。CSVは既存の明細表の形式で判定根拠を列に出す。同じ会計期に複数の設定が混在する場合も、各行から期限を確認できるようにする。
5. 画面・印刷・PDF・CSVの照合単位は固定IDの件数。複合仕訳が複数行に展開されても1件とする。PDFは生成時に再取得するため、同一の検索条件とデータ状態で固定IDおよび処理期限を照合する。

当初版取得・判定・根拠の表示とCSVの追加列は `lateEntry=only` の検索に限る。通常の一覧にも期限後の印を出す機能は将来の拡張候補とする。設定が空の会社では当初版を取得せず、他の検索条件に合う仕訳を対象外として数える。各RPCバッチの結果は要求した固定IDの集合と照合する。

設定の保存は共通クライアントから書き込みRPCへのPOSTを使う。PostgRESTの既定の分離レベルは `READ COMMITTED` で、DB側でも保存時に検査する。設定保存と履歴の再取得は別の結果として扱う。現在の試用DB経由での保存はブラウザー受入で確認する。 [PostgRESTのトランザクション](https://docs.postgrest.org/en/stable/references/transactions.html)

## フェーズ2以降のテストと受入条件

| 検証 | 確認する結果 |
| --- | --- |
| 暦と期限 | 3月31日→4月30日、平年2月28日→3月31日、うるう年2月29日→3月31日。月曜と日曜の境界、年越し、猶予0、JSTの期限翌日0時の直前・直後。各固定日数上限は受理し、上限+1、負数、翌月末に日数を加える設定、非月次の翌月末は拒否する。月末やうるう年で暦の2か月の上限日を照合する。 |
| 設定と権限 | 最新設定より前・同日、JSTの今日以前、適用開始日の重複を拒否する。会社ごとに同日の設定を持てる。同じ会社への並行保存を確認する。RLS・表の直接権限、RPCの実行権限、会社・期・対象IDの不一致をアプリロールで確認する。初回については採用案の日付制約と同時保存を確認する。 |
| 版と検索・出力 | 固定日時で3月31日付を5月1日（JST）に登録し、4月へ訂正しても期限4月30日と期限後の判定が変わらない。新規とCSV本登録、未設定・適用前、当初版が欠ける仕訳、入力日時NULL、取得失敗を確認する。現行取引日と履歴の当初取引日それぞれの検索を確認する。科目・金額を組み合わせ、期限後・判定不能・対象外を同じ母集団で数える。画面・印刷・PDF・CSVで固定IDの件数、IDの集合、各IDの期限を照合する。URLの往復と不正な条件を確認し、PDFは400を返す。 |
| ブラウザー・架空データ | 通常の設定保存と履歴の表示を確認する。過去日から適用される日次設定は試験専用の会社・期に用意し、期限後と期限内の架空の仕訳を登録する。期限後の仕訳を訂正し、削除前に一覧・印刷・PDF・CSVを照合する。削除後は固定IDを入力せず履歴の日付範囲から当初版を開き、当時の期限と照合できれば合格。試験データの直接操作は通常の保存試験と区別する。 |

フェーズ3のブラウザー受入は2026-12-13に利用者が実施した（Chrome・日本語入力）。日次の過去設定と当初版の欠落は専用の架空会社・期で直接INSERT・直接DELETEにより用意し、通常の保存経路で確認した結果とは区別する。固定日時の月次テストは自動テストとして記録する。結果と未確認の範囲は受入手順の記録にある。 [受入手順](../../handover/late-entry-phase3-browser-check.md)

## 試用DBの読み取り確認 SQL

以下は利用者が試用DBのSQL Editorで実行する確認SQL。集計は現存仕訳を対象とし、結果は集計値だけを返す。削除済みの仕訳はこの件数の母集団の外にある。

### 1. 現存仕訳の当初版の有無

この1文を1回ずつ実行する。期待結果は件数だけを含む1行。 `without_origin` が当初版のない現存仕訳の総数で、後続の3つの内訳の合計と一致する。

```sql
with per_entry as (
  select e.id,
         count(v.version_no) as version_count,
         count(*) filter (where v.op = 'BASELINE') as baseline_count,
         count(*) filter (where v.op in ('CREATE', 'CSV_IMPORT')) as origin_count
  from public.journal_entries e
  left join public.journal_entry_versions v
    on v.entry_id = e.id and v.company_id = e.company_id and v.period_id = e.period_id
  group by e.id
)
select count(*) as current_entries,
       count(*) filter (where origin_count > 0) as with_origin,
       count(*) filter (where origin_count = 0) as without_origin,
       count(*) filter (where origin_count = 0 and baseline_count > 0) as without_origin_with_baseline,
       count(*) filter (where origin_count = 0 and baseline_count = 0 and version_count > 0) as without_origin_other_versions,
       count(*) filter (where version_count = 0) as without_any_version
from per_entry;
```

## フェーズ1の文書検査

- 2026-12-13、`node scripts/check-docs.mjs` は76ファイルを検査し、終了コード0、警告・エラーなし。
- `node scripts/check-docs.mjs --drift` は終了コード0、ずれの可能性57件。作業前の57件から増減はなく、ADR-0022の指摘は0件。
