import type { ParsedStagingRow } from './csv-import'
import { translateCsvImportError, type CsvImportTarget } from './csv-import-batches'
import { startCsvImportMeasure } from './csv-import-performance'
import { assertActiveCompany } from './company-guard'
import { DatabaseError, ERROR_CODES, ValidationError } from './errors'
import { readAllCountedPages } from './report-pagination'
import { supabase } from './supabase'

export type CsvStagingTarget = CsvImportTarget & { hash: string }

type CsvUploadRow = Omit<ParsedStagingRow, 'is_processed'>
type ChunkTarget = { p_company_id: string; p_upload_id: string }
type UploadTarget = ChunkTarget & { p_period_id: string; p_hash: string }
type BeginArguments = UploadTarget & {
  p_source_row_count: number
  p_skipped_rows: number[]
  p_row_count: number
  p_chunk_count: number
}
type ChunkArguments = ChunkTarget & { p_chunk_no: number; p_rows: CsvUploadRow[] }
type UploadLimits = { maxRows: number; maxBytes: number }

export type PreparedCsvImportUpload = {
  begin: BeginArguments
  chunks: ChunkArguments[]
}

export type CsvImportUpload = {
  id: string
  period_id: string
  expected_chunk_count: number
  expected_row_count: number
  received_chunk_count: number
  received_row_count: number
  created_at: string
  updated_at: string
}

const UPLOAD_LIMITS: UploadLimits = { maxRows: 500, maxBytes: 1_000_000 }
const encoder = new TextEncoder()

function jsonByteLength(value: object) {
  return encoder.encode(JSON.stringify(value)).byteLength
}

export function splitStagingRowsIntoChunks(
  rows: readonly CsvUploadRow[], target: ChunkTarget, { maxRows, maxBytes }: UploadLimits,
): ChunkArguments[] {
  const groups: { rows: CsvUploadRow[]; byteLengths: number[]; bytes: number }[] = []
  const byGroupId = new Map<string, typeof groups[number]>()
  for (const row of rows) {
    let group = row.entry_group_id ? byGroupId.get(row.entry_group_id) : undefined
    if (!group) {
      group = { rows: [], byteLengths: [], bytes: 0 }
      groups.push(group)
      if (row.entry_group_id) byGroupId.set(row.entry_group_id, group)
    }
    const bytes = jsonByteLength(row)
    group.rows.push(row)
    group.byteLengths.push(bytes)
    group.bytes += bytes + (group.rows.length > 1 ? 1 : 0)
  }

  const chunks: ChunkArguments[] = []
  let chunk: ChunkArguments = { ...target, p_chunk_no: 0, p_rows: [] }
  let chunkBytes = jsonByteLength(chunk)
  const flush = () => {
    chunks.push(chunk)
    chunk = { ...target, p_chunk_no: chunks.length, p_rows: [] }
    chunkBytes = jsonByteLength(chunk)
  }
  const fits = (rowCount: number, bytes: number) =>
    chunk.p_rows.length + rowCount <= maxRows && chunkBytes + bytes + (chunk.p_rows.length > 0 ? 1 : 0) <= maxBytes

  for (const group of groups) {
    if (!fits(group.rows.length, group.bytes) && chunk.p_rows.length > 0) flush()
    if (fits(group.rows.length, group.bytes)) {
      chunkBytes += group.bytes + (chunk.p_rows.length > 0 ? 1 : 0)
      chunk.p_rows.push(...group.rows)
      continue
    }
    // 仕訳全体が収まらない場合も、送信確定までグループIDと明細順を保持する。
    for (const [index, row] of group.rows.entries()) {
      const bytes = group.byteLengths[index]
      if (!fits(1, bytes) && chunk.p_rows.length > 0) flush()
      if (!fits(1, bytes)) {
        throw new ValidationError('CSV_IMPORT_ROW_TOO_LARGE', `元CSVの行番号 ${row.source_row} のデータが大きすぎます。摘要などを短くしてください。`)
      }
      chunkBytes += bytes + (chunk.p_rows.length > 0 ? 1 : 0)
      chunk.p_rows.push(row)
    }
  }
  if (chunk.p_rows.length > 0) chunks.push(chunk)
  return chunks
}

