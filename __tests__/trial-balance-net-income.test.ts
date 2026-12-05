import { beforeEach, describe, expect, it, vi } from 'vitest'
import { companyDb, countedRpc } from './helpers/company-supabase'

let fixture: ReturnType<typeof companyDb>
let openingBalances: { account_id: string; balance: number }[]
vi.mock('@/lib/supabase', () => ({ supabase: {
  from: (table: string) => fixture.client.from(table),
  rpc: () => countedRpc(Promise.resolve({ data: openingBalances, error: null })),
} }))
import { getTrialBalanceReport } from '@/lib/reports/trial-balance'
import { TrialBalanceDocument } from '@/components/pdf/documents/TrialBalanceDocument'
import { registerFonts } from '@/lib/pdf/fonts'
import { renderToBuffer } from '@react-pdf/renderer'

const BS = ['ASSET', 'LIABILITY', 'EQUITY']
const PL = ['REVENUE', 'EXPENSE']
const acct = (id: string, type: string, code: string) =>
  ({ id, company_id: 'c', code, name: id, type, parent_id: null, bs_category: null, pl_category: null })

function setup(kind: 'INDIVIDUAL' | 'CORPORATION', expenseAmount: number) {
  openingBalances = []
  fixture = companyDb({
    companies: [{ id: 'c', kind }],
    fiscal_periods: [{ id: 'p', company_id: 'c', name: '1期', start_date: '2026-01-01', end_date: '2026-12-31' }],
    accounts: [acct('cash', 'ASSET', '100'), acct('sales', 'REVENUE', '700'), acct('cost', 'EXPENSE', '725')],
    journal_entries: [{ id: 'e1', period_id: 'p' }, { id: 'e2', period_id: 'p' }],
    journal_lines: [
      { id: 'l1', entry_id: 'e1', account_id: 'cash', side: 'DEBIT', amount: 1000 },
      { id: 'l2', entry_id: 'e1', account_id: 'sales', side: 'CREDIT', amount: 1000 },
      { id: 'l3', entry_id: 'e2', account_id: 'cost', side: 'DEBIT', amount: expenseAmount },
      { id: 'l4', entry_id: 'e2', account_id: 'cash', side: 'CREDIT', amount: expenseAmount },
    ],
  })
}

function getReport(filterTypes: string[], includeSubsidiaries = false) {
  return getTrialBalanceReport({ periodId: 'p', periodName: '', filterTypes, includeSubsidiaries })
}

function expectBalanced(groups: Awaited<ReturnType<typeof getReport>>['groups']) {
  expect(groups.reduce((sum, group) => sum + group.debitSubtotal, 0))
    .toBe(groups.reduce((sum, group) => sum + group.creditSubtotal, 0))
}

beforeEach(() => setup('INDIVIDUAL', 300))

describe('貸借試算表の当期損益の連動', () => {
  it('個人は資本の部に控除前所得計を出し、借方合計と貸方合計が一致する', async () => {
    const r = await getReport(BS)
    const equity = r.groups.find(g => g.type === 'EQUITY')!
    expect(equity.rows).toHaveLength(1)
    expect(equity.rows[0]).toMatchObject({ accountName: '控除前所得計', debitTotal: 0, creditTotal: 700, closingBalance: 700 })
    expectBalanced(r.groups)
  })
  it('法人は当期純損益として出す', async () => {
    setup('CORPORATION', 300)
    const r = await getReport(BS)
    expect(r.groups.find(g => g.type === 'EQUITY')!.rows[0].accountName).toBe('当期純損益')
  })
  it('損失のときは借方に出す', async () => {
    setup('INDIVIDUAL', 1500)
    const r = await getReport(BS)
    expect(r.groups.find(g => g.type === 'EQUITY')!.rows[0]).toMatchObject({ debitTotal: 500, creditTotal: 0, closingBalance: -500 })
    expectBalanced(r.groups)
    expect(r.summaryRow).toMatchObject({ debitTotal: 500, creditTotal: 0, closingBalance: -500 })
  })
  it('損益科目を含む表示では行を足さない', async () => {
    const r = await getReport(PL)
    expect(r.groups.some(g => g.type === 'EQUITY')).toBe(false)
  })
})

