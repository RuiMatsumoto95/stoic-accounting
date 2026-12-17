---
status: 現行
verified: 2026-12-17 @ 2fe6734 # 基点の作業ツリーで段階2b適用後の試用DB定義と照合
code: [supabase/schema.sql, supabase/manual-migrations/20261129120000_import_staging_compound.sql, supabase/manual-migrations/20261130223000_journal_edit_version.sql, supabase/manual-migrations/20261203150000_journal_entry_versions.sql, supabase/manual-migrations/20261204120000_journal_history_read.sql, supabase/manual-migrations/20261205120000_csv_import_trace.sql, supabase/manual-migrations/20261206150000_csv_import_rpc_performance.sql, lib/journal-history.ts, lib/journal-save.ts, lib/ledger-edit.ts, lib/csv-import.ts, lib/csv-import-batches.ts, lib/csv-import-yayoi.ts, lib/csv-import-negative.ts, lib/company-operations.ts, lib/opening-balances.ts, lib/fiscal-period-operations.ts, lib/errors.ts, lib/supabase-error-handler.ts, supabase/manual-migrations/20261206222500_csv_import_chunked_upload.sql, lib/csv-import-upload.ts, supabase/manual-migrations/20261207170000_csv_import_background.sql, supabase/manual-migrations/20261207170000_csv_import_background_cutover.sql, supabase/manual-migrations/20261214200000_account_display_history.sql]
related: [README.md, triggers-constraints.md, security-rls.md, tables.md, ../30-features/csv-import.md, ADR-0016, ADR-0017, ADR-0018, ADR-0019, ADR-0021]
---

# DB関数とRPC

## 会計期の科目名

