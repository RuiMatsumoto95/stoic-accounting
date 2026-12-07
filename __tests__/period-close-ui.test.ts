import { beforeEach, describe, expect, it, vi } from 'vitest'
import { Children, isValidElement, type ReactElement, type ReactNode } from 'react'
import type { FiscalPeriod } from '@/lib/fiscal-period'
import type { JournalEntryWithLines } from '@/components/journals/JournalForm'
import { csvBatch, csvTarget } from './helpers/csv-import'

// 実際のハンドラーとJSXを検証する。DOM・ブラウザ・IMEの実機確認を代替しない。
const hooks = vi.hoisted(() => {
  let slots: unknown[] = [], cursor = 0, mounted = false, effects: (() => unknown)[] = []
  const equal = (previous: readonly unknown[] | undefined, next: readonly unknown[] | undefined) =>
    previous && next && previous.length === next.length && previous.every((value, index) => Object.is(value, next[index]))
  function flush() { mounted = true; const pending = effects; effects = []; pending.forEach(fn => fn()) }
  return {
    reset() { slots = []; cursor = 0; mounted = false; effects = [] },
    begin() { cursor = 0 },
    flush,
    commit() { if (mounted) flush() },
    useState<T>(initial: T | (() => T)) {
      const index = cursor++
      if (!(index in slots)) slots[index] = typeof initial === 'function' ? (initial as () => T)() : initial
      return [slots[index] as T, (next: T | ((current: T) => T)) => { slots[index] = typeof next === 'function' ? (next as (current: T) => T)(slots[index] as T) : next }] as const
    },
    useRef<T>(initial: T) { const index = cursor++; if (!(index in slots)) slots[index] = { current: initial }; return slots[index] as { current: T } },
    useEffect(fn: () => unknown, deps?: readonly unknown[]) {
      const index = cursor++
      const previous = slots[index] as { deps?: readonly unknown[]; cleanup?: unknown } | undefined
      if (previous && equal(previous.deps, deps)) return
      effects.push(() => {
        if (typeof previous?.cleanup === 'function') previous.cleanup()
        slots[index] = { deps, cleanup: fn() }
      })
    },
    useCallback<T>(fn: T, deps?: readonly unknown[]) {
      const index = cursor++
      const previous = slots[index] as { deps?: readonly unknown[]; fn: T } | undefined
      if (previous && equal(previous.deps, deps)) return previous.fn
      slots[index] = { fn, deps }
      return fn
    },
  }
})
const mocks = vi.hoisted(() => ({ check: vi.fn(), close: vi.fn(), reopen: vi.fn(), all: vi.fn(), from: vi.fn(), rpc: vi.fn(), staging: vi.fn(), register: vi.fn(), refresh: vi.fn(), error: vi.fn(), success: vi.fn(), period: { id: 'p', name: '2025年', start_date: '2025-01-01', end_date: '2025-12-31', is_current: true, closed_at: null as string | null } }))
const csv = vi.hoisted(() => ({ batches: vi.fn(), read: vi.fn(), duplicate: vi.fn(), stage: vi.fn(), details: vi.fn(), download: vi.fn(),
  upload: vi.fn(), commitUpload: vi.fn(), discardUpload: vi.fn(), readUploads: vi.fn(), rows: [] as { csv_import_batch_id: string | null }[],
  enabled: vi.fn(), jobs: vi.fn(), refreshJobs: vi.fn() }))
vi.mock('react', async original => ({ ...await original<typeof import('react')>(), useState: hooks.useState, useRef: hooks.useRef,
  useEffect: hooks.useEffect, useCallback: hooks.useCallback, useMemo: <T,>(compute: () => T) => compute(),
  memo: <T,>(component: T) => component,
  useTransition: () => [false, (fn: () => unknown) => fn()] }))
vi.mock('next/navigation', () => ({ useRouter: () => ({ push: vi.fn() }), useSearchParams: () => new URLSearchParams() }))
vi.mock('@/lib/supabase', () => ({ supabase: { from: mocks.from, rpc: mocks.rpc } }))
vi.mock('@/lib/csv-import', async original => ({
  ...await original<typeof import('@/lib/csv-import')>(),
  fetchStagingRows: async (companyId: string) => {
    csv.rows = await mocks.staging(companyId)
    return csv.rows.filter(row => row.csv_import_batch_id === null)
  },
}))
vi.mock('@/lib/csv-import-jobs', async original => ({
  ...await original<typeof import('@/lib/csv-import-jobs')>(),
  readCsvImportBackgroundEnabled: csv.enabled, readCsvImportJobs: csv.jobs,
  readCsvImportReview: async (_companyId: string, batchId: string) => ({
    rows: csv.rows.filter(row => row.csv_import_batch_id === batchId), revision: 1,
  }),
}))
vi.mock('@/contexts/CsvImportJobsContext', () => ({
  useCsvImportPeriodInProgress: () => false,
  useCompanyCsvImportJobs: () => ({ jobs: [], failed: false, refresh: csv.refreshJobs }),
  useCsvImportJobList: () => ({ jobs: [], failed: false, refresh: csv.refreshJobs }),
}))
vi.mock('@/lib/journal-save', async original => ({
  ...await original<typeof import('@/lib/journal-save')>(), registerCsvImportWithRecovery: mocks.register,
}))
vi.mock('@/lib/csv-import-batches', async original => ({
  ...await original<typeof import('@/lib/csv-import-batches')>(), readCsvImportBatches: csv.batches,
  readCsvImportBatch: csv.read, readCsvImportDuplicate: csv.duplicate, readCsvImportResultRows: csv.details,
}))
vi.mock('@/lib/csv-upload', async original => ({ ...await original<typeof import('@/lib/csv-upload')>(), prepareCsvStaging: csv.stage }))
vi.mock('@/lib/csv-import-upload', () => ({ uploadStagingRows: csv.upload, commitCsvImportUpload: csv.commitUpload,
  discardCsvImportUpload: csv.discardUpload, readCsvImportUploads: csv.readUploads }))
