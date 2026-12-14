import { Fragment, useEffect, useRef, useState, type KeyboardEvent, type ReactNode } from 'react'
import LedgerCellEditor from './LedgerCellEditor'
import JournalEntryViewDialog from './JournalEntryViewDialog'
import InlineCompoundEditRow from '@/components/journals/InlineCompoundEditRow'
import type { AccountWithAliases } from '@/lib/account-search'
import { createRequestGeneration } from '@/lib/company'
import { ERROR_CODES, isAppError } from '@/lib/errors'
import type { FiscalPeriod } from '@/lib/fiscal-period'
import { readJournalEntryForEdit, type JournalEntryForEdit } from '@/lib/journal-fetch'
import FixedJournalId from '@/components/journals/FixedJournalId'
import { ledgerCounterpartKey, type LedgerCounterparts } from '@/lib/ledger-counterparts'
import { ledgerTaxLabel, type ledgerReportSummary } from '@/lib/ledger-output'
import { createLedgerJournalRequest, type LedgerJournalViewState } from '@/lib/ledger-journal-view'
import { buildLedgerEditSave, prepareLedgerEdit, type LedgerChange, type LedgerEdit, type LedgerScope } from '@/lib/ledger-edit'
import { findSavedLedgerRow, ledgerColumns, ledgerEditAction, ledgerHasChanges, ledgerKeyAction, ledgerReadOnlyReason, ledgerSaveFailure, nextLedgerCell, type LedgerColumn, type LedgerFocus, type LedgerHeader } from '@/lib/ledger-edit-ui'
import { isPeriodClosed } from '@/lib/period-close-state'
import type { LedgerReport, LedgerRow } from '@/lib/reports/ledger'
import type { TaxCode, TaxMethod } from '@/lib/tax-codes'
import { useToast } from '@/lib/toast'
import { useJournalEditSave } from '@/lib/use-journal-edit-save'
import { useCsvImportPeriodInProgress } from '@/contexts/CsvImportJobsContext'

type Row = LedgerRow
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
  report: LedgerReport
  total: ReturnType<typeof ledgerReportSummary>
  period: FiscalPeriod
  companyId: string
  scope: LedgerScope
  accounts: AccountWithAliases[]
  taxCodes: TaxCode[]
  taxMethod: TaxMethod
  counterparts: LedgerCounterparts
  reload: () => Promise<Row[] | null>
  onBusyChange: (busy: boolean) => void
}

const openingId = 'opening-balance'
const emptyId = 'empty-result'
const columnClasses: Partial<Record<LedgerColumn, string>> = {
  date: 'min-w-24', reference: 'min-w-20', description: 'min-w-36',
  account: 'min-w-28', counter: 'min-w-32', counterSub: 'min-w-28',
  counterTax: 'min-w-28', tax: 'min-w-24',
  debit: 'min-w-24 text-right tabular-nums', credit: 'min-w-24 text-right tabular-nums', balance: 'min-w-24 text-right tabular-nums',
}
const formatAmount = (amount: number) => amount.toLocaleString('ja-JP')

function ledgerCell(table: HTMLTableElement | null, row: number, column: number) {
  return table?.querySelector<HTMLTableCellElement>(`[data-ledger-row="${row}"][data-ledger-col="${column}"]`)
}

function cellTabStops(cell: HTMLTableCellElement): HTMLElement[] {
  return [cell, ...cell.querySelectorAll<HTMLButtonElement>('[data-ledger-actions] button')]
}

