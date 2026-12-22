import { Children, isValidElement, type ReactElement, type ReactNode } from 'react'
import { beforeEach, expect, it, vi } from 'vitest'
import TaxSummaryPage from '@/app/tax-summary/page'
import TaxSummaryPanel from '@/components/tax-summary/TaxSummaryPanel'
import TaxSummaryTable from '@/components/tax-summary/TaxSummaryTable'
import PDFButton from '@/components/pdf/PDFButton'
import PrintButton from '@/components/print/PrintButton'

const mocks = vi.hoisted(() => {
  let slots: unknown[] = []
  let cursor = 0
  return {
    taxCodes: vi.fn(), report: vi.fn(), period: null as unknown,
    effect: null as (() => (() => void) | void) | null,
    reset() { slots = []; cursor = 0; this.effect = null },
    render() { cursor = 0 },
    useState<T>(initial: T | (() => T)) {
      const index = cursor++
      if (!(index in slots)) slots[index] = typeof initial === 'function' ? (initial as () => T)() : initial
      return [slots[index] as T, (next: T) => { slots[index] = next }] as const
    },
  }
})

vi.mock('react', async original => ({
  ...await original<typeof import('react')>(), useState: mocks.useState,
  useCallback: <T,>(callback: T) => callback,
  useEffect: (effect: () => void) => { mocks.effect = effect },
}))
vi.mock('@/lib/supabase', () => ({ supabase: {} }))
vi.mock('@/contexts/FiscalPeriodContext', () => ({ useCurrentPeriod: () => ({ period: mocks.period }) }))
vi.mock('@/lib/tax-codes', () => ({ getAllTaxCodes: mocks.taxCodes }))
vi.mock('@/lib/reports/tax-summary', () => ({ getTaxSummaryReport: mocks.report }))

type Props = {
  children?: ReactNode; id?: string; role?: string; disabled?: boolean; href?: string; loading?: boolean
  className?: string; onClick?: () => void; onChange?: (event: { target: { value: string } }) => void
}
function elements(node: ReactNode): ReactElement<Props>[] {
  return Children.toArray(node).flatMap(child => isValidElement<Props>(child)
    ? [child, ...elements(child.props.children)] : [])
}
const text = (node: ReactNode): string => Children.toArray(node)
  .map(child => isValidElement<Props>(child) ? text(child.props.children) : String(child)).join('')

const period = { id: 'p25', name: '2025年12月期', start_date: '2025-01-01', end_date: '2025-12-31', is_current: true, closed_at: null }
const codes = [{ id: 'S10', name: '課税売上10%' }]

function mount() {
  const render = () => {
    mocks.render()
    return elements((TaxSummaryPanel as (props: unknown) => ReactNode)({ period }))
  }
  const find = (match: (element: ReactElement<Props>) => boolean) => render().find(match)?.props
  const of = (type: unknown) => find(element => element.type === type)
  render()
  const cleanup = mocks.effect?.()
  return {
    of, cleanup,
    input: (id: string) => find(element => element.props.id === id),
    alert: () => text(find(element => element.props.role === 'alert')?.children),
    printed: () => text(find(element => Boolean(element.props.className?.includes('print-only')))?.children),
    search: () => find(element => element.props.children === '表示')!,
  }
}

beforeEach(() => {
  mocks.reset()
  mocks.period = period
  mocks.taxCodes.mockReset().mockResolvedValue(codes)
  mocks.report.mockReset().mockImplementation(async ({ startDate, endDate }) => ({ startDate, endDate, rows: [], grandDebit: 0, grandCredit: 0 }))
})

