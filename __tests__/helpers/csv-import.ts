import type { CsvImportBatch } from '@/lib/csv-import-batches'

export const csvTarget = { companyId: 'fixture-company', periodId: 'period-id', batchId: '1e690000-0000-4000-8000-000000000021' }
export const csvStagingTarget = { ...csvTarget, hash: 'a'.repeat(64) }

export function csvBatch(overrides: Partial<CsvImportBatch> = {}): CsvImportBatch {
  return {
    id: csvTarget.batchId, company_id: csvTarget.companyId, period_id: csvTarget.periodId,
    loaded_at: '2026-12-05T00:00:00Z', committed_at: '2026-12-05T00:01:00Z',
    legacy: false, is_reimport: false, reimport_of_batch_id: null,
    source_row_count: 1, staging_row_count: 1, registered_entry_count: 1,
    success_row_count: 1, skipped_row_count: 0, rejected_row_count: 0, result_row_count: 1,
    before_debit: '100.00', before_credit: '100.00', after_debit: '100.00', after_credit: '100.00',
    debit_difference: '0.00', credit_difference: '0.00', ...overrides,
  }
}
