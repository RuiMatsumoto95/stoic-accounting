import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('@/lib/supabase', async () => {
  const { fakeSupabase } = await import('@/__tests__/helpers/fake-supabase')
  return { supabase: fakeSupabase }
})

import { decodeCsvText, formatCsvImportSuccess, parseCsvRecords, prepareCsvRows, prepareCsvStaging, summarizeCsvImportWarnings } from '@/lib/csv-upload'
import { uploadStagingRows } from '@/lib/csv-import-upload'

async function stageCsvRows(...args: Parameters<typeof prepareCsvStaging>) {
  const result = await prepareCsvStaging(...args)
  if (result.upload) await uploadStagingRows(result.upload, null, () => {})
  return result
}
import { countStagingEntries } from '@/lib/csv-import-groups'
import { registerActiveCompany } from '@/lib/company-guard'
import { customRow, fakeDb, ID, resetFakeDb, yayoiRow } from '@/__tests__/helpers/fake-supabase'
import { csvStagingTarget } from './helpers/csv-import'

describe('CSV取込警告の要約', () => {
  it('警告を種類ごとに数え、課税表記の値や借方・貸方で分類を分けない', () => {
    expect(summarizeCsvImportWarnings([
      { row: 1, kind: 'unsupported-flag', message: 'スキップ' },
      { row: 2, kind: 'negative-amount', message: '負数を変換' },
      { row: 3, column: '借方税区分', message: '表記Aを対象外にした' },
      { row: 3, column: '貸方税区分', message: '表記Bを対象外にした' },
      { row: 4, message: '外税・別記の表記です' },
      { row: 5, message: '別の理由' },
      { row: 6, kind: 'negative-amount', message: '負数を変換' },
    ])).toEqual([['負数変換', 2], ['未対応フラグのスキップ', 1], ['税区分', 3], ['その他', 1]])
    expect(summarizeCsvImportWarnings([{ row: 1, kind: 'negative-amount', message: '負数を変換' }]))
      .toEqual([['負数変換', 1]])
    expect(summarizeCsvImportWarnings([])).toEqual([])
  })
})

