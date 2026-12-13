'use client'

import { useCallback, useEffect, useRef, useState } from 'react'
import { assertActiveCompany } from './company-guard'
import { readCompanyEntryCycles, saveCompanyEntryCycle, type EntryCycleHistoryItem } from './entry-cycle-rpc'
import type { EntryCycleSetting } from './entry-cycle'
import { isAppError } from './errors'
import { useToast } from './toast'

type History =
  | { status: 'loading' }
  | { status: 'ready'; rows: EntryCycleHistoryItem[] }
  | { status: 'failed'; message: string; saved: boolean }

export function useEntryCycleSettings(companyId: string) {
  const toast = useToast()
  const revision = useRef(0)
  const working = useRef(false)
  const [history, setHistory] = useState<History>({ status: 'loading' })
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<{ message: string; date: boolean } | null>(null)

  const isCurrent = useCallback((request: number) => {
    if (request !== revision.current) return false
    try {
      assertActiveCompany(companyId)
      return true
    } catch {
      return false
    }
  }, [companyId])

  const fetchHistory = useCallback(async (request: number, saved: boolean) => {
    if (!isCurrent(request)) return
    setHistory({ status: 'loading' })
    try {
      const rows = await readCompanyEntryCycles(companyId)
      if (isCurrent(request)) setHistory({ status: 'ready', rows })
    } catch (error) {
      if (isCurrent(request)) setHistory({ status: 'failed', message: errorMessage(error), saved })
    }
  }, [companyId, isCurrent])

  useEffect(() => {
    const request = ++revision.current
    working.current = false
    void fetchHistory(request, false)
    return () => { ++revision.current }
  }, [fetchHistory])

  async function retryHistory() {
    if (working.current || history.status !== 'failed') return
    const request = revision.current
    working.current = true
    try {
      await fetchHistory(request, history.saved)
    } finally {
      if (request === revision.current) working.current = false
    }
  }

  async function save(setting: EntryCycleSetting) {
    if (working.current || history.status !== 'ready') return
    const request = revision.current
    if (!isCurrent(request)) return
    working.current = true
    setSaving(true)
    setSaveError(null)
    try {
      await saveCompanyEntryCycle(companyId, setting)
      if (!isCurrent(request)) return
      toast.success('処理サイクルを保存しました')
      await fetchHistory(request, true)
    } catch (error) {
      if (isCurrent(request)) {
        const code = isAppError(error) ? error.code : ''
        setSaveError({
          message: errorMessage(error),
          date: code === 'INVALID_ENTRY_CYCLE_EFFECTIVE_FROM'
            || code === 'ENTRY_CYCLE_EFFECTIVE_FROM_NOT_FUTURE'
            || code === 'ENTRY_CYCLE_EFFECTIVE_FROM_NOT_LATEST',
        })
      }
    } finally {
      if (isCurrent(request)) {
        working.current = false
        setSaving(false)
      }
    }
  }

  return { history, saving, saveError, clearSaveError: () => setSaveError(null), save, retryHistory }
}

function errorMessage(error: unknown) {
  return error instanceof Error ? error.message : '処理に失敗しました。再取得してください。'
}
