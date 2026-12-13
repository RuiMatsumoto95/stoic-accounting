import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import {
  calculateEntryDeadline,
  classifyJournalEntry,
  ENTRY_CYCLE_GRACE_DAY_LIMITS,
  isValidEntryCycleDeadline,
  selectEntryCycleSetting,
  toTokyoEntryDate,
  type EntryCycle,
  type EntryCycleSetting,
} from '@/lib/entry-cycle'

const nextMonthEnd = {
  effectiveFrom: '2023-01-01',
  cycle: 'MONTHLY',
  deadlineRule: 'NEXT_MONTH_END',
  graceDays: 0,
} as const satisfies EntryCycleSetting

const cycles = Object.keys(ENTRY_CYCLE_GRACE_DAY_LIMITS) as EntryCycle[]

describe('仕訳の処理期限', () => {
  it.each([
    ['2023-02-28', '2023-03-31'],
    ['2024-02-29', '2024-03-31'],
    ['2024-03-31', '2024-04-30'],
    ['2024-12-31', '2025-01-31'],
  ])('%s の翌月末は %s', (date, deadline) => {
    expect(calculateEntryDeadline(date, nextMonthEnd)).toBe(deadline)
  })

  it.each([
    ['DAILY', '2024-12-31', 0, '2024-12-31'],
    ['DAILY', '2024-12-31', 1, '2025-01-01'],
    ['WEEKLY', '2024-12-29', 0, '2024-12-29'],
    ['WEEKLY', '2024-12-30', 0, '2025-01-05'],
    ['WEEKLY', '2025-01-05', 1, '2025-01-06'],
    ['MONTHLY', '2024-02-01', 0, '2024-02-29'],
    ['MONTHLY', '2024-12-30', 1, '2025-01-01'],
  ] as const)('%s の %s（猶予 %i日）の期限は %s', (cycle, date, graceDays, deadline) => {
    expect(calculateEntryDeadline(date, { cycle, deadlineRule: 'CYCLE_END_PLUS_DAYS', graceDays })).toBe(deadline)
  })

  it.each(cycles)('%s の日数上限と範囲外を区別する', cycle => {
    const limit = ENTRY_CYCLE_GRACE_DAY_LIMITS[cycle]
    expect(isValidEntryCycleDeadline(cycle, 'CYCLE_END_PLUS_DAYS', limit)).toBe(true)
    for (const graceDays of [-1, 0.5, limit + 1]) {
      expect(isValidEntryCycleDeadline(cycle, 'CYCLE_END_PLUS_DAYS', graceDays)).toBe(false)
    }
    expect(isValidEntryCycleDeadline(cycle, 'NEXT_MONTH_END', 0)).toBe(cycle === 'MONTHLY')
    expect(isValidEntryCycleDeadline(cycle, 'NEXT_MONTH_END', 1)).toBe(false)
  })

  it('実在しない取引日や未定義の設定を拒否する', () => {
    expect(isValidEntryCycleDeadline('YEARLY', 'CYCLE_END_PLUS_DAYS', 0)).toBe(false)
    expect(isValidEntryCycleDeadline('MONTHLY', 'UNKNOWN', 0)).toBe(false)
    expect(() => calculateEntryDeadline('2023-02-29', nextMonthEnd)).toThrow(RangeError)
    expect(() => calculateEntryDeadline('2024-01-01', { ...nextMonthEnd, graceDays: 1 })).toThrow(RangeError)
  })

  it('アプリの検証表がDBの期限CHECKと一致する', () => {
    const migration = readFileSync(
      new URL('../supabase/manual-migrations/20261213180000_company_entry_cycles.sql', import.meta.url), 'utf8',
    )
    const deadlineCheck = migration.match(/constraint company_entry_cycles_deadline_check check \(([\s\S]*?)\r?\n {2}\)\r?\n\);/)?.[1]
    const caseArms = cycles.map(cycle => `when '${cycle}' then ${ENTRY_CYCLE_GRACE_DAY_LIMITS[cycle]}`).join(' ')
    expect(deadlineCheck?.replace(/\s+/g, ' ').trim()).toBe(
      `(deadline_rule = 'CYCLE_END_PLUS_DAYS' and grace_days between 0 and case cycle ${caseArms} else -1 end)`
      + " or (deadline_rule = 'NEXT_MONTH_END' and cycle = 'MONTHLY' and grace_days = 0)",
    )
  })

  it('暦の400年周期の毎日で、許可された最長期限が暦の2か月以内に収まる', () => {
    const maxSettings = cycles.map(cycle => ({
      cycle, deadlineRule: 'CYCLE_END_PLUS_DAYS' as const, graceDays: ENTRY_CYCLE_GRACE_DAY_LIMITS[cycle],
    }))
    const policies = [...maxSettings, nextMonthEnd]
    const daysInPeriod = 146_097
    const day = new Date('2000-01-01T00:00:00Z')
    for (let i = 0; i < daysInPeriod; i++, day.setUTCDate(day.getUTCDate() + 1)) {
      const date = day.toISOString().slice(0, 10)
      const targetYear = day.getUTCFullYear()
      const targetMonth = day.getUTCMonth() + 2
      const lastDay = new Date(Date.UTC(targetYear, targetMonth + 1, 0)).getUTCDate()
      const limit = new Date(Date.UTC(targetYear, targetMonth, Math.min(day.getUTCDate(), lastDay))).toISOString().slice(0, 10)
      for (const setting of policies) {
        const deadline = calculateEntryDeadline(date, setting)
        if (deadline < date || deadline > limit) {
          throw new Error(`${date} ${setting.cycle}/${setting.deadlineRule}: ${deadline}（上限 ${limit}）`)
        }
      }
    }
    expect(day.toISOString().slice(0, 10)).toBe('2400-01-01')
  }, 20_000)
})

