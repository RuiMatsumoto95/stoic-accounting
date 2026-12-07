import { beforeEach, expect, it, vi } from 'vitest'
import { CsvImportJobsProvider } from '@/contexts/CsvImportJobsContext'
import { watchCsvImportJobs, type CsvImportJob } from '@/lib/csv-import-jobs'

const hooks = vi.hoisted(() => {
  let slots: unknown[] = []
  let cursor = 0
  const sameDeps = (old: readonly unknown[], next: readonly unknown[]) =>
    old.length === next.length && next.every((value, index) => Object.is(value, old[index]))
  function useMemo<T>(create: () => T, deps: readonly unknown[]): T {
    const index = cursor++
    const previous = slots[index] as { value: T; deps: readonly unknown[] } | undefined
    if (previous && sameDeps(previous.deps, deps)) return previous.value
    const value = create()
    slots[index] = { value, deps }
    return value
  }
  return {
    reset() { slots = []; cursor = 0 },
    begin() { cursor = 0 },
    useState<T>(initial: T) {
      const index = cursor++
      if (!(index in slots)) slots[index] = initial
      return [slots[index], (update: T | ((previous: T) => T)) => {
        slots[index] = typeof update === 'function' ? (update as (previous: T) => T)(slots[index] as T) : update
      }]
    },
    useMemo,
    useCallback<T>(callback: T, deps: readonly unknown[]) { return useMemo(() => callback, deps) },
    useEffect(effect: () => unknown, deps: readonly unknown[]) { useMemo(effect, deps) },
  }
})
vi.mock('react', async original => ({ ...await original<typeof import('react')>(), ...hooks }))
vi.mock('next/navigation', () => ({ usePathname: () => '/journals' }))
vi.mock('@/contexts/CompanyContext', () => ({ useCompany: () => ({ id: 'company' }) }))
vi.mock('@/lib/csv-import-jobs', () => ({ watchCsvImportJobs: vi.fn() }))

const job: CsvImportJob = {
  id: 'job', batch_id: 'batch', company_id: 'company', period_id: 'period', request_id: 'request',
  status: 'QUEUED', error_code: null, error_source_row: null,
}

function mount() {
  const render = () => {
    hooks.begin()
    return CsvImportJobsProvider({ children: null }).props.value
  }
  const initial = render()
  const [, onJobs, onError] = vi.mocked(watchCsvImportJobs).mock.calls[0]
  return { initial, render, onJobs, onError }
}

beforeEach(() => {
  hooks.reset()
  vi.mocked(watchCsvImportJobs).mockReset()
})

it('同じ一覧の取得が続いてもProviderの値を保持する', () => {
  const { initial, render, onJobs } = mount()
  onJobs([])
  const empty = render()
  expect(empty).not.toBe(initial)
  expect(empty.jobs).toEqual([])
  onJobs([])
  expect(render()).toBe(empty)

  onJobs([job])
  const queued = render()
  expect(queued).not.toBe(empty)
  onJobs([{ ...job }])
  expect(render()).toBe(queued)
  onJobs([{ ...job }])
  expect(render()).toBe(queued)
})

it('受付のID・状態・エラーの変更をProviderに反映する', () => {
  const { render, onJobs } = mount()
  onJobs([job])
  const queued = render()

  const nextJob = { ...job, id: 'next-job' }
  onJobs([nextJob])
  const replaced = render()
  expect(replaced).not.toBe(queued)

  const running: CsvImportJob = { ...nextJob, status: 'RUNNING' }
  onJobs([running])
  expect(render().jobs).toEqual([running])

  const failed: CsvImportJob = { ...running, status: 'FAILED', error_code: 'INVALID_DATE', error_source_row: 1 }
  onJobs([failed])
  expect(render().jobs).toEqual([failed])
  onJobs([{ ...failed, error_code: 'INVALID_STAGING_ROWS', error_source_row: 2 }])
  expect(render().jobs[0]).toMatchObject({ error_code: 'INVALID_STAGING_ROWS', error_source_row: 2 })
})

it('取得失敗では一覧を保持し、回復時は同じ一覧でも失敗表示を解除する', () => {
  const { render, onJobs, onError } = mount()
  onError()
  expect(render()).toMatchObject({ jobs: null, failed: true })

  onJobs([job])
  const ready = render()
  onError()
  const failed = render()
  expect(failed).not.toBe(ready)
  expect(failed.failed).toBe(true)
  expect(failed.jobs).toBe(ready.jobs)
  onError()
  expect(render()).toBe(failed)

  onJobs([{ ...job }])
  const recovered = render()
  expect(recovered).not.toBe(failed)
  expect(recovered.failed).toBe(false)
  expect(recovered.jobs).toBe(ready.jobs)
})