// 弥生の出力 CSV を模した架空データ（Shift-JIS・CRLF・見出し行なし・25列・和暦）。
// 単純仕訳 2 件と、複合仕訳（2110・2101）1 組。バイト列で持つのは、ソースを UTF-8 のまま Shift-JIS の入力を再現するため
const YAYOI_SJIS = Uint8Array.from([
  0x22, 0x32, 0x30, 0x30, 0x30, 0x22, 0x2c, 0x31, 0x30, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x52, 0x2e,
  0x30, 0x38, 0x2f, 0x30, 0x34, 0x2f, 0x30, 0x31, 0x22, 0x2c, 0x22, 0x8c, 0xbb, 0x8b, 0xe0, 0x22,
  0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x91, 0xce, 0x8f, 0xdb, 0x8a, 0x4f, 0x22, 0x2c,
  0x35, 0x30, 0x30, 0x30, 0x30, 0x30, 0x2c, 0x30, 0x2c, 0x22, 0x94, 0x84, 0x8f, 0xe3, 0x8d, 0x82,
  0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x91, 0xce, 0x8f, 0xdb, 0x8a, 0x4f, 0x22,
  0x2c, 0x35, 0x30, 0x30, 0x30, 0x30, 0x30, 0x2c, 0x30, 0x2c, 0x22, 0x31, 0x8c, 0x8e, 0x94, 0x84,
  0x8f, 0xe3, 0x93, 0xfc, 0x8b, 0xe0, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x30, 0x2c,
  0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x30, 0x22, 0x2c, 0x22, 0x30, 0x22, 0x2c, 0x22, 0x6e,
  0x6f, 0x22, 0x0d, 0x0a, 0x22, 0x32, 0x31, 0x31, 0x30, 0x22, 0x2c, 0x31, 0x31, 0x2c, 0x22, 0x22,
  0x2c, 0x22, 0x52, 0x2e, 0x30, 0x38, 0x2f, 0x30, 0x34, 0x2f, 0x30, 0x31, 0x22, 0x2c, 0x22, 0x95,
  0x81, 0x92, 0xca, 0x97, 0x61, 0x8b, 0xe0, 0x22, 0x2c, 0x22, 0x41, 0x8b, 0xe2, 0x8d, 0x73, 0x22,
  0x2c, 0x22, 0x22, 0x2c, 0x22, 0x91, 0xce, 0x8f, 0xdb, 0x8a, 0x4f, 0x22, 0x2c, 0x34, 0x30, 0x30,
  0x30, 0x30, 0x30, 0x2c, 0x30, 0x2c, 0x22, 0x94, 0x84, 0x8f, 0xe3, 0x8d, 0x82, 0x22, 0x2c, 0x22,
  0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x91, 0xce, 0x8f, 0xdb, 0x8a, 0x4f, 0x22, 0x2c, 0x38, 0x30,
  0x30, 0x30, 0x30, 0x30, 0x2c, 0x30, 0x2c, 0x22, 0x32, 0x8c, 0x8e, 0x94, 0x84, 0x8f, 0xe3, 0x93,
  0xfc, 0x8b, 0xe0, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x33, 0x2c, 0x22, 0x22, 0x2c,
  0x22, 0x22, 0x2c, 0x22, 0x30, 0x22, 0x2c, 0x22, 0x30, 0x22, 0x2c, 0x22, 0x6e, 0x6f, 0x22, 0x0d,
  0x0a, 0x22, 0x32, 0x31, 0x30, 0x31, 0x22, 0x2c, 0x31, 0x31, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x52,
  0x2e, 0x30, 0x38, 0x2f, 0x30, 0x34, 0x2f, 0x30, 0x31, 0x22, 0x2c, 0x22, 0x95, 0x81, 0x92, 0xca,
  0x97, 0x61, 0x8b, 0xe0, 0x22, 0x2c, 0x22, 0x41, 0x8b, 0xe2, 0x8d, 0x73, 0x22, 0x2c, 0x22, 0x22,
  0x2c, 0x22, 0x91, 0xce, 0x8f, 0xdb, 0x8a, 0x4f, 0x22, 0x2c, 0x34, 0x30, 0x30, 0x30, 0x30, 0x30,
  0x2c, 0x30, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x91, 0xce, 0x8f,
  0xdb, 0x8a, 0x4f, 0x22, 0x2c, 0x30, 0x2c, 0x30, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22,
  0x22, 0x2c, 0x33, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x30, 0x22, 0x2c, 0x22, 0x30,
  0x22, 0x2c, 0x22, 0x6e, 0x6f, 0x22, 0x0d, 0x0a, 0x22, 0x32, 0x30, 0x30, 0x30, 0x22, 0x2c, 0x31,
  0x32, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x52, 0x2e, 0x30, 0x38, 0x2f, 0x30, 0x34, 0x2f, 0x30, 0x31,
  0x22, 0x2c, 0x22, 0x8f, 0xc1, 0x96, 0xd5, 0x95, 0x69, 0x94, 0xef, 0x22, 0x2c, 0x22, 0x22, 0x2c,
  0x22, 0x22, 0x2c, 0x22, 0x91, 0xce, 0x8f, 0xdb, 0x8a, 0x4f, 0x22, 0x2c, 0x32, 0x35, 0x30, 0x30,
  0x30, 0x2c, 0x30, 0x2c, 0x22, 0x95, 0x81, 0x92, 0xca, 0x97, 0x61, 0x8b, 0xe0, 0x22, 0x2c, 0x22,
  0x41, 0x8b, 0xe2, 0x8d, 0x73, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x91, 0xce, 0x8f, 0xdb, 0x8a,
  0x4f, 0x22, 0x2c, 0x32, 0x35, 0x30, 0x30, 0x30, 0x2c, 0x30, 0x2c, 0x22, 0x8e, 0x96, 0x96, 0xb1,
  0x97, 0x70, 0x95, 0x69, 0x8d, 0x77, 0x93, 0xfc, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c,
  0x30, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x22, 0x2c, 0x22, 0x30, 0x22, 0x2c, 0x22, 0x30, 0x22, 0x2c,
  0x22, 0x6e, 0x6f, 0x22, 0x0d, 0x0a
])

