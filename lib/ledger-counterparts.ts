import { readAllPagesByIds } from './report-pagination'
import { supabase } from './supabase'

type CounterLine = { entry_id: string; side: 'DEBIT' | 'CREDIT'; account_id: string; tax_code: string | null }
export type LedgerCounterparts = ReadonlyMap<string, CounterLine | null>

export function ledgerCounterpartKey(row: Pick<CounterLine, 'entry_id' | 'side'>) {
  return row.entry_id + ':' + row.side
}

export async function readLedgerCounterparts(companyId: string, entryIds: string[]): Promise<LedgerCounterparts> {
  const lines = await readAllPagesByIds<CounterLine>([...new Set(entryIds)], (ids, from, to) => supabase
    .from('journal_lines').select('entry_id, side, account_id, tax_code').eq('company_id', companyId)
    .in('entry_id', ids).order('entry_id').order('line_number').order('id').range(from, to))
  const counterparts = new Map<string, CounterLine | null>()
  for (const line of lines) {
    const key = ledgerCounterpartKey({ entry_id: line.entry_id, side: line.side === 'DEBIT' ? 'CREDIT' : 'DEBIT' })
    counterparts.set(key, counterparts.has(key) ? null : line)
  }
  return counterparts
}
