'use client'

// 複合仕訳（借方または貸方が複数明細）を、一覧の行の上で貸借左右のまま編集する。
// 単純仕訳の InlineEditRow と違い、blur では保存しない（途中の貸借不一致を保存しないため）。
// Enter／保存ボタンで全明細をまとめて保存し、Esc で取り消す。保存は親の onSave（journal-save の RPC）に任せる。
import { useState, useRef, useEffect } from 'react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { JournalEntryWithLines } from './JournalForm'
import { Account } from './JournalLineRow'
import AccountCombobox from './AccountCombobox'
import DateInput, { type DateInputHandle } from './DateInput'
import { JOURNAL_GRID_STYLE, journalCellStyle, journalFragmentStyle, type GridField } from './journal-grid'
import styles from './journal-grid.module.css'
import { useCurrentPeriod } from '@/contexts/FiscalPeriodContext'
import { TaxCode, TaxMethod, filterTaxCodes } from '@/lib/tax-codes'
import { isImeInput } from '@/lib/account-combobox-input'
import { applyImeFreeAmountKey } from '@/lib/ime-free-input'
import { parseReferenceNumberInput } from '@/lib/reference-number'
import { isPeriodClosed } from '@/lib/period-close-state'
import { isAppError } from '@/lib/errors'
import { orderForSave, sideTotals, splitBySide, validateSideLines, type Side } from '@/lib/journal-lines'
import type { LedgerDraftLine } from '@/lib/ledger-edit'
import { shouldSaveOnLedgerBlur } from '@/lib/ledger-edit-ui'

type Draft = { key: string; sourceId: string | null; side: Side; parentId: string; subId: string; amount: string; taxCode: string }
type LedgerOptions = {
  fixedLineIds: ReadonlySet<string>
  initialLineId: string
  onError: (message: string) => void
}

type Props = {
  entry: JournalEntryWithLines
  accounts: Account[]
  allTaxCodes: TaxCode[]
  taxMethod: TaxMethod
  onSave: (updated: JournalEntryWithLines, referenceNumber: number | null, lines?: LedgerDraftLine[]) => Promise<boolean>
  onCancel: () => void
  initialField?: string
  ledger?: LedgerOptions
}

let draftSeq = 0
const nextKey = () => `draft-${++draftSeq}`
const inSelectPopup = (target: EventTarget | null) => Boolean((target as Element | null)?.closest?.('[data-slot="select-content"]'))

function entryToDrafts(entry: JournalEntryWithLines, accounts: Account[]): Draft[] {
  return [...entry.journal_lines].sort((a, b) => a.line_number - b.line_number).map(line => {
    const account = accounts.find(a => a.id === line.account_id)
    const hasParent = !!account?.parent_id
    return {
      key: nextKey(),
      sourceId: line.id,
      side: line.side,
      parentId: hasParent ? account!.parent_id! : line.account_id,
      subId: hasParent ? line.account_id : '',
      amount: String(line.amount),
      taxCode: line.tax_code ?? '',
    }
  })
}

