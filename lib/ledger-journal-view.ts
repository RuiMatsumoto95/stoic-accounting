import { isBlankText } from './blank-text'
import { createRequestGeneration } from './company'
import { assertActiveCompany } from './company-guard'
import { ERROR_CODES, isAppError } from './errors'
import { readJournalEntryForEdit, type JournalEntryForEdit } from './journal-fetch'
import { journalAccountName, type JournalAccount } from './journal-query'
import { ledgerTaxLabel } from './ledger-output'
import { ledgerAmountCents } from './ledger-search'
import { assertPeriodAccountNamesCurrent, requireDisplayAccount, type PeriodAccountNames } from './period-account-names'

type JournalTarget = Parameters<typeof readJournalEntryForEdit>[0] & { lineId: string }

export type LedgerJournalViewState =
  | { status: 'loading' }
  | { status: 'missing' | 'error'; message: string }
  | { status: 'ready'; entry: JournalEntryForEdit; selectedLineId: string | null; notice: string | null }

function journalResponse(entry: JournalEntryForEdit | null, lineId: string): LedgerJournalViewState {
  if (!entry) return { status: 'missing', message: ERROR_CODES.ENTRY_NOT_FOUND.message }
  if (entry.journal_lines.length === 0) return { status: 'error', message: '仕訳の明細を取得できませんでした。' }
  const hasSelectedLine = entry.journal_lines.some(line => line.id === lineId)
  return {
    status: 'ready', entry, selectedLineId: hasSelectedLine ? lineId : null,
    notice: hasSelectedLine ? null : '元帳の明細が更新されたため、最新の仕訳を表示しています',
  }
}

export function createLedgerJournalRequest(setView: (view: LedgerJournalViewState | null) => void) {
  const generation = createRequestGeneration()
  return {
    async open({ lineId, ...target }: JournalTarget, display?: PeriodAccountNames) {
      const request = generation.next()
      setView({ status: 'loading' })
      try {
        assertActiveCompany(target.companyId)
        const entry = await readJournalEntryForEdit(target)
        if (!generation.isCurrent(request)) return
        if (entry && display) {
          if (display.companyId !== target.companyId || display.periodId !== target.periodId) {
            throw new Error('表示中の科目と仕訳の会社・会計期が一致しません。')
          }
          for (const line of entry.journal_lines) requireDisplayAccount(display.accountMap, line.account_id)
          await assertPeriodAccountNamesCurrent(display)
        }
        if (!generation.isCurrent(request)) return
        assertActiveCompany(target.companyId)
        setView(journalResponse(entry, lineId))
      } catch (error) {
        if (generation.isCurrent(request)) {
          setView({ status: 'error', message: isAppError(error) ? error.message : '仕訳を取得できませんでした。' })
        }
      }
    },
    close() {
      generation.invalidate()
      setView(null)
    },
    invalidate: generation.invalidate,
  }
}

function formatAmount(cents: bigint): string {
  const whole = (cents / BigInt(100)).toLocaleString('ja-JP')
  const fraction = cents % BigInt(100)
  return fraction === BigInt(0) ? whole : `${whole}.${String(fraction).padStart(2, '0').replace(/0$/, '')}`
}

export function ledgerJournalDetails(
  view: Extract<LedgerJournalViewState, { status: 'ready' }>,
  accounts: ReadonlyMap<string, JournalAccount>,
  taxNames: ReadonlyMap<string, string>,
) {
  const totals = { DEBIT: BigInt(0), CREDIT: BigInt(0) }
  const lines = [...view.entry.journal_lines]
    .sort((a, b) => a.line_number - b.line_number || a.id.localeCompare(b.id))
    .map(line => {
      const amount = ledgerAmountCents(line.amount)
      totals[line.side] += amount
      const account = accounts.get(line.account_id) ?? line.accounts
      return {
        id: line.id, number: line.line_number, side: line.side === 'DEBIT' ? '借方' : '貸方',
        account: account ? journalAccountName(account, accounts) : line.account_id,
        tax: ledgerTaxLabel(line.tax_code, taxNames), amount: formatAmount(amount),
        description: isBlankText(line.description) ? null : line.description,
        selected: line.id === view.selectedLineId,
      }
    })
  return { lines, debit: formatAmount(totals.DEBIT), credit: formatAmount(totals.CREDIT) }
}