export function prepareCsvImportUpload(
  rows: readonly ParsedStagingRow[], target: CsvStagingTarget, sourceRowCount: number,
  skippedRows: readonly number[], limits: UploadLimits = UPLOAD_LIMITS,
): PreparedCsvImportUpload {
  const chunkTarget = { p_company_id: target.companyId, p_upload_id: target.batchId }
  const payloadRows = rows.map(row => ({
    entry_group_id: row.entry_group_id,
    group_seq: row.group_seq,
    group_line_count: row.group_line_count,
    source_row: row.source_row,
    raw_date: row.raw_date,
    raw_debit_account: row.raw_debit_account,
    raw_debit_sub_account: row.raw_debit_sub_account,
    raw_debit_tax_code: row.raw_debit_tax_code,
    raw_debit_amount: row.raw_debit_amount,
    raw_credit_account: row.raw_credit_account,
    raw_credit_sub_account: row.raw_credit_sub_account,
    raw_credit_tax_code: row.raw_credit_tax_code,
    raw_credit_amount: row.raw_credit_amount,
    raw_description: row.raw_description,
    predicted_account_id: row.predicted_account_id,
    debit_sub_account_id: row.debit_sub_account_id,
    debit_tax_code_id: row.debit_tax_code_id,
    counter_account_id: row.counter_account_id,
    credit_sub_account_id: row.credit_sub_account_id,
    credit_tax_code_id: row.credit_tax_code_id,
    parse_warnings: row.parse_warnings,
  }))
  const chunks = splitStagingRowsIntoChunks(payloadRows, chunkTarget, limits)
  const begin = {
    ...chunkTarget, p_period_id: target.periodId, p_hash: target.hash,
    p_source_row_count: sourceRowCount, p_skipped_rows: [...skippedRows],
    p_row_count: rows.length, p_chunk_count: chunks.length,
  }
  if (jsonByteLength(begin) > limits.maxBytes) {
    throw new ValidationError('CSV_IMPORT_HEADER_TOO_LARGE', '取込の開始に必要なデータが大きすぎます。CSVファイルを分割してください。')
  }
  return { begin, chunks }
}

function unconfirmedUpload() {
  return new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, 'CSVの送信結果を確認できませんでした。送信を再試行してください。')
}

async function sendUploadRequest(
  rpc: string, stage: string, args: ChunkTarget, maxRetries = 0,
): Promise<unknown> {
  for (let attempt = 0; ; attempt++) {
    if (attempt > 0) await new Promise<void>(resolve => setTimeout(resolve, 500 * attempt))
    assertActiveCompany(args.p_company_id)
    const finish = startCsvImportMeasure(stage, () => jsonByteLength(args))
    let response
    try {
      response = await supabase.rpc(rpc, args)
    } catch {
      if (attempt < maxRetries) continue
      throw unconfirmedUpload()
    } finally {
      finish()
    }
    assertActiveCompany(args.p_company_id)
    const { data, error, status } = response
    if (!error) return data
    if (attempt < maxRetries && error.code !== 'P0001' && (status === 0 || status >= 500 || error.code === '57014')) continue
    throw translateCsvImportError(error)
  }
}

export async function commitCsvImportUpload({ begin }: PreparedCsvImportUpload, confirmedBatchId: string | null) {
  const args = {
    p_company_id: begin.p_company_id, p_period_id: begin.p_period_id, p_upload_id: begin.p_upload_id,
    p_hash: begin.p_hash, p_confirmed_batch_id: confirmedBatchId,
  }
  const data = await sendUploadRequest('commit_csv_import_upload', 'staging-commit', args)
  if (data !== begin.p_upload_id) throw unconfirmedUpload()
}

export async function uploadStagingRows(
  upload: PreparedCsvImportUpload, confirmedBatchId: string | null, onProgress: (received: number, total: number) => void,
) {
  const { begin, chunks } = upload
  const data = await sendUploadRequest('begin_csv_import_upload', 'staging-begin', begin) as {
    id?: string; state?: string; received_chunks?: number[]
  } | null
  if (data?.id !== begin.p_upload_id) throw unconfirmedUpload()
  if (data.state === 'STAGED') return
  if (data.state !== 'UPLOADING' || !Array.isArray(data.received_chunks) ||
      data.received_chunks.some(chunk => !Number.isInteger(chunk) || chunk < 0 || chunk >= chunks.length)) throw unconfirmedUpload()

  const received = new Set(data.received_chunks)
  onProgress(received.size, chunks.length)
  for (const chunk of chunks) {
    if (received.has(chunk.p_chunk_no)) continue
    const result = await sendUploadRequest('append_csv_import_upload_chunk', 'staging-chunk', chunk, 2) as {
      chunk_no?: number; row_count?: number
    } | null
    if (result?.chunk_no !== chunk.p_chunk_no || result.row_count !== chunk.p_rows.length) throw unconfirmedUpload()
    received.add(chunk.p_chunk_no)
    onProgress(received.size, chunks.length)
  }
  await commitCsvImportUpload(upload, confirmedBatchId)
}

export async function discardCsvImportUpload(companyId: string, uploadId: string): Promise<void> {
  const args = { p_company_id: companyId, p_upload_id: uploadId }
  assertActiveCompany(companyId)
  const { error } = await supabase.rpc('discard_csv_import_upload', args)
  assertActiveCompany(companyId)
  if (error) throw translateCsvImportError(error)
}

export async function readCsvImportUploads(companyId: string): Promise<CsvImportUpload[]> {
  assertActiveCompany(companyId)
  const uploads = await readAllCountedPages<CsvImportUpload>(async (from, to) => {
    const { data, count, error } = await supabase.rpc('read_csv_import_uploads', { p_company_id: companyId }, { count: 'exact' })
      .order('updated_at', { ascending: false }).order('id').range(from, to)
    if (error) throw translateCsvImportError(error)
    return { data, count, error: null }
  })
  assertActiveCompany(companyId)
  return uploads
}
