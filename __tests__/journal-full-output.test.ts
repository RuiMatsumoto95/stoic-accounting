import { beforeEach, describe, expect, it, vi } from 'vitest'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { JournalPrintContent } from '@/components/journals/JournalPrint'
import { EMPTY_SEARCH } from '@/components/journals/JournalSearch'
import { readJournalEntries } from '@/lib/journal-fetch'
import { buildJournalsCsv } from '@/lib/csv-export'
import { getJournalReport } from '@/lib/reports/journal'
import { supabase } from '@/lib/supabase'

vi.mock('@/lib/supabase', () => ({ supabase: { from: vi.fn() } }))

const companyId = 'company-a'
const periodId = 'period-a'
const createdAt = '2026-12-04T00:00:00Z'
const parent = { company_id: companyId, id: 'account-0000', name: '売上', parent_id: null }
const child = { company_id: companyId, id: 'account-9999', name: '国内', parent_id: parent.id }
const counter = { company_id: companyId, id: 'account-0001', name: '現金', parent_id: null }

function header(number: number, attrs: Record<string, unknown> = {}) {
  return {
    company_id: companyId, period_id: periodId, id: `00000000-0000-4000-8000-${String(number).padStart(12, '0')}`,
    date: '2026-04-01', description: '照合用取引', created_at: createdAt,
    reference_number: number + 1, supplement: '', is_opening_balance: false, ...attrs,
  }
}

function line(entryId: string, index: number, side: 'DEBIT' | 'CREDIT', amount: number, account: typeof counter | typeof child = counter) {
  return { company_id: companyId, id: `${entryId}-${index}`, entry_id: entryId, line_number: index,
    side, amount, tax_code: null, description: null, account_id: account.id, accounts: account }
}

type Row = Record<string, unknown>
type Table = 'journal_entries' | 'journal_lines' | 'accounts' | 'fiscal_periods' | 'tax_codes'
let tables: Record<Table, Row[]>
let fault: (table: Table, offset: number, rows: Row[]) => { data: Row[] | null; count: number | null; error: unknown } | undefined
const requests: { table: Table; offset: number; idChunk?: string[] }[] = []

beforeEach(() => {
  tables = {
    journal_entries: [], journal_lines: [], accounts: [parent, child, counter],
    fiscal_periods: [{ id: periodId, company_id: companyId, name: '検証期' }], tax_codes: [],
  }
  fault = () => undefined
  requests.length = 0
  vi.mocked(supabase.from).mockImplementation(name => {
    const table = name as Table
    const predicates: ((row: Row) => boolean)[] = []
    const ordering: string[] = []
    let idChunk: string[] | undefined
    const query = {
      select: () => query,
      eq: (key: string, value: string) => { predicates.push(row => row[key] === value); return query },
      gte: (key: string, value: string) => { predicates.push(row => String(row[key]) >= value); return query },
      lte: (key: string, value: string) => { predicates.push(row => String(row[key]) <= value); return query },
      ilike: (key: string, value: string) => {
        predicates.push(row => String(row[key]).toLowerCase().includes(value.slice(1, -1).toLowerCase()))
        return query
      },
      is: (key: string, value: null) => { predicates.push(row => row[key] === value); return query },
      in: (key: string, values: string[]) => {
        idChunk = values
        predicates.push(row => values.includes(String(row[key])))
        return query
      },
      order: (key: string) => { ordering.push(key); return query },
      overrideTypes: () => query,
      single: async () => ({ data: tables[table].find(row => predicates.every(matches => matches(row))) ?? null, error: null }),
      range: async (offset: number, end: number) => {
        requests.push({ table, offset, idChunk })
        const rows = tables[table].filter(row => predicates.every(matches => matches(row))).sort((a, b) => {
          for (const key of ordering) {
            if (a[key] === b[key]) continue
            if (a[key] == null) return 1
            if (b[key] == null) return -1
            if (typeof a[key] === 'number' && typeof b[key] === 'number') return a[key] - b[key]
            return String(a[key]).localeCompare(String(b[key]))
          }
          return 0
        })
        const data = rows.slice(offset, Math.min(end + 1, offset + 500))
        return fault(table, offset, data) ?? { data, count: rows.length, error: null }
      },
      then: (resolve: (result: { data: Row[]; error: null }) => unknown) =>
        Promise.resolve({ data: tables[table], error: null }).then(resolve),
    }
    // PostgREST の range/overrideTypes はどちらも同じ thenable を返す。
    const range = query.range
    let page: ReturnType<typeof range> | undefined
    const then = query.then
    return Object.assign(query, {
      range: (offset: number, end: number) => { page = range(offset, end); return query },
      then: (resolve: (result: unknown) => unknown) => page ? page.then(resolve) : then(resolve),
    }) as unknown as ReturnType<typeof supabase.from>
  })
})

