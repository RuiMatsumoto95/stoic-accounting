import { beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('@/lib/supabase', () => ({ supabase: { from: vi.fn(), rpc: vi.fn() } }))
vi.mock('@/lib/company-scope', () => ({ getCompanyIdByPeriod: async () => 'company' }))
vi.mock('@/lib/reports/scope', () => ({ getReportPeriod: async () => ({
  id: 'period', company_id: 'company', name: '検証期', start_date: '2026-01-01', end_date: '2026-12-31',
}) }))
vi.mock('@/lib/balance-calculator', () => ({ getOpeningBalancesByType: async () => new Map([['parent', 11], ['sub', 7]]) }))

import { supabase } from '@/lib/supabase'
import { getLedgerReport } from '@/lib/reports/ledger'
import { getSubsidiaryLedgerReport } from '@/lib/reports/subsidiary-ledger'
import { liveAccountNames } from './helpers/company-supabase'

const ledgerRows = Array.from({ length: 1001 }, (_, index) => ({
  id: `line-${index}`, entry_id: `entry-${index}`, line_number: 1, account_id: 'sub', date: '2026-11-30',
  tax_code: 'fixture-tax', is_opening_balance: false, reference_number: null, entry_description: '検証データ',
  counter_account_name: null, side: 'DEBIT', amount: 1,
}))
const args = { periodId: 'period', periodName: '検証期', periodStartDate: '2026-01-01', accountType: 'ASSET' }
const ranges: [number, number][] = []
const orders: string[] = []
const filters: [string, unknown][] = []
const pageFailure = { code: 'TEST', message: '2ページ目の取得失敗' }
let failOnSecondPage: boolean
const opposites = new Map(ledgerRows.map(row => [row.entry_id, { ...row, id: row.id + '-opposite', account_id: 'parent', side: 'CREDIT' }]))
const accounts = [
  { id: 'parent', company_id: 'company', name: '親科目', code: '100', type: 'ASSET', parent_id: null },
  { id: 'sub', company_id: 'company', name: '補助科目', code: '101', type: 'ASSET', parent_id: 'parent' },
]

beforeEach(() => {
  ranges.length = 0
  orders.length = 0
  filters.length = 0
  failOnSecondPage = false
  vi.mocked(supabase.rpc).mockResolvedValue(liveAccountNames('company', 'period', accounts) as never)
  vi.mocked(supabase.from).mockImplementation(table => {
    let entryIds: string[] = []
    const query = {
      select: () => query,
      eq: (column: string, value: unknown) => { filters.push([column, value]); return query },
      in: (column: string, value: string[]) => {
        filters.push([column, value]); if (column === 'entry_id') entryIds = value
        return query
      },
      order: (column: string) => { if (table === 'ledger_view') orders.push(column); return query },
      range: async (from: number, to: number) => {
        if (table === 'journal_lines') return { data: entryIds.map(id => opposites.get(id)), count: entryIds.length, error: null }
        ranges.push([from, to])
        return failOnSecondPage && from === 500 ? { data: null, error: pageFailure, count: null }
          : { data: ledgerRows.slice(from, Math.min(from + 500, to + 1)), count: ledgerRows.length, error: null }
      },
    }
    return query as unknown as ReturnType<typeof supabase.from>
  })
})

describe.each([
  { name: '総勘定元帳', read: () => getLedgerReport({ ...args, accountId: 'parent' }), filter: ['parent', 'sub'], opening: 18 },
  { name: '補助元帳', read: () => getSubsidiaryLedgerReport({ ...args, accountId: 'sub' }), filter: 'sub', opening: 7 },
])('$name', ({ read, filter, opening }) => {
  it('安定した順序で1,000件超を全件取得し、期首残高から最後まで集計する', async () => {
    const report = await read()
    expect(ranges).toEqual([[0, 999], [500, 1499], [1000, 1999]])
    const order = ['date', 'entry_id', 'line_number', 'id']
    expect(orders).toEqual([...order, ...order, ...order])
    expect(filters).toContainEqual(['company_id', 'company'])
    expect(filters).toContainEqual(['account_id', filter])
    expect(filters).toContainEqual(['period_id', 'period'])
    expect(report.rows).toHaveLength(1001)
    expect(report.rows.at(-1)).toMatchObject({
      entry_id: 'entry-1000', line_number: 1, tax_code: 'fixture-tax', is_opening_balance: false, balance: opening + 1001,
    })
  })

  it('途中の取得に失敗したら部分的な残高を返さない', async () => {
    failOnSecondPage = true
    await expect(read()).rejects.toThrow(pageFailure.message)
  })
})
