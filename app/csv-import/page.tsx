'use client'

import { useState, useEffect, useCallback, useMemo, useRef } from 'react'
import { supabase } from '@/lib/supabase'
import { useCompany } from '@/contexts/CompanyContext'
import { assertActiveCompany } from '@/lib/company-guard'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import CsvUploader from '@/components/csv-import/CsvUploader'
import StagingTable from '@/components/csv-import/StagingTable'
import { fetchStagingRows, type StagingRow } from '@/lib/csv-import'
import { getStagingRegistrationIssue, groupStagingRows } from '@/lib/csv-import-groups'
import { useCurrentPeriod } from '@/contexts/FiscalPeriodContext'
import { useToast } from '@/lib/toast'
import { isAppError } from '@/lib/errors'
import { importStagingEntries } from '@/lib/journal-save'
import { createMappingRule } from '@/lib/mapping-rules'
import OpeningBalanceImpactNotice from '@/components/OpeningBalanceImpactNotice'
import PeriodClosedNotice from '@/components/PeriodClosedNotice'
import { isPeriodClosed } from '@/lib/period-close-state'
import type { Account as MasterAccount } from '@/lib/account-master'
import { createRequestGeneration } from '@/lib/company'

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
  const toast = useToast()
  const notifyError = toast.error
  const [accounts, setAccounts] = useState<Account[]>([])
  const [accountsStatus, setAccountsStatus] = useState<'loading' | 'ready' | 'error'>('loading')
  const [accountsRequest] = useState(createRequestGeneration)
  const [taxCodes, setTaxCodes] = useState<TaxCode[]>([])
  const [stagingRows, setStagingRows] = useState<StagingRow[]>([])
  const [stagingStatus, setStagingStatus] = useState<'loading' | 'ready' | 'error'>('loading')
  const [stagingRequest] = useState(createRequestGeneration)
  const [stagingWrite, setStagingWrite] = useState<'edit' | 'register' | null>(null)
  const writing = useRef(false)
  const [uploading, setUploading] = useState(false)
  const uploadInProgress = useRef(false)
  const [mappingRules, setMappingRules] = useState<MappingRule[]>([])
  const [registerError, setRegisterError] = useState('')
  const [registerReason, setRegisterReason] = useState('')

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
    } catch (error) {
      if (!accountsRequest.isCurrent(request)) return
      console.error(error)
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
    if (error) { console.error(error); return }
    setTaxCodes((data as TaxCode[]) ?? [])
  }, [])

  const fetchStaging = useCallback(async () => {
    const request = stagingRequest.next()
    try {
      const rows = await fetchStagingRows(company.id)
      if (!stagingRequest.isCurrent(request)) return
      setStagingRows(rows)
      setStagingStatus('ready')
    } catch (error) {
      if (!stagingRequest.isCurrent(request)) return
      console.error(error)
      setStagingStatus('error')
      notifyError('取込データを取得できませんでした')
    }
  }, [company.id, notifyError, stagingRequest])

  const fetchMappingRules = useCallback(async () => {
    const { data, error } = await supabase
      .from('mapping_rules')
      .select('id, keyword, account_id, priority')
      .eq('company_id', company.id)
      .order('priority', { ascending: false })
    if (error) { console.error(error); return }
    setMappingRules((data as MappingRule[]) ?? [])
  }, [company.id])

  useEffect(() => {
    fetchAccounts()
    fetchTaxCodes()
    fetchStaging()
    fetchMappingRules()
    return () => {
      accountsRequest.invalidate()
      stagingRequest.invalidate()
    }
  }, [accountsRequest, fetchAccounts, fetchTaxCodes, fetchStaging, fetchMappingRules, stagingRequest])

  const refreshStaging = () => {
    setStagingStatus('loading')
    return fetchStaging()
  }

  const handleUploadingChange = (value: boolean) => {
    uploadInProgress.current = value
    if (value) setAccountsStatus('loading')
    setUploading(value)
  }

  const entries = useMemo(() => groupStagingRows(stagingRows), [stagingRows])
  const registrationIssue = getStagingRegistrationIssue(entries)

  const runStagingWrite = async (kind: 'edit' | 'register', write: () => Promise<void>) => {
    if (closed || stagingStatus !== 'ready' || writing.current || uploadInProgress.current) return
    writing.current = true
    setStagingWrite(kind)

    try {
      await write()
    } finally {
      // 通信結果が不明なときも最新の状態を読み直す。
      await refreshStaging()
      writing.current = false
      setStagingWrite(null)
    }
  }

  const handleRegister = () => {
    if (registrationIssue !== null) return
    if (!period) { setRegisterError('現在の会計期間が設定されていません。'); return }
    void runStagingWrite('register', async () => {
      setRegisterError('')
      setRegisterReason('')
      try {
        // 表示順を使い、RPCのエラーの「n件目の仕訳」と画面を揃える。補助科目もRPCで反映する。
        const ids = entries.flatMap(entry => entry.rows.map(row => row.id))
        const count = await importStagingEntries(period.id, ids, company.id)
        toast.success(`${count}件の仕訳を登録しました。`)
      } catch (e) {
        console.error(e)
        setRegisterError('本登録に失敗しました。')
        setRegisterReason(isAppError(e) ? e.message : 'データベースとの通信に失敗しました。')
      }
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
    } catch (e) {
      console.error(e)
      toast.error(isAppError(e) ? e.message : 'ルールの追加に失敗しました')
    } finally {
      setAddingRule(false)
    }
  }

  const handleDeleteRule = async (id: string) => {
    try { assertActiveCompany(company.id) } catch (error) { toast.error(error instanceof Error ? error.message : '会社を確認してください'); return }
    const { error } = await supabase.from('mapping_rules').delete().eq('id', id)
      .eq('company_id', company.id)
    if (error) { console.error(error); return }
    fetchMappingRules()
  }

  const getAccountName = (accountId: string) => {
    const account = accounts.find((a) => a.id === accountId)
    return account ? `${account.code}：${account.name}` : accountId
  }

  // Only parent accounts for the rule selector
  const parentAccounts = accounts.filter((a) => a.parent_id === null)

  return (
    <div className="max-w-5xl mx-auto p-6 space-y-8">
      <h1 className="text-2xl font-bold">CSVインポート</h1>
      <OpeningBalanceImpactNotice companyId={company.id} periodId={period?.id ?? null} />
      <PeriodClosedNotice period={period} />

      {/* アップロードエリア */}
      {/* 入力無効化は案内のため。保存時はDBの年度ロックが最終防御となる。 */}
      <fieldset disabled={closed || stagingWrite !== null} className="min-w-0">
        <CsvUploader
          accounts={accounts}
          accountsStatus={accountsStatus}
          onUploaded={refreshStaging}
          onUploadFinished={fetchAccounts}
          onUploadingChange={handleUploadingChange}
          onMappingRuleCreated={fetchMappingRules}
        />
      </fieldset>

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

      {/* 確認・修正テーブル */}
      <section className="min-w-0 border rounded-lg p-4 space-y-4">
        <div className="flex items-center justify-between">
          <h2 className="text-lg font-semibold">
            取込データ確認{entries.length > 0 && `（${entries.length}件）`}
          </h2>
        </div>

        {stagingStatus === 'loading' && <p role="status" className="text-sm">取込データを読み込み中です</p>}
        {stagingStatus === 'error' && (
          <div className="flex flex-wrap items-center gap-3">
            <p role="alert" className="text-sm text-destructive">取込データを取得できませんでした。</p>
            <Button variant="outline" onClick={fetchStaging}>再読み込み</Button>
          </div>
        )}
        <fieldset disabled={closed || uploading || stagingWrite !== null || stagingStatus !== 'ready'} className="min-w-0">
          {(stagingStatus === 'ready' || entries.length > 0) && (
            <StagingTable
              entries={entries}
              accounts={accounts}
              taxCodes={taxCodes}
              onWrite={write => { void runStagingWrite('edit', write) }}
              onError={notifyError}
            />
          )}

          {entries.length > 0 && (
            <div className="pt-2">
              {registerError && (
                <div className="text-sm text-red-500 mb-3">{registerError}</div>
              )}
              {registerReason && (
                <p className="text-sm text-red-500 mb-3">{registerReason}</p>
              )}
              {stagingStatus === 'ready' && registrationIssue === 'missing-lines' && (
                <p role="alert" className="text-sm text-amber-700 mb-3">複合仕訳の明細が不足しています。</p>
              )}
              {stagingStatus === 'ready' && registrationIssue === 'missing-accounts' && (
                <p className="text-sm text-amber-600 mb-3">
                  単純仕訳は借方・貸方の両方、複合仕訳は金額のある側に科目を設定してください。
                </p>
              )}
              <Button onClick={handleRegister} disabled={registrationIssue !== null}>
                {stagingWrite === 'register' ? '登録中...' : '本登録'}
              </Button>
            </div>
          )}
        </fieldset>
      </section>
    </div>
  )
}
