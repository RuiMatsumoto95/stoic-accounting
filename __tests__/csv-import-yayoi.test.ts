import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('@/lib/supabase', async () => {
  const { fakeSupabase } = await import('@/__tests__/helpers/fake-supabase')
  return { supabase: fakeSupabase }
})

import { parseYayoiCsvFile } from '@/lib/csv-import-yayoi'
import { countStagingEntries } from '@/lib/csv-import-groups'
import { ID, resetFakeDb, setTaxMethod, yayoiRow } from '@/__tests__/helpers/fake-supabase'
import type { TaxMethod } from '@/lib/tax-codes'
import { registerActiveCompany } from '@/lib/company-guard'

beforeEach(() => {
  resetFakeDb()
  registerActiveCompany('fixture-company')
})
afterEach(() => registerActiveCompany(null))

// 弥生の出力 CSV には見出し行がないため、行番号は先頭のデータ行を 1 行目として数える（第2引数で起点を変えられる）
describe('parseYayoiCsvFile: 正常系（識別フラグ 2000）', () => {
  it('弥生の列位置（D/E/F/H/I/K/L/N/O/Q）から読み取る', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      yayoiRow({
        date: '2026/4/1',
        debit: '消耗品費',
        debitTax: '課税仕入',
        debitAmount: '1,100',
        credit: '現金',
        creditAmount: '1100',
        description: '文具',
      }),
    ])
    expect(errors).toEqual([])
    expect(warnings).toEqual([])
    expect(rows).toEqual([
      {
        entry_group_id: null,
        group_seq: null,
        group_line_count: null,
        source_row: 1,
        raw_date: '2026-04-01',
        raw_debit_account: '消耗品費',
        raw_debit_sub_account: '',
        raw_debit_tax_code: '課税仕入',
        raw_debit_amount: 1100,
        raw_credit_account: '現金',
        raw_credit_sub_account: '',
        raw_credit_tax_code: '',
        raw_credit_amount: 1100,
        raw_description: '文具',
        predicted_account_id: ID.supplies,
        debit_sub_account_id: null,
        debit_tax_code_id: 'PROP_PURCHASE_10',
        counter_account_id: ID.cash,
        credit_sub_account_id: null,
        credit_tax_code_id: null,
        parse_warnings: [],
        is_processed: false,
      },
    ])
  })

  it('補助科目・エイリアス・置換ルールを解決する', async () => {
    const { rows, errors } = await parseYayoiCsvFile([
      yayoiRow({ debit: '普通預金', debitSub: 'A銀行', credit: 'ｱﾏｿﾞﾝ' }),
      yayoiRow({ debit: 'ふつうよきん', debitSub: 'あ銀', credit: 'ショウモウヒン' }),
    ])
    expect(errors).toEqual([])
    expect(rows.map((r) => [r.predicted_account_id, r.debit_sub_account_id, r.counter_account_id])).toEqual([
      [ID.bank, ID.bankA, ID.supplies],
      [ID.bank, ID.bankA, ID.supplies],
    ])
  })

  it('識別フラグの前後の空白は無視する', async () => {
    const { rows } = await parseYayoiCsvFile([yayoiRow({ flag: ' 2000 ' })])
    expect(rows).toHaveLength(1)
  })

  it('[現行挙動] 摘要は trim のみ（独自形式のように内部の空白は正規化しない）', async () => {
    const { rows } = await parseYayoiCsvFile([yayoiRow({ description: '　文具　　購入  ' })])
    expect(rows[0].raw_description).toBe('文具　　購入')
  })

  it('空の入力は何も返さない', async () => {
    expect(await parseYayoiCsvFile([])).toEqual({ rows: [], errors: [], warnings: [] })
  })
})