describe('仕訳の処理期限後判定', () => {
  it.each([
    ['2024-04-30T23:59:59+09:00', '2024-04-30', 'on-time'],
    ['2024-04-30T14:59:59.999999Z', '2024-04-30', 'on-time'],
    ['2024-05-01T00:00:00+09:00', '2024-05-01', 'late'],
    ['2024-04-30T15:00:00Z', '2024-05-01', 'late'],
  ])('入力日時 %s をJSTの日付と期限で判定する', (createdAt, tokyoDate, status) => {
    const origin = { transactionDate: '2024-03-31', createdAt }
    expect(toTokyoEntryDate(createdAt)).toBe(tokyoDate)
    expect(classifyJournalEntry(origin, [nextMonthEnd])).toEqual({ ...origin, status, deadline: '2024-04-30' })
  })

  it('混在する設定から各当初取引日に適用される最新設定を選ぶ', () => {
    const changed = { effectiveFrom: '2024-04-01', cycle: 'DAILY', deadlineRule: 'CYCLE_END_PLUS_DAYS', graceDays: 0 } as const
    const future = { ...nextMonthEnd, effectiveFrom: '2024-07-01' }
    const settings = [changed, future, nextMonthEnd]
    const createdAt = '2024-05-01T00:00:00+09:00'
    expect(selectEntryCycleSetting('2024-03-31', settings)).toBe(nextMonthEnd)
    expect(selectEntryCycleSetting('2024-04-01', settings)).toBe(changed)
    expect(classifyJournalEntry({ transactionDate: '2024-03-31', createdAt }, settings))
      .toMatchObject({ status: 'late', deadline: '2024-04-30' })
    expect(classifyJournalEntry({ transactionDate: '2024-04-01', createdAt }, settings))
      .toMatchObject({ status: 'late', deadline: '2024-04-01' })
  })

  it('未設定と適用前を対象外とし、対象外を入力日時NULLより先に判定する', () => {
    expect(classifyJournalEntry(null, [])).toEqual({ status: 'out-of-scope' })
    expect(classifyJournalEntry({ transactionDate: '2022-12-31', createdAt: null }, [nextMonthEnd]))
      .toEqual({ status: 'out-of-scope' })
  })

  it('当初版なしと入力日時不明を区別する', () => {
    expect(classifyJournalEntry(null, [nextMonthEnd])).toEqual({ status: 'undetermined', reason: 'missing-origin' })
    expect(classifyJournalEntry({ transactionDate: null, createdAt: null }, [nextMonthEnd]))
      .toEqual({ status: 'undetermined', reason: 'missing-origin' })
    expect(classifyJournalEntry({ transactionDate: '2024-03-31', createdAt: null }, [nextMonthEnd]))
      .toEqual({ status: 'undetermined', reason: 'missing-input-timestamp' })
  })
})
