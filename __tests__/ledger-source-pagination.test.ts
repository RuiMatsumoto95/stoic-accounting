import { beforeEach, describe, expect, it, vi } from 'vitest'
import { fetchAccountMaster } from '@/lib/account-master'
import { getOpeningBalancesByType } from '@/lib/balance-calculator'
import { readLedgerSearch } from '@/lib/ledger-search'
import { getLedgerReport } from '@/lib/reports/ledger'
import { companyDb } from './helpers/company-supabase'

let fixture: ReturnType<typeof companyDb>
vi.mock('@/lib/supabase', () => ({ supabase: {
  from: (table: string) => fixture.client.from(table), rpc: (fn: string, args: Record<string, unknown>) => fixture.client.rpc(fn, args),
} }))

const periodId = 'period'
const companyId = 'company'
const accountId = '00-cash'
const search = readLedgerSearch(new URLSearchParams('amountMin=1&amountMax=1'))

beforeEach(() => {
  const accounts = Array.from({ length: 1001 }, (_, index) => ({
    id: index ? 'account-' + String(index).padStart(4, '0') : accountId,
    company_id: companyId, type: 'ASSET', code: '100', name: '現金', parent_id: null, account_aliases: [],
  }))
  const lines = Array.from({ length: 1002 }, (_, index) => ({
    id: 'line-' + String(index).padStart(4, '0'), entry_id: 'one-compound', line_number: index + 1, period_id: periodId,
    company_id: companyId, account_id: accountId, date: '2026-12-31', side: index % 2 ? 'CREDIT' : 'DEBIT', amount: 1,
    tax_code: null, entry_description: '', reference_number: 1, is_opening_balance: false, counter_account_name: '現金',
  }))
  fixture = companyDb({
    fiscal_periods: [{ id: periodId, company_id: companyId, name: '検証期', start_date: '2026-01-01', end_date: '2026-12-31' }],
    accounts, get_opening_balances_for_period: accounts.map(account => ({ account_id: account.id, balance: 2 })),
    ledger_view: lines, journal_lines: lines,
  }, 500)
})

const sources = [
  { table: 'accounts', read: () => fetchAccountMaster(companyId) },
  { table: 'get_opening_balances_for_period', read: () => getOpeningBalancesByType(periodId, ['ASSET']) },
  { table: 'ledger_view', read: () => getLedgerReport({ periodId, accountId }) },
  { table: 'journal_lines', read: () => getLedgerReport({ periodId, accountId, search }) },
]

it('500行上限で科目・期首残高・元帳・複合仕訳のすべてを読み切る', async () => {
  expect(await fetchAccountMaster(companyId)).toHaveLength(1001)
  const opening = await getOpeningBalancesByType(periodId, ['ASSET'])
  expect(opening.size).toBe(1001)
  expect(opening.get('account-1000')).toBe(2)
  const report = await getLedgerReport({ periodId, accountId, search })
  expect(report.rows).toHaveLength(1002)
  expect(report.rows.at(-1)?.balance).toBe(2)
  for (const { table } of sources) {
    expect(fixture.calls.filter(call => call.table === table && call.range).map(call => call.range?.[0])).toContain(1000)
  }
})

describe.each(sources)('$table の全件取得', ({ table, read }) => {
  it.each(['途中エラー', '重複', '件数不一致'])('%s では部分的な取得を成功にしない', async fault => {
    fixture.failWith(call => {
      if (call.table !== table || call.range?.[0] !== 500) return
      if (fault === '途中エラー') return '2ページ目の取得失敗'
      const rows = fixture.tables[table]
      if (fault === '重複') rows[rows.length - 1] = rows[0]
      else rows.pop()
    })
    await expect(read()).rejects.toThrow()
  })
})

it('期首残高の種別と会社を照合し、0円をMapに含めない', async () => {
  fixture.tables.accounts[1].type = 'REVENUE'
  fixture.tables.get_opening_balances_for_period[2].balance = 0
  const opening = await getOpeningBalancesByType(periodId, ['ASSET'])
  expect(opening.size).toBe(999)
  fixture.tables.accounts[3].company_id = 'other-company'
  await expect(getOpeningBalancesByType(periodId, ['ASSET'])).rejects.toThrow('期首残高に対応する科目')
})
