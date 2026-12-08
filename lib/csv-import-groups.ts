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

export function getStagingEntryIssue({ groupId, rows }: StagingEntry) {
  if (groupId !== null
    && (rows.length < 2 || rows.some(row => row.group_line_count !== rows.length))
  ) return 'missing-lines'

  for (const row of rows) {
    const hasDebit = (row.raw_debit_amount ?? 0) > 0
    const hasCredit = (row.raw_credit_amount ?? 0) > 0
    const hasRequiredAccounts = groupId === null
      ? Boolean(row.predicted_account_id && row.counter_account_id)
      : hasDebit !== hasCredit && Boolean(hasDebit ? row.predicted_account_id : row.counter_account_id)
    if (!hasRequiredAccounts) return 'missing-accounts'
  }
  return null
}

export function getStagingRegistrationIssue(entries: readonly StagingEntry[]) {
  if (entries.length === 0) return 'empty'

  let missingAccounts = false
  for (const entry of entries) {
    const issue = getStagingEntryIssue(entry)
    if (issue === 'missing-lines') return issue
    if (issue === 'missing-accounts') missingAccounts = true
  }
  return missingAccounts ? 'missing-accounts' : null
}

const STAGING_PAGE_SIZE = 50

export function getStagingPage(entries: readonly StagingEntry[], requestedPage: number, needsReviewOnly: boolean) {
  const visible = needsReviewOnly
    ? entries.filter(entry => getStagingEntryIssue(entry) !== null || entry.rows.some(row => row.parse_warnings?.length))
    : entries
  const total = visible.length
  const pageCount = Math.max(1, Math.ceil(total / STAGING_PAGE_SIZE))
  const page = Math.min(Math.max(0, requestedPage), pageCount - 1)
  const start = page * STAGING_PAGE_SIZE
  const end = Math.min(start + STAGING_PAGE_SIZE, total)
  return { entries: visible.slice(start, end), total, page, pageCount, start, end }
}

// Shiftを押しながらの選択は、直前に操作した行から今回の行までを同じ状態にそろえる。
export function selectStagingRange(selected: ReadonlySet<string>, ids: readonly string[],
  index: number, checked: boolean, anchor: number | null): Set<string> {
  const next = new Set(selected)
  const from = anchor === null || anchor < 0 || anchor >= ids.length ? index : anchor
  for (let i = Math.min(from, index); i <= Math.max(from, index); i++) {
    if (checked) next.add(ids[i])
    else next.delete(ids[i])
  }
  return next
}
