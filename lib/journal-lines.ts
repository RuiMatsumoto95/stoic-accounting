// 複合仕訳の編集（上部フォーム・一覧内の行編集）で共有する、借方・貸方ごとの明細の変換と入力チェック。
// 最終判定は DB の RPC が行う。ここは即時にフィードバックするための検査で、Supabase には依存しない。
export type Side = 'DEBIT' | 'CREDIT'

export type SideLine = {
  side: Side
  account_id: string
  amount: string
  tax_code: string
}

const SIDE_LABEL: Record<Side, string> = { DEBIT: '借方', CREDIT: '貸方' }

/** 明細を借方・貸方に分ける。各側の中の順序は入力順（行番号順）を保つ。 */
export function splitBySide<T extends { side: Side }>(lines: T[]): { debit: T[]; credit: T[] } {
  return {
    debit: lines.filter(line => line.side === 'DEBIT'),
    credit: lines.filter(line => line.side === 'CREDIT'),
  }
}

/** 一覧と同じく借方を先、貸方を後にそろえた保存用の並び。 */
export function orderForSave<T extends { side: Side }>(lines: T[]): T[] {
  const { debit, credit } = splitBySide(lines)
  return [...debit, ...credit]
}

function toMinorUnits(text: string): number | null {
  const trimmed = text.trim()
  if (!/^[0-9]{1,13}(\.[0-9]{1,2})?$/.test(trimmed)) return null
  return Math.round(Number(trimmed) * 100)
}

/** 側ごとの合計（円）。数値として読めない欄は0として扱う。 */
export function sideTotals(lines: Pick<SideLine, 'side' | 'amount'>[]): { debit: number; credit: number } {
  let debit = 0
  let credit = 0
  for (const line of lines) {
    const minor = toMinorUnits(line.amount)
    if (minor === null) continue
    if (line.side === 'DEBIT') debit += minor
    else credit += minor
  }
  return { debit: debit / 100, credit: credit / 100 }
}

/**
 * 借方・貸方の各1明細以上、科目、金額、貸借一致を確認し、最初の問題の理由を返す。問題がなければ null。
 */
export function validateSideLines(lines: SideLine[]): string | null {
  const { debit, credit } = splitBySide(lines)
  if (debit.length === 0) return '借方の明細が1行以上必要です。'
  if (credit.length === 0) return '貸方の明細が1行以上必要です。'
  for (const side of ['DEBIT', 'CREDIT'] as const) {
    const sideLines = side === 'DEBIT' ? debit : credit
    for (let i = 0; i < sideLines.length; i++) {
      const line = sideLines[i]
      const label = `${SIDE_LABEL[side]}${i + 1}行目`
      if (!line.account_id) return `${label}の科目を選択してください。`
      if (!line.amount.trim()) return `${label}の金額を入力してください。`
      const minor = toMinorUnits(line.amount)
      if (minor === null || minor <= 0) return `${label}の金額は小数第2位までの正の数で入力してください。`
    }
  }
  const totals = sideTotals(lines)
  if (Math.round(totals.debit * 100) !== Math.round(totals.credit * 100)) return '借方合計と貸方合計が一致していません。'
  return null
}
