import { supabase } from '@/lib/supabase'
import { assertActiveCompany } from '@/lib/company-guard'
import { JOURNAL_HEADER_COLUMNS, JOURNAL_LINE_COLUMNS, queryJournalEntries } from '@/lib/journal-query'
import type { SearchParams } from '@/components/journals/JournalSearch'
import type { JournalEntryWithLines } from '@/components/journals/JournalForm'
import { DatabaseError, ERROR_CODES } from '@/lib/errors'
import { translateSupabaseError } from '@/lib/supabase-error-handler'

const JOURNAL_ENTRY_SELECT = `${JOURNAL_HEADER_COLUMNS}, journal_lines(${JOURNAL_LINE_COLUMNS})`

export type JournalEntryForEdit = JournalEntryWithLines & { updated_at: string | null }

export async function readSavedJournalInputTimestamp(companyId: string, periodId: string, entryId: string) {
  try {
    assertActiveCompany(companyId)
    const { data, error } = await supabase.from('journal_entries')
      .select('created_at')
      .eq('company_id', companyId)
      .eq('period_id', periodId)
      .eq('id', entryId)
      .single()
    assertActiveCompany(companyId)
    if (error || !data) return { ok: false } as const
    return { ok: true, timestamp: data.created_at as string | null } as const
  } catch {
    return { ok: false } as const
  }
}

export async function readJournalEntryForEdit({ entryId, periodId, companyId }: {
  entryId: string
  periodId: string
  companyId: string
}): Promise<JournalEntryForEdit | null> {
  const { data, error } = await supabase.from('journal_entries')
    .select(`${JOURNAL_ENTRY_SELECT}, updated_at`)
    .eq('company_id', companyId)
    .eq('period_id', periodId)
    .eq('id', entryId)
    .maybeSingle()
  if (error) throw translateSupabaseError(error)
  if (!data) return null

  // 埋め込み明細に取得上限がかかっても、欠けた配列を使って全明細を置き換えない。
  const entry = data as unknown as JournalEntryForEdit
  const { count, error: countError } = await supabase.from('journal_lines')
    .select('id', { count: 'exact', head: true })
    .eq('company_id', companyId)
    .eq('entry_id', entryId)
  if (countError) throw translateSupabaseError(countError)
  if (count !== entry.journal_lines.length) {
    throw new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '仕訳の全明細を取得できませんでした。画面を再読み込みしてください。')
  }
  return entry
}

export async function readJournalEntries(periodId: string, params: SearchParams, companyId: string) {
  try {
    assertActiveCompany(companyId)
    const result = await queryJournalEntries(companyId, periodId, params)
    assertActiveCompany(companyId)
    return { ok: true, ...result } as const
  } catch (error) {
    return { ok: false, error } as const
  }
}
