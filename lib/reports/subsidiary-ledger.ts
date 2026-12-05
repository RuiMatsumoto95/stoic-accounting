import { getLedgerReport, type LedgerReportOptions } from './ledger'

export type { LedgerReport as SubsidiaryLedgerReport, LedgerRow as SubsidiaryLedgerRow } from './ledger'

export function getSubsidiaryLedgerReport(options: LedgerReportOptions) {
  return getLedgerReport(options, 'subsidiary')
}
