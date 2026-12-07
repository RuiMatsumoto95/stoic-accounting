import Papa from 'papaparse'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { PostgrestError } from '@supabase/supabase-js'

const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }))
vi.mock('@/lib/supabase', () => ({ supabase: { rpc } }))
vi.mock('@/lib/company-scope', () => ({ getCompanyIdByPeriod: async () => 'fixture-company' }))

import { getPendingCsvImportBatchId, hashCsvImportFile, readCsvImportDuplicate, readCsvImportResultRows, translateCsvImportError, type CsvImportResultRow } from '@/lib/csv-import-batches'
import { buildCsvImportReconciliation, CSV_IMPORT_REJECTION_NOTE } from '@/lib/csv-import-output'
import { registerCsvImportWithRecovery } from '@/lib/journal-save'
import { ERROR_CODES } from '@/lib/errors'
import { csvBatch, csvTarget } from './helpers/csv-import'

const uuid = (n: number) => `2e690000-0000-4000-8000-${String(n).padStart(12, '0')}`
const row = (n: number): CsvImportResultRow => ({
  id: uuid(n), batch_id: csvTarget.batchId, source_row: n + 1, staging_id: uuid(10000 + n), entry_id: uuid(20000 + n),
  entry_date: '2026-07-01', debit_amount: '120.00', credit_amount: '120.00', result: 'SUCCESS', reason_code: null,
})

beforeEach(() => rpc.mockReset())

describe('未登録バッチの選択', () => {
  const first = { id: 'first' }, second = { id: 'second' }

  it('初回取得のときだけ、未登録バッチが1つなら自動選択する', () => {
    expect(getPendingCsvImportBatchId([first], undefined)).toBe(first.id)
    expect(getPendingCsvImportBatchId([first, second], undefined)).toBeNull()
    expect(getPendingCsvImportBatchId([], undefined)).toBeNull()
    expect(getPendingCsvImportBatchId([first], null)).toBeNull()
  })

  it('選択されたバッチは一覧にある間だけ選択を保つ', () => {
    expect(getPendingCsvImportBatchId([first, second], second.id)).toBe(second.id)
    const selection = getPendingCsvImportBatchId([first], second.id)
    expect(selection).toBeNull()
    expect(getPendingCsvImportBatchId([first, second], selection)).toBeNull()
  })
})

describe('CSVのハッシュ・再取込確認', () => {
  it('同じバイト列は同じSHA-256、1バイト違えば別値になる', async () => {
    const bytes = new TextEncoder().encode('abc').buffer
    const expected = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
    await expect(hashCsvImportFile(bytes)).resolves.toBe(expected)
    await expect(hashCsvImportFile(bytes.slice(0))).resolves.toBe(expected)
    await expect(hashCsvImportFile(Uint8Array.of(97, 98, 100).buffer)).resolves.not.toBe(expected)
  })

  it('ハッシュまたはバッチIDで、指定会社の再取込候補を照会する', async () => {
    const prior = { id: uuid(9), period_id: 'different-period', loaded_at: '2026-12-04T01:00:00Z', source_row_count: 100, registered_entry_count: 80, committed_at: '2026-12-04T01:01:00Z' }
    rpc.mockResolvedValueOnce({ data: prior, error: null }).mockResolvedValueOnce({ data: prior, error: null })
    await expect(readCsvImportDuplicate(csvTarget.companyId, { hash: 'a'.repeat(64) })).resolves.toEqual(prior)
    await expect(readCsvImportDuplicate(csvTarget.companyId, { batchId: csvTarget.batchId })).resolves.toEqual(prior)
    expect(rpc.mock.calls).toEqual([
      ['find_csv_import_duplicate', { p_company_id: csvTarget.companyId, p_hash: 'a'.repeat(64) }],
      ['find_csv_import_duplicate', { p_company_id: csvTarget.companyId, p_batch_id: csvTarget.batchId }],
    ])
  })

  it('DBの重複警告を確定失敗に変えず、確認したバッチIDを渡す', async () => {
    const priorId = uuid(9)
    const duplicateError = new PostgrestError({ code: 'P0001', message: 'CSV_IMPORT_CONFIRM_DUPLICATE', details: '', hint: '' })
    const completed = csvBatch({ is_reimport: true, reimport_of_batch_id: priorId })
    rpc.mockResolvedValueOnce({ data: null, error: duplicateError }).mockResolvedValueOnce({ data: completed, error: null })
    await expect(registerCsvImportWithRecovery(csvTarget, [uuid(1)])).rejects.toMatchObject({ code: 'CSV_IMPORT_CONFIRM_DUPLICATE' })
    expect(rpc).toHaveBeenCalledOnce()
    await expect(registerCsvImportWithRecovery({ ...csvTarget, confirmedBatchId: priorId }, [uuid(1)])).resolves.toEqual(completed)
    expect(rpc).toHaveBeenLastCalledWith('import_staging_entries', expect.objectContaining({ p_batch_id: csvTarget.batchId, p_confirmed_batch_id: priorId }))
  })
})