vi.mock('@/lib/csv-export', async original => ({ ...await original<typeof import('@/lib/csv-export')>(), downloadCsv: csv.download }))
vi.mock('@/lib/company-guard', () => ({ assertActiveCompany: vi.fn() }))
vi.mock('@/contexts/CompanyContext', () => ({ useCompany: () => ({ id: 'a' }) }))
vi.mock('@/contexts/FiscalPeriodContext', () => ({ useCurrentPeriod: () => ({ period: mocks.period, refresh: mocks.refresh }) }))
vi.mock('@/lib/toast', () => ({ useToast: () => ({ error: mocks.error, success: mocks.success }) }))
vi.mock('@/lib/fiscal-period', () => ({ getAllPeriods: mocks.all }))
vi.mock('@/lib/fiscal-period-operations', () => ({ getPeriodCloseCheck: mocks.check, closeFiscalPeriod: mocks.close, reopenFiscalPeriod: mocks.reopen }))
vi.mock('@/actions/fiscal-period-actions', () => ({ deletePeriod: vi.fn(), setCurrentPeriod: vi.fn() }))
vi.mock('@/components/journals/JournalList', () => ({ default: () => null }))
vi.mock('@/components/journals/JournalForm', () => ({ default: () => null }))
vi.mock('@/components/journals/InlineJournalForm', () => ({ default: () => null }))
vi.mock('@/components/settings/FiscalPeriodModal', () => ({ default: () => null }))

import FiscalPeriodSettings from '@/components/settings/FiscalPeriodSettings'
import JournalsPage from '@/app/journals/page'
import JournalList from '@/components/journals/JournalList'
import CsvImportPage from '@/app/csv-import/page'
import OpeningBalancesPage from '@/app/opening-balances/page'
import PeriodClosedNotice from '@/components/PeriodClosedNotice'
import CsvUploader from '@/components/csv-import/CsvUploader'
import { ConflictError, DatabaseError, ERROR_CODES } from '@/lib/errors'
import CsvDuplicateNotice from '@/components/csv-import/CsvDuplicateNotice'
import CsvImportResult from '@/components/csv-import/CsvImportResult'
import StagingTable from '@/components/csv-import/StagingTable'
import { CSV_IMPORT_REJECTION_NOTE } from '@/lib/csv-import-output'

type Props = { children?: ReactNode; onClick?: () => unknown; onChange?: (event: { target: { value: string; checked?: boolean }; currentTarget?: { checked: boolean } }) => void; disabled?: boolean; role?: string; id?: string; value?: string }
function elements(node: ReactNode): ReactElement<Props>[] {
  return Children.toArray(node).flatMap(child => isValidElement<Props>(child) ? [child, ...elements(child.props.children)] : [])
}
function label(node: ReactNode): string { return Children.toArray(node).map(child => isValidElement<Props>(child) ? label(child.props.children) : String(child)).join('') }
function button(node: ReactNode, text: string) {
  const found = elements(node).find(e => e.props.onClick && label(e.props.children) === text)
  if (!found) throw new Error(`ボタンなし: ${text}`)
  return found
}
function renderWithHooks<T>(render: () => T) { return () => { hooks.begin(); const node = render(); hooks.commit(); return node } }
const period = (closed = false): FiscalPeriod => ({ ...mocks.period, closed_at: closed ? '2026-11-15T00:00:00Z' : null })
const entry = { id: 'e', is_opening_balance: false } as JournalEntryWithLines
const batch = csvBatch({ company_id: 'a', period_id: 'p', committed_at: null })
const committedBatch = csvBatch({ company_id: 'a', period_id: 'p', registered_entry_count: 2 })
const stashedRow = { id: 'single', csv_import_batch_id: csvTarget.batchId, entry_group_id: null, predicted_account_id: 'debit', counter_account_id: 'credit' }
const duplicate = { id: 'other-batch', loaded_at: '2026-11-10T00:00:00Z', period_id: 'other-period', source_row_count: 6, registered_entry_count: 4, committed_at: '2026-11-10T00:01:00Z' }

beforeEach(() => {
  hooks.reset(); vi.clearAllMocks(); mocks.period.closed_at = null
  mocks.all.mockResolvedValue([period()])
  mocks.check.mockResolvedValue({ closed: false, errors: [], warnings: [] })
  mocks.close.mockResolvedValue({ period_id: 'p', closed_at: '2026-11-15T00:00:00Z', warnings: [] })
  mocks.reopen.mockResolvedValue({ period_id: 'p', closed_at: null })
  csv.readUploads.mockResolvedValue([])
  csv.enabled.mockReset().mockResolvedValue(false)
  csv.jobs.mockReset().mockResolvedValue([])
  csv.rows = []
})

