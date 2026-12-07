import { assertActiveCompany } from './company-guard'
import { translateCsvImportError, type CsvImportTarget } from './csv-import-batches'
import { fetchStagingRows, type StagingRow } from './csv-import'
import { ConflictError, DatabaseError, ERROR_CODES, isAppError } from './errors'
import { supabase } from './supabase'

const jobStatuses = ['QUEUED', 'RUNNING', 'SUCCEEDED', 'FAILED', 'CANCELLED'] as const
export type CsvImportJob = {
  id: string
  company_id: string
  batch_id: string
  period_id: string
  request_id: string
  status: typeof jobStatuses[number]
  error_code: string | null
  error_source_row: number | null
}
export type CsvImportJobRequest = CsvImportTarget & {
  stagingIds: string[]
  revision: number
  requestId: string
}
export type StagingRowChanges = Partial<Pick<StagingRow,
  'predicted_account_id' | 'counter_account_id' | 'debit_sub_account_id' | 'credit_sub_account_id' |
  'debit_tax_code_id' | 'credit_tax_code_id'>> & { raw_debit_amount?: string; raw_credit_amount?: string }

type JobScope = { companyId: string; batchId?: string; requestId?: string }
type JobArguments = {
  p_company_id: string; p_batch_id: string; p_period_id: string; p_staging_ids: string[]
  p_staging_revision: number; p_confirmed_batch_id: string | null; p_request_id: string
}

function invalidResponse() {
  return new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '受付の応答を確認できませんでした。')
}

function checkedJob(value: unknown, scope: JobScope): CsvImportJob {
  const job = value as CsvImportJob | null
  if (!job || job.company_id !== scope.companyId || typeof job.id !== 'string' ||
      typeof job.batch_id !== 'string' || typeof job.period_id !== 'string' || typeof job.request_id !== 'string' ||
      !jobStatuses.includes(job.status) || (scope.batchId && job.batch_id !== scope.batchId) ||
      (scope.requestId && job.request_id !== scope.requestId) ||
      (job.error_code !== null && typeof job.error_code !== 'string') ||
      (job.error_source_row !== null && (!Number.isSafeInteger(job.error_source_row) || job.error_source_row < 1))) {
    throw invalidResponse()
  }
  return job
}

export async function enqueueCsvImportJob(input: CsvImportJobRequest): Promise<CsvImportJob> {
  const args: JobArguments = {
    p_company_id: input.companyId, p_period_id: input.periodId, p_batch_id: input.batchId,
    p_staging_ids: input.stagingIds, p_confirmed_batch_id: input.confirmedBatchId ?? null,
    p_staging_revision: input.revision, p_request_id: input.requestId,
  }
  assertActiveCompany(input.companyId)
  const { data, error } = await supabase.rpc('enqueue_csv_import_job', args)
  assertActiveCompany(input.companyId)
  if (error) throw translateCsvImportError(error)
  const job = checkedJob(data, input)
  if (job.period_id !== input.periodId) throw invalidResponse()
  return job
}

export async function readCsvImportJobs(scope: JobScope, signal?: AbortSignal): Promise<CsvImportJob[]> {
  const args: { p_company_id: string; p_batch_id: string | null; p_request_id: string | null } = {
    p_company_id: scope.companyId, p_batch_id: scope.batchId ?? null, p_request_id: scope.requestId ?? null,
  }
  assertActiveCompany(scope.companyId)
  const query = supabase.rpc('read_csv_import_jobs', args)
  const { data, error } = await (signal ? query.abortSignal(signal) : query)
  signal?.throwIfAborted()
  assertActiveCompany(scope.companyId)
  if (error) throw translateCsvImportError(error)
  if (!Array.isArray(data) || (scope.requestId && data.length > 1)) throw invalidResponse()
  return data.map(row => checkedJob(row, scope))
}

export async function cancelCsvImportJob(companyId: string, jobId: string): Promise<CsvImportJob | null> {
  const args: { p_company_id: string; p_job_id: string } = { p_company_id: companyId, p_job_id: jobId }
  assertActiveCompany(companyId)
  const { data, error } = await supabase.rpc('cancel_csv_import_job', args)
  assertActiveCompany(companyId)
  if (error) throw translateCsvImportError(error)
  if (data === null) return null
  const job = checkedJob(data, { companyId })
  if (job.id !== jobId) throw invalidResponse()
  return job
}

