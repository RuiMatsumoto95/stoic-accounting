import { getRegisteredCompanyId } from './company-guard'
import { ERROR_CODES, ValidationError } from './errors'
import { getTaxMethod } from '@/lib/tax-codes'
import { parseSignedCsvAmount } from '@/lib/csv-amount'
import { appendNegativeAmountDescription, describeNegativeAmountWarning, getOriginalNegativeAmounts, getSingleReversalAmount } from '@/lib/csv-import-negative'
import { resolveYayoiTaxCode } from '@/lib/yayoi-tax'
import {
  fetchImportData,
  lookupAccount,
  lookupSubAccount,
  normalizeDate,
  type ParsedStagingRow,
  type CsvImportError,
  type CsvImportWarning,
} from '@/lib/csv-import'

const SINGLE_FLAGS = new Set(['2000', '2111'])
const SIDE_COLUMNS = {
  借方: { account: 4, subAccount: 5, tax: 7, amount: 8 },
  貸方: { account: 10, subAccount: 11, tax: 13, amount: 14 },
}

type Side = {
  rawAccount: string
  rawSubAccount: string
  rawTax: string
  accountId: string | null
  subAccountId: string | null
  taxId: string | null
  warnings: string[]
  amount: number
}

const EMPTY_SIDE: Side = {
  rawAccount: '',
  rawSubAccount: '',
  rawTax: '',
  accountId: null,
  subAccountId: null,
  taxId: null,
  warnings: [],
  amount: 0,
}

type CsvRow = { cols: string[]; row: number }

