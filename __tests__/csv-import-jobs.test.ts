import { beforeEach, describe, expect, it, vi } from 'vitest'
import {
  canCancelCsvImportJob, cancelCsvImportJob, canSwitchTimedOutCsvImport, chooseCsvImportRoute,
  clearCsvImportJobRequest, csvImportJobStatus, editCsvImportStagingRow, enqueueCsvImportJob,
  isActiveCsvImportJob, loadCsvImportJobRequest, readCsvImportBackgroundEnabled, readCsvImportJobs,
  readCsvImportPreference, readCsvImportReview, readCsvImportStagingRevision, saveCsvImportJobRequest,
  saveCsvImportPreference, submitCsvImportJob, watchCsvImportJobs, type CsvImportJob, type CsvImportJobRequest,
} from '@/lib/csv-import-jobs'
import { ERROR_CODES } from '@/lib/errors'
import { registerActiveCompany } from '@/lib/company-guard'
import { translateSupabaseError } from '@/lib/supabase-error-handler'

const { rpc, fetchStagingRows } = vi.hoisted(() => ({ rpc: vi.fn(), fetchStagingRows: vi.fn() }))
vi.mock('@/lib/supabase', () => ({ supabase: { rpc } }))
vi.mock('@/lib/csv-import', () => ({ fetchStagingRows }))

const input: CsvImportJobRequest = {
  companyId: 'company', batchId: 'batch', periodId: 'period', requestId: 'request',
  confirmedBatchId: 'duplicate', stagingIds: ['second', 'first'], revision: 3,
}
const job: CsvImportJob = {
  company_id: input.companyId, batch_id: input.batchId, period_id: input.periodId,
  request_id: input.requestId, id: 'job', status: 'QUEUED', error_code: null, error_source_row: null,
}
const enqueueArgs = {
  p_company_id: 'company', p_batch_id: 'batch', p_period_id: 'period', p_request_id: 'request',
  p_staging_ids: ['second', 'first'], p_confirmed_batch_id: 'duplicate', p_staging_revision: 3,
}
const lookupArgs = { p_company_id: 'company', p_batch_id: 'batch', p_request_id: 'request' }
const ok = (data: unknown) => ({ data, error: null })
const fail = (code: string, message = '') => ({ data: null, error: { code, message, details: '' } })

function memoryStorage() {
  const map = new Map<string, string>()
  return {
    getItem: (key: string) => map.get(key) ?? null,
    setItem: (key: string, value: string) => { map.set(key, value) },
    removeItem: (key: string) => { map.delete(key) },
    clear: () => map.clear(),
    key: (index: number) => [...map.keys()][index] ?? null,
    get length() { return map.size },
  }
}

beforeEach(() => {
  rpc.mockReset()
  fetchStagingRows.mockReset()
})

