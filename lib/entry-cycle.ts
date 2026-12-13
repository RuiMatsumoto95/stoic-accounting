export const ENTRY_CYCLE_GRACE_DAY_LIMITS = {
  DAILY: 59,
  WEEKLY: 53,
  MONTHLY: 29,
} as const

export type EntryCycle = keyof typeof ENTRY_CYCLE_GRACE_DAY_LIMITS
export type EntryDeadlineRule = 'CYCLE_END_PLUS_DAYS' | 'NEXT_MONTH_END'

export type EntryCycleSetting = {
  effectiveFrom: string
  cycle: EntryCycle
  deadlineRule: EntryDeadlineRule
  graceDays: number
}

export type JournalEntryOrigin = {
  transactionDate: string | null
  createdAt: string | null
}

export type EntryCycleResult =
  | { status: 'out-of-scope' }
  | { status: 'undetermined'; reason: 'missing-origin' | 'missing-input-timestamp' }
  | { status: 'on-time' | 'late'; transactionDate: string; createdAt: string; deadline: string }

const tokyoDateFormatter = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Asia/Tokyo',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
})

export function isValidEntryCycleDeadline(cycle: string, deadlineRule: string, graceDays: number): boolean {
  if (deadlineRule === 'NEXT_MONTH_END') return cycle === 'MONTHLY' && graceDays === 0
  return deadlineRule === 'CYCLE_END_PLUS_DAYS'
    && Object.hasOwn(ENTRY_CYCLE_GRACE_DAY_LIMITS, cycle)
    && Number.isInteger(graceDays)
    && graceDays >= 0
    && graceDays <= ENTRY_CYCLE_GRACE_DAY_LIMITS[cycle as EntryCycle]
}

export function selectEntryCycleSetting(
  transactionDate: string,
  settings: readonly EntryCycleSetting[],
): EntryCycleSetting | undefined {
  let selected: EntryCycleSetting | undefined
  for (const setting of settings) {
    if (setting.effectiveFrom <= transactionDate && (!selected || setting.effectiveFrom > selected.effectiveFrom)) {
      selected = setting
    }
  }
  return selected
}

export function calculateEntryDeadline(
  transactionDate: string,
  { cycle, deadlineRule, graceDays }: Pick<EntryCycleSetting, 'cycle' | 'deadlineRule' | 'graceDays'>,
): string {
  if (!isValidEntryCycleDeadline(cycle, deadlineRule, graceDays)) {
    throw new RangeError('処理サイクルと期限方式の組み合わせが不正です')
  }
  // 暦日の計算はUTCで行い、実入力日時のタイムゾーン変換と分ける。
  const deadline = new Date(`${transactionDate}T00:00:00Z`)
  if (!Number.isFinite(deadline.getTime()) || deadline.toISOString().split('T')[0] !== transactionDate) {
    throw new RangeError('取引日が不正です')
  }

  if (deadlineRule === 'NEXT_MONTH_END') {
    // 翌々月の0日で翌月末を求め、元の取引日の日番号を引き継がない。
    deadline.setUTCMonth(deadline.getUTCMonth() + 2, 0)
  } else {
    if (cycle === 'WEEKLY') {
      deadline.setUTCDate(deadline.getUTCDate() + (7 - deadline.getUTCDay()) % 7)
    } else if (cycle === 'MONTHLY') {
      deadline.setUTCMonth(deadline.getUTCMonth() + 1, 0)
    }
    deadline.setUTCDate(deadline.getUTCDate() + graceDays)
  }
  return deadline.toISOString().split('T')[0]
}

export function toTokyoEntryDate(timestamp: string): string {
  // timestamptz に含まれるオフセットを使い、端末設定に依存する曖昧な入力は拒否する。
  if (!/(?:Z|[+-]\d{2}:\d{2})$/i.test(timestamp)) throw new RangeError('入力日時に時差の指定がありません')
  const parts = tokyoDateFormatter.formatToParts(new Date(timestamp))
  const year = parts.find(part => part.type === 'year')!.value.padStart(4, '0')
  const month = parts.find(part => part.type === 'month')!.value
  const day = parts.find(part => part.type === 'day')!.value
  return `${year}-${month}-${day}`
}

export function classifyJournalEntry(
  origin: JournalEntryOrigin | null,
  settings: readonly EntryCycleSetting[],
): EntryCycleResult {
  if (settings.length === 0) return { status: 'out-of-scope' }
  if (!origin || origin.transactionDate === null) {
    return { status: 'undetermined', reason: 'missing-origin' }
  }
  const { transactionDate, createdAt } = origin
  const setting = selectEntryCycleSetting(transactionDate, settings)
  if (!setting) return { status: 'out-of-scope' }
  if (createdAt === null) return { status: 'undetermined', reason: 'missing-input-timestamp' }

  const deadline = calculateEntryDeadline(transactionDate, setting)
  const inputDate = toTokyoEntryDate(createdAt)
  return {
    status: Date.parse(inputDate) > Date.parse(deadline) ? 'late' : 'on-time',
    transactionDate,
    createdAt,
    deadline,
  }
}
