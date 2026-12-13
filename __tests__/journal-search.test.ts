import { describe, expect, it } from 'vitest'
import { isBlankText } from '@/lib/blank-text'
import {
  assertJournalSearch, EMPTY_SEARCH, journalBlankConditionLabels, journalSearchUrlParams,
  matchesJournalDescription, readJournalSearch,
} from '@/lib/journal-search'
import { matchesLedgerHeader } from '@/lib/ledger-search'

describe('isBlankText', () => {
  it.each([[null], [undefined], [''], [' '], ['\t\n'], ['　'], [' 　 ']])('%j は空欄', value => {
    expect(isBlankText(value)).toBe(true)
  })
  it.each([['0'], ['a'], ['　摘要　']])('%j は空欄ではない', value => {
    expect(isBlankText(value)).toBe(false)
  })
  it('元帳の空欄検索も同じ判定を使う', () => {
    for (const description of ['', '　', ' x ']) {
      expect(matchesLedgerHeader({ description: { kind: 'empty' } }, { date: '2026-04-01', entry_description: description }))
        .toBe(isBlankText(description))
    }
  })
})

describe('仕訳帳の検索条件のURL', () => {
  it('URLのすべての条件を読み、ないものは空にする', () => {
    expect(readJournalSearch(new URLSearchParams('keyword=家賃'))).toEqual({ ...EMPTY_SEARCH, keyword: '家賃' })
    expect(readJournalSearch(new URLSearchParams('descriptionMode=empty&referenceNumber=none')))
      .toEqual({ ...EMPTY_SEARCH, descriptionMode: 'empty', referenceNumber: 'none' })
  })

  it('空の条件を省いて組み立て、読み直すと同じ条件になる', () => {
    const search = { ...EMPTY_SEARCH, dateFrom: '2026-04-01', descriptionMode: 'empty', referenceNumber: 'none' }
    const params = journalSearchUrlParams(search)
    expect(params.toString()).toBe('dateFrom=2026-04-01&descriptionMode=empty&referenceNumber=none')
    expect(readJournalSearch(params)).toEqual(search)
    expect(journalSearchUrlParams(EMPTY_SEARCH).toString()).toBe('')
    const late = readJournalSearch(new URLSearchParams('lateEntry=only'))
    expect(late.lateEntry).toBe('only')
    expect(journalSearchUrlParams(late).toString()).toBe('lateEntry=only')
    expect(() => assertJournalSearch(late)).not.toThrow()
    expect(() => assertJournalSearch({ ...late, lateEntry: 'invalid' })).toThrow('処理期限後の入力')
  })
})

describe('assertJournalSearch', () => {
  it('既存のキーワード検索、空欄、伝票番号なし、その組合せを受け付ける', () => {
    for (const search of [
      EMPTY_SEARCH,
      { ...EMPTY_SEARCH, keyword: '家賃' },
      { ...EMPTY_SEARCH, descriptionMode: 'empty' },
      { ...EMPTY_SEARCH, descriptionMode: 'empty', keyword: '　' },
      { ...EMPTY_SEARCH, keyword: '家賃', referenceNumber: 'none' },
      { ...EMPTY_SEARCH, descriptionMode: 'empty', referenceNumber: 'none' },
    ]) expect(() => assertJournalSearch(search)).not.toThrow()
  })

  it('空欄とキーワードの同時指定と未知の値を拒否する', () => {
    expect(() => assertJournalSearch({ ...EMPTY_SEARCH, descriptionMode: 'empty', keyword: '家賃' }))
      .toThrow('摘要のキーワードと空欄は同時に指定できません。')
    expect(() => assertJournalSearch({ ...EMPTY_SEARCH, descriptionMode: 'contains' })).toThrow('摘要の検索方法')
    expect(() => assertJournalSearch({ ...EMPTY_SEARCH, referenceNumber: '1' })).toThrow('伝票番号の検索条件')
  })
})

describe('matchesJournalDescription と条件の表記', () => {
  it('空欄の指定があるときだけ摘要で絞る', () => {
    expect(matchesJournalDescription(EMPTY_SEARCH, '家賃')).toBe(true)
    expect(matchesJournalDescription({ ...EMPTY_SEARCH, descriptionMode: 'empty' }, '　')).toBe(true)
    expect(matchesJournalDescription({ ...EMPTY_SEARCH, descriptionMode: 'empty' }, '家賃')).toBe(false)
  })

  it('印刷・PDFに載せる表記', () => {
    expect(journalBlankConditionLabels(EMPTY_SEARCH)).toEqual([])
    expect(journalBlankConditionLabels({ descriptionMode: 'empty', referenceNumber: 'none' }))
      .toEqual(['摘要: 空欄', '伝票番号なし'])
  })
})
