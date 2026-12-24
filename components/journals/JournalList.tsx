'use client'

import { Fragment, useState, useEffect, useLayoutEffect, useMemo, useReducer, useRef, forwardRef, useImperativeHandle } from 'react'
import { JournalEntryWithLines } from './JournalForm'
import { useDisplaySettings } from '@/contexts/DisplaySettingsContext'
import InlineEditRow from './InlineEditRow'
import InlineCompoundEditRow from './InlineCompoundEditRow'
import { Account } from './JournalLineRow'
import { TaxCode, TaxMethod } from '@/lib/tax-codes'
import { cumulativeOffsets, estimateEntryHeight, expandEntry, journalRowCount, nearestEntryIndex, pageEntryIndex, renderedEntryIndexes, scrollTopToReveal, visibleEntryRange, type DisplayRow, type JournalViewport, type ReloadViewportRequest } from '@/lib/journal-paging'
import { getJournalCellInitialInput, shouldBubbleJournalCtrlDown, type JournalInitialInput } from '@/lib/journal-cell-shortcuts'
import { isSimpleEntry } from '@/lib/journal-duplicate'
import { formatJournalTimestamp, journalFixedId } from '@/lib/journal-metadata'
import { journalDeadlineLabels } from '@/lib/journal-late-entry'
import FixedJournalId from './FixedJournalId'
import { isJournalEntryUnchanged } from '@/lib/journal-unchanged'
import { NAV_COLS, JOURNAL_HEADERS, JOURNAL_GRID_STYLE, journalCellStyle, journalFragmentStyle, type NavCol } from './journal-grid'
import styles from './journal-grid.module.css'

type SimpleAccount = Account
type JournalEntry = JournalEntryWithLines

export type JournalListHandle = {
  goToFirstPage: () => void
  goToLastPage: () => void
  focusFirstDebitCell: () => void
  focusLastEntryCell: (col: NavCol) => void
  isEditing: () => boolean
  hasPendingFocus: () => boolean
  captureViewport: () => JournalViewport
}

function getTaxCodeLabel(allTaxCodes: TaxCode[], taxCodeId: string | null | undefined): string {
  if (!taxCodeId) return ''
  const found = allTaxCodes.find(t => t.id === taxCodeId)
  return found?.short_name ?? found?.name ?? taxCodeId
}

type DisplayAccount = Pick<SimpleAccount, 'id' | 'name'>

function getParentName(accounts: DisplayAccount[], parentId: string | null): string | null {
  if (!parentId) return null
  return accounts.find(a => a.id === parentId)?.name ?? null
}

function formatDateSlash(date: string): string {
  return date.replace(/-/g, '/')
}

// journal-grid.module.css の @container と同じ切り替え幅（em）。
const WIDE_LAYOUT_EM = 72

type Layout = { width: number; fontSize: number }
type PendingFocus = { entryId: string; colIndex: number; keepScroll?: boolean }
type ScrollRequest = { to: 'first' | 'last' } | { to: 'entry'; entryId: string } | { to: 'top'; top: number }

type Props = {
  readOnly?: boolean
  entries: JournalEntry[]
  lastPageRequest: number
  reloadViewportRequest: ReloadViewportRequest | null
  accounts: SimpleAccount[]
  displayAccounts?: DisplayAccount[]
  allTaxCodes: TaxCode[]
  taxMethod: TaxMethod
  onDelete: (entry: JournalEntry) => void
  onDuplicate: (entry: JournalEntry) => void
  onRetryInputTimestamp: (entryId: string) => void
  inlineFormRows?: React.ReactNode
  showInlineForm?: boolean
  showForm: boolean
  onInlineEditSave: (updated: JournalEntry, referenceNumber: number | null) => Promise<boolean>
  onInlineEditStart?: () => void
  onInlineEditEnd?: () => void
  onNavigateToInlineForm?: () => void
  selectedIds: Set<string>
  onToggleSelect: (entryId: string) => void
  onToggleAll: (entryIds: string[]) => void
}