describe('parseYayoiCsvFile: 実際の出力形式（25列・和暦）と行番号', () => {
  it('25列の行（末尾の列が無い）と和暦の日付を読める', async () => {
    const data = [
      yayoiRow({ date: 'R.08/04/01', debit: '現金', credit: '売上高', debitTax: '対象外', creditTax: '対象外', description: '1月売上入金' }),
      yayoiRow({ flag: '2110', date: 'R.08/04/01', debit: '', debitAmount: '0', description: '先頭明細' }),
      yayoiRow({ flag: '2101', date: 'R.08/04/01', credit: '', creditAmount: '0', description: '末尾明細' }),
      yayoiRow({ date: 'R.08/04/01', debit: '消耗品費', credit: '普通預金', creditSub: 'A銀行', description: '事務用品購入' }),
    ].map((r) => r.slice(0, 25))
    expect(data[0]).toHaveLength(25)

    const { rows, errors, warnings } = await parseYayoiCsvFile(data)
    expect(errors).toEqual([])
    expect(rows.map((r) => [r.raw_date, r.raw_description, r.debit_tax_code_id])).toEqual([
      ['2026-04-01', '1月売上入金', 'OUT_OF_SCOPE'],
      ['2026-04-01', '先頭明細', null],
      ['2026-04-01', '末尾明細', null],
      ['2026-04-01', '事務用品購入', null],
    ])
    expect(warnings).toEqual([])
  })

  it('第2引数で行番号の起点を変えられる（見出し行を除いて渡す場合は 2）', async () => {
    const { errors } = await parseYayoiCsvFile([yayoiRow({ date: '不正' })], 2)
    expect(errors.map((e) => e.row)).toEqual([2])
  })
})

