import { beforeEach, describe, expect, it, vi } from 'vitest'
import { fetchStagingRows, type StagingRow } from '@/lib/csv-import'
import { countStagingEntries, getStagingEntryIssue, getStagingPage, getStagingRegistrationIssue, groupStagingRows, selectStagingRange } from '@/lib/csv-import-groups'

const from = vi.hoisted(() => vi.fn())
vi.mock('@/lib/supabase', () => ({ supabase: { from } }))

function row(id: string, overrides: Partial<StagingRow> = {}): StagingRow {
  return {
    id, created_at: null, raw_date: '2026-04-01', raw_description: '',
    entry_group_id: null, group_seq: null, group_line_count: null, source_row: null,
    raw_debit_account: '', raw_debit_sub_account: '', raw_debit_tax_code: '', raw_debit_amount: 30,
    raw_credit_account: '', raw_credit_sub_account: '', raw_credit_tax_code: '', raw_credit_amount: 30,
    predicted_account_id: 'debit', debit_sub_account_id: null, debit_tax_code_id: null,
    counter_account_id: 'credit', credit_sub_account_id: null, credit_tax_code_id: null,
    parse_warnings: null, is_processed: false, ...overrides,
  }
}

const debit = row('debit-line', {
  entry_group_id: 'group', group_seq: 1, group_line_count: 2, raw_credit_amount: 0, counter_account_id: null,
})
const credit = row('credit-line', {
  entry_group_id: 'group', group_seq: 2, group_line_count: 2, raw_debit_amount: 0, predicted_account_id: null,
})

describe('複合仕訳の表示と本登録可否', () => {
  it('取得順の最初の位置にまとめ、同じ元行から分割した明細も group_seq 順にする', () => {
    const rows = [row('first'), credit, row('later'), debit]
    const entries = groupStagingRows(rows)
    expect(entries.map(entry => entry.rows.map(item => item.id))).toEqual([
      ['first'], ['debit-line', 'credit-line'], ['later'],
    ])
    expect(rows.map(item => item.id)).toEqual(['first', 'credit-line', 'later', 'debit-line'])
    expect(countStagingEntries(rows)).toBe(3)
    expect(getStagingRegistrationIssue(entries)).toBeNull()
  })

  it('予定行数の不足や食い違いがあれば画面で本登録を止める', () => {
    expect(getStagingRegistrationIssue(groupStagingRows([debit]))).toBe('missing-lines')
    expect(getStagingRegistrationIssue(groupStagingRows([debit, { ...credit, group_line_count: 3 }]))).toBe('missing-lines')
  })

  it('グループなしの行は両側、複合仕訳は金額のある側だけの科目を必須にする', () => {
    const incomplete = row('single', { raw_credit_amount: 0, counter_account_id: null })
    expect(getStagingRegistrationIssue(groupStagingRows([incomplete]))).toBe('missing-accounts')
    expect(getStagingRegistrationIssue(groupStagingRows([{ ...debit, predicted_account_id: null }, credit]))).toBe('missing-accounts')
    expect(getStagingRegistrationIssue(groupStagingRows([debit, { ...credit, counter_account_id: null }]))).toBe('missing-accounts')
    expect(getStagingRegistrationIssue(groupStagingRows([debit, credit]))).toBeNull()
    expect(getStagingRegistrationIssue([])).toBe('empty')
  })

  it('仕訳ごとに明細不足と科目不足を返し、バッチでは明細不足を優先する', () => {
    const entries = groupStagingRows([row('incomplete', { predicted_account_id: null }), debit])
    expect(entries.map(getStagingEntryIssue)).toEqual(['missing-accounts', 'missing-lines'])
    expect(getStagingRegistrationIssue(entries)).toBe('missing-lines')
  })
})