describe('試算表の最下行', () => {
  it('貸借の最下行は負債と、当期損益を含む純資産だけを集計する', async () => {
    fixture.tables.accounts.push(acct('loan', 'LIABILITY', '200'), acct('capital', 'EQUITY', '300'))
    openingBalances = [
      { account_id: 'cash', balance: 600 },
      { account_id: 'loan', balance: -200 },
      { account_id: 'capital', balance: -400 },
    ]
    fixture.tables.journal_entries.push({ id: 'e3', period_id: 'p' })
    fixture.tables.journal_lines.push(
      { id: 'l5', entry_id: 'e3', account_id: 'loan', side: 'DEBIT', amount: 40 },
      { id: 'l6', entry_id: 'e3', account_id: 'cash', side: 'CREDIT', amount: 40 },
    )

    const r = await getReport(BS)
    expect(r.summaryRow).toEqual({
      label: '負債・純資産合計', openingBalance: 600, debitTotal: 40, creditTotal: 700, closingBalance: 1260,
    })
  })

  it('負債のみがあるときは負債の値を表示し、純資産の空のグループを追加しない', async () => {
    fixture.tables.accounts.push(acct('loan', 'LIABILITY', '200'))
    fixture.tables.journal_entries.length = 0
    openingBalances = [{ account_id: 'loan', balance: -200 }]
    const r = await getReport(BS)
    expect(r.groups.map(group => group.type)).toEqual(['LIABILITY'])
    expect(r.summaryRow).toEqual({
      label: '負債・純資産合計', openingBalance: 200, debitTotal: 0, creditTotal: 0, closingBalance: 200,
    })
  })

  it('資産だけの貸借や実績のない損益では最下行を追加しない', async () => {
    fixture.tables.journal_entries.length = 0
    openingBalances = [{ account_id: 'cash', balance: 200 }]
    const bs = await getReport(BS)
    expect(bs.groups.map(group => group.type)).toEqual(['ASSET'])
    expect(bs.summaryRow).toBeNull()
    const pl = await getReport(PL)
    expect(pl.groups).toHaveLength(0)
    expect(pl.summaryRow).toBeNull()
  })

  it.each([
    { kind: 'INDIVIDUAL', expense: 300, label: '控除前所得', debit: 0, credit: 700, closing: 700 },
    { kind: 'CORPORATION', expense: 300, label: '当期純損益', debit: 0, credit: 700, closing: 700 },
    { kind: 'INDIVIDUAL', expense: 1500, label: '控除前所得', debit: 500, credit: 0, closing: -500 },
    { kind: 'CORPORATION', expense: 1000, label: '当期純損益', debit: 0, credit: 0, closing: 0 },
  ] as const)('損益は $kind の収益小計と費用小計から $label を求める（費用 $expense）', async ({
    kind, expense, label, debit, credit, closing,
  }) => {
    setup(kind, expense)
    const r = await getReport(PL)
    expect(r.summaryRow).toEqual({
      label, openingBalance: 0, debitTotal: debit, creditTotal: credit, closingBalance: closing,
    })
  })

  it('片方の損益グループだけで計算し、補助科目の内訳を二重計上しない', async () => {
    fixture.tables.accounts.push({ ...acct('sales-detail', 'REVENUE', '701'), parent_id: 'sales' })
    fixture.tables.journal_entries.pop()
    fixture.tables.journal_lines[1].account_id = 'sales-detail'
    const accountReport = await getReport(PL)
    const subsidiaryReport = await getReport(PL, true)
    expect(subsidiaryReport.groups.map(group => group.type)).toEqual(['REVENUE'])
    expect(subsidiaryReport.groups[0].rows[0].children?.[0].closingBalance).toBe(1000)
    expect(subsidiaryReport.summaryRow).toEqual(accountReport.summaryRow)
    expect(subsidiaryReport.summaryRow?.creditTotal).toBe(1000)
  })

  it('350件の仕訳を複数の取得単位に分けても貸借・損益の最下行に全件を反映する', async () => {
    const entries = Array.from({ length: 350 }, (_, index) => ({ id: 'entry-' + index, period_id: 'p' }))
    fixture.tables.journal_entries = entries
    fixture.tables.journal_lines = entries.flatMap(entry => [
      { id: entry.id + '-d', entry_id: entry.id, account_id: 'cash', side: 'DEBIT', amount: 100 },
      { id: entry.id + '-c', entry_id: entry.id, account_id: 'sales', side: 'CREDIT', amount: 100 },
    ])
    const [bs, pl] = await Promise.all([getReport(BS), getReport(PL)])
    expect(bs.summaryRow).toMatchObject({ creditTotal: 35000, closingBalance: 35000 })
    expect(pl.summaryRow).toMatchObject({ creditTotal: 35000, closingBalance: 35000 })
  })

  it('貸借と損益の最下行があるPDFを両表示モードで生成できる', async () => {
    registerFonts()
    for (const filterTypes of [BS, PL]) {
      for (const viewMode of ['account', 'subsidiary'] as const) {
        const report = await getReport(filterTypes, viewMode === 'subsidiary')
        expect(report.summaryRow).not.toBeNull()
        const buffer = await renderToBuffer(TrialBalanceDocument({ report, viewMode }))
        expect(buffer.subarray(0, 5).toString()).toBe('%PDF-')
      }
    }
  }, 20000)

  it('損失（期末が負）の貸借・損益でもPDFを生成できる', async () => {
    setup('INDIVIDUAL', 1500)
    registerFonts()
    for (const filterTypes of [BS, PL]) {
      const report = await getReport(filterTypes)
      expect(report.summaryRow!.closingBalance).toBeLessThanOrEqual(0)
      const buffer = await renderToBuffer(TrialBalanceDocument({ report, viewMode: 'account' }))
      expect(buffer.subarray(0, 5).toString()).toBe('%PDF-')
    }
  }, 20000)
})
