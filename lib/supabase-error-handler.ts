import type { PostgrestError } from '@supabase/supabase-js'
import {
  AccountingError,
  AppError,
  ConflictError,
  DatabaseError,
  NotFoundError,
  ValidationError,
  ERROR_CODES,
} from './errors'

// 仕訳保存 RPC / Trigger は RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='<コード>', DETAIL='<補足>' で返す。
// kind: 例外クラスの種類。showDetail: DETAIL が利用者向けの日本語（「2行目: …」など）なので画面に出してよい
const DOMAIN_ERRORS: Record<
  string,
  { def: { code: string; message: string }; kind: 'accounting' | 'validation' | 'notfound' | 'conflict' | 'db'; showDetail: boolean }
> = {
  PERIOD_CLOSED: { def: ERROR_CODES.PERIOD_CLOSED, kind: 'accounting', showDetail: true },
  PERIOD_CLOSE_PREVIOUS_OPEN: { def: ERROR_CODES.PERIOD_CLOSE_PREVIOUS_OPEN, kind: 'accounting', showDetail: true },
  PERIOD_REOPEN_NEXT_CLOSED: { def: ERROR_CODES.PERIOD_REOPEN_NEXT_CLOSED, kind: 'accounting', showDetail: true },
  PERIOD_CLOSE_CHECK_FAILED: { def: ERROR_CODES.PERIOD_CLOSE_CHECK_FAILED, kind: 'accounting', showDetail: true },
  ACCOUNT_IN_CLOSED_PERIOD: { def: ERROR_CODES.ACCOUNT_IN_CLOSED_PERIOD, kind: 'accounting', showDetail: true },
  CARRY_FORWARD_LOCKED: { def: ERROR_CODES.CARRY_FORWARD_LOCKED, kind: 'accounting', showDetail: true },
  PERIOD_CLOSED_FIELDS: { def: ERROR_CODES.PERIOD_CLOSED_FIELDS, kind: 'accounting', showDetail: true },
  PERIOD_OVERLAPS_CLOSED: { def: ERROR_CODES.PERIOD_OVERLAPS_CLOSED, kind: 'accounting', showDetail: true },
  PERIOD_ALREADY_CLOSED: { def: ERROR_CODES.PERIOD_ALREADY_CLOSED, kind: 'accounting', showDetail: true },
  PERIOD_NOT_CLOSED: { def: ERROR_CODES.PERIOD_NOT_CLOSED, kind: 'accounting', showDetail: true },
  OPENING_BALANCE_UNBALANCED: { def: ERROR_CODES.OPENING_BALANCE_UNBALANCED, kind: 'validation', showDetail: true },
  OPENING_BALANCE_INVALID_LINES: { def: ERROR_CODES.OPENING_BALANCE_INVALID_LINES, kind: 'validation', showDetail: true },
  OPENING_BALANCE_INVALID_ACCOUNT: { def: ERROR_CODES.OPENING_BALANCE_INVALID_ACCOUNT, kind: 'validation', showDetail: true },
  OPENING_BASE_UNDETERMINED: { def: ERROR_CODES.OPENING_BASE_UNDETERMINED, kind: 'accounting', showDetail: true },
  CARRY_FORWARD_NOT_SET: { def: ERROR_CODES.CARRY_FORWARD_NOT_SET, kind: 'validation', showDetail: true },
  REFERENCE_NOT_FOUND_OR_OTHER_COMPANY: { def: ERROR_CODES.REFERENCE_NOT_FOUND_OR_OTHER_COMPANY, kind: 'validation', showDetail: true },
  COMPANY_MISMATCH: { def: ERROR_CODES.COMPANY_MISMATCH, kind: 'validation', showDetail: true },
  INVALID_COMPANY: { def: ERROR_CODES.INVALID_COMPANY, kind: 'validation', showDetail: true },
  COMPANY_KIND_IMMUTABLE: { def: ERROR_CODES.COMPANY_KIND_IMMUTABLE, kind: 'validation', showDetail: true },
  COMPANY_ID_IMMUTABLE: { def: ERROR_CODES.COMPANY_ID_IMMUTABLE, kind: 'validation', showDetail: true },
  INVALID_ACCOUNT_HIERARCHY: { def: ERROR_CODES.INVALID_ACCOUNT_HIERARCHY, kind: 'validation', showDetail: true },
  INVALID_CARRY_FORWARD_ACCOUNT: { def: ERROR_CODES.INVALID_CARRY_FORWARD_ACCOUNT, kind: 'validation', showDetail: true },
  DUPLICATE_REFERENCE_NUMBER: { def: ERROR_CODES.DUPLICATE_REFERENCE_NUMBER, kind: 'validation', showDetail: true },
  INVALID_REFERENCE_NUMBER: { def: ERROR_CODES.INVALID_REFERENCE_NUMBER, kind: 'validation', showDetail: true },
  ENTRY_PERIOD_CHANGED: { def: ERROR_CODES.ENTRY_PERIOD_CHANGED, kind: 'validation', showDetail: true },
  ENTRY_MODIFIED: { def: ERROR_CODES.ENTRY_MODIFIED, kind: 'conflict', showDetail: false },
  DEBIT_CREDIT_MISMATCH:          { def: ERROR_CODES.DEBIT_CREDIT_MISMATCH,          kind: 'accounting', showDetail: true },
  OUT_OF_PERIOD:                  { def: ERROR_CODES.OUT_OF_PERIOD,                  kind: 'accounting', showDetail: true },
  OPENING_BALANCE_EDIT_FORBIDDEN: { def: ERROR_CODES.OPENING_BALANCE_EDIT_FORBIDDEN, kind: 'accounting', showDetail: false },
  PERIOD_HAS_OUTSIDE_ENTRIES:     { def: ERROR_CODES.PERIOD_HAS_OUTSIDE_ENTRIES,     kind: 'accounting', showDetail: true },
  INVALID_JOURNAL_LINES:          { def: ERROR_CODES.INVALID_JOURNAL_LINES,          kind: 'validation', showDetail: true },
  INVALID_JOURNAL_BULK_UPDATE: { def: ERROR_CODES.INVALID_JOURNAL_BULK_UPDATE, kind: 'validation', showDetail: false },
  JOURNAL_CREATED_AT_IMMUTABLE: { def: ERROR_CODES.JOURNAL_CREATED_AT_IMMUTABLE, kind: 'validation', showDetail: false },
  JOURNAL_HISTORY_FILTER_REQUIRED: { def: ERROR_CODES.JOURNAL_HISTORY_FILTER_REQUIRED, kind: 'validation', showDetail: false },
  INVALID_JOURNAL_HISTORY_PAGE: { def: ERROR_CODES.INVALID_JOURNAL_HISTORY_PAGE, kind: 'validation', showDetail: false },
  INVALID_JOURNAL_HISTORY_DATES: { def: ERROR_CODES.INVALID_JOURNAL_HISTORY_DATES, kind: 'validation', showDetail: false },
  INVALID_JOURNAL_HISTORY_ID: { def: ERROR_CODES.INVALID_JOURNAL_HISTORY_ID, kind: 'validation', showDetail: false },
  INVALID_ENTRY_CYCLE_EFFECTIVE_FROM: { def: ERROR_CODES.INVALID_ENTRY_CYCLE_EFFECTIVE_FROM, kind: 'validation', showDetail: false },
  ENTRY_CYCLE_EFFECTIVE_FROM_NOT_FUTURE: { def: ERROR_CODES.ENTRY_CYCLE_EFFECTIVE_FROM_NOT_FUTURE, kind: 'validation', showDetail: false },
  ENTRY_CYCLE_EFFECTIVE_FROM_NOT_LATEST: { def: ERROR_CODES.ENTRY_CYCLE_EFFECTIVE_FROM_NOT_LATEST, kind: 'validation', showDetail: false },
  INVALID_ENTRY_CYCLE_DEADLINE: { def: ERROR_CODES.INVALID_ENTRY_CYCLE_DEADLINE, kind: 'validation', showDetail: false },
  ENTRY_CYCLE_ISOLATION_REQUIRED: { def: ERROR_CODES.ENTRY_CYCLE_ISOLATION_REQUIRED, kind: 'validation', showDetail: false },
  INVALID_ENTRY_CYCLE_ENTRY_IDS: { def: ERROR_CODES.INVALID_ENTRY_CYCLE_ENTRY_IDS, kind: 'validation', showDetail: false },
  ENTRY_CYCLE_SCOPE_MISMATCH: { def: ERROR_CODES.ENTRY_CYCLE_SCOPE_MISMATCH, kind: 'validation', showDetail: false },
  INVALID_STAGING_ROWS:           { def: ERROR_CODES.INVALID_STAGING_ROWS,           kind: 'validation', showDetail: true },
  INVALID_CSV_IMPORT_BATCH: { def: ERROR_CODES.INVALID_CSV_IMPORT_BATCH, kind: 'validation', showDetail: false },
  CSV_IMPORT_UPLOAD_NOT_FOUND: { def: ERROR_CODES.CSV_IMPORT_UPLOAD_NOT_FOUND, kind: 'notfound', showDetail: false },
  CSV_IMPORT_UPLOAD_CHUNK_CONFLICT: { def: ERROR_CODES.CSV_IMPORT_UPLOAD_CHUNK_CONFLICT, kind: 'conflict', showDetail: false },
  CSV_IMPORT_UPLOAD_INCOMPLETE: { def: ERROR_CODES.CSV_IMPORT_UPLOAD_INCOMPLETE, kind: 'validation', showDetail: false },
  CSV_IMPORT_CONFIRM_DUPLICATE: { def: ERROR_CODES.CSV_IMPORT_CONFIRM_DUPLICATE, kind: 'conflict', showDetail: false },
  CSV_IMPORT_ISOLATION_REQUIRED: { def: ERROR_CODES.CSV_IMPORT_ISOLATION_REQUIRED, kind: 'validation', showDetail: false },
  CSV_IMPORT_IN_PROGRESS: { def: ERROR_CODES.CSV_IMPORT_IN_PROGRESS, kind: 'conflict', showDetail: false },
  CSV_IMPORT_OPERATION_BUSY: { def: ERROR_CODES.CSV_IMPORT_OPERATION_BUSY, kind: 'conflict', showDetail: false },
  CSV_IMPORT_STAGING_CHANGED: { def: ERROR_CODES.CSV_IMPORT_STAGING_CHANGED, kind: 'conflict', showDetail: false },
  CSV_IMPORT_REQUEST_CONFLICT: { def: ERROR_CODES.CSV_IMPORT_REQUEST_CONFLICT, kind: 'conflict', showDetail: false },
  CSV_IMPORT_WORKER_TIMEOUT: { def: ERROR_CODES.CSV_IMPORT_WORKER_TIMEOUT, kind: 'validation', showDetail: false },
  CSV_IMPORT_WORKER_QUERY_CANCELLED: { def: ERROR_CODES.CSV_IMPORT_WORKER_QUERY_CANCELLED, kind: 'validation', showDetail: false },
  CSV_IMPORT_WORKER_ABORTED: { def: ERROR_CODES.CSV_IMPORT_WORKER_ABORTED, kind: 'validation', showDetail: false },
  CSV_IMPORT_BACKGROUND_DISABLED: { def: ERROR_CODES.CSV_IMPORT_BACKGROUND_DISABLED, kind: 'validation', showDetail: false },
  CSV_IMPORT_STAGING_FAILED: { def: ERROR_CODES.CSV_IMPORT_STAGING_FAILED, kind: 'validation', showDetail: false },
  CSV_IMPORT_BATCH_NOT_PENDING: { def: ERROR_CODES.CSV_IMPORT_BATCH_NOT_PENDING, kind: 'conflict', showDetail: false },
  CSV_IMPORT_BATCH_NOT_FOUND: { def: ERROR_CODES.CSV_IMPORT_BATCH_NOT_FOUND, kind: 'notfound', showDetail: false },
  CSV_IMPORT_PERIOD_MISMATCH: { def: ERROR_CODES.CSV_IMPORT_PERIOD_MISMATCH, kind: 'validation', showDetail: false },
  CSV_IMPORT_REGISTRATION_FAILED: { def: ERROR_CODES.CSV_IMPORT_REGISTRATION_FAILED, kind: 'validation', showDetail: true },
  CSV_IMPORT_RESULTS_INCOMPLETE: { def: ERROR_CODES.CSV_IMPORT_RESULTS_INCOMPLETE, kind: 'validation', showDetail: false },
  INVALID_DATE:                   { def: ERROR_CODES.INVALID_DATE,                   kind: 'validation', showDetail: true },
  ENTRY_NOT_FOUND:                { def: ERROR_CODES.ENTRY_NOT_FOUND,                kind: 'notfound',   showDetail: false },
  PERIOD_NOT_FOUND:               { def: ERROR_CODES.PERIOD_NOT_FOUND,               kind: 'notfound',   showDetail: false },
  PERIOD_ACCOUNT_NAMES_INCOMPLETE: { def: ERROR_CODES.PERIOD_ACCOUNT_NAMES_INCOMPLETE, kind: 'db', showDetail: false },
  PERIOD_ACCOUNT_NAMES_ISOLATION_REQUIRED: { def: ERROR_CODES.PERIOD_ACCOUNT_NAMES_ISOLATION_REQUIRED, kind: 'validation', showDetail: false },
}