describe('確認一覧の表示ページ', () => {
  const first = Array.from({ length: 49 }, (_, i) => row(`single-${i}`))

  it('50件目の複合仕訳を分けず、件数が減ったら最後のページに丸める', () => {
    const entries = groupStagingRows([...first, credit, row('last'), debit])
    const page = getStagingPage(entries, 0, false)
    expect(page.entries).toHaveLength(50)
    expect(page.entries[49].rows.map(line => line.id)).toEqual([debit.id, credit.id])
    expect(page).toMatchObject({ start: 0, end: 50, total: 51, pageCount: 2 })
    expect(getStagingPage(entries, 1, false).entries[0].rows[0].id).toBe('last')
    expect(getStagingPage(entries.slice(0, -1), 1, false)).toMatchObject({ page: 0, start: 0, end: 50, total: 50, pageCount: 1 })
  })

  it('明細や科目の不足、明細に保存済みの警告がある仕訳を数える', () => {
    const warned = { ...credit, entry_group_id: 'warned', parse_warnings: ['税区分警告'] }
    const entries = groupStagingRows([
      ...first, debit, row('missing-account', { counter_account_id: null }),
      { ...debit, id: 'warned-debit', entry_group_id: 'warned' }, warned,
    ])
    const visible = getStagingPage(entries, 2, true)
    expect(visible).toMatchObject({ page: 0, start: 0, end: 3, total: 3 })
    expect(visible.entries.map(entry => entry.rows.map(line => line.id))).toEqual([
      [debit.id], ['missing-account'], ['warned-debit', warned.id],
    ])
    expect(getStagingEntryIssue(visible.entries[2])).toBeNull()
    expect(getStagingRegistrationIssue([visible.entries[2]])).toBeNull()
    expect(getStagingPage(groupStagingRows(first), 0, true)).toMatchObject({ total: 0, entries: [] })
  })
})

describe('未処理一覧のページ取得', () => {
  const query = { select: vi.fn(), eq: vi.fn(), not: vi.fn(), order: vi.fn(), range: vi.fn() }

  beforeEach(() => {
    vi.resetAllMocks()
    from.mockReturnValue(query)
    query.select.mockReturnValue(query)
    query.eq.mockReturnValue(query)
    query.not.mockReturnValue(query)
    query.order.mockReturnValue(query)
  })

  it('会社で絞り、固定順で1000行を超えて取得し、ページをまたいだ仕訳を組み直す', async () => {
    const data = [...Array.from({ length: 999 }, (_, i) => row('single-' + i)), credit, debit, row('last')]
    query.range.mockImplementation(async (start: number, end: number) => ({ data: data.slice(start, end + 1), count: data.length, error: null }))
    const rows = await fetchStagingRows('company-a')
    expect(rows).toHaveLength(1002)
    expect(query.range.mock.calls).toEqual([[0, 999], [1000, 1999]])
    expect(from.mock.calls).toEqual([['import_staging'], ['import_staging']])
    expect(query.eq.mock.calls).toEqual([['company_id', 'company-a'], ['company_id', 'company-a']])
    expect(query.not.mock.calls).toEqual([['is_processed', 'is', true], ['is_processed', 'is', true]])
    const expectedOrder = [
      ['raw_date', { ascending: true }],
      ['created_at', { ascending: true, nullsFirst: true }],
      ['source_row', { ascending: true, nullsFirst: false }],
      ['id', { ascending: true }],
    ]
    expect(query.order.mock.calls).toEqual([...expectedOrder, ...expectedOrder])
    expect(groupStagingRows(rows)[999].rows.map(item => item.id)).toEqual(['debit-line', 'credit-line'])
  })

  it('2ページ目で失敗した場合は途中の結果を返さない', async () => {
    const error = new Error('取得失敗')
    query.range.mockResolvedValueOnce({ data: Array.from({ length: 1000 }, (_, i) => row(String(i))), count: 1001, error: null })
      .mockResolvedValueOnce({ data: null, error })
    await expect(fetchStagingRows('company-a')).rejects.toBe(error)
  })
})

describe('既存取込の範囲選択', () => {
  const ids = ['a', 'b', 'c', 'd', 'e']

  it('基準がなければ1件だけ切り替える', () => {
    expect([...selectStagingRange(new Set(['a']), ids, 2, true, null)]).toEqual(['a', 'c'])
    expect([...selectStagingRange(new Set(['a', 'c']), ids, 2, false, null)]).toEqual(['a'])
  })

  it('基準から今回の行までを同じ状態にそろえる', () => {
    expect([...selectStagingRange(new Set(), ids, 3, true, 1)].sort()).toEqual(['b', 'c', 'd'])
    expect([...selectStagingRange(new Set(), ids, 1, true, 3)].sort()).toEqual(['b', 'c', 'd'])
    expect([...selectStagingRange(new Set(ids), ids, 3, false, 1)].sort()).toEqual(['a', 'e'])
  })

  it('一覧の範囲外になった基準は使わず、元の選択も変更しない', () => {
    const selected = new Set(['a'])
    expect([...selectStagingRange(selected, ids, 4, true, 9)].sort()).toEqual(['a', 'e'])
    expect([...selected]).toEqual(['a'])
  })
})