const JournalList = forwardRef<JournalListHandle, Props>(
  function JournalList(
    { entries, lastPageRequest, reloadViewportRequest, accounts, displayAccounts = accounts, allTaxCodes, taxMethod, onDelete, onDuplicate, onRetryInputTimestamp, inlineFormRows, showInlineForm,
      showForm, onInlineEditSave, onInlineEditStart, onInlineEditEnd, onNavigateToInlineForm,
      selectedIds, onToggleSelect, onToggleAll, readOnly = false },
    ref
  ) {
    const handledLastPageRequest = useRef(0)
    const handledReloadRequest = useRef<number | null>(null)
    const [displaySettings] = useDisplaySettings()
    const [editingEntryId, setEditingEntryId] = useState<string | null>(null)
    const [selectedEntryId, setSelectedEntryId] = useState<string | null>(null)
    const [initialEditField, setInitialEditField] = useState<string | undefined>(undefined)
    const [openInitialAccount, setOpenInitialAccount] = useState(false)
    const [initialInput, setInitialInput] = useState<JournalInitialInput | undefined>(undefined)
    const listRef = useRef<HTMLDivElement>(null)
    const viewportRef = useRef<HTMLDivElement>(null)
    const headerRef = useRef<HTMLDivElement>(null)
    const rowsRef = useRef<HTMLDivElement>(null)
    const [openedEntryIds, setOpenedEntryIds] = useState<Set<string>>(() => new Set())
    const [pendingFocusCell, setPendingFocusCell] = useState<PendingFocus | 'form' | null>(null)
    const [focusedEntryId, setFocusedEntryId] = useState<string | null>(null)
    const [layout, setLayout] = useState<Layout>({ width: 0, fontSize: 13 })
    const [measured, setMeasured] = useState<{ layout: Layout; heights: Map<string, number> }>({ layout, heights: new Map() })
    const [range, setRange] = useState({ start: 0, end: 0 })
    const scrollRequest = useRef<ScrollRequest | null>(null)
    const [, refreshLayout] = useReducer((count: number) => count + 1, 0)

    const entryIndexes = useMemo(() => new Map(entries.map((entry, index) => [entry.id, index])), [entries])
    const rowOffsets = useMemo(() => cumulativeOffsets(entries.map(journalRowCount)), [entries])
    const offsets = useMemo(() => {
      const wide = layout.width >= WIDE_LAYOUT_EM * layout.fontSize
      const heights = measured.layout === layout ? measured.heights : null
      return cumulativeOffsets(entries.map(entry =>
        heights?.get(entry.id) ?? estimateEntryHeight(journalRowCount(entry), layout.fontSize, wide)))
    }, [entries, layout, measured])
    const totalRows = rowOffsets[rowOffsets.length - 1]
    const visibleEnd = Math.min(range.end, entries.length - 1)
    const visibleStart = Math.min(range.start, visibleEnd)

    const pendingEntryId = pendingFocusCell !== null && pendingFocusCell !== 'form' ? pendingFocusCell.entryId : null
    const renderedIndexes = renderedEntryIndexes(entries.length, range,
      [editingEntryId, focusedEntryId, pendingEntryId].map(id => id === null ? undefined : entryIndexes.get(id)))

    // 保存中の仮行はDBにまだIDがないため、一括操作に含めない。
    const selectableEntryIds = useMemo(() => entries
      .filter(entry => !entry.is_opening_balance && !entry.referenceNumberPending)
      .map(entry => entry.id), [entries])
    const allSelected = selectableEntryIds.length > 0 && selectableEntryIds.every(id => selectedIds.has(id))
    const someSelected = selectableEntryIds.some(id => selectedIds.has(id))

    const getViewHeight = () => (viewportRef.current?.clientHeight ?? 0) - (headerRef.current?.offsetHeight ?? 0)

    const requestScroll = (request: ScrollRequest) => {
      scrollRequest.current = request
      refreshLayout()
    }

    const updateRange = () => {
      const viewport = viewportRef.current
      if (!viewport) return false
      const next = visibleEntryRange(offsets, viewport.scrollTop, getViewHeight())
      if (next.start === range.start && next.end === range.end) return false
      setRange(next)
      return true
    }

    // 一覧の幅・高さ・行の高さの変化を拾う。明細の追加など、編集行だけの再描画もここで分かる。
    useEffect(() => {
      const observer = new ResizeObserver(() => refreshLayout())
      for (const element of [listRef.current, viewportRef.current, rowsRef.current]) if (element) observer.observe(element)
      return () => observer.disconnect()
    }, [])

    // 描画 → 実測 → スクロール → 範囲の更新を、値が落ち着くまで画面に出す前に繰り返す。
    // 値が落ち着けば何も更新しないので、依存配列がなくても止まる。
    // eslint-disable-next-line react-hooks/exhaustive-deps
    useLayoutEffect(() => {
      const list = listRef.current
      const viewport = viewportRef.current
      if (!list || !viewport) return

      if (lastPageRequest !== handledLastPageRequest.current) {
        handledLastPageRequest.current = lastPageRequest
        scrollRequest.current = { to: 'last' }
      }

      const width = list.clientWidth
      const fontSize = parseFloat(getComputedStyle(list).fontSize)
      if (width !== layout.width || fontSize !== layout.fontSize) {
        setLayout({ width, fontSize })
        return
      }

      const previousHeights = measured.layout === layout ? measured.heights : new Map<string, number>()
      const changed: [string, number][] = []
      for (const element of rowsRef.current?.querySelectorAll<HTMLElement>(':scope > [data-entry-id]') ?? []) {
        const id = element.dataset.entryId!
        const height = element.getBoundingClientRect().height
        if (Math.abs((previousHeights.get(id) ?? -1) - height) > 0.1) changed.push([id, height])
      }
      if (changed.length > 0) {
        setMeasured({ layout, heights: new Map([...previousHeights, ...changed]) })
        return
      }

      if (reloadViewportRequest && reloadViewportRequest.seq !== handledReloadRequest.current) {
        handledReloadRequest.current = reloadViewportRequest.seq
        if (scrollRequest.current === null && editingEntryId === null && !showForm && pendingFocusCell === null) {
          const { scrollTop, cell } = reloadViewportRequest.viewport
          scrollRequest.current = { to: 'top', top: scrollTop }
          const target = cell && entries[nearestEntryIndex(offsets, cell.top)]
          if (target) setPendingFocusCell({ entryId: target.id, colIndex: cell.colIndex, keepScroll: true })
          else if (cell) setSelectedEntryId(null)
        }
      }

      const request = scrollRequest.current
      if (request) {
        if (request.to === 'entry') {
          const index = entryIndexes.get(request.entryId)
          if (index !== undefined) viewport.scrollTop = scrollTopToReveal(offsets, index, viewport.scrollTop, getViewHeight())
        } else {
          viewport.scrollTop = request.to === 'top' ? request.top : request.to === 'first' ? 0 : viewport.scrollHeight
        }
      }
      // 移動先で新しく描画する仕訳の実測が済むまで、依頼を残してやり直す。
      if (updateRange()) return
      scrollRequest.current = null

      if (editingEntryId !== null || pendingFocusCell === null) return
      if (pendingFocusCell === 'form') onNavigateToInlineForm?.()
      else {
        const { entryId, colIndex, keepScroll } = pendingFocusCell
        const target = findEntryElement(entryId)?.querySelector<HTMLElement>(`[data-col="${colIndex}"]`)
        if (target) {
          target.focus({ preventScroll: true })
          // 一覧の中は合わせ済み。画面が低く、一覧自体が見切れている場合だけページを動かす。
          if (!keepScroll) target.scrollIntoView({ block: 'nearest', inline: 'nearest' })
          setSelectedEntryId(entryId)
        }
      }
      setPendingFocusCell(null)
    })

    const findEntryElement = (entryId: string) =>
      rowsRef.current?.querySelector<HTMLElement>(`:scope > [data-entry-id="${CSS.escape(entryId)}"]`) ?? null

    useImperativeHandle(ref, () => ({
      goToFirstPage: () => requestScroll({ to: 'first' }),
      goToLastPage: () => requestScroll({ to: 'last' }),
      isEditing: () => editingEntryId !== null,
      hasPendingFocus: () => pendingFocusCell !== null,
      captureViewport: () => {
        const active = document.activeElement
        const cell = active instanceof HTMLElement && rowsRef.current?.contains(active)
          ? active.closest<HTMLElement>('[data-col]') : null
        const index = entryIndexes.get(cell?.closest<HTMLElement>('[data-entry-id]')?.dataset.entryId ?? '')
        return {
          scrollTop: viewportRef.current?.scrollTop ?? 0,
          cell: cell && index !== undefined ? { top: offsets[index], colIndex: Number(cell.dataset.col) } : null,
        }
      },
      focusLastEntryCell: col => {
        const target = entries[entries.length - 1]
        if (!target || editingEntryId !== null) return
        navigateToEntry(target.id, NAV_COLS.indexOf(col))
      },
      focusFirstDebitCell: () => {
        setEditingEntryId(null)
        setSelectedEntryId(null)
        requestScroll({ to: 'first' })
        if (entries[0]) setPendingFocusCell({ entryId: entries[0].id, colIndex: NAV_COLS.indexOf('debit_account') })
      },
    }))

    const navigateToEntry = (entryId: string, colIndex: number) => {
      if (!entryIndexes.has(entryId)) return
      requestScroll({ to: 'entry', entryId })
      setPendingFocusCell({ entryId, colIndex })
    }

    const navigateAdjacent = (entryId: string, direction: -1 | 1, colIndex: number) => {
      const index = entryIndexes.get(entryId)
      if (index === undefined) return
      const target = entries[index + direction]
      if (target) navigateToEntry(target.id, colIndex)
      else if (direction === 1) setPendingFocusCell('form')
    }

    const startEditing = (entryId: string, field: NavCol, input?: JournalInitialInput, openAccount = false) => {
      setSelectedEntryId(entryId)
      setInitialEditField(field)
      setOpenInitialAccount(openAccount)
      setInitialInput(input)
      setEditingEntryId(entryId)
      // 編集欄は一覧の行より高いため、下端の仕訳でも全体が見えるようにする。
      requestScroll({ to: 'entry', entryId })
      onInlineEditStart?.()
    }

    // フォーカスを残したまま画面外へスクロールした後のキー操作は、対象の仕訳を見せてから処理する。
    const revealFocusedEntry = (e: React.KeyboardEvent) => {
      if (['Control', 'Shift', 'Alt', 'Meta'].includes(e.key)) return
      const entryId = (e.target as HTMLElement).closest<HTMLElement>('[data-entry-id]')?.dataset.entryId
      const index = entryId === undefined ? undefined : entryIndexes.get(entryId)
      if (entryId !== undefined && index !== undefined && (index < visibleStart || index > visibleEnd)) requestScroll({ to: 'entry', entryId })
    }

    const toggleSupplement = (entryId: string) => {
      setOpenedEntryIds(previous => {
        const next = new Set(previous)
        if (next.has(entryId)) next.delete(entryId)
        else next.add(entryId)
        return next
      })
    }

    const handleInlineNavigate = (
      direction: 'next' | 'prev' | 'up' | 'down',
      field: string
    ) => {
      if (!editingEntryId) return
      const colIndex = NAV_COLS.indexOf(field as NavCol)
      if (direction === 'next' && colIndex + 1 < NAV_COLS.length) {
        navigateToEntry(editingEntryId, colIndex + 1)
      } else if (direction === 'prev' && colIndex > 0) {
        navigateToEntry(editingEntryId, colIndex - 1)
      } else {
        const delta = direction === 'prev' || direction === 'up' ? -1 : 1
        const targetCol = direction === 'next' ? 0 : direction === 'prev' ? NAV_COLS.length - 1 : colIndex
        navigateAdjacent(editingEntryId, delta, targetCol)
      }
    }

    // 非編集時のセルキー操作
    const handleCellKeyDown = (row: DisplayRow, colIndex: number) => (
      e: React.KeyboardEvent<HTMLDivElement>
    ) => {
      if (editingEntryId) return
      // Ctrl+↓ は画面全体の「最後の窓 → 入力フォームの日付欄」に任せる。
      // 通常の ↓ 処理にも流さず、イベントを消費しない。
      if (shouldBubbleJournalCtrlDown(e)) return

      const field = NAV_COLS[colIndex]
      if ((e.ctrlKey || e.metaKey) && !e.shiftKey && !e.altKey
        && ['ArrowUp', 'ArrowLeft', 'ArrowRight'].includes(e.key)) {
        e.preventDefault()
        // セル内で処理する Ctrl+↑／←／→ は画面全体に伝えない。
        e.stopPropagation()
        if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
          navigateToEntry(row.entry.id, e.key === 'ArrowLeft' ? 0 : NAV_COLS.length - 1)
        } else {
          if (entries[0]) navigateToEntry(entries[0].id, colIndex)
        }
        return
      }

      const isAccountAltDown = e.altKey && e.key === 'ArrowDown'
        && (field === 'debit_account' || field === 'credit_account')

      if (e.altKey && e.key === 'ArrowDown' && !isAccountAltDown) {
        e.preventDefault()
        toggleSupplement(row.entry.id)
        return
      }

      if (e.key === 'Delete' && !e.nativeEvent.isComposing && !e.repeat) {
        if (readOnly) { e.preventDefault(); return }
        if (row.isFirstRow) { e.preventDefault(); onDelete(row.entry) }
        return
      }

      if ((e.key === 'Enter' || e.key === 'F2' || isAccountAltDown) && !e.nativeEvent.isComposing && !e.repeat) {
        e.preventDefault()
        if (readOnly || !row.isFirstRow || row.entry.is_opening_balance || showForm) return
        startEditing(row.entry.id, field, undefined, isAccountAltDown)
        return
      }

      if (isAccountAltDown || e.key === 'Escape') { e.preventDefault(); return }

      if (e.key === ' ' && !e.nativeEvent.isComposing && !e.repeat) {
        if (row.isFirstRow && !row.entry.is_opening_balance) {
          e.preventDefault()
          onToggleSelect(row.entry.id)
        }
        return
      }

      const typedInput = getJournalCellInitialInput(field, e.nativeEvent, {
        isFirstRow: row.isFirstRow,
        isOpeningBalance: !!row.entry.is_opening_balance,
        showForm,
        editing: editingEntryId !== null,
      })
      if (typedInput) {
        e.preventDefault()
        if (readOnly) return
        startEditing(row.entry.id, field, typedInput)
        return
      }

      if ((e.key === 'PageUp' || e.key === 'PageDown') && !e.ctrlKey && !e.altKey && !e.metaKey && !e.shiftKey) {
        e.preventDefault()
        const target = entries[pageEntryIndex(offsets, entryIndexes.get(row.entry.id) ?? 0, e.key === 'PageDown' ? 1 : -1, getViewHeight())]
        if (target) navigateToEntry(target.id, colIndex)
        return
      }

      if (!['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Tab'].includes(e.key)) return
      e.preventDefault()

      const isLeft  = e.key === 'ArrowLeft'  || (e.key === 'Tab' && e.shiftKey)
      const isRight = e.key === 'ArrowRight' || (e.key === 'Tab' && !e.shiftKey)
      const isUp    = e.key === 'ArrowUp'
      const isDown  = e.key === 'ArrowDown'

      if (isLeft) {
        if (colIndex > 0) navigateToEntry(row.entry.id, colIndex - 1)
        else if (e.key === 'Tab') navigateAdjacent(row.entry.id, -1, NAV_COLS.length - 1)
        return
      }
      if (isRight) {
        if (colIndex < NAV_COLS.length - 1) navigateToEntry(row.entry.id, colIndex + 1)
        else if (e.key === 'Tab') navigateAdjacent(row.entry.id, 1, 0)
        return
      }
      if (isUp) navigateAdjacent(row.entry.id, -1, colIndex)
      if (isDown) navigateAdjacent(row.entry.id, 1, colIndex)
    }

    const renderEntry = (entry: JournalEntry, entryIndex: number) => {
      if (editingEntryId === entry.id && !readOnly) {
        if (!isSimpleEntry(entry)) {
          const finishEdit = () => {
            setPendingFocusCell({ entryId: entry.id, colIndex: NAV_COLS.indexOf((initialEditField ?? 'debit_account') as NavCol) })
            setEditingEntryId(null)
            setSelectedEntryId(entry.id)
            onInlineEditEnd?.()
          }
          return (
            <InlineCompoundEditRow key={`edit-${entry.id}`} entry={entry} accounts={accounts}
              allTaxCodes={allTaxCodes} taxMethod={taxMethod} initialField={initialEditField}
              onSave={async (updated, referenceNumber) => {
                const saved = isJournalEntryUnchanged(entry, updated, referenceNumber) || await onInlineEditSave(updated, referenceNumber)
                if (saved) finishEdit()
                return saved
              }}
              onCancel={finishEdit} />
          )
        }
        return (
          <InlineEditRow key={`edit-${entry.id}`} entry={entry} accounts={accounts}
            allTaxCodes={allTaxCodes} taxMethod={taxMethod} initialField={initialEditField}
            openInitialAccount={openInitialAccount}
            initialInput={initialInput}
            onSave={async (updated, referenceNumber) => {
              const saved = isJournalEntryUnchanged(entry, updated, referenceNumber) || await onInlineEditSave(updated, referenceNumber)
              if (saved) {
                setEditingEntryId(null)
                onInlineEditEnd?.()
              }
              return saved
            }}
            onCancel={() => {
              const colIndex = NAV_COLS.indexOf((initialEditField ?? 'debit_account') as NavCol)
              setPendingFocusCell({ entryId: entry.id, colIndex })
              setEditingEntryId(null)
              setSelectedEntryId(entry.id)
              onInlineEditEnd?.()
            }} onNavigate={handleInlineNavigate} />
        )
      }
      const rows = expandEntry(entry)
      const isSelected = selectedEntryId === entry.id
      const isOpen = openedEntryIds.has(entry.id)
      const fixedId = journalFixedId(entry)
      const inputTimestamp = entry.inputTimestampStatus === 'loading' ? '取得中…'
        : entry.inputTimestampStatus === 'error' ? '取得に失敗' : formatJournalTimestamp(entry.created_at)
      const accountName = (line: typeof rows[number]['debitLine']) => {
        if (!line) return ''
        const account = line.accounts
        if (!account) return '（削除済み科目）'
        return account.parent_id ? getParentName(displayAccounts, account.parent_id) ?? account.name : account.name
      }
      const subName = (line: typeof rows[number]['debitLine']) => line?.accounts?.parent_id ? line.accounts.name : ''
      return (
        <div role="rowgroup"
          className={`${styles.grid} ${styles.entry} ${entryIndex % 2 ? styles.striped : ''} ${isSelected ? styles.selected : ''}`}
          style={journalFragmentStyle(rows.length)}
          onClick={() => { if (!entry.is_opening_balance) setSelectedEntryId(entry.id) }}
          onDoubleClick={() => {
            if (readOnly || entry.is_opening_balance || showForm) return
            startEditing(entry.id, 'debit_account')
          }}>
          {rows.map((row, displayIndex) => {
            const cells: { field: NavCol; value: React.ReactNode; className?: string }[] = [
              { field: 'date', value: row.isFirstRow ? <><span className={styles.fullDate}>{formatDateSlash(entry.date)}</span><span className={styles.compactDate}>{formatDateSlash(entry.date).slice(5)}</span></> : '' },
              { field: 'slip_number', value: row.isFirstRow ? entry.referenceNumberPending ? '…' : entry.reference_number ?? '-' : '', className: styles.secondary },
              { field: 'debit_account', value: accountName(row.debitLine), className: styles.account },
              { field: 'debit_sub', value: subName(row.debitLine), className: styles.secondary },
              { field: 'debit_amount', value: row.debitLine?.amount.toLocaleString() ?? '', className: styles.amount },
              { field: 'credit_account', value: accountName(row.creditLine), className: styles.account },
              { field: 'credit_sub', value: subName(row.creditLine), className: styles.secondary },
              { field: 'credit_amount', value: row.creditLine?.amount.toLocaleString() ?? '', className: styles.amount },
            ]
            return (
              <div key={row.rowIndex} role="row" className={styles.row}>
                {row.isFirstRow && (
                  <div role="cell" className={`${styles.cell} ${styles.check} no-print`} style={journalCellStyle('select', displayIndex)}>
                    <input type="checkbox" aria-label="この仕訳を選択" checked={selectedIds.has(entry.id)}
                      onChange={() => onToggleSelect(entry.id)} disabled={entry.is_opening_balance || editingEntryId !== null}
                      onClick={e => e.stopPropagation()} />
                  </div>
                )}
                {cells.map(({ field, value, className }) => {
                  const colIndex = NAV_COLS.indexOf(field)
                  const isAccount = field === 'debit_account' || field === 'credit_account'
                  return (
                    <div key={field} role="cell" className={`${styles.cell} ${className ?? ''} ${row.isFirstRow ? styles.navCell : ''}`}
                      style={journalCellStyle(field, displayIndex)} data-col={row.isFirstRow ? colIndex : undefined}
                      tabIndex={row.isFirstRow ? 0 : -1}
                      onKeyDown={row.isFirstRow ? handleCellKeyDown(row, colIndex) : undefined}>
                      {value}
                      {row.isFirstRow && isAccount && (
                        <span aria-hidden="true" className={styles.indicator}>
                          <svg width="10" height="8" viewBox="0 0 10 8"><path d="M1 1.5 H9 L5 6.8 Z" fill="none" stroke="#1d4ed8" strokeWidth="1.4" strokeLinejoin="round" /></svg>
                        </span>
                      )}
                    </div>
                  )
                })}
                {displaySettings.showTaxClass && (
                  <>
                    <div role="cell" className={`${styles.cell} ${styles.secondary} ${styles.amount}`} style={journalCellStyle('debit_tax', displayIndex)}>{getTaxCodeLabel(allTaxCodes, row.debitLine?.tax_code)}</div>
                    <div role="cell" className={`${styles.cell} ${styles.secondary} ${styles.amount}`} style={journalCellStyle('credit_tax', displayIndex)}>{getTaxCodeLabel(allTaxCodes, row.creditLine?.tax_code)}</div>
                  </>
                )}
                {row.isFirstRow && (
                  <>
                    <div className={styles.summary} style={journalCellStyle('description')}>
                      <div role="cell" className={`${styles.cell} ${styles.description} ${styles.navCell}`}
                        data-col={NAV_COLS.indexOf('description')} tabIndex={0} onKeyDown={handleCellKeyDown(row, NAV_COLS.indexOf('description'))} title={entry.description}>
                        <span aria-hidden="true" className={styles.glyph}>└</span>
                        {entry.is_opening_balance && <span className={styles.secondary}>期首 </span>}
                        {entry.description}
                      </div>
                      <div role="cell" className={styles.metadata}>
                        <FixedJournalId id={fixedId} inputTimestamp={inputTimestamp} />
                        {fixedId && <span>入力日時 {inputTimestamp}</span>}
                        {entry.deadlineEvidence && (
                          <span className="rounded border border-amber-400 px-1 text-amber-800 dark:text-amber-200">
                            期限後
                          </span>
                        )}
                        {entry.inputTimestampStatus === 'error' && <span className="no-print" role="status">
                          保存済み・入力日時の取得に失敗{' '}
                          <button type="button" className="underline" onDoubleClick={event => event.stopPropagation()}
                            onClick={event => { event.stopPropagation(); onRetryInputTimestamp(entry.id) }}>再取得</button>
                        </span>}
                      </div>
                      <div id={`journal-supplement-${entry.id}`}
                        className={`${styles.cell} ${styles.secondary} ${styles.supplement} ${isOpen ? '' : styles.closed}`} title={entry.supplement ?? ''}>
                        {entry.supplement}
                        {entry.deadlineEvidence && (
                          <div className={styles.deadlineEvidence}>
                            {journalDeadlineLabels(entry.deadlineEvidence).map(label => <span key={label}>{label}</span>)}
                          </div>
                        )}
                      </div>
                    </div>
                    <div role="cell" className={`${styles.actions} no-print`} style={journalCellStyle('actions')}>
                      {isSelected && (
                        <>
                          {!entry.is_opening_balance && <button type="button" disabled={readOnly} className={styles.actionButton} onClick={e => { e.stopPropagation(); onDuplicate(entry) }}>複製</button>}
                        </>
                      )}
                      <button type="button" className={`${styles.actionButton} ${styles.toggle}`}
                        aria-label={entry.deadlineEvidence ? '補足と処理期限の根拠を開閉'
                          : entry.supplement ? '補足を開閉（補足あり）' : '補足を開閉'} aria-expanded={isOpen} aria-controls={`journal-supplement-${entry.id}`}
                        onClick={e => { e.stopPropagation(); toggleSupplement(entry.id) }}>
                        <svg width="10" height="6" viewBox="0 0 10 6" aria-hidden="true"><path d={isOpen ? 'M1 5 L5 1 L9 5' : 'M1 1 L5 5 L9 1'} fill="none" stroke="#3f3f46" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" /></svg>
                        {entry.supplement && <span aria-hidden="true" className={styles.supplementMark} />}
                      </button>
                    </div>
                  </>
                )}
              </div>
            )
          })}
        </div>
      )
    }

    return (
      <div ref={listRef} className={`${styles.container} ${displaySettings.textSize === 'large' ? styles.large : ''}`} style={JOURNAL_GRID_STYLE}>
        <div role="table" aria-label="仕訳日記帳" className={styles.table}>
          <div ref={viewportRef} className={styles.viewport} onScroll={updateRange}>
            <div ref={headerRef} role="rowgroup" className={styles.stickyHeader}>
              <div role="row" className={`${styles.grid} ${styles.header}`}>
                {JOURNAL_HEADERS.map(({ field, label, secondaryLabel }) => (
                  <div key={field} role="columnheader"
                    className={`${styles.headerCell} ${field === 'select' ? 'no-print' : ''} ${field === 'description' || field === 'actions' ? styles.wideOnly : ''} ${field.endsWith('amount') ? styles.amount : ''}`}
                    style={{ ...journalCellStyle(field), gridRow: 1 }}>
                    {field === 'select' ? (
                      <input type="checkbox" aria-label="検索結果の全件を選択" title="検索結果の全件を選択" checked={allSelected}
                        ref={el => { if (el) el.indeterminate = someSelected && !allSelected }}
                        onChange={() => onToggleAll(selectableEntryIds)}
                        disabled={selectableEntryIds.length === 0 || editingEntryId !== null} />
                    ) : (
                      <>
                        <span className={styles.headerLine}>{label}</span>
                        <span className={`${styles.headerLine} ${styles.secondary}`}>{secondaryLabel}</span>
                      </>
                    )}
                  </div>
                ))}
              </div>
              <div className={styles.headerNote}>摘要 ／ 右端のボタンで補足を開閉</div>
            </div>
            <div ref={rowsRef} onKeyDownCapture={revealFocusedEntry}>
            {renderedIndexes.map((entryIndex, position) => {
              const entry = entries[entryIndex]
              const gap = offsets[entryIndex] - offsets[position === 0 ? 0 : renderedIndexes[position - 1] + 1]
              return (
                // 空きのkeyを次の仕訳に結び、スクロールで編集中の行のDOMが移動（＝blur）しないようにする。
                <Fragment key={entry.id}>
                  {gap > 0 && <div aria-hidden="true" style={{ height: gap }} />}
                  <div data-entry-id={entry.id} onFocus={() => setFocusedEntryId(entry.id)}>{renderEntry(entry, entryIndex)}</div>
                </Fragment>
              )
            })}
            <div aria-hidden="true" style={{ height: offsets[entries.length] - offsets[(renderedIndexes.at(-1) ?? -1) + 1] }} />
            </div>
          </div>
          {showInlineForm && <div className={styles.formArea}>{inlineFormRows}</div>}
        </div>

        {entries.length > 0 && (
          <div className="mt-2 text-muted-foreground no-print">
            {rowOffsets[visibleStart] + 1}〜{rowOffsets[visibleEnd + 1]} 行目 / 全 {totalRows} 行
          </div>
        )}
      </div>
    )
  }
)

export default JournalList
