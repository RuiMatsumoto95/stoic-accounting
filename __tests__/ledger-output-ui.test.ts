import { Children, isValidElement, type ComponentProps, type ReactElement, type ReactNode } from 'react'
import { beforeEach, expect, it, vi } from 'vitest'
import LedgerPage from '@/components/ledger/LedgerPage'
import LedgerTable from '@/components/ledger/LedgerTable'
import LedgerSearchFields from '@/components/ledger/LedgerSearchFields'
import PDFButton from '@/components/pdf/PDFButton'
import PrintButton from '@/components/print/PrintButton'
import type { LedgerReport } from '@/lib/reports/ledger'
import { liveAccountNames } from './helpers/company-supabase'

const mocks = vi.hoisted(() => {
  let slots: unknown[] = []
  let cursor = 0
  return {
    read: vi.fn(),
    mountEffect: null as (() => void) | null,
    reset() { slots = []; cursor = 0; this.mountEffect = null },
    render() { cursor = 0 },
    useState<T>(initial: T | (() => T)) {
      const index = cursor++
      if (!(index in slots)) slots[index] = typeof initial === 'function' ? (initial as () => T)() : initial
      return [slots[index] as T, (next: T | ((current: T) => T)) => {
        slots[index] = typeof next === 'function' ? (next as (current: T) => T)(slots[index] as T) : next
      }] as const
    },
  }
})

vi.mock('react', async original => ({
  ...await original<typeof import('react')>(), useState: mocks.useState,
  useEffect: (effect: () => void) => { mocks.mountEffect = effect },
}))
vi.mock('@/lib/supabase', () => ({ supabase: { rpc: async () => liveAccountNames('c', 'p', [
  { id: 'old', code: '100', name: '現金', type: 'ASSET', parent_id: null },
  { id: 'new', code: '200', name: '預金', type: 'ASSET', parent_id: null },
]) } }))
vi.mock('@/contexts/CompanyContext', () => ({ useCompany: () => ({ id: 'c', name: '架空会社' }) }))
vi.mock('@/contexts/FiscalPeriodContext', () => ({ useCurrentPeriod: () => ({
  period: { id: 'p', name: '試験期', start_date: '2026-01-01', end_date: '2026-12-31', closed_at: null },
}) }))
vi.mock('@/lib/account-master', () => ({ fetchAccountMaster: async () => [
  { id: 'old', code: '100', name: '現金', parent_id: null, account_aliases: [] },
  { id: 'new', code: '200', name: '預金', parent_id: null, account_aliases: [] },
] }))
vi.mock('@/lib/tax-codes', () => ({ getAllTaxCodes: async () => [], getTaxMethod: async () => 'EXEMPT' }))
vi.mock('@/lib/reports/ledger', () => ({ getLedgerReport: mocks.read }))

function elements(node: ReactNode): ReactElement<{ children?: ReactNode; className?: string; id?: string; disabled?: boolean }>[] {
  return Children.toArray(node).flatMap(child => isValidElement<{ children?: ReactNode }>(child)
    ? [child, ...elements(child.props.children)] : [])
}

function report(accountId: string): LedgerReport {
  return {
    kind: 'ledger', companyId: 'c', periodId: 'p', periodName: '試験期', periodStartDate: '2026-01-01', periodEndDate: '2026-12-31',
    accountId, accountCode: '100', accountName: accountId, openingBalance: 100, parentName: '', isDebitNormal: true, search: {}, rows: [],
  }
}

beforeEach(() => { mocks.reset(); mocks.read.mockReset() })

async function mount() {
  const page = LedgerPage({ kind: 'ledger' }) as ReactElement
  const render = () => {
    mocks.render()
    return elements((page.type as (props: unknown) => ReactNode)(page.props))
  }
  const props = <T,>(component: React.JSXElementConstructor<T>) => render().find(element => element.type === component)?.props as T
  const select = (value: string) => {
    const control = render().find(node => node.props.id === 'account-select')?.props as ComponentProps<'select'>
    control.onChange?.({ target: { value } } as React.ChangeEvent<HTMLSelectElement>)
  }
  const expectBlocked = () => {
    expect(props(PrintButton).disabled).toBe(true)
    expect(props(PDFButton).disabled).toBe(true)
    expect(render().filter(node => String(node.props.children).startsWith('CSV')).map(node => node.props.disabled)).toEqual([true, true])
    expect(render().some(node => node.props.className?.includes('print-only'))).toBe(false)
  }
  render()
  mocks.mountEffect?.()
  await vi.waitFor(() => expect(render().some(node => node.type === 'option' && String(node.props.children).includes('現金'))).toBe(true))
  return { props, render, select, expectBlocked }
}

it('取得中と再取得失敗時にすべての出力を止め、古い表を印刷用に出さない', async () => {
  const page = await mount()
  mocks.read.mockResolvedValueOnce(report('old'))
  page.select('old')
  page.expectBlocked()
  await vi.waitFor(() => expect(page.props(PDFButton).disabled).toBe(false))
  mocks.read.mockRejectedValueOnce(new Error('元帳の再取得失敗'))
  const reload = page.props(LedgerTable).reload()
  page.expectBlocked()
  await expect(reload).rejects.toThrow('元帳の再取得失敗')
  page.expectBlocked()
  expect(page.render().some(node => node.props.className === 'hidden no-print')).toBe(true)
})

it('遅れて返った科目の結果を破棄し、画面とPDFが新しい科目を使う', async () => {
  const page = await mount()
  const old = Promise.withResolvers<LedgerReport>()
  mocks.read.mockReturnValueOnce(old.promise).mockResolvedValueOnce(report('new'))
  page.select('old')
  page.select('new')
  await vi.waitFor(() => expect(page.props(LedgerTable).report.accountId).toBe('new'))
  old.resolve(report('old'))
  await old.promise
  expect(page.props(LedgerTable).report.accountId).toBe('new')
  expect(page.props(PDFButton).href).toContain('accountId=new')
})

it('編集中の条件を適用する前は確定済みの条件で再取得し、適用後は同じ抽出条件で再取得する', async () => {
  const page = await mount()
  mocks.read.mockImplementation(async ({ accountId, search }) => ({ ...report(accountId), search }))
  page.select('old')
  await vi.waitFor(() => expect(page.props(PDFButton).disabled).toBe(false))
  const fields = page.props(LedgerSearchFields)
  fields.onChange({ ...fields.draft, description: true, keyword: '対象摘要' })
  await page.props(LedgerTable).reload()
  expect(mocks.read.mock.lastCall?.[0].search).toEqual({})
  page.props(LedgerSearchFields).onSearch()
  await vi.waitFor(() => expect(page.props(PDFButton).href).toContain('description=contains'))
  await page.props(LedgerTable).reload()
  expect(mocks.read.mock.lastCall?.[0].search).toEqual({ description: { kind: 'contains', value: '対象摘要' } })
})
