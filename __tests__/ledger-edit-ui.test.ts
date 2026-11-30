import { describe, expect, it } from 'vitest'
import { ConflictError, ERROR_CODES } from '@/lib/errors'
import type { JournalEntryForEdit } from '@/lib/journal-fetch'
import { buildLedgerEditSave, prepareLedgerEdit } from '@/lib/ledger-edit'
import { findSavedLedgerRow, fixedCounter, ledgerEditAction, ledgerHasChanges, ledgerKeyAction, ledgerReadOnlyReason, ledgerSaveFailure, nextLedgerCell, shouldSaveOnLedgerBlur } from '@/lib/ledger-edit-ui'

const accountRows = [
  { id: 'parent', parent_id: null }, { id: 'sub1', parent_id: 'parent' },
  { id: 'sub2', parent_id: 'parent' }, { id: 'outside', parent_id: null },
]
const general = { kind: 'ledger', accountId: 'parent' } as const
const subsidiary = { kind: 'subsidiary', accountId: 'sub1' } as const
const line = (id: string, line_number: number, side: 'DEBIT' | 'CREDIT', account_id: string, amount: number) => ({
  id, line_number, side, account_id, amount, tax_code: null, description: null, accounts: null,
})
const entry: JournalEntryForEdit = {
  id: 'entry', date: '2026-11-30', reference_number: 2, description: '架空の摘要', supplement: null, is_opening_balance: false,
  updated_at: '2026-11-30T01:02:03.123456+00:00',
  journal_lines: [line('first', 1, 'DEBIT', 'sub1', 100), line('second', 2, 'CREDIT', 'sub2', 100)],
}
const compound = {
  ...entry,
  journal_lines: [entry.journal_lines[1], line('outside-line', 3, 'DEBIT', 'outside', 30), line('first', 4, 'DEBIT', 'sub1', 70)],
}
const header = { date: entry.date, referenceNumber: null, description: entry.description, supplement: '' }

function start(source: JournalEntryForEdit, scope = general as Parameters<typeof prepareLedgerEdit>[2]) {
  const result = prepareLedgerEdit(source, 'first', scope, accountRows)
  if (!result.ok) throw new Error(result.reason)
  return result.value
}

function key(value: string, overrides: Partial<KeyboardEvent> = {}) {
  return { key: value, isComposing: false, keyCode: 0, ctrlKey: false, metaKey: false, altKey: false,
    shiftKey: false, repeat: false, ...overrides }
}

describe('元帳の編集可否', () => {
  it('画面から編集できない行の理由を返し、版と明細摘要の理由は編集準備時に出る', () => {
    expect(ledgerReadOnlyReason(null, false)).toContain('前期繰越')
    expect(ledgerReadOnlyReason({ is_opening_balance: true }, false)).toContain('期首残高')
    expect(ledgerReadOnlyReason(entry, true)).toBe(ERROR_CODES.PERIOD_CLOSED.message)
    expect(ledgerReadOnlyReason(entry, false)).toBeNull()
    expect(prepareLedgerEdit({ ...entry, updated_at: null }, 'first', general, accountRows))
      .toMatchObject({ ok: false, reason: expect.stringContaining('更新時刻') })
    const withLineDescription = { ...entry, journal_lines: [{ ...entry.journal_lines[0], description: '既存の摘要' }, entry.journal_lines[1]] }
    expect(prepareLedgerEdit(withLineDescription, 'first', general, accountRows))
      .toMatchObject({ ok: false, reason: expect.stringContaining('明細に摘要') })
  })

  it('同じ元帳に出る相手の科目は読み取り専用で、金額の同期と自分の補助科目変更は可能', () => {
    const edit = start(entry)
    expect(fixedCounter(edit)).toBe(true)
    expect(ledgerEditAction(edit, general, 'counter')).toBe('read-only')
    expect(ledgerEditAction(edit, general, 'counterSub')).toBe('read-only')
    expect(ledgerEditAction(edit, general, 'counterTax')).toBe('cell')
    expect(ledgerEditAction(edit, general, 'credit')).toBe('read-only')
    expect(ledgerEditAction(edit, general, 'debit')).toBe('cell')
    expect(buildLedgerEditSave(edit, { kind: 'cell', counter: { account_id: 'parent' } })).toMatchObject({ ok: false })
    const changed = buildLedgerEditSave(edit, { kind: 'cell', own: { account_id: 'parent', amount: '125' } })
    expect(changed).toMatchObject({ ok: true, value: { lines: [{ account_id: 'parent', amount: '125' }, { account_id: 'sub2', amount: '125' }] } })
  })

  it('補助元帳の自分の補助科目は固定し、別の補助科目の相手は編集できる', () => {
    const edit = start(entry, subsidiary)
    expect(ledgerEditAction(edit, subsidiary, 'account')).toBe('read-only')
    expect(ledgerEditAction(edit, subsidiary, 'counter')).toBe('cell')
    expect(buildLedgerEditSave(edit, { kind: 'cell', own: { account_id: 'sub2' } })).toMatchObject({ ok: false })
  })

  it('複合仕訳の金額・相手科目は展開し、固定明細は同じ親の補助科目へも変更・削除できない', () => {
    const edit = start(compound)
    expect(ledgerEditAction(edit, general, 'debit')).toBe('expand')
    expect(ledgerEditAction(edit, general, 'counter')).toBe('expand')
    expect(ledgerEditAction(edit, general, 'counterTax')).toBe('read-only')
    expect(ledgerEditAction(edit, general, 'description')).toBe('cell')
    const lines = edit.lines.map(row => ({ ...row, sourceId: row.id }))
    expect(buildLedgerEditSave(edit, { kind: 'compound', lines: lines.filter(row => row.id !== 'second') })).toMatchObject({ ok: false })
    expect(buildLedgerEditSave(edit, { kind: 'compound', lines: lines.map(row => row.id === 'second' ? { ...row, account_id: 'parent' } : row) }))
      .toMatchObject({ ok: false })
    const unchanged = buildLedgerEditSave(edit, { kind: 'compound', lines })
    if (!unchanged.ok) throw new Error(unchanged.reason)
    expect(ledgerHasChanges(compound, edit, header, unchanged.value.lines, true)).toBe(false)
  })
})