describe('本登録後の結果再取得', () => {
  const timeout = new PostgrestError({ code: '57014', message: 'private message', details: 'private details', hint: 'private hint' })

  it('57014をCSV専用の分割案内に変換し、DB由来の詳細を出さない', () => {
    const translated = translateCsvImportError(timeout)
    expect(translated).toMatchObject(ERROR_CODES.CSV_IMPORT_TIMEOUT)
    expect(translated.details).toBeUndefined()
  })

  it('本登録の時間切れでも確定結果があれば返し、本登録を再送しない', async () => {
    const batch = csvBatch()
    rpc.mockResolvedValueOnce({ data: null, error: timeout }).mockResolvedValueOnce({ data: [batch], error: null })
    await expect(registerCsvImportWithRecovery(csvTarget, [uuid(1)])).resolves.toEqual(batch)
    expect(rpc.mock.calls.map(([name]) => name)).toEqual(['import_staging_entries', 'read_csv_import_batches'])
  })

  it('時間切れ後の未確定には分割を案内し、照会失敗には結果の再取得を案内する', async () => {
    rpc.mockResolvedValueOnce({ data: null, error: timeout })
      .mockResolvedValueOnce({ data: [csvBatch({ committed_at: null })], error: null })
      .mockResolvedValueOnce({ data: null, error: timeout }).mockRejectedValueOnce(new TypeError('Failed to fetch'))
    await expect(registerCsvImportWithRecovery(csvTarget, [uuid(1)])).rejects.toMatchObject(ERROR_CODES.CSV_IMPORT_TIMEOUT)
    await expect(registerCsvImportWithRecovery(csvTarget, [uuid(1)])).rejects.toMatchObject(ERROR_CODES.CSV_IMPORT_TIMEOUT_RESULT_UNKNOWN)
    expect(rpc.mock.calls.map(([name]) => name)).toEqual([
      'import_staging_entries', 'read_csv_import_batches', 'import_staging_entries', 'read_csv_import_batches',
    ])
  })

  it('時間切れ後に対象バッチが見つからなければ未確定と判定しない', async () => {
    rpc.mockResolvedValueOnce({ data: null, error: timeout }).mockResolvedValueOnce({ data: [], error: null })
    await expect(registerCsvImportWithRecovery(csvTarget, [uuid(1)])).rejects.toMatchObject(ERROR_CODES.CSV_IMPORT_TIMEOUT_RESULT_UNKNOWN)
  })

  it('応答切断後に同じ会社とバッチIDの確定結果を取得する', async () => {
    const batch = csvBatch()
    rpc.mockRejectedValueOnce(new TypeError('Failed to fetch')).mockResolvedValueOnce({ data: [batch], error: null })
    await expect(registerCsvImportWithRecovery(csvTarget, [uuid(1)])).resolves.toEqual(batch)
    expect(rpc).toHaveBeenLastCalledWith('read_csv_import_batches', { p_company_id: csvTarget.companyId, p_batch_id: csvTarget.batchId })
  })

  it('結果未確定と再照会失敗はいずれも成否未確認として扱う', async () => {
    rpc.mockRejectedValueOnce(new TypeError('Failed to fetch')).mockResolvedValueOnce({ data: [csvBatch({ committed_at: null })], error: null })
    await expect(registerCsvImportWithRecovery(csvTarget, [uuid(1)])).resolves.toBeNull()
    rpc.mockResolvedValueOnce({ data: null, error: { code: '', message: 'network' } }).mockRejectedValueOnce(new TypeError('Failed to fetch'))
    await expect(registerCsvImportWithRecovery(csvTarget, [uuid(1)])).resolves.toBeNull()
  })
})

