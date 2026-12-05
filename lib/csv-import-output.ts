import { buildCsv } from './csv-export'
import type { CsvImportBatch, CsvImportResultRow } from './csv-import-batches'
import { formatJournalTimestamp } from './journal-metadata'

export const CSV_IMPORT_REJECTION_NOTE = '本登録時の行単位の拒否はありません。失敗時は全件を取り消します。読込時の拒否は読込画面にのみ表示します。'

export function csvImportResultCounts(batch: CsvImportBatch): [string, string][] {
  return [
    ['元CSVのデータ行数', String(batch.source_row_count ?? '不明')],
    ['中間行数', String(batch.staging_row_count)],
    ['登録仕訳件数', String(batch.registered_entry_count ?? '不明')],
    ['成功行数', String(batch.success_row_count ?? '不明')],
    ['スキップ行数', String(batch.skipped_row_count ?? '不明')],
    ['拒否行数', String(batch.rejected_row_count ?? '不明')],
  ]
}

export function csvImportResultAmounts(batch: CsvImportBatch): [string, string, string][] {
  return [
    ['本登録直前', batch.before_debit ?? '', batch.before_credit ?? ''],
    ['本登録後', batch.after_debit ?? '', batch.after_credit ?? ''],
    ['差（本登録後 − 直前）', batch.debit_difference ?? '', batch.credit_difference ?? ''],
  ]
}

export function csvImportOutcome(row: CsvImportResultRow): [label: string, reason: string] {
  if (row.result === 'SUCCESS') return ['成功', '']
  if (row.result === 'REJECTED') return ['拒否', '取込時に拒否']
  const reason = row.reason_code === 'UNSUPPORTED_FLAG' ? '未対応の識別フラグ' : row.reason_code === 'EXCLUDED_BY_USER' ? '利用者が除外' : '理由不明'
  return ['スキップ', reason]
}

function spreadsheetLabel(value: string): string {
  return /^[\s\uFEFF]*[=+\-@]/.test(value) || /^[\t\r\n]/.test(value) ? `'${value}` : value
}

export function buildCsvImportReconciliation(batch: CsvImportBatch, rows: CsvImportResultRow[], context: {
  companyName: string; periodName: string; now?: Date
}): string {
  const details = rows.map(row => [
    String(row.source_row ?? ''), row.staging_id ?? '', batch.id, row.entry_id ?? '', row.entry_date ?? '',
    row.debit_amount ?? '', row.credit_amount ?? '', ...csvImportOutcome(row),
  ])
  return buildCsv(['出力日時', formatJournalTimestamp((context.now ?? new Date()).toISOString())], [
    ['会社', spreadsheetLabel(context.companyName)], ['会計期', spreadsheetLabel(context.periodName)],
    ['取込バッチID', batch.id], ['再取込', batch.is_reimport ? 'はい' : 'いいえ'],
    ...csvImportResultCounts(batch), ['拒否件数の説明', CSV_IMPORT_REJECTION_NOTE],
    ['貸借合計', '借方', '貸方'], ...csvImportResultAmounts(batch),
    ['元CSV行番号', '中間行ID', '取込バッチID', '仕訳ID（固定ID）', '日付', '借方金額', '貸方金額', '結果', '理由'],
    ...details,
  ])
}
