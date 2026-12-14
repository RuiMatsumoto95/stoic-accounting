import { beforeEach, describe, expect, it, vi } from 'vitest'
import { NextRequest } from 'next/server'

const mocks = vi.hoisted(() => ({ report: vi.fn(), render: vi.fn() }))
vi.mock('@/lib/supabase', () => ({ supabase: { from: vi.fn() } }))
vi.mock('@/lib/pdf/fonts', () => ({ registerFonts: vi.fn() }))
vi.mock('@/lib/reports/scope', async original => ({
  ...await original<typeof import('@/lib/reports/scope')>(),
  validateComparisonPeriod: vi.fn(async () => {}), validateReportAccount: vi.fn(async () => {}),
}))
vi.mock('@/lib/reports/journal', () => ({ getJournalReport: mocks.report }))
vi.mock('@react-pdf/renderer', async original => ({
  ...await original<typeof import('@react-pdf/renderer')>(),
  renderToBuffer: mocks.render,
}))

import { GET } from '@/app/api/pdf/journal/route'
import { JournalDocument } from '@/components/pdf/documents/JournalDocument'
import { EMPTY_SEARCH } from '@/lib/journal-search'

const request = (query: string) => GET(new NextRequest(`http://localhost/api/pdf/journal?${query}`))

beforeEach(() => {
  vi.clearAllMocks()
  mocks.report.mockResolvedValue({ periodName: '検証期', filters: {}, rows: [] })
  mocks.render.mockResolvedValue(Buffer.from('%PDF-fixture'))
})

describe('仕訳日記帳PDFの検索条件', () => {
  it('画面と同じ読み取りで、空欄・伝票番号なしをレポートへ渡す', async () => {
    const response = await request('periodId=p&descriptionMode=empty&referenceNumber=none')
    expect(response.status).toBe(200)
    expect(mocks.report).toHaveBeenCalledWith({ periodId: 'p', periodName: '', ...EMPTY_SEARCH,
      descriptionMode: 'empty', referenceNumber: 'none' })
  })

  it('既存の keyword だけのURLも受け付ける', async () => {
    expect((await request('periodId=p&keyword=%E5%AE%B6%E8%B3%83')).status).toBe(200)
    expect(mocks.report).toHaveBeenCalledWith(expect.objectContaining({ keyword: '家賃', descriptionMode: '' }))
  })

  it('画面で使用した科目名の照合値が変わったときはPDFを生成しない', async () => {
    mocks.report.mockResolvedValue({ periodName: '検証期', filters: {}, rows: [], accountNamesDigest: 'b'.repeat(64) })
    expect((await request('periodId=p&accountNamesDigest=' + 'a'.repeat(64))).status).toBe(409)
    expect(mocks.render).not.toHaveBeenCalled()
    expect((await request('periodId=p&accountNamesDigest=' + 'b'.repeat(64))).status).toBe(200)
  })

  it.each([
    ['descriptionMode=empty&keyword=%E5%AE%B6%E8%B3%83', '摘要のキーワードと空欄は同時に指定できません。'],
    ['descriptionMode=contains', '摘要の検索方法を指定し直してください。'],
    ['referenceNumber=1', '伝票番号の検索条件を指定し直してください。'],
    ['lateEntry=invalid', '処理期限後の入力の検索条件を指定し直してください。'],
  ])('%s はレポートを作らず400で理由を返す', async (query, message) => {
    const response = await request(`periodId=p&${query}`)
    expect(response.status).toBe(400)
    expect(await response.json()).toEqual({ error: message })
    expect(mocks.report).not.toHaveBeenCalled()
  })

  it('PDFの検索条件欄に「摘要: 空欄」「伝票番号なし」を載せる', () => {
    const doc = JournalDocument({ report: { periodName: '検証期', rows: [], filters: {
      dateFrom: '', dateTo: '', keyword: '', descriptionMode: 'empty', referenceNumber: 'none', accountName: '',
    } } })
    expect(JSON.stringify(doc)).toContain('摘要: 空欄　伝票番号なし')
  })
})
