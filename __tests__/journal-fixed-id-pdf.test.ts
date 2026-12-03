import { cloneElement, type ReactElement } from 'react'
import { renderToBuffer, type DocumentProps } from '@react-pdf/renderer'
import { expect, it } from 'vitest'
import { JournalDocument } from '@/components/pdf/documents/JournalDocument'
import { LedgerDocument } from '@/components/pdf/documents/LedgerDocument'
import { SubsidiaryLedgerDocument } from '@/components/pdf/documents/SubsidiaryLedgerDocument'
import { registerFonts } from '@/lib/pdf/fonts'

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
    id: `line-${entry.id}`, entry_id: entry.id, line_number: 1, account_name: '現金', date,
    side: 'DEBIT' as const, amount: 100, balance: 100 * (index + 1), is_opening_balance: false,
    tax_code: null, reference_number: entry.number, entry_description: entry.description, counter_account_name: '売上高',
  }))
  const ledger = { periodName, accountName: '現金', openingBalance: 0, isDebitNormal: true, periodStartDate: date, rows }
  const documents = [
    JournalDocument({ report: {
      periodName, filters: { dateFrom: '', dateTo: '', keyword: '', accountName: '' },
      rows: entries.map(entry => ({
        isFirstRow: true, isLastRowOfEntry: true, entryId: entry.id, date,
        createdAt: '2026-12-03T16:02:03Z', referenceNumber: String(entry.number), description: entry.description,
        isOpeningBalance: false, debitAccountDisplay: '現金', debitAmount: 100, debitTaxCode: null,
        creditAccountDisplay: '売上高', creditAmount: 100, creditTaxCode: null,
      })),
    } }),
    LedgerDocument({ report: { ...ledger, accountCode: '100' } }),
    SubsidiaryLedgerDocument({ report: { ...ledger, parentName: '資産' } }),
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