describe('parseYayoiCsvFile: 複合仕訳', () => {
  // 旧仕様では複合仕訳を警告付きでスキップ。現在は正しい振替伝票を取り込み、壊れたグループをエラーにする。
  function opening(overrides: Parameters<typeof yayoiRow>[0] = {}) {
    return yayoiRow({ flag: '2110', debit: '', debitAmount: '0', creditAmount: '36', ...overrides })
  }
  function ending(overrides: Parameters<typeof yayoiRow>[0] = {}) {
    return yayoiRow({ flag: '2101', debitAmount: '36', credit: '', creditAmount: '0', ...overrides })
  }

  it('元の貸方の負数も借方に移し、同じ行から借方を2明細作る', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      opening({ debit: '現金', debitAmount: '100', credit: '売上高', creditTax: '課税売上', creditAmount: '-100' }),
      ending({ debitAmount: '0', credit: '普通預金', creditSub: 'A銀行', creditAmount: '200', description: '採用する摘要' }),
    ], 1, 'fixture-company', () => 'group-a', [5, 8])

    expect(errors).toEqual([])
    expect(warnings).toEqual([{
      kind: 'negative-amount', row: 5, column: '貸方金額', message: '貸方の負数を借方へ振り替えました（元: 貸方 -100）',
    }])
    expect(rows).toMatchObject([
      { group_seq: 1, raw_debit_amount: 100, raw_credit_amount: 0, predicted_account_id: ID.cash, raw_description: '', parse_warnings: [] },
      {
        group_seq: 2, raw_debit_amount: 100, raw_credit_amount: 0, predicted_account_id: ID.sales,
        debit_tax_code_id: 'PROP_SALES_10', raw_description: '', parse_warnings: [warnings[0].message],
      },
      {
        group_seq: 3, raw_debit_amount: 0, raw_credit_amount: 200, counter_account_id: ID.bank,
        credit_sub_account_id: ID.bankA, raw_description: '採用する摘要 [負数変換 CSV 5行目:貸方-100]',
      },
    ])
    expect(rows.map(row => [row.source_row, row.entry_group_id, row.group_line_count])).toEqual([
      [5, 'group-a', 3], [5, 'group-a', 3], [8, 'group-a', 3],
    ])
  })

  it('摘要がすべて空なら先頭の明細に負数の元の側と金額をまとめる', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      opening({ debit: '普通預金', debitSub: 'A銀行', debitAmount: '-40', creditAmount: '-40' }),
      ending({ flag: '2100', debitAmount: '20', credit: '現金', creditAmount: '-0.0' }),
      ending({ debitAmount: '-20' }),
    ])
    expect(errors).toEqual([])
    expect(rows.map(row => row.raw_description)).toEqual([
      '[負数変換 CSV 1行目:借方-40 / 1行目:貸方-40 / 3行目:借方-20]', '', '', '',
    ])
    expect(rows[0]).toMatchObject({ raw_credit_amount: 40, credit_sub_account_id: ID.bankA })
    expect(warnings.map(warning => warning.row)).toEqual([1, 3])
  })

  it('変換後の伝票が貸借不一致なら正の合計を示して拒否する', async () => {
    const { rows, errors } = await parseYayoiCsvFile([
      opening({ debit: '現金', debitAmount: '100', creditAmount: '-100' }),
      ending({ debitAmount: '0', credit: '普通預金', creditAmount: '199' }),
    ])
    expect(rows).toEqual([])
    expect(errors).toMatchObject([{
      row: 1, column: '借方金額・貸方金額', message: '複合仕訳の借方合計 200 と貸方合計 199 が一致しません',
    }])
  })

  it('見本の構造を架空データで再現し、31中間行に単純11件と複合4件を保持する', async () => {
    const singleRows = (length: number) => Array.from({ length }, () => yayoiRow({ debitAmount: '29', creditAmount: '29' }))
    const voucher = (lines: number) => [
      opening({ creditAmount: String(17 * (lines - 1)) }),
      ...Array.from({ length: lines - 2 }, () => ending({ flag: '2100', debitAmount: '17' })),
      ending({ debitAmount: '17' }),
    ]
    const input = [...singleRows(7), ...voucher(6), ...voucher(8), ...singleRows(4), ...voucher(3), ...voucher(3)]
    let groupNumber = 0
    const { rows, errors, warnings } = await parseYayoiCsvFile(input, 1, 'fixture-company', () => String(++groupNumber))
    expect({ errors, warnings }).toEqual({ errors: [], warnings: [] })
    expect(rows).toHaveLength(31)
    expect(countStagingEntries(rows)).toBe(15)
    expect(rows.filter(row => row.entry_group_id === null)).toHaveLength(11)
    expect(rows.filter(row => row.group_seq === 1).map(row => [row.source_row, row.group_line_count, row.predicted_account_id]))
      .toEqual([[8, 6, null], [14, 8, null], [26, 3, null], [29, 3, null]])
  })

  // 摘要の前後の空白は単純仕訳と同じく削る（仕訳の摘要に空白が残らないようにするため）
  it('両側に金額があれば借方・貸方に分け、行番号と元の摘要（前後の空白なし）を両行に残す', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      opening({
        debit: '普通預金', debitSub: 'A銀行', debitAmount: '11', debitTax: '架空税区分',
        creditAmount: '36', description: ' 元の摘要 ',
      }),
      ending({ debitAmount: '25', creditTax: '使わない税区分' }),
    ], 7, 'fixture-company', () => 'fixed-group')
    expect(errors).toEqual([])
    expect(warnings).toMatchObject([{ row: 7, column: '借方税区分' }])
    expect(rows.map(row => [row.group_seq, row.source_row, row.raw_debit_amount, row.raw_credit_amount, row.raw_description]))
      .toEqual([[1, 7, 11, 0, '元の摘要'], [2, 7, 0, 36, '元の摘要'], [3, 8, 25, 0, '']])
    expect(rows.every(row => row.entry_group_id === 'fixed-group' && row.group_line_count === 3)).toBe(true)
    expect(rows[0]).toMatchObject({
      predicted_account_id: ID.bank, debit_sub_account_id: ID.bankA, debit_tax_code_id: 'OUT_OF_SCOPE',
      counter_account_id: null, credit_sub_account_id: null, credit_tax_code_id: null,
      raw_credit_account: '', raw_credit_sub_account: '', raw_credit_tax_code: '',
    })
    expect(rows[0].parse_warnings).toHaveLength(1)
    expect(rows[1]).toMatchObject({
      predicted_account_id: null, debit_sub_account_id: null, debit_tax_code_id: null,
      raw_debit_account: '', raw_debit_sub_account: '', raw_debit_tax_code: '', parse_warnings: [],
    })
  })

  it('後続行の日付が空なら先頭を引き継ぎ、表記違いの同一日を許容する。伝票No.と後続のタイプは見ない', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      opening({ date: 'R.08/4/1', voucherNo: '12', debitTax: '無視' }),
      ending({ flag: '2100', date: '', type: '', voucherNo: '34', debitAmount: '19', credit: '科目マスタにない科目', creditTax: '無視' }),
      ending({ date: '20260401', type: '2', voucherNo: '56', debitAmount: '17' }),
    ])
    expect({ errors, warnings }).toEqual({ errors: [], warnings: [] })
    expect(rows.map(row => row.raw_date)).toEqual(['2026-04-01', '2026-04-01', '2026-04-01'])
  })

  it('先頭と異なる日付を後続の行・列付きで拒否する', async () => {
    const { rows, errors } = await parseYayoiCsvFile([opening(), ending({ date: '2026-04-02' })], 4)
    expect(rows).toEqual([])
    expect(errors).toMatchObject([{ row: 5, column: '取引日付', message: expect.stringContaining('一致しません') }])
  })

  it('先頭の日付は必須で、後続も空欄の場合は先頭を示す', async () => {
    const { errors } = await parseYayoiCsvFile([opening({ date: '' }), ending({ date: '' })])
    expect(errors).toMatchObject([{ row: 1, column: '取引日付' }])
  })

  it.each(['2100', '2101'])('開始なしの %s はエラーにする', async flag => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([yayoiRow({ flag })], 5)
    expect(rows).toEqual([])
    expect(errors).toMatchObject([{ row: 5, column: '識別フラグ', value: flag, message: expect.stringContaining('開始行') }])
    expect(warnings).toEqual([])
  })

  it.each([undefined, '2110', '2000', '2111', '9999'])('次の %s より先に閉じていなければ開始行を示す', async flag => {
    const { errors, warnings } = await parseYayoiCsvFile([opening(), ...(flag ? [yayoiRow({ flag })] : [])], 7)
    expect(errors[0]).toMatchObject({ row: 7, column: '識別フラグ', message: expect.stringContaining('2101で閉じていません') })
    expect(warnings).toEqual([])
  })

  it('貸借が一致しなければ両方の合計を示す', async () => {
    const { rows, errors } = await parseYayoiCsvFile([opening(), ending({ debitAmount: '31' })])
    expect(rows).toEqual([])
    expect(errors).toMatchObject([{ row: 1, message: expect.stringMatching(/借方合計 31 と貸方合計 36/) }])
  })

  it('安全整数を超える合計でも1円の差を検出する', async () => {
    const input = Array.from({ length: 901 }, (_, index) => yayoiRow({
      flag: index === 0 ? '2110' : index === 900 ? '2101' : '2100',
      debitAmount: '9999999999999',
      creditAmount: index === 900 ? '9999999999998' : '9999999999999',
    }))
    const { errors } = await parseYayoiCsvFile(input)
    expect(errors).toMatchObject([{ row: 1, message: expect.stringContaining('一致しません') }])
  })

  it('空の行と2明細未満の伝票を拒否する', async () => {
    const { rows, errors } = await parseYayoiCsvFile([opening(), ending({ debitAmount: '0' })])
    expect(rows).toEqual([])
    expect(errors).toMatchObject([
      { row: 2, column: '借方金額' },
      { row: 1, message: expect.stringContaining('2明細以上') },
    ])
  })

  it.each(['1', '2'])('タイプ %s は科目が揃っていても伝票単位で拒否する', async type => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      yayoiRow({ flag: '2110', type }), yayoiRow({ flag: '2100' }), yayoiRow({ flag: '2101' }),
    ])
    expect({ rows, errors, warnings }).toEqual({
      rows: [], errors: [{
        row: 1, column: 'タイプ', value: type, message: '複数行の入金・出金伝票は未対応です（振替伝票のみ対応）',
      }], warnings: [],
    })
  })

  it.each(['0', '', '9'])('先頭のタイプ %s は受け付けない', async type => {
    const { errors } = await parseYayoiCsvFile([opening({ type }), ending()])
    expect(errors).toMatchObject([{ row: 1, column: 'タイプ', value: type }])
  })

  it.each(['借方', '貸方'])('%sの科目が空なら金額を捨てずにエラーにする', async side => {
    const { rows, errors } = await parseYayoiCsvFile([
      opening(side === '貸方' ? { credit: '' } : undefined),
      ending(side === '借方' ? { debit: '' } : undefined),
    ])
    expect(rows).toEqual([])
    expect(errors).toMatchObject([{ row: side === '貸方' ? 1 : 2, column: side + '勘定科目', value: '' }])
  })
})

