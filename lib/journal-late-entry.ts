import type { EntryCycleResult } from './entry-cycle'
import { formatJournalTimestamp } from './journal-metadata'

export type JournalDeadlineEvidence = Omit<Extract<EntryCycleResult, { deadline: string }>, 'status'>

export type JournalLateEntrySummary = {
  late: number
  missingOrigin: number
  missingInputTimestamp: number
  outOfScope: number
  unconfigured: boolean
}

export function journalLateEntrySummaryLabels(summary: JournalLateEntrySummary): string[] {
  const labels = [
    `期限後 ${summary.late}件`,
    `判定不能（当初版なし）${summary.missingOrigin}件`,
    `判定不能（入力日時が不明）${summary.missingInputTimestamp}件`,
    `対象外 ${summary.outOfScope}件`,
  ]
  if (summary.unconfigured) labels.push('処理サイクル未設定')
  return labels
}

export function journalDeadlineLabels(evidence: JournalDeadlineEvidence): string[] {
  return [
    `当初の取引日 ${evidence.transactionDate}`,
    `当初の入力日時 ${formatJournalTimestamp(evidence.createdAt)}`,
    `処理期限 ${evidence.deadline}`,
  ]
}
