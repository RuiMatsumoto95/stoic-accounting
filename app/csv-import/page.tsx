'use client'

import { useState, useEffect, useCallback, useMemo, useRef } from 'react'
import { supabase } from '@/lib/supabase'
import { useCompany } from '@/contexts/CompanyContext'
import { useCompanyCsvImportJobs, useCsvImportJobList, useCsvImportPeriodInProgress } from '@/contexts/CsvImportJobsContext'
import { assertActiveCompany } from '@/lib/company-guard'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import CsvUploader from '@/components/csv-import/CsvUploader'
import StagingTable from '@/components/csv-import/StagingTable'
import CsvImportResult from '@/components/csv-import/CsvImportResult'
import CsvDuplicateNotice from '@/components/csv-import/CsvDuplicateNotice'
import { fetchStagingRows, type StagingRow } from '@/lib/csv-import'
import { getStagingRegistrationIssue, groupStagingRows, selectStagingRange } from '@/lib/csv-import-groups'
import { startCsvImportMeasure } from '@/lib/csv-import-performance'
import { discardCsvImportUpload, readCsvImportUploads, type CsvImportUpload } from '@/lib/csv-import-upload'
import { useCurrentPeriod } from '@/contexts/FiscalPeriodContext'
import { useToast } from '@/lib/toast'
import { ERROR_CODES, isAppError } from '@/lib/errors'
import { registerCsvImportWithRecovery } from '@/lib/journal-save'
import { createMappingRule } from '@/lib/mapping-rules'
import OpeningBalanceImpactNotice from '@/components/OpeningBalanceImpactNotice'
import PeriodClosedNotice from '@/components/PeriodClosedNotice'
import { isPeriodClosed } from '@/lib/period-close-state'
import type { Account as MasterAccount } from '@/lib/account-master'
import { createRequestGeneration } from '@/lib/company'
import { getAllPeriods, type FiscalPeriod } from '@/lib/fiscal-period'
import { formatJournalTimestamp } from '@/lib/journal-metadata'
import { CSV_IMPORT_REJECTION_NOTE } from '@/lib/csv-import-output'
import {
  canCancelCsvImportJob, cancelCsvImportJob, canSwitchTimedOutCsvImport, chooseCsvImportRoute,
  clearCsvImportJobRequest, csvImportJobStatus, describeCsvImportJobFailure,
  isActiveCsvImportJob, isUnknownCsvImportJobResponse, loadCsvImportJobRequest, readCsvImportBackgroundEnabled,
  readCsvImportJobs, readCsvImportPreference, readCsvImportReview, saveCsvImportJobRequest, saveCsvImportPreference, submitCsvImportJob,
  type CsvImportJob, type CsvImportJobRequest,
} from '@/lib/csv-import-jobs'
import {
  adoptLegacyCsvImport, confirmCsvImportResult, discardCsvImportBatch, getPendingCsvImportBatchId, isCsvImportDuplicateError,
  readCsvImportBatch, readCsvImportBatches, readCsvImportDuplicate, type CsvImportBatch,
  type CsvImportDuplicate, type CsvImportTarget,
} from '@/lib/csv-import-batches'

type Account = Pick<MasterAccount, 'id' | 'code' | 'name' | 'parent_id'>

type TaxCode = {
  id: string
  name: string
  short_name: string | null
}

type MappingRule = {
  id: string
  keyword: string
  account_id: string
  priority: number
}

