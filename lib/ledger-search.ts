import { ValidationError } from './errors'
import { isBlankText } from './blank-text'

export type LedgerSearch = {
  date?: { from: string; to: string }
  amount?: { min: string; max: string }
  description?: { kind: 'contains'; value: string } | { kind: 'empty' }
}

export const ledgerAmountRule = '仕訳内のいずれかの明細額、または仕訳合計で判定'

function invalid(message: string): never {
  throw new ValidationError('INVALID_LEDGER_SEARCH', message)
}

function validDate(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value) || value.startsWith('0000-')) return false
  const date = new Date(value + 'T00:00:00Z')
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value
}

// 1明細の入力上限は仕訳登録と同じ。検索では0も値として扱う。
function searchAmount(value: string): string {
  if (!/^\d{1,13}(\.\d{1,2})?$/.test(value)) invalid('金額は整数13桁・小数2桁までの0以上の数で指定してください。')
  return Number(value).toString()
}

export function ledgerAmountCents(value: string | number): bigint {
  const [whole, fraction = ''] = String(value).split('.')
  return BigInt(whole + fraction.padEnd(2, '0'))
}

export function readLedgerSearch(params: URLSearchParams): LedgerSearch {
  const from = params.get('dateFrom') ?? ''
  const to = params.get('dateTo') ?? ''
  const minValue = params.get('amountMin')?.trim() ?? ''
  const maxValue = params.get('amountMax')?.trim() ?? ''
  const description = params.get('description')
  const keyword = params.get('keyword')?.trim() ?? ''
  if ((params.has('dateFrom') || params.has('dateTo')) && !from && !to) invalid('開始日または終了日を指定してください。')
  if ((from && !validDate(from)) || (to && !validDate(to))) invalid('有効な日付を指定してください。')
  if (from && to && from > to) invalid('開始日は終了日以前にしてください。')
  if ((params.has('amountMin') || params.has('amountMax')) && !minValue && !maxValue) invalid('金額を指定してください。')
  const min = minValue ? searchAmount(minValue) : ''
  const max = maxValue ? searchAmount(maxValue) : ''
  if (min && max && ledgerAmountCents(min) > ledgerAmountCents(max)) invalid('金額の下限は上限以下にしてください。')
  if ((description !== null && description !== 'contains' && description !== 'empty')
    || (description === 'contains' && !keyword) || (description !== 'contains' && params.has('keyword'))) {
    invalid('摘要のキーワード、または空欄を指定してください。')
  }
  return {
    ...(from || to ? { date: { from, to } } : {}),
    ...(min || max ? { amount: { min, max } } : {}),
    ...(description === 'empty' ? { description: { kind: 'empty' } } : {}),
    ...(description === 'contains' ? { description: { kind: 'contains', value: keyword } } : {}),
  }
}

export function ledgerSearchParams(search: LedgerSearch): URLSearchParams {
  const params = new URLSearchParams()
  if (search.date?.from) params.set('dateFrom', search.date.from)
  if (search.date?.to) params.set('dateTo', search.date.to)
  if (search.amount?.min) params.set('amountMin', search.amount.min)
  if (search.amount?.max) params.set('amountMax', search.amount.max)
  if (search.description) params.set('description', search.description.kind)
  if (search.description?.kind === 'contains') params.set('keyword', search.description.value)
  return params
}

export function hasLedgerSearch(search: LedgerSearch): boolean {
  return Boolean(search.date || search.amount || search.description)
}

export function describeLedgerSearch(search: LedgerSearch): string {
  const conditions: string[] = []
  if (search.date) {
    const { from, to } = search.date
    conditions.push('日付 ' + (from === to ? from : !to ? from + '以後' : !from ? to + '以前' : from + ' ～ ' + to))
  }
  if (search.amount) {
    const { min, max } = search.amount
    const range = min === max ? min + '円と等しい'
      : !max ? min + '円以上' : !min ? max + '円以下' : min + ' ～ ' + max + '円'
    conditions.push('金額 ' + range + '（' + ledgerAmountRule + '）')
  }
  if (search.description) conditions.push(search.description.kind === 'empty'
    ? '摘要が空欄' : '摘要に「' + search.description.value + '」を含む')
  return conditions.length ? '抽出結果（' + conditions.join('、') + '）' : '条件なし'
}

export function matchesLedgerHeader(search: LedgerSearch, row: { date: string; entry_description: string | null }): boolean {
  if (search.date?.from && row.date < search.date.from) return false
  if (search.date?.to && row.date > search.date.to) return false
  const description = row.entry_description ?? ''
  if (search.description?.kind === 'empty') return isBlankText(description)
  if (search.description?.kind === 'contains') return description.toLowerCase().includes(search.description.value.toLowerCase())
  return true
}

type AmountLine = { side: 'DEBIT' | 'CREDIT'; amount: string | number }

export function ledgerAmountMatches(amount: NonNullable<LedgerSearch['amount']>, lines: readonly AmountLine[]): boolean {
  const min = amount.min ? ledgerAmountCents(amount.min) : null
  const max = amount.max ? ledgerAmountCents(amount.max) : null
  const matches = (cents: bigint) => (min === null || cents >= min) && (max === null || cents <= max)
  let debit = BigInt(0)
  let credit = BigInt(0)
  let anyMatch = false
  for (const line of lines) {
    const cents = ledgerAmountCents(line.amount)
    if (line.side === 'DEBIT') debit += cents
    else credit += cents
    if (matches(cents)) anyMatch = true
  }
  if (debit <= BigInt(0) || debit !== credit) throw new Error('借方・貸方を含む仕訳の全明細を取得できませんでした。再取得してください。')
  return anyMatch || matches(debit)
}
