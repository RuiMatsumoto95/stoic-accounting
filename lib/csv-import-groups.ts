import type { StagingRow } from './csv-import'

export type StagingEntry =
  | { groupId: null; rows: [StagingRow] }
  | { groupId: string; rows: StagingRow[] }

export function countStagingEntries(rows: readonly Pick<StagingRow, 'entry_group_id'>[]): number {
  const groups = new Set<string>()
  let singleCount = 0
  for (const row of rows) {
    if (row.entry_group_id === null) singleCount++
    else groups.add(row.entry_group_id)
  }
  return singleCount + groups.size
}

// 入力は取得順。同じグループは最初に現れた位置に置き、元の配列は変更しない。
export function groupStagingRows(rows: readonly StagingRow[]): StagingEntry[] {
  const entries: StagingEntry[] = []
  const groups = new Map<string, StagingRow[]>()
  for (const row of rows) {
    const groupId = row.entry_group_id
    if (groupId === null) {
      entries.push({ groupId, rows: [row] })
      continue
    }
    const groupRows = groups.get(groupId)
    if (groupRows) {
      groupRows.push(row)
    } else {
      const newGroup = [row]
      groups.set(groupId, newGroup)
      entries.push({ groupId, rows: newGroup })
    }
  }
  for (const group of groups.values()) {
    group.sort((a, b) => (a.group_seq ?? 0) - (b.group_seq ?? 0))
  }
  return entries
}

export function getStagingRegistrationIssue(entries: readonly StagingEntry[]) {
  if (entries.length === 0) return 'empty'
  if (entries.some(entry => entry.groupId !== null
    && (entry.rows.length < 2 || entry.rows.some(row => row.group_line_count !== entry.rows.length))
  )) return 'missing-lines'

  for (const { groupId, rows } of entries) {
    for (const row of rows) {
      const hasDebit = (row.raw_debit_amount ?? 0) > 0
      const hasCredit = (row.raw_credit_amount ?? 0) > 0
      const hasRequiredAccounts = groupId === null
        ? Boolean(row.predicted_account_id && row.counter_account_id)
        : hasDebit !== hasCredit && Boolean(hasDebit ? row.predicted_account_id : row.counter_account_id)
      if (!hasRequiredAccounts) return 'missing-accounts'
    }
  }
  return null
}