describe('設定画面の確定・解除', () => {
  it('チェックのerrorsを表示し、確定RPCを呼ばない', async () => {
    mocks.check.mockResolvedValue({ closed: false, errors: ['E5: 期間が重なっています'], warnings: [] })
    const render = renderWithHooks(() => FiscalPeriodSettings({ initialPeriods: [period()] }))
    await button(render(), '確定').props.onClick!()
    expect(label(render())).toContain('E5: 期間が重なっています')
    expect(button(render(), 'この期を確定する').props.disabled).toBe(true)
    await button(render(), 'この期を確定する').props.onClick!()
    expect(mocks.close).not.toHaveBeenCalled()
  })
  it('warningsを表示して確認を待ち、任意メモを1期の確定RPCへ送る', async () => {
    mocks.check.mockResolvedValue({ closed: false, errors: [], warnings: ['W1: 未処理の取込があります', 'W3: 仕訳がありません'] })
    const render = renderWithHooks(() => FiscalPeriodSettings({ initialPeriods: [period()] }))
    await button(render(), '確定').props.onClick!()
    expect(mocks.check).toHaveBeenCalledWith(expect.anything(), 'a', 'p')
    expect(label(render())).toContain('W1: 未処理の取込があります')
    expect(label(render())).toContain('W3: 仕訳がありません')
    expect(mocks.close).not.toHaveBeenCalled()
    elements(render()).find(e => e.props.onChange && e.props.value === '')!.props.onChange!({ target: { value: '任意のメモ' } })
    await button(render(), 'この期を確定する').props.onClick!()
    expect(mocks.close).toHaveBeenCalledExactlyOnceWith(expect.anything(), 'a', 'p', '任意のメモ')
    await vi.waitFor(() => expect(mocks.refresh).toHaveBeenCalledOnce())
  })
  it('チェック後にDBで拒否されても改行付きの理由を表示する', async () => {
    mocks.close.mockRejectedValue(new Error('確定できません\nE5: 重なっています'))
    const render = renderWithHooks(() => FiscalPeriodSettings({ initialPeriods: [period()] }))
    await button(render(), '確定').props.onClick!()
    await button(render(), 'この期を確定する').props.onClick!()
    await vi.waitFor(() => expect(elements(render()).some(e => e.props.role === 'alert' && label(e).includes('E5: 重なっています'))).toBe(true))
  })
  it('確認画面を開いた後に受付が成立した期の確定を送信しない', async () => {
    csv.jobs.mockResolvedValueOnce([{ status: 'QUEUED', period_id: 'p' }])
    const render = renderWithHooks(() => FiscalPeriodSettings({ initialPeriods: [period()] }))
    await button(render(), '確定').props.onClick!()
    await button(render(), 'この期を確定する').props.onClick!()
    await vi.waitFor(() => expect(label(render())).toContain(ERROR_CODES.CSV_IMPORT_IN_PROGRESS.message))
    expect(mocks.close).not.toHaveBeenCalled()
  })
  it('確定済みバッジと解除の注意を表示し、確認してから1期を解除する', async () => {
    const render = renderWithHooks(() => FiscalPeriodSettings({ initialPeriods: [period(true)] }))
    expect(label(render())).toContain('確定済み')
    await button(render(), '解除').props.onClick!()
    expect(label(render())).toContain('この期以降の数字が動かせるようになります')
    expect(mocks.reopen).not.toHaveBeenCalled()
    await button(render(), 'この期の確定を解除する').props.onClick!()
    expect(mocks.reopen).toHaveBeenCalledExactlyOnceWith(expect.anything(), 'a', 'p', '')
  })
})

describe('一覧の実際の削除ハンドラー', () => {
  function mountPage() {
    const outer = JournalsPage()
    const content = outer.props.children as ReactElement
    return renderWithHooks(() => (content.type as () => ReactNode)())
  }
  it.each(['single', 'bulk'])('%s削除のPERIOD_CLOSEDを日本語とDETAILで表示する', async mode => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const result = { data: null, error: { code: 'P0001', message: 'PERIOD_CLOSED', details: '期2025は確定済みです', hint: '' } }
    mocks.rpc.mockResolvedValue(result)
    const render = mountPage()
    const list = elements(render()).find(e => e.type === JournalList) as ReactElement<{ onDelete: (entry: JournalEntryWithLines) => void; onToggleSelect: (id: string) => void }>
    if (mode === 'single') list.props.onDelete(entry)
    else list.props.onToggleSelect('e')
    const buttons = elements(render()).filter(e => label(e.props.children) === '削除する')
    await buttons[mode === 'single' ? 0 : 1].props.onClick!()
    expect(mocks.rpc).toHaveBeenCalledExactlyOnceWith('bulk_delete_journal_entries', { p_company_id: 'a', p_entry_ids: ['e'] })
    expect(mocks.error).toHaveBeenCalledWith(`${ERROR_CODES.PERIOD_CLOSED.message}（期2025は確定済みです）`)
    expect(mocks.error).not.toHaveBeenCalledWith('削除に失敗しました')
    vi.restoreAllMocks()
  })
  it('確定済みの一覧は編集不可として渡し、削除を送信しない', () => {
    mocks.period.closed_at = '2026-11-15T00:00:00Z'
    const render = mountPage()
    const list = elements(render()).find(e => e.type === JournalList) as ReactElement<{ readOnly: boolean; onDelete: (entry: JournalEntryWithLines) => void }>
    expect(list.props.readOnly).toBe(true)
    list.props.onDelete(entry)
    expect(mocks.rpc).not.toHaveBeenCalled()
    expect(mocks.error).toHaveBeenCalledWith(ERROR_CODES.PERIOD_CLOSED.message)
  })
})

describe('確定済みの常時表示と入力の案内', () => {
  it('未確定・未取得なら何も表示せず、確定済みなら案内を表示する', () => {
    expect(PeriodClosedNotice({ period: period() })).toBeNull()
    expect(PeriodClosedNotice({ period: null })).toBeNull()
    expect(label(PeriodClosedNotice({ period: period(true) }))).toContain('この期は確定済みです（変更できません）')
  })
  it('CSV取込の上部に当期を渡し、確定済み期のアップロードを無効にする', () => {
    mocks.period.closed_at = '2026-11-15T00:00:00Z'
    const render = renderWithHooks(CsvImportPage), node = render()
    expect(elements(node).some(e => e.type === PeriodClosedNotice)).toBe(true)
    expect(elements(node).filter(e => e.type === 'fieldset').map(e => e.props.disabled)).toEqual([true])
  })
  it('期首残高は画面で選んだ期の状態を表示し、当期と混同しない', async () => {
    mocks.all.mockResolvedValue([{ ...period(), id: 'selected', closed_at: '2026-11-15T00:00:00Z' }])
    const render = renderWithHooks(OpeningBalancesPage)
    render(); hooks.flush(); await Promise.resolve(); await Promise.resolve()
    const notice = elements(render()).find(e => e.type === PeriodClosedNotice) as ReactElement<{ period: FiscalPeriod }>
    expect(notice.props.period.id).toBe('selected')
    expect(notice.props.period.closed_at).not.toBeNull()
  })
})

