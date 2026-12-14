import { beforeEach, describe, expect, it, vi } from 'vitest'
import { assertActiveCompany } from '@/lib/company-guard'
import { readJournalEntryForEdit, type JournalEntryForEdit } from '@/lib/journal-fetch'
import type { JournalAccount } from '@/lib/journal-query'
import { createLedgerJournalRequest, ledgerJournalDetails, type LedgerJournalViewState } from '@/lib/ledger-journal-view'

vi.mock('@/lib/company-guard', () => ({ assertActiveCompany: vi.fn() }))
vi.mock('@/lib/journal-fetch', () => ({ readJournalEntryForEdit: vi.fn() }))
vi.mock('@/lib/supabase', () => ({ supabase: {} }))

const parent = { id: 'bank', name: '普通預金', parent_id: null }
const subsidiary = { id: 'branch', name: '本店', parent_id: parent.id }
const accounts = new Map<string, JournalAccount>([[parent.id, parent], [subsidiary.id, subsidiary]])
const taxNames = new Map([['sales', '課税売上']])

const entry: JournalEntryForEdit = {
  id: 'entry', date: '2026-12-14', description: '振替', reference_number: 1,
  supplement: null, updated_at: null, is_opening_balance: false,
  journal_lines: [
    { id: 'credit', line_number: 3, side: 'CREDIT', account_id: parent.id, accounts: parent, amount: 1500.3, tax_code: null, description: null },
    { id: 'first', line_number: 1, side: 'DEBIT', account_id: subsidiary.id, accounts: subsidiary, amount: 1000.01, tax_code: 'sales', description: '明細だけの摘要' },
    { id: 'second', line_number: 2, side: 'DEBIT', account_id: subsidiary.id, accounts: null, amount: 500.29, tax_code: null, description: '　' },
  ],
}
const target = { entryId: entry.id, periodId: 'current-period', companyId: 'current-company' }
const readEntry = vi.mocked(readJournalEntryForEdit)
const assertCompany = vi.mocked(assertActiveCompany)

function setup() {
  let view: LedgerJournalViewState | null = null
  const setView = vi.fn((value: LedgerJournalViewState | null) => { view = value })
  const request = createLedgerJournalRequest(setView)
  function details() {
    if (view?.status !== 'ready') throw new Error('仕訳を表示していません')
    return ledgerJournalDetails(view, accounts, taxNames)
  }
  return { request, setView, details, current: () => view }
}

beforeEach(() => {
  readEntry.mockReset()
  assertCompany.mockReset()
})

describe('元帳から仕訳全体を表示', () => {
  it('同じ仕訳でも元帳で押した明細だけを強調する', async () => {
    readEntry.mockResolvedValue(entry)
    const { request, details } = setup()

    await request.open({ ...target, lineId: 'first' })
    expect(details().lines.filter(line => line.selected).map(line => line.id)).toEqual(['first'])
    request.close()
    await request.open({ ...target, lineId: 'second' })
    expect(details().lines.filter(line => line.selected).map(line => line.id)).toEqual(['second'])
    expect(readEntry.mock.calls).toEqual([[target], [target]])
    expect(assertCompany.mock.calls).toEqual(Array.from({ length: 4 }, () => [target.companyId]))
  })

  it('閉じて別の明細を開いた後に最初の取得が完了しても、表示対象を変えない', async () => {
    const first = Promise.withResolvers<JournalEntryForEdit>()
    const second = Promise.withResolvers<JournalEntryForEdit>()
    readEntry.mockReturnValueOnce(first.promise).mockReturnValueOnce(second.promise)
    const { request, current, setView, details } = setup()

    const oldRequest = request.open({ ...target, lineId: 'first' })
    expect(current()).toEqual({ status: 'loading' })
    request.close()
    expect(current()).toBeNull()
    const newRequest = request.open({ ...target, lineId: 'second' })
    second.resolve(entry)
    await newRequest
    expect(details().lines.filter(line => line.selected).map(line => line.id)).toEqual(['second'])
    first.resolve(entry)
    await oldRequest
    expect(setView).toHaveBeenCalledTimes(4)
    expect(details().lines.filter(line => line.selected).map(line => line.id)).toEqual(['second'])
  })

  it('閉じたまま最初の取得が完了しても、表示を復活させない', async () => {
    const pending = Promise.withResolvers<JournalEntryForEdit>()
    readEntry.mockReturnValueOnce(pending.promise)
    const { request, current, setView } = setup()

    const oldRequest = request.open({ ...target, lineId: 'first' })
    request.close()
    pending.resolve(entry)
    await oldRequest
    expect(setView).toHaveBeenCalledTimes(2)
    expect(current()).toBeNull()
  })

  it('押した明細がなくても、最新の全明細と更新の案内を表示する', async () => {
    readEntry.mockResolvedValue(entry)
    const { request, current, details } = setup()

    await request.open({ ...target, lineId: 'removed' })
    expect(current()).toMatchObject({
      status: 'ready', selectedLineId: null, notice: '元帳の明細が更新されたため、最新の仕訳を表示しています',
    })
    expect(details().lines).toHaveLength(3)
    expect(details().lines.some(line => line.selected)).toBe(false)
  })

  it('親/補助科目と貸借合計を整形し、値のある明細摘要を保持する', () => {
    const details = ledgerJournalDetails({ status: 'ready', entry, selectedLineId: 'second', notice: null }, accounts, taxNames)
    expect(details).toMatchObject({
      debit: '1,500.3', credit: '1,500.3',
      lines: [
        { number: 1, side: '借方', account: '普通預金/本店', amount: '1,000.01', description: '明細だけの摘要', tax: '課税売上' },
        { number: 2, side: '借方', account: '普通預金/本店', amount: '500.29', description: null },
        { number: 3, side: '貸方', account: '普通預金', amount: '1,500.3', description: null },
      ],
    })
  })

  it('取得失敗・仕訳なし・明細なしを表示状態と区別する', async () => {
    readEntry.mockRejectedValueOnce(new Error('offline')).mockResolvedValueOnce(null)
      .mockResolvedValueOnce({ ...entry, journal_lines: [] })
    const { request, current } = setup()

    await request.open({ ...target, lineId: 'first' })
    expect(current()).toEqual({ status: 'error', message: '仕訳を取得できませんでした。' })
    await request.open({ ...target, lineId: 'first' })
    expect(current()).toEqual({ status: 'missing', message: '仕訳が見つかりません（他の操作で削除された可能性があります）' })
    await request.open({ ...target, lineId: 'first' })
    expect(current()).toEqual({ status: 'error', message: '仕訳の明細を取得できませんでした。' })
  })

  it('取得後の会社確認に失敗した仕訳を表示しない', async () => {
    readEntry.mockResolvedValue(entry)
    assertCompany.mockImplementationOnce(() => {}).mockImplementationOnce(() => { throw new Error('会社を変更しました') })
    const { request, current } = setup()

    await request.open({ ...target, lineId: 'first' })
    expect(assertCompany).toHaveBeenCalledTimes(2)
    expect(current()).toMatchObject({ status: 'error' })
  })
})