// 弥生CSVは見出し行がないので、最初のデータ行を1行目として数える。
export async function parseYayoiCsvFile(
  data: string[][],
  firstRowNumber = 1,
  companyId = getRegisteredCompanyId(),
  createGroupId: () => string = () => crypto.randomUUID(),
  sourceRows?: readonly number[],
): Promise<{
  rows: ParsedStagingRow[]
  errors: CsvImportError[]
  warnings: CsvImportWarning[]
}> {
  if (!companyId) throw new ValidationError(ERROR_CODES.INVALID_COMPANY.code, '会社が選択されていません。会社を選択してからCSVを取り込んでください')
  const [{ accounts, mappingRules }, taxMethod] = await Promise.all([
    fetchImportData(companyId),
    getTaxMethod(companyId),
  ])

  const rows: ParsedStagingRow[] = []
  const errors: CsvImportError[] = []
  const warnings: CsvImportWarning[] = []
  let pending: { parts: CsvRow[]; supported: boolean } | undefined

  function parseAmount({ cols, row }: CsvRow, side: keyof typeof SIDE_COLUMNS) {
    const raw = cols[SIDE_COLUMNS[side].amount] ?? ''
    const result = parseSignedCsvAmount(raw)
    if (result.ok) return result.value
    errors.push({ row, column: side + '金額', value: raw, message: result.message })
    return 0
  }

  function resolveSide({ cols, row }: CsvRow, side: keyof typeof SIDE_COLUMNS, amount: number): Side {
    const positions = SIDE_COLUMNS[side]
    const rawAccount = (cols[positions.account] ?? '').trim()
    const rawSubAccount = (cols[positions.subAccount] ?? '').trim()
    const rawTax = (cols[positions.tax] ?? '').trim()
    const accountId = rawAccount ? lookupAccount(rawAccount, accounts, mappingRules) : null
    if (!accountId) {
      errors.push({
        row,
        column: side + '勘定科目',
        value: rawAccount,
        message: rawAccount ? '科目が見つかりません。置換ルールを登録してください。' : side + '科目が空です',
      })
    }

    const subAccountId = rawSubAccount && accountId
      ? lookupSubAccount(rawSubAccount, accountId, accounts, mappingRules)
      : null
    if (rawSubAccount && accountId && !subAccountId) {
      errors.push({ row, column: side + '補助科目', value: rawSubAccount, message: '補助科目が見つかりません', parentAccountId: accountId })
    }

    const tax = resolveYayoiTaxCode(rawTax, taxMethod)
    const sideWarnings: string[] = []
    if (tax.warning) {
      warnings.push({ row, column: side + '税区分', value: rawTax, message: tax.warning })
      sideWarnings.push(side + '税区分「' + rawTax + '」：' + tax.warning)
    }
    return { rawAccount, rawSubAccount, rawTax, accountId, subAccountId, taxId: tax.id, warnings: sideWarnings, amount }
  }

  function parseRow(input: CsvRow, compound: boolean, inheritedDate?: string | null) {
    const { cols, row } = input
    const initialErrors = errors.length
    const rawDate = (cols[3] ?? '').trim()
    const date = rawDate === '' && inheritedDate !== undefined ? inheritedDate : normalizeDate(rawDate)
    if (!date && (rawDate || inheritedDate === undefined)) {
      errors.push({ row, column: '取引日付', value: rawDate, message: '日付の形式が正しくありません' })
    } else if (rawDate && date && inheritedDate && date !== inheritedDate) {
      errors.push({ row, column: '取引日付', value: rawDate, message: '複合仕訳の先頭行と日付が一致しません' })
    }

    const debitAmount = parseAmount(input, '借方')
    const creditAmount = parseAmount(input, '貸方')
    if (errors.length === initialErrors && debitAmount === 0 && creditAmount === 0) {
      errors.push({ row, column: '借方金額', value: '0', message: '借方金額・貸方金額のどちらかに0以外の値が必要です' })
    }

    let reversalAmount: number | null = null
    if (!compound && errors.length === initialErrors) {
      const reversal = getSingleReversalAmount(debitAmount, creditAmount)
      if (reversal.ok) {
        reversalAmount = reversal.amount
      } else {
        errors.push({
          row, column: '借方金額・貸方金額',
          value: `${cols[SIDE_COLUMNS.借方.amount]} / ${cols[SIDE_COLUMNS.貸方.amount]}`,
          message: reversal.message,
        })
      }
    }

    const debit = !compound || debitAmount !== 0 ? resolveSide(input, '借方', Math.abs(debitAmount)) : EMPTY_SIDE
    const credit = !compound || creditAmount !== 0 ? resolveSide(input, '貸方', Math.abs(creditAmount)) : EMPTY_SIDE
    const lineCount = Number(debitAmount !== 0) + Number(creditAmount !== 0)
    if (errors.length !== initialErrors || date === null) return { lines: [], lineCount, negativeAmounts: [] }

    const negativeAmounts = getOriginalNegativeAmounts(row, debitAmount, creditAmount)
    const warning = negativeAmounts.length > 0 ? describeNegativeAmountWarning(row, negativeAmounts, compound) : null
    if (warning) warnings.push(warning)

    const rawDescription = (cols[16] ?? '').trim()
    const toStagingRow = (debitSide: Side, creditSide: Side, reversed = false): ParsedStagingRow => ({
      entry_group_id: null,
      group_seq: null,
      group_line_count: null,
      source_row: row,
      raw_date: date,
      raw_debit_account: debitSide.rawAccount,
      raw_debit_sub_account: debitSide.rawSubAccount,
      raw_debit_tax_code: debitSide.rawTax,
      raw_debit_amount: debitSide.amount,
      raw_credit_account: creditSide.rawAccount,
      raw_credit_sub_account: creditSide.rawSubAccount,
      raw_credit_tax_code: creditSide.rawTax,
      raw_credit_amount: creditSide.amount,
      raw_description: rawDescription,
      predicted_account_id: debitSide.accountId,
      debit_sub_account_id: debitSide.subAccountId,
      debit_tax_code_id: debitSide.taxId,
      counter_account_id: creditSide.accountId,
      credit_sub_account_id: creditSide.subAccountId,
      credit_tax_code_id: creditSide.taxId,
      parse_warnings: [...debitSide.warnings, ...creditSide.warnings, ...(reversed && warning ? [warning.message] : [])],
      is_processed: false,
    })

    if (!compound) {
      const line = reversalAmount === null
        ? toStagingRow(debit, credit)
        : toStagingRow({ ...credit, amount: reversalAmount }, { ...debit, amount: reversalAmount }, true)
      line.raw_description = appendNegativeAmountDescription(rawDescription, negativeAmounts)
      return { lines: [line], lineCount, negativeAmounts }
    }
    const lines: ParsedStagingRow[] = []
    // 振替先にかかわらず、同じ元CSV行では元の借方、元の貸方の順に明細を作る。
    if (debitAmount > 0) lines.push(toStagingRow(debit, EMPTY_SIDE))
    if (debitAmount < 0) lines.push(toStagingRow(EMPTY_SIDE, debit, true))
    if (creditAmount > 0) lines.push(toStagingRow(EMPTY_SIDE, credit))
    if (creditAmount < 0) lines.push(toStagingRow(credit, EMPTY_SIDE, true))
    return { lines, lineCount, negativeAmounts }
  }

  function appendCompound(parts: CsvRow[]) {
    const first = parts[0]
    const date = normalizeDate(first.cols[3] ?? '')
    const initialErrors = errors.length
    const parsed = parts.map((part, index) => parseRow(part, true, index === 0 ? undefined : date))
    if (parsed.reduce((sum, part) => sum + part.lineCount, 0) < 2) {
      errors.push({ row: first.row, column: '識別フラグ', value: '2110', message: '複合仕訳には2明細以上が必要です' })
      return
    }
    if (errors.length !== initialErrors) return
    const lines = parsed.flatMap(part => part.lines)

    // 1明細は安全な整数でも、グループ全体の合計は Number の安全整数を超え得る。
    const debit = lines.reduce((sum, line) => sum + BigInt(line.raw_debit_amount), BigInt(0))
    const credit = lines.reduce((sum, line) => sum + BigInt(line.raw_credit_amount), BigInt(0))
    if (debit !== credit) {
      errors.push({
        row: first.row, column: '借方金額・貸方金額', value: '',
        message: `複合仕訳の借方合計 ${debit} と貸方合計 ${credit} が一致しません`,
      })
      return
    }

    const negativeAmounts = parsed.flatMap(part => part.negativeAmounts)
    if (negativeAmounts.length > 0) {
      // 先に採用行を決め、空の行への追記で元の摘要が押しのけられないようにする。
      const descriptionLine = lines.find(line => line.raw_description !== '') ?? lines[0]
      descriptionLine.raw_description = appendNegativeAmountDescription(descriptionLine.raw_description, negativeAmounts)
    }

    const groupId = createGroupId()
    lines.forEach((line, index) => rows.push({
      ...line, entry_group_id: groupId, group_seq: index + 1, group_line_count: lines.length,
    }))
  }

  function reportUnclosed(first: CsvRow) {
    errors.push({ row: first.row, column: '識別フラグ', value: '2110', message: '複合仕訳が2101で閉じていません' })
  }

  for (const [index, cols] of data.entries()) {
    const input = { cols, row: sourceRows?.[index] ?? index + firstRowNumber }
    const flag = (cols[0] ?? '').trim()

    if (flag === '2100' || flag === '2101') {
      if (!pending) {
        errors.push({ row: input.row, column: '識別フラグ', value: flag, message: '複合仕訳の開始行（2110）がありません' })
      } else {
        pending.parts.push(input)
        if (flag === '2101') {
          if (pending.supported) appendCompound(pending.parts)
          pending = undefined
        }
      }
      continue
    }

    const interruptedCompound = pending !== undefined
    if (pending) {
      reportUnclosed(pending.parts[0])
      pending = undefined
    }

    if (flag === '2110') {
      const type = (cols[19] ?? '').trim()
      if (type !== '3') {
        const message = type === '1' || type === '2'
          ? '複数行の入金・出金伝票は未対応です（振替伝票のみ対応）'
          : '複合仕訳のタイプは3（振替伝票）のみ対応しています'
        errors.push({ row: input.row, column: 'タイプ', value: type, message })
      }
      pending = { parts: [input], supported: type === '3' }
    } else if (SINGLE_FLAGS.has(flag)) {
      rows.push(...parseRow(input, false).lines)
    } else if (!interruptedCompound) {
      warnings.push({ kind: 'unsupported-flag', row: input.row, column: '識別フラグ', value: flag, message: '未対応の識別フラグのためスキップしました' })
    }
  }
  if (pending) reportUnclosed(pending.parts[0])

  return { rows, errors, warnings }
}
