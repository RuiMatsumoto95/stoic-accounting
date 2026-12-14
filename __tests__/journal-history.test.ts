import { beforeEach, describe, expect, it, vi } from 'vitest'
import Papa from 'papaparse'

const mocks = vi.hoisted(() => ({ rpc: vi.fn(), assertCompany: vi.fn() }))
vi.mock('@/lib/supabase', () => ({ supabase: { rpc: mocks.rpc } }))
vi.mock('@/lib/company-guard', () => ({ assertActiveCompany: mocks.assertCompany }))

import {
  buildJournalHistoryCsv, getJournalEntryHistory, searchJournalEntryHistories, type JournalHistoryVersion,
} from '@/lib/journal-history'

const entryId = '12345678-1111-2222-3333-123456789abc'
const filters = { entryId, dateFrom: '', dateTo: '', referenceNumber: '', keyword: '' }
const stamp = '2026-12-03T16:02:03Z'
const line = { id: 'line', line_number: 1, side: 'DEBIT' as const, account_id: 'missing', amount: 100, tax_code: 'tax', description: null }

function version(version_no: number, op: JournalHistoryVersion['op'] = 'UPDATE', lines = [line]): JournalHistoryVersion {
  return {
    version_no, op, recorded_at: stamp, period_id: 'period',
    snapshot: { entry: { date: '2026-11-01', description: '摘要', supplement: '補足', reference_number: 7, created_at: null }, lines },
  }
}

beforeEach(() => {
  mocks.rpc.mockReset()
  mocks.assertCompany.mockReset()
})

describe('会社を指定した仕訳履歴の取得', () => {
  it('検索条件を型付き引数で渡し、指定会社にないIDの検索・詳細を空の結果として返す', async () => {
    mocks.rpc.mockResolvedValue({ data: [], error: null })
    await expect(searchJournalEntryHistories('company-a', { ...filters, referenceNumber: '17', keyword: ' a%_ ' }, 50)).resolves.toEqual([])
    await expect(getJournalEntryHistory('company-a', entryId)).resolves.toEqual([])
    expect(mocks.rpc).toHaveBeenNthCalledWith(1, 'search_journal_entry_histories', {
      p_company_id: 'company-a', p_entry_id: entryId, p_date_from: null, p_date_to: null,
      p_reference_number: 17, p_keyword: 'a%_', p_limit: 50, p_offset: 50,
    })
    expect(mocks.rpc).toHaveBeenNthCalledWith(2, 'get_journal_entry_history', {
      p_company_id: 'company-a', p_entry_id: entryId, p_after_version_no: 0, p_limit: 200,
    })
  })

  it('途中のページがAPI側の上限で短くても、空ページまで1,003版を重複なく読む', async () => {
    const all = Array.from({ length: 1003 }, (_, index) => version(index + 1))
    mocks.rpc.mockImplementation(async (_name, params) => ({
      data: all.slice(params.p_after_version_no, params.p_after_version_no + 150), error: null,
    }))
    await expect(getJournalEntryHistory('company-a', entryId)).resolves.toEqual(all)
    expect(mocks.rpc.mock.calls.map(([, params]) => params.p_after_version_no)).toEqual([0, 150, 300, 450, 600, 750, 900, 1003])
  })

  it('応答時に会社が切り替わっていれば、受け取ったデータを返さない', async () => {
    mocks.assertCompany.mockImplementationOnce(() => {}).mockImplementationOnce(() => { throw new Error('STALE_COMPANY') })
    mocks.rpc.mockResolvedValue({ data: [version(1)], error: null })
    await expect(getJournalEntryHistory('company-a', entryId)).rejects.toThrow('STALE_COMPANY')
    expect(mocks.rpc).toHaveBeenCalledTimes(1)
  })

  it('続きの取得失敗や進まないカーソルを、全版の取得成功として扱わない', async () => {
    mocks.rpc.mockResolvedValueOnce({ data: [version(1)], error: null })
      .mockResolvedValueOnce({ data: null, error: { code: 'P0001', message: 'INVALID_JOURNAL_HISTORY_PAGE' } })
    await expect(getJournalEntryHistory('company-a', entryId)).rejects.toMatchObject({ code: 'INVALID_JOURNAL_HISTORY_PAGE' })
    mocks.rpc.mockResolvedValue({ data: [version(1)], error: null })
    await expect(getJournalEntryHistory('company-a', entryId)).rejects.toMatchObject({ code: 'DB_QUERY_FAILED' })
    mocks.rpc.mockResolvedValue({ data: null, error: null })
    await expect(searchJournalEntryHistories('company-a', filters, 0)).rejects.toMatchObject({ code: 'DB_QUERY_FAILED' })
  })
})

it('画面が使う全版の版数と明細数をCSVでも保ち、明細のない版も識別できる', () => {
  const versions = [version(1, 'BASELINE', []), version(2), version(3, 'DELETE', [line, { ...line, line_number: 2 }])]
  versions[1].snapshot.entry.entry_origin = 'MANUAL'
  versions[2].snapshot.entry.entry_origin = 'CSV_IMPORT'
  versions[2].snapshot.entry.csv_import_batch_id = entryId
  const names = { accounts: new Map<string, string>(), taxCodes: new Map([['tax', '課税']]) }
  const csv = Papa.parse<Record<string, string>>(buildJournalHistoryCsv(entryId, versions, names), { header: true })
  expect(csv.errors).toEqual([])
  expect(new Set(csv.data.map(row => row.版番号)).size).toBe(versions.length)
  expect(csv.data.filter(row => row.明細行).length).toBe(versions.flatMap(item => item.snapshot.lines).length)
  expect(csv.data[0]).toMatchObject({
    固定ID: entryId, 操作: '移行時点の状態', 記録日時: '2026/12/04 01:02:03', 入力日時: '入力日時不明', 生成元: '不明（既存）',
  })
  expect(csv.data[1]).toMatchObject({ 科目ID: 'missing', 科目名: 'missing', 税区分: '課税', 生成元: '手入力' })
  expect(csv.data[3]).toMatchObject({ 操作: '削除', 生成元: `CSV取込（${entryId}）` })
})

it('改称後も版に記録された名称とコードを使い、旧い版は現在名を参考表示する', () => {
  const names = { accounts: new Map([[line.account_id, '現在の親/現在の補助']]), taxCodes: new Map<string, string>() }
  const saved = { ...line, account_name: '当時の補助', account_code: '100-1',
    parent_account_id: 'parent', parent_account_name: '当時の親', parent_account_code: '100' }
  const csv = Papa.parse<Record<string, string>>(buildJournalHistoryCsv(entryId, [version(1), version(2, 'UPDATE', [saved])], names), { header: true })
  expect(csv.data[0]).toMatchObject({ 科目名: '現在の親/現在の補助', 科目コード: '', 親科目コード: '', 科目名の出典: '当時の名称なし' })
  expect(csv.data[1]).toMatchObject({ 科目名: '当時の親/当時の補助', 科目コード: '100-1', 親科目コード: '100', 科目名の出典: '記録時点の名称' })
})
