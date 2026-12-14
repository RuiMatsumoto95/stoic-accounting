import { getOpeningBalancesByType, type AccountType } from '@/lib/balance-calculator'
import { getCompanyIdByPeriod } from '@/lib/company-scope'
import { DatabaseError, ERROR_CODES, NotFoundError } from '@/lib/errors'
import { journalAccountName } from '@/lib/journal-query'
import { ledgerCounterpartKey, readLedgerCounterparts } from '@/lib/ledger-counterparts'
import { ledgerAmountCents, ledgerAmountMatches, matchesLedgerHeader, type LedgerSearch } from '@/lib/ledger-search'
import { assertPeriodAccountNamesCurrent, migrationAccountNames, readPeriodAccountNames, requireDisplayAccount, type PeriodAccount, type PeriodAccountNames } from '@/lib/period-account-names'
import { chunkItems, readAllCountedPages } from '@/lib/report-pagination'
import { supabase } from '@/lib/supabase'
import { getReportPeriod } from './scope'

export type LedgerKind = 'ledger' | 'subsidiary'

export type LedgerRow = {
  id: string
  entry_id: string
  line_number: number
  account_id: string
  account_name: string
  tax_code: string | null
  is_opening_balance: boolean
  date: string
  reference_number: number | null
  entry_description: string | null
  counter_account_name: string | null
  counter_sub_name?: string
  counter_tax_code?: string | null
  side: 'DEBIT' | 'CREDIT'
  amount: number
  balance: number
}

export interface LedgerReport {
  kind: LedgerKind
  companyId: string
  periodId: string
  periodName: string
  periodStartDate: string
  periodEndDate: string
  accountId: string
  accountCode: string
  accountName: string
  parentName: string
  openingBalance: number
  isDebitNormal: boolean
  search: LedgerSearch
  rows: LedgerRow[]
  accountNamesNotice?: string
  accountDisplay?: PeriodAccountNames
}

type ViewRow = Omit<LedgerRow, 'account_name' | 'balance' | 'amount' | 'counter_account_name' | 'counter_sub_name' | 'counter_tax_code'> & { amount: string | number }
type AmountLine = Pick<ViewRow, 'id' | 'entry_id' | 'side' | 'amount'>

export type LedgerReportOptions = {
  periodId: string
  accountId: string
  search?: LedgerSearch
  // Existing callers can keep passing these. The target period and account supply the authoritative values.
  periodName?: string
  periodStartDate?: string
  accountType?: string
}

const openingTypes: AccountType[] = ['ASSET', 'LIABILITY', 'EQUITY']
const viewColumns = 'id, entry_id, line_number, account_id, tax_code, is_opening_balance, date, reference_number, entry_description, side, amount'

async function readLedgerScope(periodId: string) {
  const companyId = await getCompanyIdByPeriod(periodId)
  const [period, display] = await Promise.all([
    getReportPeriod(periodId),
    readPeriodAccountNames(companyId, periodId),
  ])
  if (period.company_id !== companyId) throw new Error('会計期と科目一覧の会社が一致しません。')
  return { companyId, period, display, accounts: display.accounts, accountMap: display.accountMap }
}

type LedgerScope = Awaited<ReturnType<typeof readLedgerScope>>

async function readLedgerRows(periodId: string, accountIds: string[]): Promise<ViewRow[]> {
  const rows: ViewRow[] = []
  const chunks = chunkItems(accountIds, 100)
  for (const accountChunk of chunks) {
    const page = await readAllCountedPages<ViewRow>((from, to) => {
      const query = supabase.from('ledger_view').select(viewColumns, { count: 'exact' }).eq('period_id', periodId)
      const scoped = accountChunk.length === 1 ? query.eq('account_id', accountChunk[0]) : query.in('account_id', accountChunk)
      return scoped.order('date').order('entry_id').order('line_number').order('id').range(from, to)
    })
    for (const row of page) rows.push(row)
  }
  if (chunks.length > 1) {
    if (new Set(rows.map(row => row.id)).size !== rows.length) throw new Error('取得件数が一致しません。再取得してください。')
    rows.sort((a, b) => a.date.localeCompare(b.date) || a.entry_id.localeCompare(b.entry_id)
      || a.line_number - b.line_number || a.id.localeCompare(b.id))
  }
  return rows
}

