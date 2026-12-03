import { describe, expect, it } from 'vitest'
import type { JournalEntryWithLines } from '@/components/journals/JournalForm'
import { isJournalEntryUnchanged } from '@/lib/journal-unchanged'

const line = (id: string, line_number: number, side: 'DEBIT' | 'CREDIT', account_id: string, amount: number, tax_code: string | null = null) => ({
  id, line_number, side, account_id, amount, tax_code, description: null, accounts: null,
})
const original = {
  id: 'entry', date: '2026-11-30', reference_number: 2, description: '架空の摘要', supplement: null, is_opening_balance: false,
  journal_lines: [line('a', 1, 'DEBIT', 'x', 100), line('b', 2, 'CREDIT', 'y', 100)],
} as unknown as JournalEntryWithLines
const copy = (patch: Partial<JournalEntryWithLines> = {}) => ({ ...original, journal_lines: original.journal_lines.map(l => ({ ...l })), ...patch }) as JournalEntryWithLines

describe('isJournalEntryUnchanged', () => {
  it('開いて離れただけなら変更なし（伝票番号の入力欄は同じ値）', () => {
    expect(isJournalEntryUnchanged(original, copy(), 2)).toBe(true)
    expect(isJournalEntryUnchanged(original, copy(), null)).toBe(true)
    expect(isJournalEntryUnchanged(original, copy({ supplement: '' }), 2)).toBe(true)
  })

  it('日付・摘要・補足・伝票番号の変更は変更あり', () => {
    expect(isJournalEntryUnchanged(original, copy({ date: '2026-12-01' }), 2)).toBe(false)
    expect(isJournalEntryUnchanged(original, copy({ description: '別' }), 2)).toBe(false)
    expect(isJournalEntryUnchanged(original, copy({ supplement: '補足' }), 2)).toBe(false)
    expect(isJournalEntryUnchanged(original, copy(), 3)).toBe(false)
  })

  it('科目・金額・税区分・明細数の変更は変更あり', () => {
    const changed = (fn: (lines: JournalEntryWithLines['journal_lines']) => void) => {
      const e = copy(); fn(e.journal_lines); return e
    }
    expect(isJournalEntryUnchanged(original, changed(l => { l[0].account_id = 'z' }), 2)).toBe(false)
    expect(isJournalEntryUnchanged(original, changed(l => { l[1].amount = 101 }), 2)).toBe(false)
    expect(isJournalEntryUnchanged(original, changed(l => { l[0].tax_code = 'T10' }), 2)).toBe(false)
    expect(isJournalEntryUnchanged(original, changed(l => { l.pop() }), 2)).toBe(false)
  })
})
