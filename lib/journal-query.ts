import { supabase } from '@/lib/supabase'
import { chunkItems, readAllCountedPages } from '@/lib/report-pagination'
import { DatabaseError, ERROR_CODES, NotFoundError, ValidationError } from '@/lib/errors'
import type { JournalEntryWithLines } from '@/components/journals/JournalForm'
import { assertJournalSearch, matchesJournalDescription, type SearchParams } from '@/lib/journal-search'
import { classifyJournalEntry, type EntryCycleResult } from '@/lib/entry-cycle'
import { readCompanyEntryCycles, readJournalEntryOrigins } from '@/lib/entry-cycle-rpc'
import type { JournalLateEntrySummary } from '@/lib/journal-late-entry'
import { assertPeriodAccountNamesCurrent, migrationAccountNames, periodAccountNamesDigest, readPeriodAccountNames, requireDisplayAccount } from '@/lib/period-account-names'

export const JOURNAL_HEADER_COLUMNS = 'id, date, created_at, description, reference_number, supplement, is_opening_balance'
const JOURNAL_DISPLAY_LINE_COLUMNS = 'id, line_number, side, account_id, amount, tax_code, description'
export const JOURNAL_LINE_COLUMNS = `${JOURNAL_DISPLAY_LINE_COLUMNS}, accounts(id, name, parent_id)`

type Header = Omit<JournalEntryWithLines, 'journal_lines'>
type Line = JournalEntryWithLines['journal_lines'][number]
type EntryLine = Omit<Line, 'accounts'> & { entry_id: string }
export type JournalAccount = NonNullable<Line['accounts']>

export function journalAccountName(account: JournalAccount, accounts: ReadonlyMap<string, JournalAccount>): string {
  const parent = account.parent_id ? accounts.get(account.parent_id) : undefined
  return parent ? `${parent.name}/${account.name}` : account.name
}