describe('CSV取込の確認画面', () => {
  const otherBatch = { ...batch, id: 'other-batch' }
  const otherRow = { ...stashedRow, id: 'other-row', csv_import_batch_id: otherBatch.id }

  beforeEach(() => {
    const result = { data: [], error: null }
    const query = {
      select: () => query,
      eq: () => query,
      order: () => query,
      then: (resolve: (value: typeof result) => unknown) => Promise.resolve(result).then(resolve),
    }
    mocks.from.mockReturnValue(query)
    mocks.staging.mockReset()
    mocks.register.mockReset()
    csv.batches.mockReset().mockResolvedValue([batch])
    csv.read.mockReset()
    csv.duplicate.mockReset()
    csv.stage.mockReset()
    csv.upload.mockReset()
    csv.commitUpload.mockReset()
    csv.discardUpload.mockReset()
    csv.details.mockReset()
  })

  function renderImportWithTable() {
    return renderWithHooks(() => {
      const page = CsvImportPage()
      const table = elements(page).find(element => element.type === StagingTable) as ReactElement<Parameters<typeof StagingTable>[0]> | undefined
      return { page, table: table && StagingTable(table.props) }
    })
  }

  function pendingSelect(node: ReactNode) {
    return elements(node).find(e => e.type === 'select' && e.props.id === 'csv-pending-batch')
  }

  function readyTable(render: () => ReactNode) {
    return vi.waitFor(() => {
      const table = elements(render()).find(e => e.type === StagingTable) as ReactElement<Parameters<typeof StagingTable>[0]> | undefined
      expect(table?.props.editsDisabled).toBe(false)
      return table!
    })
  }

  async function registerBatch(render: () => ReactNode) {
    await readyTable(render)
    button(render(), '本登録').props.onClick!()
  }

  function expectNoBatchSelected(node: ReactNode, pendingIds: string[]) {
    const select = pendingSelect(node)
    expect(select?.props.value).toBe('')
    const options = elements(select?.props.children)
    expect(label(options[0])).toBe('バッチを選択してください')
    expect(options.map(option => option.props.value)).toEqual(['', ...pendingIds])
    expect(label(node)).not.toMatch(/取込データ確認|未登録バッチを破棄|未登録のバッチはありません/)
    expect(elements(node).filter(e => e.props.onClick && label(e.props.children) === '本登録')).toHaveLength(0)
  }

  it('初回取得の未登録バッチが1つなら選択済みで表示する', async () => {
    mocks.staging.mockResolvedValue([stashedRow])
    const render = renderWithHooks(CsvImportPage)
    render(); hooks.flush()
    await vi.waitFor(() => expect(pendingSelect(render())?.props.value).toBe(batch.id))
    expect(label(render())).toContain('取込データ確認（1件）')
  })

  it.each([false, new Error('設定を取得できません')])('保存済みの選択がオンでも有効化されなければ同期だけを表示する (%s)', async setting => {
    const storage = { getItem: vi.fn(() => 'true'), setItem: vi.fn() }
    vi.stubGlobal('localStorage', storage)
    try {
      if (setting instanceof Error) csv.enabled.mockRejectedValueOnce(setting)
      else csv.enabled.mockResolvedValueOnce(setting)
      mocks.staging.mockResolvedValue([stashedRow])
      const render = renderWithHooks(CsvImportPage)
      render(); hooks.flush()
      await readyTable(render)
      expect(elements(render()).some(element => element.props.role === 'switch')).toBe(false)
      expect(button(render(), '本登録')).toBeDefined()
      expect(storage.getItem).not.toHaveBeenCalled()
    } finally { vi.unstubAllGlobals() }
  })

  it('有効なときだけ初回オフのトグルを表示し、選択を次回の表示で復元する', async () => {
    let stored: string | null = null
    vi.stubGlobal('localStorage', { getItem: () => stored, setItem: (_key: string, value: string) => { stored = value } })
    try {
      csv.enabled.mockResolvedValue(true)
      mocks.staging.mockResolvedValue([stashedRow])
      const render = renderWithHooks(CsvImportPage)
      render(); hooks.flush()
      await readyTable(render)
      const toggle = elements(render()).find(element => element.props.role === 'switch')
      expect(toggle).toMatchObject({ props: { checked: false } })
      toggle!.props.onChange!({ target: { value: '', checked: true } })
      expect(stored).toBe('true')
      expect(button(render(), '本登録を受け付ける')).toBeDefined()
      hooks.reset()
      render(); hooks.flush()
      await readyTable(render)
      expect(elements(render()).find(element => element.props.role === 'switch')).toMatchObject({ props: { checked: true } })
    } finally { vi.unstubAllGlobals() }
  })

  it('初回に2件あれば未選択で、本登録後も残りを自動選択しない', async () => {
    csv.batches.mockResolvedValueOnce([batch, otherBatch]).mockResolvedValue([committedBatch, otherBatch])
    mocks.staging.mockResolvedValueOnce([stashedRow, otherRow]).mockResolvedValue([otherRow])
    mocks.register.mockResolvedValue(committedBatch)
    const render = renderWithHooks(CsvImportPage)
    render(); hooks.flush()
    await vi.waitFor(() => expectNoBatchSelected(render(), [batch.id, otherBatch.id]))
    pendingSelect(render())!.props.onChange!({ target: { value: batch.id } })
    await registerBatch(render)
    await vi.waitFor(() => expectNoBatchSelected(render(), [otherBatch.id]))
    expect(mocks.register).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ batchId: batch.id }), [stashedRow.id])
    expect(elements(render()).some(e => e.type === CsvImportResult)).toBe(true)
  })

  it('明示的に選んだ未登録バッチの破棄後は残りを自動選択しない', async () => {
    csv.batches.mockResolvedValueOnce([batch, otherBatch]).mockResolvedValue([otherBatch])
    mocks.staging.mockResolvedValueOnce([stashedRow, otherRow]).mockResolvedValue([otherRow])
    mocks.rpc.mockResolvedValueOnce({ error: null })
    const confirm = vi.fn(() => true)
    vi.stubGlobal('window', { confirm, performance })
    try {
      const render = renderWithHooks(CsvImportPage)
      render(); hooks.flush()
      await vi.waitFor(() => expectNoBatchSelected(render(), [batch.id, otherBatch.id]))
      pendingSelect(render())!.props.onChange!({ target: { value: batch.id } })
      button(render(), '未登録バッチを破棄').props.onClick!()
      await vi.waitFor(() => expectNoBatchSelected(render(), [otherBatch.id]))
      expect(confirm).toHaveBeenCalledOnce()
      expect(mocks.rpc).toHaveBeenCalledExactlyOnceWith('discard_csv_import_batch', { p_company_id: 'a', p_batch_id: batch.id })
    } finally {
      vi.unstubAllGlobals()
    }
  })

  it('再取得で選択していたバッチが消えたら残りを自動選択しない', async () => {
    csv.batches.mockResolvedValueOnce([batch]).mockResolvedValue([otherBatch])
    mocks.staging.mockResolvedValueOnce([stashedRow]).mockResolvedValue([otherRow])
    const render = renderWithHooks(CsvImportPage)
    render(); hooks.flush()
    await vi.waitFor(() => expect(pendingSelect(render())?.props.value).toBe(batch.id))
    const table = await readyTable(render)
    table.props.onWrite(async () => {})
    await vi.waitFor(() => expectNoBatchSelected(render(), [otherBatch.id]))
  })

  it('アップロードしたバッチを選択し、一覧の先頭に別のバッチがあっても保つ', async () => {
    csv.batches.mockResolvedValueOnce([batch]).mockResolvedValue([batch, otherBatch])
    mocks.staging.mockResolvedValueOnce([stashedRow]).mockResolvedValue([stashedRow, otherRow])
    const render = renderWithHooks(CsvImportPage)
    render(); hooks.flush()
    await vi.waitFor(() => expect(pendingSelect(render())?.props.value).toBe(batch.id))
    const uploader = elements(render()).find(e => e.type === CsvUploader) as ReactElement<Parameters<typeof CsvUploader>[0]>
    await uploader.props.onUploaded(otherBatch.id)
    expect(pendingSelect(render())?.props.value).toBe(otherBatch.id)
    const table = await readyTable(render)
    expect(table.props.entries[0].rows[0].id).toBe(otherRow.id)
  })

  it('既存取込をまとめた直後は新しいバッチを選ぶ', async () => {
    const legacyRow = { ...stashedRow, id: 'legacy-row', csv_import_batch_id: null }
    mocks.staging.mockResolvedValue([stashedRow, legacyRow])
    let adoptedId = ''
    mocks.rpc.mockImplementationOnce(async (_name, args) => {
      adoptedId = args.p_batch_id
      csv.batches.mockResolvedValue([batch, { ...otherBatch, id: adoptedId, legacy: true }])
      mocks.staging.mockResolvedValue([stashedRow, { ...legacyRow, csv_import_batch_id: adoptedId }])
      return { data: adoptedId, error: null }
    })
    const render = renderWithHooks(CsvImportPage)
    render(); hooks.flush()
    const checkbox = await vi.waitFor(() => {
      const item = elements(render()).find(e => e.type === 'input' && (e.props as { type?: string }).type === 'checkbox')
      expect(item).toBeDefined()
      return item!
    })
    checkbox.props.onChange!({ target: { value: '', checked: true } })
    button(render(), '選んだ期の取込バッチにまとめる').props.onClick!()
    await vi.waitFor(() => {
      expect(adoptedId).not.toBe('')
      expect(pendingSelect(render())?.props.value).toBe(adoptedId)
    })
    expect(mocks.rpc).toHaveBeenCalledExactlyOnceWith('adopt_legacy_csv_import', {
      p_company_id: 'a', p_period_id: 'p', p_batch_id: adoptedId, p_staging_ids: [legacyRow.id],
    })
  })

  it('絞り込み中も選択バッチの全IDを元の順序で本登録し、仕訳件数を通知する', async () => {
    const group = { entry_group_id: 'g', group_line_count: 2, csv_import_batch_id: batch.id }
    mocks.staging.mockResolvedValue([
      { ...group, id: 'credit-line', group_seq: 2, raw_debit_amount: 0, raw_credit_amount: 20, counter_account_id: 'credit' },
      { ...stashedRow, raw_description: '警告のある単純仕訳', parse_warnings: ['税区分警告'] },
      { ...stashedRow, id: 'other-line', csv_import_batch_id: 'other-batch' },
      { ...group, id: 'debit-line', group_seq: 1, raw_debit_amount: 20, raw_credit_amount: 0, predicted_account_id: 'debit' },
    ])
    mocks.register.mockResolvedValue(committedBatch)
    const render = renderImportWithTable()
    render(); hooks.flush()
    await vi.waitFor(() => expect(label(render().table)).toContain('1〜2件目 / 全2件'))
    const filter = elements(render().table).find(e => e.type === 'input' && (e.props as { type?: string }).type === 'checkbox')!
    filter.props.onChange!({ target: { value: '' }, currentTarget: { checked: true } })
    const { page, table } = render()
    expect(label(table)).toContain('1〜1件目 / 全1件')
    expect(label(table)).toContain('警告のある単純仕訳')
    expect(label(table)).not.toContain('複合仕訳（2明細）')
    button(page, '本登録').props.onClick!()
    await vi.waitFor(() => expect(mocks.register).toHaveBeenCalledExactlyOnceWith({ companyId: 'a', periodId: 'p', batchId: batch.id, confirmedBatchId: undefined }, ['debit-line', 'credit-line', 'single']))
    expect(mocks.success).toHaveBeenCalledWith('2件の仕訳を登録しました。')
  })

  it('1ページ目に表示されない科目不足でも本登録を止める', async () => {
    mocks.staging.mockResolvedValue([
      ...Array.from({ length: 50 }, (_, index) => ({ ...stashedRow, id: `row-${index}` })),
      { ...stashedRow, id: 'missing', raw_description: '科目のない仕訳', predicted_account_id: null },
    ])
    const render = renderImportWithTable()
    render(); hooks.flush()
    await vi.waitFor(() => expect(label(render().table)).toContain('1〜50件目 / 全51件'))
    const { page, table } = render()
    expect(label(table)).not.toContain('科目のない仕訳')
    expect(label(page)).toContain('「要確認のみ」で該当する仕訳を確認')
    const register = button(page, '本登録')
    expect(register.props.disabled).toBe(true)
    register.props.onClick!()
    expect(mocks.register).not.toHaveBeenCalled()
    button(table, '›').props.onClick!()
    expect(label(render().table)).toContain('科目のない仕訳')
  })

  it('取得失敗後は表示済みの一覧を保ち、再取得するまで本登録を無効にする', async () => {
    mocks.staging.mockResolvedValueOnce([stashedRow])
      .mockRejectedValueOnce(new Error('取得失敗'))
    const log = vi.spyOn(console, 'error').mockImplementation(() => {})
    try {
      const render = renderWithHooks(CsvImportPage)
      render(); hooks.flush()
      await vi.waitFor(() => button(render(), '本登録'))
      const uploader = elements(render()).find(element => element.type === CsvUploader) as ReactElement<{ onUploaded: (id: string) => Promise<void> }>
      await uploader.props.onUploaded(batch.id)
      const node = render()
      expect(label(node)).toContain('取込データ確認（1件）')
      expect(label(node)).toContain('取込データを取得できませんでした')
      expect(elements(node).filter(element => element.type === 'fieldset').map(element => element.props.disabled)).toEqual([false, true])
      button(node, '本登録').props.onClick!()
      expect(mocks.register).not.toHaveBeenCalled()
    } finally {
      log.mockRestore()
    }
  })

  it('本登録時の再取込警告をキャンセルでき、確認したときだけ候補IDを付ける', async () => {
    mocks.staging.mockResolvedValue([stashedRow])
    // 1回目と2回目は警告、確認操作の3回目だけが成功する。
    mocks.register.mockReset().mockRejectedValueOnce(new ConflictError('CSV_IMPORT_CONFIRM_DUPLICATE', '再取込'))
      .mockRejectedValueOnce(new ConflictError('CSV_IMPORT_CONFIRM_DUPLICATE', '再取込')).mockResolvedValueOnce(committedBatch)
    csv.duplicate.mockResolvedValue(duplicate)
    const render = renderWithHooks(CsvImportPage)
    const notice = () => elements(render()).find(element => element.type === CsvDuplicateNotice) as ReactElement<Parameters<typeof CsvDuplicateNotice>[0]> | undefined
    render(); hooks.flush()
    await registerBatch(render)
    await vi.waitFor(() => expect(notice()?.props.duplicate).toEqual(duplicate))
    await vi.waitFor(() => expect(elements(render()).filter(element => element.type === 'fieldset').map(item => item.props.disabled)).toEqual([false, false]))
    notice()!.props.onCancel()
    expect(mocks.register).toHaveBeenCalledOnce()
    button(render(), '本登録').props.onClick!()
    await vi.waitFor(() => expect(notice()).toBeDefined())
    await vi.waitFor(() => expect(elements(render()).filter(element => element.type === 'fieldset').map(item => item.props.disabled)).toEqual([false, false]))
    notice()!.props.onConfirm()
    await vi.waitFor(() => expect(mocks.register).toHaveBeenLastCalledWith(expect.objectContaining({ batchId: batch.id, confirmedBatchId: duplicate.id }), ['single']))
  })

  const prepared = { begin: { p_company_id: 'a', p_upload_id: batch.id, p_hash: 'a'.repeat(64) }, chunks: [{}] }

  function startFileUpload(accounts: Parameters<typeof CsvUploader>[0]['accounts'] = []) {
    const onUploaded = vi.fn()
    const render = renderWithHooks(() => CsvUploader({
      accounts, accountsStatus: 'ready', periodId: 'p', periodLabel: id => id, onUploaded,
      discardedUploadIds: new Set<string>(),
      onUploadFinished: async () => {}, onUploadingChange: vi.fn(), onMappingRuleCreated: vi.fn(),
    }))
    const file = new File(['日付,摘要\n2026-01-01,テスト'], 'fixture.csv')
    const getNotice = () => elements(render()).find(item => item.type === CsvDuplicateNotice) as ReactElement<Parameters<typeof CsvDuplicateNotice>[0]> | undefined
    const input = elements(render()).find(item => item.type === 'input' && (item.props as { type?: string }).type === 'file')
    const change = input?.props.onChange as (event: unknown) => void
    change({ target: { files: [file] } })
    return { render, getNotice, onUploaded }
  }

  it('ハッシュの事前確認で重複が見つかったら、解析・送信の前に確認を表示する', async () => {
    csv.duplicate.mockResolvedValue(duplicate)
    const { getNotice, onUploaded } = startFileUpload()
    await vi.waitFor(() => expect(getNotice()?.props.duplicate).toEqual(duplicate))
    expect(csv.duplicate).toHaveBeenCalledExactlyOnceWith('a', { hash: expect.stringMatching(/^[0-9a-f]{64}$/) })
    expect(csv.stage).not.toHaveBeenCalled()
    expect(csv.upload).not.toHaveBeenCalled()
    expect(csv.commitUpload).not.toHaveBeenCalled()
    expect(onUploaded).not.toHaveBeenCalled()
  })

  it('事前の確認を了承すると、確認先のIDで解析結果を送信する', async () => {
    csv.duplicate.mockResolvedValue(duplicate)
    csv.stage.mockResolvedValue({ rows: [stashedRow], errors: [], warnings: [], upload: prepared })
    const { getNotice, onUploaded } = startFileUpload()
    await vi.waitFor(() => expect(getNotice()).toBeDefined())
    getNotice()!.props.onConfirm()
    await vi.waitFor(() => expect(onUploaded).toHaveBeenCalledOnce())
    expect(csv.stage).toHaveBeenCalledExactlyOnceWith('custom', [['2026-01-01', 'テスト']],
      expect.objectContaining({ companyId: 'a', periodId: 'p' }), [2])
    expect(csv.upload).toHaveBeenCalledExactlyOnceWith(prepared, duplicate.id, expect.any(Function))
    expect(csv.commitUpload).not.toHaveBeenCalled()
  })

  it('事前の確認をキャンセルすると、解析・送信・破棄のいずれも実行しない', async () => {
    csv.duplicate.mockResolvedValue(duplicate)
    const { getNotice, onUploaded } = startFileUpload()
    await vi.waitFor(() => expect(getNotice()).toBeDefined())
    getNotice()!.props.onCancel()
    expect(getNotice()).toBeUndefined()
    expect(csv.stage).not.toHaveBeenCalled()
    expect(csv.upload).not.toHaveBeenCalled()
    expect(csv.commitUpload).not.toHaveBeenCalled()
    expect(csv.discardUpload).not.toHaveBeenCalled()
    expect(onUploaded).not.toHaveBeenCalled()
  })

  it('事前確認で重複がなければ、そのまま解析して送信する', async () => {
    csv.duplicate.mockResolvedValue(null)
    csv.stage.mockResolvedValue({ rows: [stashedRow], errors: [], warnings: [], upload: prepared })
    const { getNotice, onUploaded } = startFileUpload()
    await vi.waitFor(() => expect(onUploaded).toHaveBeenCalledOnce())
    expect(csv.upload).toHaveBeenCalledExactlyOnceWith(prepared, null, expect.any(Function))
    expect(getNotice()).toBeUndefined()
  })

  it.each([null, duplicate])('送信確定で新しい確認先が見つかったら、確定だけを再試行する (%s)', async first => {
    const latest = { ...duplicate, id: 'latest-batch' }
    csv.duplicate.mockResolvedValueOnce(first).mockResolvedValueOnce(latest)
    csv.stage.mockResolvedValue({ rows: [stashedRow], errors: [], warnings: [], upload: prepared })
    const conflict = ERROR_CODES.CSV_IMPORT_CONFIRM_DUPLICATE
    csv.upload.mockRejectedValueOnce(new ConflictError(conflict.code, conflict.message))
    const { getNotice, onUploaded } = startFileUpload()
    if (first) {
      await vi.waitFor(() => expect(getNotice()?.props.duplicate).toEqual(first))
      getNotice()!.props.onConfirm()
    }
    await vi.waitFor(() => expect(getNotice()?.props.duplicate).toEqual(latest))
    expect(csv.commitUpload).not.toHaveBeenCalled()
    getNotice()!.props.onConfirm()
    await vi.waitFor(() => expect(onUploaded).toHaveBeenCalledOnce())
    expect(csv.stage).toHaveBeenCalledTimes(1)
    expect(csv.upload).toHaveBeenCalledExactlyOnceWith(prepared, first?.id ?? null, expect.any(Function))
    expect(csv.commitUpload).toHaveBeenCalledExactlyOnceWith(prepared, latest.id)
  })

  function uploadForFeedback(accounts: Parameters<typeof CsvUploader>[0]['accounts'] = []) {
    csv.duplicate.mockResolvedValue(null)
    return startFileUpload(accounts).render
  }

  it('送信の時間切れを表示し、再解析せず同じチャンクから再試行する', async () => {
    const timeout = ERROR_CODES.CSV_IMPORT_TIMEOUT
    const upload = { begin: { p_company_id: 'a', p_upload_id: batch.id }, chunks: [{}] }
    csv.stage.mockResolvedValue({ rows: [stashedRow], errors: [], warnings: [], upload })
    csv.upload.mockRejectedValueOnce(new DatabaseError(timeout.code, timeout.message)).mockResolvedValueOnce(undefined)
    const render = uploadForFeedback()
    await vi.waitFor(() => button(render(), '送信を再試行'))
    expect(label(render())).toContain(timeout.message)
    button(render(), '送信を再試行').props.onClick!()
    await vi.waitFor(() => expect(label(render())).toContain('取り込みました'))
    expect(csv.stage).toHaveBeenCalledTimes(1)
    expect(csv.upload.mock.calls.map(([request]) => request)).toEqual([upload, upload])
  })

  it('警告の種別と全件数を表示し、詳細を開くと先頭100件から表示する', async () => {
    const warnings = Array.from({ length: 101 }, (_, i) => ({ row: i + 1, kind: 'unsupported-flag', message: 'スキップ' }))
    csv.stage.mockResolvedValue({ rows: [stashedRow], errors: [], warnings })
    const render = uploadForFeedback()
    await vi.waitFor(() => expect(label(render())).toContain('未対応フラグのスキップ 101件'))
    expect(elements(render()).filter(e => e.type === 'li')).toHaveLength(1)
    button(render(), '警告の詳細を表示').props.onClick!()
    expect(elements(render()).filter(e => e.type === 'li')).toHaveLength(101)
    expect(label(render())).not.toContain('101行目')
    button(render(), 'すべて表示').props.onClick!()
    expect(label(render())).toContain('101行目')
    button(render(), '警告の詳細を閉じる').props.onClick!()
    expect(elements(render()).filter(e => e.type === 'li')).toHaveLength(1)
  })

  it('先頭100件のエラーだけを初期表示し、全件表示で後続の科目登録操作も使える', async () => {
    const errors = Array.from({ length: 100 }, (_, i) => ({ row: i + 1, column: '借方科目', value: '未登録科目', message: '照合できません' }))
    csv.stage.mockResolvedValue({ rows: [], warnings: [], errors: [...errors, {
      row: 101, column: '借方補助科目', value: '未登録補助', message: '照合できません', parentAccountId: 'parent',
    }] })
    const render = uploadForFeedback([{ id: 'parent', code: '101', name: '親科目', parent_id: null }])
    await vi.waitFor(() => expect(label(render())).toContain('取込エラー（101件）'))
    expect(elements(render()).filter(e => e.type === 'li')).toHaveLength(100)
    expect(button(render(), '置換ルールを登録').props.disabled).toBe(false)
    button(render(), 'すべて表示').props.onClick!()
    expect(elements(render()).filter(e => e.type === 'li')).toHaveLength(101)
    expect(button(render(), '補助科目を新規作成')).toBeDefined()
  })

  it('成否未確認の本登録を同じバッチIDで再取得する', async () => {
    mocks.staging.mockResolvedValue([stashedRow])
    mocks.register.mockResolvedValue(null)
    csv.read.mockResolvedValue(committedBatch)
    const render = renderWithHooks(CsvImportPage)
    render(); hooks.flush()
    await registerBatch(render)
    await vi.waitFor(() => expect(label(render())).toContain('本登録結果を確認中です'))
    await vi.waitFor(() => expect(button(render(), '本登録結果を再取得').props.disabled).toBe(false))
    await button(render(), '本登録結果を再取得').props.onClick!()
    expect(csv.read).toHaveBeenCalledExactlyOnceWith('a', batch.id)
    expect(elements(render()).some(element => element.type === CsvImportResult)).toBe(true)
    expectNoBatchSelected(render(), [batch.id])
  })

  it('本登録の時間切れで未確定なら、同じバッチの再試行を表示せず分割を案内する', async () => {
    mocks.staging.mockResolvedValue([stashedRow])
    const timeout = ERROR_CODES.CSV_IMPORT_TIMEOUT
    mocks.register.mockRejectedValueOnce(new DatabaseError(timeout.code, timeout.message))
    const render = renderWithHooks(CsvImportPage)
    render(); hooks.flush()
    await registerBatch(render)
    await vi.waitFor(() => expect(label(render())).toContain(timeout.message))
    expect(label(render())).not.toContain('再試行')
    expect(elements(render()).some(e => e.props.onClick && label(e.props.children) === '本登録')).toBe(false)
    expect(mocks.register).toHaveBeenCalledOnce()
  })

  it('時間切れの結果照会が失敗した場合は再取得だけを案内し、未確定を確認してから分割を案内する', async () => {
    mocks.staging.mockResolvedValue([stashedRow])
    const unknown = ERROR_CODES.CSV_IMPORT_TIMEOUT_RESULT_UNKNOWN
    mocks.register.mockRejectedValueOnce(new DatabaseError(unknown.code, unknown.message))
    csv.read.mockResolvedValue(batch)
    const render = renderWithHooks(CsvImportPage)
    render(); hooks.flush()
    await registerBatch(render)
    await vi.waitFor(() => expect(button(render(), '本登録結果を再取得').props.disabled).toBe(false))
    expect(label(render())).toContain(unknown.message)
    expect(label(render())).not.toMatch(/再試行|ファイルを小さく分割/)
    await button(render(), '本登録結果を再取得').props.onClick!()
    expect(label(render())).toContain(ERROR_CODES.CSV_IMPORT_TIMEOUT.message)
    expect(label(render())).not.toContain('再試行')
    expect(mocks.register).toHaveBeenCalledOnce()
    expect(csv.read).toHaveBeenCalledExactlyOnceWith('a', batch.id)
  })

  it('結果取得失敗時は出力を止め、再取得後も画面とCSVに生データを出さない', async () => {
    const raw = '非公開の摘要と元ファイル名'
    const row = { id: batch.id, source_row: 2, staging_id: batch.id, batch_id: batch.id, entry_id: batch.id,
      entry_date: '2026-01-01', debit_amount: '100.00', credit_amount: '100.00', result: 'SUCCESS', reason_code: null, raw_description: raw }
    csv.details.mockRejectedValueOnce(new Error(raw)).mockResolvedValueOnce([row])
    const render = renderWithHooks(() => CsvImportResult({ batch: committedBatch, companyName: '会社A', periodName: '2025年' }))
    render(); hooks.flush()
    await vi.waitFor(() => expect(label(render())).toContain('照合明細を取得できませんでした'))
    const failedButton = button(render(), '照合CSVを出力')
    expect(failedButton.props.disabled).toBe(true)
    failedButton.props.onClick!()
    expect(csv.download).not.toHaveBeenCalled()
    await button(render(), '照合明細を再取得').props.onClick!()
    expect(label(render())).toContain(CSV_IMPORT_REJECTION_NOTE)
    expect(label(render())).not.toContain(raw)
    button(render(), '照合CSVを出力').props.onClick!()
    expect(csv.download).toHaveBeenCalledWith(expect.stringContaining(CSV_IMPORT_REJECTION_NOTE), expect.any(String))
    expect(csv.download.mock.calls[0][0]).not.toContain(raw)
  })
})
