import { syncAmounts } from './amount-sync'
import { isSimpleEntry } from './journal-duplicate'
import type { JournalEntryForEdit } from './journal-fetch'
import { orderForSave, validateSideLines } from './journal-lines'
import type { SaveLineInput } from './journal-save'

export type LedgerScope = { kind: 'ledger' | 'subsidiary'; accountId: string }
type Account = { id: string; parent_id: string | null }
type SavedLine = JournalEntryForEdit['journal_lines'][number]
type EditResult<T> = { ok: true; value: T } | { ok: false; reason: string }

export type LedgerEdit = {
  entryId: string
  expectedUpdatedAt: string
  clickedLine: SavedLine
  lines: SavedLine[]
  isCompound: boolean
  fixedLineIds: ReadonlySet<string>
  allowedAccountIds: ReadonlySet<string>
}

export type LedgerDraftLine = SaveLineInput & { sourceId: string | null }

type CellFields = { account_id?: string; tax_code?: string | null }
export type LedgerChange =
  | { kind: 'cell'; own?: CellFields & { amount?: string }; counter?: CellFields }
  | { kind: 'compound'; lines: LedgerDraftLine[] }

export function prepareLedgerEdit(entry: JournalEntryForEdit, clickedLineId: string, scope: LedgerScope, accounts: Account[]): EditResult<LedgerEdit> {
  const clickedLine = entry.journal_lines.find(line => line.id === clickedLineId)
  if (!clickedLine) return { ok: false, reason: '明細が変更されました。元帳を再読み込みしてください。' }
  if (entry.is_opening_balance) return { ok: false, reason: '期首残高仕訳は編集できません。' }
  // RPCのNULLは版照合の省略として扱われる。明細摘要も現在のRPCでは維持できない。
  if (entry.updated_at === null) return { ok: false, reason: '更新時刻を確認できない仕訳は元帳から編集できません。' }
  if (entry.journal_lines.some(line => line.description !== null)) {
    return { ok: false, reason: '明細に摘要がある仕訳は元帳から編集できません。' }
  }

  const allowedAccountIds = new Set([scope.accountId])
  if (scope.kind === 'ledger') {
    for (const account of accounts) {
      if (account.parent_id === scope.accountId) allowedAccountIds.add(account.id)
    }
  }
  if (!allowedAccountIds.has(clickedLine.account_id)) return { ok: false, reason: '明細が表示中の科目に属していません。' }

  const lines = [...entry.journal_lines].sort((a, b) => a.line_number - b.line_number || a.id.localeCompare(b.id))
  return {
    ok: true,
    value: {
      entryId: entry.id,
      expectedUpdatedAt: entry.updated_at,
      clickedLine,
      lines,
      isCompound: !isSimpleEntry(entry),
      fixedLineIds: new Set(lines.filter(line => allowedAccountIds.has(line.account_id)).map(line => line.id)),
      allowedAccountIds,
    },
  }
}

export function buildLedgerEditSave(edit: LedgerEdit, change: LedgerChange): EditResult<{
  expectedUpdatedAt: string
  lines: SaveLineInput[]
  focus: { entry_id: string; line_number: number }
}> {
  let draft: LedgerDraftLine[]
  if (change.kind === 'compound') {
    if (!edit.isCompound) return { ok: false, reason: '単純仕訳はセルで編集してください。' }
    draft = orderForSave(change.lines)
  } else {
    if (edit.isCompound && (change.own?.amount !== undefined || change.own?.account_id !== undefined || change.counter)) {
      return { ok: false, reason: '複合仕訳の科目や金額は、全明細を開いて編集してください。' }
    }
    const cellDraft = edit.lines.map(line => {
      const clicked = line.id === edit.clickedLine.id
      const patch = clicked ? change.own : change.counter
      return {
        sourceId: line.id,
        side: line.side,
        account_id: patch?.account_id ?? line.account_id,
        amount: String(clicked ? change.own?.amount ?? line.amount : line.amount),
        tax_code: patch?.tax_code === undefined ? line.tax_code : patch.tax_code,
      }
    })
    draft = change.own?.amount === undefined ? cellDraft : syncAmounts(cellDraft, {
        side: edit.clickedLine.side,
        value: String(edit.clickedLine.amount),
    })
  }

  const originals = new Map(edit.lines.map(line => [line.id, line]))
  const retained = new Set<string>()
  for (const line of draft) {
    if (line.sourceId === null) continue
    const original = originals.get(line.sourceId)
    if (!original || retained.has(line.sourceId)) return { ok: false, reason: '編集対象の明細を特定できません。' }
    if (edit.fixedLineIds.has(line.sourceId)) {
      const mayChangeSubAccount = change.kind === 'cell' && line.sourceId === edit.clickedLine.id
      const accountAllowed = mayChangeSubAccount ? edit.allowedAccountIds.has(line.account_id) : line.account_id === original.account_id
      if (!accountAllowed || line.side !== original.side) {
        return { ok: false, reason: '表示中の科目に属する明細の科目や借貸は変更できません。' }
      }
    }
    retained.add(line.sourceId)
  }
  if ([...edit.fixedLineIds].some(id => !retained.has(id))) {
    return { ok: false, reason: '表示中の科目に属する明細は削除できません。' }
  }

  const problem = validateSideLines(draft.map(line => ({ ...line, amount: String(line.amount), tax_code: line.tax_code ?? '' })))
  if (problem) return { ok: false, reason: problem }
  return {
    ok: true,
    value: {
      expectedUpdatedAt: edit.expectedUpdatedAt,
      lines: draft.map(({ side, account_id, amount, tax_code }) => ({ side, account_id, amount, tax_code })),
      focus: { entry_id: edit.entryId, line_number: draft.findIndex(line => line.sourceId === edit.clickedLine.id) + 1 },
    },
  }
}
