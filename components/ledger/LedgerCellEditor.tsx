import { useEffect, useRef, useState, type FocusEvent, type ReactNode } from 'react'
import AccountCombobox from '@/components/journals/AccountCombobox'
import DateInput, { type DateInputHandle } from '@/components/journals/DateInput'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import type { AccountWithAliases } from '@/lib/account-search'
import type { FiscalPeriod } from '@/lib/fiscal-period'
import { applyImeFreeAmountKey } from '@/lib/ime-free-input'
import type { JournalEntryForEdit } from '@/lib/journal-fetch'
import type { LedgerChange, LedgerEdit, LedgerScope } from '@/lib/ledger-edit'
import { ledgerColumns, ledgerEditAction, ledgerKeyAction, shouldSaveOnLedgerBlur, type LedgerColumn, type LedgerHeader } from '@/lib/ledger-edit-ui'
import { parseReferenceNumberInput } from '@/lib/reference-number'
import { filterTaxCodes, type TaxCode, type TaxMethod } from '@/lib/tax-codes'

type Props = {
  entry: JournalEntryForEdit
  edit: LedgerEdit
  scope: LedgerScope
  accounts: AccountWithAliases[]
  taxCodes: TaxCode[]
  taxMethod: TaxMethod
  period: FiscalPeriod
  column: LedgerColumn
  text?: string
  values: Record<LedgerColumn, ReactNode>
  saving: boolean
  closed: boolean
  onSave: (header: LedgerHeader, change: LedgerChange) => void
  onError: (message: string) => void
  onCancel: () => void
}

const control = 'h-8 w-full min-w-0 rounded border bg-background px-2 text-sm'

