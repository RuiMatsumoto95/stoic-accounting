import type { CsvImportWarning } from './csv-import'

type CsvSide = '借方' | '貸方'
type OriginalNegativeAmount = { row: number; side: CsvSide; amount: number }

// null は、正数・ゼロだけの既存の取込規則をそのまま使うことを表す。
export function getSingleReversalAmount(
  debit: number,
  credit: number,
): { ok: true; amount: number | null } | { ok: false; message: string } {
  if (debit >= 0 && credit >= 0) return { ok: true, amount: null }
  if (debit > 0 || credit > 0) {
    return { ok: false, message: '単純仕訳の借方金額と貸方金額に正数と負数が混在しています' }
  }
  if (debit < 0 && credit < 0 && debit !== credit) {
    return { ok: false, message: '単純仕訳の借方と貸方の負の金額が異なります' }
  }
  return { ok: true, amount: -Math.min(debit, credit) }
}

export function getOriginalNegativeAmounts(row: number, debit: number, credit: number): OriginalNegativeAmount[] {
  const amounts: OriginalNegativeAmount[] = []
  if (debit < 0) amounts.push({ row, side: '借方', amount: debit })
  if (credit < 0) amounts.push({ row, side: '貸方', amount: credit })
  return amounts
}

export function describeNegativeAmountWarning(
  row: number,
  amounts: readonly OriginalNegativeAmount[],
  compound: boolean,
): CsvImportWarning {
  const movement = compound
    ? amounts.map(({ side }) => `${side}の負数を${side === '借方' ? '貸方' : '借方'}へ振り替えました`).join('。')
    : '負の金額のため借方と貸方を入れ替えました'
  return {
    kind: 'negative-amount',
    row,
    column: amounts.map(({ side }) => side + '金額').join('・'),
    message: `${movement}（元: ${amounts.map(({ side, amount }) => `${side} ${amount}`).join(' / ')}）`,
  }
}

export function appendNegativeAmountDescription(
  description: string,
  amounts: readonly OriginalNegativeAmount[],
): string {
  if (amounts.length === 0) return description
  const note = amounts.map(({ row, side, amount }) => `${row}行目:${side}${amount}`).join(' / ')
  return [description, `[負数変換 CSV ${note}]`].filter(Boolean).join(' ')
}
