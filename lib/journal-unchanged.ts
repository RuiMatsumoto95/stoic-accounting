import type { JournalEntryWithLines } from '@/components/journals/JournalForm'

// 変更のない行内編集を保存しないための判定。履歴は保存のたびに1版を残すため、
// 開いて離れただけの操作で同一内容の版を作らない。
// 迷う場合は「変更あり」を返す。誤って「変更なし」と判定すると、入力が失われるため。
export function isJournalEntryUnchanged(
  original: JournalEntryWithLines,
  updated: JournalEntryWithLines,
  referenceNumber: number | null,
): boolean {
  if (original.id !== updated.id) return false
  if (updated.date !== original.date || updated.description !== original.description) return false
  if ((updated.supplement ?? '') !== (original.supplement ?? '')) return false
  if ((referenceNumber ?? original.reference_number) !== original.reference_number) return false

  const byLine = (a: { line_number: number }, b: { line_number: number }) => a.line_number - b.line_number
  const before = [...original.journal_lines].sort(byLine)
  const after = [...updated.journal_lines].sort(byLine)
  if (before.length !== after.length) return false
  return before.every((line, i) => {
    const next = after[i]
    return line.side === next.side && line.account_id === next.account_id
      && Number(line.amount) === Number(next.amount)
      && (line.tax_code || null) === (next.tax_code || null)
  })
}
