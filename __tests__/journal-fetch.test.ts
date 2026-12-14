import { beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('@/lib/supabase', () => ({ supabase: { from: vi.fn(), rpc: vi.fn() } }))

import { supabase } from '@/lib/supabase'
import { readJournalEntries, readJournalEntryForEdit, readSavedJournalInputTimestamp } from '@/lib/journal-fetch'
import { applyJournalFetch, applySavedJournalInputTimestamp, commitEntry } from '@/lib/journal-order'
import type { JournalEntryWithLines } from '@/components/journals/JournalForm'
import { liveAccountNames } from './helpers/company-supabase'

const params = { dateFrom: '', dateTo: '', amountMin: '', amountMax: '', keyword: '', accountId: '', descriptionMode: '', referenceNumber: '' }
const from = vi.mocked(supabase.from)
let entriesError: { message: string } | null
let linesError: { message: string } | null
let headers: { id: string }[]
const orders: [string, unknown][] = []

beforeEach(() => {
  vi.mocked(supabase.rpc).mockResolvedValue(liveAccountNames('company', 'period', []) as never)
  entriesError = null
  linesError = null
  headers = []
  orders.length = 0
  from.mockReset()
  from.mockImplementation(table => {
    const data = table === 'journal_entries' ? headers : []
    const result = { data, count: data.length, error: table === 'journal_lines' ? linesError : table === 'journal_entries' ? entriesError : null }
    const query = {
      select: () => query, eq: () => query, gte: () => query, lte: () => query,
      ilike: () => query, in: () => query, range: () => query, overrideTypes: () => query,
      order: (column: string, options: unknown) => {
        if (table === 'journal_entries') orders.push([column, options])
        return query
      },
      then: (resolve: (value: typeof result) => unknown) => Promise.resolve(result).then(resolve),
    }
    return query as unknown as ReturnType<typeof supabase.from>
  })
})

describe('readJournalEntries', () => {
  it('日付→伝票番号（NULLは最後）→作成日時→IDで取得する', async () => {
    await readJournalEntries('period', params, 'company')
    expect(orders).toEqual([
      ['date', { ascending: true }],
      ['reference_number', { ascending: true, nullsFirst: false }],
      ['created_at', { ascending: true }],
      ['id', { ascending: true }],
    ])
  })

  it('正常な0件と取得失敗を区別する', async () => {
    expect(await readJournalEntries('period', params, 'company')).toMatchObject({ ok: true, entries: [] })
    entriesError = { message: '取得失敗' }
    expect(await readJournalEntries('period', params, 'company')).toMatchObject({ ok: false, error: entriesError })
  })

  it('金額・科目検索の明細取得エラーを0件にしない', async () => {
    linesError = { message: '明細取得失敗' }
    headers = [{ id: 'entry' }]
    const result = await readJournalEntries('period', { ...params, amountMin: '100' }, 'company')
    expect(result).toMatchObject({ ok: false, error: linesError })
    const current = [{ id: 'visible' }] as JournalEntryWithLines[]
    expect(applyJournalFetch(current, result, { seq: 1, latestSeq: 1, keepIds: new Set(), keepOrder: false })).toBe(current)
  })

  it('ヘッダーがある仕訳の明細が0件の場合は取得失敗', async () => {
    headers = [{ id: 'entry' }]
    expect(await readJournalEntries('period', params, 'company')).toMatchObject({ ok: false, error: { code: 'DB_QUERY_FAILED' } })
  })

  it('通信の例外も失敗として返す', async () => {
    const error = new Error('通信失敗')
    from.mockImplementation(() => { throw error })
    expect(await readJournalEntries('period', params, 'company')).toEqual({ ok: false, error })
  })
})

describe('readJournalEntryForEdit', () => {
  const input = { companyId: 'company', periodId: 'period', entryId: 'entry' }
  const entry = { id: 'entry', updated_at: '2026-11-30T01:02:03.123456+00:00', journal_lines: [{ id: 'line' }] }

  function mockEntry(data: typeof entry | null, count: number) {
    const entryQuery = { select: vi.fn().mockReturnThis(), eq: vi.fn().mockReturnThis(), maybeSingle: vi.fn().mockResolvedValue({ data, error: null }) }
    const countQuery = { select: vi.fn().mockReturnThis(), eq: vi.fn().mockReturnThis(), then: (resolve: (value: unknown) => unknown) => Promise.resolve({ count, error: null }).then(resolve) }
    from.mockImplementation(table => (table === 'journal_entries' ? entryQuery : countQuery) as unknown as ReturnType<typeof supabase.from>)
    return { entryQuery, countQuery }
  }

  it('会社・期・IDで絞り、版を文字列のまま返す', async () => {
    const { entryQuery, countQuery } = mockEntry(entry, 1)
    await expect(readJournalEntryForEdit(input)).resolves.toBe(entry)
    expect(entryQuery.select).toHaveBeenCalledWith(expect.stringContaining('updated_at'))
    expect(entryQuery.eq.mock.calls).toEqual([['company_id', 'company'], ['period_id', 'period'], ['id', 'entry']])
    expect(countQuery.eq.mock.calls).toEqual([['company_id', 'company'], ['entry_id', 'entry']])
  })

  it('明細が欠けている取得は失敗とし、仕訳がないときはnullを返す', async () => {
    mockEntry(entry, 2)
    await expect(readJournalEntryForEdit(input)).rejects.toMatchObject({ code: 'DB_QUERY_FAILED' })
    const { countQuery } = mockEntry(null, 0)
    await expect(readJournalEntryForEdit(input)).resolves.toBeNull()
    expect(countQuery.select).not.toHaveBeenCalled()
  })
})

it('保存確定後の再取得に失敗しても確定行を保持し、再取得で入力日時だけを反映する', async () => {
  const temporary = { id: 'temporary', referenceNumberPending: true } as JournalEntryWithLines
  const saved = { id: 'confirmed', reference_number: 5, inputTimestampStatus: 'loading' } as JournalEntryWithLines
  const query = { select: vi.fn().mockReturnThis(), eq: vi.fn().mockReturnThis(), single: vi.fn() }
  query.single.mockRejectedValueOnce(new Error('通信失敗')).mockResolvedValueOnce({
    data: { created_at: '2026-12-04T00:00:00Z' }, error: null,
  })
  from.mockReturnValue(query as unknown as ReturnType<typeof supabase.from>)
  const committed = commitEntry([temporary], temporary.id, saved)
  const failed = await readSavedJournalInputTimestamp('company', 'period', saved.id)
  const rows = applySavedJournalInputTimestamp(committed, saved.id, failed)
  expect(rows).toEqual([{ ...saved, inputTimestampStatus: 'error' }])

  const retrieved = await readSavedJournalInputTimestamp('company', 'period', saved.id)
  expect(applySavedJournalInputTimestamp(rows, saved.id, retrieved)).toEqual([
    { ...saved, inputTimestampStatus: undefined, created_at: '2026-12-04T00:00:00Z' },
  ])
  expect(query.select.mock.calls).toEqual([['created_at'], ['created_at']])
  expect(query.eq.mock.calls.slice(0, 3)).toEqual([['company_id', 'company'], ['period_id', 'period'], ['id', saved.id]])
})