it('当期の開始日と終了日を初期値にし、税区分を取得してから集計する', async () => {
  let resolveCodes = (value: unknown) => { void value }
  mocks.taxCodes.mockReturnValue(new Promise(resolve => { resolveCodes = resolve }))
  const page = mount()
  expect([page.input('start-date')?.['value' as never], page.input('end-date')?.['value' as never]]).toEqual(['2025-01-01', '2025-12-31'])
  expect(mocks.report).not.toHaveBeenCalled()
  expect(page.of(TaxSummaryTable)?.loading).toBe(true)
  expect(page.of(PrintButton)?.disabled).toBe(true)
  resolveCodes(codes)
  await vi.waitFor(() => expect(page.of(TaxSummaryTable)?.loading).toBe(false))
  expect(mocks.report).toHaveBeenCalledWith(
    { periodId: 'p25', periodName: '2025年12月期', startDate: '2025-01-01', endDate: '2025-12-31' }, codes,
  )
  expect(page.of(PDFButton)?.href).toBe('/api/pdf/tax-summary?periodId=p25&startDate=2025-01-01&endDate=2025-12-31')
})

it('印刷の集計期間は、入力途中の日付ではなく集計した範囲を示す', async () => {
  const page = mount()
  await vi.waitFor(() => expect(page.printed()).toBe('集計期間：2025-01-01 〜 2025-12-31'))
  page.input('end-date')?.onChange?.({ target: { value: '2025-03-31' } })
  expect(page.printed()).toBe('集計期間：2025-01-01 〜 2025-12-31')
  page.search().onClick?.()
  await vi.waitFor(() => expect(page.printed()).toBe('集計期間：2025-01-01 〜 2025-03-31'))
})

it.each(['taxCodes', 'report'] as const)('%s の取得に失敗したら、0円の表を出さず理由を示し、再取得できる', async source => {
  mocks[source].mockRejectedValueOnce(new Error('接続できません'))
  const page = mount()
  await vi.waitFor(() => expect(page.alert()).toBe('消費税集計表を取得できませんでした。接続できません'))
  expect(page.of(TaxSummaryTable)).toBeUndefined()
  expect(page.of(PrintButton)?.disabled).toBe(true)
  page.search().onClick?.()
  await vi.waitFor(() => expect(page.of(TaxSummaryTable)?.loading).toBe(false))
  expect(page.alert()).toBe('')
})

it.each([
  ['start-date', '', '開始日と終了日を入力してください。'],
  ['end-date', '2024-12-31', '開始日は終了日以前の日付にしてください。'],
])('%s が %s のときは集計とPDFを止める', async (id, value, message) => {
  const page = mount()
  await vi.waitFor(() => expect(page.of(TaxSummaryTable)?.loading).toBe(false))
  page.input(id)?.onChange?.({ target: { value } })
  expect(page.alert()).toBe(message)
  expect(page.search().disabled).toBe(true)
  expect(page.of(PDFButton)?.disabled).toBe(true)
})

it('先に始めた集計が後から終わっても、新しい結果を上書きしない', async () => {
  let finishOld = (value: unknown) => { void value }
  mocks.report.mockReturnValueOnce(new Promise(resolve => { finishOld = resolve }))
  const page = mount()
  await vi.waitFor(() => expect(mocks.report).toHaveBeenCalledTimes(1))
  page.input('start-date')?.onChange?.({ target: { value: '2025-02-01' } })
  page.search().onClick?.()
  await vi.waitFor(() => expect(page.printed()).toContain('2025-02-01'))
  finishOld({ startDate: '2025-01-01', endDate: '2025-12-31', rows: [], grandDebit: 9, grandCredit: 9 })
  await new Promise(resolve => setTimeout(resolve))
  expect(page.printed()).toContain('2025-02-01')
})

it('期が変わると画面を作り直し、当期がない間は表を出さない', () => {
  const page = () => (TaxSummaryPage as () => ReactElement<Props>)()
  const first = page().key
  mocks.period = { ...period, id: 'p26', start_date: '2026-01-01', end_date: '2026-12-31' }
  expect(page().key).not.toBe(first)
  mocks.period = null
  expect(elements(page()).some(element => element.type === TaxSummaryPanel)).toBe(false)
})