describe('decodeCsvText', () => {
  it('UTF-8 はそのまま読む', () => {
    const bytes = new TextEncoder().encode('日付,借方科目\r\n2026/4/1,現金\r\n')
    expect(decodeCsvText(bytes)).toEqual({ text: '日付,借方科目\r\n2026/4/1,現金\r\n', encoding: 'utf-8' })
  })

  it('UTF-8 の BOM は取り除く', () => {
    const body = new TextEncoder().encode('現金')
    const bytes = Uint8Array.from([0xef, 0xbb, 0xbf, ...body])
    expect(decodeCsvText(bytes)).toEqual({ text: '現金', encoding: 'utf-8' })
  })

  it('ASCII だけなら UTF-8 として読む', () => {
    expect(decodeCsvText(new TextEncoder().encode('a,b,1'))).toEqual({ text: 'a,b,1', encoding: 'utf-8' })
  })

  it('UTF-8 として読めなければ Shift-JIS として読む（「現金」= 8C BB 8B E0）', () => {
    const bytes = Uint8Array.from([0x8c, 0xbb, 0x8b, 0xe0])
    expect(decodeCsvText(bytes)).toEqual({ text: '現金', encoding: 'shift_jis' })
  })

  it('ArrayBuffer も受け付ける', () => {
    const buffer = Uint8Array.from([0x8c, 0xbb, 0x8b, 0xe0]).buffer
    expect(decodeCsvText(buffer).text).toBe('現金')
  })

  it('弥生を模した Shift-JIS の CSV 全体を読める', () => {
    const { text, encoding } = decodeCsvText(YAYOI_SJIS)
    expect(encoding).toBe('shift_jis')
    expect(text).toContain('"R.08/04/01","現金"')
    expect(text).toContain('事務用品購入')
  })
})

describe('prepareCsvRows', () => {
  const data = [['2000', 'a'], ['2110', 'b']]

  it('独自形式は、従来どおり先頭行を見出し行として捨てる', () => {
    expect(prepareCsvRows('custom', [['日付', '借方科目'], ['2026/4/1', '現金']])).toEqual({
      ok: true,
      rows: [['2026/4/1', '現金']],
    })
  })

  it('弥生形式は、先頭行も仕訳として残す', () => {
    expect(prepareCsvRows('yayoi', data)).toEqual({ ok: true, rows: data })
  })

  it('弥生形式で、識別フラグの前後に空白があっても仕訳として扱う', () => {
    expect(prepareCsvRows('yayoi', [[' 2000 ', 'a']]).ok).toBe(true)
  })

  it.each<[string, string[][]]>([
    ['日本語の見出し', [['識別フラグ', '伝票No'], ['2000', '1']]],
    ['英字の見出し', [['flag', 'no']]],
    ['空の先頭セル', [['', 'x']]],
    ['3桁の数字', [['200', 'x']]],
  ])('弥生形式の先頭行が見出し行らしければエラー: %s', (_label, rows) => {
    const result = prepareCsvRows('yayoi', rows)
    expect(result.ok).toBe(false)
    if (!result.ok) expect(result.message).toContain('見出し行')
  })

  it('エラーメッセージに先頭の値を（長ければ省略して）示す', () => {
    const result = prepareCsvRows('yayoi', [['識別フラグ']])
    expect(!result.ok && result.message).toContain('「識別フラグ」')
    const long = prepareCsvRows('yayoi', [['あ'.repeat(30)]])
    expect(!long.ok && long.message).toContain('あ'.repeat(20) + '…')
  })

  it('空の入力は、どちらの形式でも空の行を返す', () => {
    expect(prepareCsvRows('custom', [])).toEqual({ ok: true, rows: [] })
    expect(prepareCsvRows('yayoi', [])).toEqual({ ok: true, rows: [] })
  })
})

