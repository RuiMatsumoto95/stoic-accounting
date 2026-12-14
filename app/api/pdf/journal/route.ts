import { validateComparisonPeriod, reportErrorStatus } from '@/lib/reports/scope'
import { accountNamesChanged } from '@/lib/period-account-names'
export const runtime = 'nodejs'

import { NextRequest, NextResponse } from 'next/server'
import { renderToBuffer } from '@react-pdf/renderer'
import { createElement } from 'react'
import { registerFonts } from '@/lib/pdf/fonts'
import { getJournalReport } from '@/lib/reports/journal'
import { JournalDocument } from '@/components/pdf/documents/JournalDocument'
import { assertJournalSearch, readJournalSearch } from '@/lib/journal-search'

export async function GET(req: NextRequest) {
  const { searchParams } = req.nextUrl
  const periodId   = searchParams.get('periodId')
  const periodName = '' // レポートで対象期のDB名を取得する
  const search     = readJournalSearch(searchParams)
  const digest     = searchParams.get('accountNamesDigest')

  if (!periodId) {
    return NextResponse.json({ error: 'periodId is required' }, { status: 400 })
  }
  if (digest !== null && !/^[0-9a-f]{64}$/.test(digest)) {
    return NextResponse.json({ error: accountNamesChanged }, { status: 400 })
  }

  try {
    assertJournalSearch(search)
    await validateComparisonPeriod(periodId, searchParams.get('prevPeriodId') || null)
  } catch (error) {
    return NextResponse.json({ error: error instanceof Error ? error.message : 'データ取得に失敗しました' }, { status: reportErrorStatus(error) })
  }

  registerFonts()

  let report
  try {
    report = await getJournalReport({
      periodId,
      periodName,
      ...search,
    })
  } catch (e) {
    return NextResponse.json(
      { error: e instanceof Error ? e.message : 'データ取得に失敗しました' },
      { status: reportErrorStatus(e) }
    )
  }

  if (digest !== null && report.accountNamesDigest !== digest) {
    return NextResponse.json({ error: accountNamesChanged }, { status: 409 })
  }

  let buffer
  try {
    // renderToBuffer requires DocumentProps but JournalDocument wraps Document — cast is intentional
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const doc = createElement(JournalDocument, { report }) as any
    buffer = await renderToBuffer(doc)
  } catch (e) {
    return NextResponse.json(
      { error: e instanceof Error ? e.message : 'PDF生成に失敗しました' },
      { status: reportErrorStatus(e) }
    )
  }

  return new NextResponse(new Uint8Array(buffer), {
    status: 200,
    headers: {
      'Content-Type': 'application/pdf',
      'Content-Disposition': `attachment; filename="journal.pdf"`,
    },
  })
}
