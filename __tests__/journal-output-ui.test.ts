import { beforeEach, describe, expect, it, vi } from 'vitest'
import { Children, isValidElement, type ReactElement, type ReactNode } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import type { JournalEntryWithLines } from '@/components/journals/JournalForm'

const mocks = vi.hoisted(() => {
  let slots: unknown[] = []
  let cursor = 0
  return {
    read: vi.fn(), update: vi.fn(), save: vi.fn(), csv: vi.fn(), replace: vi.fn(),
    timestamp: vi.fn(), toast: vi.fn(),
    reset() { slots = []; cursor = 0 },
    begin() { cursor = 0 },
    useState<T>(initial: T | (() => T)) {
      const index = cursor++
      if (!(index in slots)) slots[index] = typeof initial === 'function' ? (initial as () => T)() : initial
      return [slots[index] as T, (next: T | ((current: T) => T)) => {
        slots[index] = typeof next === 'function' ? (next as (current: T) => T)(slots[index] as T) : next
      }] as const
    },
    useRef<T>(initial: T) {
      const index = cursor++
      if (!(index in slots)) slots[index] = { current: initial }
      return slots[index] as { current: T }
    },
  }
})

vi.mock('react', async original => ({
  ...await original<typeof import('react')>(), useState: mocks.useState, useRef: mocks.useRef,
  useEffect: () => {}, useCallback: <T,>(callback: T) => callback,
}))
vi.mock('next/navigation', () => ({
  useRouter: () => ({ replace: mocks.replace }), useSearchParams: () => new URLSearchParams(),
}))
vi.mock('@/lib/supabase', () => ({ supabase: { from: vi.fn() } }))
vi.mock('@/contexts/CompanyContext', () => ({ useCompany: () => ({ id: 'c' }) }))
vi.mock('@/contexts/CsvImportJobsContext', () => ({
  useCsvImportPeriodInProgress: () => false,
  useCompanyCsvImportJobs: () => ({ failed: false }),
}))
vi.mock('@/contexts/FiscalPeriodContext', () => ({
  useCurrentPeriod: () => ({ period: { id: 'p', name: '試験期', start_date: '2026-04-01', end_date: '2027-03-31', closed_at: null } }),
}))
vi.mock('@/lib/toast', () => ({ useToast: () => ({ error: mocks.toast, success: mocks.toast }) }))
vi.mock('@/lib/journal-fetch', () => ({ readJournalEntries: mocks.read, readSavedJournalInputTimestamp: mocks.timestamp }))
vi.mock('@/lib/journal-save', () => ({ bulkDeleteJournalEntries: vi.fn(), bulkUpdateJournalEntries: mocks.update }))
vi.mock('@/lib/use-journal-edit-save', () => ({ useJournalEditSave: () => mocks.save }))
vi.mock('@/lib/csv-export', () => ({ exportJournalsToCsv: mocks.csv }))

import JournalsPage from '@/app/journals/page'
import JournalList from '@/components/journals/JournalList'
import InlineJournalForm from '@/components/journals/InlineJournalForm'
import JournalSearch, { EMPTY_SEARCH } from '@/components/journals/JournalSearch'
import JournalPrint, { JournalPrintContent } from '@/components/journals/JournalPrint'
import PrintButton from '@/components/print/PrintButton'
import PDFButton from '@/components/pdf/PDFButton'

function elements(node: ReactNode): ReactElement<{ children?: ReactNode }>[] {
  return Children.toArray(node).flatMap(child =>
    isValidElement<{ children?: ReactNode }>(child) ? [child, ...elements(child.props.children)] : [])
}

function mount() {
  const page = JournalsPage().props.children as ReactElement
  const render = () => {
    mocks.begin()
    return elements((page.type as () => ReactNode)())
  }
  return {
    render,
    props<T>(component: React.JSXElementConstructor<T>) {
      return (render().find(element => element.type === component) as ReactElement<T>).props
    },
  }
}

