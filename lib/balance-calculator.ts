import { normalizeOpeningBalance } from './account-balance'
import { getCompanyIdByPeriod } from './company-scope'
import { supabase } from './supabase'
import { translateSupabaseError } from './supabase-error-handler'
import { FiscalPeriod } from './fiscal-period'
import { readAllCountedPages, readAllPages, readAllPagesByIds } from './report-pagination'
import type { Account } from './account-master'

export type AccountType = 'ASSET' | 'LIABILITY' | 'EQUITY' | 'REVENUE' | 'EXPENSE'


// 指定した期の前期を返す。第1期の場合は null
export async function getPreviousPeriod(periodId: string): Promise<FiscalPeriod | null> {
  const { data: current } = await supabase
    .from('fiscal_periods')
    .select('start_date, company_id')
    .eq('id', periodId)
    .single()

  if (!current) return null

  const { data } = await supabase
    .from('fiscal_periods')
    .select('*')
    .eq('company_id', current.company_id)
    .lt('end_date', (current as { start_date: string }).start_date)
    .order('end_date', { ascending: false })
    .limit(1)

  return data && data.length > 0 ? (data[0] as FiscalPeriod) : null
}

// 指定した期・指定した科目の期末残高を返す（DEBIT合計 - CREDIT合計）
export async function getClosingBalance(
  periodId: string,
  accountId: string
): Promise<number> {
  const entries = await readAllPages<{ id: string }>((from, to) => supabase
    .from('journal_entries')
    .select('id')
    .eq('period_id', periodId)
    .order('id')
    .range(from, to))

  if (entries.length === 0) return 0

  const lines = await readAllPagesByIds<{ side: string; amount: number }>(
    entries.map(e => e.id), (ids, from, to) => supabase
      .from('journal_lines')
      .select('side, amount')
      .eq('account_id', accountId)
      .in('entry_id', ids)
      .order('id')
      .range(from, to))

  let debit = 0
  let credit = 0
  for (const line of lines) {
    if (line.side === 'DEBIT') debit += Number(line.amount)
    else credit += Number(line.amount)
  }
  return debit - credit
}

// DBが損益・事業主貸借を繰越先へ畳み込んだ期首残高（手動設定があればその値）を返す。
// ASSET/EXPENSE は借方残が正、LIABILITY/EQUITY/REVENUE は貸方残が正
// 残高0の科目はMapに含まれない（呼び出し元で0として扱う）
export async function getOpeningBalancesByType(
  periodId: string,
  accountTypes: AccountType[],
  scope?: { companyId: string; accounts: readonly Pick<Account, 'id' | 'type' | 'company_id'>[] },
): Promise<Map<string, number>> {
  const companyId = await getCompanyIdByPeriod(periodId)
  if (scope && scope.companyId !== companyId) {
    throw new Error('会計期と科目一覧の会社が一致しません。')
  }
  const rows = await readAllCountedPages<{ id: string; balance: number }>(async (from, to) => {
    const { data, error, count } = await supabase.rpc('get_opening_balances_for_period',
      { target_period_id: periodId }, { count: 'exact' }).order('account_id').range(from, to)
    if (error) throw translateSupabaseError(error)
    const balances = data as { account_id: string; balance: number | string }[] | null
    return { data: balances?.map(row => ({ id: row.account_id, balance: Number(row.balance) })) ?? null, count, error }
  })

  const result = new Map<string, number>()
  if (!rows.length) return result
  const accounts = scope?.accounts ?? await readAllCountedPages<Pick<Account, 'id' | 'type' | 'company_id'>>(async (from, to) => {
    const page = await supabase.from('accounts').select('id, type, company_id', { count: 'exact' })
      .eq('company_id', companyId).order('id').range(from, to)
    if (page.error) throw translateSupabaseError(page.error)
    return page
  })
  const accountTypeMap = new Map(accounts.filter(account => account.company_id === companyId).map(account => [account.id, account.type]))
  for (const row of rows) {
    const type = accountTypeMap.get(row.id)
    if (!type) throw new Error('期首残高に対応する科目を取得できませんでした。')
    if (!accountTypes.includes(type)) continue

    // RPCはDEBIT超過が正の生残高。正常残高方向が正になるよう符号を調整する
    const balance = normalizeOpeningBalance(row.balance, type)
    if (balance !== 0) result.set(row.id, balance)
  }

  return result
}
