import type { PostgrestError } from '@supabase/supabase-js'
import { supabase } from './supabase'
import { assertActiveCompany } from './company-guard'
import { DatabaseError, ERROR_CODES, isAppError } from './errors'
import { translateSupabaseError } from './supabase-error-handler'
import { readAllCountedPages } from './report-pagination'
import { startCsvImportMeasure } from './csv-import-performance'

export type CsvImportTarget = {
  companyId: string
  periodId: string
  batchId: string
  confirmedBatchId?: string | null
}

export type CsvImportDuplicate = {
  id: string
  period_id: string
  loaded_at: string
  source_row_count: number
  registered_entry_count: number
  committed_at: string | null
}

export type CsvImportBatch = {
  id: string
  company_id: string
  period_id: string
  loaded_at: string
  committed_at: string | null
  legacy: boolean
  is_reimport: boolean
  reimport_of_batch_id: string | null
  source_row_count: number | null
  staging_row_count: number
  registered_entry_count: number | null
  success_row_count: number | null
  skipped_row_count: number | null
  rejected_row_count: number | null
  result_row_count: number | null
  before_debit: string | null
  before_credit: string | null
  after_debit: string | null
  after_credit: string | null
  debit_difference: string | null
  credit_difference: string | null
}

export type CsvImportResultRow = {
  id: string
  batch_id: string
  source_row: number | null
  staging_id: string | null
  entry_id: string | null
  entry_date: string | null
  debit_amount: string | null
  credit_amount: string | null
  result: 'SUCCESS' | 'SKIPPED' | 'REJECTED'
  reason_code: string | null
}

export function getPendingCsvImportBatchId(
  pending: readonly Pick<CsvImportBatch, 'id'>[],
  selectedId: string | null | undefined,
): string | null {
  // undefined は未登録一覧をまだ取得していない初期状態。null は取得後の未選択。
  if (selectedId === undefined) return pending.length === 1 ? pending[0].id : null
  return pending.some(batch => batch.id === selectedId) ? selectedId : null
}

const SAFE_ROW_DETAIL = /^(元CSVの行番号 [1-9][0-9]*|行番号不明)$/
const UUID = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i
const DATE = /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/
const MONEY = /^-?[0-9]+(?:\.[0-9]{1,2})?$/
const RESULT_AMOUNTS = ['before_debit', 'before_credit', 'after_debit', 'after_credit', 'debit_difference', 'credit_difference'] as const

export function translateCsvImportError(error: Pick<PostgrestError, 'code' | 'message' | 'details'>) {
  if (error.code === '57014') {
    const { code, message } = ERROR_CODES.CSV_IMPORT_TIMEOUT
    return new DatabaseError(code, message)
  }
  // DBエラー内の摘要・入力値・通信詳細を画面やログへ渡さない。
  if (error.code === 'P0001' && /^[A-Z0-9_]+$/.test(error.message)) {
    const detail = SAFE_ROW_DETAIL.test(error.details ?? '') ? error.details : ''
    return translateSupabaseError({ code: error.code, message: error.message, details: detail })
  }
  if (error.code === '42501') return translateSupabaseError({ code: error.code, message: '', details: '' })
  return new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, ERROR_CODES.DB_QUERY_FAILED.message)
}

export function isCsvImportDuplicateError(error: unknown): boolean {
  return isAppError(error) && error.code === ERROR_CODES.CSV_IMPORT_CONFIRM_DUPLICATE.code
}

export async function hashCsvImportFile(bytes: ArrayBuffer): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', bytes)
  return Array.from(new Uint8Array(digest), value => value.toString(16).padStart(2, '0')).join('')
}

export async function readCsvImportDuplicate(companyId: string, source: { hash: string } | { batchId: string }): Promise<CsvImportDuplicate | null> {
  assertActiveCompany(companyId)
  const { data, error } = await supabase.rpc('find_csv_import_duplicate', {
    p_company_id: companyId,
    ...('hash' in source ? { p_hash: source.hash } : { p_batch_id: source.batchId }),
  })
  if (error) throw translateCsvImportError(error)
  assertActiveCompany(companyId)
  return data as CsvImportDuplicate | null
}

function incompleteResult(): DatabaseError {
  const { code, message } = ERROR_CODES.CSV_IMPORT_RESULTS_INCOMPLETE
  return new DatabaseError(code, message)
}

const isCount = (value: unknown): value is number => typeof value === 'number' && Number.isSafeInteger(value) && value >= 0

export function confirmCsvImportResult(data: unknown, target: CsvImportTarget): CsvImportBatch {
  if (!data || typeof data !== 'object') throw incompleteResult()
  const batch = data as CsvImportBatch
  if (batch.id !== target.batchId || batch.company_id !== target.companyId || batch.period_id !== target.periodId ||
    typeof batch.committed_at !== 'string' || !isCount(batch.registered_entry_count) || !isCount(batch.result_row_count) ||
    !isCount(batch.staging_row_count) || batch.rejected_row_count !== 0 || typeof batch.legacy !== 'boolean' ||
    typeof batch.is_reimport !== 'boolean' || RESULT_AMOUNTS.some(key => typeof batch[key] !== 'string' || !MONEY.test(batch[key])) ||
    (!batch.legacy && (!isCount(batch.source_row_count) || !isCount(batch.success_row_count) ||
      !isCount(batch.skipped_row_count) || batch.success_row_count + batch.skipped_row_count !== batch.source_row_count))) {
    throw incompleteResult()
  }
  return batch
}

