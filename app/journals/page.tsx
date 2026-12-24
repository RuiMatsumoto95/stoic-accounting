'use client'

import { useState, useEffect, useCallback, useRef, Suspense } from 'react'
import { useRouter, useSearchParams } from 'next/navigation'
import { supabase } from '@/lib/supabase'
import { useCompany } from '@/contexts/CompanyContext'
import { registerDirtyChecker } from '@/lib/company-dirty'
import { Button } from '@/components/ui/button'
import JournalForm, { JournalEntryWithLines } from '@/components/journals/JournalForm'
import type { JournalFormHandle } from '@/components/journals/JournalForm'
import JournalList from '@/components/journals/JournalList'
import type { JournalListHandle } from '@/components/journals/JournalList'
import InlineJournalForm from '@/components/journals/InlineJournalForm'
import type { InlineJournalFormHandle } from '@/components/journals/InlineJournalForm'
import { Account } from '@/components/journals/JournalLineRow'
import { useCurrentPeriod } from '@/contexts/FiscalPeriodContext'
import { useCompanyCsvImportJobs, useCsvImportPeriodInProgress } from '@/contexts/CsvImportJobsContext'
import { getTaxMethod, getAllTaxCodes, TaxMethod, TaxCode } from '@/lib/tax-codes'
import JournalSearch from '@/components/journals/JournalSearch'
import { EMPTY_SEARCH, journalBlankConditionLabels, journalSearchUrlParams, readJournalSearch, type SearchParams } from '@/lib/journal-search'
import JournalPrint from '@/components/journals/JournalPrint'
import { exportJournalsToCsv } from '@/lib/csv-export'
import type { PeriodAccount } from '@/lib/period-account-names'
import PrintButton from '@/components/print/PrintButton'
import PDFButton from '@/components/pdf/PDFButton'
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogFooter } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { useToast } from '@/lib/toast'
import { ERROR_CODES, isAppError } from '@/lib/errors'
import { useJournalEditSave } from '@/lib/use-journal-edit-save'
import { bulkDeleteJournalEntries, bulkUpdateJournalEntries } from '@/lib/journal-save'
import type { ReloadViewportRequest } from '@/lib/journal-paging'
import { readJournalEntries, readSavedJournalInputTimestamp } from '@/lib/journal-fetch'
import OpeningBalanceImpactNotice from '@/components/OpeningBalanceImpactNotice'
import PeriodClosedNotice from '@/components/PeriodClosedNotice'
import { isPeriodClosed } from '@/lib/period-close-state'
import { entryToInlineDraft, isSimpleEntry, type InlineDraft } from '@/lib/journal-duplicate'
import { applyJournalFetch, applySavedJournalInputTimestamp, classifyF5, commitEntry, isLatestFetch, shouldApplyReload } from '@/lib/journal-order'
import { journalLateEntrySummaryLabels, type JournalLateEntrySummary } from '@/lib/journal-late-entry'

type JournalOutput = {
  companyId: string
  periodId: string
  params: SearchParams
  entries: JournalEntryWithLines[]
  accounts: PeriodAccount[]
  accountName: string
  accountNamesNotice?: string
  accountNamesDigest: string
  lateEntrySummary?: JournalLateEntrySummary
}

