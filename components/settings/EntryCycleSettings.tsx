'use client'

import { useState } from 'react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { useCompany } from '@/contexts/CompanyContext'
import {
  ENTRY_CYCLE_GRACE_DAY_LIMITS, isValidEntryCycleDeadline, toTokyoEntryDate,
  type EntryCycle, type EntryDeadlineRule,
} from '@/lib/entry-cycle'
import { formatJournalTimestamp } from '@/lib/journal-metadata'
import { useEntryCycleSettings } from '@/lib/use-entry-cycle-settings'

const cycleLabels: Record<EntryCycle, string> = { DAILY: '日次', WEEKLY: '週次（月曜始まり）', MONTHLY: '月次' }
const deadlineLabels: Record<EntryDeadlineRule, string> = {
  CYCLE_END_PLUS_DAYS: 'サイクル末日＋猶予日数',
  NEXT_MONTH_END: '翌月末まで',
}

function nextDate(date: string) {
  const value = new Date(`${date}T00:00:00Z`)
  value.setUTCDate(value.getUTCDate() + 1)
  return value.toISOString().slice(0, 10)
}

function minimumEffectiveDate(latest?: string) {
  const today = toTokyoEntryDate(new Date().toISOString())
  return nextDate(latest && latest > today ? latest : today)
}

