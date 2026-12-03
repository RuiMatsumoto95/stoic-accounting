import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { expect, it } from 'vitest'
import FixedJournalId from '@/components/journals/FixedJournalId'
import { ToastProvider } from '@/lib/toast'
import { formatJournalTimestamp, journalFixedId } from '@/lib/journal-metadata'

const id = '12345678-1111-2222-3333-123456789abc'
const render = (value: string | null) => renderToStaticMarkup(
  createElement(ToastProvider, { children: createElement(FixedJournalId, { id: value }) }),
)

it('一覧用ボタンに先頭8桁、印刷用の副行にUUID全桁を出す', () => {
  const html = render(journalFixedId({ id }))
  expect(html).toMatch(/<button[^>]*>固定ID <span[^>]*>12345678<\/span>/)
  expect(html).toMatch(new RegExp(`class="print-only[^"]*">固定ID ${id}`))
})

it('保存中は仮UUIDを画面にも印刷にも載せない', () => {
  const html = render(journalFixedId({ id, referenceNumberPending: true }))
  expect(html).toContain('保存中')
  expect(html).not.toContain(id)
  expect(html).not.toContain('print-only')
})

it('入力日時を東京の日付境界で表示し、NULLは不明とする', () => {
  expect(formatJournalTimestamp('2026-12-03T15:00:00Z')).toBe('2026/12/04 00:00:00')
  expect(formatJournalTimestamp(null)).toBe('入力日時不明')
})
