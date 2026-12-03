---
status: 採用
decided: 2026-12-03
verified: 2026-12-04 @ 40fe5f6
code: [supabase/schema.sql, supabase/manual-migrations/20261203150000_journal_entry_versions.sql, supabase/manual-migrations/20261203150000_journal_entry_versions.test.sql, supabase/manual-migrations/20261203170000_close_journal_write_paths.sql, supabase/manual-migrations/20261203170000_close_journal_write_paths.test.sql, app/journals/page.tsx, lib/journal-save.ts]
related: [README.md, ADR-0012, ADR-0019, ../20-database/tables.md, ../20-database/security-rls.md]
---

# ADR-0018 仕訳の登録から削除までの版を保存する

## 背景

訂正・削除の変更前ログからは、初回登録や明細だけが変わった時点の状態をたどれない。日記帳と元帳の直接編集を維持し、書き込みRPCが操作単位で全明細を保存する。 [書き込み経路の調査](../../handover/denshi-gap-report.md#1-仕訳の書換えと履歴)

## 履歴の構造と操作単位

`journal_entry_versions` の主キーは `(entry_id, version_no)`。会社・期のID、操作種別 `op`、記録時刻 `recorded_at`、ヘッダーと全明細を含む `snapshot` を保存する。明細は `line_number, id` の順に並べる。削除後の参照を維持するため、仕訳・会社・会計期への外部キーは設けない。

新規・CSV本登録・訂正・一括変更は操作後の状態を記録する。削除は連鎖削除の直前を `DELETE` として記録する。仕訳と版は同じトランザクションで確定する。次の表は仕訳1件あたりの新履歴の追加件数を示す。

| 経路 | 段階1 | 段階2の予定 |
| --- | --- | --- |
| 新規・複製 | `CREATE` 1件 | 同左 |
| CSV本登録 | `CSV_IMPORT` 1件。中間表のアップロード・編集は0件 | 同左 |
| 日記帳の行内編集・総勘定元帳・補助元帳 | `UPDATE` 1件。明細の増減を含む | 同左 |
| 一括変更 | 実際に更新した仕訳ごとに `BULK_UPDATE` 1件 | 同左 |
| 単票・一括削除 | 実際に削除した仕訳ごとに `DELETE` 1件 | 同左 |
| 版不一致・検証エラー・トランザクション失敗 | 0件 | 同左 |
| 旧アプリからの直接更新・削除、ヘッダー・明細の直接書き込み、明細用RPCの単独呼び出し | 新履歴0件。旧ログは従来どおり | 通常ロールで拒否、0件 |
| `journal_entry_versions` への直接書き込み | 通常ロールで拒否、0件 | 同左 |
| 移行時点の既存仕訳 | 0件 | 現存する各仕訳に `BASELINE` を次の版として1件 |

## 互換性と入力日時

版順を持つ履歴の正本は `journal_entry_versions`。`journal_entry_logs` は既存トリガーで従来形式の変更前ログを残す。旧ログから過去の版順は推定しない。

`journal_entries.created_at` は `timestamptz` で保持する。`BEFORE INSERT` が `clock_timestamp()` を設定し、`BEFORE UPDATE` が値の変更を拒否する。既存NULLを保持するため列はNULL可とする。フェーズBでは表示に Asia/Tokyo を採用した。処理サイクルを超えた入力の抽出は今後の対応とする。 [ADR-0019](ADR-0019-journal-history-view-and-fixed-id.md)

## ロックと制約

新規・訂正は採番ロック → 仕訳行 → 会計期の `FOR SHARE`。CSV本登録は中間行を先にロックする。一括RPCは会社内の対象仕訳をID順に `FOR UPDATE` で取得する。採番ロックを使わず、対象期の確定状態は既存トリガーで照合する。版番号は親仕訳行をロックした状態で `max(version_no) + 1` とする。訂正のヘッダー更新 → 明細削除 → 明細追加、`updated_at` の版照合、貸借の遅延制約は維持する。 [既存のロック順](../20-database/triggers-constraints.md#ロック取得順序)

## 権限と適用順

1. 段階1は版照合の7引数版を前提とする。新履歴表はRLSを有効にし、アプリロールや `service_role` に表権限を付与しない。`postgres` 所有の `SECURITY DEFINER` の書き込みRPCから内部の記録関数を呼ぶ。既存の仕訳表と旧ログのACL・RLSは維持する。2026-12-03に試用DBへ適用し、日記帳の一括変更と単票・一括削除のRPC経路を画面で確認した。段階1と7引数版の定義を `schema.sql` に反映した。 [適用・検証記録](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)
2. 段階2は2026-12-03に試用DBへ適用した。アプリ切り替え後に、通常ロールの直接書き込みと補助関数5本の実行権限、旧ログのINSERT権限・ポリシーを取り消す。仕訳・明細・履歴2表の `TRUNCATE`・`REFERENCES`・`TRIGGER`・`MAINTAIN` を取り消し、仕訳・明細には読み取り専用のポリシーを置く。権限の取消と同じトランザクションで、期首残高仕訳および既に版がある仕訳も含めて、現存する全仕訳に `BASELINE` を次の版として追加する。完全性の起点は段階2の適用時点（2026-12-03、4,104件に `BASELINE` を追加）で、段階1の版には旧経路による変更が欠け得る。ロールバック後は版を保全し、再適用時に新しい `BASELINE` で起点を更新する。 [段階2の適用手順](../../supabase/manual-migrations/20261203170000_close_journal_write_paths_apply.md)

表の所有者や管理者には定義・データを変更する権限がある。個人の操作者は識別しない。会社IDの照合は対象データの整合性を確かめるもので、利用者ごとの認可は現行の運用範囲に従う。 [段階1の適用手順](../../supabase/manual-migrations/20261203150000_journal_entry_versions_apply.md)
