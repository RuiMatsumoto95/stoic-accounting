import { cloneElement, type ReactElement } from 'react'
import { appendFileSync } from 'node:fs'
import { renderToBuffer, type DocumentProps } from '@react-pdf/renderer'
import { expect, it } from 'vitest'
import { JournalDocument } from '@/components/pdf/documents/JournalDocument'
import { LedgerDocument } from '@/components/pdf/documents/LedgerDocument'
import { SubsidiaryLedgerDocument } from '@/components/pdf/documents/SubsidiaryLedgerDocument'
import { registerFonts } from '@/lib/pdf/fonts'
import type { JournalDisplayRow } from '@/lib/reports/journal'
import type { LedgerReport } from '@/lib/reports/ledger'

type LayoutNode = { value?: string; children?: LayoutNode[] }

function pageText(node: LayoutNode): string {
  return node.value ?? (node.children ?? []).map(pageText).join('')
}

it('複数ページの各帳簿PDFで、全桁UUIDと摘要が同じページに載る', async () => {
  registerFonts()
  const entries = Array.from({ length: 55 }, (_, index) => ({
    id: `12345678-1111-2222-3333-${String(index).padStart(12, '0')}`,
    description: `【試験摘要${String(index).padStart(3, '0')}】仕訳を照合するための架空データ`,
    number: index + 1,
  }))
  const periodName = '2026年12月期'
  const date = '2026-12-01'
  const rows = entries.map((entry, index) => ({
    id: `line-${entry.id}`, entry_id: entry.id, line_number: 1, account_id: 'cash', account_name: '現金', date,
    side: 'DEBIT' as const, amount: 100, balance: 100 * (index + 1), is_opening_balance: false,
    tax_code: null, reference_number: entry.number, entry_description: entry.description, counter_account_name: '売上高',
  }))
  const ledger: LedgerReport = { kind: 'ledger', companyId: 'company', periodId: 'period', periodName,
    accountId: 'cash', accountCode: '100', accountName: '現金', parentName: '', openingBalance: 0, isDebitNormal: true,
    periodStartDate: date, periodEndDate: '2026-12-31', search: {}, rows }
  const documents = [
    JournalDocument({ report: {
      periodName, filters: { dateFrom: '', dateTo: '', keyword: '', descriptionMode: '', referenceNumber: '', accountName: '' },
      rows: entries.map(entry => ({
        isFirstRow: true, isLastRowOfEntry: true, entryId: entry.id, date,
        createdAt: '2026-12-03T16:02:03Z', referenceNumber: String(entry.number), description: entry.description,
        isOpeningBalance: false, debitAccountDisplay: '現金', debitAmount: 100, debitTaxCode: null,
        creditAccountDisplay: '売上高', creditAmount: 100, creditTaxCode: null,
      })),
    } }),
    LedgerDocument({ report: ledger, taxNames: new Map() }),
    SubsidiaryLedgerDocument({ report: { ...ledger, kind: 'subsidiary', parentName: '資産' }, taxNames: new Map() }),
  ]
  for (const document of documents) {
    let pages: string[] = []
    const buffer = await renderToBuffer(cloneElement(document as ReactElement<DocumentProps>, {
      onRender: result => {
        const layout = (result as { _INTERNAL__LAYOUT__DATA_: LayoutNode })._INTERNAL__LAYOUT__DATA_
        pages = (layout.children ?? []).map(pageText)
      },
    }))
    expect(buffer.subarray(0, 5).toString()).toBe('%PDF-')
    expect(pages.length).toBeGreaterThan(1)
    for (const entry of entries) {
      const page = pages.find(text => text.includes(entry.description))
      expect(page).toContain(entry.id)
      expect(pages.filter(text => text.includes(entry.id))).toHaveLength(1)
    }
  }
}, 20000)

it('仕訳帳PDFで1,001件以上を改ページし、複合仕訳の継続明細も固定IDとともに載せる', async () => {
  registerFonts()
  const benchmark = process.env.JOURNAL_PDF_BENCH
  const entryCount = benchmark === '3000' ? 3000 : 1001
  const entries = Array.from({ length: entryCount }, (_, index): JournalDisplayRow => ({
    isFirstRow: true, isLastRowOfEntry: true,
    entryId: `12345678-aaaa-4000-8000-${String(index).padStart(12, '0')}`,
    date: '2026-04-01', createdAt: '2026-12-04T00:00:00Z', referenceNumber: String(index + 1),
    description: `【摘要${String(index).padStart(4, '0')}】年間出力の検証`, isOpeningBalance: false,
    debitAccountDisplay: '借方科目検証', debitAmount: 100, debitTaxCode: null,
    creditAccountDisplay: '貸方科目検証', creditAmount: 100, creditTaxCode: null,
  }))
  const compound = entries[0]
  const continuationCount = 270
  const continuations = Array.from({ length: continuationCount }, (_, index): JournalDisplayRow => ({
    ...compound, isFirstRow: false, isLastRowOfEntry: index === continuationCount - 1,
    debitAccountDisplay: `継借${String(index).padStart(3, '0')}`,
    creditAccountDisplay: `継貸${String(index).padStart(3, '0')}`,
  }))
  const doc = JournalDocument({ report: {
    periodName: '検証期',
    filters: { dateFrom: '', dateTo: '', keyword: '', descriptionMode: '', referenceNumber: '', accountName: '' },
    rows: [{ ...compound, isLastRowOfEntry: false }, ...continuations, ...entries.slice(1)],
  } })
  let pages: string[] = []
  const rssBefore = process.memoryUsage().rss
  const started = performance.now()
  const buffer = await renderToBuffer(cloneElement(doc as ReactElement<DocumentProps>, {
    onRender: result => {
      const layout = (result as { _INTERNAL__LAYOUT__DATA_: LayoutNode })._INTERNAL__LAYOUT__DATA_
      pages = (layout.children ?? []).map(pageText)
    },
  }))
  if (benchmark) {
    const metrics = JSON.stringify({
      entryCount, pages: pages.length, elapsedMs: Math.round(performance.now() - started),
      rssBeforeBytes: rssBefore, rssAfterBytes: process.memoryUsage().rss,
      processMaxRssKiB: process.resourceUsage().maxRSS, pdfBytes: buffer.byteLength,
    })
    console.info(metrics)
    if (process.env.JOURNAL_PDF_BENCH_FILE) appendFileSync(process.env.JOURNAL_PDF_BENCH_FILE, `${metrics}\n`)
  }

  expect(buffer.subarray(0, 5).toString()).toBe('%PDF-')
  expect(pages.length).toBeGreaterThan(1)
  expect(pages.at(-1)).toContain(entries.at(-1)?.entryId)
  expect(pages.at(-1)).toContain(`${pages.length} / ${pages.length}`)
  expect(pages[0]).toContain('2026/12/04 09:00:00')
  expect(new Set(pages.flatMap(page => page.match(/12345678-aaaa-4000-8000-\d{12}/g) ?? [])))
    .toEqual(new Set(entries.map(entry => entry.entryId)))
  const continuationPages = pages.filter(page => page.includes('継借'))
  expect(continuationPages.length).toBeGreaterThan(1)
  for (const row of continuations) {
    const page = continuationPages.find(text => text.includes(row.debitAccountDisplay))
    expect(page).toContain(row.creditAccountDisplay)
    expect(page).toContain(compound.entryId)
  }
}, process.env.JOURNAL_PDF_BENCH ? 600_000 : 120_000)
