import { renderToBuffer, type DocumentProps } from '@react-pdf/renderer'
import { createElement, type ReactElement } from 'react'
import { type NextRequest, NextResponse } from 'next/server'
import { LedgerDocument } from '@/components/pdf/documents/LedgerDocument'
import { ledgerPdfMismatch, ledgerReportDigest } from '@/lib/ledger-output'
import { readLedgerSearch } from '@/lib/ledger-search'
import { getLedgerReport, type LedgerKind } from '@/lib/reports/ledger'
import { reportErrorStatus, validateComparisonPeriod } from '@/lib/reports/scope'
import { getAllTaxCodes } from '@/lib/tax-codes'
import { registerFonts } from './fonts'

export async function ledgerPdfResponse(req: NextRequest, kind: LedgerKind) {
  const { searchParams } = req.nextUrl
  const periodId = searchParams.get('periodId')
  const accountId = searchParams.get('accountId')
  const digest = searchParams.get('digest')
  if (!periodId || !accountId || !digest || !/^[0-9a-f]{64}$/.test(digest)) {
    return NextResponse.json({ error: 'PDFの出力条件が無効です。元帳を再検索してください。' }, { status: 400 })
  }

  try {
    const search = readLedgerSearch(searchParams)
    if (searchParams.has('prevPeriodId')) await validateComparisonPeriod(periodId, searchParams.get('prevPeriodId'))
    const report = await getLedgerReport({ periodId, accountId, search }, kind)
    const taxNames = new Map((await getAllTaxCodes()).map(code => [code.id, code.short_name ?? code.name]))
    if (await ledgerReportDigest(report, taxNames) !== digest) {
      return NextResponse.json({ error: ledgerPdfMismatch }, { status: 409 })
    }

    registerFonts()
    const document = createElement(LedgerDocument, { report, taxNames }) as ReactElement<DocumentProps>
    const buffer = await renderToBuffer(document)
    const prefix = kind === 'ledger' ? 'ledger' : 'subsidiary-ledger'
    const filename = prefix + '-' + encodeURIComponent(report.accountName) + '.pdf'
    return new NextResponse(new Uint8Array(buffer), {
      headers: {
        'Content-Type': 'application/pdf',
        'Content-Disposition': `attachment; filename="${filename}"`,
        'Cache-Control': 'no-store',
      },
    })
  } catch (error) {
    return NextResponse.json(
      { error: error instanceof Error ? error.message : 'PDFの生成に失敗しました。' },
      { status: reportErrorStatus(error) },
    )
  }
}