export default function LedgerCellEditor({
  entry, edit, scope, accounts, taxCodes, taxMethod, period, column, text, values, saving, closed,
  onSave, onError, onCancel,
}: Props) {
  const own = edit.clickedLine
  const counter = edit.isCompound ? undefined : edit.lines.find(line => line.side !== own.side)
  const counterAccount = accounts.find(account => account.id === counter?.account_id)
  const [date, setDate] = useState(entry.date)
  const [reference, setReference] = useState(column === 'reference' && text ? text : String(entry.reference_number ?? ''))
  const [description, setDescription] = useState(column === 'description' && text ? text : entry.description)
  const [supplement, setSupplement] = useState(entry.supplement ?? '')
  const amountColumn = own.side === 'DEBIT' ? 'debit' : 'credit'
  const [amount, setAmount] = useState(column === amountColumn && text ? text : String(own.amount))
  const [ownAccountId, setOwnAccountId] = useState(own.account_id)
  const [counterParent, setCounterParent] = useState(counterAccount?.parent_id ?? counter?.account_id ?? '')
  const [counterSub, setCounterSub] = useState(counterAccount?.parent_id ? counterAccount.id : '')
  const [ownTax, setOwnTax] = useState(own.tax_code)
  const [counterTax, setCounterTax] = useState(counter?.tax_code ?? null)
  const rowRef = useRef<HTMLTableRowElement>(null)
  const dateCommit = useRef<DateInputHandle>(null)
  const composing = useRef(false)
  const replaceAmount = useRef(false)
  const initialAmount = useRef(column === amountColumn && Boolean(text))
  const leaving = useRef(false)

  useEffect(() => {
    const activeCell = rowRef.current?.querySelector<HTMLElement>('[data-ledger-input="' + column + '"] input, [data-ledger-input="' + column + '"] select')
    const firstInput = rowRef.current?.querySelector<HTMLElement>('input')
    const target = activeCell ?? firstInput
    target?.focus()
  }, [column])

  function save() {
    if (saving || closed) return
    const committedDate = dateCommit.current ? dateCommit.current.commit() : date
    if (!committedDate) { onError('正しい日付を入力してください。'); return }
    if (committedDate < period.start_date || committedDate > period.end_date) { onError('会計期間内の日付を入力してください。'); return }
    const parsed = parseReferenceNumberInput(reference)
    if (!parsed.ok) { onError(parsed.message); return }
    const change: LedgerChange = { kind: 'cell', own: { tax_code: ownTax } }
    if (!edit.isCompound) {
      change.own = { account_id: ownAccountId, amount, tax_code: ownTax }
      change.counter = { account_id: counterSub || counterParent, tax_code: counterTax }
    }
    onSave({ date: committedDate, referenceNumber: parsed.value, description, supplement }, change)
  }

  function leave(event: FocusEvent<HTMLTableRowElement>) {
    if (!event.relatedTarget && !document.hasFocus()) return
    if (leaving.current || !shouldSaveOnLedgerBlur({
      inRow: event.currentTarget.contains(event.relatedTarget),
      inPopup: false,
      composing: composing.current,
    })) return
    save()
  }

  const parents = accounts.filter(account => !account.parent_id)
  const ownOptions = accounts.filter(account => edit.allowedAccountIds.has(account.id))
  const counterOptions = accounts.filter(account => account.parent_id === counterParent)
  const isEditable = (field: LedgerColumn) => ledgerEditAction(edit, scope, field) === 'cell'
  const taxSelect = (label: string, value: string | null, onChange: (value: string | null) => void) => {
    const choices = filterTaxCodes(taxCodes, taxMethod)
    const previous = value && !choices.some(code => code.id === value) ? taxCodes.find(code => code.id === value) : null
    return <select aria-label={label} className={control} disabled={closed} value={value ?? ''} onChange={event => onChange(event.target.value || null)}>
      <option value="">（なし）</option>
      {value && !choices.some(code => code.id === value) && <option value={value}>{previous?.short_name ?? previous?.name ?? value}</option>}
      {choices.map(code => <option key={code.id} value={code.id}>{code.short_name ?? code.name}</option>)}
    </select>
  }

  const editors: Partial<Record<LedgerColumn, ReactNode>> = {
    date: <DateInput imeFree value={date} commitRef={dateCommit} period={period} onChange={setDate} initialInputText={column === 'date' ? text : undefined} />,
    reference: <Input aria-label="伝票No" className={control} value={reference} onChange={event => setReference(event.target.value)} />,
    account: <select aria-label="自分の補助科目" className={control} value={ownAccountId} onChange={event => setOwnAccountId(event.target.value)}>
      {ownOptions.map(account => <option key={account.id} value={account.id}>{account.parent_id ? account.name : account.name + '（補助なし）'}</option>)}
    </select>,
    counter: <AccountCombobox imeFree hideInPrint accounts={parents} value={counterParent} placeholder="相手科目" initialQuery={column === 'counter' ? text : undefined}
      onChange={id => { if (id !== counterParent) { setCounterParent(id); setCounterSub('') } }} />,
    counterSub: counterOptions.length > 0 ? <div className="space-y-1">
      <AccountCombobox imeFree hideInPrint showCode={false} accounts={counterOptions} value={counterSub}
        placeholder="相手補助" initialQuery={column === 'counterSub' ? text : undefined} onChange={setCounterSub} />
      {counterSub && <Button type="button" variant="ghost" size="sm" onClick={() => setCounterSub('')}>補助を外す</Button>}
    </div> : values.counterSub,
    description: <div className="space-y-1">
      <Input aria-label="摘要" className={control} value={description} onChange={event => setDescription(event.target.value)} />
      <Input aria-label="補足" placeholder="補足" className={control} value={supplement} onChange={event => setSupplement(event.target.value)} />
      <div className="flex gap-1">
        <Button type="button" size="sm" disabled={closed || saving} onClick={save}>{saving ? '保存中…' : '保存'}</Button>
        <Button type="button" size="sm" variant="outline" disabled={saving} onClick={() => { leaving.current = true; onCancel() }}>取消</Button>
      </div>
    </div>,
    counterTax: taxSelect('相手税区分', counterTax, setCounterTax),
    tax: taxSelect('税区分', ownTax, setOwnTax),
    [amountColumn]: <Input aria-label={own.side === 'DEBIT' ? '借方金額' : '貸方金額'} className={control + ' text-right tabular-nums'} readOnly value={amount}
      onFocus={event => { replaceAmount.current = !initialAmount.current; initialAmount.current = false; if (replaceAmount.current) event.currentTarget.select() }}
      onKeyDown={event => {
        const next = applyImeFreeAmountKey(amount, event.nativeEvent, replaceAmount.current)
        if (next === null) return
        event.preventDefault()
        replaceAmount.current = false
        setAmount(next)
      }} />,
  }

  return <tr ref={rowRef} aria-busy={saving} className="no-print border-b bg-muted/40 align-top"
    onBlur={leave} onCompositionStart={() => { composing.current = true }} onCompositionEnd={() => { composing.current = false }}
    onKeyDown={event => {
      const action = ledgerKeyAction(event.nativeEvent, 'edit', column, composing.current, (event.target as HTMLElement).tagName === 'SELECT' && event.key === 'Enter')
      if (!action) return
      event.preventDefault()
      if (action.kind === 'save') save()
      if (action.kind === 'cancel' && !saving) { leaving.current = true; onCancel() }
    }}>
    {ledgerColumns.map(([field]) => <td key={field} tabIndex={-1} data-ledger-input={field} className="px-2 py-1.5">
      {isEditable(field) ? <fieldset className="min-w-0" disabled={saving || closed}>{editors[field]}</fieldset> : values[field]}
    </td>)}
  </tr>
}
