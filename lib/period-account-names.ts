import type { Account } from './account-master'
import { DatabaseError, ERROR_CODES } from './errors'
import { supabase } from './supabase'
import { translateSupabaseError } from './supabase-error-handler'

export type PeriodAccount = Pick<Account, 'id' | 'company_id' | 'code' | 'name' | 'type' | 'parent_id'>
export type PeriodAccountNames = {
  companyId: string
  periodId: string
  source: 'LIVE' | 'CLOSE' | 'BASELINE'
  version: number | null
  capturedAt: string | null
  closedAt: string | null
  accounts: PeriodAccount[]
  accountMap: ReadonlyMap<string, PeriodAccount>
}

export const migrationAccountNames = '移行時点の名称'
export const accountNamesChanged = '科目の表示が変わりました。再取得してください。'
const accountTypes = new Set<string>(['ASSET', 'LIABILITY', 'EQUITY', 'REVENUE', 'EXPENSE'])

function incompleteAccountNames() {
  const { code, message } = ERROR_CODES.PERIOD_ACCOUNT_NAMES_INCOMPLETE
  return new DatabaseError(code, message)
}

export function requireDisplayAccount<T>(accounts: ReadonlyMap<string, T>, id: string): T {
  const account = accounts.get(id)
  if (!account) throw incompleteAccountNames()
  return account
}

export async function readPeriodAccountNames(companyId: string, periodId: string): Promise<PeriodAccountNames> {
  const { data, error } = await supabase.rpc('get_period_account_names', {
    p_company_id: companyId, p_period_id: periodId,
  })
  if (error) throw translateSupabaseError(error)
  if (data?.company_id !== companyId || data?.period_id !== periodId || !Array.isArray(data.accounts)
    || data.account_count !== data.accounts.length) throw incompleteAccountNames()

  const { source, version_no: version, captured_at: capturedAt, closed_at: closedAt } = data
  if ((source !== 'LIVE' && source !== 'CLOSE' && source !== 'BASELINE')
    || (version !== null && (!Number.isSafeInteger(version) || version < 1))
    || (source === 'LIVE' ? capturedAt !== null || closedAt !== null
      : version === null || typeof capturedAt !== 'string' || typeof closedAt !== 'string')) throw incompleteAccountNames()

  const accountMap = new Map<string, PeriodAccount>()
  for (const row of data.accounts) {
    if (!row || typeof row.id !== 'string' || !row.id || typeof row.name !== 'string' || typeof row.code !== 'string'
      || !accountTypes.has(row.type) || (row.parent_id !== null && typeof row.parent_id !== 'string')
      || accountMap.has(row.id)) throw incompleteAccountNames()
    const { id, name, code, type, parent_id } = row
    accountMap.set(id, { id, company_id: companyId, name, code, type, parent_id })
  }
  for (const account of accountMap.values()) {
    if (account.parent_id !== null && requireDisplayAccount(accountMap, account.parent_id).parent_id !== null) {
      throw incompleteAccountNames()
    }
  }
  return { companyId, periodId, source, version, capturedAt, closedAt, accounts: [...accountMap.values()], accountMap }
}

export async function assertPeriodAccountNamesCurrent(names: PeriodAccountNames) {
  const latest = await readPeriodAccountNames(names.companyId, names.periodId)
  if (latest.source !== names.source || latest.version !== names.version || latest.closedAt !== names.closedAt
    || latest.capturedAt !== names.capturedAt || (names.source === 'LIVE' && names.accounts.some(account => {
      const current = latest.accountMap.get(account.id)
      return !current || current.name !== account.name || current.code !== account.code
        || current.parent_id !== account.parent_id || current.type !== account.type
    })) || latest.accounts.length !== names.accounts.length) {
    throw new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, accountNamesChanged)
  }
}

export async function periodAccountNamesDigest(names: PeriodAccountNames): Promise<string> {
  const values = [...names.accounts].sort((a, b) => a.id.localeCompare(b.id))
    .map(({ id, name, code, parent_id, type }) => [id, name, code, parent_id, type])
  const data = [names.companyId, names.periodId, names.source, names.version, names.capturedAt, values]
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(JSON.stringify(data)))
  return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('')
}