async function matchingEntries(companyId: string, amount: NonNullable<LedgerSearch['amount']>, rows: readonly Pick<ViewRow, 'entry_id'>[]) {
  const entryIds = [...new Set(rows.map(row => row.entry_id))]
  const matched = new Set<string>()
  for (const ids of chunkItems(entryIds, 100)) {
    const lines = await readAllCountedPages<AmountLine>((from, to) => supabase.from('journal_lines')
      .select('id, entry_id, side, amount', { count: 'exact' })
      .eq('company_id', companyId).in('entry_id', ids)
      .order('entry_id').order('line_number').order('id').range(from, to))
    const byEntry = new Map(ids.map(id => [id, [] as AmountLine[]]))
    for (const line of lines) {
      const entry = byEntry.get(line.entry_id)
      if (!entry) throw new Error('仕訳の全明細を取得できませんでした。再取得してください。')
      entry.push(line)
    }
    for (const [id, entry] of byEntry) {
      if (ledgerAmountMatches(amount, entry)) matched.add(id)
    }
  }
  return matched
}

async function readReport(kind: LedgerKind, scope: LedgerScope, account: PeriodAccount, opening: ReadonlyMap<string, number>, search: LedgerSearch): Promise<LedgerReport> {
  const { companyId, period, accounts, accountMap, display } = scope
  const accountIds = [account.id]
  if (kind === 'ledger') {
    for (const child of accounts) if (child.parent_id === account.id) accountIds.push(child.id)
  }
  const isDebitNormal = account.type === 'ASSET' || account.type === 'EXPENSE'
  const openingCents = accountIds.reduce((sum, id) => sum + ledgerAmountCents(opening.get(id) ?? 0), BigInt(0))
  let balance = openingCents
  const viewRows = await readLedgerRows(period.id, accountIds)
  const eligible = viewRows.map(row => {
    const amount = ledgerAmountCents(row.amount)
    balance += (row.side === 'DEBIT') === isDebitNormal ? amount : -amount
    return { ...row, amount: Number(amount) / 100, balance: Number(balance) / 100 }
  }).filter(row => matchesLedgerHeader(search, row))
  const matched = search.amount ? await matchingEntries(companyId, search.amount, eligible) : null
  const rows = matched ? eligible.filter(row => matched.has(row.entry_id)) : eligible
  const counterparts = await readLedgerCounterparts(companyId, rows.map(row => row.entry_id))
  return {
    kind, companyId, periodId: period.id, periodName: period.name, periodStartDate: period.start_date, periodEndDate: period.end_date,
    accountId: account.id, accountCode: account.code, accountName: account.name,
    parentName: account.parent_id ? requireDisplayAccount(accountMap, account.parent_id).name : '',
    openingBalance: Number(openingCents) / 100, isDebitNormal, search,
    accountNamesNotice: display.source === 'BASELINE' ? migrationAccountNames : undefined,
    accountDisplay: display,
    rows: rows.map(row => {
      const opposite = counterparts.get(ledgerCounterpartKey(row))
      if (!opposite) throw new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '相手明細を取得できませんでした。再取得してください。')
      const counter = requireDisplayAccount(accountMap, opposite.first.account_id)
      const parent = counter.parent_id ? requireDisplayAccount(accountMap, counter.parent_id) : null
      return {
        ...row, account_name: requireDisplayAccount(accountMap, row.account_id).name,
        counter_account_name: opposite.count > 1 ? journalAccountName(counter, accountMap) + ' ほか' : parent?.name ?? counter.name,
        counter_sub_name: opposite.count === 1 && parent ? counter.name : undefined,
        counter_tax_code: opposite.count === 1 ? opposite.first.tax_code : null,
      }
    }),
  }
}

export async function getLedgerReport({ periodId, accountId, search = {} }: LedgerReportOptions, kind: LedgerKind = 'ledger'): Promise<LedgerReport> {
  const scope = await readLedgerScope(periodId)
  const account = scope.accountMap.get(accountId)
  if (!account) throw new NotFoundError(ERROR_CODES.ACCOUNT_NOT_FOUND.code, ERROR_CODES.ACCOUNT_NOT_FOUND.message)
  const opening = openingTypes.includes(account.type)
    ? await getOpeningBalancesByType(periodId, openingTypes, scope) : new Map<string, number>()
  const report = await readReport(kind, scope, account, opening, search)
  await assertPeriodAccountNamesCurrent(scope.display)
  return report
}

export async function getAnnualLedgerReports(companyId: string, periodId: string, kind: LedgerKind) {
  const scope = await readLedgerScope(periodId)
  if (scope.companyId !== companyId) throw new Error('表示中の会社と会計期の会社が一致しません。')
  const accounts = scope.accounts.filter(account => kind === 'ledger' ? account.parent_id === null : account.parent_id !== null)
  const opening = await getOpeningBalancesByType(periodId, openingTypes, scope)
  const reports: LedgerReport[] = []
  for (const account of accounts) {
    reports.push(await readReport(kind, scope, account, opening, {}))
  }
  await assertPeriodAccountNamesCurrent(scope.display)
  return { periodName: scope.period.name, reports, accountNamesNotice: scope.display.source === 'BASELINE' ? migrationAccountNames : undefined }
}
