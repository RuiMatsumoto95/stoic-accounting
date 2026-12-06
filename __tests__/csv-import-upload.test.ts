import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ParsedStagingRow } from '@/lib/csv-import'
import { commitCsvImportUpload, discardCsvImportUpload, prepareCsvImportUpload, uploadStagingRows } from '@/lib/csv-import-upload'
import { translateCsvImportError } from '@/lib/csv-import-batches'
import { csvStagingTarget as target } from './helpers/csv-import'

const { rpc, assertActiveCompany } = vi.hoisted(() => ({ rpc: vi.fn(), assertActiveCompany: vi.fn() }))
vi.mock('@/lib/supabase', () => ({ supabase: { rpc } }))
vi.mock('@/lib/company-guard', () => ({ assertActiveCompany }))

function row(source_row: number, group_seq?: number): ParsedStagingRow {
  return {
    source_row, entry_group_id: group_seq ? 'group-a' : null, group_seq: group_seq ?? null, group_line_count: group_seq ? 3 : null,
    raw_date: '2099-01-01', raw_debit_amount: 100, raw_credit_amount: 100, raw_description: '架空の摘要',
    raw_debit_account: '現金', raw_debit_sub_account: '', raw_debit_tax_code: '', raw_credit_account: '売上',
    raw_credit_sub_account: '', raw_credit_tax_code: '', predicted_account_id: 'debit', counter_account_id: 'credit',
    debit_sub_account_id: null, debit_tax_code_id: null, credit_sub_account_id: null, credit_tax_code_id: null,
    parse_warnings: [], is_processed: false,
  }
}

const byteLength = (value: unknown) => new TextEncoder().encode(JSON.stringify(value)).byteLength
const success = (data: unknown) => ({ data, error: null, status: 200 })
const failure = (code: string, status: number, message = '') => ({ data: null, error: { code, message, details: '', hint: '' }, status })
const begun = (received_chunks: number[] = []) => success({ id: target.batchId, state: 'UPLOADING', received_chunks })
const appended = (chunk_no: number) => success({ chunk_no, row_count: 1 })
const staged = success(target.batchId)
const planned = () => prepareCsvImportUpload([row(2), row(3)], target, 2, [], { maxRows: 1, maxBytes: 1_000_000 })

beforeEach(() => { rpc.mockReset(); assertActiveCompany.mockReset() })
afterEach(() => vi.useRealTimers())

describe('CSVの分割上限', () => {
  it('収まる複合仕訳を同じチャンクにまとめる', () => {
    const rows = [row(2), row(3, 1), row(5, 2), row(5, 3), row(7)]
    const prepared = prepareCsvImportUpload(rows, target, 4, [], { maxRows: 3, maxBytes: 1_000_000 })
    expect(prepared.chunks.map(chunk => chunk.p_rows.map(item => item.source_row))).toEqual([[2], [3, 5, 5], [7]])
    expect(prepared.begin).toMatchObject({ p_chunk_count: 3, p_row_count: 5, p_source_row_count: 4 })
  })

  it('上限を超えるグループを分け、元行番号、グループID、明細順を保持する', () => {
    const rows = [row(2, 1), row(2, 2), row(5, 3)]
    const prepared = prepareCsvImportUpload(rows, target, 2, [], { maxRows: 2, maxBytes: 1_000_000 })
    expect(prepared.chunks.map(chunk => chunk.p_rows.map(item => item.group_seq))).toEqual([[1, 2], [3]])
    expect(prepared.chunks.flatMap(chunk => chunk.p_rows.map(item => item.entry_group_id))).toEqual(['group-a', 'group-a', 'group-a'])
  })

  it('UTF-8の実本文で判定し、桁が増えたチャンク番号とJSONのエスケープも含める', () => {
    const rows = Array.from({ length: 12 }, () => ({ ...row(2), raw_description: '摘要「\\\n」'.repeat(6) }))
    const one = prepareCsvImportUpload(rows.slice(0, 1), target, 1, []).chunks[0]
    const maxBytes = byteLength(one) + 1
    const prepared = prepareCsvImportUpload(rows, target, 12, [], { maxRows: 12, maxBytes })
    expect(prepared.chunks).toHaveLength(12)
    expect(prepared.chunks.map(byteLength)).toEqual([...Array(10).fill(maxBytes - 1), maxBytes, maxBytes])
    expect(() => prepareCsvImportUpload(rows, target, 12, [], { maxRows: 12, maxBytes: maxBytes - 1 }))
      .toThrow('元CSVの行番号 2')
  })

  it('単独行と開始本文が上限を超えた場合は通信前に拒否する', () => {
    const maxBytes = byteLength(prepareCsvImportUpload([row(2)], target, 1, []).chunks[0])
    expect(() => prepareCsvImportUpload([{ ...row(2), raw_description: '長い摘要'.repeat(1000) }], target, 1, [], { maxRows: 5, maxBytes }))
      .toThrow('元CSVの行番号 2')
    const skipped = Array.from({ length: 1000 }, (_, i) => i + 3)
    expect(() => prepareCsvImportUpload([row(2)], target, skipped.length + 1, skipped, { maxRows: 5, maxBytes }))
      .toThrow('ファイルを分割')
    expect(rpc).not.toHaveBeenCalled()
  })
})