function EntryCycleSettingsForCompany({ companyId }: { companyId: string }) {
  const { history, saving, saveError, clearSaveError, save, retryHistory } = useEntryCycleSettings(companyId)
  const [cycle, setCycle] = useState<EntryCycle | ''>('')
  const [deadlineRule, setDeadlineRule] = useState<EntryDeadlineRule | ''>('')
  const [graceDays, setGraceDays] = useState('')
  const [effectiveFrom, setEffectiveFrom] = useState('')
  const [fieldError, setFieldError] = useState<{ date: boolean; message: string } | null>(null)
  const rows = history.status === 'ready' ? history.rows : null
  const latest = rows?.[0]?.effectiveFrom
  const disabled = saving || history.status !== 'ready'
  const error = fieldError ?? saveError

  const clearErrors = () => { setFieldError(null); clearSaveError() }

  function submit() {
    if (disabled) return
    clearErrors()
    const normalizedDays = graceDays.normalize('NFKC').trim()
    const days = deadlineRule === 'NEXT_MONTH_END' ? 0 : /^\d+$/.test(normalizedDays) ? Number(normalizedDays) : NaN
    if (!cycle || !deadlineRule || !isValidEntryCycleDeadline(cycle, deadlineRule, days)) {
      setFieldError({ date: false, message: 'サイクル・期限方式・猶予日数を確認してください。' })
      return
    }
    const minimum = minimumEffectiveDate(latest)
    if (!/^\d{4}-\d{2}-\d{2}$/.test(effectiveFrom) || effectiveFrom < minimum) {
      setFieldError({ date: true, message: `適用開始日は ${minimum} 以降を指定してください。` })
      return
    }
    void save({ cycle, deadlineRule, graceDays: days, effectiveFrom })
  }

  return (
    <section aria-labelledby="entry-cycle-title" className="space-y-3">
      <h2 id="entry-cycle-title" className="text-lg font-semibold">仕訳の処理サイクル</h2>
      <p className="text-sm text-muted-foreground">
        事務処理規程に合わせて事前に登録してください。設定は追記され、保存後の取り消しはできません。
      </p>
      {history.status === 'loading' && <p role="status" className="text-sm">設定履歴を取得しています。</p>}
      {history.status === 'failed' && (
        <div className="flex flex-wrap items-center gap-2">
          <p role="alert" className="text-sm text-destructive">
            {history.saved ? '保存済み・履歴の再取得に失敗' : '設定履歴の取得に失敗しました。'} {history.message}
          </p>
          <Button type="button" variant="outline" size="sm" onClick={() => void retryHistory()}>再取得</Button>
        </div>
      )}
      {rows?.length === 0 && <p className="text-sm">未設定</p>}
      {rows && rows.length > 0 && (
        <div className="overflow-x-auto">
          <table aria-label="処理サイクルの設定履歴" className="w-full whitespace-nowrap text-left text-sm">
            <thead><tr className="border-b">
              {['適用開始日', 'サイクル', '期限方式', '猶予日数', '登録日時'].map(label => (
                <th key={label} scope="col" className="px-2 py-1.5 font-medium">{label}</th>
              ))}
            </tr></thead>
            <tbody>{rows.map(row => (
              <tr key={row.effectiveFrom} className="border-b">
                <td className="px-2 py-1.5">{row.effectiveFrom}</td>
                <td className="px-2 py-1.5">{cycleLabels[row.cycle]}</td>
                <td className="px-2 py-1.5">{deadlineLabels[row.deadlineRule]}</td>
                <td className="px-2 py-1.5">{row.graceDays}日</td>
                <td className="px-2 py-1.5">{formatJournalTimestamp(row.createdAt)}</td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
      <fieldset disabled={disabled} className="space-y-3">
        <Button type="button" size="sm" variant="outline" onClick={() => {
          clearErrors(); setCycle('MONTHLY'); setDeadlineRule('NEXT_MONTH_END'); setGraceDays('0')
        }}>月次・翌月末までを選択</Button>
        <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
          <div className="space-y-1">
            <Label htmlFor="entry-cycle">サイクル</Label>
            <select id="entry-cycle" value={cycle} className="h-9 w-full rounded-md border bg-background px-2 text-sm"
              onChange={event => {
                clearErrors()
                const value = event.target.value as EntryCycle | ''
                setCycle(value)
                if (value !== 'MONTHLY' && deadlineRule === 'NEXT_MONTH_END') setDeadlineRule('')
              }}>
              <option value="">選択してください</option>
              {Object.entries(cycleLabels).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </div>
          <div className="space-y-1">
            <Label htmlFor="entry-deadline-rule">期限方式</Label>
            <select id="entry-deadline-rule" value={deadlineRule} className="h-9 w-full rounded-md border bg-background px-2 text-sm"
              onChange={event => {
                clearErrors()
                const value = event.target.value as EntryDeadlineRule | ''
                setDeadlineRule(value)
                if (value === 'NEXT_MONTH_END') setGraceDays('0')
              }}>
              <option value="">選択してください</option>
              <option value="CYCLE_END_PLUS_DAYS">{deadlineLabels.CYCLE_END_PLUS_DAYS}</option>
              {cycle === 'MONTHLY' && <option value="NEXT_MONTH_END">{deadlineLabels.NEXT_MONTH_END}</option>}
            </select>
          </div>
          <div className="space-y-1">
            <Label htmlFor="entry-grace-days">猶予日数</Label>
            <Input id="entry-grace-days" inputMode="numeric" value={graceDays} disabled={deadlineRule === 'NEXT_MONTH_END'}
              placeholder={cycle ? `0〜${ENTRY_CYCLE_GRACE_DAY_LIMITS[cycle]}日` : undefined}
              onChange={event => { clearErrors(); setGraceDays(event.target.value) }} />
          </div>
          <div className="space-y-1">
            <Label htmlFor="entry-effective-from">適用開始日</Label>
            <Input id="entry-effective-from" type="date" min={minimumEffectiveDate(latest)} value={effectiveFrom}
              aria-invalid={error?.date || undefined} aria-describedby={error?.date ? 'entry-effective-error' : undefined}
              onChange={event => { clearErrors(); setEffectiveFrom(event.target.value) }} />
            {error?.date && <p id="entry-effective-error" role="alert" className="text-sm text-destructive">{error.message}</p>}
          </div>
        </div>
        {error && !error.date && <p role="alert" className="text-sm text-destructive">{error.message}</p>}
        <Button type="button" size="sm" disabled={disabled} onClick={submit}>{saving ? '保存中…' : '保存'}</Button>
      </fieldset>
    </section>
  )
}

export default function EntryCycleSettings() {
  const { id } = useCompany()
  return <EntryCycleSettingsForCompany key={id} companyId={id} />
}
