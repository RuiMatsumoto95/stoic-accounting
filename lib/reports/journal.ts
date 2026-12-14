import { getReportPeriod } from './scope'
import { getCompanyIdByPeriod } from '@/lib/company-scope'
import { journalAccountName, queryJournalEntries } from '@/lib/journal-query'
import { expandEntry } from '@/lib/journal-paging'
import { getAllTaxCodes, type TaxCode } from '@/lib/tax-codes'
import type { JournalDeadlineEvidence, JournalLateEntrySummary } from '@/lib/journal-late-entry'

export function resolveTaxCodeLabel(
  taxCodes: readonly Pick<TaxCode, 'id' | 'short_name' | 'name'>[],
  id: string | null
): string | null {
  if (id === null) return null
  const found = taxCodes.find(code => code.id === id)
  return found?.short_name ?? found?.name ?? id
}

export type JournalDisplayRow = {
  isFirstRow: boolean
  isLastRowOfEntry: boolean
  entryId: string
  date: string
  createdAt?: string | null
  deadlineEvidence?: JournalDeadlineEvidence
  referenceNumber: string | null
  description: string
  isOpeningBalance: boolean
  debitAccountDisplay: string
  debitAmount: number | null
  debitTaxCode: string | null
  creditAccountDisplay: string
  creditAmount: number | null
  creditTaxCode: string | null
}

export interface JournalReport {
  periodName: string
  filters: {
    dateFrom: string
    dateTo: string
    keyword: string
    descriptionMode: string
    referenceNumber: string
    accountName: string
  }
  rows: JournalDisplayRow[]
  lateEntrySummary?: JournalLateEntrySummary
  accountNamesNotice?: string
  accountNamesDigest?: string
}

export async function getJournalReport({
  periodId,
  periodName,
  dateFrom = '',
  dateTo = '',
  keyword = '',
  accountId = '',
  amountMin = '',
  amountMax = '',
  descriptionMode = '',
  referenceNumber = '',
  lateEntry = '',
}: {
  periodId: string
  periodName: string
  dateFrom?: string
  dateTo?: string
  keyword?: string
  accountId?: string
  amountMin?: string
  amountMax?: string
  descriptionMode?: string
  referenceNumber?: string
  lateEntry?: string
}): Promise<JournalReport> {
  const companyId = await getCompanyIdByPeriod(periodId)
  periodName = (await getReportPeriod(periodId)).name
  const [taxCodes, { entries, accounts, accountName, lateEntrySummary, accountNamesNotice, accountNamesDigest }] = await Promise.all([
    getAllTaxCodes(),
    queryJournalEntries(companyId, periodId, { dateFrom, dateTo, keyword, accountId, amountMin, amountMax, descriptionMode, referenceNumber, lateEntry }),
  ])
  const accountMap = new Map(accounts.map(account => [account.id, account]))

  const rows: JournalDisplayRow[] = entries.flatMap(entry => expandEntry(entry)
    .map(({ isFirstRow, debitLine, creditLine }, index, entryRows) => ({
      isFirstRow,
      isLastRowOfEntry: index === entryRows.length - 1,
      entryId: entry.id,
      date: entry.date,
      createdAt: entry.created_at,
      deadlineEvidence: entry.deadlineEvidence,
      referenceNumber: entry.reference_number === null ? null : String(entry.reference_number),
      description: entry.description,
      isOpeningBalance: entry.is_opening_balance,
      debitAccountDisplay: debitLine?.accounts ? journalAccountName(debitLine.accounts, accountMap) : '',
      debitAmount: debitLine ? Number(debitLine.amount) : null,
      debitTaxCode: resolveTaxCodeLabel(taxCodes, debitLine?.tax_code ?? null),
      creditAccountDisplay: creditLine?.accounts ? journalAccountName(creditLine.accounts, accountMap) : '',
      creditAmount: creditLine ? Number(creditLine.amount) : null,
      creditTaxCode: resolveTaxCodeLabel(taxCodes, creditLine?.tax_code ?? null),
    })))

  return { periodName, filters: { dateFrom, dateTo, keyword, descriptionMode, referenceNumber, accountName }, rows, lateEntrySummary, accountNamesNotice, accountNamesDigest }
}
