import { Fragment, useEffect, useRef, useState, type KeyboardEvent, type ReactNode } from 'react'
import LedgerCellEditor from './LedgerCellEditor'
import InlineCompoundEditRow from '@/components/journals/InlineCompoundEditRow'
import type { AccountWithAliases } from '@/lib/account-search'
import { createRequestGeneration } from '@/lib/company'
import { ERROR_CODES, isAppError } from '@/lib/errors'
import type { FiscalPeriod } from '@/lib/fiscal-period'
import { readJournalEntryForEdit, type JournalEntryForEdit } from '@/lib/journal-fetch'
import FixedJournalId from '@/components/journals/FixedJournalId'
import { ledgerCounterpartKey, type LedgerCounterparts } from '@/lib/ledger-counterparts'
import { buildLedgerEditSave, prepareLedgerEdit, type LedgerChange, type LedgerEdit, type LedgerScope } from '@/lib/ledger-edit'
import { findSavedLedgerRow, ledgerColumns, ledgerEditAction, ledgerHasChanges, ledgerKeyAction, ledgerReadOnlyReason, ledgerSaveFailure, nextLedgerCell, type LedgerColumn, type LedgerFocus, type LedgerHeader } from '@/lib/ledger-edit-ui'
import { isPeriodClosed } from '@/lib/period-close-state'
import type { SubsidiaryLedgerRow } from '@/lib/reports/subsidiary-ledger'
import type { TaxCode, TaxMethod } from '@/lib/tax-codes'
import { useToast } from '@/lib/toast'
import { useJournalEditSave } from '@/lib/use-journal-edit-save'

type Row = SubsidiaryLedgerRow & { account_name?: string }
type Position = { rowId: string; column: LedgerColumn }
type ActiveEdit = {
  row: Row
  entry: JournalEntryForEdit
  edit: LedgerEdit
  column: LedgerColumn
  text?: string
  expanded: boolean
}
type Props = {
  rows: Row[]
  openingBalance: number
  isDebitNormal: boolean
  period: FiscalPeriod
  companyId: string
  scope: LedgerScope
  accountName: string
  accounts: AccountWithAliases[]
  taxCodes: TaxCode[]
  taxMethod: TaxMethod
  counterparts: LedgerCounterparts
  reload: () => Promise<Row[] | null>
  onBusyChange: (busy: boolean) => void
}

const openingId = 'opening-balance'
const columnClasses: Partial<Record<LedgerColumn, string>> = {
  date: 'min-w-24', reference: 'min-w-20', description: 'min-w-36',
  account: 'min-w-28', counter: 'min-w-32', counterSub: 'min-w-28',
  counterTax: 'min-w-28', tax: 'min-w-24',
  debit: 'min-w-24 text-right tabular-nums', credit: 'min-w-24 text-right tabular-nums', balance: 'min-w-24 text-right tabular-nums',
}
const formatAmount = (amount: number) => amount.toLocaleString('ja-JP')

