'use client'

import { useEffect, useState } from 'react'
import { useCompany } from '@/contexts/CompanyContext'
import { useCurrentPeriod } from '@/contexts/FiscalPeriodContext'
import LedgerTable from '@/components/ledger/LedgerTable'
import LedgerSearchFields, { initialLedgerSearch, parseLedgerSearchDraft } from '@/components/ledger/LedgerSearchFields'
import { Label } from '@/components/ui/label'
import { Button } from '@/components/ui/button'
import PrintButton from '@/components/print/PrintButton'
import PDFButton from '@/components/pdf/PDFButton'
import { fetchAccountMaster } from '@/lib/account-master'
import type { AccountWithAliases } from '@/lib/account-search'
import { createRequestGeneration } from '@/lib/company'
import { assertActiveCompany } from '@/lib/company-guard'
import { downloadCsv } from '@/lib/csv-export'
import type { FiscalPeriod } from '@/lib/fiscal-period'
import { buildLedgerCsv, ledgerBalanceNote, ledgerReportDigest, ledgerReportSummary } from '@/lib/ledger-output'
import { ledgerSearchParams, type LedgerSearch } from '@/lib/ledger-search'
import { getAnnualLedgerReports, getLedgerReport, type LedgerKind, type LedgerReport } from '@/lib/reports/ledger'
import { getAllTaxCodes, getTaxMethod, type TaxCode, type TaxMethod } from '@/lib/tax-codes'
import { migrationAccountNames, readPeriodAccountNames, type PeriodAccount, type PeriodAccountNames } from '@/lib/period-account-names'

type Selection = { accountId: string; search: LedgerSearch }
type ReportData = { report: LedgerReport; digest: string }
type Master = { accounts: AccountWithAliases[]; display: PeriodAccountNames; taxCodes: TaxCode[]; taxMethod: TaxMethod; taxNames: Map<string, string> }

function message(error: unknown, fallback: string) {
  return error instanceof Error && error.message ? error.message : fallback
}

export default function LedgerPage({ kind }: { kind: LedgerKind }) {
  const company = useCompany()
  const { period } = useCurrentPeriod()
  const title = kind === 'ledger' ? '総勘定元帳' : '補助元帳'
  if (!period) return <div className="mx-auto max-w-5xl p-6"><h1 className="text-2xl font-bold">{title}</h1></div>
  return <LedgerForPeriod key={company.id + ':' + period.id + ':' + (period.closed_at ?? '')} kind={kind} companyId={company.id} companyName={company.name} period={period} title={title} />
}