export function translateSupabaseError(error: Pick<PostgrestError, 'code' | 'message' | 'details'>): AppError {
  const details = error.message

  // PostgREST の制約違反は message に制約名、details に Key / Failing row が入る。
  // ラップされたエラーで details に制約名が入る場合も同じように判定する。
  const constraintText = `${error.message} ${error.details ?? ''}`
  const referenceConstraint = error.code === '23505' && constraintText.includes('uq_journal_entries_period_reference_number')
    ? ERROR_CODES.DUPLICATE_REFERENCE_NUMBER
    : error.code === '23514' && constraintText.includes('journal_entries_reference_number_range')
      ? ERROR_CODES.INVALID_REFERENCE_NUMBER
      : null
  if (referenceConstraint) {
    return new ValidationError(referenceConstraint.code, referenceConstraint.message, constraintText)
  }

  if (error.code === 'P0001') {
    const domain = DOMAIN_ERRORS[error.message]
    if (domain) {
      // CSV 本登録などでは DETAIL に行番号つきの理由が入る。画面に出す文言は「基本メッセージ（補足）」の形にする
      const hint = domain.showDetail && error.details ? error.details : undefined
      const message = hint ? `${domain.def.message}（${hint}）` : domain.def.message
      const raw = error.details ? `${error.message}: ${error.details}` : error.message
      if (domain.kind === 'accounting') return new AccountingError(domain.def.code, message, raw)
      if (domain.kind === 'notfound') return new NotFoundError(domain.def.code, message, raw)
      if (domain.kind === 'conflict') return new ConflictError(domain.def.code, message, raw)
      if (domain.kind === 'db') return new DatabaseError(domain.def.code, message, raw)
      return new ValidationError(domain.def.code, message, raw)
    }
  }

  switch (error.code) {
    case '23505':
      // accounts_company_code_key / 旧 accounts_code_key / 不明時は従来の既定。
      const duplicate = constraintText.includes('companies_name_key')
        ? ERROR_CODES.DUPLICATE_COMPANY_NAME : ERROR_CODES.DUPLICATE_ACCOUNT_CODE
      return new ConflictError(duplicate.code, duplicate.message, details)
    case '23503':
      if (constraintText.includes('csv_import_batches_period_fk')) {
        const { code, message } = ERROR_CODES.PERIOD_HAS_CSV_IMPORT_BATCHES
        return new ValidationError(code, message)
      }
      const openingConstraint = constraintText.includes('period_opening_balance_sets_period_fkey')
        ? ERROR_CODES.OPENING_BALANCE_MANUAL_SET_EXISTS
        : constraintText.includes('period_opening_balance_lines_account_fkey')
          ? ERROR_CODES.OPENING_BALANCE_ACCOUNT_IN_USE : null
      if (openingConstraint) return new ValidationError(openingConstraint.code, openingConstraint.message, details)
      // 23503 だけでは「存在しない」と「他社のもの」を区別できない。
      // 科目列（補助科目・親科目を含む）と不明な制約は従来どおり ACCOUNT_NOT_FOUND。
      const reference = ['journal_entries_period_id_fkey', 'journal_lines_entry_id_fkey', 'journal_template_lines_template_id_fkey']
        .some(name => constraintText.includes(name))
        ? ERROR_CODES.REFERENCE_NOT_FOUND_OR_OTHER_COMPANY : ERROR_CODES.ACCOUNT_NOT_FOUND
      return new ValidationError(reference.code, reference.message, details)
    case '42501':
      return new AppError('PERMISSION_DENIED', '操作する権限がありません', 403, details)
    default:
      return new DatabaseError(
        ERROR_CODES.DB_QUERY_FAILED.code,
        ERROR_CODES.DB_QUERY_FAILED.message,
        details,
      )
  }
}

export function wrapSupabase<T>(result: { data: T | null; error: PostgrestError | null }): T {
  if (result.error) {
    throw translateSupabaseError(result.error)
  }
  if (result.data === null) {
    throw new NotFoundError(
      ERROR_CODES.ACCOUNT_NOT_FOUND.code,
      ERROR_CODES.ACCOUNT_NOT_FOUND.message,
    )
  }
  return result.data
}
