import type { JournalEntryWithLines } from '@/components/journals/JournalForm'

type JournalLine = JournalEntryWithLines['journal_lines'][number]

export type DisplayRow = {
  isFirstRow: boolean
  rowIndex: number
  entry: JournalEntryWithLines
  debitLine: JournalLine | null
  creditLine: JournalLine | null
}

// F5の前後で保つ位置。cell.top は一覧の先頭から見た、フォーカス中の仕訳の上端。
export type JournalViewport = {
  scrollTop: number
  cell: { top: number; colIndex: number } | null
}

export type ReloadViewportRequest = { seq: number; viewport: JournalViewport }

export function expandEntry(entry: JournalEntryWithLines): DisplayRow[] {
  const debitLines = entry.journal_lines
    .filter(l => l.side === 'DEBIT')
    .sort((a, b) => a.line_number - b.line_number)
  const creditLines = entry.journal_lines
    .filter(l => l.side === 'CREDIT')
    .sort((a, b) => a.line_number - b.line_number)
  const rowCount = Math.max(debitLines.length, creditLines.length, 1)

  return Array.from({ length: rowCount }, (_, i) => ({
    isFirstRow: i === 0,
    rowIndex: i,
    entry,
    debitLine: debitLines[i] ?? null,
    creditLine: creditLines[i] ?? null,
  }))
}

export function journalRowCount(entry: JournalEntryWithLines): number {
  const debits = entry.journal_lines.filter(line => line.side === 'DEBIT').length
  return Math.max(debits, entry.journal_lines.length - debits, 1)
}

/** i番目に「i番目より前の合計」を持つ累計。末尾は全体の合計。 */
export function cumulativeOffsets(sizes: readonly number[]): number[] {
  const offsets = [0]
  for (const size of sizes) offsets.push(offsets[offsets.length - 1] + size)
  return offsets
}

/** 一度も描画していない仕訳の高さの見積もり。描画後は実測値に置き換える。 */
export function estimateEntryHeight(rowCount: number, fontSize: number, wide: boolean): number {
  return (rowCount * 3.7 + (wide ? 0 : 3.7)) * fontSize + 1
}

/** 位置 top を含む仕訳のindex。範囲外は先頭・末尾に丸め、空なら -1。 */
export function entryIndexAt(offsets: readonly number[], top: number): number {
  const count = offsets.length - 1
  if (count === 0) return -1
  let low = 0
  let high = count - 1
  while (low < high) {
    const middle = Math.ceil((low + high) / 2)
    if (offsets[middle] <= top) low = middle
    else high = middle - 1
  }
  return low
}

/** 上端が top に最も近い仕訳のindex。同距離なら前を選ぶ。 */
export function nearestEntryIndex(offsets: readonly number[], top: number): number {
  const index = entryIndexAt(offsets, top)
  if (index === -1 || index + 2 >= offsets.length) return index
  return offsets[index + 1] - top < top - offsets[index] ? index + 1 : index
}

/** 少しでも見えている仕訳の範囲（両端を含む）。 */
export function visibleEntryRange(offsets: readonly number[], scrollTop: number, viewHeight: number): { start: number; end: number } {
  // 拡大率による1px未満の端数で、隣の仕訳を見えている扱いにしない。
  const start = entryIndexAt(offsets, scrollTop + 1)
  return { start, end: Math.max(start, entryIndexAt(offsets, scrollTop + viewHeight - 1)) }
}

/** 仕訳全体が見える最小限のスクロール位置。表示域より高い仕訳は上端を合わせる。 */
export function scrollTopToReveal(offsets: readonly number[], index: number, scrollTop: number, viewHeight: number): number {
  const top = offsets[index]
  const bottom = offsets[index + 1]
  if (top < scrollTop || bottom - top > viewHeight) return top
  return bottom > scrollTop + viewHeight ? bottom - viewHeight : scrollTop
}

/** PageUp／PageDownの移動先。1画面に満たない高さでも必ず1件は進む。 */
export function pageEntryIndex(offsets: readonly number[], index: number, direction: -1 | 1, viewHeight: number): number {
  const last = offsets.length - 2
  const target = nearestEntryIndex(offsets, offsets[index] + direction * viewHeight)
  const moved = direction === 1 ? Math.max(target, index + 1) : Math.min(target, index - 1)
  return Math.max(0, Math.min(last, moved))
}

/** 描画する仕訳のindex。画面外でも、編集中・フォーカス中の仕訳は入力とフォーカスを失わないよう残す。 */
export function renderedEntryIndexes(count: number, range: { start: number; end: number }, pinned: readonly (number | undefined)[], overscan = 6): number[] {
  const indexes = new Set<number>()
  const end = Math.min(count - 1, range.end + overscan)
  for (let index = Math.max(0, range.start - overscan); index <= end; index++) indexes.add(index)
  for (const index of pinned) if (index !== undefined && index >= 0 && index < count) indexes.add(index)
  return [...indexes].sort((a, b) => a - b)
}