describe('CSV import job RPCs', () => {
  it('passes names, order, confirmed duplicate and exact revision', async () => {
    rpc.mockResolvedValueOnce(ok(job)).mockResolvedValueOnce(ok([job])).mockResolvedValueOnce(ok(job))
      .mockResolvedValueOnce(ok(true)).mockResolvedValueOnce(ok(3)).mockResolvedValueOnce(ok(4))
    await expect(enqueueCsvImportJob(input)).resolves.toEqual(job)
    await expect(readCsvImportJobs(input)).resolves.toEqual([job])
    await expect(cancelCsvImportJob('company', 'job')).resolves.toEqual(job)
    await expect(readCsvImportBackgroundEnabled()).resolves.toBe(true)
    await expect(readCsvImportStagingRevision('company', 'batch')).resolves.toBe(3)
    await expect(editCsvImportStagingRow('company', 'batch', 'row', { raw_credit_amount: '20.25' })).resolves.toBe(4)
    expect(rpc.mock.calls).toEqual([
      ['enqueue_csv_import_job', enqueueArgs], ['read_csv_import_jobs', lookupArgs],
      ['cancel_csv_import_job', { p_company_id: 'company', p_job_id: 'job' }], ['read_csv_import_background_enabled'],
      ['read_csv_import_staging_revision', { p_company_id: 'company', p_batch_id: 'batch' }],
      ['edit_csv_import_staging_row', {
        p_company_id: 'company', p_batch_id: 'batch', p_staging_id: 'row', p_changes: { raw_credit_amount: '20.25' },
      }],
    ])
  })

  it.each([
    'CSV_IMPORT_IN_PROGRESS', 'CSV_IMPORT_OPERATION_BUSY', 'CSV_IMPORT_STAGING_CHANGED', 'CSV_IMPORT_REQUEST_CONFLICT',
    'CSV_IMPORT_WORKER_TIMEOUT', 'CSV_IMPORT_WORKER_QUERY_CANCELLED', 'CSV_IMPORT_WORKER_ABORTED',
    'CSV_IMPORT_BACKGROUND_DISABLED', 'CSV_IMPORT_ISOLATION_REQUIRED',
  ] as const)('translates %s without exposing DB details', async code => {
    expect(translateSupabaseError({ ...fail('P0001', code).error, details: '処理の内部情報' }))
      .toMatchObject(ERROR_CODES[code])
    rpc.mockResolvedValueOnce(fail('P0001', code))
    await expect(enqueueCsvImportJob(input)).rejects.toMatchObject(ERROR_CODES[code])
  })

  it('checks the revision around the complete row read and rejects changed data', async () => {
    fetchStagingRows.mockResolvedValueOnce([{ id: 'row' }]).mockResolvedValueOnce([{ id: 'row' }])
    rpc.mockResolvedValueOnce(ok(3)).mockResolvedValueOnce(ok(3)).mockResolvedValueOnce(ok(3)).mockResolvedValueOnce(ok(4))
    await expect(readCsvImportReview(input.companyId, input.batchId)).resolves.toEqual({ rows: [{ id: 'row' }], revision: 3 })
    await expect(readCsvImportReview(input.companyId, input.batchId)).rejects.toMatchObject(ERROR_CODES.CSV_IMPORT_STAGING_CHANGED)
    expect(fetchStagingRows).toHaveBeenCalledWith('company', 'batch', undefined)
    expect(rpc.mock.invocationCallOrder[0]).toBeLessThan(fetchStagingRows.mock.invocationCallOrder[0])
    expect(rpc.mock.invocationCallOrder[1]).toBeGreaterThan(fetchStagingRows.mock.invocationCallOrder[0])
  })

  it('looks up an unknown response, then looks up before resending the identical request', async () => {
    rpc.mockResolvedValueOnce(ok(3)).mockResolvedValueOnce(fail('')).mockResolvedValueOnce(ok([]))
      .mockResolvedValueOnce(ok([])).mockResolvedValueOnce(ok(job))
    await expect(submitCsvImportJob(input, false)).resolves.toBeNull()
    await expect(submitCsvImportJob(input, true)).resolves.toEqual(job)
    expect(rpc.mock.calls.slice(1)).toEqual([
      ['enqueue_csv_import_job', enqueueArgs], ['read_csv_import_jobs', lookupArgs],
      ['read_csv_import_jobs', lookupArgs], ['enqueue_csv_import_job', enqueueArgs],
    ])
  })

  it('uses an existing receipt, and never sends when the prior result could not be read', async () => {
    rpc.mockResolvedValueOnce(ok([job])).mockResolvedValueOnce(fail('42501'))
    await expect(submitCsvImportJob(input, true)).resolves.toEqual(job)
    await expect(submitCsvImportJob(input, true)).rejects.toMatchObject({ code: 'DB_QUERY_FAILED' })
    expect(rpc.mock.calls).toEqual([['read_csv_import_jobs', lookupArgs], ['read_csv_import_jobs', lookupArgs]])
  })

  it('rejects a changed revision before sending', async () => {
    rpc.mockResolvedValueOnce(ok(4))
    await expect(submitCsvImportJob(input, false)).rejects.toMatchObject(ERROR_CODES.CSV_IMPORT_STAGING_CHANGED)
    expect(rpc).toHaveBeenCalledTimes(1)
  })

  it('aborts the old company lookup and ignores its delayed response', async () => {
    let complete!: (value: ReturnType<typeof ok>) => void
    const oldResponse = new Promise<ReturnType<typeof ok>>(resolve => { complete = resolve })
    const oldAbort = vi.fn(() => oldResponse)
    const onOldJobs = vi.fn()
    const onOldError = vi.fn()
    const onNewJobs = vi.fn()
    rpc.mockReturnValueOnce({ abortSignal: oldAbort }).mockReturnValueOnce({ abortSignal: () => Promise.resolve(ok([])) })
    const stopOld = watchCsvImportJobs({ companyId: 'company' }, onOldJobs, onOldError)
    stopOld()
    const stopNew = watchCsvImportJobs({ companyId: 'new company' }, onNewJobs, vi.fn())
    complete(ok([job]))
    await vi.waitFor(() => expect(onNewJobs).toHaveBeenCalledWith([]))
    stopNew()
    expect(oldAbort.mock.calls[0]).toEqual([expect.objectContaining({ aborted: true })])
    expect(onOldJobs).not.toHaveBeenCalled()
    expect(onOldError).not.toHaveBeenCalled()
  })

  it('非表示で開始すると取得せず、表示に戻るたびにすぐ取得して3秒間隔で再開する', async () => {
    const page = Object.assign(new EventTarget(), { hidden: true, cookie: 'sa_company_id=company' })
    vi.stubGlobal('document', page)
    vi.useFakeTimers()
    registerActiveCompany('company')
    rpc.mockReturnValue({ abortSignal: () => Promise.resolve(ok([job])) })
    const receive = vi.fn()
    const error = vi.fn()
    const stop = watchCsvImportJobs({ companyId: 'company' }, receive, error)
    const setHidden = (hidden: boolean) => { page.hidden = hidden; page.dispatchEvent(new Event('visibilitychange')) }
    try {
      await vi.advanceTimersByTimeAsync(9_000)
      expect(rpc).not.toHaveBeenCalled()
      setHidden(false)
      expect(rpc).toHaveBeenCalledTimes(1)
      await vi.advanceTimersByTimeAsync(2_999)
      expect(receive).toHaveBeenCalledExactlyOnceWith([job])
      expect(rpc).toHaveBeenCalledTimes(1)

      setHidden(true)
      await vi.advanceTimersByTimeAsync(9_000)
      expect(rpc).toHaveBeenCalledTimes(1)
      setHidden(false)
      expect(rpc).toHaveBeenCalledTimes(2)
      await vi.advanceTimersByTimeAsync(3_000)
      expect(rpc).toHaveBeenCalledTimes(3)
      expect(receive).toHaveBeenCalledTimes(3)
      expect(error).not.toHaveBeenCalled()

      stop()
      setHidden(true)
      setHidden(false)
      await vi.advanceTimersByTimeAsync(9_000)
      expect(rpc).toHaveBeenCalledTimes(3)
    } finally {
      stop()
      registerActiveCompany(null)
      vi.useRealTimers()
      vi.unstubAllGlobals()
    }
  })

  it('非表示になったとき進行中の取得を中断し、遅い応答は復帰後にも反映しない', async () => {
    const page = Object.assign(new EventTarget(), { hidden: false, cookie: 'sa_company_id=company' })
    vi.stubGlobal('document', page)
    vi.useFakeTimers()
    registerActiveCompany('company')
    let complete!: (value: ReturnType<typeof ok>) => void
    const pending = new Promise<ReturnType<typeof ok>>(resolve => { complete = resolve })
    const oldRequest = vi.fn((_signal: AbortSignal) => pending)
    rpc.mockReturnValueOnce({ abortSignal: oldRequest })
      .mockReturnValue({ abortSignal: () => Promise.resolve(ok([{ ...job, status: 'RUNNING' }])) })
    const receive = vi.fn()
    const error = vi.fn()
    const stop = watchCsvImportJobs({ companyId: 'company' }, receive, error)
    try {
      page.hidden = true
      page.dispatchEvent(new Event('visibilitychange'))
      expect(oldRequest.mock.calls[0][0].aborted).toBe(true)
      page.hidden = false
      page.dispatchEvent(new Event('visibilitychange'))
      complete(ok([job]))
      await vi.advanceTimersByTimeAsync(0)
      expect(receive).toHaveBeenCalledExactlyOnceWith([{ ...job, status: 'RUNNING' }])
      expect(error).not.toHaveBeenCalled()
      await vi.advanceTimersByTimeAsync(3_000)
      expect(rpc).toHaveBeenCalledTimes(3)
    } finally {
      stop()
      registerActiveCompany(null)
      vi.useRealTimers()
      vi.unstubAllGlobals()
    }
  })
})