function LedgerForPeriod({ kind, companyId, companyName, period, title }: {
  kind: LedgerKind; companyId: string; companyName: string; period: FiscalPeriod; title: string
}) {
  const [master, setMaster] = useState<Master | null>(null)
  const [masterRetry, setMasterRetry] = useState(0)
  const [masterError, setMasterError] = useState('')
  const [selection, setSelection] = useState<Selection | null>(null)
  const [draft, setDraft] = useState(initialLedgerSearch)
  const [searchError, setSearchError] = useState('')
  const [data, setData] = useState<ReportData | null>(null)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const [editBusy, setEditBusy] = useState(false)
  const [annualLoading, setAnnualLoading] = useState(false)
  const [annualError, setAnnualError] = useState('')
  const [request] = useState(createRequestGeneration)
  const subsidiary = kind === 'subsidiary'
  const accountTitle = subsidiary ? '補助科目' : '勘定科目'

  useEffect(() => {
    let current = true
    void Promise.all([fetchAccountMaster(companyId), readPeriodAccountNames(companyId, period.id), getAllTaxCodes(), getTaxMethod(companyId)])
      .then(([accounts, display, taxCodes, taxMethod]) => {
        if (!current) return
        assertActiveCompany(companyId)
        setMaster({
          accounts: accounts.map(account => ({
            ...account,
            account_aliases: account.account_aliases.map(alias => ({ ...alias, account_id: account.id })),
          })),
          display, taxCodes, taxMethod, taxNames: new Map(taxCodes.map(code => [code.id, code.short_name ?? code.name])),
        })
      }).catch(error => {
        if (current) setMasterError(message(error, '科目・税区分を取得できませんでした。'))
      })
    return () => { current = false; request.invalidate() }
  }, [companyId, period.id, request, masterRetry])

  async function load(next: Selection) {
    if (!master) return null
    const generation = request.next()
    setSelection(next)
    setData(previous => previous?.report.accountId === next.accountId ? previous : null)
    setError('')
    setLoading(true)
    try {
      assertActiveCompany(companyId)
      const report = await getLedgerReport({ periodId: period.id, accountId: next.accountId, search: next.search }, kind)
      if (!request.isCurrent(generation)) return null
      if (report.companyId !== companyId) throw new Error('表示中の会社と会計期の会社が一致しません。')
      const digest = await ledgerReportDigest(report, master.taxNames)
      if (!request.isCurrent(generation)) return null
      assertActiveCompany(companyId)
      if (report.accountDisplay) setMaster({ ...master, display: report.accountDisplay })
      setData({ report, digest })
      return report.rows
    } catch (failure) {
      if (!request.isCurrent(generation)) return null
      setError(message(failure, '元帳を取得できませんでした。'))
      throw failure
    } finally {
      if (request.isCurrent(generation)) setLoading(false)
    }
  }

  function runSearch(next: Selection) {
    void load(next).catch(() => { /* load displays the failure for the current selection. */ })
  }

  function selectAccount(accountId: string) {
    setSearchError('')
    if (accountId) runSearch({ accountId, search: selection?.search ?? {} })
    else {
      request.invalidate()
      setSelection(null)
      setData(null)
      setError('')
      setLoading(false)
    }
  }

  function applySearch() {
    if (!selection) return
    try {
      const search = parseLedgerSearchDraft(draft)
      setSearchError('')
      runSearch({ accountId: selection.accountId, search })
    } catch (failure) {
      setSearchError(message(failure, '検索条件を確認してください。'))
    }
  }

  function clearSearch() {
    setDraft(initialLedgerSearch)
    setSearchError('')
    if (selection) runSearch({ accountId: selection.accountId, search: {} })
  }

  async function exportAnnual() {
    if (!master || annualLoading) return
    const generation = request.next()
    setAnnualLoading(true)
    setAnnualError('')
    try {
      assertActiveCompany(companyId)
      const { periodName, reports, accountNamesNotice } = await getAnnualLedgerReports(companyId, period.id, kind)
      if (!request.isCurrent(generation)) return
      assertActiveCompany(companyId)
      downloadCsv(buildLedgerCsv({ reports, periodName, companyName, kind, annual: true, taxNames: master.taxNames, accountNamesNotice }),
        title + '_' + periodName + '_年度全体.csv')
    } catch (failure) {
      if (request.isCurrent(generation)) setAnnualError(message(failure, '年度全体の元帳を取得できませんでした。'))
    } finally {
      if (request.isCurrent(generation)) setAnnualLoading(false)
    }
  }

  function accountLabel(account: PeriodAccount) {
    if (!subsidiary) return account.code + ' ' + account.name
    const parent = account.parent_id ? master?.display.accountMap.get(account.parent_id) : undefined
    return account.code + ' ' + (parent ? parent.name + ' › ' : '') + account.name
  }

  const choices = master?.display.accounts.filter(account => subsidiary ? account.parent_id !== null : account.parent_id === null) ?? []
  const report = data?.report
  const total = report ? ledgerReportSummary(report) : null
  const conditions = total && <>
    <p>{total.conditions}</p>
    <p>{total.countLabel}・{total.openingRule}・{ledgerBalanceNote}</p>
  </>
  const reportUnavailable = Boolean(loading || error)
  const annualUnavailable = Boolean(!master || masterError || annualError || annualLoading || reportUnavailable || editBusy)
  const outputUnavailable = !report || annualUnavailable
  const pdfParams = report && ledgerSearchParams(report.search)
  if (pdfParams && report && data) {
    pdfParams.set('periodId', report.periodId)
    pdfParams.set('accountId', report.accountId)
    pdfParams.set('digest', data.digest)
  }
  const pdfPath = subsidiary ? '/api/pdf/subsidiary-ledger' : '/api/pdf/ledger'

  return (
    <div className="mx-auto max-w-7xl p-6">
      <div className={'print-title mb-4' + (outputUnavailable ? ' no-print' : '')}>
        <h2 className="text-xl font-bold">{title}</h2>
        <p className="mt-1 text-sm">{report?.periodName ?? period.name}</p>
      </div>
      {report && !outputUnavailable && <div className="print-only mb-3 text-sm">
        <p>{[report.accountCode, report.parentName, report.accountName].filter(Boolean).join(' ')}</p>
        {report.accountNamesNotice && <p>{report.accountNamesNotice}</p>}
        {conditions}
      </div>}
      <div className="no-print mb-6 flex flex-wrap items-center justify-between gap-2">
        <h1 className="text-2xl font-bold">{title}</h1>
        <div className="flex flex-wrap items-center gap-2">
          <PrintButton disabled={outputUnavailable} />
          <PDFButton href={pdfParams ? pdfPath + '?' + pdfParams : ''} disabled={outputUnavailable}
            filename={title + '_' + (report?.accountName ?? '') + '_' + (report?.periodName ?? period.name) + '.pdf'} />
          <Button type="button" variant="outline" size="sm" disabled={outputUnavailable} onClick={() => {
            if (!report || !master) return
            downloadCsv(buildLedgerCsv({ reports: [report], companyName, periodName: report.periodName, kind, annual: false, taxNames: master.taxNames }),
              title + '_' + report.accountName + '_' + report.periodName + '.csv')
          }}>CSV（表示中の科目）</Button>
          <Button type="button" variant="outline" size="sm" disabled={annualUnavailable}
            onClick={() => void exportAnnual()}>CSV（年度全体）</Button>
        </div>
      </div>
      <div className="no-print mb-4">
        <Label htmlFor="account-select">{accountTitle}</Label>
        <select id="account-select" className="mt-1 block w-80 max-w-full rounded border bg-background px-3 py-2 text-sm"
          disabled={!master || editBusy || annualLoading} value={selection?.accountId ?? ''}
          onChange={event => selectAccount(event.target.value)}>
          <option value="">{accountTitle}を選択してください</option>
          {choices.map(account => <option key={account.id} value={account.id}>{accountLabel(account)}</option>)}
        </select>
      </div>
      {master?.display.source === 'BASELINE' && <p role="status" className="no-print mb-3 text-sm">{migrationAccountNames}</p>}
      <LedgerSearchFields draft={draft} onChange={setDraft} period={period} error={searchError} onSearch={applySearch} onClear={clearSearch}
        disabled={!selection || !master || editBusy || annualLoading} />
      {masterError && <div className="no-print mb-3">
        <p role="alert" className="text-destructive">{masterError}</p>
        <Button type="button" variant="outline" onClick={() => { setMasterError(''); setMasterRetry(value => value + 1) }}>科目・税区分を再取得</Button>
      </div>}
      {error && selection && <div className="no-print mb-3">
        <p role="alert" className="text-destructive">元帳を取得できませんでした。{error}</p>
        <Button type="button" variant="outline" onClick={() => runSearch(selection)}>元帳を再取得</Button>
      </div>}
      {annualError && <div className="no-print mb-3">
        <p role="alert" className="text-destructive">年度全体CSVを出力できませんでした。{annualError}</p>
        <Button type="button" variant="outline" disabled={reportUnavailable || editBusy} onClick={() => void exportAnnual()}>年度全体CSVを再試行</Button>
      </div>}
      {annualLoading && <p className="no-print mb-3 text-sm" role="status">年度全体のCSVを取得中…</p>}
      {(loading || (!master && !masterError)) && <p className="no-print text-sm text-muted-foreground" role="status">読み込み中…</p>}
      {!selection && master && <p className="no-print text-sm text-muted-foreground">{accountTitle}を選択すると明細が表示されます。</p>}
      {data && report && master && total && <div className={reportUnavailable ? 'hidden no-print' : outputUnavailable ? 'no-print' : undefined}>
        <div className="no-print mb-3 text-sm">{conditions}</div>
        <LedgerTable key={report.accountId} companyId={companyId} period={period} report={report} total={total}
          scope={{ kind, accountId: report.accountId }}
          accounts={master.accounts} taxCodes={master.taxCodes} taxMethod={master.taxMethod}
          reload={() => load({ accountId: report.accountId, search: report.search })} onBusyChange={setEditBusy} />
      </div>}
    </div>
  )
}