export async function readCsvImportBackgroundEnabled(signal?: AbortSignal): Promise<boolean> {
  const query = supabase.rpc('read_csv_import_background_enabled')
  const { data, error } = await (signal ? query.abortSignal(signal) : query)
  signal?.throwIfAborted()
  if (error) throw translateCsvImportError(error)
  return data === true
}

export async function readCsvImportStagingRevision(companyId: string, batchId: string, signal?: AbortSignal): Promise<number | null> {
  const args: { p_company_id: string; p_batch_id: string } = { p_company_id: companyId, p_batch_id: batchId }
  assertActiveCompany(companyId)
  const query = supabase.rpc('read_csv_import_staging_revision', args)
  const { data, error } = await (signal ? query.abortSignal(signal) : query)
  signal?.throwIfAborted()
  assertActiveCompany(companyId)
  if (error) throw translateCsvImportError(error)
  if (data !== null && (typeof data !== 'number' || !Number.isSafeInteger(data) || data < 0)) throw invalidResponse()
  return data
}

export async function editCsvImportStagingRow(companyId: string, batchId: string, stagingId: string, changes: StagingRowChanges): Promise<number> {
  const args: { p_company_id: string; p_batch_id: string; p_staging_id: string; p_changes: StagingRowChanges } = {
    p_company_id: companyId, p_batch_id: batchId, p_staging_id: stagingId, p_changes: changes,
  }
  assertActiveCompany(companyId)
  const { data, error } = await supabase.rpc('edit_csv_import_staging_row', args)
  assertActiveCompany(companyId)
  if (error) throw translateCsvImportError(error)
  if (typeof data !== 'number' || !Number.isSafeInteger(data) || data < 0) throw invalidResponse()
  return data
}

export async function readCsvImportReview(companyId: string, batchId: string, signal?: AbortSignal) {
  const revision = await readCsvImportStagingRevision(companyId, batchId, signal)
  let rows: StagingRow[]
  try {
    rows = await fetchStagingRows(companyId, batchId, signal)
  } catch (error) {
    if (await readCsvImportStagingRevision(companyId, batchId, signal) !== revision) throw stagingChanged()
    throw error
  }
  if (revision === null || revision !== await readCsvImportStagingRevision(companyId, batchId, signal)) throw stagingChanged()
  return { rows, revision }
}

function stagingChanged() {
  const { code, message } = ERROR_CODES.CSV_IMPORT_STAGING_CHANGED
  return new ConflictError(code, message)
}

export async function submitCsvImportJob(request: CsvImportJobRequest, retry: boolean): Promise<CsvImportJob | null> {
  const lookup = async () => {
    try {
      return (await readCsvImportJobs(request))[0] ?? null
    } catch (error) {
      if (isAppError(error) && error.code === ERROR_CODES.STALE_COMPANY.code) throw error
      throw invalidResponse()
    }
  }
  if (retry) {
    const job = await lookup()
    if (job) return job
  } else if (await readCsvImportStagingRevision(request.companyId, request.batchId) !== request.revision) {
    throw stagingChanged()
  }
  try {
    return await enqueueCsvImportJob(request)
  } catch (error) {
    if (isAppError(error) && (
      error.code === ERROR_CODES.CSV_IMPORT_REQUEST_CONFLICT.code ||
      error.code === ERROR_CODES.CSV_IMPORT_OPERATION_BUSY.code ||
      error.code === ERROR_CODES.CSV_IMPORT_IN_PROGRESS.code
    )) {
      const job = await lookup()
      if (job) return job
    }
    if (!isUnknownCsvImportJobResponse(error)) throw error
    return lookup()
  }
}

export function isUnknownCsvImportJobResponse(error: unknown) {
  return !isAppError(error) || error.code === ERROR_CODES.DB_QUERY_FAILED.code || error.code === ERROR_CODES.CSV_IMPORT_TIMEOUT.code
}