describe('照合結果の取得とCSV', () => {
  const rows = Array.from({ length: 1001 }, (_, i) => row(i + 1))
  const batch = csvBatch({ result_row_count: rows.length })

  function queryWithCap(fault?: 'page error' | 'duplicate' | 'changed count' | 'truncated' | 'other batch') {
    const order = vi.fn()
    const range = vi.fn(async (from: number, to: number) => {
      const data = rows.slice(from, Math.min(to + 1, from + 500, fault === 'truncated' ? 1000 : rows.length))
      if (fault === 'page error' && from === 500) return { data: null, count: null, error: { code: '', message: '生データ' } }
      if (fault === 'duplicate' && from === 500) data[0] = rows[0]
      if (fault === 'other batch' && from === 500) data[0] = { ...data[0], batch_id: uuid(999) }
      const count = fault === 'truncated' || (fault === 'changed count' && from === 500) ? 1000 : rows.length
      return { data, count, error: null }
    })
    rpc.mockReturnValue({ order: order.mockReturnValue({ range }) })
    return { order, range }
  }

  it('500行上限をまたぎ、負数変換後の金額と1,001件の明細を出力できる', async () => {
    const { order, range } = queryWithCap()
    const loaded = await readCsvImportResultRows(batch)
    expect(loaded).toEqual(rows)
    expect(range.mock.calls.map(([from]) => from)).toEqual([0, 500, 1000])
    expect(order.mock.calls).toEqual([['id'], ['id'], ['id']])
    expect(rpc).toHaveBeenLastCalledWith('read_csv_import_result_rows', { p_company_id: batch.company_id, p_batch_id: batch.id }, { count: 'exact' })
    const csv = buildCsvImportReconciliation(batch, loaded, { companyName: '試用会社', periodName: '2026年' })
    const data = Papa.parse<string[]>(csv).data
    expect(data.filter(record => record[7] === '成功')).toHaveLength(1001)
    expect(data.at(-1)?.slice(0, 7)).toEqual(['1002', uuid(11001), csvTarget.batchId, uuid(21001), '2026-07-01', '120.00', '120.00'])
  })

  it.each(['page error', 'duplicate', 'changed count', 'truncated', 'other batch'] as const)('途中取得の異常 %s は結果を返さない', async fault => {
    queryWithCap(fault)
    await expect(readCsvImportResultRows(batch)).rejects.toThrow()
  })

  it('件数・前後の貸借と固定IDを含め、摘要や未知の理由コードは出力しない', () => {
    const skipped: CsvImportResultRow = { ...row(2), staging_id: null, entry_id: null, entry_date: null, debit_amount: null, credit_amount: null, result: 'SKIPPED', reason_code: 'UNSUPPORTED_FLAG' }
    const raw = '非公開の摘要・生データ'
    const primary = { ...row(1), description: raw, fileName: raw, fileHash: raw }
    const finished = csvBatch({ is_reimport: true, source_row_count: 2, skipped_row_count: 1, result_row_count: 2 })
    const csv = buildCsvImportReconciliation({ ...finished, raw_description: raw } as typeof finished, [primary, skipped], {
      companyName: '=試用会社', periodName: '2026年', now: new Date('2026-12-05T01:02:03Z'),
    })
    const data = Papa.parse<string[]>(csv).data
    expect(data.slice(0, 5)).toEqual([
      ['出力日時', '2026/12/05 10:02:03'], ['会社', "'=試用会社"], ['会計期', '2026年'], ['取込バッチID', csvTarget.batchId], ['再取込', 'はい'],
    ])
    expect(data).toEqual(expect.arrayContaining([
      ['元CSVのデータ行数', '2'], ['中間行数', '1'], ['登録仕訳件数', '1'], ['成功行数', '1'], ['スキップ行数', '1'],
      ['拒否行数', '0'], ['拒否件数の説明', CSV_IMPORT_REJECTION_NOTE], ['本登録直前', '100.00', '100.00'], ['本登録後', '100.00', '100.00'],
      ['2', uuid(10001), csvTarget.batchId, uuid(20001), '2026-07-01', '120.00', '120.00', '成功', ''],
      ['3', '', csvTarget.batchId, '', '', '', '', 'スキップ', '未対応の識別フラグ'],
    ]))
    expect(csv).not.toContain(raw)
    expect(csv).not.toContain('摘要')
    const error = translateCsvImportError(new PostgrestError({ code: 'P0001', message: 'INVALID_DATE', details: raw, hint: raw }))
    expect(error).toMatchObject({ code: 'INVALID_DATE', message: '日付が不正です' })
    expect(error.details).not.toContain(raw)
  })
})