describe('CSVの送信と再試行', () => {
  it('一時的な5xxと時間切れで、500 msと1,000 msを待って同じ追加だけを再送する', async () => {
    vi.useFakeTimers()
    const upload = planned(), progress = vi.fn()
    rpc.mockResolvedValueOnce(begun()).mockResolvedValueOnce(failure('', 502)).mockResolvedValueOnce(failure('57014', 500))
      .mockResolvedValueOnce(appended(0)).mockResolvedValueOnce(appended(1)).mockResolvedValueOnce(staged)
    const sent = uploadStagingRows(upload, null, progress)
    await vi.advanceTimersByTimeAsync(499)
    expect(rpc).toHaveBeenCalledTimes(2)
    await vi.advanceTimersByTimeAsync(1)
    expect(rpc).toHaveBeenCalledTimes(3)
    await vi.advanceTimersByTimeAsync(999)
    expect(rpc).toHaveBeenCalledTimes(3)
    await vi.advanceTimersByTimeAsync(1)
    await sent
    expect(rpc.mock.calls.slice(1, 4)).toEqual(Array(3).fill(['append_csv_import_upload_chunk', upload.chunks[0]]))
    expect(progress.mock.calls).toEqual([[0, 2], [1, 2], [2, 2]])
  })

  it('通信失敗のあとに同じ状態を使い、受信済みだけを省略する', async () => {
    vi.useFakeTimers()
    const upload = planned()
    rpc.mockResolvedValueOnce(begun()).mockResolvedValueOnce(appended(0))
      .mockRejectedValueOnce(new TypeError('fetch')).mockRejectedValueOnce(new TypeError('fetch')).mockRejectedValueOnce(new TypeError('fetch'))
    const failed = expect(uploadStagingRows(upload, null, vi.fn())).rejects.toMatchObject({ code: 'DB_QUERY_FAILED' })
    await vi.runAllTimersAsync()
    await failed
    expect(rpc.mock.calls.slice(2)).toEqual(Array(3).fill(['append_csv_import_upload_chunk', upload.chunks[1]]))
    rpc.mockClear().mockResolvedValueOnce(begun([0])).mockResolvedValueOnce(appended(1)).mockResolvedValueOnce(staged)
    await uploadStagingRows(upload, null, vi.fn())
    expect(rpc.mock.calls.map(([name]) => name)).toEqual(['begin_csv_import_upload', 'append_csv_import_upload_chunk', 'commit_csv_import_upload'])
    expect(rpc.mock.calls[1][1]).toBe(upload.chunks[1])
  })

  it('確定済みの応答では再送せず、重複確認後は確定だけを呼べる', async () => {
    const upload = planned()
    rpc.mockResolvedValueOnce(success({ id: target.batchId, state: 'STAGED', received_chunks: [] }))
    await uploadStagingRows(upload, null, vi.fn())
    expect(rpc).toHaveBeenCalledExactlyOnceWith('begin_csv_import_upload', upload.begin)
    rpc.mockClear().mockResolvedValueOnce(staged)
    await commitCsvImportUpload(upload, 'duplicate-batch')
    expect(rpc).toHaveBeenCalledExactlyOnceWith('commit_csv_import_upload', {
      p_company_id: target.companyId, p_period_id: target.periodId, p_upload_id: target.batchId, p_hash: target.hash,
      p_confirmed_batch_id: 'duplicate-batch',
    })
  })

  it('開始と追加の間に会社が変わったら、次の書き込みを止める', async () => {
    let switched = false
    assertActiveCompany.mockImplementation(() => { if (switched) throw new Error('会社が変わりました') })
    rpc.mockResolvedValueOnce(begun())
    await expect(uploadStagingRows(planned(), null, () => { switched = true })).rejects.toThrow('会社が変わりました')
    expect(rpc).toHaveBeenCalledTimes(1)
    await expect(discardCsvImportUpload(target.companyId, target.batchId)).rejects.toThrow('会社が変わりました')
    expect(assertActiveCompany.mock.calls.every(([id]) => id === target.companyId)).toBe(true)
  })

  it('再送を待つ間に会社が変わったら、待った後の照合で送信を止める', async () => {
    vi.useFakeTimers()
    let switched = false
    assertActiveCompany.mockImplementation(() => { if (switched) throw new Error('会社が変わりました') })
    rpc.mockResolvedValueOnce(begun()).mockResolvedValueOnce(failure('', 503))
    const failed = expect(uploadStagingRows(planned(), null, vi.fn())).rejects.toThrow('会社が変わりました')
    await vi.advanceTimersByTimeAsync(499)
    const checksBeforeRetry = assertActiveCompany.mock.calls.length
    switched = true
    await vi.advanceTimersByTimeAsync(1)
    await failed
    expect(assertActiveCompany).toHaveBeenCalledTimes(checksBeforeRetry + 1)
    expect(assertActiveCompany).toHaveBeenLastCalledWith(target.companyId)
    expect(rpc).toHaveBeenCalledTimes(2)
  })

  it('P0001は時間を待たずに失敗し、再送しない', async () => {
    vi.useFakeTimers()
    rpc.mockResolvedValueOnce(begun()).mockResolvedValueOnce(failure('P0001', 500, 'CSV_IMPORT_UPLOAD_CHUNK_CONFLICT'))
    const failed = expect(uploadStagingRows(planned(), null, vi.fn())).rejects.toMatchObject({ code: 'CSV_IMPORT_UPLOAD_CHUNK_CONFLICT' })
    await vi.advanceTimersByTimeAsync(0)
    expect(vi.getTimerCount()).toBe(0)
    await failed
    expect(rpc).toHaveBeenCalledTimes(2)
  })

  it.each(['CSV_IMPORT_UPLOAD_NOT_FOUND', 'CSV_IMPORT_UPLOAD_CHUNK_CONFLICT', 'CSV_IMPORT_UPLOAD_INCOMPLETE'])('業務コード %s を翻訳してDBの詳細を捨てる', code => {
    const error = translateCsvImportError({ code: 'P0001', message: code, details: '表に出さない架空の摘要' })
    expect(error.code).toBe(code)
    expect(error.message).toMatch(/[ぁ-ん一-龠]/)
    expect(error.message).not.toContain('架空の摘要')
  })
})