export default function LedgerTable({
  rows, openingBalance, isDebitNormal, period, companyId, scope, accountName, accounts, taxCodes, taxMethod, counterparts, reload, onBusyChange,
}: Props) {
  const closed = isPeriodClosed(period)
  const toast = useToast()
  const saveJournalEdit = useJournalEditSave(companyId, closed)
  const [current, setCurrent] = useState<Position | null>(null)
  const [focusRequest, setFocusRequest] = useState<Position | null>(null)
  const [pending, setPending] = useState<string | null>(null)
  const [active, setActive] = useState<ActiveEdit | null>(null)
  const [saving, setSaving] = useState(false)
  const [notice, setNotice] = useState<{ rowId: string; message: string } | null>(null)
  const table = useRef<HTMLTableElement>(null)
  const [startGeneration] = useState(createRequestGeneration)
  const startInFlight = useRef(false)
  const saveInFlight = useRef(false)
  const mounted = useRef(false)
  const opening = openingBalance !== 0
  const rowIds = opening ? [openingId, ...rows.map(row => row.id)] : rows.map(row => row.id)
  const cursor = current && rowIds.includes(current.rowId) ? current : { rowId: rowIds[0], column: 'date' }
  const busy = Boolean(active || pending || saving)

  useEffect(() => { onBusyChange(busy) }, [busy, onBusyChange])

  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false; startGeneration.invalidate() }
  }, [startGeneration])

  useEffect(() => {
    if (!focusRequest) return
    const index = (opening ? [openingId, ...rows.map(row => row.id)] : rows.map(row => row.id)).indexOf(focusRequest.rowId)
    if (index < 0) return
    const col = ledgerColumns.findIndex(([field]) => field === focusRequest.column)
    table.current?.querySelector<HTMLElement>('[data-ledger-row="' + index + '"][data-ledger-col="' + col + '"]')?.focus()
  }, [focusRequest, opening, rows])

  function reportError(rowId: string, message: string, notify = true) {
    setNotice({ rowId, message })
    if (notify) toast.error(message)
  }

  function requestFocus(rowId: string, column: LedgerColumn) {
    const target = { rowId, column }
    setCurrent(target)
    setFocusRequest(target)
  }

  async function start(row: Row | null, column: LedgerColumn, text?: string) {
    if (active || startInFlight.current || saveInFlight.current) return
    const reason = ledgerReadOnlyReason(row, closed)
    if (!row || reason) { if (reason) reportError(row?.id ?? openingId, reason); return }
    if (column === 'balance' || (column === 'debit' && row.side !== 'DEBIT') || (column === 'credit' && row.side !== 'CREDIT')) {
      reportError(row.id, 'この欄は編集できません。')
      return
    }
    const generation = startGeneration.next()
    startInFlight.current = true
    setPending(row.id)
    setNotice(null)
    try {
      const entry = await readJournalEntryForEdit({ entryId: row.entry_id, periodId: period.id, companyId })
      if (!startGeneration.isCurrent(generation)) return
      if (!entry) { reportError(row.id, ERROR_CODES.ENTRY_NOT_FOUND.message); return }
      const result = prepareLedgerEdit(entry, row.id, scope, accounts)
      if (!result.ok) { reportError(row.id, result.reason); return }
      const action = ledgerEditAction(result.value, scope, column)
      if (action === 'read-only') { reportError(row.id, 'この欄は編集できません。'); return }
      setActive({ row, entry, edit: result.value, column, text, expanded: action === 'expand' })
    } catch (error) {
      if (startGeneration.isCurrent(generation)) reportError(row.id, isAppError(error) ? error.message : '仕訳を取得できませんでした。')
    } finally {
      if (startGeneration.isCurrent(generation)) {
        startInFlight.current = false
        setPending(null)
      }
    }
  }

  function cancel() {
    if (!active || saveInFlight.current) return
    setActive(null)
    setNotice(null)
    requestFocus(active.row.id, active.column)
  }

  async function refreshAfterSave(editor: ActiveEdit, focus: LedgerFocus, conflict: boolean) {
    setActive(null)
    try {
      const refreshed = await reload()
      if (!mounted.current || !refreshed) return
      const row = findSavedLedgerRow(refreshed, focus)
      const rowId = row?.id ?? refreshed[0]?.id
      if (rowId) requestFocus(rowId, editor.column)
      if (conflict && rowId) reportError(rowId, '仕訳が別の操作で更新されたため、最新の元帳を表示しています。', false)
      else setNotice(null)
    } catch {
      if (mounted.current) {
        reportError(editor.row.id, conflict
          ? '仕訳が別の操作で更新されました。最新の元帳を取得できなかったため、画面を再読み込みしてください。'
          : '仕訳を保存しました。元帳を取得できなかったため、画面を再読み込みしてください。')
        requestFocus(editor.row.id, editor.column)
      }
    }
  }

  async function persist(editor: ActiveEdit, header: LedgerHeader, change: LedgerChange): Promise<boolean> {
    if (saveInFlight.current) return false
    if (closed) { reportError(editor.row.id, ERROR_CODES.PERIOD_CLOSED.message); return false }
    if (header.date < period.start_date || header.date > period.end_date) {
      reportError(editor.row.id, '会計期間内の日付を入力してください。')
      return false
    }
    const result = buildLedgerEditSave(editor.edit, change)
    if (!result.ok) { reportError(editor.row.id, result.reason); return false }
    if (!ledgerHasChanges(editor.entry, editor.edit, header, result.value.lines, editor.expanded)) {
      cancel()
      return true
    }
    saveInFlight.current = true
    setSaving(true)
    setNotice(null)
    const { focus, expectedUpdatedAt, lines } = result.value
    try {
      const saved = await saveJournalEdit({
        ...header, entryId: editor.entry.id, isOpeningBalance: editor.entry.is_opening_balance, expectedUpdatedAt, lines,
      })
      if (saved && mounted.current) await refreshAfterSave(editor, focus, false)
      return saved
    } catch (error) {
      if (!mounted.current) return false
      const failure = ledgerSaveFailure(error)
      if (failure.reload) {
        await refreshAfterSave(editor, { entry_id: editor.row.entry_id, line_number: editor.row.line_number }, true)
      } else {
        reportError(editor.row.id, failure.message, false)
      }
      return false
    } finally {
      saveInFlight.current = false
      if (mounted.current) setSaving(false)
    }
  }

  function onViewKey(event: KeyboardEvent<HTMLTableCellElement>, row: Row | null, index: number, col: number) {
    const column = ledgerColumns[col][0]
    const action = ledgerKeyAction(event.nativeEvent, pending ? 'pending' : 'view', column)
    if (!action) return
    if (action.kind === 'move') {
      const next = nextLedgerCell(index, col, rowIds.length, action.key, action.backward)
      if (!next) return
      event.preventDefault()
      requestFocus(rowIds[next.row], ledgerColumns[next.column][0])
    } else if (action.kind === 'start') {
      event.preventDefault()
      void start(row, column, 'text' in action ? action.text : undefined)
    } else if (action.kind === 'cancel') {
      event.preventDefault()
      startGeneration.invalidate()
      startInFlight.current = false
      setPending(null)
    }
  }

  function viewRow(row: Row | null, index: number, values: Record<LedgerColumn, ReactNode>, showEditor: boolean) {
    const rowId = row?.id ?? openingId
    return <tr className={'border-b hover:bg-muted/30 ' + (showEditor ? 'hidden print:table-row' : '')} aria-busy={pending === rowId}>
      {ledgerColumns.map(([column], col) => <td key={column} data-ledger-row={index} data-ledger-col={col}
        tabIndex={!active && cursor.rowId === rowId && cursor.column === column ? 0 : -1}
        className={'px-2 py-2 outline-offset-[-2px] focus-visible:outline-2 focus-visible:outline-ring ' + (columnClasses[column] ?? '')}
        onFocus={() => setCurrent({ rowId, column })}
        onDoubleClick={() => void start(row, column)} onKeyDown={event => onViewKey(event, row, index, col)}>
        {values[column]}
        {row && column === 'description' && <div className="mt-0.5 text-xs text-muted-foreground print:text-[8px]">
          <FixedJournalId id={row.entry_id} />
        </div>}
      </td>)}
    </tr>
  }

  const taxLabels = new Map(taxCodes.map(code => [code.id, code.short_name ?? code.name]))
  const accountLabels = new Map(accounts.map(account => [account.id, account]))
  function rowValues(row: Row): Record<LedgerColumn, ReactNode> {
    const counterpart = counterparts.get(ledgerCounterpartKey(row))
    const counterAccount = counterpart && accountLabels.get(counterpart.account_id)
    return {
      date: row.date, reference: row.reference_number ?? '-', account: row.account_name ?? accountName,
      counter: row.counter_account_name ?? '-', counterSub: counterAccount?.parent_id ? counterAccount.name : '',
      description: row.entry_description, counterTax: counterpart?.tax_code ? taxLabels.get(counterpart.tax_code) ?? counterpart.tax_code : '',
      tax: row.tax_code ? taxLabels.get(row.tax_code) ?? row.tax_code : '',
      debit: row.side === 'DEBIT' ? formatAmount(row.amount) : '', credit: row.side === 'CREDIT' ? formatAmount(row.amount) : '',
      balance: formatAmount(row.balance),
    }
  }

  const openingDebit = Math.max(0, isDebitNormal ? openingBalance : -openingBalance)
  const openingCredit = Math.max(0, isDebitNormal ? -openingBalance : openingBalance)
  const openingValues = {
    date: period.start_date, reference: '', account: '', counter: '', counterSub: '', description: '前期繰越', counterTax: '', tax: '',
    debit: openingDebit > 0 ? formatAmount(openingDebit) : '', credit: openingCredit > 0 ? formatAmount(openingCredit) : '',
    balance: formatAmount(Math.abs(openingBalance)),
  }
  const totalDebit = (scope.kind === 'ledger' ? openingDebit : 0) + rows.filter(row => row.side === 'DEBIT').reduce((total, row) => total + row.amount, 0)
  const totalCredit = (scope.kind === 'ledger' ? openingCredit : 0) + rows.filter(row => row.side === 'CREDIT').reduce((total, row) => total + row.amount, 0)
  const closingBalance = rows.at(-1)?.balance ?? openingBalance
  const renderNotice = (rowId: string) => notice?.rowId === rowId ? <tr className="no-print">
    <td colSpan={ledgerColumns.length} role="alert" className="px-2 py-1 text-sm text-destructive">{notice.message}</td>
  </tr> : null

  if (!opening && rows.length === 0) return <p className="text-sm text-muted-foreground">この科目の仕訳データがありません。</p>
  return <div className="overflow-x-auto print:overflow-visible">
    <table ref={table} className="w-full border-collapse text-sm print:table-fixed print:text-[9px] [&_td]:print:min-w-0 [&_td]:print:px-0.5 [&_td]:print:wrap-anywhere [&_th]:print:min-w-0 [&_th]:print:px-0.5">
      <thead><tr className="border-b text-left text-muted-foreground">
        {ledgerColumns.map(([column, label]) => <th key={column} scope="col" className={'px-2 py-2 ' + (columnClasses[column] ?? '')}>{label}</th>)}
      </tr></thead>
      <tbody>
        {opening && <>{viewRow(null, 0, openingValues, false)}{renderNotice(openingId)}</>}
        {rows.map((row, index) => {
          const editor = active?.row.id === row.id ? active : null
          const values = rowValues(row)
          return <Fragment key={row.id}>
            {viewRow(row, index + Number(opening), values, Boolean(editor && !editor.expanded))}
            {editor?.expanded && <tr className="no-print"><td colSpan={ledgerColumns.length} className="px-2 py-2">
              <InlineCompoundEditRow entry={editor.entry} accounts={accounts} allTaxCodes={taxCodes} taxMethod={taxMethod} onCancel={cancel}
                ledger={{ fixedLineIds: editor.edit.fixedLineIds, initialLineId: row.id, onError: message => reportError(row.id, message) }}
                onSave={async (updated, referenceNumber, lines) => {
                  if (!lines) return false
                  return persist(editor, { date: updated.date, referenceNumber, description: updated.description, supplement: updated.supplement ?? '' }, { kind: 'compound', lines })
                }} />
            </td></tr>}
            {editor && !editor.expanded && <LedgerCellEditor entry={editor.entry} edit={editor.edit} scope={scope} accounts={accounts}
              taxCodes={taxCodes} taxMethod={taxMethod} period={period} column={editor.column} text={editor.text} values={values}
              saving={saving} closed={closed} onCancel={cancel} onSave={(header, change) => void persist(editor, header, change)}
              onError={message => reportError(row.id, message)} />}
            {pending === row.id && <tr className="no-print"><td colSpan={ledgerColumns.length} role="status" className="px-2 py-1">仕訳を取得中…</td></tr>}
            {renderNotice(row.id)}
          </Fragment>
        })}
      </tbody>
      <tfoot><tr className="border-t-2 bg-muted/50 font-semibold">
        <td colSpan={8} className="p-2">合計</td>
        {[totalDebit, totalCredit, closingBalance].map((amount, index) => <td key={index} className="p-2 text-right tabular-nums">{formatAmount(amount)}</td>)}
      </tr></tfoot>
    </table>
    {saving && <p className="no-print text-sm" role="status">保存・元帳の再取得中…</p>}
  </div>
}