`get_period_account_names(p_company_id, p_period_id)` は対象の期が指定会社に属することを検査し、現行一覧 `LIVE`、確定版 `CLOSE`、または移行版 `BASELINE` を返す。応答には会社・期・版番号・確定日時・採取日時・科目件数を含む。確定版の欠落は `PERIOD_ACCOUNT_NAMES_INCOMPLETE`。段階2bで試用DBに適用し、専用SQLテストを確認した。定義ダンプは2026-12-17に取得し、本体・付与権限を変更SQLと照合した。 [変更SQL](../../supabase/manual-migrations/20261214210000_period_account_names.sql)・[試用DBの適用結果](../../supabase/manual-migrations/20261214210000_period_account_names_apply.md#試用dbへの適用結果2026-12-14)

[スキーマ](../../supabase/schema.sql) の `public` には101関数がある。以下の一覧は主な関数を記載する。仕訳の書き込みRPC、履歴の読み取りRPC、科目変更履歴の記録トリガーなどは所有者の権限で動く（`SECURITY DEFINER`）。 [RLSと権限](security-rls.md#関数の実行権限)

## 仕訳保存と伝票番号

- `create_journal_entry` は明細を検証し、期単位の採番ロックの下で伝票番号を確定する。ヘッダーと明細を同じトランザクションで保存し、`{id, reference_number}` を返す。`p_reference_number` がNULLなら自動採番し、値があれば検証して採用する。`p_supplement` の既定はNULLで、空文字もNULLとして保存する。
- `update_journal_entry` は仕訳を行ロックした後に所属期を再確認し、`is_opening_balance = true` の仕訳を拒否する。ヘッダー更新 → 既存明細削除 → 新明細挿入の順で処理する。`p_reference_number = NULL` は番号を維持する。補足はNULLで維持、空文字で削除、その他で上書きする。
- `p_lines` は明細オブジェクトのJSON配列。`side` は `DEBIT`／`CREDIT`、`account_id` はUUID文字列、`amount` は正の数の文字列（整数部1〜13桁、小数部は最大2桁）。任意の `tax_code` は文字列またはNULL。2行以上かつ借方・貸方各1行以上を要求し、合計の一致を確認する。明細の `line_number` は配列順の1始まり。
- 自動採番は、同じ期の非NULLの最大番号に1を足す（番号がなければ1）。途中の欠番は埋めず、最大番号の仕訳を削除すると番号を再利用し得る。手入力の範囲は1〜999999999。直接INSERTではNULLを許し、非NULL番号の重複と範囲外は一意インデックス・CHECKが拒否する。取得順は [ロック取得順序](triggers-constraints.md#ロック取得順序) を参照。

### 仕訳の版照合

- `update_journal_entry` は末尾に `p_expected_updated_at timestamptz DEFAULT NULL` を受け取る7引数の定義1本。`EXECUTE` の付与先は `anon`／`authenticated`。版照合は2026-11-30に試用DBへ適用し、`schema.sql` に段階1の履歴記録を含む定義を収録した。 [適用履歴](migrations.md#変更sqlの順序と本番適用履歴)
- 元帳は取得した版を文字列のまま渡す。版を省略するかNULLを渡した場合は従来どおり保存する。
- 採番用ロックと仕訳行の `FOR UPDATE` の後で、指定された版と `journal_entries.updated_at` を `IS DISTINCT FROM` で照合する。不一致は `P0001 / ENTRY_MODIFIED` を返し、ヘッダー・明細を変更しない。
- 仕訳の明細は保存時に挿入し直す。元帳の編集処理はクリック時の明細IDを再取得時に照合し、保存後の行は仕訳IDと最終の明細配列における1始まりの位置で特定する。版がNULLの仕訳と明細固有の摘要を持つ仕訳は、元帳の編集用処理で拒否する。 [適用後の確認手順](../../supabase/manual-migrations/20261130223000_journal_edit_version_apply.md#3-適用後の確認)

### CSV本登録（複合仕訳の検証）

`import_staging_entries` は指定IDの重複・NULL・欠落・処理済みを拒否し、取り込み行と登録先の期の会社が一致することを確認する。日付は `YYYY-MM-DD` の実在日。全件成功時に `is_processed` を更新し、途中で失敗すると全件を取り消す。複合仕訳対応は2026-11-29、仕訳履歴の段階1は2026-12-03に試用DBへ適用した。

CSVの負数は、読み込み側で反対側の正の金額に振り替えてから中間表に追加する。本登録RPCは負数を含む中間行を従来どおり拒否する。 [CSVの負数変換](../30-features/csv-import.md#単純仕訳の負数)

- グループなしは中間表1行を仕訳1件とする。負数は拒否し、片側だけが正ならその金額を両方に使う。両側が正で値が異なる場合も拒否する。複合仕訳は弥生形式で使い、入力配列にグループが最初に現れた位置で仕訳1件として採番する。各明細は `group_seq` 順。仕訳摘要はその順で最初の空でない摘要を採用し、行ごとの摘要は中間表に残す。
- グループ全行の指定、実際の明細数と全行の予定明細数、連続した明細順、同じ日付、各行が片側だけに科目と正の金額を持つことを検査する。予定数との比較は、貸借が一致したままの明細欠損も検出する。貸借一致と明細の保存は既存関数で処理する。ロックはバッチ行から取り、続いて対象中間行をID順、会計期の採番、ファイルハッシュがあれば会社・ハッシュ、会計期の順に取得する。 [ロック取得順序](triggers-constraints.md#ロック取得順序)
- 補助科目の反映は、独自形式を含む全形式と適用前から残る未処理行に及ぶ。指定の親科目と会社が一致する補助科目を、仕訳明細の科目として保存する。
- 複合仕訳対応時の2引数版は登録仕訳件数を返し、仕訳の検証エラーには仕訳の通し番号と摘要を付けた。現行のバッチ単位のRPCは下記の契約を使う。 [複合仕訳の変更SQL](../../supabase/manual-migrations/20261129120000_import_staging_compound.sql)

### CSV取込の照合（フェーズE）

| RPC | 契約 |
| --- | --- |
| `find_csv_import_duplicate` | 会社とファイルのハッシュ、または会社とバッチIDから、既存バッチの概要を返す。 |
| `stage_csv_import` | 会社・会計期、ファイル単位のUUID、ハッシュ、元行数、スキップ行番号、解析結果、重複の確認IDを受け取る。バッチと中間行を同時に保存する。 |
| `adopt_legacy_csv_import` | 会社・期・UUID・選択した中間行IDを指定し、会計期未指定の既存行をバッチへ割り当てる。 |
| `exclude_csv_import_entry`・`discard_csv_import_batch` | 選んだ仕訳の中間行を除外するか、未登録バッチと中間行をまとめて破棄する。 |
| `import_staging_entries` | 会社・期・バッチID・表示順の中間行ID・確認IDを受け取る。確定済みの同じバッチIDを再試行すると、既存の確定結果を返す。 |
| `read_csv_import_batches`・`read_csv_import_result_rows` | 指定会社・バッチの概要と確定結果の明細を返す。金額は文字列。画面は件数と一意IDを全ページで照合する。 |

既存の2引数版はロールバック用に名前を変更し、通常ロールの実行権限を取り消す。新RPCのロック順、権限、業務エラーと取込前後の集計は適用手順に記載する。 [フェーズEの適用手順](../../supabase/manual-migrations/20261205120000_csv_import_trace_apply.md)

仕訳処理中の業務エラーはSQLSTATE `P0001` と業務コードを返し、`DETAIL` は「元CSVの行番号 n」または「行番号不明」。中間表RPCまたは本登録RPCから `57014` が返った場合、アプリは `CSV_IMPORT_TIMEOUT` に変換する。本登録は同じバッチを照会し、確定済みなら確定結果を表示し、未確定なら分割を案内する。時間切れ後の照会に失敗した場合は `CSV_IMPORT_TIMEOUT_RESULT_UNKNOWN` として結果の再取得を案内する。

性能改善SQLは、単純仕訳と複合仕訳の中間行を別の索引経路で読み、採番ロック下でバッチ内の次の番号を求める。例外処理はバッチで1か所とし、仕訳・明細・照合結果・履歴・版の原子性を維持する。中間表RPCは元行番号の検査と件数集計をまとめる。2026-12-06に試用DBへ適用し、SQLテスト2本が成功した。 [性能改善SQLと適用結果](../../supabase/manual-migrations/20261206150000_csv_import_rpc_performance_apply.md)

1ファイルあたりの仕訳数に上限は設けない。試用DBの `statement_timeout` は `anon` 3秒、`authenticated` と `authenticator` は8秒。適用後の1,200仕訳・中間表1,599行では、ブラウザー計測1回で `stage_csv_import` が1,962 ms、`import_staging_entries` が2,772 msだった。SQL Editorの `postgres` ロールで本登録RPCを測った3回は1,989〜2,263 msで、遅延制約は別に測定した。大量取込への対応は別途検討する。 [試用DBの計測条件と結果](../60-testing/manual-verification.md#e-6のrpc改善適用後の計測)・[大量取込の検討課題](../70-ideas/backlog.md#csv取込とデータの持ち出し)

### CSVの分割送信（ADR-0021 段階1・試用DBへ適用済み）

2026-12-06に試用DBへ適用したRPC。すべて `SECURITY DEFINER` で、`EXECUTE` を `anon`・`authenticated` に付与する。現行アプリは使わず、`stage_csv_import` は切り戻し用に残す。 [適用手順と検証結果](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload_apply.md)

| RPC | 引数と戻り値 |
| --- | --- |
| `begin_csv_import_upload` | 会社・期・UUID・ハッシュ・元行数・スキップ行番号・予定中間行数・予定チャンク数を受け取る。`{id, state, received_chunks}` を返す。状態は `UPLOADING` または `STAGED`。送信中の同一条件は再試行できる。公開済みの同一会社・ID・期・ハッシュなら `STAGED` を返す。 |
| `append_csv_import_upload_chunk` | 会社・UUID・0始まりのチャンク番号・JSONの行配列を受け取り、`{chunk_no, row_count, already_received}` を返す。DBでは1〜5,000行を受け付け、再送は受け取った `jsonb` の文字列表現から計算したSHA-256で照合する。 |
| `commit_csv_import_upload` | 会社・期・UUID・ハッシュ・重複確認IDを受け取り、送信確定済みのUUIDを返す。チャンク・件数・元行番号・仕訳グループを照合し、バッチと中間行を同じトランザクションで公開する。同じ会社・UUID・期・ハッシュの公開済みバッチがあれば成功を返す。 |
| `discard_csv_import_upload` | 会社・UUIDを受け取り、送信中データを削除したかを真偽値で返す。 |
| `read_csv_import_uploads` | 会社を受け取り、未完了の送信のUUID・期・予定件数・受信済み件数・開始日時・更新日時を返す。 |

送信中の見出しが見つからない場合は `CSV_IMPORT_UPLOAD_NOT_FOUND`、同じ番号と異なる内容を受け取った場合は `CSV_IMPORT_UPLOAD_CHUNK_CONFLICT`、予定のチャンクや件数がそろわない場合は `CSV_IMPORT_UPLOAD_INCOMPLETE` を `P0001` で返す。重複確認は送信確定時に会社とハッシュのロックの下で行う。内部の `lock_csv_import_upload_target` の実行権限は通常ロールから取り消す。 [ロック順](../../supabase/manual-migrations/20261206222500_csv_import_chunked_upload_apply.md#2-ロックと2接続での検証)

### CSVの受付と定期実行（ADR-0021 段階2）

公開の同期RPCは同じシグネチャと戻り値を維持し、対象の会計期・バッチに有効な受付がなければ内部の本登録関数を呼ぶ。確定済みバッチの再送は既存の結果を読み取る。ワーカーは受付に保存した会社・期・バッチ・順序付き中間行ID・重複確認IDを読み、同じ内部関数を呼ぶ。専用ロールはワーカーの入口と補助関数を実行できる。 [引数・関数と付与先の設計](../40-decisions/ADR-0021-csv-import-background-registration.md#受付に保存する値と本登録の呼び出し)

受付RPCの依頼キーは会社IDと依頼UUID。照会は会社の有効な受付、指定バッチの直近の終了状態、指定UUIDの結果を読み、失敗コードと取得できる元CSV行番号を返す。受付中に拒否する操作と、既存ロックとの順序はADRに記載する。 [排他の設計](../40-decisions/ADR-0021-csv-import-background-registration.md#受付と既存操作の排他) · [結果照会の設計](../40-decisions/ADR-0021-csv-import-background-registration.md#受付の再送と結果照会)

| 公開RPC | 引数 | 戻り値 |
| --- | --- | --- |
| `enqueue_csv_import_job` | `p_company_id uuid`、`p_period_id uuid`、`p_batch_id uuid`、`p_staging_ids uuid[]`、`p_confirmed_batch_id uuid`、`p_staging_revision bigint`、`p_request_id uuid` | 受付または同一依頼の状態を `jsonb` で返す。 |
| `read_csv_import_jobs` | `p_company_id uuid`、`p_batch_id uuid DEFAULT NULL`、`p_request_id uuid DEFAULT NULL` | `setof jsonb`。会社の有効な受付。バッチ指定時はそのバッチに絞り、直近の終了結果も返す。依頼指定時はその依頼だけを返す。 |
| `cancel_csv_import_job` | `p_company_id uuid`、`p_job_id uuid` | `jsonb`。`QUEUED` なら取消後、他の状態なら現状態、対象がなければNULL。 |
| `read_csv_import_background_enabled` | なし | `boolean`。未設定時は `false`。 |
| `read_csv_import_staging_revision` | `p_company_id uuid`、`p_batch_id uuid` | `bigint`。バッチがなければNULL。 |
| `edit_csv_import_staging_row` | `p_company_id uuid`、`p_batch_id uuid`、`p_staging_id uuid`、`p_changes jsonb` | 対象1行の編集後の版を `bigint` で返す。省略したキーは既存値を維持する。変更金額の整数部は13桁、小数部は2桁まで。負数や非数値は型変換前に `INVALID_STAGING_ROWS` で拒否する。 |
| `import_staging_entries` | `p_company_id uuid`、`p_period_id uuid`、`p_batch_id uuid`、`p_staging_ids uuid[]`、`p_confirmed_batch_id uuid` | 従来と同じ照合概要の `jsonb`。同じ確定済みバッチの再照会でも既存結果を返す。 |

新規受付の `P0001` は無効時の `CSV_IMPORT_BACKGROUND_DISABLED`、有効受付があるときの `CSV_IMPORT_IN_PROGRESS`、一時競合の `CSV_IMPORT_OPERATION_BUSY`、版不一致の `CSV_IMPORT_STAGING_CHANGED`、依頼キー再利用時の `CSV_IMPORT_REQUEST_CONFLICT`。対象の照合・中間行の検査では既存の `CSV_IMPORT_BATCH_NOT_FOUND`、`CSV_IMPORT_PERIOD_MISMATCH`、`CSV_IMPORT_BATCH_NOT_PENDING`、`INVALID_CSV_IMPORT_BATCH`、`INVALID_STAGING_ROWS`、`PERIOD_CLOSED`、`CSV_IMPORT_ISOLATION_REQUIRED` を返す。処理失敗は受付に既存の業務コード、または `CSV_IMPORT_WORKER_TIMEOUT`、`CSV_IMPORT_WORKER_QUERY_CANCELLED`、`CSV_IMPORT_WORKER_ABORTED` を記録する。 [変更SQLと適用手順](../../supabase/manual-migrations/20261207170000_csv_import_background_apply.md)

### 仕訳履歴の段階1

- `create_journal_entry`、7引数版の `update_journal_entry`、`import_staging_entries` は、明細の保存後に `record_journal_entry_version` を呼ぶ。引数と戻り値を維持する。履歴の `version_no` は `updated_at` による版照合とは独立している。
- `bulk_update_journal_entries(p_company_id, p_entry_ids, p_date DEFAULT NULL, p_description DEFAULT NULL)` は指定した日付・摘要を変更する。NULLは維持、摘要の空文字は空文字への変更。両方NULLは `P0001 / INVALID_JOURNAL_BULK_UPDATE`。
- `bulk_delete_journal_entries(p_company_id, p_entry_ids)` は単票・一括削除に共通。削除前の全明細を残し、削除の失敗時は同時に取り消す。
- 両一括RPCは同じ会社の現存する対象だけをID順にロックし、期首残高仕訳を拒否する。会計期・確定状態は従来の複合外部キーとトリガーで検査する。戻り値は `void`。RPCと履歴表の権限は [段階1の権限](security-rls.md#仕訳履歴の段階1と段階2) を参照。 [適用手順](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)

### 仕訳履歴の段階2（2026-12-03に試用DBへ適用済み）

専用RPC5本の定義と通常ロールの `EXECUTE` を維持する。明細の保存・検証と採番の内部関数5本は通常ロールから単独で実行できなくなる。期首残高のトリガーも使う `period_assert_open` の権限は維持する。移行SQLは `postgres` で `record_journal_entry_version` を実行し、現存仕訳に `BASELINE` を記録する。適用時は4,104件の仕訳すべてに1件ずつ追加した。 [取消対象と根拠](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md#1-前提とロック)

### 仕訳履歴の読み取り（2026-12-04に試用DBへ適用済み）

| RPC | 取得 |
| --- | --- |
| `search_journal_entry_histories` | 指定会社内の各版を固定ID、取引日の範囲、伝票番号、摘要・補足で検索する。複数条件は同じ版で照合し、仕訳単位で返す。既定50件、上限200件。 |
| `get_journal_entry_history` | 指定会社・固定IDの版を `p_after_version_no`（既定0）より後から版番号昇順で返す。既定200件、上限500件。会社が違うIDは0件。 |

業務上の入力拒否は `P0001` と `INVALID_COMPANY`、`INVALID_REFERENCE_NUMBER`、`JOURNAL_HISTORY_FILTER_REQUIRED`、`INVALID_JOURNAL_HISTORY_DATES`、`INVALID_JOURNAL_HISTORY_ID`、`INVALID_JOURNAL_HISTORY_PAGE` の該当するコードで返す。利用者が試用DBで検証SQLの通過を確認した。 [設計判断](../40-decisions/ADR-0019-journal-history-view-and-fixed-id.md)・[適用・検証記録](../../supabase/manual-migrations/20261204120000_journal_history_read_apply.md)

## 会社作成

`create_company` は会社名の前後の空白を除き、空名・不正な会社の区分・課税方式・日付範囲を拒否する。課税方式にNULLを渡すと `EXEMPT`。個人の最初の期は同じ年の1月1日〜12月31日を要求する。会社と初期科目・別名を登録し、法人は科目コード `540`、個人は `400` を繰越先に設定する。終了日から期名を作って当期にし、`{company_id, period_id, account_count}` を返す。

## 期首残高の取得・手動設定

- `get_opening_balances_for_period` は対象期に手動設定のヘッダーがあればその明細を返す。明細0件の手動設定も有効。ヘッダーがなければ `get_derived_opening_balances_for_period` に委ねる。
- 導出は対象期より前で最新の手動設定を基準にし、前に設定がなければ会社の最初の期を基準にする。基準日から対象期首の前日までの仕訳を、借方を正、貸方を負として集計する。損益と事業主貸借の動きの合計は繰越先へ集約する。基準と仕訳を合算し、残高0の行は返さない。手動設定がない会社で最初の期より前の仕訳がある場合や、集約額が0以外で繰越先がない場合はエラーになる。
- `save_period_opening_balances` は `{account_id, balance}` の配列を受け取る。科目IDの重複・他社科目を拒否し、残高は小数第2位までの値で絶対値が10兆未満。合計が0にならない場合、`p_auto_balance = true` なら繰越先に差額を加える。繰越先が未設定ならエラーになる。0の明細を除いて保存し、`SET` 履歴に変更前後を記録して `{period_id, line_count, auto_balanced, adjustment}` を返す。
- `clear_period_opening_balances` は手動設定があれば `CLEAR` 履歴に変更前を記録し、ヘッダーを削除する。明細は連鎖削除され、次回取得は導出値に戻る。

## 年度確定・解除

| RPC | 結果 |
| --- | --- |
| `get_period_close_check` | `{closed, errors, warnings}`。E1〜E5が確定を止める条件。W1・W3は警告。 |
| `close_fiscal_period` | 直前の期が未確定なら拒否し、E1〜E5をトリガーで再検査する。成功時に確定日時と `CLOSE` 履歴を保存し、`{period_id, closed_at, warnings}` を返す。 |
| `reopen_fiscal_period` | 直後の期が確定済みなら拒否する。成功時に確定日時をNULLに戻して `REOPEN` 履歴を保存し、`{period_id, closed_at}` を返す。 |

| 項目 | 条件 |
| --- | --- |
| E1 | 直前の期が未確定。 |
| E2 | 期首残高の自動導出が `OPENING_BASE_UNDETERMINED` または `CARRY_FORWARD_NOT_SET` を返す。手動設定がある期も導出の可否を確認する。 |
| E3 | 期末までの損益・事業主貸借の繰越額が0以外で、繰越先が未設定。 |
| E4 | 財務諸表区分が未設定の科目に期末日以前の仕訳明細がある。 |
| E5 | 同じ会社の別の期と日付範囲が重なる。 |
| W1 | 会社全体に未処理のCSV取り込み行がある。 |
| W3 | 対象期に仕訳がない。 |

確定前チェックの5関数（`get_period_close_check`、`period_close_errors`、`period_close_prev_open`、`period_close_warnings`、`period_carry_forward_amount`）は `VOLATILE`。確定・解除は1トランザクションにつき1期を処理する。仕訳や期首残高への影響は [年度確定後の書き込み](triggers-constraints.md#年度確定後の書き込み) を参照。

## エラーコード

独自エラーはSQLSTATE `P0001` を使い、`MESSAGE` に業務コード、必要に応じて `DETAIL` に補足を入れる。CSV本登録の仕訳処理では、指定の業務コードを保持し、そのほかの処理失敗は `CSV_IMPORT_REGISTRATION_FAILED` にまとめる。`DETAIL` には元CSVの行番号または「行番号不明」を付ける。

| 処理 | `P0001` の業務コード |
| --- | --- |
| 仕訳・期間の日付 | `INVALID_JOURNAL_LINES`、`DEBIT_CREDIT_MISMATCH`、`OUT_OF_PERIOD`、`PERIOD_HAS_OUTSIDE_ENTRIES`、`ENTRY_NOT_FOUND`、`PERIOD_NOT_FOUND`、`OPENING_BALANCE_EDIT_FORBIDDEN`、`ENTRY_PERIOD_CHANGED`、`ENTRY_MODIFIED`、`INVALID_JOURNAL_BULK_UPDATE`、`JOURNAL_CREATED_AT_IMMUTABLE` |
| 仕訳履歴の読み取り | `JOURNAL_HISTORY_FILTER_REQUIRED`、`INVALID_JOURNAL_HISTORY_DATES`、`INVALID_JOURNAL_HISTORY_ID`、`INVALID_JOURNAL_HISTORY_PAGE` |
| 採番・CSV | `DUPLICATE_REFERENCE_NUMBER`、`INVALID_REFERENCE_NUMBER`、`INVALID_STAGING_ROWS`、`INVALID_DATE`、`COMPANY_MISMATCH` |
| 会社・科目 | `INVALID_COMPANY`、`COMPANY_KIND_IMMUTABLE`、`COMPANY_ID_IMMUTABLE`、`INVALID_ACCOUNT_HIERARCHY`、`INVALID_CARRY_FORWARD_ACCOUNT` |
| 期首残高 | `OPENING_BALANCE_INVALID_LINES`、`OPENING_BALANCE_INVALID_ACCOUNT`、`OPENING_BALANCE_UNBALANCED`、`OPENING_BASE_UNDETERMINED`、`CARRY_FORWARD_NOT_SET`、`REFERENCE_NOT_FOUND_OR_OTHER_COMPANY` |
| 年度確定・解除 | `PERIOD_CLOSED`、`PERIOD_CLOSE_PREVIOUS_OPEN`、`PERIOD_REOPEN_NEXT_CLOSED`、`PERIOD_CLOSE_CHECK_FAILED`、`ACCOUNT_IN_CLOSED_PERIOD`、`CARRY_FORWARD_LOCKED`、`PERIOD_CLOSED_FIELDS`、`PERIOD_OVERLAPS_CLOSED`、`PERIOD_ALREADY_CLOSED`、`PERIOD_NOT_CLOSED` |

アプリのエラー変換は `P0001` の `MESSAGE` をエラー定義に照合し、対応する業務エラーに変換する。コードによって補足を表示文に加える。SQLSTATEと制約名で変換するものもある。 [エラー変換](../../lib/supabase-error-handler.ts) [エラー定義](../../lib/errors.ts)

| SQLSTATE | アプリでの変換 |
| --- | --- |
| `23505` | `uq_journal_entries_period_reference_number` → `DUPLICATE_REFERENCE_NUMBER`、`companies_name_key` → `DUPLICATE_COMPANY_NAME`、それ以外 → `DUPLICATE_ACCOUNT_CODE`。 |
| `23514` | `journal_entries_reference_number_range` → `INVALID_REFERENCE_NUMBER`。他のCHECK違反は既定の `DB_QUERY_FAILED`。 |
| `23503` | 手動期首設定の期参照 → `OPENING_BALANCE_MANUAL_SET_EXISTS`、同明細の科目参照 → `OPENING_BALANCE_ACCOUNT_IN_USE`。仕訳の期、仕訳明細の仕訳、テンプレート明細の親への参照 → `REFERENCE_NOT_FOUND_OR_OTHER_COMPANY`。それ以外 → `ACCOUNT_NOT_FOUND`。 |
| `42501` | `PERMISSION_DENIED`。 |

## 主な通常関数

引数名はRPCで使う名前。`uuid`・`date` などの型はDB定義に従う。実行権限は [RLS と権限](security-rls.md#関数の実行権限) を参照。

### 仕訳・伝票番号

| 関数と引数 | 戻り値 | 役割 |
| --- | --- | --- |
| `create_journal_entry(p_period_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL)` | `jsonb` | 新規のヘッダーと明細を保存し `CREATE` の版を残す。 |
| `update_journal_entry(p_entry_id uuid, p_date date, p_description text, p_reference_number integer, p_lines jsonb, p_supplement text DEFAULT NULL, p_expected_updated_at timestamptz DEFAULT NULL)` | `void` | 版を照合し、ヘッダー更新と明細の全置換後に `UPDATE` の版を残す。 |
| `import_staging_entries(p_period_id uuid, p_staging_ids uuid[])` | `integer` | 指定した中間行を一括登録し、各仕訳に `CSV_IMPORT` の版を残す。 |
| `bulk_update_journal_entries(p_company_id uuid, p_entry_ids uuid[], p_date date DEFAULT NULL, p_description text DEFAULT NULL)` | `void` | 一括変更した各仕訳に `BULK_UPDATE` の版を残す。 |
| `bulk_delete_journal_entries(p_company_id uuid, p_entry_ids uuid[])` | `void` | 単票・一括削除の直前に `DELETE` の版を残す。 |
| `lock_journal_entries_for_batch(p_company_id uuid, p_entry_ids uuid[])` | `uuid[]` | 一括RPCの内部関数。会社内の対象をID順に行ロックし、期首残高仕訳を拒否する。 |
| `record_journal_entry_version(p_entry_id uuid, p_op text)` | `void` | 内部関数。仕訳行ロック下で次の版番号を付けて全明細を記録する。 |
| `search_journal_entry_histories(p_company_id uuid, p_entry_id uuid DEFAULT NULL, p_date_from date DEFAULT NULL, p_date_to date DEFAULT NULL, p_reference_number integer DEFAULT NULL, p_keyword text DEFAULT NULL, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)` | `TABLE` | 指定会社の全版を検索し、該当する仕訳を1件1行で返す。 |
| `get_journal_entry_history(p_company_id uuid, p_entry_id uuid, p_after_version_no bigint DEFAULT 0, p_limit integer DEFAULT 200)` | `TABLE` | 指定会社の仕訳の各版を版番号順に返す。 |
| `validate_journal_lines(p_lines jsonb)` | `void` | 仕訳明細の形式・借貸を検証する（`STABLE`）。 |
| `insert_journal_lines(p_entry_id uuid, p_lines jsonb)` | `void` | 明細を再検証し、配列順の行番号を付けて挿入する。 |
| `lock_period_for_numbering(p_period_id uuid)` | `void` | 期別の採番用アドバイザリロックを取得し、期の存在を確認する。 |
| `next_reference_number(p_period_id uuid)` | `integer` | 採番ロック下でその期の最大伝票番号に1を足す。 |
| `check_reference_number(p_period_id uuid, p_reference_number integer, p_exclude_entry_id uuid DEFAULT NULL)` | `void` | 手入力番号の範囲と期内重複を確認する。編集時は自分の仕訳を除外できる。 |

### 会社作成

| 関数と引数 | 戻り値 | 役割 |
| --- | --- | --- |
| `create_company(p_name text, p_kind text, p_tax_method text, p_start_date date, p_end_date date)` | `jsonb` | 会社、初期科目・別名、繰越先、当初の会計期間を登録する。 |
| `company_seed_accounts(p_kind text)` | `jsonb` | 会社の区分別の初期科目と別名のJSON配列を返す（`IMMUTABLE`）。 |

### 期首残高・集計

| 関数と引数 | 戻り値 | 役割 |
| --- | --- | --- |
| `get_opening_balances_for_period(target_period_id uuid)` | `TABLE(account_id uuid, balance numeric)` | 指定期の手動設定を優先し、なければ導出する。 |
| `get_derived_opening_balances_for_period(target_period_id uuid)` | `TABLE(account_id uuid, balance numeric)` | 対象期間より前の手動設定と仕訳から期首残高を導出する。 |
| `save_period_opening_balances(p_period_id uuid, p_lines jsonb, p_memo text DEFAULT NULL, p_auto_balance boolean DEFAULT false)` | `jsonb` | 手動設定のヘッダーを保存し、明細を置き換えて履歴を記録する。 |
| `clear_period_opening_balances(p_period_id uuid)` | `void` | 手動設定の解除を記録してヘッダーを削除する。 |
| `opening_balance_account_ok(p_type text, p_bs_category text, p_company_kind text)` | `boolean` | 種別・B/S区分・会社の区分から使用できる科目か判定する（`IMMUTABLE`）。 |
| `get_pl_data(target_period_id uuid)` | `TABLE(account_id uuid, total_debit numeric, total_credit numeric)` | 指定期について `is_opening_balance = false` の仕訳明細を科目別に借方・貸方集計する（`STABLE`）。 |

### 年度確定・解除

| 関数と引数 | 戻り値 | 役割 |
| --- | --- | --- |
| `get_period_close_check(p_period_id uuid)` | `jsonb` | 確定状態と確定前チェックを返す。 |
| `close_fiscal_period(p_period_id uuid, p_memo text DEFAULT NULL)` | `jsonb` | 対象期の `closed_at` を設定する。検査・履歴の書き込みはトリガーで行う。 |
| `reopen_fiscal_period(p_period_id uuid, p_memo text DEFAULT NULL)` | `jsonb` | 対象期の `closed_at` をNULLに戻す。順序の検査・履歴の書き込みはトリガーで行う。 |
| `period_close_errors(p_period_id uuid)` | `text[]` | 確定を拒否する理由（E1〜E5）を集める。 |
| `period_close_prev_open(p_period_id uuid)` | `boolean` | 開始日順で直前の期が未確定か調べる。 |
| `period_close_warnings(p_period_id uuid)` | `text[]` | 会社全体の未処理取込行と対象期の仕訳の有無を調べる。 |
| `period_carry_forward_amount(p_company_id uuid, p_target_start date)` | `numeric` | 損益・事業主貸借から繰越先に集約する金額を計算する。 |
| `period_lock_company(p_company_id uuid, p_exclusive boolean)` | `void` | 会社単位の共有または排他アドバイザリロックを取得する。 |
| `guard_period_range(p_company_id uuid, p_period_id uuid, p_start date)` | `void` | 確定済みの期の終了日以前に始まる別の期の作成・変更を拒否する。 |
| `period_assert_open(p_period_id uuid)` | `void` | 期の行を `FOR SHARE` で読み、確定済みなら拒否する。 |

## 主な行トリガー関数

すべて引数なし、戻り値は `trigger`。同じ関数を複数の表で使う場合がある。個別の発火条件は [行トリガー一覧](triggers-constraints.md#行トリガー一覧) を参照。

| 関数 | 使用する表 |
| --- | --- |
| `bump_parent_entry_updated_at` | `journal_lines` |
| `check_company_carry_forward` | `companies` |
| `check_fiscal_period_entries` | `fiscal_periods` |
| `check_journal_entry_balance` | `journal_entries`、`journal_lines` |
| `check_journal_entry_period` | `journal_entries` |
| `check_opening_balance_line_account` | `period_opening_balance_lines` |
| `check_opening_balance_set_balanced` | `period_opening_balance_lines` |
| `fill_account_company_kind` | `accounts` |
| `fill_journal_entry_company` | `journal_entries` |
| `fill_journal_line_company` | `journal_lines` |
| `fill_opening_balance_company` | `period_opening_balance_lines`、`period_opening_balance_logs`、`period_opening_balance_sets` |
| `fill_template_line_company` | `journal_template_lines` |
| `fix_journal_entry_created_at` | `journal_entries` |
| `forbid_company_id_change` | `accounts`、`fiscal_periods`、`import_staging`、`journal_entries`、`journal_lines`、`journal_template_lines`、`journal_templates`、`mapping_rules`、`period_opening_balance_lines`、`period_opening_balance_logs`、`period_opening_balance_sets` |
| `forbid_company_kind_change` | `companies` |
| `forbid_opening_balance_period_change` | `period_opening_balance_lines`、`period_opening_balance_sets` |
| `guard_account_in_closed_periods` | `accounts` |
| `guard_carry_forward_account` | `accounts` |
| `guard_closed_carry_forward` | `companies` |
| `guard_closed_period_journal_entry` | `journal_entries` |
| `guard_closed_period_journal_line` | `journal_lines` |
| `guard_closed_period_opening_balance` | `period_opening_balance_lines`、`period_opening_balance_sets` |
| `guard_fiscal_period_dates` | `fiscal_periods` |
| `guard_fiscal_period_delete` | `fiscal_periods` |
| `guard_fiscal_period_insert` | `fiscal_periods` |
| `guard_journal_line_change` | `journal_lines` |
| `guard_opening_balance_line_accounts` | `accounts` |
| `guard_period_close_state` | `fiscal_periods` |
| `record_account_display_history` | `accounts`。所有者の権限で `account_display_history` に追記する内部関数。アプリロールへの実行権限は付与しない。 |
| `inherit_parent_account_attrs` | `accounts` |
| `log_journal_entry_changes` | `journal_entries` |
| `propagate_parent_account_attrs` | `accounts` |
| `touch_journal_entry_updated_at` | `journal_entries` |

## イベントトリガー用関数（1本）

`rls_auto_enable() → event_trigger` は `SECURITY DEFINER`、`search_path = pg_catalog`。対象のDDLイベントから `public` のテーブル作成を拾い、RLSを有効化する定義。イベントトリガー自体の登録は [ダンプの範囲](security-rls.md#rlsを自動で有効にする関数) を参照。
