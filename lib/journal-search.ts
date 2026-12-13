import { ValidationError } from './errors'
import { isBlankText } from './blank-text'

// 画面のURL・PDFのルート・取得処理で同じ解釈を使う。未知の値は読み取り時に捨てず、取得前の検証で理由を返す。
export type SearchParams = {
  dateFrom: string
  dateTo: string
  amountMin: string
  amountMax: string
  keyword: string
  accountId: string
  /** '' = 指定なし、'empty' = 摘要が空欄の仕訳 */
  descriptionMode: string
  /** '' = 指定なし、'none' = 伝票番号のない仕訳 */
  referenceNumber: string
  /** '' = 指定なし、'only' = 処理期限後の入力 */
  lateEntry?: string
}

export const EMPTY_SEARCH: SearchParams = {
  dateFrom: '',
  dateTo: '',
  amountMin: '',
  amountMax: '',
  keyword: '',
  accountId: '',
  descriptionMode: '',
  referenceNumber: '',
  lateEntry: '',
}

const KEYS = Object.keys(EMPTY_SEARCH) as (keyof SearchParams)[]

export function readJournalSearch(params: Pick<URLSearchParams, 'get'>): SearchParams {
  const search = { ...EMPTY_SEARCH }
  for (const key of KEYS) search[key] = params.get(key) ?? ''
  return search
}

/** 空の条件を省く。PDFのルートが空の keyword を「指定あり」と誤読しないようにする。 */
export function journalSearchUrlParams(search: SearchParams): URLSearchParams {
  const params = new URLSearchParams()
  for (const key of KEYS) {
    const value = search[key]
    if (value) params.set(key, value)
  }
  return params
}

export function assertJournalSearch(search: SearchParams): void {
  if (search.descriptionMode !== '' && search.descriptionMode !== 'empty') {
    throw new ValidationError('INVALID_JOURNAL_SEARCH', '摘要の検索方法を指定し直してください。')
  }
  if (search.descriptionMode === 'empty' && search.keyword.trim()) {
    throw new ValidationError('INVALID_JOURNAL_SEARCH', '摘要のキーワードと空欄は同時に指定できません。')
  }
  if (search.referenceNumber !== '' && search.referenceNumber !== 'none') {
    throw new ValidationError('INVALID_JOURNAL_SEARCH', '伝票番号の検索条件を指定し直してください。')
  }
  if (search.lateEntry && search.lateEntry !== 'only') {
    throw new ValidationError('INVALID_JOURNAL_SEARCH', '処理期限後の入力の検索条件を指定し直してください。')
  }
}

export function matchesJournalDescription(search: SearchParams, description: string | null): boolean {
  return search.descriptionMode !== 'empty' || isBlankText(description)
}

/** 印刷・PDFの検索条件欄に、日付・科目・金額と並べて載せる表記。 */
export function journalBlankConditionLabels(search: Pick<SearchParams, 'descriptionMode' | 'referenceNumber'>): string[] {
  const labels: string[] = []
  if (search.descriptionMode === 'empty') labels.push('摘要: 空欄')
  if (search.referenceNumber === 'none') labels.push('伝票番号なし')
  return labels
}
