import { NextRequest } from 'next/server'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { GET as ledgerPdf } from '@/app/api/pdf/ledger/route'
import { GET as subsidiaryPdf } from '@/app/api/pdf/subsidiary-ledger/route'
import { buildLedgerCsv, ledgerPdfMismatch, ledgerReportDigest, ledgerReportSummary } from '@/lib/ledger-output'
import { ledgerSearchParams, readLedgerSearch } from '@/lib/ledger-search'
import { getAnnualLedgerReports, getLedgerReport, type LedgerKind, type LedgerReport } from '@/lib/reports/ledger'
import { amountToRpcString } from '@/lib/journal-save'
import { companyDb, liveAccountNames, type Row } from './helpers/company-supabase'

let fixture: ReturnType<typeof companyDb>
let snapshot: Row | null
const rendered = vi.hoisted(() => vi.fn(async (_document: { props: { report: LedgerReport } }) => Buffer.from('%PDF-fixture')))
vi.mock('@/lib/supabase', () => ({ supabase: {
  from: (table: string) => fixture.client.from(table),
  rpc: (fn: string, args: Row) => fn === 'get_period_account_names' && snapshot
    ? Promise.resolve({ data: structuredClone(snapshot), error: null }) : fixture.client.rpc(fn, args),
} }))
vi.mock('@/lib/pdf/fonts', () => ({ registerFonts: vi.fn() }))
vi.mock('@react-pdf/renderer', async importOriginal => ({
  ...await importOriginal<typeof import('@react-pdf/renderer')>(), renderToBuffer: rendered,
}))

const company = 'company'
const periodId = 'period'
const period = { id: periodId, company_id: company, name: '2026年12月期', start_date: '2026-01-01', end_date: '2026-12-31' }
const taxNames = new Map([['fixture-tax', '課税']])
const account = (id: string, code: string, type = 'ASSET', parent_id: string | null = null) => ({
  id, company_id: company, code, name: id, type, parent_id, account_aliases: [],
})

function entry(id: string, date: string, description: string, lines: [string, 'DEBIT' | 'CREDIT', number][]) {
  return lines.map(([account_id, side, amount], index) => ({
    id: id + '-' + (index + 1), entry_id: id, line_number: index + 1, account_id, side, amount, date,
    company_id: company, period_id: periodId, entry_description: description, reference_number: Number(id.split('-')[1]),
    is_opening_balance: false, tax_code: 'fixture-tax', counter_account_name: '相手科目',
  }))
}

const entries = {
  initial: entry('fixed-01', '2026-01-04', '最初の複合', [['sub', 'DEBIT', 30000], ['receive', 'DEBIT', 70000], ['sales', 'CREDIT', 100000]]),
  decimal: entry('fixed-02', '2026-06-15', '　', [['sub', 'DEBIT', 0.1], ['sub', 'DEBIT', 0.2], ['sales', 'CREDIT', 0.12], ['sales', 'CREDIT', 0.18]]),
  sameDayA: entry('fixed-03', '2026-08-01', '同日A', [['sub', 'DEBIT', 42], ['sales', 'CREDIT', 42]]),
  sameDayB: entry('fixed-04', '2026-08-01', '同日B', [['sub', 'DEBIT', 42], ['sales', 'CREDIT', 42]]),
  yearEnd: entry('fixed-05', '2026-12-31', '期末複合', [
    ['sub', 'DEBIT', 30000], ['cash', 'DEBIT', 20000], ['receive', 'DEBIT', 50000], ['sales', 'CREDIT', 40000], ['other', 'CREDIT', 60000],
  ]),
}

beforeEach(() => {
  rendered.mockClear()
  snapshot = null
  const lines = Object.values(entries).flat().reverse()
  fixture = companyDb({
    fiscal_periods: [period],
    accounts: [
      account('cash', '100'), account('sub', '100-1', 'ASSET', 'cash'),
      account('carry', '100-2', 'ASSET', 'cash'), account('empty', '101'),
      account('receive', '110'), account('sales', '400', 'REVENUE'), account('other', '410', 'REVENUE'),
    ],
    ledger_view: lines,
    journal_lines: lines,
    tax_codes: [{ id: 'fixture-tax', short_name: '課税', name: '課税区分', sort_order: 1 }],
    get_opening_balances_for_period: [{ account_id: 'cash', balance: 100 }, { account_id: 'sub', balance: 200 }, { account_id: 'carry', balance: 300 }],
  }, 500)
})