function summary(rows: { id: string; debit: number | null; credit: number | null }[]) {
  const entries = new Map<string, { debitCount: number; creditCount: number; debitSum: number; creditSum: number }>()
  for (const { id, debit, credit } of rows) {
    const entry = entries.get(id) ?? { debitCount: 0, creditCount: 0, debitSum: 0, creditSum: 0 }
    if (debit !== null) { entry.debitCount++; entry.debitSum += debit }
    if (credit !== null) { entry.creditCount++; entry.creditSum += credit }
    entries.set(id, entry)
  }
  return entries
}

describe('仕訳帳の全件出力', () => {
  it('500行上限で1,001仕訳と上限を超える複合仕訳をすべて照合できる', async () => {
    const headers = Array.from({ length: 1001 }, (_, index) => header(index, { is_opening_balance: index === 0 }))
    tables.journal_entries = [...headers].reverse()
    tables.journal_entries.push(header(1001, { period_id: 'other' }), header(1002, { company_id: 'other' }))
    for (const { id } of headers.slice(1)) {
      tables.journal_lines.push(line(id, 1, 'DEBIT', 100), line(id, 2, 'CREDIT', 100, child))
    }
    const compoundId = headers[0].id
    tables.journal_lines.push(line(compoundId, 1, 'CREDIT', 501))
    for (let index = 2; index <= 502; index++) tables.journal_lines.push(line(compoundId, index, 'DEBIT', 1))

    const result = await readJournalEntries(periodId, EMPTY_SEARCH, companyId)
    if (!result.ok) throw result.error
    const { entries, accounts } = result
    expect(entries.map(entry => entry.id)).toEqual(headers.map(entry => entry.id))
    expect(entries[0].journal_lines).toHaveLength(502)
    expect(entries[0].created_at).toBe(createdAt)
    expect(requests.filter(request => request.table === 'journal_entries').map(request => request.offset)).toEqual([0, 500, 1000])
    const lineRequests = requests.filter(request => request.table === 'journal_lines')
    expect(lineRequests.every(request => request.idChunk && request.idChunk.length <= 100)).toBe(true)
    expect(lineRequests.some(request => request.offset === 500)).toBe(true)

    const screen = summary(entries.flatMap(entry => entry.journal_lines.map(row => ({
      id: entry.id, debit: row.side === 'DEBIT' ? row.amount : null, credit: row.side === 'CREDIT' ? row.amount : null,
    }))))
    const report = await getJournalReport({ periodId, periodName: '' })
    const pdf = summary(report.rows.map(row => ({ id: row.entryId, debit: row.debitAmount, credit: row.creditAmount })))
    const [csvHeader, ...csvRows] = buildJournalsCsv(entries, accounts).trimEnd().split('\r\n')
    const csv = summary(csvRows.map(row => {
      const fields = row.split(',')
      return { id: fields[10], debit: fields[6] ? Number(fields[6]) : null, credit: fields[9] ? Number(fields[9]) : null }
    }))
    expect(csvHeader).toContain('固定ID,入力日時')
    expect(pdf).toEqual(screen)
    expect(csv).toEqual(screen)
    expect(report.rows.at(-1)?.createdAt).toBe(createdAt)
    expect(csvRows.at(-1)).toContain('2026/12/04 09:00:00')
    expect(screen.get(compoundId)).toEqual({ debitCount: 501, creditCount: 1, debitSum: 501, creditSum: 501 })
    const print = renderToStaticMarkup(createElement(JournalPrintContent, {
      data: { entries, accounts, conditions: '' }, periodName: '検証期', taxCodes: [],
    }))
    expect(print.match(/<tr>/g)).toHaveLength(report.rows.length + 1)
    expect(print).toContain(headers.at(-1)?.id)
    expect(print).toContain('2026/12/04 09:00:00')
  })

  it('親科目の読込を完了し、日付・摘要と同一明細上の科目・金額に一致する仕訳をすべて出す', async () => {
    for (let index = 2; index <= 501; index++) {
      tables.accounts.push({ company_id: companyId, id: `account-${String(index).padStart(4, '0')}`, name: '追加科目', parent_id: null })
    }
    const included = header(1, { reference_number: null })
    const first = header(0)
    const differentLines = header(2)
    const outside = header(3, { date: '2026-04-02' })
    const otherDescription = header(4, { description: '対象外' })
    tables.journal_entries = [included, outside, differentLines, otherDescription, first]
    for (const entry of [included, first, differentLines, outside, otherDescription]) {
      const matched = entry.id !== differentLines.id
      tables.journal_lines.push(line(entry.id, 1, 'DEBIT', matched ? 100 : 60, child),
        line(entry.id, 2, 'DEBIT', 100), line(entry.id, 3, 'CREDIT', matched ? 200 : 160))
    }
    const params = { ...EMPTY_SEARCH, accountId: parent.id, amountMin: '100', amountMax: '100',
      dateFrom: '2026-04-01', dateTo: '2026-04-01', keyword: '照合用' }
    const screen = await readJournalEntries(periodId, params, companyId)
    if (!screen.ok) throw screen.error
    expect(screen.entries.map(entry => [entry.id, entry.journal_lines.length])).toEqual([[first.id, 3], [included.id, 3]])
    expect(requests.filter(request => request.table === 'accounts').map(request => request.offset)).toEqual([0, 500])
    const pdf = await getJournalReport({ periodId, periodName: '', ...params })
    expect(pdf.rows.map(row => row.entryId)).toEqual([first.id, first.id, included.id, included.id])
    expect(pdf.rows[0].debitAccountDisplay).toBe('売上/国内')
  })

  it('摘要の空欄と伝票番号なしで、画面・PDF・CSV・印刷が同じ仕訳を出し、空欄以外の明細は取得しない', async () => {
    const blank = header(0, { description: '', reference_number: null })
    const spaces = header(1, { description: ' 　', reference_number: 5 })
    const numberless = header(2, { description: '番号なし取引', reference_number: null })
    const other = header(3)
    tables.journal_entries = [blank, spaces, numberless, other]
    for (const { id } of tables.journal_entries) {
      tables.journal_lines.push(line(String(id), 1, 'DEBIT', 100), line(String(id), 2, 'CREDIT', 100))
    }
    const cases = [
      [{ descriptionMode: 'empty' }, [spaces.id, blank.id]], // 同じ日付では伝票番号順で、NULLは最後
      [{ referenceNumber: 'none' }, [blank.id, numberless.id]],
      [{ descriptionMode: 'empty', referenceNumber: 'none' }, [blank.id]],
    ] as const
    for (const [conditions, expected] of cases) {
      requests.length = 0
      const params = { ...EMPTY_SEARCH, ...conditions }
      const screen = await readJournalEntries(periodId, params, companyId)
      if (!screen.ok) throw screen.error
      expect(screen.entries.map(entry => entry.id)).toEqual(expected)
      const lineIds = requests.filter(request => request.table === 'journal_lines').flatMap(request => request.idChunk ?? [])
      expect(new Set(lineIds)).toEqual(new Set(expected))
      const pdf = await getJournalReport({ periodId, periodName: '', ...params })
      expect([...new Set(pdf.rows.map(row => row.entryId))]).toEqual(expected)
      expect(pdf.filters).toMatchObject(conditions)
      const csvIds = buildJournalsCsv(screen.entries, screen.accounts).trimEnd().split('\r\n').slice(1).map(row => row.split(',')[10])
      expect([...new Set(csvIds)]).toEqual(expected)
      const print = renderToStaticMarkup(createElement(JournalPrintContent, {
        data: { entries: screen.entries, accounts: screen.accounts, conditions: '' }, periodName: '検証期', taxCodes: [],
      }))
      for (const { id } of tables.journal_entries) expect(print.includes(String(id))).toBe(expected.includes(id as never))
    }
  })

  it('摘要の空欄とキーワードの同時指定は、取得前に画面・PDFとも拒否する', async () => {
    const params = { ...EMPTY_SEARCH, descriptionMode: 'empty', keyword: '照合用' }
    const screen = await readJournalEntries(periodId, params, companyId)
    expect(screen).toMatchObject({ ok: false, error: expect.objectContaining({ message: '摘要のキーワードと空欄は同時に指定できません。' }) })
    await expect(getJournalReport({ periodId, periodName: '', ...params })).rejects.toThrow('同時に指定できません')
    expect(requests.filter(request => request.table === 'journal_entries')).toEqual([])
  })

  it.each(['途中ページの失敗', '途中の空ページ', '明細ID重複', '科目取得の失敗'] as const)('%sを取得失敗にする', async mode => {
    const { id } = header(0)
    tables.journal_entries = [header(0)]
    tables.journal_lines = Array.from({ length: 502 }, (_, index) => line(id, index, index === 0 ? 'CREDIT' : 'DEBIT', index === 0 ? 501 : 1))
    fault = (table, offset, rows) => {
      if (mode === '科目取得の失敗' && table === 'accounts') return { data: null, count: null, error: new Error('科目失敗') }
      if (table !== 'journal_lines') return
      if (mode === '途中ページの失敗' && offset === 500) return { data: null, count: null, error: new Error('途中失敗') }
      if (mode === '途中の空ページ' && offset === 500) return { data: [], count: 502, error: null }
      if (mode === '明細ID重複' && offset === 0) return { data: [rows[0], ...rows.slice(0, -1)], count: 502, error: null }
    }
    const result = await readJournalEntries(periodId, { ...EMPTY_SEARCH, accountId: parent.id }, companyId)
    expect(result).toMatchObject({ ok: false, error: expect.any(Error) })
  })
})