describe('parseCsvRecords', () => {
  it('空行を除き、引用符内の改行を含むCSVでもファイル上の行番号を保つ', () => {
    expect(parseCsvRecords('2000,A\r\n\r\n2110,"B\r\nC"\r\n2101,D\r\n')).toEqual({
      rows: [['2000', 'A'], ['2110', 'B\r\nC'], ['2101', 'D']],
      sourceRows: [1, 3, 5],
    })
  })
})

// アップロード画面（CsvUploader）が行う処理の流れのうち、ブラウザ以外の部分をつなげて確認する
describe('弥生の出力 CSV（Shift-JIS・見出し行なし・和暦）を取り込む流れ', () => {
  beforeEach(() => {
    resetFakeDb()
    registerActiveCompany('fixture-company')
  })
  afterEach(() => registerActiveCompany(null))

  it('デコード → パース → 前処理 → 弥生パーサーで、仕訳が欠落せず取り込める', async () => {
    const { text } = decodeCsvText(YAYOI_SJIS)
    const parsed = parseCsvRecords(text)
    const prepared = prepareCsvRows('yayoi', parsed.rows)
    expect(prepared.ok).toBe(true)
    if (!prepared.ok) return

    const { rows, errors, warnings } = await stageCsvRows('yayoi', prepared.rows, csvStagingTarget, parsed.sourceRows)

    expect(errors).toEqual([])
    // 複合仕訳を警告でスキップしていた旧仕様から、分割明細3行の挿入に変更した。
    expect(rows).toHaveLength(5)
    expect(countStagingEntries(rows)).toBe(3)
    expect(rows[0]).toMatchObject({
      raw_date: '2026-04-01',
      raw_debit_amount: 500000,
      predicted_account_id: ID.cash,
      counter_account_id: ID.sales,
      raw_description: '1月売上入金',
    })
    expect(rows[4]).toMatchObject({
      raw_date: '2026-04-01',
      predicted_account_id: ID.supplies,
      counter_account_id: ID.bank,
      credit_sub_account_id: ID.bankA,
      raw_description: '事務用品購入',
    })
    expect(warnings).toEqual([])
    expect(fakeDb.tables.import_staging).toHaveLength(5)
    const groupId = rows[1].entry_group_id
    expect(groupId).toMatch(/^[0-9a-f-]{36}$/)
    expect(fakeDb.tables.import_staging.slice(1, 4)).toMatchObject([
      { company_id: 'fixture-company', entry_group_id: groupId, group_seq: 1, group_line_count: 3, source_row: 2 },
      { company_id: 'fixture-company', entry_group_id: groupId, group_seq: 2, group_line_count: 3, source_row: 2 },
      { company_id: 'fixture-company', entry_group_id: groupId, group_seq: 3, group_line_count: 3, source_row: 3 },
    ])
  })

  it('グループが閉じていなければ、正常な単純仕訳も含めファイル全体を挿入しない', async () => {
    const result = await stageCsvRows('yayoi', [yayoiRow({}), yayoiRow({ flag: '2110' })], csvStagingTarget)
    expect(result.rows).toHaveLength(1)
    expect(result.errors).toMatchObject([{ row: 2, message: expect.stringContaining('2101で閉じていません') }])
    expect(fakeDb.tables.import_staging).toBeUndefined()
  })

  it('未対応フラグだけを元CSVのスキップ行としてRPCに渡す', async () => {
    await stageCsvRows('yayoi', [yayoiRow({ debitTax: '未知の区分' }), yayoiRow({ flag: '2999' })], csvStagingTarget, [2, 5])
    expect(fakeDb.tables.csv_import_batches).toEqual([expect.objectContaining({ source_row_count: 2, skipped_rows: [5] })])
    expect(fakeDb.tables.import_staging).toEqual([expect.objectContaining({ source_row: 2, csv_import_batch_id: csvStagingTarget.batchId })])
  })

  it('引用符の構文エラーは日付や摘要の入力値を含めず、元CSV行で拒否する', () => {
    expect(() => parseCsvRecords('a,b\n1,"非公開の摘要')).toThrow('2行目の引用符の形式を確認してください。')
    expect(fakeDb.tables.import_staging).toBeUndefined()
  })
})