it('確定版の科目・親科目・相手明細と出典を保持し、解除後は画面の旧版でPDFを作らない', async () => {
  const accounts = fixture.tables.accounts
  accounts.find(a => a.id === 'cash')!.name = '確定時の親'
  Object.assign(accounts.find(a => a.id === 'sub')!, { name: '確定時の補助', code: '100-old' })
  snapshot = { ...liveAccountNames(company, periodId, accounts).data, source: 'BASELINE', version_no: 1,
    closed_at: '2026-12-14T01:00:00Z', captured_at: '2026-12-14T02:00:00Z' }
  Object.assign(accounts.find(a => a.id === 'cash')!, { name: '改称後の親' })
  Object.assign(accounts.find(a => a.id === 'sub')!, { name: '改称後の補助', code: '100-new' })

  const sub = await getLedgerReport({ periodId, accountId: 'sub' }, 'subsidiary')
  expect(sub).toMatchObject({ accountName: '確定時の補助', accountCode: '100-old', parentName: '確定時の親', accountNamesNotice: '移行時点の名称' })
  expect(csv(sub)).toContain('科目名の出典,移行時点の名称')
  const ledger = await getLedgerReport({ periodId, accountId: 'sales' })
  expect(ledger.rows.find(row => row.entry_id === 'fixed-01')?.counter_account_name).toBe('確定時の親/確定時の補助 ほか')
  expect(csv(ledger)).toContain('確定時の親/確定時の補助 ほか')
  const request = await pdfRequest(ledger)
  expect((await ledgerPdf(request)).status).toBe(200)
  expect(rendered.mock.calls.at(-1)?.[0].props.report.rows).toEqual(ledger.rows)

  snapshot = null
  expect((await getLedgerReport({ periodId, accountId: 'sub' }, 'subsidiary')).accountName).toBe('改称後の補助')
  expect((await ledgerPdf(request)).status).toBe(409)
})

const cases = [
  ['', ['01', '02', '02', '03', '04', '05']],
  ['dateFrom=2026-12-31', ['05']],
  ['dateTo=2026-01-04', ['01']],
  ['dateFrom=2026-06-15&dateTo=2026-12-30', ['02', '02', '03', '04']],
  ['dateFrom=2026-08-01&dateTo=2026-08-01', ['03', '04']],
  ['amountMin=42&amountMax=42', ['03', '04']],
  ['amountMin=70000', ['01', '05']],
  ['amountMax=42', ['02', '02', '03', '04']],
  ['amountMin=40&amountMax=50', ['03', '04']],
  ['dateFrom=2026-12-31&amountMin=100000&amountMax=100000&description=contains&keyword=期末', ['05']],
  ['description=empty', ['02', '02']],
  ['amountMin=0&amountMax=0', []],
  ['amountMax=0', []],
  ['amountMin=0', ['01', '02', '02', '03', '04', '05']],
] as const

async function pdfRequest(report: LedgerReport) {
  const params = ledgerSearchParams(report.search)
  params.set('periodId', report.periodId)
  params.set('accountId', report.accountId)
  params.set('digest', await ledgerReportDigest(report, taxNames))
  return new NextRequest('http://localhost/api/pdf/fixture?' + params)
}

function csv(report: LedgerReport) {
  return buildLedgerCsv({ reports: [report], companyName: '架空会社', periodName: report.periodName, kind: report.kind,
    annual: false, taxNames, now: new Date('2026-12-04T15:00:00.000Z') })
}

