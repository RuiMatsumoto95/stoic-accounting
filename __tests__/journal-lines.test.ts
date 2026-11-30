import { describe, expect, it } from 'vitest'
import { orderForSave, sideTotals, splitBySide, validateSideLines, type SideLine } from '../lib/journal-lines'

const line = (side: SideLine['side'], account_id: string, amount: string): SideLine => ({ side, account_id, amount, tax_code: '' })

describe('splitBySide / orderForSave', () => {
  it('各側の中の順序を保ち、保存時は借方を先に並べる', () => {
    const lines = [line('CREDIT', 'c1', '30'), line('DEBIT', 'd1', '10'), line('CREDIT', 'c2', '70'), line('DEBIT', 'd2', '90')]
    expect(splitBySide(lines).debit.map(l => l.account_id)).toEqual(['d1', 'd2'])
    expect(splitBySide(lines).credit.map(l => l.account_id)).toEqual(['c1', 'c2'])
    expect(orderForSave(lines).map(l => l.account_id)).toEqual(['d1', 'd2', 'c1', 'c2'])
  })
})

describe('sideTotals', () => {
  it('小数第2位までを誤差なく合計し、読めない欄は0として扱う', () => {
    expect(sideTotals([line('DEBIT', 'a', '0.1'), line('DEBIT', 'b', '0.2'), line('CREDIT', 'c', '0.30'), line('CREDIT', 'd', 'abc')]))
      .toEqual({ debit: 0.3, credit: 0.3 })
  })
})

describe('validateSideLines', () => {
  it('貸借が一致する複合仕訳は通す', () => {
    expect(validateSideLines([line('DEBIT', 'd1', '29709'), line('CREDIT', 'c1', '99030'), line('DEBIT', 'd2', '69321')])).toBeNull()
  })
  it('借方・貸方の各1明細以上を求める', () => {
    expect(validateSideLines([line('DEBIT', 'd', '1')])).toContain('貸方')
    expect(validateSideLines([line('CREDIT', 'c', '1')])).toContain('借方')
  })
  it('科目未選択・金額未入力・不正な金額の行を示す', () => {
    expect(validateSideLines([line('DEBIT', 'd', '1'), line('DEBIT', '', '1'), line('CREDIT', 'c', '2')])).toContain('借方2行目の科目')
    expect(validateSideLines([line('DEBIT', 'd', '1'), line('CREDIT', 'c', '')])).toContain('貸方1行目の金額を入力')
    expect(validateSideLines([line('DEBIT', 'd', '1.234'), line('CREDIT', 'c', '1')])).toContain('小数第2位')
    expect(validateSideLines([line('DEBIT', 'd', '0'), line('CREDIT', 'c', '0')])).toContain('正の数')
  })
  it('貸借が一致しなければ拒否する', () => {
    expect(validateSideLines([line('DEBIT', 'd', '100'), line('CREDIT', 'c1', '60'), line('CREDIT', 'c2', '30')])).toContain('一致していません')
  })
})