describe('元帳の操作と保存後の復元', () => {
  it('矢印・Tab、編集開始、入力開始、確定、読込中の取消を判定する', () => {
    expect(ledgerKeyAction(key('ArrowDown'), 'view', 'date')).toMatchObject({ kind: 'move' })
    expect(nextLedgerCell(0, 0, 2, 'ArrowDown', false)).toEqual({ row: 1, column: 0 })
    expect(nextLedgerCell(0, 10, 2, 'Tab', false)).toEqual({ row: 1, column: 0 })
    expect(nextLedgerCell(0, 0, 2, 'Tab', true)).toBeNull()
    expect(ledgerKeyAction(key('F2'), 'view', 'date')).toEqual({ kind: 'start' })
    expect(ledgerKeyAction(key('7'), 'view', 'debit')).toEqual({ kind: 'start', text: '7' })
    expect(ledgerKeyAction(key('Enter'), 'edit', 'description')).toEqual({ kind: 'save' })
    expect(ledgerKeyAction(key('Escape'), 'pending', 'date')).toEqual({ kind: 'cancel' })
  })

  it('IME・候補一覧の確定取消を横取りせず、フォーカスが編集行の外へ出たときだけ保存する', () => {
    expect(ledgerKeyAction(key('Enter', { isComposing: true }), 'edit', 'description')).toBeNull()
    expect(ledgerKeyAction(key('Escape', { keyCode: 229 }), 'edit', 'description')).toBeNull()
    expect(ledgerKeyAction(key('Tab'), 'edit', 'description', true)).toEqual({ kind: 'hold-focus' })
    expect(ledgerKeyAction(key('Enter'), 'edit', 'counterTax', false, true)).toBeNull()
    expect(shouldSaveOnLedgerBlur({ inRow: true, inPopup: false, composing: false })).toBe(false)
    expect(shouldSaveOnLedgerBlur({ inRow: false, inPopup: true, composing: false })).toBe(false)
    expect(shouldSaveOnLedgerBlur({ inRow: false, inPopup: false, composing: true })).toBe(false)
    expect(shouldSaveOnLedgerBlur({ inRow: false, inPopup: false, composing: false })).toBe(true)
  })

  it('日付・明細IDが変わっても仕訳IDと保存後の明細番号から行を探す', () => {
    const rows = [
      { id: 'another', entry_id: 'different', line_number: 1, date: '2026-11-30' },
      { id: 'new-id', entry_id: 'entry', line_number: 2, date: '2026-12-01' },
    ]
    expect(findSavedLedgerRow(rows, { entry_id: 'entry', line_number: 2 })?.id).toBe('new-id')
  })

  it('競合だけを破棄・再取得へ分岐し、共通の理由を使う', () => {
    const conflict = new ConflictError(ERROR_CODES.ENTRY_MODIFIED.code, ERROR_CODES.ENTRY_MODIFIED.message)
    expect(ledgerSaveFailure(conflict)).toEqual({ reload: true, message: ERROR_CODES.ENTRY_MODIFIED.message })
    expect(ledgerSaveFailure(new Error('network'))).toMatchObject({ reload: false })
  })
})