export async function readCsvImportBatches(companyId: string, signal?: AbortSignal): Promise<CsvImportBatch[]> {
  assertActiveCompany(companyId)
  const batches = await readAllCountedPages<CsvImportBatch>(async (from, to) => {
    const query = supabase.rpc('read_csv_import_batches', { p_company_id: companyId }, { count: 'exact' })
      .order('loaded_at', { ascending: false }).order('id').range(from, to)
    const { data, count, error } = await (signal ? query.abortSignal(signal) : query)
    signal?.throwIfAborted()
    if (error) throw translateCsvImportError(error)
    return { data, count, error: null }
  })
  if (batches.some(batch => batch.company_id !== companyId)) throw incompleteResult()
  assertActiveCompany(companyId)
  return batches
}

export async function readCsvImportBatch(companyId: string, batchId: string, signal?: AbortSignal): Promise<CsvImportBatch | null> {
  assertActiveCompany(companyId)
  const query = supabase.rpc('read_csv_import_batches', { p_company_id: companyId, p_batch_id: batchId })
  const { data, error } = await (signal ? query.abortSignal(signal) : query)
  signal?.throwIfAborted()
  if (error) throw translateCsvImportError(error)
  if (!Array.isArray(data) || data.length > 1) throw incompleteResult()
  const batch = data[0] as CsvImportBatch | undefined
  if (batch && (batch.company_id !== companyId || batch.id !== batchId)) throw incompleteResult()
  assertActiveCompany(companyId)
  return batch ?? null
}

export async function readCsvImportResultRows(batch: CsvImportBatch): Promise<CsvImportResultRow[]> {
  const finishFetch = startCsvImportMeasure('result-rows-fetch')
  try {
    assertActiveCompany(batch.company_id)
    confirmCsvImportResult(batch, { companyId: batch.company_id, periodId: batch.period_id, batchId: batch.id })
    const rows = await readAllCountedPages<CsvImportResultRow>(async (from, to) => {
      const { data, count, error } = await supabase.rpc('read_csv_import_result_rows', {
        p_company_id: batch.company_id, p_batch_id: batch.id,
      }, { count: 'exact' }).order('id').range(from, to)
      if (error) throw translateCsvImportError(error)
      return { data, count, error: null }
    })
    if (rows.length !== batch.result_row_count || rows.some(row => !validResultRow(row, batch.id))) throw incompleteResult()
    assertActiveCompany(batch.company_id)
    // 取得中は一意ID順。照合では元ファイルの行番号順に並べる。
    return rows.sort((a, b) => (a.source_row ?? Infinity) - (b.source_row ?? Infinity) || a.id.localeCompare(b.id))
  } finally {
    finishFetch()
  }
}

function validResultRow(row: CsvImportResultRow, batchId: string): boolean {
  if (row.batch_id !== batchId || !UUID.test(row.id) || (row.staging_id !== null && !UUID.test(row.staging_id)) ||
    (row.source_row !== null && (!isCount(row.source_row) || row.source_row === 0))) return false
  if (row.result === 'SUCCESS') {
    return row.staging_id !== null && row.entry_id !== null && UUID.test(row.entry_id) &&
      row.entry_date !== null && DATE.test(row.entry_date) && row.debit_amount !== null && MONEY.test(row.debit_amount) &&
      row.credit_amount !== null && MONEY.test(row.credit_amount) && row.reason_code === null
  }
  return row.result === 'SKIPPED' && row.entry_id === null && row.entry_date === null &&
    row.debit_amount === null && row.credit_amount === null &&
    ((row.reason_code === 'UNSUPPORTED_FLAG' && row.staging_id === null && row.source_row !== null) ||
      (row.reason_code === 'EXCLUDED_BY_USER' && row.staging_id !== null))
}

export async function adoptLegacyCsvImport(target: CsvImportTarget, stagingIds: string[]): Promise<void> {
  assertActiveCompany(target.companyId)
  const { data, error } = await supabase.rpc('adopt_legacy_csv_import', {
    p_company_id: target.companyId, p_period_id: target.periodId, p_batch_id: target.batchId, p_staging_ids: stagingIds,
  })
  if (error) throw translateCsvImportError(error)
  if (data !== target.batchId) throw incompleteResult()
}

export async function excludeCsvImportEntry(companyId: string, batchId: string, stagingId: string): Promise<void> {
  assertActiveCompany(companyId)
  const { error } = await supabase.rpc('exclude_csv_import_entry', {
    p_company_id: companyId, p_batch_id: batchId, p_staging_id: stagingId,
  })
  if (error) throw translateCsvImportError(error)
}

export async function discardCsvImportBatch(companyId: string, batchId: string): Promise<void> {
  assertActiveCompany(companyId)
  const { error } = await supabase.rpc('discard_csv_import_batch', { p_company_id: companyId, p_batch_id: batchId })
  if (error) throw translateCsvImportError(error)
}
