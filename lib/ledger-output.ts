import { buildCsv } from './csv-export'
import { formatJournalTimestamp } from './journal-metadata'
import { describeLedgerSearch, hasLedgerSearch, ledgerAmountCents, ledgerSearchParams } from './ledger-search'
import type { LedgerKind, LedgerReport, LedgerRow } from './reports/ledger'

export const ledgerBalanceNote = '残高は期首からの通し'
export const ledgerPdfMismatch = '表示後にデータが変更されました。再検索してください。'

export function ledgerOpeningRule(kind: LedgerKind, filtered: boolean): string {
  return kind === 'ledger' && !filtered
    ? '前期繰越を借方・貸方の合計に含める'
    : '前期繰越を借方・貸方の合計に含めない'
}

export function ledgerReportSummary(report: LedgerReport) {
  const { kind, openingBalance, isDebitNormal, rows, search } = report
  const filtered = hasLedgerSearch(search)
  const includeOpening = kind === 'ledger' && !filtered
  const debitBalance = isDebitNormal ? openingBalance : -openingBalance
  const openingDebit = Math.max(0, debitBalance)
  const openingCredit = Math.max(0, -debitBalance)
  let debit = ledgerAmountCents(includeOpening ? openingDebit : 0)
  let credit = ledgerAmountCents(includeOpening ? openingCredit : 0)
  for (const row of rows) {
    if (row.side === 'DEBIT') debit += ledgerAmountCents(row.amount)
    else credit += ledgerAmountCents(row.amount)
  }
  return {
    filtered,
    conditions: describeLedgerSearch(search),
    openingRule: ledgerOpeningRule(kind, filtered),
    showOpening: openingBalance !== 0,
    openingDebit,
    openingCredit,
    count: rows.length,
    countLabel: (filtered ? '該当明細' : '明細') + rows.length + '件',
    totalDebit: Number(debit) / 100,
    totalCredit: Number(credit) / 100,
    lastBalance: rows.at(-1)?.balance ?? (filtered ? null : openingBalance),
  }
}

export function ledgerTaxLabel(code: string | null, names: ReadonlyMap<string, string>): string {
  return code ? names.get(code) ?? code : ''
}

export function ledgerCounterAccountName(row: LedgerRow): string {
  return [row.counter_account_name, row.counter_sub_name].filter(Boolean).join('/')
}

export async function ledgerReportDigest(report: LedgerReport, taxNames: ReadonlyMap<string, string>): Promise<string> {
  const data = [
    report.kind, report.companyId, report.periodId, report.periodName, report.periodStartDate, report.periodEndDate,
    report.accountId, report.accountCode, report.accountName, report.parentName,
    report.accountDisplay?.source, report.accountDisplay?.version, report.accountDisplay?.capturedAt,
    ledgerSearchParams(report.search).toString(), report.isDebitNormal, report.openingBalance, ledgerReportSummary(report),
    report.rows.map(row => [
      row.id, row.entry_id, row.line_number, row.account_id, row.account_name, row.date, row.reference_number,
      row.entry_description, row.counter_account_name, row.counter_sub_name, row.counter_tax_code,
      ledgerTaxLabel(row.counter_tax_code ?? null, taxNames), row.side, row.amount, row.balance,
      row.tax_code, ledgerTaxLabel(row.tax_code, taxNames),
    ]),
  ]
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(JSON.stringify(data)))
  return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('')
}

export function buildLedgerCsv({
  reports, companyName, periodName, kind, annual, taxNames, now = new Date(), accountNamesNotice = reports[0]?.accountNamesNotice,
}: {
  reports: readonly LedgerReport[]
  companyName: string
  periodName: string
  kind: LedgerKind
  annual: boolean
  taxNames: ReadonlyMap<string, string>
  now?: Date
  accountNamesNotice?: string
}): string {
  const first = reports[0]
  const search = annual ? {} : first.search
  const metadata = [
    ['会社名', companyName],
    ['会計期', periodName],
    ['科目', annual ? '全科目' : [first.accountCode, first.parentName, first.accountName].filter(Boolean).join(' ')],
    ['抽出条件', describeLedgerSearch(search)],
    ['件数（明細）', String(reports.reduce((count, report) => count + report.rows.length, 0))],
    ['繰越行の扱い', ledgerOpeningRule(kind, hasLedgerSearch(search))],
    ['残高', ledgerBalanceNote],
  ]
  if (accountNamesNotice) metadata.push(['科目名の出典', accountNamesNotice])
  const rows: string[][] = []
  for (const report of reports) {
    const { showOpening, openingDebit, openingCredit } = ledgerReportSummary(report)
    const accountName = [report.parentName, report.accountName].filter(Boolean).join('/')
    const account = annual ? [report.accountCode, accountName] : []
    if (!showOpening && !report.rows.length && annual) {
      metadata.push(['明細・繰越のない科目', report.accountCode, accountName])
    }
    if (showOpening) {
      rows.push(['繰越', ...account, report.periodStartDate, '', '前期繰越', '',
        openingDebit ? String(openingDebit) : '', openingCredit ? String(openingCredit) : '', String(Math.abs(report.openingBalance)), '', ''])
    }
    for (const row of report.rows) {
      rows.push(['明細', ...account, row.date, String(row.reference_number ?? ''), row.entry_description ?? '', ledgerCounterAccountName(row),
        row.side === 'DEBIT' ? String(row.amount) : '', row.side === 'CREDIT' ? String(row.amount) : '',
        String(row.balance), ledgerTaxLabel(row.tax_code, taxNames), row.entry_id])
    }
  }

  const columns = ['区分', ...(annual ? ['科目コード', '科目名'] : []), '日付', '伝票番号', '摘要', '相手科目', '借方金額', '貸方金額', '残高', '税区分', '固定ID']
  return buildCsv(['出力日時', formatJournalTimestamp(now.toISOString())], [...metadata, columns, ...rows])
}
