import { renderToStaticMarkup } from 'react-dom/server'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { useEntryCycleSettings } from '@/lib/use-entry-cycle-settings'
import EntryCycleSettings from '@/components/settings/EntryCycleSettings'
import { ValidationError } from '@/lib/errors'

const mock = vi.hoisted(() => {
  let slots: unknown[] = []
  let cursor = 0
  let mounted = false
  let cleanup: void | (() => void)
  return {
    company: 'fixture-a', read: vi.fn(), save: vi.fn(), toast: vi.fn(), assert: vi.fn(),
    begin() { cursor = 0 },
    reset() { cleanup?.(); cleanup = undefined; mounted = false; slots = []; cursor = 0 },
    useRef<T>(value: T) {
      const index = cursor++
      return (slots[index] ??= { current: value }) as { current: T }
    },
    useState<T>(initial: T) {
      const index = cursor++
      if (!(index in slots)) slots[index] = initial
      return [slots[index] as T, (next: T) => { slots[index] = next }] as const
    },
    useEffect(effect: () => void | (() => void)) {
      if (mounted) return
      mounted = true
      cleanup = effect()
    },
  }
})

vi.mock('react', async original => ({
  ...await original<typeof import('react')>(),
  useState: mock.useState, useRef: mock.useRef, useEffect: mock.useEffect, useCallback: <T,>(callback: T) => callback,
}))
vi.mock('@/lib/entry-cycle-rpc', () => ({
  readCompanyEntryCycles: mock.read, saveCompanyEntryCycle: mock.save,
}))
vi.mock('@/lib/company-guard', () => ({ assertActiveCompany: mock.assert }))
vi.mock('@/contexts/CompanyContext', () => ({ useCompany: () => ({ id: mock.company }) }))
vi.mock('@/lib/toast', () => ({ useToast: () => ({ success: mock.toast }) }))

const setting = { effectiveFrom: '2099-01-02', cycle: 'MONTHLY', deadlineRule: 'NEXT_MONTH_END', graceDays: 0 } as const
const savedRow = { ...setting, createdAt: '2099-01-01T00:00:00Z' }

function state() {
  mock.begin()
  return useEntryCycleSettings(mock.company)
}

function markup() {
  mock.begin()
  return renderToStaticMarkup(EntryCycleSettings())
}

function deferred<T>() {
  let settle!: (value: T) => void
  const promise = new Promise<T>(resolve => { settle = resolve })
  return { promise, settle }
}

beforeEach(() => {
  mock.reset()
  vi.resetAllMocks()
  mock.company = 'fixture-a'
  mock.assert.mockImplementation((expected: string) => {
    if (expected !== mock.company) throw new Error('会社が切り替わった')
  })
  mock.read.mockResolvedValue([])
})

describe('会社ごとの処理サイクル設定', () => {
  it('取得済みの空履歴を未設定と表示し、取得失敗とは区別する', async () => {
    state()
    await vi.waitFor(() => expect(state().history.status).toBe('ready'))
    expect(markup()).toContain('未設定')
    mock.reset()
    mock.read.mockRejectedValueOnce(new Error('通信に失敗しました'))
    state()
    await vi.waitFor(() => expect(state().history.status).toBe('failed'))
    expect(markup()).toContain('設定履歴の取得に失敗しました')
    expect(markup()).not.toContain('未設定')
  })

  it('保存の二重操作を防ぎ、保存後の取得が失敗したら再取得だけを行う', async () => {
    state()
    await vi.waitFor(() => expect(state().history.status).toBe('ready'))
    const saving = deferred<void>()
    mock.save.mockReturnValueOnce(saving.promise)
    mock.read.mockRejectedValueOnce(new Error('再取得エラー'))
    const pending = state().save(setting)
    await state().save(setting)
    expect(mock.save).toHaveBeenCalledTimes(1)
    expect(mock.assert).toHaveBeenCalledWith('fixture-a')
    saving.settle()
    await pending
    expect(markup()).toContain('保存済み・履歴の再取得に失敗')
    expect(markup()).toContain('再取得エラー')
    await state().save(setting)
    expect(mock.save).toHaveBeenCalledTimes(1)
    mock.read.mockResolvedValueOnce([savedRow])
    await state().retryHistory()
    expect(state().history).toEqual({ status: 'ready', rows: [savedRow] })
    expect(mock.save).toHaveBeenCalledTimes(1)
    expect(mock.toast).toHaveBeenCalledTimes(1)
  })

  it('保存RPCの業務エラーは理由を表示し、履歴を読み直さない', async () => {
    state()
    await vi.waitFor(() => expect(state().history.status).toBe('ready'))
    mock.save.mockRejectedValueOnce(new ValidationError('ENTRY_CYCLE_EFFECTIVE_FROM_NOT_LATEST', '最新の設定より後にしてください'))
    await state().save(setting)
    expect(state().saveError).toEqual({ date: true, message: '最新の設定より後にしてください' })
    expect(markup()).toContain('最新の設定より後にしてください')
    expect(mock.read).toHaveBeenCalledTimes(1)
    expect(mock.toast).not.toHaveBeenCalled()
  })

  it('会社が切り替わると書き込みを止め、通信中だった旧会社の保存応答も破棄する', async () => {
    state()
    await vi.waitFor(() => expect(state().history.status).toBe('ready'))
    const previousSave = state().save
    mock.company = 'fixture-b'
    await previousSave(setting)
    expect(mock.save).not.toHaveBeenCalled()

    mock.company = 'fixture-a'
    const saving = deferred<void>()
    mock.save.mockReturnValueOnce(saving.promise)
    const pending = previousSave(setting)
    mock.reset()
    mock.company = 'fixture-b'
    state()
    await vi.waitFor(() => expect(state().history.status).toBe('ready'))
    saving.settle()
    await pending
    expect(state().history).toEqual({ status: 'ready', rows: [] })
    expect(mock.read.mock.calls).toEqual([['fixture-a'], ['fixture-b']])
    expect(mock.toast).not.toHaveBeenCalled()
  })

  it('切り替え後に返る旧会社の読取り応答を破棄する', async () => {
    const reading = deferred<typeof savedRow[]>()
    mock.read.mockReturnValueOnce(reading.promise)
    state()
    mock.reset()
    mock.company = 'fixture-b'
    state()
    await vi.waitFor(() => expect(state().history.status).toBe('ready'))
    reading.settle([savedRow])
    await reading.promise
    expect(state().history).toEqual({ status: 'ready', rows: [] })
  })
})