describe('parseYayoiCsvFile: 税区分の変換', () => {
  it.each<[TaxMethod, string, string | null]>([
    ['STANDARD_PROPORTIONAL', '課税仕入', 'PROP_PURCHASE_10'],
    ['STANDARD_INDIVIDUAL', '課税仕入', 'INDIV_PURCHASE_TAXABLE_10'],
    ['STANDARD_PROPORTIONAL', '課税仕入8%軽', 'PROP_PURCHASE_8K'],
    ['STANDARD_PROPORTIONAL', '課税売上', 'PROP_SALES_10'],
    ['SIMPLE', '課税売上', 'SIMPLE_SALES_10'],
    ['SIMPLE', '課税売上8%軽減', 'SIMPLE_SALES_8K'],
    ['EXEMPT', '非課税仕入', 'NON_TAXABLE_PURCHASE'],
    ['EXEMPT', '対象外', 'OUT_OF_SCOPE'],
    // 全角・半角の表記ゆれは正規化して照合する
    ['STANDARD_PROPORTIONAL', '課税仕入１０％', 'PROP_PURCHASE_10'],
  ])('事業者タイプ %s: 「%s」 → %s', async (method, text, expected) => {
    setTaxMethod(method)
    const { rows, warnings } = await parseYayoiCsvFile([yayoiRow({ debitTax: text })])
    expect(warnings).toEqual([])
    expect(rows[0].debit_tax_code_id).toBe(expected)
  })

  // 簡易課税の tax_codes には仕入側の区分が無いため、仕入は警告なしで空にする
  it('簡易課税の「課税仕入」は、警告なしで税区分を空にする', async () => {
    setTaxMethod('SIMPLE')
    const { rows, warnings } = await parseYayoiCsvFile([yayoiRow({ debitTax: '課税仕入', creditTax: '課税仕入8%軽' })])
    expect(warnings).toEqual([])
    expect([rows[0].debit_tax_code_id, rows[0].credit_tax_code_id]).toEqual([null, null])
  })

  it('事業者タイプが取得できなければ免税事業者（EXEMPT）として扱う', async () => {
    setTaxMethod(null)
    const { rows, warnings } = await parseYayoiCsvFile([yayoiRow({ debitTax: '課税仕入' })])
    expect(rows[0].debit_tax_code_id).toBe('OUT_OF_SCOPE')
    expect(warnings).toHaveLength(1)
  })

  it('空欄は警告なしで null', async () => {
    const { rows, warnings } = await parseYayoiCsvFile([yayoiRow({ debitTax: '', creditTax: '' })])
    expect(warnings).toEqual([])
    expect([rows[0].debit_tax_code_id, rows[0].credit_tax_code_id]).toEqual([null, null])
    expect(rows[0].parse_warnings).toEqual([])
  })

  it('特定できない税区分は「対象外」で登録し、warnings と parse_warnings の両方に残す', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      yayoiRow({ debitTax: '謎区分', creditTax: '別の謎' }),
    ])
    expect(errors).toEqual([])
    expect(rows).toHaveLength(1)
    expect([rows[0].debit_tax_code_id, rows[0].credit_tax_code_id]).toEqual(['OUT_OF_SCOPE', 'OUT_OF_SCOPE'])
    expect(warnings).toEqual([
      { row: 1, column: '借方税区分', value: '謎区分', message: '税区分「謎区分」に対応する区分が見つからないため「対象外」で登録しました' },
      { row: 1, column: '貸方税区分', value: '別の謎', message: '税区分「別の謎」に対応する区分が見つからないため「対象外」で登録しました' },
    ])
    expect(rows[0].parse_warnings).toEqual([
      '借方税区分「謎区分」：税区分「謎区分」に対応する区分が見つからないため「対象外」で登録しました',
      '貸方税区分「別の謎」：税区分「別の謎」に対応する区分が見つからないため「対象外」で登録しました',
    ])
  })

  it('事業者タイプに対応する区分が無い税区分（免税事業者の「課税仕入」）も「対象外」で登録し、警告を残す', async () => {
    setTaxMethod('EXEMPT')
    const { rows, warnings } = await parseYayoiCsvFile([yayoiRow({ debitTax: '課税仕入' })])
    expect(rows[0].debit_tax_code_id).toBe('OUT_OF_SCOPE')
    expect(warnings.map((w) => w.column)).toEqual(['借方税区分'])
  })
})

