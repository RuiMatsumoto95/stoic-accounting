import { describe, expect, it } from 'vitest'
import { buildLedgerEditSave, prepareLedgerEdit } from '@/lib/ledger-edit'
import type { JournalEntryForEdit } from '@/lib/journal-fetch'

const scope = { kind: 'ledger', accountId: 'cash' } as const
const accounts = [
  { id: 'cash', parent_id: null },
  { id: 'cash-a', parent_id: 'cash' },
  { id: 'cash-b', parent_id: 'cash' },
  { id: 'sales', parent_id: null },
]
const version = '2026-11-30T01:02:03.123456+00:00'
const line = (id: string, line_number: number, side: 'DEBIT' | 'CREDIT', account_id: string, amount: number) => ({
  id, line_number, side, account_id, amount, tax_code: 'fixture-tax', description: null, accounts: null,
})
const simple: JournalEntryForEdit = {
  id: 'entry', date: '2026-11-30', description: '検証仕訳', supplement: null, reference_number: 12,
  is_opening_balance: false, updated_at: version,
  journal_lines: [line('credit', 2, 'CREDIT', 'sales', 100), line('debit', 1, 'DEBIT', 'cash-a', 100)],
}
const compound: JournalEntryForEdit = {
  ...simple,
  journal_lines: [line('credit', 1, 'CREDIT', 'sales', 100), line('second', 5, 'DEBIT', 'cash-b', 30), line('first', 3, 'DEBIT', 'cash-a', 70)],
}

function prepare(entry: JournalEntryForEdit, id: string, selectedScope: Parameters<typeof prepareLedgerEdit>[2] = scope) {
  const result = prepareLedgerEdit(entry, id, selectedScope, accounts)
  if (!result.ok) throw new Error(result.reason)
  return result.value
}

describe('元帳からの仕訳編集', () => {
  it('明細の消失、旧データのNULL版、明細摘要を持つ仕訳を拒否する', () => {
    expect(prepareLedgerEdit(simple, '古い明細', scope, accounts)).toMatchObject({ ok: false, reason: expect.stringContaining('明細が変更') })
    expect(prepareLedgerEdit({ ...simple, updated_at: null }, 'debit', scope, accounts)).toMatchObject({ ok: false, reason: expect.stringContaining('更新時刻') })
    const withDescription = { ...simple, journal_lines: simple.journal_lines.map(l => ({ ...l, description: '明細摘要' })) }
    expect(prepareLedgerEdit(withDescription, 'debit', scope, accounts)).toMatchObject({ ok: false, reason: expect.stringContaining('明細に摘要') })
  })

  it('単純仕訳は金額を両側に同期し、同じ親の補助科目への変更を許す', () => {
    const edit = prepare(simple, 'debit')
    expect(edit.isCompound).toBe(false)
    expect(buildLedgerEditSave(edit, { kind: 'cell', own: { amount: '125.50', account_id: 'cash-b' }, counter: { tax_code: null } })).toEqual({
      ok: true,
      value: {
        expectedUpdatedAt: version,
        lines: [
          { side: 'DEBIT', account_id: 'cash-b', amount: '125.50', tax_code: 'fixture-tax' },
          { side: 'CREDIT', account_id: 'sales', amount: '125.50', tax_code: null },
        ],
        focus: { entry_id: 'entry', line_number: 1 },
      },
    })
    expect(buildLedgerEditSave(edit, { kind: 'cell', own: { account_id: 'sales' } })).toMatchObject({ ok: false })
    const subsidiary = prepare(simple, 'debit', { kind: 'subsidiary', accountId: 'cash-a' })
    expect(buildLedgerEditSave(subsidiary, { kind: 'cell', own: { account_id: 'cash-b' } })).toMatchObject({ ok: false })
  })

  it('相手が1明細でも仕訳全体で複合と判定し、セルでの金額変更を拒む', () => {
    const edit = prepare(compound, 'second')
    expect(edit.isCompound).toBe(true)
    expect([...edit.fixedLineIds]).toEqual(['first', 'second'])
    expect(buildLedgerEditSave(edit, { kind: 'cell', own: { amount: '30' } })).toMatchObject({ ok: false })
    expect(buildLedgerEditSave(edit, { kind: 'cell', own: { tax_code: null } })).toMatchObject({ ok: true })
  })

  it('展開編集で、クリック元以外の固定明細も科目変更・削除から守る', () => {
    const edit = prepare(compound, 'second')
    const draft = edit.lines.map(l => ({ ...l, sourceId: l.id }))
    expect(buildLedgerEditSave(edit, { kind: 'compound', lines: draft.filter(l => l.sourceId !== 'first') })).toMatchObject({ ok: false, reason: expect.stringContaining('削除') })
    expect(buildLedgerEditSave(edit, { kind: 'compound', lines: draft.map(l => l.sourceId === 'first' ? { ...l, account_id: 'sales' } : l) })).toMatchObject({ ok: false, reason: expect.stringContaining('科目や借貸') })
  })

  it('明細の追加と並べ替え後に、最終のRPC配列からフォーカス位置を求める', () => {
    const edit = prepare(compound, 'second')
    const result = buildLedgerEditSave(edit, { kind: 'compound', lines: [
      { sourceId: 'credit', side: 'CREDIT', account_id: 'sales', amount: '100' },
      { sourceId: null, side: 'DEBIT', account_id: 'sales', amount: '10' },
      { sourceId: 'first', side: 'DEBIT', account_id: 'cash-a', amount: '60' },
      { sourceId: 'second', side: 'DEBIT', account_id: 'cash-b', amount: '30' },
    ] })
    expect(result).toMatchObject({ ok: true, value: { focus: { entry_id: 'entry', line_number: 3 } } })
    if (!result.ok) throw new Error(result.reason)
    expect(result.value.lines.map(l => l.amount)).toEqual(['10', '60', '30', '100'])
  })
})
