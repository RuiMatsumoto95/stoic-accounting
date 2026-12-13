import { assertActiveCompany } from './company-guard'
import { isValidEntryCycleDeadline, type EntryCycleSetting, type JournalEntryOrigin } from './entry-cycle'
import { DatabaseError, ERROR_CODES } from './errors'
import { chunkItems, readAllCountedPages } from './report-pagination'
import { supabase } from './supabase'
import { translateSupabaseError } from './supabase-error-handler'

type SettingRow = {
  effective_from: string
  cycle: EntryCycleSetting['cycle']
  deadline_rule: EntryCycleSetting['deadlineRule']
  grace_days: number
  created_at: string
}

type OriginRow = {
  entry_id: string
  has_origin: boolean
  transaction_date: string | null
  created_at: string | null
}

export type EntryCycleHistoryItem = EntryCycleSetting & { createdAt: string }

export async function readCompanyEntryCycles(companyId: string): Promise<EntryCycleHistoryItem[]> {
  const rows = await readAllCountedPages<SettingRow & { id: string }>(async (from, to) => {
    const { data, count, error } = await supabase
      .rpc('get_company_entry_cycles', { p_company_id: companyId }, { count: 'exact' })
      .order('effective_from', { ascending: false }).range(from, to)
      .overrideTypes<SettingRow[], { merge: false }>()
    if (error) throw translateSupabaseError(error)
    return {
      data: Array.isArray(data) ? data.map((row: SettingRow) => ({ ...row, id: row.effective_from })) : null,
      count, error: null,
    }
  })
  return rows.map(row => {
    if (!isValidEntryCycleDeadline(row.cycle, row.deadline_rule, row.grace_days)
      || !Number.isFinite(Date.parse(row.effective_from)) || !Number.isFinite(Date.parse(row.created_at))) {
      throw new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '処理サイクルの設定履歴を読み取れませんでした。再取得してください。')
    }
    return {
      effectiveFrom: row.effective_from,
      cycle: row.cycle,
      deadlineRule: row.deadline_rule,
      graceDays: row.grace_days,
      createdAt: row.created_at,
    }
  })
}

export async function saveCompanyEntryCycle(companyId: string, setting: EntryCycleSetting): Promise<void> {
  assertActiveCompany(companyId)
  const { error } = await supabase.rpc('save_company_entry_cycle', {
    p_company_id: companyId,
    p_effective_from: setting.effectiveFrom,
    p_cycle: setting.cycle,
    p_deadline_rule: setting.deadlineRule,
    p_grace_days: setting.graceDays,
  })
  if (error) throw translateSupabaseError(error)
}

export async function readJournalEntryOrigins(companyId: string, periodId: string, ids: string[]) {
  const origins = new Map<string, JournalEntryOrigin | null>()
  for (const batch of chunkItems(ids, 100)) {
    const { data, error } = await supabase.rpc('get_journal_entry_origins', {
      p_company_id: companyId,
      p_period_id: periodId,
      p_entry_ids: batch,
    }).overrideTypes<OriginRow[], { merge: false }>()
    if (error) throw translateSupabaseError(error)
    const expected = new Set(batch)
    if (!Array.isArray(data) || data.length !== batch.length || expected.size !== batch.length) throw incompleteOrigins()
    for (const { entry_id, has_origin, transaction_date, created_at } of data) {
      if (!expected.delete(entry_id) || typeof has_origin !== 'boolean'
        || (transaction_date !== null && typeof transaction_date !== 'string')
        || (created_at !== null && typeof created_at !== 'string')
        || (!has_origin && (transaction_date !== null || created_at !== null))) throw incompleteOrigins()
      origins.set(entry_id, has_origin ? { transactionDate: transaction_date, createdAt: created_at } : null)
    }
  }
  return origins
}

function incompleteOrigins() {
  return new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '当初版の取得結果が一致しませんでした。再取得してください。')
}
