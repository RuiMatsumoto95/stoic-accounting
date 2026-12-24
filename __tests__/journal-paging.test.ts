import { describe, expect, it } from 'vitest'
import type { JournalEntryWithLines } from '@/components/journals/JournalForm'
import { cumulativeOffsets, entryIndexAt, estimateEntryHeight, expandEntry, journalRowCount, nearestEntryIndex, pageEntryIndex, renderedEntryIndexes, scrollTopToReveal, visibleEntryRange } from '@/lib/journal-paging'

function entry(id: string, debitCount = 1, creditCount = 1): JournalEntryWithLines {
  const lines = (side: 'DEBIT' | 'CREDIT', count: number, offset: number) => Array.from({ length: count }, (_, i) => ({
    id: `${id}-${side}-${i + 1}`,
    line_number: offset + i + 1,
    side,
    account_id: `${side}-account`,
    amount: side === 'DEBIT' ? 100 * creditCount : 100 * debitCount,
    tax_code: 'OUT_OF_SCOPE',
    description: null,
    accounts: { id: `${side}-account`, name: `テスト${side}`, parent_id: null },
  }))
  return {
    id,
    date: '2026-04-01',
    description: `テスト仕訳 ${id}`,
    reference_number: 7,
    supplement: null,
    is_opening_balance: false,
    journal_lines: [...lines('DEBIT', debitCount, 0), ...lines('CREDIT', creditCount, debitCount)],
  }
}

describe('expandEntry', () => {
  it('通常の仕訳は借方・貸方を組にした1表示行になる', () => {
    const source = entry('normal')
    expect(expandEntry(source)).toEqual([{
      isFirstRow: true, rowIndex: 0, entry: source,
      debitLine: source.journal_lines[0], creditLine: source.journal_lines[1],
    }])
  })

  it('複合仕訳は借貸の多い側の行数となり、不足する側はnullになる', () => {
    const source = entry('compound', 1, 3)
    const rows = expandEntry(source)
    expect(rows.map(row => [row.rowIndex, row.isFirstRow, row.debitLine?.id ?? null, row.creditLine?.id])).toEqual([
      [0, true, 'compound-DEBIT-1', 'compound-CREDIT-1'],
      [1, false, null, 'compound-CREDIT-2'],
      [2, false, null, 'compound-CREDIT-3'],
    ])
  })

  it('借貸をそれぞれ明細番号で並べ、入力配列は変更しない', () => {
    const source = entry('unsorted', 3, 2)
    source.journal_lines.reverse()
    const original = [...source.journal_lines]
    expect(expandEntry(source).map(row => [row.debitLine?.line_number, row.creditLine?.line_number ?? null])).toEqual([
      [1, 4], [2, 5], [3, null],
    ])
    expect(source.journal_lines).toEqual(original)
  })

  it('明細なしの期首残高仕訳も従来どおり1表示行を保つ', () => {
    const source = { ...entry('opening', 0, 0), is_opening_balance: true }
    expect(expandEntry(source)).toEqual([{
      isFirstRow: true, rowIndex: 0, entry: source, debitLine: null, creditLine: null,
    }])
  })

  it('明細のある期首残高仕訳も同じ規則で展開する', () => {
    const source = { ...entry('opening-lines', 2, 1), is_opening_balance: true }
    const rows = expandEntry(source)
    expect(rows).toHaveLength(2)
    expect(rows.every(row => row.entry.is_opening_balance)).toBe(true)
  })

  it('補足の有無・文字数・改行で表示行数を増やさない', () => {
    const source = entry('supplement', 2, 1)
    const supplemented = { ...source, supplement: '補足\n' + '長いメモ'.repeat(100) }
    const rows = expandEntry(supplemented)
    expect(rows).toHaveLength(expandEntry(source).length)
    expect(rows.map(row => row.debitLine?.id)).toEqual(['supplement-DEBIT-1', 'supplement-DEBIT-2'])
    expect(rows.every(row => row.entry === supplemented)).toBe(true)
  })
})