export default function CsvImportPage() {
  const company = useCompany()
  const { period } = useCurrentPeriod()
  const closed = isPeriodClosed(period)
  const companyJobs = useCompanyCsvImportJobs()
  const uploadBlocked = useCsvImportPeriodInProgress(period?.id)
  const toast = useToast()
  const notifyError = toast.error
  const [accounts, setAccounts] = useState<Account[]>([])
  const [accountsStatus, setAccountsStatus] = useState<'loading' | 'ready' | 'error'>('loading')
  const [accountsRequest] = useState(createRequestGeneration)
  const [taxCodes, setTaxCodes] = useState<TaxCode[]>([])
  const [stagingRows, setStagingRows] = useState<StagingRow[]>([])
  const [batches, setBatches] = useState<CsvImportBatch[]>([])
  const [uploads, setUploads] = useState<CsvImportUpload[]>([])
  const [uploadsFailed, setUploadsFailed] = useState(false)
  const [uploadsRequest] = useState(createRequestGeneration)
  const [discardedUploadIds, setDiscardedUploadIds] = useState(() => new Set<string>())
  const [periods, setPeriods] = useState<FiscalPeriod[]>([])
  const [selectedBatchId, setSelectedBatchId] = useState<string | null | undefined>(undefined)
  const [legacySelection, setLegacySelection] = useState(() => new Set<string>())
  const [legacyPeriodId, setLegacyPeriodId] = useState('')
  const legacyAnchor = useRef<number | null>(null)
  const [result, setResult] = useState<CsvImportBatch | null>(null)
  const [resultError, setResultError] = useState('')
  const [recovery, setRecovery] = useState<(CsvImportTarget & { timedOut?: true }) | null>(null)
  const [timedOutBatches, setTimedOutBatches] = useState(() => new Map<string, string | null>())
  const [recovering, setRecovering] = useState(false)
  const [registrationWarning, setRegistrationWarning] = useState<{ batchId: string; duplicate: CsvImportDuplicate } | null>(null)
  const [stagingStatus, setStagingStatus] = useState<'loading' | 'ready' | 'error'>('loading')
  const stagingRequest = useRef<AbortController | null>(null)
  const [stagingWrite, setStagingWrite] = useState<'edit' | 'register' | null>(null)
  const writing = useRef(false)
  const [uploading, setUploading] = useState(false)
  const uploadInProgress = useRef(false)
  const [mappingRules, setMappingRules] = useState<MappingRule[]>([])
  const [registerError, setRegisterError] = useState('')
  const [backgroundEnabled, setBackgroundEnabled] = useState(false)
  const [preference, setPreference] = useState<string | null>(null)
  const [trackedBatchId, setTrackedBatchId] = useState<string>()
  const [actionJob, setActionJob] = useState<CsvImportJob | null>(null)
  const [savedRequest, setSavedRequest] = useState<CsvImportJobRequest | null>(null)
  const [receiptError, setReceiptError] = useState('')
  const [reviewVersion, setReviewVersion] = useState(0)
  const [review, setReview] = useState<{ batchId: string; rows: StagingRow[]; revision: number } | null>(null)
  const [reviewError, setReviewError] = useState('')
  const [reviewLoading, setReviewLoading] = useState(false)
  const openingResult = useRef<string | null>(null)

  // ルール追加フォーム
  const [newKeyword, setNewKeyword] = useState('')
  const [newAccountId, setNewAccountId] = useState('')
  const [newPriority, setNewPriority] = useState('10')
  const [addingRule, setAddingRule] = useState(false)

  const fetchAccounts = useCallback(async () => {
    const request = accountsRequest.next()
    try {
      const { data, error } = await supabase
        .from('accounts')
        .select('id, code, name, parent_id')
        .eq('company_id', company.id)
        .order('code', { ascending: true })
      if (!accountsRequest.isCurrent(request)) return
      if (error) throw error
      setAccounts(data ?? [])
      setAccountsStatus('ready')
    } catch {
      if (!accountsRequest.isCurrent(request)) return
      setAccountsStatus('error')
      notifyError('科目一覧を取得できませんでした')
    }
  }, [accountsRequest, company.id, notifyError])

  const fetchTaxCodes = useCallback(async () => {
    const { data, error } = await supabase
      .from('tax_codes')
      .select('id, name, short_name')
      .eq('is_current', true)
      .order('sort_order', { ascending: true })
    if (error) { notifyError('税区分一覧を取得できませんでした'); return }
    setTaxCodes((data as TaxCode[]) ?? [])
  }, [notifyError])

  const fetchStaging = useCallback(async () => {
    stagingRequest.current?.abort()
    const request = new AbortController()
    stagingRequest.current = request
    try {
      const finishFetch = startCsvImportMeasure('staging-fetch')
      let results
      try {
        results = await Promise.all([
          fetchStagingRows(company.id, null, request.signal), readCsvImportBatches(company.id, request.signal), getAllPeriods(company.id, request.signal),
        ])
      } finally {
        finishFetch()
      }
      const [rows, fetchedBatches, fetchedPeriods] = results
      if (request.signal.aborted) return
      const fetchedPending = fetchedBatches.filter(batch => !batch.committed_at)
      setStagingRows(rows)
      setBatches(fetchedBatches)
      setSelectedBatchId(selected => getPendingCsvImportBatchId(fetchedPending, selected))
      setPeriods(fetchedPeriods)
      setStagingStatus('ready')
    } catch {
      if (request.signal.aborted) return
      setStagingStatus('error')
      notifyError('取込データを取得できませんでした')
    }
  }, [company.id, notifyError])

  const fetchMappingRules = useCallback(async () => {
    const { data, error } = await supabase
      .from('mapping_rules')
      .select('id, keyword, account_id, priority')
      .eq('company_id', company.id)
      .order('priority', { ascending: false })
    if (error) { notifyError('置換ルールを取得できませんでした'); return }
    setMappingRules((data as MappingRule[]) ?? [])
  }, [company.id, notifyError])

  const fetchUploads = useCallback(async () => {
    const request = uploadsRequest.next()
    try {
      const fetched = await readCsvImportUploads(company.id)
      if (!uploadsRequest.isCurrent(request)) return
      setUploads(fetched)
      setUploadsFailed(false)
    } catch {
      if (uploadsRequest.isCurrent(request)) setUploadsFailed(true)
    }
  }, [company.id, uploadsRequest])

  useEffect(() => {
    fetchAccounts()
    fetchTaxCodes()
    fetchStaging()
    fetchMappingRules()
    fetchUploads()
    return () => {
      accountsRequest.invalidate()
      stagingRequest.current?.abort()
      uploadsRequest.invalidate()
    }
  }, [accountsRequest, fetchAccounts, fetchTaxCodes, fetchStaging, fetchMappingRules, fetchUploads, uploadsRequest])

  const refreshStaging = useCallback(() => {
    setReviewVersion(version => version + 1)
    setStagingStatus('loading')
    return fetchStaging()
  }, [fetchStaging])

  const handleUploadingChange = (value: boolean) => {
    uploadInProgress.current = value
    if (value) setAccountsStatus('loading')
    setUploading(value)
  }

  const pending = batches.filter(batch => !batch.committed_at)
  const completed = batches.filter(batch => batch.committed_at)
  const selectedBatch = pending.find(batch => batch.id === selectedBatchId) ?? null
  const selectedPeriod = selectedBatch && periods.find(item => item.id === selectedBatch.period_id)
  const selectedPeriodOpen = Boolean(selectedPeriod && !selectedPeriod.closed_at)
  const periodLabel = (id: string) => periods.find(item => item.id === id)?.name ?? (period?.id === id ? period.name : id)
  const openPeriods = periods.filter(item => !item.closed_at)
  const legacyPeriod = openPeriods.find(item => item.id === (legacyPeriodId || period?.id))
  const batchId = selectedBatch?.id
  const batchJobId = trackedBatchId ?? batchId
  const batchJobs = useCsvImportJobList(company.id, batchJobId, Boolean(batchJobId))
  const fetchedJob = batchJobs.jobs?.find(isActiveCsvImportJob) ?? batchJobs.jobs?.[0]
  const localJob = actionJob?.batch_id === batchJobId ? actionJob : null
  const displayedJob = localJob && (!fetchedJob || (isActiveCsvImportJob(fetchedJob) && localJob.id === fetchedJob.id && !isActiveCsvImportJob(localJob))
    || (localJob.id !== fetchedJob.id && isActiveCsvImportJob(localJob) && !isActiveCsvImportJob(fetchedJob))) ? localJob : fetchedJob
  const selectedJobActive = Boolean((displayedJob && displayedJob.batch_id === batchId && isActiveCsvImportJob(displayedJob))
    || companyJobs.jobs?.some(job => job.batch_id === batchId && isActiveCsvImportJob(job)))
  const selectedPeriodBusy = useCsvImportPeriodInProgress(selectedBatch?.period_id)
  const legacyBlocked = useCsvImportPeriodInProgress(legacyPeriod?.id)
  const entries = useMemo(() => groupStagingRows(review?.batchId === batchId ? review?.rows ?? [] : []), [review, batchId])
  const legacyEntries = useMemo(() => groupStagingRows(stagingRows), [stagingRows])
  const legacyIds = useMemo(() => legacyEntries.map(entry => entry.rows[0].id), [legacyEntries])
  const legacySelectedCount = legacyIds.filter(id => legacySelection.has(id)).length
  const registrationIssue = useMemo(() => getStagingRegistrationIssue(entries), [entries])
  const writesDisabled = uploading || stagingWrite !== null || stagingStatus !== 'ready'
  const reviewReady = Boolean(review?.batchId === batchId && review && !reviewError && !reviewLoading)
  const requestForBatch = savedRequest?.batchId === batchId ? savedRequest : null
  const backgroundSelected = chooseCsvImportRoute(backgroundEnabled, preference) === 'background'
  const registrationTimedOut = batchId !== undefined && timedOutBatches.has(batchId)
  const timeoutResultPending = recovery?.timedOut === true && recovery.batchId === batchId

  useEffect(() => {
    const controller = new AbortController()
    void readCsvImportBackgroundEnabled(controller.signal).then(enabled => {
      if (controller.signal.aborted) return
      setBackgroundEnabled(enabled)
      if (enabled) {
        try { setPreference(readCsvImportPreference(localStorage)) } catch { /* 保存設定なし */ }
      }
    }).catch(() => { if (!controller.signal.aborted) setBackgroundEnabled(false) })
    return () => controller.abort()
  }, [])

  useEffect(() => {
    if (!batchId) return
    const controller = new AbortController()
    setReviewLoading(true)
    setReviewError('')
    void readCsvImportReview(company.id, batchId, controller.signal).then(snapshot => {
      if (!controller.signal.aborted) setReview({ ...snapshot, batchId })
    }).catch(error => {
      if (!controller.signal.aborted) setReviewError(isAppError(error) ? error.message : '確認用データを取得できませんでした。')
    }).finally(() => {
      if (!controller.signal.aborted) setReviewLoading(false)
    })
    return () => controller.abort()
  }, [batchId, company.id, reviewVersion])

  useEffect(() => {
    if (!batchId) return
    const controller = new AbortController()
    setReceiptError('')
    try {
      const request = loadCsvImportJobRequest(sessionStorage, company.id, batchId)
      setSavedRequest(request)
      if (request) void readCsvImportJobs(request, controller.signal).then(([job]) => {
        if (controller.signal.aborted || !job) return
        clearCsvImportJobRequest(sessionStorage, request)
        setSavedRequest(null)
        setActionJob(job)
        setTrackedBatchId(job.batch_id)
        batchJobs.refresh()
        companyJobs.refresh()
      }).catch(() => {
        if (!controller.signal.aborted) setReceiptError('受付結果を取得できませんでした。再取得してください。')
      })
    } catch {
      setReceiptError('送信中の依頼情報を読み込めませんでした。')
    }
    return () => controller.abort()
  }, [batchId, company.id, batchJobs.refresh, companyJobs.refresh])

  const runStagingWrite = useCallback(async (kind: 'edit' | 'register', write: () => Promise<void>) => {
    if (stagingStatus !== 'ready' || writing.current || uploadInProgress.current) return
    writing.current = true
    setStagingWrite(kind)

    try {
      await write()
    } catch (error) {
      notifyError(isAppError(error) ? error.message : '取込データを変更できませんでした')
    } finally {
      // 通信結果が不明なときも最新の状態を読み直す。
      await refreshStaging()
      writing.current = false
      setStagingWrite(null)
    }
  }, [notifyError, refreshStaging, stagingStatus])

  const handleStagingEdit = useCallback((write: () => Promise<void>) => {
    if (selectedPeriodOpen && reviewReady && !selectedJobActive && !requestForBatch) void runStagingWrite('edit', write)
  }, [runStagingWrite, selectedPeriodOpen, reviewReady, selectedJobActive, requestForBatch])

  const showResult = useCallback((batch: CsvImportBatch) => {
    setResultError('')
    setResult(batch)
    setRecovery(previous => previous?.batchId === batch.id ? null : previous)
  }, [])

  const openJobResult = useCallback(async (job: CsvImportJob, signal?: AbortSignal) => {
    setResultError('')
    try {
      const batch = await readCsvImportBatch(company.id, job.batch_id, signal)
      signal?.throwIfAborted()
      showResult(confirmCsvImportResult(batch, { companyId: company.id, periodId: job.period_id, batchId: job.batch_id }))
      openingResult.current = job.id
      setTimedOutBatches(previous => {
        const next = new Map(previous)
        next.delete(job.batch_id)
        return next
      })
      await refreshStaging()
    } catch {
      if (!signal?.aborted) setResultError('本登録結果を取得できませんでした。再取得してください。')
    }
  }, [company.id, refreshStaging, showResult])

  useEffect(() => {
    if (!displayedJob || displayedJob.status !== 'SUCCEEDED' || openingResult.current === displayedJob.id) return
    const controller = new AbortController()
    void openJobResult(displayedJob, controller.signal)
    return () => controller.abort()
  }, [displayedJob?.id, displayedJob?.status, openJobResult]) // 同じ受付を定期照会するたびに結果を読み直さない。

  const recordRegistrationTimeout = (target: CsvImportTarget) => {
    setTimedOutBatches(previous => new Map(previous).set(target.batchId, target.confirmedBatchId ?? null))
    setRecovery(previous => previous?.batchId === target.batchId ? null : previous)
  }

  const submitBackground = async (target: CsvImportTarget, retry?: CsvImportJobRequest) => {
    setReceiptError('')
    let request = retry
    if (!request) {
      if (!review || review.batchId !== target.batchId) return
      request = {
        ...target, revision: review.revision, requestId: crypto.randomUUID(),
        stagingIds: entries.flatMap(entry => entry.rows.map(row => row.id)),
      }
    }
    try {
      saveCsvImportJobRequest(sessionStorage, request)
    } catch {
      setReceiptError('依頼情報をブラウザーに保存できませんでした。')
      return
    }
    setSavedRequest(request)
    setTrackedBatchId(request.batchId)
    try {
      const job = await submitCsvImportJob(request, Boolean(retry))
      if (!job) {
        setReceiptError('受付結果を確認できませんでした。同じ依頼の結果を再取得してください。')
        return
      }
      clearCsvImportJobRequest(sessionStorage, request)
      setSavedRequest(null)
      setActionJob(job)
      setTimedOutBatches(previous => {
        const next = new Map(previous)
        next.delete(request.batchId)
        return next
      })
    } catch (error) {
      if (isUnknownCsvImportJobResponse(error)) {
        setReceiptError('受付結果を確認できませんでした。同じ依頼の結果を再取得してください。')
        return
      }
      if (!isAppError(error) || error.code === ERROR_CODES.STALE_COMPANY.code) return
      clearCsvImportJobRequest(sessionStorage, request)
      setSavedRequest(null)
      setRegisterError(error.message)
    } finally {
      companyJobs.refresh()
      batchJobs.refresh()
    }
  }

  const handleRegister = (confirmedBatchId?: string, timeOutSwitch = false) => {
    const useBackground = timeOutSwitch || backgroundSelected
    if (!selectedBatch || !selectedPeriodOpen || !reviewReady || selectedJobActive || timeoutResultPending || requestForBatch
      || (registrationTimedOut && !timeOutSwitch) || (timeOutSwitch && !canSwitchTimedOutCsvImport(backgroundEnabled, registrationTimedOut))
      || (!useBackground && selectedPeriodBusy)
      || (entries.length > 0 && registrationIssue !== null)) return
    const target = { companyId: company.id, periodId: selectedBatch.period_id, batchId: selectedBatch.id, confirmedBatchId }
    void runStagingWrite('register', async () => {
      setRegisterError('')
      setRegistrationWarning(null)
      if (useBackground) {
        if (displayedJob?.batch_id === target.batchId && displayedJob.error_code === ERROR_CODES.CSV_IMPORT_CONFIRM_DUPLICATE.code && !confirmedBatchId) {
          const duplicate = await readCsvImportDuplicate(target.companyId, { batchId: target.batchId })
          if (duplicate) { setRegistrationWarning({ batchId: target.batchId, duplicate }); return }
        }
        await submitBackground(target)
        return
      }
      try {
        const batch = await registerCsvImportWithRecovery(target, entries.flatMap(entry => entry.rows.map(row => row.id)))
        if (!batch) {
          setRecovery(target)
          return
        }
        showResult(batch)
        setSelectedBatchId(null)
        toast.success(`${batch.registered_entry_count}件の仕訳を登録しました。`)
      } catch (error) {
        companyJobs.refresh()
        if (isAppError(error) && error.code === ERROR_CODES.CSV_IMPORT_TIMEOUT.code) {
          recordRegistrationTimeout(target)
          return
        }
        if (isAppError(error) && error.code === ERROR_CODES.CSV_IMPORT_TIMEOUT_RESULT_UNKNOWN.code) {
          setRecovery({ ...target, timedOut: true })
          setResultError(error.message)
          return
        }
        if (isCsvImportDuplicateError(error)) {
          const duplicate = await readCsvImportDuplicate(target.companyId, { batchId: target.batchId })
          if (duplicate) {
            setRegistrationWarning({ batchId: target.batchId, duplicate })
            return
          }
        }
        setRegisterError(isAppError(error) ? error.message : '本登録の結果を確認できませんでした。')
      }
    })
  }

  const handleCancelJob = (job: CsvImportJob) => {
    if (!canCancelCsvImportJob(job)) return
    void runStagingWrite('register', async () => {
      const latestJob = await cancelCsvImportJob(company.id, job.id)
      if (latestJob) setActionJob(latestJob)
      else setReceiptError('受付の状態を確認できませんでした。再取得してください。')
      companyJobs.refresh()
      batchJobs.refresh()
    })
  }

  const handleRecover = async () => {
    if (!recovery || recovering || writing.current) return
    setRecovering(true)
    setResultError('')
    try {
      const batch = await readCsvImportBatch(recovery.companyId, recovery.batchId)
      if (!batch?.committed_at) {
        if (recovery.timedOut) {
          if (batch) {
            recordRegistrationTimeout(recovery)
            if (recovery.batchId !== batchId) setResultError(ERROR_CODES.CSV_IMPORT_TIMEOUT.message)
          } else {
            setResultError(ERROR_CODES.CSV_IMPORT_TIMEOUT_RESULT_UNKNOWN.message)
          }
          return
        }
        setResultError('本登録結果はまだ確認できません。時間をおいて再取得するか、同じバッチで本登録を再試行してください。')
        return
      }
      showResult(confirmCsvImportResult(batch, recovery))
      setSelectedBatchId(selected => selected === batch.id ? null : selected)
      await refreshStaging()
    } catch {
      setResultError('本登録結果を取得できませんでした。再取得してください。')
    } finally {
      setRecovering(false)
    }
  }

  const handleDiscard = () => {
    if (!selectedBatch || selectedJobActive || requestForBatch || !window.confirm('選択した未登録バッチと、その確認用データを破棄しますか？')) return
    const { id } = selectedBatch
    void runStagingWrite('edit', async () => {
      await discardCsvImportBatch(company.id, id)
      setSelectedBatchId(null)
      if (recovery?.batchId === id) setRecovery(null)
      setRegisterError('')
      setRegistrationWarning(null)
      toast.success('未登録バッチを破棄しました。')
    })
  }

  const handleAdoptLegacy = () => {
    if (!legacyPeriod || legacyBlocked) return
    const ids = legacyEntries.filter(entry => legacySelection.has(entry.rows[0].id)).flatMap(entry => entry.rows.map(row => row.id))
    if (ids.length === 0) return
    const target = { companyId: company.id, periodId: legacyPeriod.id, batchId: crypto.randomUUID() }
    void runStagingWrite('edit', async () => {
      await adoptLegacyCsvImport(target, ids)
      setTrackedBatchId(target.batchId)
      setSelectedBatchId(target.batchId)
      setLegacySelection(new Set())
      setRegisterError('')
      setRegistrationWarning(null)
    })
  }

  const handleDeleteLegacy = () => {
    if (!legacyPeriod || legacyBlocked) return
    const picked = legacyEntries.filter(entry => legacySelection.has(entry.rows[0].id))
    const ids = picked.flatMap(entry => entry.rows.map(row => row.id))
    if (ids.length === 0 || !window.confirm(`選択した既存取込 ${picked.length}件を削除しますか？削除すると元に戻せません。`)) return
    // 中間行を直接削除する権限はないため、いったんバッチにまとめてから既存の破棄を使う。
    const target = { companyId: company.id, periodId: legacyPeriod.id, batchId: crypto.randomUUID() }
    void runStagingWrite('edit', async () => {
      await adoptLegacyCsvImport(target, ids)
      setLegacySelection(new Set())
      try {
        await discardCsvImportBatch(company.id, target.batchId)
      } catch {
        setTrackedBatchId(target.batchId)
        setSelectedBatchId(target.batchId)
        notifyError('既存取込を削除できませんでした。取込バッチにまとめた状態で残っています。「未登録バッチを破棄」で削除してください。')
        return
      }
      toast.success(`既存取込 ${picked.length}件を削除しました。`)
    })
  }

  const handleAddRule = async () => {
    if (!newKeyword.trim() || !newAccountId) return
    setAddingRule(true)
    try {
      await createMappingRule({
        keyword: newKeyword.trim(),
        account_id: newAccountId,
        priority: parseInt(newPriority, 10) || 10,
      }, company.id)
      setNewKeyword('')
      setNewAccountId('')
      setNewPriority('10')
      fetchMappingRules()
    } catch {
      toast.error('ルールの追加に失敗しました')
    } finally {
      setAddingRule(false)
    }
  }

  const handleDeleteRule = async (id: string) => {
    try { assertActiveCompany(company.id) } catch (error) { toast.error(error instanceof Error ? error.message : '会社を確認してください'); return }
    const { error } = await supabase.from('mapping_rules').delete().eq('id', id)
      .eq('company_id', company.id)
    if (error) { notifyError('ルールの削除に失敗しました'); return }
    fetchMappingRules()
  }

  const handleDiscardUpload = (id: string) => runStagingWrite('edit', async () => {
    if (!window.confirm('この未完了の送信を破棄しますか？')) return
    await discardCsvImportUpload(company.id, id)
    setDiscardedUploadIds(ids => new Set(ids).add(id))
    setUploads(current => current.filter(upload => upload.id !== id))
    await fetchUploads()
  })

  const getAccountName = (accountId: string) => {
    const account = accounts.find((a) => a.id === accountId)
    return account ? `${account.code}：${account.name}` : accountId
  }

  // Only parent accounts for the rule selector
  const parentAccounts = accounts.filter((a) => a.parent_id === null)

  return (
    <div className="max-w-5xl mx-auto p-6 space-y-8">
      <h1 className="text-2xl font-bold">CSVインポート</h1>
      <p className="text-sm text-muted-foreground">
        {CSV_IMPORT_REJECTION_NOTE}
      </p>
      <OpeningBalanceImpactNotice companyId={company.id} periodId={period?.id ?? null} />
      <PeriodClosedNotice period={period} />

      {/* アップロードエリア */}
      {/* 入力無効化は案内のため。保存時はDBの年度ロックが最終防御となる。 */}
      {uploadBlocked && <p role="status" className="text-sm">{ERROR_CODES.CSV_IMPORT_IN_PROGRESS.message}</p>}
      <fieldset disabled={!period || closed || uploadBlocked || stagingWrite !== null} className="min-w-0">
        <CsvUploader
          accounts={accounts}
          accountsStatus={accountsStatus}
          periodId={period?.id ?? null}
          periodLabel={periodLabel}
          discardedUploadIds={discardedUploadIds}
          onUploaded={id => { setSelectedBatchId(id); setTrackedBatchId(id); setRegisterError(''); setRegistrationWarning(null); return refreshStaging() }}
          onUploadFinished={async () => { await Promise.all([fetchAccounts(), fetchUploads()]) }}
          onUploadingChange={handleUploadingChange}
          onMappingRuleCreated={fetchMappingRules}
        />
      </fieldset>

      {(companyJobs.failed || batchJobs.failed) && <p role="alert" className="text-sm text-destructive">
        受付状況を取得できませんでした。取得済みの状態を保持して再取得します。
      </p>}
      {companyJobs.jobs?.length ? <section className="space-y-2 rounded border p-4">
        <h2 className="font-semibold">本登録の受付</h2>
        <ul className="space-y-2">
          {companyJobs.jobs.filter(isActiveCsvImportJob).map(job => <li key={job.id} className="flex flex-wrap items-center gap-2 text-sm">
            <span>{periodLabel(job.period_id)} ／ {csvImportJobStatus[job.status]} ／ {job.batch_id}</span>
            <Button type="button" size="sm" variant="outline" disabled={writesDisabled} onClick={() => {
              setTrackedBatchId(job.batch_id)
              setSelectedBatchId(job.batch_id)
            }}>取込バッチを確認</Button>
          </li>)}
        </ul>
      </section> : null}
      {displayedJob && <section className="space-y-2 rounded border p-4" aria-live="polite">
        <h2 className="font-semibold">{csvImportJobStatus[displayedJob.status]}</h2>
        <p className="break-all text-sm">{periodLabel(displayedJob.period_id)} ／ {displayedJob.batch_id}</p>
        {displayedJob.status === 'FAILED' && <p role="alert" className="text-sm text-destructive">
          {describeCsvImportJobFailure(displayedJob)}
          {displayedJob.error_source_row !== null && `（元CSVの行番号 ${displayedJob.error_source_row}）`}
        </p>}
        {canCancelCsvImportJob(displayedJob) && <Button type="button" variant="outline" disabled={writesDisabled}
          onClick={() => handleCancelJob(displayedJob)}>受付を取り消す</Button>}
        {displayedJob.status === 'SUCCEEDED' && <Button type="button" variant="outline"
          onClick={() => void openJobResult(displayedJob)}>本登録結果を取得</Button>}
      </section>}

      {(uploads.length > 0 || uploadsFailed) && (
        <section className="space-y-2 rounded-lg border p-4">
          <h2 className="text-lg font-semibold">未完了のCSV送信</h2>
          {uploadsFailed && (
            <div className="flex items-center gap-2 text-sm">
              <p role="alert">未完了の送信を取得できませんでした</p>
              <Button type="button" size="sm" variant="outline" onClick={fetchUploads}>再取得</Button>
            </div>
          )}
          <ul className="space-y-2">
            {uploads.map(upload => (
              <li key={upload.id} className="flex flex-wrap items-center justify-between gap-2 text-sm">
                <span>{formatJournalTimestamp(upload.updated_at)} ／ {periodLabel(upload.period_id)} ／ {upload.received_row_count}／{upload.expected_row_count}行</span>
                <Button type="button" size="sm" variant="outline" disabled={writesDisabled || uploadsFailed}
                  onClick={() => void handleDiscardUpload(upload.id)}>送信を破棄</Button>
              </li>
            ))}
          </ul>
        </section>
      )}

      {/* ルール管理エリア */}
      <div className="border rounded-lg p-4 space-y-4">
        <h2 className="text-lg font-semibold">ルール管理</h2>
        <p className="text-sm text-muted-foreground">
          キーワードと科目を登録しておくと、CSVの科目名が一致しない場合のフォールバックとして使用されます。
        </p>

        {/* ルール追加フォーム */}
        <div className="flex gap-3 items-end flex-wrap">
          <div>
            <Label className="text-sm">キーワード</Label>
            <Input
              value={newKeyword}
              onChange={(e) => setNewKeyword(e.target.value)}
              placeholder="例：電気代"
              className="w-40"
            />
          </div>
          <div>
            <Label className="text-sm">勘定科目</Label>
            <select
              className="mt-1 block w-48 border rounded px-3 py-2 text-sm bg-background"
              value={newAccountId}
              onChange={(e) => setNewAccountId(e.target.value)}
            >
              <option value="">科目を選択</option>
              {parentAccounts.map((a) => (
                <option key={a.id} value={a.id}>
                  {a.code}：{a.name}
                </option>
              ))}
            </select>
          </div>
          <div>
            <Label className="text-sm">優先度</Label>
            <Input
              type="number"
              value={newPriority}
              onChange={(e) => setNewPriority(e.target.value)}
              className="w-20"
            />
          </div>
          <Button
            onClick={handleAddRule}
            disabled={addingRule || !newKeyword.trim() || !newAccountId}
            variant="outline"
          >
            {addingRule ? '追加中...' : 'ルール追加'}
          </Button>
        </div>

        {/* ルール一覧 */}
        {mappingRules.length === 0 ? (
          <p className="text-sm text-muted-foreground">ルールが登録されていません</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="text-left text-muted-foreground border-b">
                  <th className="pb-2 pr-4">キーワード</th>
                  <th className="pb-2 pr-4">勘定科目</th>
                  <th className="pb-2 pr-4">優先度</th>
                  <th className="pb-2"></th>
                </tr>
              </thead>
              <tbody>
                {mappingRules.map((rule) => (
                  <tr key={rule.id} className="border-b hover:bg-muted/30">
                    <td className="py-1.5 pr-4">{rule.keyword}</td>
                    <td className="py-1.5 pr-4">{getAccountName(rule.account_id)}</td>
                    <td className="py-1.5 pr-4">{rule.priority}</td>
                    <td className="py-1.5">
                      <Button
                        variant="ghost"
                        size="sm"
                        onClick={() => handleDeleteRule(rule.id)}
                        className="text-red-500 hover:text-red-700"
                      >
                        削除
                      </Button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <section className="min-w-0 border rounded-lg p-4 space-y-4">
        <h2 className="text-lg font-semibold">未処理の取込バッチ</h2>
        {stagingStatus === 'loading' && <p role="status" className="text-sm">取込データを読み込み中です</p>}
        {stagingStatus === 'error' && <div className="flex flex-wrap items-center gap-3">
          <p role="alert" className="text-sm text-destructive">取込データを取得できませんでした。</p>
          <Button variant="outline" onClick={refreshStaging}>再読み込み</Button>
        </div>}
        {stagingStatus === 'ready' && pending.length === 0 && <p className="text-sm text-muted-foreground">未登録のバッチはありません。</p>}
        {pending.length > 0 && (
          <div className="space-y-2">
            <Label htmlFor="csv-pending-batch">確認する取込バッチ</Label>
            <select id="csv-pending-batch" className="block max-w-full rounded border bg-background px-2 py-1 text-sm"
              value={selectedBatch?.id ?? ''} disabled={writesDisabled} onChange={event => {
                setSelectedBatchId(event.target.value || null)
                setTrackedBatchId(event.target.value || undefined)
                setRegistrationWarning(null)
                setRegisterError('')
              }}>
              <option value="" disabled>バッチを選択してください</option>
              {pending.map(batch => <option key={batch.id} value={batch.id}>
                {formatJournalTimestamp(batch.loaded_at)} ／ {periodLabel(batch.period_id)} ／ 元CSV {batch.source_row_count ?? '不明'}行 ／ 中間 {batch.staging_row_count}行
                {batch.legacy ? ' ／ 取込元不明（既存）' : batch.is_reimport ? ' ／ 再取込' : ''} ／ {batch.id}
              </option>)}
            </select>
            {selectedBatch && !selectedPeriodOpen && <p className="text-sm text-muted-foreground">このバッチの会計期は現在、本登録・編集ができません。</p>}
          </div>
        )}
        {selectedBatch && <>
          <div className="min-w-0 space-y-3">
            <h3 className="font-medium">取込データ確認{review?.batchId === batchId && `（${entries.length}件）`}</h3>
            {reviewLoading && <p role="status" className="text-sm">確認用データを読み込み中です。</p>}
            {reviewError && <div className="space-y-2">
              <p role="alert" className="text-sm text-destructive">{reviewError}</p>
              <Button variant="outline" onClick={() => setReviewVersion(v => v + 1)}>確認用データを再読み込み</Button>
            </div>}
            {entries.length > 0 ? <StagingTable key={selectedBatch.id} batchId={selectedBatch.id} entries={entries} accounts={accounts} taxCodes={taxCodes}
              editsDisabled={writesDisabled || !selectedPeriodOpen || !reviewReady || selectedJobActive || Boolean(requestForBatch)}
              onWrite={handleStagingEdit} onError={notifyError} />
              : reviewReady && <p className="text-sm text-muted-foreground">本登録する仕訳は0件です。除外された行の照合結果を確定できます。</p>}
            {registrationIssue === 'missing-lines' && <p role="alert" className="text-sm text-amber-700">
              複合仕訳の明細が不足しています。「要確認のみ」で該当する仕訳を確認できます。
            </p>}
            {registrationIssue === 'missing-accounts' && <p role="alert" className="text-sm text-amber-700">
              「要確認のみ」で該当する仕訳を確認し、単純仕訳は借方・貸方の両方、複合仕訳は金額のある側に科目を設定してください。
            </p>}
          </div>
          {registrationTimedOut && <p role="alert" className="text-sm text-destructive">{ERROR_CODES.CSV_IMPORT_TIMEOUT.message}</p>}
          {receiptError && <p role="alert" className="text-sm text-destructive">{receiptError}</p>}
          {requestForBatch && <Button type="button" variant="outline" disabled={writesDisabled}
            onClick={() => void runStagingWrite('register', () => submitBackground(requestForBatch, requestForBatch))}>
            同じ依頼の結果を照会して再試行
          </Button>}
          {backgroundEnabled && !selectedJobActive && !requestForBatch && <label className="flex items-center gap-2 text-sm">
            <input type="checkbox" role="switch" checked={backgroundSelected} disabled={writesDisabled}
              onChange={event => {
                const checked = event.target.checked
                setPreference(String(checked))
                try { saveCsvImportPreference(localStorage, checked) } catch { /* 今回の選択は維持する。 */ }
              }} />
            本登録を受付に回す
          </label>}
          {selectedPeriodBusy && !selectedJobActive && !backgroundSelected && <p role="status" className="text-sm">
            {ERROR_CODES.CSV_IMPORT_IN_PROGRESS.message}
          </p>}
          {canSwitchTimedOutCsvImport(backgroundEnabled, registrationTimedOut) && !requestForBatch && !selectedJobActive &&
            <Button type="button" disabled={writesDisabled || !reviewReady || !selectedPeriodOpen || registrationIssue !== null}
              onClick={() => handleRegister(timedOutBatches.get(selectedBatch.id) ?? undefined, true)}>同じバッチを受付に回す</Button>}
          {!registrationTimedOut && !timeoutResultPending && !selectedJobActive && !requestForBatch &&
            <fieldset disabled={writesDisabled || !selectedPeriodOpen || !reviewReady || (!backgroundSelected && selectedPeriodBusy)} className="min-w-0">
            {registrationWarning?.batchId === selectedBatch.id
              ? <CsvDuplicateNotice duplicate={registrationWarning.duplicate} periodLabel={periodLabel(registrationWarning.duplicate.period_id)}
                onConfirm={() => handleRegister(registrationWarning.duplicate.id)} onCancel={() => setRegistrationWarning(null)} />
              : <Button onClick={() => handleRegister()} disabled={!selectedPeriodOpen || (entries.length > 0 && registrationIssue !== null)}>
                {stagingWrite === 'register' ? '登録中...' : backgroundSelected ? '本登録を受け付ける' : recovery?.batchId === selectedBatch.id ? '本登録を再試行' : '本登録'}
              </Button>}
          </fieldset>}
          {registerError && <p role="alert" className="text-sm text-destructive">{registerError}</p>}
          <Button type="button" variant="outline" onClick={handleDiscard} disabled={writesDisabled || selectedJobActive || Boolean(requestForBatch)}>未登録バッチを破棄</Button>
        </>}
        {stagingStatus === 'ready' && legacyEntries.length > 0 && <fieldset disabled={writesDisabled} className="space-y-3 border-t pt-3">
          <h3 className="font-medium">会計期が未指定の既存取込</h3>
          <div className="space-y-1">
            <Label htmlFor="csv-legacy-period">既存取込の登録先</Label>
            <select id="csv-legacy-period" className="block rounded border bg-background px-2 py-1 text-sm"
              value={legacyPeriod?.id ?? ''} onChange={event => setLegacyPeriodId(event.target.value)}>
              <option value="" disabled>未確定の期を選択</option>
              {openPeriods.map(item => <option key={item.id} value={item.id}>{item.name}</option>)}
            </select>
          </div>
          <div className="flex flex-wrap items-center gap-2 text-sm">
            <Button type="button" variant="outline" size="sm" disabled={legacySelectedCount === legacyIds.length}
              onClick={() => { legacyAnchor.current = null; setLegacySelection(new Set(legacyIds)) }}>すべて選択</Button>
            <Button type="button" variant="outline" size="sm" disabled={legacySelectedCount === 0}
              onClick={() => { legacyAnchor.current = null; setLegacySelection(new Set()) }}>選択を解除</Button>
            <span role="status">{legacySelectedCount}件選択中 ／ 全{legacyIds.length}件（Shiftを押しながら選ぶと範囲選択）</span>
          </div>
          <ul className="max-h-56 space-y-1 overflow-auto text-sm">
            {legacyEntries.map((entry, index) => {
              const row = entry.rows[0]
              return <li key={row.id}><label className="flex gap-2">
                <input type="checkbox" checked={legacySelection.has(row.id)} onChange={event => {
                  const checked = event.target.checked
                  const anchor = (event.nativeEvent as MouseEvent | undefined)?.shiftKey ? legacyAnchor.current : null
                  legacyAnchor.current = index
                  setLegacySelection(previous => selectStagingRange(previous, legacyIds, index, checked, anchor))
                }} />
                <span>{row.raw_date ?? '日付不明'} ／ {entry.rows.length}行 ／ {row.raw_description || '摘要なし'}</span>
              </label></li>
            })}
          </ul>
          {legacyBlocked && <p role="status" className="text-sm">{ERROR_CODES.CSV_IMPORT_IN_PROGRESS.message}</p>}
          <div className="flex flex-wrap gap-2">
            <Button type="button" variant="outline" onClick={handleAdoptLegacy} disabled={!legacyPeriod || legacyBlocked || legacySelectedCount === 0}>
              選んだ期の取込バッチにまとめる
            </Button>
            <Button type="button" variant="destructive" onClick={handleDeleteLegacy} disabled={!legacyPeriod || legacyBlocked || legacySelectedCount === 0}>
              選択した既存取込を削除
            </Button>
          </div>
        </fieldset>}
      </section>

      <section className="min-w-0 space-y-4 rounded-lg border p-4">
        <h2 className="text-lg font-semibold">本登録結果</h2>
        {recovery && <div className="space-y-2 rounded border border-amber-300 p-3 text-sm" role="status">
          <p className="break-all">本登録結果を確認中です。取込バッチID <code>{recovery.batchId}</code></p>
          <Button variant="outline" type="button" disabled={recovering || stagingWrite !== null} onClick={handleRecover}>本登録結果を再取得</Button>
        </div>}
        {resultError && <p role="alert" className="text-sm text-destructive">{resultError}</p>}
        {stagingStatus === 'ready' && completed.length === 0 && !result && <p className="text-sm text-muted-foreground">確定済みの取込バッチはありません。</p>}
        {completed.length > 0 && <div className="space-y-2">
          <Label htmlFor="csv-completed-batch">表示する登録結果</Label>
          <select id="csv-completed-batch" className="block max-w-full rounded border bg-background px-2 py-1 text-sm" value={result?.id ?? ''}
            onChange={event => {
              const batch = completed.find(item => item.id === event.target.value)
              if (!batch) { setResult(null); setResultError(''); return }
              setTrackedBatchId(batch.id)
              try {
                showResult(confirmCsvImportResult(batch, { companyId: company.id, batchId: batch.id, periodId: batch.period_id }))
              } catch {
                setResult(null)
                setResultError('本登録結果を確認できませんでした。取込一覧を再読み込みしてください。')
              }
            }}>
            <option value="">登録結果を選択</option>
            {completed.map(batch => <option key={batch.id} value={batch.id}>
              {formatJournalTimestamp(batch.committed_at)} ／ {periodLabel(batch.period_id)} ／ {batch.registered_entry_count}件 ／ {batch.id}
            </option>)}
          </select>
        </div>}
        {result?.company_id === company.id && <CsvImportResult key={result.id} batch={result} companyName={company.name} periodName={periodLabel(result.period_id)} />}
      </section>
    </div>
  )
}