describe('負数CSVのアップロード', () => {
  beforeEach(() => {
    resetFakeDb()
    registerActiveCompany('fixture-company')
  })
  afterEach(() => registerActiveCompany(null))

  it('元ファイルの行番号で警告・摘要を作り、明細分割や税区分の警告を完了件数に含めない', async () => {
    const csv = [
      yayoiRow({ debitTax: '未知の区分', description: '"先頭の摘要\r\n続き"' }).join(','),
      '',
      yayoiRow({ flag: '2110', debitAmount: '100', credit: '売上高', creditTax: '課税売上外10%', creditAmount: '-100' }).join(','),
      yayoiRow({ flag: '2101', debitAmount: '0', creditAmount: '200', description: '採用する摘要' }).join(','),
    ].join('\r\n')
    const parsed = parseCsvRecords(csv)
    const { rows, errors, warnings } = await stageCsvRows('yayoi', parsed.rows, csvStagingTarget, parsed.sourceRows)

    expect(errors).toEqual([])
    expect(warnings).toMatchObject([
      { row: 1, column: '借方税区分' },
      { row: 4, column: '貸方税区分' },
      { row: 4, column: '貸方金額', kind: 'negative-amount' },
    ])
    expect(fakeDb.tables.import_staging.map(row => row.source_row)).toEqual([1, 4, 4, 5])
    expect(fakeDb.tables.import_staging[3].raw_description).toBe('採用する摘要 [負数変換 CSV 4行目:貸方-100]')
    const duplicateWarning = warnings[2]
    expect(formatCsvImportSuccess(rows, [...warnings, duplicateWarning]))
      .toBe('2件の仕訳（4行）を取り込みました（負数を変換したCSV行 1行）')
    expect(formatCsvImportSuccess(rows, warnings.slice(0, 2))).toBe('2件の仕訳（4行）を取り込みました')
  })

  it('独自形式も見出し・空行・セル内改行を含めた元の行番号を使う', async () => {
    const csv = [
      '日付,借方科目,借方補助,借方税区分,借方金額,貸方科目,貸方補助,貸方税区分,貸方金額,摘要',
      customRow({ description: '"1行目\n2行目"' }).join(','),
      '',
      customRow({ debitAmount: '-100', creditAmount: '', description: '' }).join(','),
    ].join('\n')
    const parsed = parseCsvRecords(csv)
    const prepared = prepareCsvRows('custom', parsed.rows)
    if (!prepared.ok) throw new Error(prepared.message)
    const result = await stageCsvRows('custom', prepared.rows, csvStagingTarget, parsed.sourceRows.slice(1))

    expect(result.errors).toEqual([])
    expect(result.warnings).toMatchObject([{ row: 5, column: '借方金額', kind: 'negative-amount' }])
    expect(fakeDb.tables.import_staging.map(row => row.source_row)).toEqual([2, 5])
    expect(fakeDb.tables.import_staging[1].raw_description).toBe('[負数変換 CSV 5行目:借方-100]')
  })

  it.each([
    { format: 'custom' as const, makeRow: customRow },
    { format: 'yayoi' as const, makeRow: yayoiRow },
  ])('$format は符号の混在行があれば正常な変換行も中間表に追加しない', async ({ format, makeRow }) => {
    const result = await stageCsvRows(format, [
      makeRow({ debitAmount: '-100', creditAmount: '-100' }),
      makeRow({ debitAmount: '100', creditAmount: '-100' }),
    ], csvStagingTarget)
    expect(result.rows).toHaveLength(1)
    expect(result.errors[0]?.message).toContain('正数と負数が混在')
    expect(fakeDb.tables.import_staging).toBeUndefined()
  })
})