const inputTimestamp = '2026-12-04T00:00:00Z'
function entry(id: string, description = '対象取引'): JournalEntryWithLines {
  return { id, date: '2026-04-01', created_at: inputTimestamp, description, reference_number: 7,
    supplement: '', is_opening_balance: false, journal_lines: [] }
}
const matching = entry('matching')
const revised = entry('revised')
const params = { ...EMPTY_SEARCH, keyword: '対象取引' }
const success = (entries: JournalEntryWithLines[]) => ({ ok: true, entries, accounts: [], accountName: '', accountNamesDigest: 'a'.repeat(64) })

beforeEach(() => {
  mocks.reset()
  vi.resetAllMocks()
  mocks.timestamp.mockResolvedValue({ ok: true, timestamp: inputTimestamp })
  mocks.read.mockResolvedValue(success([matching]))
  mocks.save.mockResolvedValue(true)
  mocks.update.mockResolvedValue(undefined)
})

describe('画面と出力が共有する確定検索結果', () => {
  it('保存中の仮行を出力せず、保存後の再取得で条件外の行を画面とCSVから外す', async () => {
    const page = mount()
    await page.props(JournalSearch).onSearch(params)
    const inline = page.props(JournalList).inlineFormRows as ReactElement<React.ComponentProps<typeof InlineJournalForm>>
    inline.props.onNewAdd({ ...entry('temp', '別取引'), referenceNumberPending: true })
    expect(page.props(JournalList).entries.map(entry => entry.id)).toEqual(['matching', 'temp'])
    expect(page.props(JournalSearch).onExportCsv).toBeUndefined()
    expect(page.props(PrintButton).disabled).toBe(true)
    inline.props.onNewCommit('temp', entry('saved', '別取引'))
    await vi.waitFor(() => expect(page.props(JournalSearch).onExportCsv).toBeTypeOf('function'))
    expect(mocks.read).toHaveBeenLastCalledWith('p', params, 'c')
    expect(page.props(JournalList).entries).toEqual([matching])
    page.props(JournalSearch).onExportCsv?.()
    expect(mocks.csv).toHaveBeenCalledWith([matching], [])
  })

  it('一括変更と行内編集の再取得を画面と出力に反映する', async () => {
    const page = mount()
    await page.props(JournalSearch).onSearch(params)
    page.props(JournalList).onToggleSelect(matching.id)
    const dateFlag = page.render().find(element => (element.props as { id?: string }).id === 'changeDescriptionFlag')
    const setFlag = dateFlag?.props as { onChange: (event: { target: { checked: boolean } }) => void }
    setFlag.onChange({ target: { checked: true } })
    const value = page.render().find(element => (element.props as { id?: string }).id === 'bulkDescription')
    const input = value?.props as { onChange: (event: { target: { value: string } }) => void }
    input.onChange({ target: { value: '変更した取引' } })
    mocks.read.mockResolvedValueOnce(success([revised]))
    const bulk = page.render().find(element => element.props.children === '変更する')?.props as { onClick: () => Promise<void> }
    await bulk.onClick()
    expect(mocks.update).toHaveBeenCalledWith({ companyId: 'c', entryIds: [matching.id], description: '変更した取引', date: undefined })
    expect(page.props(JournalList).entries).toEqual([revised])
    page.props(JournalSearch).onExportCsv?.()
    expect(mocks.csv).toHaveBeenLastCalledWith([revised], [])
    mocks.read.mockResolvedValueOnce(success([]))
    await page.props(JournalList).onInlineEditSave({ ...revised, description: '変更した取引' }, 7)
    expect(page.props(JournalList).entries).toEqual([])
    expect(page.props(JournalSearch).onExportCsv).toBeUndefined()
    expect(page.props(JournalPrint).data?.entries).toEqual([])
    expect(renderToStaticMarkup(JournalPrintContent(page.props(JournalPrint)))).toContain('該当する仕訳はありません')
  })

  it('空欄・伝票番号なしをURL・印刷・PDFに反映し、空の条件はURLに載せない', async () => {
    const page = mount()
    const blank = { ...EMPTY_SEARCH, descriptionMode: 'empty', referenceNumber: 'none' }
    await page.props(JournalSearch).onSearch(blank)
    expect(mocks.read).toHaveBeenLastCalledWith('p', blank, 'c')
    expect(mocks.replace).toHaveBeenLastCalledWith('/journals?descriptionMode=empty&referenceNumber=none', { scroll: false })
    const pdf = new URL(page.props(PDFButton).href, 'http://localhost')
    expect([...pdf.searchParams.keys()]).toEqual(['periodId', 'accountNamesDigest', 'descriptionMode', 'referenceNumber'])
    expect(pdf.searchParams.get('accountNamesDigest')).toBe('a'.repeat(64))
    expect(page.props(JournalPrint).data?.conditions).toBe('摘要: 空欄　伝票番号なし')
    page.props(JournalSearch).onClear()
    expect(mocks.replace).toHaveBeenLastCalledWith('/journals', { scroll: false })
    expect(mocks.read).toHaveBeenLastCalledWith('p', EMPTY_SEARCH, 'c')
  })

  it('期限後検索の確定結果と集計を出力に渡し、取得失敗後は旧一覧だけを維持する', async () => {
    const page = mount()
    const late = { ...EMPTY_SEARCH, lateEntry: 'only' }
    const item = { ...matching, deadlineEvidence: {
      transactionDate: '2026-03-31', createdAt: '2026-05-01T00:00:00+09:00', deadline: '2026-04-30',
    } }
    const lateEntrySummary = { late: 1, missingOrigin: 2, missingInputTimestamp: 3, outOfScope: 4, unconfigured: false }
    mocks.read.mockResolvedValueOnce({ ...success([item]), lateEntrySummary })
    await page.props(JournalSearch).onSearch(late)
    expect(page.props(JournalList).entries).toEqual([item])
    expect(page.props(JournalPrint).data?.entries).toEqual([item])
    expect(page.props(JournalPrint).data?.conditions).toContain('判定不能（当初版なし）2件')
    expect(page.props(PDFButton).href).toContain('lateEntry=only')
    page.props(JournalSearch).onExportCsv?.()
    expect(mocks.csv).toHaveBeenCalledWith([item], [], true)

    mocks.read.mockResolvedValueOnce({ ok: false, error: new Error('当初版を取得できません') })
    await page.props(JournalSearch).onSearch({ ...late, keyword: '再検索' })
    expect(page.props(JournalList).entries).toEqual([item])
    expect(page.props(JournalPrint).data).toBeNull()
    expect(page.props(PrintButton).disabled).toBe(true)
    expect(page.props(PDFButton).disabled).toBe(true)
    expect(page.props(JournalSearch).onExportCsv).toBeUndefined()
  })

  it('再取得の失敗で旧出力を無効化し、遅れて返った検索を反映しない', async () => {
    const page = mount()
    await page.props(JournalSearch).onSearch(params)
    let finishOld = (_value: ReturnType<typeof success>) => {}
    mocks.read.mockImplementationOnce(() => new Promise(resolve => { finishOld = resolve }))
    const old = page.props(JournalSearch).onSearch({ ...params, keyword: '古い条件' })
    const latest = { ...params, keyword: '新条件' }
    mocks.read.mockResolvedValueOnce(success([revised]))
    await page.props(JournalSearch).onSearch(latest)
    finishOld(success([matching]))
    await old
    expect(page.props(JournalList).entries).toEqual([revised])
    expect(new URL(page.props(PDFButton).href, 'http://localhost').searchParams.get('keyword')).toBe('新条件')

    const log = vi.spyOn(console, 'error').mockImplementation(() => {})
    try {
      mocks.read.mockResolvedValueOnce({ ok: false, error: new Error('途中ページの取得失敗') })
      await page.props(JournalList).onInlineEditSave(revised, 7)
      expect(page.props(JournalList).entries).toEqual([revised])
      expect(page.props(JournalSearch).onExportCsv).toBeUndefined()
      expect(page.props(PDFButton)).toMatchObject({ href: '', disabled: true })
      expect(page.props(PrintButton).disabled).toBe(true)
      expect(page.props(JournalPrint).data).toBeNull()
      expect(renderToStaticMarkup(JournalPrintContent(page.props(JournalPrint)))).toContain('再取得してから印刷')
      expect(page.render().some(element => (element.props as { role?: string }).role === 'alert')).toBe(true)
      expect(mocks.csv).not.toHaveBeenCalled()
    } finally {
      log.mockRestore()
    }
  })
})