describe('parseYayoiCsvFile: エラー', () => {
  it.each<[string, string[], string, string]>([
    ['日付', yayoiRow({ date: '2026.4.1' }), '取引日付', '日付の形式が正しくありません'],
    ['借方科目が空', yayoiRow({ debit: '' }), '借方勘定科目', '借方科目が空です'],
    ['貸方科目が空', yayoiRow({ credit: '' }), '貸方勘定科目', '貸方科目が空です'],
    ['借方科目が未登録', yayoiRow({ debit: '謎' }), '借方勘定科目', '科目が見つかりません。置換ルールを登録してください。'],
    ['貸方科目が未登録', yayoiRow({ credit: '謎' }), '貸方勘定科目', '科目が見つかりません。置換ルールを登録してください。'],
    ['借方補助科目が未登録', yayoiRow({ debit: '普通預金', debitSub: 'Z銀行' }), '借方補助科目', '補助科目が見つかりません'],
    ['貸方補助科目が未登録', yayoiRow({ credit: '普通預金', creditSub: 'Z銀行' }), '貸方補助科目', '補助科目が見つかりません'],
  ])('%s', async (_label, row, column, message) => {
    const { rows, errors } = await parseYayoiCsvFile([row])
    expect(rows).toEqual([])
    expect(errors).toHaveLength(1)
    expect(errors[0]).toMatchObject({ row: 1, column, message })
  })

  it('借方と貸方の補助科目エラーにそれぞれの親科目IDを付ける', async () => {
    const { rows, errors } = await parseYayoiCsvFile([
      yayoiRow({ debit: '普通預金', debitSub: '未登録A', credit: '現金', creditSub: '未登録B' }),
    ])
    expect(rows).toEqual([])
    expect(errors).toMatchObject([
      { column: '借方補助科目', value: '未登録A', parentAccountId: ID.bank },
      { column: '貸方補助科目', value: '未登録B', parentAccountId: ID.cash },
    ])
  })

  it('金額は parseSignedCsvAmount の判定とメッセージをそのまま返す', async () => {
    const { errors } = await parseYayoiCsvFile([yayoiRow({ debitAmount: '0x10', creditAmount: '100.004' })])
    expect(errors).toEqual([
      {
        row: 1,
        column: '借方金額',
        value: '0x10',
        message: '金額の形式が正しくありません（半角数字のみ・13桁まで）',
      },
      {
        row: 1,
        column: '貸方金額',
        value: '100.004',
        message: '小数点以下は指定できません（整数円のみ）',
      },
    ])
  })

  it('借方・貸方がともに 0 ならエラー', async () => {
    const { errors } = await parseYayoiCsvFile([yayoiRow({ debitAmount: '0', creditAmount: '' })])
    expect(errors).toEqual([
      {
        row: 1,
        column: '借方金額',
        value: '0',
        message: '借方金額・貸方金額のどちらかに0以外の値が必要です',
      },
    ])
  })

  it('正常行・複合仕訳・異常行が混在しても、行ごとに独立して判定する', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      yayoiRow({ description: '1' }),
      yayoiRow({ flag: '2110' }),
      yayoiRow({ date: '不正', description: '3' }),
      yayoiRow({ description: '4' }),
    ])
    expect(rows.map((r) => r.raw_description)).toEqual(['1', '4'])
    expect(errors.map((e) => [e.row, e.column])).toEqual([[2, '識別フラグ'], [3, '取引日付']])
    expect(warnings).toEqual([])
  })
})