describe.each([
  { kind: 'ledger', accountId: 'cash', route: ledgerPdf, opening: 600 },
  { kind: 'subsidiary', accountId: 'sub', route: subsidiaryPdf, opening: 200 },
] as const)('$kind', ({ kind, accountId, route, opening }) => {
  it.each(cases)('条件 %s で画面用帳票・PDFルート・CSVが同じ明細を出す', async (query, expected) => {
    const search = readLedgerSearch(new URLSearchParams(query))
    const report = await getLedgerReport({ periodId, accountId, search }, kind)
    const expectedIds: string[] = [...expected]
    if (kind === 'ledger' && expectedIds.includes('05')) expectedIds.push('05')
    expect(report.rows.map(row => row.entry_id.slice(-2))).toEqual(expectedIds)
    expect((await route(await pdfRequest(report))).status).toBe(200)
    expect(rendered.mock.lastCall?.[0].props.report).toEqual(report)
    expect(csv(report).split('\r\n').filter(line => line.startsWith('明細,')).map(line => line.split(',')))
      .toEqual(report.rows.map(row => ['明細', row.date, String(row.reference_number), row.entry_description, row.counter_account_name,
        String(row.amount), '', String(row.balance), '課税', row.entry_id]))
  })

  it('前期繰越と抽出に出ない明細を残高に反映し、抽出合計からは繰越を除く', async () => {
    const full = await getLedgerReport({ periodId, accountId }, kind)
    const search = readLedgerSearch(new URLSearchParams('dateFrom=2026-08-01&dateTo=2026-08-01'))
    const report = await getLedgerReport({ periodId, accountId, search }, kind)
    expect(report.rows.map(row => row.balance)).toEqual([opening + 30042.3, opening + 30084.3])
    expect(ledgerReportSummary(report)).toMatchObject({ showOpening: true, count: 2, openingDebit: opening, totalDebit: 84 })
    expect(ledgerReportSummary(full).totalDebit).toBe(kind === 'ledger' ? 80684.3 : 60084.3)
    expect(csv(report)).toContain('前期繰越を借方・貸方の合計に含めない')
    expect(csv(report)).toContain('繰越,2026-01-01,,前期繰越,,' + opening)
    expect(csv(report)).toContain('出力日時,2026/12/05 00:00:00')
  })

  it.each(['amount', 'entry_description', 'reference_number', 'date'] as const)('PDFは %s だけの変更を409にする', async field => {
    const report = await getLedgerReport({ periodId, accountId }, kind)
    const request = await pdfRequest(report)
    const change = { amount: 31000, entry_description: '別タブで訂正', reference_number: 500, date: '2026-03-01' }
    fixture.tables.ledger_view.find(row => row.id === 'fixed-01-1')![field] = change[field]
    const response = await route(request)
    expect(response.status).toBe(409)
    expect(await response.json()).toEqual({ error: ledgerPdfMismatch })
    expect(rendered).not.toHaveBeenCalled()
  })

  it('0件でも期首残高が変わればPDFを作らない', async () => {
    const search = readLedgerSearch(new URLSearchParams('amountMax=0'))
    const report = await getLedgerReport({ periodId, accountId, search }, kind)
    expect(ledgerReportSummary(report)).toMatchObject({ countLabel: '該当明細0件', lastBalance: null, totalDebit: 0 })
    const request = await pdfRequest(report)
    fixture.tables.get_opening_balances_for_period.find(row => row.account_id === 'sub')!.balance = 999
    expect((await route(request)).status).toBe(409)
    expect(rendered).not.toHaveBeenCalled()
  })

  it('年度全体CSVを各科目の条件なし帳票と照合でき、期首残高だけの科目も出す', async () => {
    const { reports, periodName } = await getAnnualLedgerReports(company, periodId, kind)
    for (const report of reports) expect(report).toEqual(await getLedgerReport({ periodId, accountId: report.accountId }, kind))
    expect(reports.map(report => report.accountId)).toEqual(kind === 'ledger'
      ? ['cash', 'empty', 'receive', 'sales', 'other'] : ['sub', 'carry'])
    const annual = buildLedgerCsv({ reports, companyName: '架空会社', periodName, kind, annual: true, taxNames })
    expect(annual).toContain('抽出条件,条件なし')
    expect(annual).toContain(kind === 'ledger' ? '繰越,100,cash,' : '繰越,100-2,cash/carry,')
    if (kind === 'ledger') {
      expect(annual).toContain('明細・繰越のない科目,101,empty')
      expect(annual).not.toContain('繰越,110,receive')
      expect(annual).not.toContain(',100-1,sub,')
    }
    for (const report of reports) {
      const prefix = '明細,' + report.accountCode + ',' + [report.parentName, report.accountName].filter(Boolean).join('/') + ','
      expect(annual.split('\r\n').filter(line => line.startsWith(prefix)).map(line => line.slice(prefix.length)))
        .toEqual(csv(report).split('\r\n').filter(line => line.startsWith('明細,')).map(line => line.slice(3)))
    }
  })
})

it('複合仕訳は選択科目以外の金額にも一致し、合計だけの一致を小数を含めて判定する', async () => {
  for (const accountId of ['cash', 'receive', 'sales']) {
    for (const amount of ['30000', '70000', '100000']) {
      const search = readLedgerSearch(new URLSearchParams('dateTo=2026-01-04&amountMin=' + amount + '&amountMax=' + amount))
      expect((await getLedgerReport({ periodId, accountId, search })).rows.map(row => row.entry_id)).toEqual(['fixed-01'])
    }
  }
  for (const [query, count] of [['dateTo=2026-01-04&amountMin=50000&amountMax=50000', 0], ['dateTo=2026-01-04&amountMax=50000', 1],
    ['dateFrom=2026-12-31&amountMin=100000&amountMax=100000', 2], ['amountMin=0.30&amountMax=0.30', 2]] as const) {
    const search = readLedgerSearch(new URLSearchParams(query))
    expect((await getLedgerReport({ periodId, accountId: 'cash', search })).rows).toHaveLength(count)
  }
})

it.each(['amountMin=no', 'amountMax=-1', 'amountMin=1.001', 'amountMax=10000000000000', 'amountMin=9&amountMax=8',
  'dateFrom=2026-02-30', 'dateFrom=2026-12-31&dateTo=2026-12-30', 'description=contains&keyword='])('不正な指定 %s はPDFでも拒否する', async query => {
  const params = new URLSearchParams(query)
  expect(() => readLedgerSearch(params)).toThrow()
  const response = await ledgerPdf(new NextRequest('http://localhost/api/pdf/ledger?periodId=period&accountId=cash&digest=' + '0'.repeat(64) + '&' + query))
  expect(response.status).toBe(400)
  expect(rendered).not.toHaveBeenCalled()
})

it('0は検索では指定でき、仕訳登録では拒否する', () => {
  expect(readLedgerSearch(new URLSearchParams('amountMin=0'))).toEqual({ amount: { min: '0', max: '' } })
  expect(() => amountToRpcString('0', 1)).toThrow()
})