export default function InlineCompoundEditRow({ entry, accounts, allTaxCodes, taxMethod, onSave, onCancel, initialField, ledger }: Props) {
  const { period } = useCurrentPeriod()
  const [date, setDate] = useState(entry.date)
  const [referenceNumber, setReferenceNumber] = useState(String(entry.reference_number ?? ''))
  const [description, setDescription] = useState(entry.description ?? '')
  const [supplement, setSupplement] = useState(entry.supplement ?? '')
  const [drafts, setDrafts] = useState<Draft[]>(() => entryToDrafts(entry, accounts))
  const [errorMessage, setErrorMessage] = useState('')
  const [saving, setSaving] = useState(false)

  const rowRef = useRef<HTMLFieldSetElement>(null)
  const dateRef = useRef<HTMLInputElement>(null)
  const dateCommitRef = useRef<DateInputHandle>(null)
  const refNumRef = useRef<HTMLInputElement>(null)
  const descriptionRef = useRef<HTMLInputElement>(null)
  const accountRefs = useRef(new Map<string, HTMLInputElement | null>())
  const amountReplaceAll = useRef(false)
  const isSavingRef = useRef(false)
  const pendingFocusKey = useRef<string | null>(null)
  const ledgerAmountRef = useRef<HTMLInputElement>(null)
  const composing = useRef(false)
  const taxPopupOpen = useRef(false)
  const cancelling = useRef(false)

  const parentAccounts = accounts.filter(a => a.parent_id === null)
  const availableTaxCodes = filterTaxCodes(allTaxCodes, taxMethod)
  const closed = isPeriodClosed(period)

  const { debit: debitDrafts, credit: creditDrafts } = splitBySide(drafts)
  const rowCount = Math.max(debitDrafts.length, creditDrafts.length, 1)
  const toSaveLine = (d: Draft) => ({ side: d.side, account_id: d.subId || d.parentId, amount: d.amount, tax_code: d.taxCode })
  const totals = sideTotals(drafts.map(toSaveLine))
  const balanced = totals.debit === totals.credit && totals.debit > 0

  useEffect(() => {
    if (ledger && (ledgerAmountRef.current || rowRef.current)) {
      (ledgerAmountRef.current ?? rowRef.current?.querySelector('input'))?.focus()
      return
    }
    const field = initialField ?? 'debit_account'
    if (field === 'date') dateRef.current?.focus()
    else if (field === 'description') descriptionRef.current?.focus()
    else {
      const first = (field.startsWith('credit') ? creditDrafts : debitDrafts)[0]
      accountRefs.current.get(first?.key ?? '')?.focus()
    }
  }, []) // eslint-disable-line react-hooks/exhaustive-deps

  // 行追加後に、増やした行の科目欄へフォーカスを移す。
  useEffect(() => {
    if (!pendingFocusKey.current) return
    accountRefs.current.get(pendingFocusKey.current)?.focus()
    pendingFocusKey.current = null
  }, [drafts])

  const update = (key: string, patch: Partial<Draft>) =>
    setDrafts(prev => prev.map(d => d.key === key ? { ...d, ...patch } : d))

  const addLine = (side: Side) => {
    const key = nextKey()
    pendingFocusKey.current = key
    setDrafts(prev => [...prev, { key, sourceId: null, side, parentId: '', subId: '', amount: '', taxCode: '' }])
  }

  const removeLine = (key: string) => setDrafts(prev => prev.filter(d => d.key !== key))

  function showValidationError(message: string) {
    if (ledger) ledger.onError(message)
    else setErrorMessage(message)
  }

  function cancel() {
    if (ledger && isSavingRef.current) return
    cancelling.current = true
    onCancel()
  }

  async function save(): Promise<void> {
    if (isSavingRef.current || closed) return
    const parsedReference = parseReferenceNumberInput(referenceNumber)
    if (!parsedReference.ok) {
      showValidationError(parsedReference.message)
      refNumRef.current?.focus()
      return
    }
    const committedDate = dateCommitRef.current ? dateCommitRef.current.commit() : date
    if (committedDate === null || !committedDate) {
      showValidationError('正しい日付を入力してください。')
      return
    }
    const ordered = orderForSave(drafts)
    const problem = validateSideLines(ordered.map(toSaveLine))
    if (problem) { showValidationError(problem); return }
    setErrorMessage('')
    isSavingRef.current = true
    setSaving(true)
    const updated: JournalEntryWithLines = {
      ...entry,
      date: committedDate,
      description,
      supplement,
      reference_number: parsedReference.value ?? entry.reference_number,
      journal_lines: ordered.map((d, i) => {
        const accountId = d.subId || d.parentId
        const account = accounts.find(a => a.id === accountId)
        return {
          id: `${entry.id}-${i + 1}`,
          line_number: i + 1,
          side: d.side,
          account_id: accountId,
          amount: Number(d.amount),
          tax_code: d.taxCode || null,
          description: null,
          accounts: account ? { id: account.id, name: account.name, parent_id: account.parent_id } : null,
        }
      }),
    }
    try {
      if (ledger) await onSave(updated, parsedReference.value, ordered.map(draft => ({ ...toSaveLine(draft), sourceId: draft.sourceId })))
      else await onSave(updated, parsedReference.value)
    } catch (error) {
      setErrorMessage(isAppError(error) ? error.message : '保存に失敗しました。再度お試しください。')
    } finally {
      isSavingRef.current = false
      setSaving(false)
    }
  }

  const handleKeyDown = (e: React.KeyboardEvent) => {
    // 税区分のプルダウン内のキー操作は、プルダウン自身に任せる（Escで行編集ごと取り消さない）。
    if (inSelectPopup(e.target)) return
    // 変換中のEnter・Tab・Escは保存や移動に使わない（確定・取り消しだけにする）。
    if (isImeInput(e.nativeEvent, ledger ? composing.current : false)) {
      if (e.key === 'Tab') e.preventDefault()
      e.stopPropagation()
      return
    }
    if (e.key === 'Escape') {
      e.preventDefault()
      cancel()
    } else if (e.key === 'Enter' && (e.target as HTMLElement).tagName === 'INPUT') {
      // 候補表示中のEnterは AccountCombobox が処理して止める。ここへ来るのは候補が閉じているとき。
      e.preventDefault()
      void save()
    }
  }

  const handleAmountKeyDown = (e: React.KeyboardEvent<HTMLInputElement>, key: string) => {
    const nextText = applyImeFreeAmountKey(e.currentTarget.value, e.nativeEvent, amountReplaceAll.current)
    if (nextText === null) return
    e.preventDefault()
    amountReplaceAll.current = false
    update(key, { amount: nextText })
    e.currentTarget.setSelectionRange(e.currentTarget.value.length, e.currentTarget.value.length)
  }

  const handleAmountFocus = (e: React.FocusEvent<HTMLInputElement>) => {
    amountReplaceAll.current = e.currentTarget.value !== ''
    if (amountReplaceAll.current) e.currentTarget.select()
  }

  const cell = styles.inputCell

  const renderSide = (side: Side, draft: Draft | undefined, rowIndex: number) => {
    const prefix = side === 'DEBIT' ? 'debit' : 'credit'
    const label = side === 'DEBIT' ? '借方' : '貸方'
    const f = (suffix: 'account' | 'sub' | 'amount' | 'tax') => `${prefix}_${suffix}` as GridField
    const sideDrafts = side === 'DEBIT' ? debitDrafts : creditDrafts
    if (!draft) return null
    const subAccounts = accounts.filter(a => a.parent_id === draft.parentId)
    const fixed = draft.sourceId !== null && ledger?.fixedLineIds.has(draft.sourceId)
    // 各側の最後の1行は消せない（借方・貸方の各1明細以上）。
    const removable = !fixed && sideDrafts.length > 1
    return (
      <>
        <div role="cell" className={`${cell} ${removable ? styles.removableAccount : ''}`} style={journalCellStyle(f('account'), rowIndex)}>
          {fixed ? <span>{accounts.find(account => account.id === draft.parentId)?.name ?? draft.parentId}</span> : <AccountCombobox
            hideInPrint={Boolean(ledger)}
            imeFree
            ref={el => { accountRefs.current.set(draft.key, el) }}
            accounts={parentAccounts}
            value={draft.parentId}
            onChange={id => update(draft.key, { parentId: id, subId: '' })}
          />}
        </div>
        {removable && (
          <div role="cell" className={`${styles.removeCell} no-print`} style={journalCellStyle(f('account'), rowIndex)}>
            <Button className={styles.actionButton} aria-label={`${label}${sideDrafts.indexOf(draft) + 1}行目を削除`} type="button" size="sm" variant="outline" onClick={() => removeLine(draft.key)}>×</Button>
          </div>
        )}
        <div role="cell" className={cell} style={journalCellStyle(f('sub'), rowIndex)}>
          {fixed ? <span>{accounts.find(account => account.id === draft.subId)?.name}</span> : subAccounts.length > 0 && (
            <AccountCombobox
              hideInPrint={Boolean(ledger)}
              imeFree
              accounts={subAccounts}
              value={draft.subId}
              onChange={id => update(draft.key, { subId: id })}
              showCode={false}
              placeholder="補助科目"
            />
          )}
        </div>
        <div role="cell" className={cell} style={journalCellStyle(f('amount'), rowIndex)}>
          <input
            type="text"
            ref={ledger && draft.sourceId === ledger.initialLineId ? ledgerAmountRef : undefined}
            readOnly
            aria-label={`${label}${sideDrafts.indexOf(draft) + 1}行目の金額`}
            className="w-full border rounded text-right bg-background focus:outline-none focus:ring-1 focus:ring-ring"
            value={draft.amount}
            onFocus={handleAmountFocus}
            onBlur={() => { amountReplaceAll.current = false }}
            onKeyDown={e => handleAmountKeyDown(e, draft.key)}
            placeholder="0"
          />
        </div>
        <div role="cell" className={cell} style={journalCellStyle(f('tax'), rowIndex)}>
          <Select value={draft.taxCode || 'NONE'} onOpenChange={ledger ? open => { taxPopupOpen.current = open } : undefined}
            onValueChange={v => update(draft.key, { taxCode: v === 'NONE' ? '' : v })}>
            <SelectTrigger className="w-full"><SelectValue placeholder="税区分" /></SelectTrigger>
            <SelectContent className={ledger ? 'no-print' : undefined}>
              <SelectItem value="NONE">（なし）</SelectItem>
              {availableTaxCodes.map(t => <SelectItem key={t.id} value={t.id}>{t.short_name ?? t.name}</SelectItem>)}
            </SelectContent>
          </Select>
        </div>
      </>
    )
  }

  return (
    // 入力無効化は案内のため。確定済みの期はDBが最終的に拒否する。
    <fieldset ref={rowRef} disabled={closed || Boolean(ledger && saving)} tabIndex={ledger ? -1 : undefined} role="rowgroup" aria-label="複合仕訳の編集"
      className={`min-w-0 border-0 p-0 m-0 ${styles.grid} ${styles.editEntry} ${styles.editRow}`}
      style={{ ...JOURNAL_GRID_STYLE, ...journalFragmentStyle(rowCount) }} onKeyDown={handleKeyDown}
      onCompositionStart={ledger ? () => { composing.current = true } : undefined}
      onCompositionEnd={ledger ? () => { composing.current = false } : undefined}
      onBlur={ledger ? event => {
        if (!event.relatedTarget && !document.hasFocus()) return
        if (cancelling.current || !shouldSaveOnLedgerBlur({
          inRow: event.currentTarget.contains(event.relatedTarget),
          inPopup: taxPopupOpen.current || inSelectPopup(event.target) || inSelectPopup(event.relatedTarget),
          composing: composing.current,
        })) return
        void save()
      } : undefined}>
      {Array.from({ length: rowCount }, (_, rowIndex) => (
        <div key={rowIndex} role="row" className={styles.row}>
          {rowIndex === 0 && (
            <>
              <div role="cell" className={cell} style={journalCellStyle('date', 0)}>
                {period ? (
                  <DateInput imeFree ref={dateRef} commitRef={dateCommitRef} value={date} onChange={setDate} period={period} />
                ) : (
                  <Input ref={dateRef} type="date" value={date} onChange={e => setDate(e.target.value)} className="w-full" />
                )}
              </div>
              <div role="cell" className={cell} style={journalCellStyle('slip_number', 0)}>
                <Input ref={refNumRef} type="text" aria-label="伝票番号" value={referenceNumber} onChange={e => setReferenceNumber(e.target.value)} className="w-full" />
              </div>
            </>
          )}
          {renderSide('DEBIT', debitDrafts[rowIndex], rowIndex)}
          {renderSide('CREDIT', creditDrafts[rowIndex], rowIndex)}
        </div>
      ))}
      <div role="row" className={styles.row}>
        <div className={styles.editorSummary} style={journalCellStyle('description')}>
          <div role="cell" className={cell}>
            <Input ref={descriptionRef} value={description} onChange={e => setDescription(e.target.value)}
              placeholder="摘要（Enterで保存）" aria-label="摘要" className="w-full" list="desc-suggestions" />
          </div>
          <div role="cell" className={cell}>
            <Input value={supplement} onChange={e => setSupplement(e.target.value)} aria-label="補足" placeholder="補足" className="w-full" />
          </div>
          <div role="status" className={`text-xs ${balanced ? 'text-green-600' : 'text-red-500'}`}>
            借方合計：{totals.debit.toLocaleString()}　貸方合計：{totals.credit.toLocaleString()}
            {balanced ? '✓ バランスしています' : `✗ 差額：${Math.abs(totals.debit - totals.credit).toLocaleString()}`}
          </div>
        </div>
        <div role="cell" className={`${styles.formActions} no-print`} style={journalCellStyle('actions')}>
          <Button className={`${styles.actionButton} ${styles.primaryAction}`} type="button" size="sm" onClick={() => void save()} disabled={saving || closed}>
            {saving ? '保存中...' : '保存'}
          </Button>
          <Button className={styles.actionButton} type="button" size="sm" variant="outline" onClick={cancel}>キャンセル</Button>
          <Button className={styles.actionButton} type="button" size="sm" variant="outline" onClick={() => addLine('DEBIT')}>借方+</Button>
          <Button className={styles.actionButton} type="button" size="sm" variant="outline" onClick={() => addLine('CREDIT')}>貸方+</Button>
        </div>
      </div>
      {errorMessage && (
        <div role="row" className={styles.row}>
          <div role="cell" style={journalCellStyle('message', rowCount + 1)} className="border px-2 py-1 text-red-500 bg-red-50">
            {errorMessage}
          </div>
        </div>
      )}
    </fieldset>
  )
}