describe('parseYayoiCsvFile: 識別フラグの扱い', () => {
  it.each(['2000', '2111'])('%s の単純仕訳は税区分と補助科目ごと振り替え、両側の金額をそろえる', async flag => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([yayoiRow({
      flag, debit: '普通預金', debitSub: 'A銀行', debitAmount: '', credit: '売上高', creditTax: '課税売上外10%', creditAmount: '-100',
    })])
    expect(errors).toEqual([])
    expect(warnings).toMatchObject([{ row: 1, column: '貸方税区分' }, { row: 1, column: '貸方金額', kind: 'negative-amount' }])
    expect(rows).toMatchObject([{
      entry_group_id: null, predicted_account_id: ID.sales, debit_tax_code_id: 'PROP_SALES_10',
      counter_account_id: ID.bank, credit_sub_account_id: ID.bankA,
      raw_debit_amount: 100, raw_credit_amount: 100, raw_description: '[負数変換 CSV 1行目:貸方-100]',
      parse_warnings: [expect.stringContaining('外税'), warnings[1].message],
    }])
  })

  it('振替対象の補助科目が不明なら元CSVの列を指す', async () => {
    const { rows, errors } = await parseYayoiCsvFile([yayoiRow({
      credit: '普通預金', creditSub: '不明な補助', debitAmount: '0', creditAmount: '-100',
    })])
    expect(rows).toEqual([])
    expect(errors).toMatchObject([{ row: 1, column: '貸方補助科目', value: '不明な補助' }])
  })

  it('2111（1行の伝票データ）は、2000 と同じ列構成で取り込む', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      yayoiRow({ flag: '2111', debit: '消耗品費', credit: '現金', debitAmount: '33', creditAmount: '33', description: '伝票テスト' }),
    ])
    expect(errors).toEqual([])
    expect(warnings).toEqual([])
    expect(rows.map((r) => [r.raw_debit_account, r.raw_credit_account, r.raw_debit_amount, r.raw_description])).toEqual([
      ['消耗品費', '現金', 33, '伝票テスト'],
    ])
    expect(rows[0]).toMatchObject({ entry_group_id: null, group_seq: null, group_line_count: null, source_row: 1 })
  })

  it('未知の識別フラグは、行番号つきの警告を出してスキップする', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      yayoiRow({ flag: '9999' }),
      yayoiRow({ flag: '' }),
      yayoiRow({ flag: '識別フラグ' }),
    ])
    expect([rows, errors]).toEqual([[], []])
    expect(warnings).toEqual([
      { kind: 'unsupported-flag', row: 1, column: '識別フラグ', value: '9999', message: '未対応の識別フラグのためスキップしました' },
      { kind: 'unsupported-flag', row: 2, column: '識別フラグ', value: '', message: '未対応の識別フラグのためスキップしました' },
      { kind: 'unsupported-flag', row: 3, column: '識別フラグ', value: '識別フラグ', message: '未対応の識別フラグのためスキップしました' },
    ])
  })

  it('取り込める行（2000・2111）と無視した行が混在しても、無視した行は警告で分かる', async () => {
    const { rows, errors, warnings } = await parseYayoiCsvFile([
      yayoiRow({ description: '1' }),
      yayoiRow({ flag: '2111', description: '2' }),
      yayoiRow({ flag: '9999', description: '3' }),
      yayoiRow({ description: '4' }),
    ])
    expect(rows.map((r) => r.raw_description)).toEqual(['1', '2', '4'])
    expect(errors).toEqual([])
    expect(warnings.map((w) => [w.row, w.value])).toEqual([[3, '9999']])
  })

  it('和暦の日付（R.08/04/01）を西暦に変換する', async () => {
    const { rows, errors } = await parseYayoiCsvFile([yayoiRow({ date: 'R.08/04/01' })])
    expect(errors).toEqual([])
    expect(rows[0].raw_date).toBe('2026-04-01')
  })

  it('暦として存在しない日付も受理する（2026/2/30 → 2026-02-30。本登録の RPC が拒否する）', async () => {
    const { rows, errors } = await parseYayoiCsvFile([yayoiRow({ date: '2026/2/30' })])
    expect(errors).toEqual([])
    expect(rows[0].raw_date).toBe('2026-02-30')
  })

  it('借方と貸方の金額が違っても受理する（借貸一致は本登録の RPC が拒否する）', async () => {
    const { rows, errors } = await parseYayoiCsvFile([yayoiRow({ debitAmount: '1000', creditAmount: '2000' })])
    expect(errors).toEqual([])
    expect([rows[0].raw_debit_amount, rows[0].raw_credit_amount]).toEqual([1000, 2000])
  })
})

describe('テスト間の独立性', () => {
  it('(1) 事業者タイプを変更する', async () => {
    setTaxMethod('STANDARD_INDIVIDUAL')
    const { rows } = await parseYayoiCsvFile([yayoiRow({ debitTax: '課税仕入' })])
    expect(rows[0].debit_tax_code_id).toBe('INDIV_PURCHASE_TAXABLE_10')
  })

  it('(2) 直前のテストの変更が残っていない（初期値は STANDARD_PROPORTIONAL）', async () => {
    const { rows } = await parseYayoiCsvFile([yayoiRow({ debitTax: '課税仕入' })])
    expect(rows[0].debit_tax_code_id).toBe('PROP_PURCHASE_10')
  })
})