export const isActiveCsvImportJob = (job: CsvImportJob) => job.status === 'QUEUED' || job.status === 'RUNNING'
export const canCancelCsvImportJob = (job: CsvImportJob) => job.status === 'QUEUED'
export const csvImportJobStatus: Record<CsvImportJob['status'], string> = {
  QUEUED: '受付済み・実行待ち', RUNNING: '本登録を処理中', SUCCEEDED: '本登録完了', FAILED: '本登録に失敗', CANCELLED: '受付を取り消しました',
}

export function describeCsvImportJobFailure(job: CsvImportJob) {
  return translateCsvImportError({
    code: 'P0001', message: job.error_code ?? 'CSV_IMPORT_REGISTRATION_FAILED', details: '',
  }).message
}

export const CSV_IMPORT_PREFERENCE_KEY = 'sa-csv-import-background'
export function readCsvImportPreference(storage: Pick<Storage, 'getItem'>) {
  return storage.getItem(CSV_IMPORT_PREFERENCE_KEY)
}
export function saveCsvImportPreference(storage: Pick<Storage, 'setItem'>, enabled: boolean) {
  storage.setItem(CSV_IMPORT_PREFERENCE_KEY, String(enabled))
}

export function chooseCsvImportRoute(enabled: boolean, preference: string | null) {
  return enabled && preference === 'true' ? 'background' : 'sync'
}

export function canSwitchTimedOutCsvImport(enabled: boolean, confirmedPending: boolean) {
  return enabled && confirmedPending
}

export function watchCsvImportJobs(
  scope: JobScope, onJobs: (jobs: CsvImportJob[]) => void, onError: () => void, interval = 3000,
) {
  const page = typeof document === 'undefined' ? undefined : document
  let request: AbortController | undefined
  let timer: ReturnType<typeof setTimeout> | undefined

  async function poll() {
    if (page?.hidden || request) return
    const controller = new AbortController()
    request = controller
    try {
      const jobs = await readCsvImportJobs(scope, controller.signal)
      if (!controller.signal.aborted && !page?.hidden) onJobs(jobs)
    } catch {
      if (!controller.signal.aborted && !page?.hidden) onError()
    } finally {
      if (request === controller) {
        request = undefined
        if (!page?.hidden) timer = setTimeout(poll, interval)
      }
    }
  }

  function pause() {
    clearTimeout(timer)
    request?.abort()
    request = undefined
  }

  function onVisibilityChange() {
    if (page?.hidden) {
      pause()
    } else {
      clearTimeout(timer)
      void poll()
    }
  }

  page?.addEventListener('visibilitychange', onVisibilityChange)
  void poll()
  return () => {
    page?.removeEventListener('visibilitychange', onVisibilityChange)
    pause()
  }
}

function requestKey(companyId: string, batchId: string) {
  return `sa-csv-import-request:${companyId}:${batchId}`
}

export function loadCsvImportJobRequest(storage: Storage, companyId: string, batchId: string): CsvImportJobRequest | null {
  const saved = storage.getItem(requestKey(companyId, batchId))
  if (saved === null) return null
  const request: CsvImportJobRequest = JSON.parse(saved)
  if (!request || request.companyId !== companyId || request.batchId !== batchId ||
      typeof request.periodId !== 'string' || typeof request.requestId !== 'string' ||
      !Array.isArray(request.stagingIds) || request.stagingIds.some(id => typeof id !== 'string') ||
      !Number.isSafeInteger(request.revision) || request.revision < 0) throw invalidResponse()
  return request
}

export function saveCsvImportJobRequest(storage: Storage, request: CsvImportJobRequest) {
  assertActiveCompany(request.companyId)
  storage.setItem(requestKey(request.companyId, request.batchId), JSON.stringify(request))
}

export function clearCsvImportJobRequest(storage: Storage, request: CsvImportJobRequest) {
  if (loadCsvImportJobRequest(storage, request.companyId, request.batchId)?.requestId === request.requestId) {
    storage.removeItem(requestKey(request.companyId, request.batchId))
  }
}
