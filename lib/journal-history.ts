import { supabase } from '@/lib/supabase'
import { assertActiveCompany } from '@/lib/company-guard'
import { DatabaseError, ERROR_CODES, ValidationError } from '@/lib/errors'
import { translateSupabaseError } from '@/lib/supabase-error-handler'
import { buildCsv } from '@/lib/csv-export'
import { formatJournalTimestamp } from '@/lib/journal-metadata'

const HISTORY_OP_LABELS = {
  CREATE: '新規',
  CSV_IMPORT: 'CSV取込',
  UPDATE: '訂正',
  BULK_UPDATE: '一括変更',
  DELETE: '削除',
  BASELINE: '移行時点の状態',
} as const

type HistoryOp = keyof typeof HISTORY_OP_LABELS

export type JournalHistoryFilters = {
  entryId: string
  dateFrom: string
  dateTo: string
  referenceNumber: string
  keyword: string
}

export type JournalHistoryCandidate = {
  entry_id: string
  period_id: string
  version_count: number
  first_recorded_at: string
  last_op: HistoryOp
  date: string
  description: string
  reference_number: number | null
  total_count: number
}

type SnapshotLine = {
  id: string
  line_number: number
  side: 'DEBIT' | 'CREDIT'
  account_id: string
  account_name?: string | null
  account_code?: string | null
  parent_account_id?: string | null
  parent_account_name?: string | null
  parent_account_code?: string | null
  amount: number
  tax_code: string | null
  description: string | null
}

export type JournalHistoryVersion = {
  version_no: number
  op: HistoryOp
  recorded_at: string
  period_id: string
  snapshot: {
    entry: {
      date: string
      description: string
      supplement: string | null
      reference_number: number | null
      created_at: string | null
      entry_origin?: 'MANUAL' | 'CSV_IMPORT' | null
      csv_import_batch_id?: string | null
    }
    lines: SnapshotLine[]
  }
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
export const JOURNAL_HISTORY_PAGE_SIZE = 50

export async function searchJournalEntryHistories(companyId: string, filters: JournalHistoryFilters, offset: number) {
  const entryId = filters.entryId.trim()
  const referenceNumber = filters.referenceNumber.trim()
  if (entryId && !UUID.test(entryId)) {
    const error = ERROR_CODES.INVALID_JOURNAL_HISTORY_ID
    throw new ValidationError(error.code, error.message)
  }
  if (referenceNumber && (!/^\d{1,9}$/.test(referenceNumber) || Number(referenceNumber) < 1)) {
    const error = ERROR_CODES.INVALID_REFERENCE_NUMBER
    throw new ValidationError(error.code, error.message)
  }

  assertActiveCompany(companyId)
  const { data, error } = await supabase.rpc('search_journal_entry_histories', {
    p_company_id: companyId,
    p_entry_id: entryId || null,
    p_date_from: filters.dateFrom || null,
    p_date_to: filters.dateTo || null,
    p_reference_number: referenceNumber ? Number(referenceNumber) : null,
    p_keyword: filters.keyword.trim() || null,
    p_limit: JOURNAL_HISTORY_PAGE_SIZE,
    p_offset: offset,
  })
  assertActiveCompany(companyId)
  if (error) throw translateSupabaseError(error)
  if (!Array.isArray(data)) {
    throw new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '仕訳履歴の検索結果を取得できませんでした')
  }
  return data as JournalHistoryCandidate[]
}

export async function getJournalEntryHistory(companyId: string, entryId: string): Promise<JournalHistoryVersion[]> {
  const versions: JournalHistoryVersion[] = []
  let afterVersion = 0
  for (;;) {
    assertActiveCompany(companyId)
    const { data, error } = await supabase.rpc('get_journal_entry_history', {
      p_company_id: companyId,
      p_entry_id: entryId,
      p_after_version_no: afterVersion,
      p_limit: 200,
    })
    assertActiveCompany(companyId)
    if (error) throw translateSupabaseError(error)
    if (!Array.isArray(data)) {
      throw new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '仕訳の版を取得できませんでした')
    }
    if (data.length === 0) return versions

    // 短いページはAPI側の上限でも発生するので、空のページまで読む。
    for (const version of data as JournalHistoryVersion[]) {
      if (!Number.isSafeInteger(version.version_no) || version.version_no <= afterVersion) {
        throw new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '仕訳の版の順番を確認できませんでした')
      }
      afterVersion = version.version_no
      versions.push(version)
    }
  }
}

export function historyOperationLabel(op: HistoryOp): string {
  return HISTORY_OP_LABELS[op]
}

export function historySideLabel(side: SnapshotLine['side']): string {
  return side === 'DEBIT' ? '借方' : '貸方'
}

export type HistoryNames = {
  accounts: ReadonlyMap<string, string>
  taxCodes: ReadonlyMap<string, string>
}

export function historyTaxLabel(code: string | null, names: HistoryNames): string {
  return code ? names.taxCodes.get(code) ?? code : ''
}

export function historyAccountDisplay(line: SnapshotLine, names: HistoryNames) {
  const { account_name: name, account_code: code, parent_account_id: parentId,
    parent_account_name: parentName, parent_account_code: parentCode } = line
  if (typeof name === 'string' && typeof code === 'string'
    && (parentId === null || (typeof parentId === 'string' && typeof parentName === 'string' && typeof parentCode === 'string'))) {
    return { name: parentId ? `${parentName}/${name}` : name, code, parentCode: parentId ? parentCode ?? '' : '', source: '記録時点の名称' }
  }
  return { name: names.accounts.get(line.account_id) ?? line.account_id, code: '', parentCode: '', source: '当時の名称なし' }
}

export function historyOriginLabel(entry: JournalHistoryVersion['snapshot']['entry']): string {
  if (entry.entry_origin === 'MANUAL') return '手入力'
  if (entry.entry_origin !== 'CSV_IMPORT') return '不明（既存）'
  return entry.csv_import_batch_id && UUID.test(entry.csv_import_batch_id) ? `CSV取込（${entry.csv_import_batch_id}）` : 'CSV取込'
}

export function buildJournalHistoryCsv(entryId: string, versions: readonly JournalHistoryVersion[], names: HistoryNames): string {
  const headers = ['固定ID', '版番号', '操作', '記録日時', '入力日時', '取引日', '伝票番号', '摘要', '補足',
    '期ID', '明細行', '借貸', '科目ID', '科目名', '金額', '税区分', '生成元', '科目コード', '親科目コード', '科目名の出典']
  const rows = versions.flatMap(({ version_no, op, recorded_at, period_id, snapshot: { entry, lines } }) =>
    (lines.length ? lines : [null]).map(line => {
      const account = line ? historyAccountDisplay(line, names) : null
      return [
      entryId, String(version_no), historyOperationLabel(op), formatJournalTimestamp(recorded_at),
      formatJournalTimestamp(entry.created_at), entry.date, String(entry.reference_number ?? ''),
      entry.description, entry.supplement ?? '', period_id,
      ...(line ? [String(line.line_number), historySideLabel(line.side), line.account_id,
        account?.name ?? '', String(line.amount), historyTaxLabel(line.tax_code, names)]
        : ['', '', '', '', '', '']),
      historyOriginLabel(entry),
      account?.code ?? '', account?.parentCode ?? '', account?.source ?? '',
      ]
    }),
  )
  return buildCsv(headers, rows)
}
