'use client'

import { useEffect, useState } from 'react'
import { useCompany } from '@/contexts/CompanyContext'
import { useCurrentPeriod } from '@/contexts/FiscalPeriodContext'
import LedgerTable from '@/components/ledger/LedgerTable'
import { Label } from '@/components/ui/label'
import PrintButton from '@/components/print/PrintButton'
import PDFButton from '@/components/pdf/PDFButton'
import { fetchAccountMaster } from '@/lib/account-master'
import type { AccountWithAliases } from '@/lib/account-search'
import { createRequestGeneration } from '@/lib/company'
import type { FiscalPeriod } from '@/lib/fiscal-period'
import { readLedgerCounterparts, type LedgerCounterparts } from '@/lib/ledger-counterparts'
import { getLedgerReport, type LedgerReport } from '@/lib/reports/ledger'
import { getSubsidiaryLedgerReport, type SubsidiaryLedgerReport } from '@/lib/reports/subsidiary-ledger'
import { getAllTaxCodes, getTaxMethod, type TaxCode, type TaxMethod } from '@/lib/tax-codes'

type Props = { kind: 'ledger' | 'subsidiary' }
type ReportData = { report: LedgerReport | SubsidiaryLedgerReport; counterparts: LedgerCounterparts }

export default function LedgerPage({ kind }: Props) {
  const company = useCompany()
  const { period } = useCurrentPeriod()
  const title = kind === 'ledger' ? '総勘定元帳' : '補助元帳'
  if (!period) return <div className="mx-auto max-w-5xl p-6"><h1 className="text-2xl font-bold">{title}</h1></div>
  return <LedgerForPeriod key={company.id + ':' + period.id} kind={kind} companyId={company.id} period={period} title={title} />
}

function LedgerForPeriod({ kind, companyId, period, title }: Props & { companyId: string; period: FiscalPeriod; title: string }) {
  const [master, setMaster] = useState<{ accounts: AccountWithAliases[]; taxCodes: TaxCode[]; taxMethod: TaxMethod } | null>(null)
  const [masterError, setMasterError] = useState('')
  const [selected, setSelected] = useState('')
  const [data, setData] = useState<ReportData | null>(null)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const [editBusy, setEditBusy] = useState(false)
  const [request] = useState(createRequestGeneration)
  const selectedAccount = master?.accounts.find(account => account.id === selected)
  const subsidiary = kind === 'subsidiary'
  const accountTitle = subsidiary ? '補助科目' : '勘定科目'

  useEffect(() => {
    let current = true
    void Promise.all([fetchAccountMaster(companyId), getAllTaxCodes(), getTaxMethod(companyId)]).then(([accounts, taxCodes, taxMethod]) => {
      if (!current) return
      const searchAccounts = accounts.map(account => ({
        ...account,
        account_aliases: account.account_aliases.map(alias => ({ ...alias, account_id: account.id })),
      })).sort((a, b) => a.code.localeCompare(b.code, 'ja'))
      setMaster({ accounts: searchAccounts, taxCodes, taxMethod })
    }).catch(() => {
      if (current) setMasterError('科目・税区分を取得できませんでした。画面を再読み込みしてください。')
    })
    return () => { current = false; request.invalidate() }
  }, [companyId, request])

  async function read(account: AccountWithAliases): Promise<ReportData> {
    const args = { periodId: period.id, periodName: period.name, periodStartDate: period.start_date, accountId: account.id, accountType: account.type }
    const report = await (subsidiary ? getSubsidiaryLedgerReport(args) : getLedgerReport(args))
    const counterparts = await readLedgerCounterparts(companyId, report.rows.map(row => row.entry_id))
    return { report, counterparts }
  }

  async function selectAccount(id: string) {
    if (editBusy) return
    const sequence = request.next()
    const account = master?.accounts.find(row => row.id === id)
    setSelected(id)
    setData(null)
    setError('')
    setLoading(Boolean(account))
    if (!account) return
    try {
      const result = await read(account)
      if (request.isCurrent(sequence)) setData(result)
    } catch {
      if (request.isCurrent(sequence)) setError('元帳を取得できませんでした。')
    } finally {
      if (request.isCurrent(sequence)) setLoading(false)
    }
  }

  async function reload(account: AccountWithAliases) {
    const sequence = request.next()
    const result = await read(account)
    if (!request.isCurrent(sequence)) return null
    setData(result)
    return result.report.rows
  }

  function accountLabel(account: AccountWithAliases) {
    if (!subsidiary) return account.code + ' ' + account.name
    const parent = master?.accounts.find(candidate => candidate.id === account.parent_id)
    return (parent ? parent.name + ' › ' : '') + account.name
  }

  const choices = master?.accounts.filter(account => subsidiary ? account.parent_id !== null : account.parent_id === null) ?? []
  const pdfParams = selectedAccount && new URLSearchParams({
    periodId: period.id, periodName: period.name, accountId: selectedAccount.id, accountType: selectedAccount.type,
  })
  const pdfPath = subsidiary ? '/api/pdf/subsidiary-ledger' : '/api/pdf/ledger'

  return (
    <div className="mx-auto max-w-7xl p-6">
      <div className="print-title mb-4">
        <h2 className="text-xl font-bold">{title}</h2>
        <p className="mt-1 text-sm">{period.name}</p>
      </div>
      {selectedAccount && <div className="print-only mb-4 text-sm">{accountLabel(selectedAccount)}</div>}
      <div className="no-print mb-6 flex items-center justify-between">
        <h1 className="text-2xl font-bold">{title}</h1>
        <div className="flex items-center gap-2">
          <PrintButton />
          {pdfParams && <PDFButton href={pdfPath + '?' + pdfParams} filename={title + '_' + selectedAccount?.name + '_' + period.name + '.pdf'} />}
        </div>
      </div>
      <div className="no-print mb-6">
        <Label htmlFor="account-select">{accountTitle}</Label>
        <select id="account-select" className="mt-1 block w-80 max-w-full rounded border bg-background px-3 py-2 text-sm"
          disabled={!master || editBusy} value={selected} onChange={event => void selectAccount(event.target.value)}>
          <option value="">{accountTitle}を選択してください</option>
          {choices.map(account => <option key={account.id} value={account.id}>{accountLabel(account)}</option>)}
        </select>
      </div>
      {masterError || error ? <p role="alert" className="text-destructive">{masterError || error}</p> :
        loading || !master ? <p className="text-sm text-muted-foreground">読み込み中...</p> :
        data && selectedAccount ? <LedgerTable key={selectedAccount.id} companyId={companyId} period={period}
          scope={{ kind, accountId: selectedAccount.id }} accountName={selectedAccount.name}
          rows={data.report.rows} counterparts={data.counterparts} openingBalance={data.report.openingBalance}
          isDebitNormal={data.report.isDebitNormal} accounts={master.accounts} taxCodes={master.taxCodes} taxMethod={master.taxMethod}
          reload={() => reload(selectedAccount)} onBusyChange={setEditBusy} /> :
        <p className="text-sm text-muted-foreground">{accountTitle}を選択すると明細が表示されます。</p>}
    </div>
  )
}