describe('CSV import job presentation', () => {
  it('uses sync by default and persists the choice independently of feature enablement', async () => {
    const storage = memoryStorage()
    expect(chooseCsvImportRoute(true, readCsvImportPreference(storage))).toBe('sync')
    saveCsvImportPreference(storage, true)
    rpc.mockResolvedValueOnce(ok(false)).mockResolvedValueOnce(fail('')).mockResolvedValueOnce(ok(true))
    for (const expected of ['sync', 'sync', 'background']) {
      const enabled = await readCsvImportBackgroundEnabled().catch(() => false)
      expect(chooseCsvImportRoute(enabled, readCsvImportPreference(storage))).toBe(expected)
    }
  })

  it('keeps a pending request by company and batch through a reload', () => {
    const storage = memoryStorage()
    saveCsvImportJobRequest(storage, input)
    expect(loadCsvImportJobRequest(storage, 'other company', input.batchId)).toBeNull()
    expect(loadCsvImportJobRequest(storage, input.companyId, 'other batch')).toBeNull()
    expect(loadCsvImportJobRequest(storage, input.companyId, input.batchId)).toEqual(input)
    clearCsvImportJobRequest(storage, { ...input, requestId: 'different request' })
    expect(storage.length).toBe(1)
    clearCsvImportJobRequest(storage, input)
    expect(storage.length).toBe(0)
  })

  it.each([
    ['QUEUED', '受付済み・実行待ち', true, true],
    ['RUNNING', '本登録を処理中', false, true],
    ['SUCCEEDED', '本登録完了', false, false],
    ['FAILED', '本登録に失敗', false, false],
    ['CANCELLED', '受付を取り消しました', false, false],
  ] as const)('%s has its own status and cancellation eligibility', (status, label, canCancel, active) => {
    expect(csvImportJobStatus[status]).toBe(label)
    expect(canCancelCsvImportJob({ ...job, status })).toBe(canCancel)
    expect(isActiveCsvImportJob({ ...job, status })).toBe(active)
  })

  it('only offers the timeout switch after confirming a pending batch and feature enablement', () => {
    expect(canSwitchTimedOutCsvImport(true, true)).toBe(true)
    expect(canSwitchTimedOutCsvImport(false, true)).toBe(false)
    expect(canSwitchTimedOutCsvImport(true, false)).toBe(false)
  })
})
