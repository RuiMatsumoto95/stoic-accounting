import { Button } from '@/components/ui/button'
import { ValidationError } from '@/lib/errors'
import { ledgerAmountRule, readLedgerSearch } from '@/lib/ledger-search'
import type { FiscalPeriod } from '@/lib/fiscal-period'

export const initialLedgerSearch = {
  date: false, from: '', to: '',
  amount: false, amountMode: 'single', operator: 'equal', value: '', min: '', max: '',
  description: false, descriptionMode: 'contains', keyword: '',
}

type Draft = typeof initialLedgerSearch

export function parseLedgerSearchDraft(draft: Draft) {
  const params = new URLSearchParams()
  if (draft.date) {
    params.set('dateFrom', draft.from)
    params.set('dateTo', draft.to)
  }
  if (draft.amount) {
    if (draft.amountMode === 'range') {
      if (!draft.min.trim() || !draft.max.trim()) throw new ValidationError('INVALID_LEDGER_SEARCH', '金額範囲の下限と上限を指定してください。')
      params.set('amountMin', draft.min)
      params.set('amountMax', draft.max)
    } else {
      if (draft.operator !== 'atMost') params.set('amountMin', draft.value)
      if (draft.operator !== 'atLeast') params.set('amountMax', draft.value)
    }
  }
  if (draft.description) {
    params.set('description', draft.descriptionMode)
    if (draft.descriptionMode === 'contains') params.set('keyword', draft.keyword)
  }
  return readLedgerSearch(params)
}

const field = 'rounded border bg-background px-2 py-1 disabled:opacity-50'

export default function LedgerSearchFields({
  draft, onChange, period, disabled, error, onSearch, onClear,
}: {
  draft: Draft
  onChange: (draft: Draft) => void
  period: FiscalPeriod
  disabled: boolean
  error: string
  onSearch: () => void
  onClear: () => void
}) {
  const set = <K extends keyof Draft>(key: K, value: Draft[K]) => onChange({ ...draft, [key]: value })
  return <fieldset className="no-print mb-5 space-y-3 rounded-md border p-3 text-sm" disabled={disabled}>
    <legend className="px-1 font-medium">検索条件</legend>
    <div className="flex flex-wrap items-center gap-2">
      <label className="flex w-20 items-center gap-2">
        <input type="checkbox" checked={draft.date} onChange={event => {
          onChange(event.target.checked ? { ...draft, date: true, from: period.start_date, to: period.end_date } : { ...draft, date: false })
        }} />日付
      </label>
      <input className={field} aria-label="開始日" type="date" value={draft.from} disabled={!draft.date}
        onChange={event => set('from', event.target.value)} />
      <span aria-hidden="true">～</span>
      <input className={field} aria-label="終了日" type="date" value={draft.to} disabled={!draft.date}
        onChange={event => set('to', event.target.value)} />
    </div>
    <div className="flex flex-wrap items-center gap-2">
      <label className="flex w-20 items-center gap-2">
        <input type="checkbox" checked={draft.amount} onChange={event => set('amount', event.target.checked)} />金額
      </label>
      <select className={field} aria-label="金額の指定方法" disabled={!draft.amount} value={draft.amountMode}
        onChange={event => set('amountMode', event.target.value)}>
        <option value="single">金額指定</option><option value="range">範囲指定</option>
      </select>
      {draft.amountMode === 'range' ? <>
        <input className={field + ' w-32'} aria-label="金額の下限" inputMode="decimal" value={draft.min} disabled={!draft.amount}
          onChange={event => set('min', event.target.value)} />
        <span aria-hidden="true">～</span>
        <input className={field + ' w-32'} aria-label="金額の上限" inputMode="decimal" value={draft.max} disabled={!draft.amount}
          onChange={event => set('max', event.target.value)} />
      </> : <>
        <input className={field + ' w-32'} aria-label="指定金額" inputMode="decimal" value={draft.value} disabled={!draft.amount}
          onChange={event => set('value', event.target.value)} />
        <select className={field} aria-label="金額の比較条件" value={draft.operator} disabled={!draft.amount}
          onChange={event => set('operator', event.target.value)}>
          <option value="equal">と等しい</option><option value="atLeast">以上</option><option value="atMost">以下</option>
        </select>
      </>}
      <span className="text-muted-foreground">{ledgerAmountRule}</span>
    </div>
    <div className="flex flex-wrap items-center gap-2">
      <label className="flex w-20 items-center gap-2">
        <input type="checkbox" checked={draft.description} onChange={event => set('description', event.target.checked)} />摘要
      </label>
      <select className={field} aria-label="摘要の検索方法" disabled={!draft.description} value={draft.descriptionMode}
        onChange={event => set('descriptionMode', event.target.value)}>
        <option value="contains">キーワードを含む</option><option value="empty">空欄を探す</option>
      </select>
      {draft.descriptionMode === 'contains' && <input className={field + ' w-56'} aria-label="摘要のキーワード"
        value={draft.keyword} disabled={!draft.description} onChange={event => set('keyword', event.target.value)} />}
    </div>
    {error && <p role="alert" className="text-destructive">{error}</p>}
    <div className="flex gap-2">
      <Button type="button" onClick={onSearch}>検索</Button>
      <Button type="button" variant="outline" onClick={onClear}>クリア</Button>
    </div>
  </fieldset>
}