function JournalsContent() {
  const company = useCompany()
  const { period } = useCurrentPeriod()
  const closed = isPeriodClosed(period)
  const saveJournalEdit = useJournalEditSave(company.id, closed, period?.id)
  const csvImportInProgress = useCsvImportPeriodInProgress(period?.id)
  const { failed: csvImportStatusFailed } = useCompanyCsvImportJobs()
  const router = useRouter()
  const searchParamsUrl = useSearchParams()
  const toast = useToast()

  const inlineFormRef = useRef<InlineJournalFormHandle>(null)
  const journalFormRef = useRef<JournalFormHandle>(null)
  const journalListRef = useRef<JournalListHandle>(null)

  const latestFetchSeq = useRef(0)
  const activeFetchesRef = useRef(new Set<number>())
  const reloadRef = useRef<() => void>(() => {})
  const pendingIdsRef = useRef(new Set<string>())
  const batchWritePendingRef = useRef(false)
  const [pendingWrites, setPendingWrites] = useState(0)
  const refreshAfterWriteRef = useRef<(companyId: string, periodId?: string) => Promise<boolean>>(async () => false)
  const scopeRef = useRef({ companyId: company.id, periodId: period?.id })
  scopeRef.current = { companyId: company.id, periodId: period?.id }
  const [lastPageRequest, setLastPageRequest] = useState(0)

  const [accounts, setAccounts] = useState<Account[]>([])
  const [allTaxCodes, setAllTaxCodes] = useState<TaxCode[]>([])
  const [taxMethod, setTaxMethod] = useState<TaxMethod>('EXEMPT')
  const [listState, setListState] = useState<{
    companyId: string
    periodId?: string
    entries: JournalEntryWithLines[]
    reloadViewportRequest: ReloadViewportRequest | null
    output: JournalOutput | null
    fetching: boolean
    fetchError: string | null
  }>({ companyId: company.id, periodId: period?.id, entries: [], reloadViewportRequest: null, output: null, fetching: false, fetchError: null })
  const { output, fetching } = listState
  const ownList = listState.companyId === company.id && listState.periodId === period?.id
  const entries = ownList ? listState.entries : []
  const reloadViewportRequest = ownList ? listState.reloadViewportRequest : null
  const fetchError = ownList ? listState.fetchError : null
  const setEntries = (update: (current: JournalEntryWithLines[]) => JournalEntryWithLines[]) => {
    setListState(current => current.companyId === company.id && current.periodId === period?.id
      ? { ...current, entries: update(current.entries) }
      : current)
  }
  const [showForm, setShowForm] = useState(false)
  const showFormRef = useRef(showForm)
  showFormRef.current = showForm
  const [editTarget, setEditTarget] = useState<JournalEntryWithLines | null>(null)
  const [duplicateSource, setDuplicateSource] = useState<JournalEntryWithLines | null>(null)
  const [duplicateRequest, setDuplicateRequest] = useState<{ seq: number; draft: InlineDraft } | null>(null)
  const duplicateSeqRef = useRef(0)
  const [loading, setLoading] = useState(true)
  const [searchParams, setSearchParams] = useState(() => readJournalSearch(searchParamsUrl))
  const requestedParamsRef = useRef(searchParams)
  const [descriptionSuggestions, setDescriptionSuggestions] = useState<string[]>([])
  const [deleteTargetId, setDeleteTargetId] = useState<string | null>(null)
  const [selectedIds, setSelectedIds] = useState<Set<string>>(new Set())
  const [bulkDeleteDialogOpen, setBulkDeleteDialogOpen] = useState(false)
  const [bulkEditDialogOpen, setBulkEditDialogOpen] = useState(false)
  const [bulkDate, setBulkDate] = useState('')
  const [bulkDescription, setBulkDescription] = useState('')
  const [changeDateFlag, setChangeDateFlag] = useState(false)
  const [changeDescriptionFlag, setChangeDescriptionFlag] = useState(false)

  useEffect(() => registerDirtyChecker(() =>
    (journalListRef.current?.isEditing() ?? false) || pendingIdsRef.current.size > 0 ||
    batchWritePendingRef.current ||
    (bulkEditDialogOpen && (changeDateFlag || changeDescriptionFlag)),
  ), [bulkEditDialogOpen, changeDateFlag, changeDescriptionFlag])

  const fetchAccounts = useCallback(async () => {
    const { data, error } = await supabase
      .from('accounts')
      .select('id, code, name, type, parent_id, default_tax_code, account_aliases(id, account_id, alias, normalized_alias, alias_type, sort_order)')
      .eq('company_id', company.id)
      .order('code', { ascending: true })
    if (error) { console.error(error); return }
    setAccounts(data ?? [])
  }, [company.id])

  const fetchDescriptionSuggestions = useCallback(async () => {
    const { data, error } = await supabase
      .from('journal_entries')
      .select('description')
      .eq('company_id', company.id)
    if (error) { console.error(error); return }
    const countMap = new Map<string, number>()
    for (const row of data ?? []) {
      const d = (row.description as string | null)?.trim()
      if (!d) continue
      countMap.set(d, (countMap.get(d) ?? 0) + 1)
    }
    const suggestions = [...countMap.entries()]
      .sort((a, b) => b[1] - a[1])
      .slice(0, 50)
      .map(([d]) => d)
    setDescriptionSuggestions(suggestions)
  }, [company.id])

  async function fetchEntries(params: SearchParams, {
    showLoading = true, keepOrder = false, reload = false,
  }: { showLoading?: boolean; keepOrder?: boolean; reload?: boolean } = {}) {
    if (!period) { setLoading(false); return false }
    const seq = ++latestFetchSeq.current
    const { id: periodId } = period
    const companyId = company.id
    const isCurrentRequest = () => isLatestFetch(seq, latestFetchSeq.current)
      && scopeRef.current.companyId === companyId && scopeRef.current.periodId === periodId
    activeFetchesRef.current.add(seq)
    setListState(current => current.companyId === companyId && current.periodId === periodId
      ? { ...current, fetching: true }
      : { companyId, periodId, entries: [], reloadViewportRequest: null, output: null, fetching: true, fetchError: null })
    if (showLoading) setLoading(true)
    try {
      const result = await readJournalEntries(periodId, params, companyId)
      if (!isCurrentRequest()) return false
      if (!result.ok) {
        console.error('仕訳の取得に失敗しました', isAppError(result.error) ? result.error.code : ERROR_CODES.DB_QUERY_FAILED.code)
        const reason = result.error instanceof Error ? result.error.message : '保存済みの仕訳を読み込めませんでした。'
        setListState(current => ({ ...current, fetchError: reason }))
        return false
      }
      const list = journalListRef.current
      const latestSeq = latestFetchSeq.current
      if (reload && (!list || !shouldApplyReload({
        seq, latestSeq, editing: list.isEditing(), formOpen: showFormRef.current, pendingFocus: list.hasPendingFocus(),
      }))) return false
      // 取得中の移動と保存中の仮行を尊重する。確定一覧にはDBから届いた行だけを入れる。
      const viewport = reload && list ? list.captureViewport() : null
      const keepIds = new Set(pendingIdsRef.current)
      const output = {
        companyId, periodId, params, entries: result.entries, accounts: result.accounts,
        accountName: result.accountName, lateEntrySummary: result.lateEntrySummary,
        accountNamesNotice: result.accountNamesNotice, accountNamesDigest: result.accountNamesDigest,
      }
      setListState(current => ({
        companyId,
        periodId,
        entries: applyJournalFetch(current.entries, result, { seq, latestSeq, keepIds, keepOrder }),
        reloadViewportRequest: viewport ? { seq, viewport } : null,
        output,
        fetching: false,
        fetchError: null,
      }))
      setSelectedIds(current => {
        if (current.size === 0) return current
        const retained = new Set(result.entries.filter(entry => current.has(entry.id)).map(entry => entry.id))
        return retained.size === current.size ? current : retained
      })
      return true
    } finally {
      activeFetchesRef.current.delete(seq)
      if (isCurrentRequest()) {
        setListState(current => current.fetching ? { ...current, fetching: false } : current)
        setLoading(false)
      }
    }
  }

  useEffect(() => {
    fetchAccounts()
    fetchDescriptionSuggestions()
    Promise.all([getTaxMethod(company.id), getAllTaxCodes()])
      .then(([method, codes]) => { setTaxMethod(method); setAllTaxCodes(codes) })
      .catch(console.error)
  }, [fetchAccounts, fetchDescriptionSuggestions, company.id, company.tax_method])

  useEffect(() => {
    void fetchEntries(requestedParamsRef.current)
  }, [company.id, period?.id, period?.closed_at]) // eslint-disable-line react-hooks/exhaustive-deps

  refreshAfterWriteRef.current = (companyId, periodId) => {
    if (company.id !== companyId || period?.id !== periodId) return Promise.resolve(false)
    return fetchEntries(requestedParamsRef.current, { showLoading: false, keepOrder: true })
  }

  const handleSearch = async (params: SearchParams) => {
    requestedParamsRef.current = params
    setSearchParams(params)
    const qs = journalSearchUrlParams(params).toString()
    router.replace(qs ? `/journals?${qs}` : '/journals', { scroll: false })
    const applied = await fetchEntries(params)
    if (!applied) return
    setTimeout(() => {
      if (!showFormRef.current && !journalListRef.current?.isEditing()) {
        journalListRef.current?.focusFirstDebitCell()
      }
    }, 0)
  }

  const handleClear = () => {
    requestedParamsRef.current = EMPTY_SEARCH
    setSearchParams(EMPTY_SEARCH)
    router.replace('/journals', { scroll: false })
    void fetchEntries(EMPTY_SEARCH)
  }

  function mergeDescriptionSuggestion(prev: string[], text: string): string[] {
    const trimmed = text.trim()
    if (!trimmed) return prev
    return [trimmed, ...prev.filter(s => s !== trimmed)].slice(0, 50)
  }

  // 楽観的更新（新規仕訳）
  const refreshInputTimestamp = async (entryId: string, periodId: string) => {
    setEntries(current => current.map(entry => entry.id === entryId && entry.created_at === undefined
      ? { ...entry, inputTimestampStatus: 'loading' } : entry))
    const result = await readSavedJournalInputTimestamp(company.id, periodId, entryId)
    setEntries(current => applySavedJournalInputTimestamp(current, entryId, result))
  }

  const handleNewAdd = (entry: JournalEntryWithLines) => {
    pendingIdsRef.current.add(entry.id)
    setEntries(prev => [...prev, entry])
    setLastPageRequest(request => request + 1)
  }
  const handleNewCommit = (tempId: string, realEntry: JournalEntryWithLines) => {
    pendingIdsRef.current.delete(tempId)
    setEntries(prev => commitEntry(prev, tempId, { ...realEntry, inputTimestampStatus: 'loading' }))
    setDescriptionSuggestions(prev => mergeDescriptionSuggestion(prev, realEntry.description))
    if (period) void refreshInputTimestamp(realEntry.id, period.id)
    void refreshAfterWriteRef.current(company.id, period?.id)
  }
  const handleNewRollback = (tempId: string) => {
    pendingIdsRef.current.delete(tempId)
    setEntries(prev => prev.filter(e => e.id !== tempId))
  }

  // 編集保存
  const handleEditSave = (savedEntry: JournalEntryWithLines) => {
    setShowForm(false)
    setEditTarget(null)
    setDuplicateSource(null)
    setEntries(prev => prev.map(e => e.id === savedEntry.id ? savedEntry : e))
    setDescriptionSuggestions(prev => mergeDescriptionSuggestion(prev, savedEntry.description))
    void refreshAfterWriteRef.current(company.id, period?.id)
  }

  const handleCancel = () => {
    setShowForm(false)
    setEditTarget(null)
    setDuplicateSource(null)
  }

  const handleDuplicate = (entry: JournalEntryWithLines) => {
    if (closed) { toast.error(ERROR_CODES.PERIOD_CLOSED.message); return }
    if (isSimpleEntry(entry)) {
      let draft: InlineDraft
      try {
        draft = entryToInlineDraft(entry, accounts)
      } catch (e) {
        toast.error(e instanceof Error ? e.message : '仕訳の複製に失敗しました。')
        return
      }
      setSelectedIds(new Set())
      setShowForm(false)
      setEditTarget(null)
      setDuplicateSource(null)
      setDuplicateRequest({ seq: ++duplicateSeqRef.current, draft })
      return
    }
    setDuplicateRequest(null)
    setSelectedIds(new Set())
    setEditTarget(null)
    setDuplicateSource(entry)
    setShowForm(true)
    window.scrollTo({ top: 0, behavior: 'smooth' })
  }

  const handleDuplicateApplied = useCallback((seq: number) => {
    setDuplicateRequest(cur => cur?.seq === seq ? null : cur)
  }, [])

  const handleDuplicateSubmitted = () => {
    setShowForm(false)
    setEditTarget(null)
    setDuplicateSource(null)
  }

  const handleDelete = (entry: JournalEntryWithLines) => {
    if (closed) { toast.error(ERROR_CODES.PERIOD_CLOSED.message); return }
    if (entry.is_opening_balance) {
      toast.error(ERROR_CODES.OPENING_BALANCE_EDIT_FORBIDDEN.message)
      return
    }
    setDeleteTargetId(entry.id)
  }

  const executeDelete = async () => {
    if (closed) { toast.error(ERROR_CODES.PERIOD_CLOSED.message); return }
    if (!deleteTargetId || batchWritePendingRef.current) return
    const id = deleteTargetId
    batchWritePendingRef.current = true
    setPendingWrites(count => count + 1)
    setDeleteTargetId(null)
    try {
      await bulkDeleteJournalEntries(company.id, [id])
      setEntries(prev => prev.filter(e => e.id !== id))
      toast.success('仕訳を削除しました')
      await refreshAfterWriteRef.current(company.id, period?.id)
    } catch (e) {
      console.error(e)
      if (isAppError(e)) {
        toast.error(e.message)
      } else {
        toast.error('削除に失敗しました')
      }
    } finally {
      batchWritePendingRef.current = false
      setPendingWrites(count => count - 1)
    }
  }

  const handleToggleSelect = (entryId: string) => {
    setSelectedIds(prev => {
      const next = new Set(prev)
      if (next.has(entryId)) next.delete(entryId)
      else next.add(entryId)
      return next
    })
  }

  const handleToggleAll = (entryIds: string[]) => {
    setSelectedIds(prev => {
      const allSelected = entryIds.length > 0 && entryIds.every(id => prev.has(id))
      const next = new Set(prev)
      if (allSelected) {
        for (const id of entryIds) next.delete(id)
      } else {
        for (const id of entryIds) next.add(id)
      }
      return next
    })
  }

  const executeBulkDelete = async () => {
    if (closed) { toast.error(ERROR_CODES.PERIOD_CLOSED.message); return }
    if (selectedIds.size === 0 || batchWritePendingRef.current) return
    batchWritePendingRef.current = true
    setPendingWrites(count => count + 1)
    setBulkDeleteDialogOpen(false)
    try {
      const ids = [...selectedIds]
      await bulkDeleteJournalEntries(company.id, ids)
      setEntries(prev => prev.filter(e => !selectedIds.has(e.id)))
      setSelectedIds(new Set())
      toast.success(`${ids.length}件の仕訳を削除しました`)
      await refreshAfterWriteRef.current(company.id, period?.id)
    } catch (e) {
      console.error(e)
      toast.error(isAppError(e) ? e.message : '削除に失敗しました')
    } finally {
      batchWritePendingRef.current = false
      setPendingWrites(count => count - 1)
    }
  }

  const executeBulkEdit = async () => {
    if (closed) { toast.error(ERROR_CODES.PERIOD_CLOSED.message); return }
    if (selectedIds.size === 0 || batchWritePendingRef.current) return
    if (!changeDateFlag && !changeDescriptionFlag) return
    if (changeDateFlag) {
      if (!bulkDate) {
        toast.error('日付を入力してください')
        return
      }
      if (period && (bulkDate < period.start_date || bulkDate > period.end_date)) {
        toast.error('会計期間外の日付です')
        return
      }
    }
    batchWritePendingRef.current = true
    setPendingWrites(count => count + 1)
    setBulkEditDialogOpen(false)
    try {
      const ids = [...selectedIds]
      await bulkUpdateJournalEntries({
        companyId: company.id,
        entryIds: ids,
        date: changeDateFlag ? bulkDate : undefined,
        description: changeDescriptionFlag ? bulkDescription : undefined,
      })
      setEntries(prev => prev.map(e => {
        if (!selectedIds.has(e.id)) return e
        return {
          ...e,
          ...(changeDateFlag ? { date: bulkDate } : {}),
          ...(changeDescriptionFlag ? { description: bulkDescription } : {}),
        }
      }))
      setSelectedIds(new Set())
      toast.success(`${ids.length}件の仕訳を更新しました`)
      await refreshAfterWriteRef.current(company.id, period?.id)
    } catch (e) {
      console.error(e)
      toast.error(isAppError(e) && e.code !== 'DB_QUERY_FAILED' ? e.message : '更新に失敗しました')
    } finally {
      batchWritePendingRef.current = false
      setPendingWrites(count => count - 1)
    }
  }

  const handleInlineEditSave = async (updated: JournalEntryWithLines, referenceNumber: number | null): Promise<boolean> => {
    setPendingWrites(count => count + 1)
    try {
      const saved = await saveJournalEdit({
        entryId: updated.id,
        isOpeningBalance: updated.is_opening_balance,
        date: updated.date,
        description: updated.description,
        referenceNumber,
        supplement: updated.supplement ?? '',
        lines: updated.journal_lines.map(l => ({
          side: l.side,
          account_id: l.account_id,
          amount: l.amount,
          tax_code: l.tax_code,
        })),
      })
      if (!saved) return false

      await refreshAfterWriteRef.current(company.id, period?.id)
      setDescriptionSuggestions(prev => mergeDescriptionSuggestion(prev, updated.description))
      return true
    } finally {
      setPendingWrites(count => count - 1)
    }
  }

  const handleInlineEditStart = () => {
    setShowForm(false)
  }

  const handleInlineEditEnd = () => {
    // 現状は何もしない
  }

  // ショートカットのeffectから、実行時点の検索条件・期間を参照する。
  reloadRef.current = () => { void fetchEntries(requestedParamsRef.current, { showLoading: false, reload: true }) }

  useEffect(() => {
    const handleF5 = (e: KeyboardEvent) => {
      if (e.key !== 'F5' || e.ctrlKey || e.shiftKey || e.altKey || e.metaKey) return
      // 子のIME処理がstopPropagationしても再読み込みを防ぐため、F5だけcaptureで受ける。
      e.preventDefault()
      if (classifyF5(e, {
        editing: journalListRef.current?.isEditing() ?? false,
        formOpen: showFormRef.current,
        busy: activeFetchesRef.current.size > 0,
      }) === 'reload') reloadRef.current()
    }
    const handleKeyDown = (e: KeyboardEvent) => {
      // ショートカット一覧
      // F5: 日付順で再取得し、画面上のセル位置を保つ
      // Ctrl+Shift+E: 横並びフォームの日付欄にフォーカス
      // Ctrl+Shift+L: 借方行追加
      // Ctrl+Shift+R: 貸方行追加
      // Ctrl+Shift+S: 保存
      // Ctrl+↑: 一覧の先頭へ
      // Ctrl+↓: 一覧の末尾へ（InlineJournalFormにフォーカス）
      if (e.isComposing) return
      if (e.repeat) return

      const isCtrlShift = e.ctrlKey && e.shiftKey
      if (closed && isCtrlShift && ['E', 'L', 'R', 'S'].includes(e.key)) { e.preventDefault(); return }

      if (isCtrlShift && e.key === 'E') {
        e.preventDefault()
        if (!showForm) {
          inlineFormRef.current?.focusDate()
        }
      }

      if (isCtrlShift && e.key === 'L') {
        e.preventDefault()
        if (!showForm) {
          inlineFormRef.current?.addDebit()
        }
      }

      if (isCtrlShift && e.key === 'R') {
        e.preventDefault()
        if (!showForm) {
          inlineFormRef.current?.addCredit()
        }
      }

      if (isCtrlShift && e.key === 'S') {
        e.preventDefault()
        if (showForm) {
          journalFormRef.current?.submit()
        } else {
          inlineFormRef.current?.submit()
        }
      }

      if (e.ctrlKey && !e.shiftKey && e.key === 'ArrowUp') {
        e.preventDefault()
        journalListRef.current?.goToFirstPage()
      }

      if (e.ctrlKey && !e.shiftKey && e.key === 'ArrowDown') {
        e.preventDefault()
        if (!showForm) {
          journalListRef.current?.goToLastPage()
          setTimeout(() => inlineFormRef.current?.focusDate(), 100)
        }
      }
    }

    window.addEventListener('keydown', handleF5, true)
    window.addEventListener('keydown', handleKeyDown)
    return () => {
      window.removeEventListener('keydown', handleF5, true)
      window.removeEventListener('keydown', handleKeyDown)
    }
  }, [showForm, closed])

  const outputReady = output && output.companyId === company.id && output.periodId === period?.id
    && output.params === searchParams && !fetching && !fetchError && pendingWrites === 0 && pendingIdsRef.current.size === 0
  const confirmed = outputReady ? output : null
  const allResultsSelected = entries.every(entry => entry.is_opening_balance || entry.referenceNumberPending || selectedIds.has(entry.id))

  const buildPrintConditions = ({ params, accountName, lateEntrySummary, accountNamesNotice }: JournalOutput): string => {
    const parts: string[] = []
    if (params.dateFrom || params.dateTo) {
      const from = params.dateFrom.replaceAll('-', '/')
      const to = params.dateTo.replaceAll('-', '/')
      parts.push(`期間: ${from}〜${to}`)
    }
    if (params.keyword) parts.push(`摘要: ${params.keyword}`)
    parts.push(...journalBlankConditionLabels(params))
    if (accountName) parts.push(`科目: ${accountName}`)
    if (params.amountMin || params.amountMax) parts.push(`金額: ${params.amountMin}〜${params.amountMax}`)
    if (lateEntrySummary) parts.push('処理期限後の入力', ...journalLateEntrySummaryLabels(lateEntrySummary))
    if (accountNamesNotice) parts.push(accountNamesNotice)
    return parts.join('　')
  }

  return (
    // 一覧が画面の残りの高さを使い、その中でスクロールする。57pxは上部ナビゲーションの高さ（下線を含む）。
    <div className="mx-auto flex h-[calc(100dvh-57px)] flex-col px-2 py-3 lg:px-6 print:block print:h-auto [&>*]:shrink-0">
      <datalist id="desc-suggestions">
        {descriptionSuggestions.map(s => <option key={s} value={s} />)}
      </datalist>
      <JournalPrint
        data={confirmed ? { ...confirmed, conditions: buildPrintConditions(confirmed) } : null}
        periodName={period?.name ?? ''}
        taxCodes={allTaxCodes}
      />

      {/* 画面表示用ヘッダー（印刷時は非表示） */}
      <div className="flex items-center justify-between mb-3 no-print">
        <h1 className="text-2xl font-bold">仕訳日記帳</h1>
        <div className="flex items-center gap-2">
          <PrintButton disabled={!confirmed} />
          <PDFButton
            disabled={!confirmed}
            href={confirmed ? `/api/pdf/journal?${new URLSearchParams([['periodId', confirmed.periodId], ['accountNamesDigest', confirmed.accountNamesDigest], ...journalSearchUrlParams(confirmed.params)])}` : ''}
            filename={`仕訳日記帳_${period?.name ?? ''}.pdf`}
          />
        </div>
      </div>

      <div className="mb-4 empty:hidden no-print"><OpeningBalanceImpactNotice companyId={company.id} periodId={period?.id ?? null} /></div>
      <div className="mb-4 empty:hidden no-print"><PeriodClosedNotice period={period} /></div>
      {csvImportInProgress && <p role="status" className="mb-3 text-sm no-print">{ERROR_CODES.CSV_IMPORT_IN_PROGRESS.message}</p>}
      {csvImportStatusFailed && <p role="alert" className="mb-3 text-sm no-print">CSV本登録の受付状況を取得できませんでした。再取得します。</p>}
      {showForm && (
        <div className="no-print">
          <JournalForm
            ref={journalFormRef}
            accounts={accounts}
            editTarget={editTarget}
            duplicateSource={duplicateSource}
            onNewAdd={handleNewAdd}
            onNewCommit={handleNewCommit}
            onNewRollback={handleNewRollback}
            onEditSave={handleEditSave}
            onDuplicateSubmitted={handleDuplicateSubmitted}
            onCancel={handleCancel}
          />
        </div>
      )}

      <div className="no-print">
        <JournalSearch
          accounts={ownList ? output?.accounts ?? accounts : accounts}
          params={searchParams}
          onExportCsv={confirmed && (confirmed.entries.length > 0 || confirmed.lateEntrySummary)
            ? () => {
              if (confirmed.accountNamesNotice) exportJournalsToCsv(confirmed.entries, confirmed.accounts, Boolean(confirmed.lateEntrySummary), confirmed.accountNamesNotice)
              else if (confirmed.lateEntrySummary) exportJournalsToCsv(confirmed.entries, confirmed.accounts, true)
              else exportJournalsToCsv(confirmed.entries, confirmed.accounts)
            }
            : undefined}
          onSearch={handleSearch}
          onClear={handleClear}
        />
        {ownList && output?.accountNamesNotice && <p role="status" className="mb-3 text-sm">{output.accountNamesNotice}</p>}
        {confirmed?.lateEntrySummary && (
          <p role="status" className="mb-3 text-sm">
            {journalLateEntrySummaryLabels(confirmed.lateEntrySummary).join('／')}
          </p>
        )}
      </div>

      {selectedIds.size > 0 && !showForm && (
        <div className="no-print flex items-center gap-3 py-2 px-3 bg-muted rounded mb-2 text-sm">
          <span>{selectedIds.size}件選択中{allResultsSelected && '（検索結果の全件）'}</span>
          <Button size="sm" variant="outline" disabled={closed} onClick={() => setBulkEditDialogOpen(true)}>
            日付・摘要を変更
          </Button>
          <Button size="sm" variant="destructive" disabled={closed} onClick={() => setBulkDeleteDialogOpen(true)}>
            削除
          </Button>
          <Button size="sm" variant="ghost" onClick={() => setSelectedIds(new Set())}>
            ×選択解除
          </Button>
        </div>
      )}

      {loading && <p className="no-print text-muted-foreground text-sm">読み込み中...</p>}
      {fetchError && (
        <div role="alert" className="no-print mb-2 flex items-center gap-3 text-sm">
          <span>仕訳の取得に失敗しました。{fetchError}</span>
          <Button size="sm" variant="outline" disabled={fetching} onClick={() => void fetchEntries(requestedParamsRef.current)}>再取得</Button>
        </div>
      )}
      <div className="flex min-h-[26rem] flex-1 flex-col no-print">
        <JournalList
          readOnly={closed}
          ref={journalListRef}
          entries={entries}
          lastPageRequest={lastPageRequest}
          reloadViewportRequest={reloadViewportRequest}
          accounts={accounts}
          displayAccounts={ownList ? output?.accounts : undefined}
          allTaxCodes={allTaxCodes}
          taxMethod={taxMethod}
          onDelete={handleDelete}
          onDuplicate={handleDuplicate}
          onRetryInputTimestamp={entryId => { if (period) void refreshInputTimestamp(entryId, period.id) }}
          showInlineForm={!showForm}
          showForm={showForm}
          onInlineEditSave={handleInlineEditSave}
          onInlineEditStart={handleInlineEditStart}
          onInlineEditEnd={handleInlineEditEnd}
          selectedIds={selectedIds}
          onToggleSelect={handleToggleSelect}
          onToggleAll={handleToggleAll}
          onNavigateToInlineForm={() => {
            if (!showForm) inlineFormRef.current?.focusDate()
          }}
          inlineFormRows={
            <InlineJournalForm
              ref={inlineFormRef}
              duplicateRequest={duplicateRequest}
              onDuplicateApplied={handleDuplicateApplied}
              accounts={accounts}
              allTaxCodes={allTaxCodes}
              taxMethod={taxMethod}
              onNewAdd={handleNewAdd}
              onNewCommit={handleNewCommit}
              onNewRollback={handleNewRollback}
              onNavigateUp={col => journalListRef.current?.focusLastEntryCell(col)}
            />
          }
        />
      </div>

      <Dialog open={deleteTargetId !== null} onOpenChange={(open) => { if (!open) setDeleteTargetId(null) }}>
        <DialogContent className="no-print">
          <DialogHeader>
            <DialogTitle>仕訳の削除</DialogTitle>
          </DialogHeader>
          <p className="text-sm">この仕訳を削除しますか？この操作は取り消せません。</p>
          <DialogFooter>
            <Button variant="outline" onClick={() => setDeleteTargetId(null)}>キャンセル</Button>
            <Button variant="destructive" disabled={closed} onClick={executeDelete}>削除する</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog open={bulkDeleteDialogOpen} onOpenChange={setBulkDeleteDialogOpen}>
        <DialogContent className="no-print">
          <DialogHeader>
            <DialogTitle>一括削除</DialogTitle>
          </DialogHeader>
          <p className="text-sm">{selectedIds.size}件の仕訳を削除します。この操作は取り消せません。</p>
          <DialogFooter>
            <Button variant="outline" onClick={() => setBulkDeleteDialogOpen(false)}>キャンセル</Button>
            <Button variant="destructive" disabled={closed} onClick={executeBulkDelete}>削除する</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog open={bulkEditDialogOpen} onOpenChange={setBulkEditDialogOpen}>
        <DialogContent className="no-print">
          <DialogHeader>
            <DialogTitle>一括変更（{selectedIds.size}件）</DialogTitle>
          </DialogHeader>
          <div className="space-y-4 py-2">
            <div className="flex items-start gap-3">
              <input
                type="checkbox"
                id="changeDateFlag"
                disabled={closed}
                checked={changeDateFlag}
                onChange={e => setChangeDateFlag(e.target.checked)}
                className="mt-1"
              />
              <div className="flex-1 space-y-1">
                <Label htmlFor="bulkDate" className={!changeDateFlag ? 'text-muted-foreground' : ''}>日付</Label>
                <Input
                  id="bulkDate"
                  type="date"
                  value={bulkDate}
                  onChange={e => setBulkDate(e.target.value)}
                  disabled={closed || !changeDateFlag}
                />
              </div>
            </div>
            <div className="flex items-start gap-3">
              <input
                type="checkbox"
                id="changeDescriptionFlag"
                disabled={closed}
                checked={changeDescriptionFlag}
                onChange={e => setChangeDescriptionFlag(e.target.checked)}
                className="mt-1"
              />
              <div className="flex-1 space-y-1">
                <Label htmlFor="bulkDescription" className={!changeDescriptionFlag ? 'text-muted-foreground' : ''}>摘要</Label>
                <Input
                  id="bulkDescription"
                  type="text"
                  value={bulkDescription}
                  onChange={e => setBulkDescription(e.target.value)}
                  disabled={closed || !changeDescriptionFlag}
                />
              </div>
            </div>
          </div>
          <DialogFooter>
            <Button variant="outline" onClick={() => setBulkEditDialogOpen(false)}>キャンセル</Button>
            <Button
              onClick={executeBulkEdit}
              disabled={closed || (!changeDateFlag && !changeDescriptionFlag)}
            >
              変更する
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  )
}

export default function JournalsPage() {
  return (
    <Suspense fallback={<div className="mx-auto px-2 py-6 lg:px-6"><p className="text-muted-foreground text-sm">読み込み中...</p></div>}>
      <JournalsContent />
    </Suspense>
  )
}