export default function LedgerTable({
  report, total, period, companyId, scope, accounts, taxCodes, taxMethod, counterparts, reload, onBusyChange,
}: Props) {
  const { rows, openingBalance } = report
  const closed = isPeriodClosed(period)
  const csvImportInProgress = useCsvImportPeriodInProgress(period.id)
  const toast = useToast()
  const saveJournalEdit = useJournalEditSave(companyId, closed, period.id)
  const [current, setCurrent] = useState<Position | null>(null)
  const [focusRequest, setFocusRequest] = useState<Position | null>(null)
  const [pending, setPending] = useState<string | null>(null)
  const [active, setActive] = useState<ActiveEdit | null>(null)
  const [saving, setSaving] = useState(false)
  const [notice, setNotice] = useState<{ rowId: string; message: string } | null>(null)
  const [journalView, setJournalView] = useState<LedgerJournalViewState | null>(null)
  const [journalRequest] = useState(() => createLedgerJournalRequest(setJournalView))
  const journalOrigin = useRef<{ lineId: string; button: HTMLButtonElement } | null>(null)
  const table = useRef<HTMLTableElement>(null)
  const emptyMessage = useRef<HTMLParagraphElement>(null)
  const [startGeneration] = useState(createRequestGeneration)
  const startInFlight = useRef(false)
  const saveInFlight = useRef(false)
  const mounted = useRef(false)
  const opening = total.showOpening
  const rowIds = opening ? [openingId, ...rows.map(row => row.id)] : rows.map(row => row.id)
  const cursor = current && rowIds.includes(current.rowId) ? current : { rowId: rowIds[0], column: 'date' }
  const busy = Boolean(active || pending || saving)

  useEffect(() => { onBusyChange(busy) }, [busy, onBusyChange])

  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
      startGeneration.invalidate()
      journalRequest.invalidate()
    }
  }, [startGeneration, journalRequest])

  useEffect(() => {
    if (!focusRequest) return
    if (focusRequest.rowId === emptyId) {
      emptyMessage.current?.focus()
      return
    }
    const index = (opening ? [openingId, ...rows.map(row => row.id)] : rows.map(row => row.id)).indexOf(focusRequest.rowId)
    if (index < 0) return
    const col = ledgerColumns.findIndex(([field]) => field === focusRequest.column)
    ledgerCell(table.current, index, col)?.focus()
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
      requestFocus(rowId ?? (opening ? openingId : emptyId), rowId ? editor.column : 'date')
      if (conflict && rowId) reportError(rowId, '仕訳が別の操作で更新されたため、最新の元帳を表示しています。', false)
      else setNotice(null)
    } catch {
      if (mounted.current) {
        reportError(editor.row.id, conflict
          ? '仕訳が別の操作で更新されました。「元帳を再取得」で再試行してください。'
          : '仕訳を保存しました。「元帳を再取得」で再試行してください。')
        requestFocus(editor.row.id, editor.column)
      }
    }
  }

  async function persist(editor: ActiveEdit, header: LedgerHeader, change: LedgerChange): Promise<boolean> {
    if (saveInFlight.current) return false
    if (closed) { reportError(editor.row.id, ERROR_CODES.PERIOD_CLOSED.message); return false }
    if (csvImportInProgress) { reportError(editor.row.id, ERROR_CODES.CSV_IMPORT_IN_PROGRESS.message); return false }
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

  function onViewTab(event: KeyboardEvent<HTMLTableCellElement>, index: number, col: number) {
    if (event.key !== 'Tab') return
    const action = ledgerKeyAction(event.nativeEvent, pending ? 'pending' : 'view', ledgerColumns[col][0])
    if (action?.kind !== 'move') return
    const stops = cellTabStops(event.currentTarget)
    const focused = stops.indexOf(event.target as HTMLElement)
    if (focused < 0) return

    const withinCell = stops[focused + (action.backward ? -1 : 1)]
    if (withinCell) {
      event.preventDefault()
      setFocusRequest(null)
      withinCell.focus()
      return
    }

    const next = nextLedgerCell(index, col, rowIds.length, action.key, action.backward)
    if (!next) return
    const nextCell = ledgerCell(table.current, next.row, next.column)
    if (!nextCell) return
    event.preventDefault()
    const lastButton = action.backward ? cellTabStops(nextCell).at(-1) : null
    if (lastButton && lastButton !== nextCell) {
      setFocusRequest(null)
      lastButton.focus()
    } else {
      requestFocus(rowIds[next.row], ledgerColumns[next.column][0])
    }
  }

  function returnFromJournal(event: Event) {
    event.preventDefault()
    const origin = journalOrigin.current
    if (!origin) return
    journalOrigin.current = null
    if (origin.button.isConnected) {
      origin.button.focus()
      if (document.activeElement === origin.button) return
    }
    const row = rowIds.indexOf(origin.lineId)
    const column = row < 0 ? 0 : ledgerColumns.findIndex(([field]) => field === 'description')
    const fallback = ledgerCell(table.current, Math.max(row, 0), column) ?? emptyMessage.current
    fallback?.focus()
  }

  function onViewKey(event: KeyboardEvent<HTMLTableCellElement>, row: Row | null, index: number, col: number) {
    if (event.key === 'Tab') return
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
        onDoubleClick={() => void start(row, column)} onKeyDownCapture={event => onViewTab(event, index, col)}
        onKeyDown={event => onViewKey(event, row, index, col)}>
        {values[column]}
        {row && column === 'description' && <div data-ledger-actions className="mt-0.5 text-xs text-muted-foreground print:text-[8px]">
          <FixedJournalId id={row.entry_id} />
          <button type="button" aria-haspopup="dialog" className="no-print ml-2 rounded underline decoration-dotted"
            onKeyDown={event => event.stopPropagation()} onDoubleClick={event => event.stopPropagation()}
            onClick={event => {
              event.stopPropagation()
              setFocusRequest(null)
              journalOrigin.current = { lineId: row.id, button: event.currentTarget }
              void journalRequest.open({ entryId: row.entry_id, lineId: row.id, periodId: period.id, companyId })
            }}>仕訳を表示</button>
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
      date: row.date, reference: row.reference_number ?? '-', account: row.account_name,
      counter: row.counter_account_name ?? '-', counterSub: counterAccount?.parent_id ? counterAccount.name : '',
      description: row.entry_description, counterTax: counterpart?.tax_code ? taxLabels.get(counterpart.tax_code) ?? counterpart.tax_code : '',
      tax: ledgerTaxLabel(row.tax_code, taxLabels),
      debit: row.side === 'DEBIT' ? formatAmount(row.amount) : '', credit: row.side === 'CREDIT' ? formatAmount(row.amount) : '',
      balance: formatAmount(row.balance),
    }
  }

  const openingValues = {
    date: report.periodStartDate, reference: '', account: '', counter: '', counterSub: '',
    description: total.filtered ? '前期繰越（参考）' : '前期繰越', counterTax: '', tax: '',
    debit: total.openingDebit > 0 ? formatAmount(total.openingDebit) : '', credit: total.openingCredit > 0 ? formatAmount(total.openingCredit) : '',
    balance: formatAmount(Math.abs(openingBalance)),
  }
  const renderNotice = (rowId: string) => notice?.rowId === rowId ? <tr className="no-print">
    <td colSpan={ledgerColumns.length} role="alert" className="px-2 py-1 text-sm text-destructive">{notice.message}</td>
  </tr> : null

  const ledger = !opening && rows.length === 0 ? <p ref={emptyMessage} tabIndex={-1} className="text-sm text-muted-foreground">
    {total.filtered ? '条件に該当する仕訳がありません。' : 'この科目の仕訳データがありません。'}
  </p> : <div className="overflow-x-auto print:overflow-visible">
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
              saving={saving} closed={closed || csvImportInProgress} onCancel={cancel} onSave={(header, change) => void persist(editor, header, change)}
              onError={message => reportError(row.id, message)} />}
            {pending === row.id && <tr className="no-print"><td colSpan={ledgerColumns.length} role="status" className="px-2 py-1">仕訳を取得中…</td></tr>}
            {renderNotice(row.id)}
          </Fragment>
        })}
      </tbody>
      <tfoot><tr className="border-t-2 bg-muted/50 font-semibold">
        <td colSpan={8} className="p-2">
          合計{total.filtered && total.lastBalance !== null && <span className="ml-2 text-xs font-normal">残高欄は最終該当行時点の残高</span>}
        </td>
        {[total.totalDebit, total.totalCredit, total.lastBalance].map((amount, index) =>
          <td key={index} className="p-2 text-right tabular-nums">{amount === null ? '' : formatAmount(amount)}</td>)}
      </tr></tfoot>
    </table>
    {saving && <p className="no-print text-sm" role="status">保存・元帳の再取得中…</p>}
    {csvImportInProgress && <p className="no-print text-sm" role="status">{ERROR_CODES.CSV_IMPORT_IN_PROGRESS.message}</p>}
  </div>
  return <>
    {ledger}
    <JournalEntryViewDialog view={journalView} accounts={accountLabels} taxNames={taxLabels}
      onClose={journalRequest.close} onCloseAutoFocus={returnFromJournal} />
  </>
}