export async function queryJournalEntries(companyId: string, periodId: string, params: SearchParams) {
  assertJournalSearch(params)
  const { dateFrom, dateTo, keyword, accountId, amountMin, amountMax, referenceNumber } = params
  const min = amountMin ? Number(amountMin) : -Infinity
  const max = amountMax ? Number(amountMax) : Infinity
  if ((amountMin && !Number.isFinite(min)) || (amountMax && !Number.isFinite(max))) {
    throw new ValidationError('INVALID_AMOUNT_RANGE', '金額の範囲を数値で指定してください。')
  }

  const display = await readPeriodAccountNames(companyId, periodId)
  const { accounts, accountMap } = display
  const allHeaders = await readAllCountedPages<Header>((from, to) => {
      let query = supabase.from('journal_entries').select(JOURNAL_HEADER_COLUMNS, { count: 'exact' })
        .eq('company_id', companyId).eq('period_id', periodId)
      if (dateFrom) query = query.gte('date', dateFrom)
      if (dateTo) query = query.lte('date', dateTo)
      if (keyword) query = query.ilike('description', `%${keyword}%`)
      if (referenceNumber === 'none') query = query.is('reference_number', null)
      return query.order('date', { ascending: true })
        .order('reference_number', { ascending: true, nullsFirst: false })
        .order('created_at', { ascending: true }).order('id', { ascending: true })
        .range(from, to)
  })

  // 空白だけの摘要はPostgRESTで判定できないため、明細を取りに行く前にヘッダーで絞る。
  const headers = allHeaders.filter(header => matchesJournalDescription(params, header.description))
  const selectedAccount = accountMap.get(accountId)
  if (accountId && !selectedAccount) {
    throw new NotFoundError(ERROR_CODES.ACCOUNT_NOT_FOUND.code, ERROR_CODES.ACCOUNT_NOT_FOUND.message)
  }
  const targetAccountIds = new Set<string>()
  if (selectedAccount) {
    targetAccountIds.add(selectedAccount.id)
    if (selectedAccount.parent_id === null) {
      for (const account of accounts) {
        if (account.parent_id === selectedAccount.id) targetAccountIds.add(account.id)
      }
    }
  }

  const entries: JournalEntryWithLines[] = []
  const filterLines = Boolean(accountId || amountMin || amountMax)
  const settings = params.lateEntry === 'only' ? await readCompanyEntryCycles(companyId) : null
  const lateEntrySummary: JournalLateEntrySummary | undefined = settings
    ? { late: 0, missingOrigin: 0, missingInputTimestamp: 0, outOfScope: 0, unconfigured: settings.length === 0 }
    : undefined
  const origins = settings?.length ? await readJournalEntryOrigins(companyId, periodId, headers.map(header => header.id)) : null
  const candidates: { header: Header; result?: EntryCycleResult }[] = []
  for (const header of headers) {
    const result = settings ? classifyJournalEntry(origins?.get(header.id) ?? null, settings) : undefined
    if (result?.status === 'on-time') continue
    if (result && result.status !== 'late' && !filterLines && lateEntrySummary) {
      countLateEntryResult(lateEntrySummary, result)
      continue
    }
    candidates.push({ header, result })
  }

  for (const chunk of chunkItems(candidates, 100)) {
    const ids = chunk.map(({ header }) => header.id)
    const lines = await readAllCountedPages<EntryLine>((from, to) => supabase
      .from('journal_lines').select(`entry_id, ${JOURNAL_DISPLAY_LINE_COLUMNS}`, { count: 'exact' })
      .eq('company_id', companyId).in('entry_id', ids)
      .order('entry_id', { ascending: true }).order('line_number', { ascending: true }).order('id', { ascending: true })
      .range(from, to).overrideTypes<EntryLine[], { merge: false }>())

    const linesByEntry = new Map(ids.map(id => [id, [] as Line[]]))
    for (const { entry_id, ...line } of lines) {
      const entryLines = linesByEntry.get(entry_id)
      if (!entryLines) throw incompleteJournal()
      entryLines.push({ ...line, accounts: requireDisplayAccount(accountMap, line.account_id) })
    }
    for (const { header, result } of chunk) {
      const journalLines = linesByEntry.get(header.id) ?? []
      if (!journalLines.some(line => line.side === 'DEBIT') || !journalLines.some(line => line.side === 'CREDIT')) {
        throw incompleteJournal()
      }
      if (filterLines) {
        const matches = journalLines.some(line => (!accountId || targetAccountIds.has(line.account_id))
          && Number(line.amount) >= min && Number(line.amount) <= max)
        if (!matches) continue
      }
      if (result && lateEntrySummary) {
        countLateEntryResult(lateEntrySummary, result)
        if (result.status !== 'late') continue
        const { transactionDate, createdAt, deadline } = result
        entries.push({ ...header, journal_lines: journalLines, deadlineEvidence: { transactionDate, createdAt, deadline } })
      } else {
        entries.push({ ...header, journal_lines: journalLines })
      }
    }
  }
  await assertPeriodAccountNamesCurrent(display)
  return {
    entries, accounts, accountName: selectedAccount ? journalAccountName(selectedAccount, accountMap) : '', lateEntrySummary,
    accountNamesNotice: display.source === 'BASELINE' ? migrationAccountNames : undefined,
    accountNamesDigest: await periodAccountNamesDigest(display),
  }
}

function countLateEntryResult(summary: JournalLateEntrySummary, result: EntryCycleResult) {
  if (result.status === 'late') summary.late++
  if (result.status === 'out-of-scope') summary.outOfScope++
  if (result.status === 'undetermined') {
    if (result.reason === 'missing-origin') summary.missingOrigin++
    else summary.missingInputTimestamp++
  }
}

function incompleteJournal() {
  return new DatabaseError(ERROR_CODES.DB_QUERY_FAILED.code, '借方・貸方を含む仕訳の全明細を取得できませんでした。再取得してください。')
}