describe('一覧内スクロールの計算', () => {
  // 高さ 50・150・50・100 の4仕訳。
  const offsets = cumulativeOffsets([50, 150, 50, 100])

  it('累計は各仕訳の上端と全体の高さになる', () => {
    expect(offsets).toEqual([0, 50, 200, 250, 350])
    expect(cumulativeOffsets([])).toEqual([0])
  })

  it.each([[0, 0], [1, 3], [3, 1], [13, 2]])('借方%i・貸方%iの行数は展開結果と一致する', (debits, credits) => {
    const source = entry('count', debits, credits)
    expect(journalRowCount(source)).toBe(expandEntry(source).length)
  })

  it('高さの見積もりは表示行数に比例し、狭い画面では摘要の段を加える', () => {
    expect(estimateEntryHeight(1, 10, true)).toBeCloseTo(38)
    expect(estimateEntryHeight(3, 10, true)).toBeCloseTo(112)
    expect(estimateEntryHeight(1, 10, false)).toBeCloseTo(75)
  })

  it('位置を含む仕訳を返し、範囲外は先頭・末尾に丸める', () => {
    expect([-10, 0, 49, 50, 199, 200, 349, 999].map(top => entryIndexAt(offsets, top))).toEqual([0, 0, 0, 1, 1, 2, 3, 3])
    expect(entryIndexAt([0], 10)).toBe(-1)
  })

  it('F5後は同じ高さに最も近い仕訳へ戻し、同距離なら前を選ぶ', () => {
    expect([0, 24, 26, 125, 126, 999].map(top => nearestEntryIndex(offsets, top))).toEqual([0, 0, 1, 1, 2, 3])
    expect(nearestEntryIndex([0], 10)).toBe(-1)
  })

  it('一部だけ見えている仕訳も表示範囲に含め、境界の1px未満は含めない', () => {
    expect(visibleEntryRange(offsets, 0, 60)).toEqual({ start: 0, end: 1 })
    expect(visibleEntryRange(offsets, 60, 150)).toEqual({ start: 1, end: 2 })
    expect(visibleEntryRange(offsets, 49.5, 151)).toEqual({ start: 1, end: 1 })
    expect(visibleEntryRange([0], 0, 100)).toEqual({ start: -1, end: -1 })
  })

  it('見えている仕訳では動かさず、外なら近い端に合わせる', () => {
    expect(scrollTopToReveal(offsets, 1, 40, 200)).toBe(40)
    expect(scrollTopToReveal(offsets, 0, 40, 200)).toBe(0)
    expect(scrollTopToReveal(offsets, 3, 40, 200)).toBe(150)
  })

  it('表示域より高い仕訳は上端を合わせる', () => {
    expect(scrollTopToReveal(offsets, 1, 0, 100)).toBe(50)
    expect(scrollTopToReveal(offsets, 1, 120, 100)).toBe(50)
  })

  it('PageUp／PageDownは約1画面動き、必ず1件以上進み、端で止まる', () => {
    const even = cumulativeOffsets(Array.from({ length: 30 }, () => 50))
    expect(pageEntryIndex(even, 0, 1, 500)).toBe(10)
    expect(pageEntryIndex(even, 15, -1, 500)).toBe(5)
    expect(pageEntryIndex(even, 28, 1, 500)).toBe(29)
    expect(pageEntryIndex(even, 3, -1, 500)).toBe(0)
    expect(pageEntryIndex(offsets, 1, 1, 10)).toBe(2)
    expect(pageEntryIndex(offsets, 1, -1, 10)).toBe(0)
    expect(pageEntryIndex(offsets, 3, 1, 10)).toBe(3)
  })

  it('見えている範囲の前後だけを描画し、端で丸める', () => {
    expect(renderedEntryIndexes(100, { start: 10, end: 12 }, [], 2)).toEqual([8, 9, 10, 11, 12, 13, 14])
    expect(renderedEntryIndexes(3, { start: 0, end: 5 }, [], 2)).toEqual([0, 1, 2])
    expect(renderedEntryIndexes(0, { start: 0, end: 0 }, [undefined])).toEqual([])
  })

  it('編集中・フォーカス中の仕訳は画面外でも描画し、重複させず順に並べる', () => {
    expect(renderedEntryIndexes(100, { start: 50, end: 51 }, [90, 3, undefined, 50], 1)).toEqual([3, 49, 50, 51, 52, 90])
    expect(renderedEntryIndexes(10, { start: 0, end: 0 }, [10, -1], 0)).toEqual([0])
  })
})
