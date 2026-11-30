import { isImeInput } from './account-combobox-input'
import { ERROR_CODES, isAppError } from './errors'
import type { LedgerEdit, LedgerScope } from './ledger-edit'
import type { SaveLineInput } from './journal-save'
import type { JournalEntryForEdit } from './journal-fetch'
import { orderForSave } from './journal-lines'

export const ledgerColumns = [
  ['date', '日付'], ['reference', '伝票No'], ['account', '科目'], ['counter', '相手科目'],
  ['counterSub', '相手補助'], ['description', '摘要'], ['counterTax', '相手税区分'], ['tax', '税区分'],
  ['debit', '借方'], ['credit', '貸方'], ['balance', '残高'],
] as const
export type LedgerColumn = (typeof ledgerColumns)[number][0]
export type LedgerFocus = { entry_id: string; line_number: number }

export function fixedCounter(edit: LedgerEdit): boolean {
  return edit.lines.some(line => line.id !== edit.clickedLine.id && line.side !== edit.clickedLine.side && edit.fixedLineIds.has(line.id))
}

export function ledgerReadOnlyReason(row: { is_opening_balance: boolean } | null, closed: boolean): string | null {
  if (!row) return '前期繰越行は編集できません。'
  if (closed) return ERROR_CODES.PERIOD_CLOSED.message
  if (row.is_opening_balance) return '期首残高仕訳は編集できません。'
  return null
}

export function ledgerEditAction(edit: LedgerEdit, scope: LedgerScope, column: LedgerColumn) {
  if (['date', 'reference', 'description', 'tax'].includes(column)) return 'cell'
  if (column === 'account') return !edit.isCompound && scope.kind === 'ledger' && edit.allowedAccountIds.size > 1 ? 'cell' : 'read-only'
  if (column === 'balance') return 'read-only'
  if (column === 'debit' || column === 'credit') {
    if (column.toUpperCase() !== edit.clickedLine.side) return 'read-only'
    return edit.isCompound ? 'expand' : 'cell'
  }
  if (edit.isCompound) return column === 'counterTax' ? 'read-only' : 'expand'
  return fixedCounter(edit) && column !== 'counterTax' ? 'read-only' : 'cell'
}

type LedgerKey = Pick<KeyboardEvent, 'key' | 'isComposing' | 'keyCode' | 'ctrlKey' | 'metaKey' | 'altKey' | 'shiftKey' | 'repeat'>

export function ledgerKeyAction(event: LedgerKey, mode: 'view' | 'pending' | 'edit', column: LedgerColumn, composing = false, inPopup = false) {
  if (inPopup) return null
  if (isImeInput(event, composing)) return mode === 'edit' && event.key === 'Tab' ? { kind: 'hold-focus' } as const : null
  if (event.altKey || event.metaKey || event.ctrlKey) return null
  if (mode !== 'view' && event.key === 'Escape') return { kind: 'cancel' } as const
  if (mode === 'edit' && event.key === 'Enter' && !event.repeat) return { kind: 'save' } as const
  if (mode !== 'view') return null
  if (['Tab', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'].includes(event.key)) {
    return { kind: 'move', key: event.key, backward: event.shiftKey } as const
  }
  if (event.repeat) return null
  if (event.key === 'Enter' || event.key === 'F2') return { kind: 'start' } as const
  const numeric = ['date', 'reference', 'debit', 'credit'].includes(column)
  const text = column === 'description' || ['account', 'counter', 'counterSub'].includes(column)
  if (numeric ? /^[0-9]$/.test(event.key) : text && /^[^\p{C}\s]$/u.test(event.key)) {
    return { kind: 'start', text: event.key } as const
  }
  return null
}

export function nextLedgerCell(row: number, column: number, rowCount: number, key: string, backward: boolean) {
  const width = ledgerColumns.length
  if (key === 'Tab') {
    const next = row * width + column + (backward ? -1 : 1)
    return next < 0 || next >= rowCount * width ? null : { row: Math.floor(next / width), column: next % width }
  }
  return {
    row: Math.max(0, Math.min(rowCount - 1, row + (key === 'ArrowDown' ? 1 : key === 'ArrowUp' ? -1 : 0))),
    column: Math.max(0, Math.min(width - 1, column + (key === 'ArrowRight' ? 1 : key === 'ArrowLeft' ? -1 : 0))),
  }
}

export function shouldSaveOnLedgerBlur({ inRow, inPopup, composing }: { inRow: boolean; inPopup: boolean; composing: boolean }) {
  return !inRow && !inPopup && !composing
}

export function findSavedLedgerRow<T extends LedgerFocus>(rows: T[], focus: LedgerFocus): T | undefined {
  return rows.find(row => row.entry_id === focus.entry_id && row.line_number === focus.line_number)
}

export function ledgerSaveFailure(error: unknown) {
  return {
    reload: isAppError(error) && error.code === ERROR_CODES.ENTRY_MODIFIED.code,
    message: isAppError(error) ? error.message : '保存に失敗しました。再度お試しください。',
  }
}

export type LedgerHeader = { date: string; referenceNumber: number | null; description: string; supplement: string }

export function ledgerHasChanges(entry: JournalEntryForEdit, edit: LedgerEdit, header: LedgerHeader, lines: SaveLineInput[], expanded = false) {
  const originals = expanded ? orderForSave(edit.lines) : edit.lines
  return header.date !== entry.date || (header.referenceNumber ?? entry.reference_number) !== entry.reference_number
    || header.description !== entry.description || header.supplement !== (entry.supplement ?? '')
    || lines.length !== originals.length || lines.some((line, index) => {
      const original = originals[index]
      return line.side !== original.side || line.account_id !== original.account_id || Number(line.amount) !== Number(original.amount)
        || (line.tax_code || null) !== original.tax_code
    })
}
