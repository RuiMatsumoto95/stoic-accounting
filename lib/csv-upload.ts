import Papa from 'papaparse'
import { parseCsvFile, type CsvImportWarning, type ParsedStagingRow } from './csv-import'
import { parseYayoiCsvFile } from './csv-import-yayoi'
import { countStagingEntries } from './csv-import-groups'
import { startCsvImportMeasure } from './csv-import-performance'
import { prepareCsvImportUpload, type CsvStagingTarget } from './csv-import-upload'
import { ValidationError } from './errors'

export type CsvFormat = 'custom' | 'yayoi'

export function formatCsvImportSuccess(rows: readonly ParsedStagingRow[], warnings: readonly CsvImportWarning[]): string {
  const convertedRows = new Set(warnings.filter(warning => warning.kind === 'negative-amount').map(warning => warning.row))
  const message = `${countStagingEntries(rows)}件の仕訳（${rows.length}行）を取り込みました`
  return convertedRows.size > 0 ? `${message}（負数を変換したCSV行 ${convertedRows.size}行）` : message
}

export function summarizeCsvImportWarnings(warnings: readonly CsvImportWarning[]) {
  const counts = { 負数変換: 0, 未対応フラグのスキップ: 0, 税区分: 0, その他: 0 }
  for (const warning of warnings) {
    if (warning.kind === 'negative-amount') counts.負数変換++
    else if (warning.kind === 'unsupported-flag') counts.未対応フラグのスキップ++
    else if (warning.column?.endsWith('税区分') || /^(税区分|外税・別記)/.test(warning.message)) counts.税区分++
    else counts.その他++
  }
  return Object.entries(counts).filter(([, count]) => count > 0)
}

/**
 * バイト列を文字列にする。UTF-8 として厳密に読めなければ Shift-JIS（Windows-31J）として読み直す。
 * 弥生の出力 CSV や、日本語環境の Excel で保存した CSV は Shift-JIS のことが多い。UTF-8 の BOM は取り除かれる。
 */
export function decodeCsvText(input: ArrayBuffer | Uint8Array): { text: string; encoding: 'utf-8' | 'shift_jis' } {
  const bytes = input instanceof Uint8Array ? input : new Uint8Array(input)
  try {
    return { text: new TextDecoder('utf-8', { fatal: true }).decode(bytes), encoding: 'utf-8' }
  } catch {
    return { text: new TextDecoder('shift_jis').decode(bytes), encoding: 'shift_jis' }
  }
}

export function parseCsvRecords(text: string): { rows: string[][]; sourceRows: number[] } {
  const rows: string[][] = []
  const sourceRows: number[] = []
  let cursor = 0
  let line = 1
  Papa.parse<string[]>(text, {
    header: false,
    skipEmptyLines: true,
    step({ data, meta, errors }) {
      // カーソルの差分には、直前に読み飛ばした空行と現在のレコードが含まれる。
      const consumed = text.slice(cursor, meta.cursor)
      const leadingEmptyRows = consumed.match(/^(?:(?:""[^\S\r\n]*)?(?:\r\n|\r|\n))+/)?.[0]
      const sourceRow = line + (leadingEmptyRows?.match(/\r\n|\r|\n/g)?.length ?? 0)
      if (errors.some(error => error.type === 'Quotes')) {
        throw new ValidationError('INVALID_CSV_QUOTES', `${sourceRow}行目の引用符の形式を確認してください。`)
      }
      rows.push(data)
      sourceRows.push(sourceRow)
      line += consumed.match(/\r\n|\r|\n/g)?.length ?? 0
      cursor = meta.cursor
    },
  })
  return { rows, sourceRows }
}

// 弥生の識別フラグ（2000・2111・2110 など）は 4 桁の数字
const YAYOI_FLAG = /^\d{4}$/

/**
 * パース済みの行から、パーサーに渡すデータ行を取り出す。
 * ・独自形式: 先頭行を見出し行として捨てる（従来どおり）
 * ・弥生形式: 見出し行なしで出力されるため、先頭行も仕訳として扱う。
 *   先頭行の識別フラグが 4 桁の数字でなければ、見出し行付きのファイルとみなしてエラーにする
 *   （黙って捨てると、仕訳の欠落と見分けがつかないため）
 */
export function prepareCsvRows(
  format: CsvFormat,
  rows: string[][]
): { ok: true; rows: string[][] } | { ok: false; message: string } {
  if (format === 'custom') return { ok: true, rows: rows.slice(1) }
  if (rows.length === 0) return { ok: true, rows: [] }

  const first = (rows[0][0] ?? '').trim()
  if (!YAYOI_FLAG.test(first)) {
    const shown = first.length > 20 ? `${first.slice(0, 20)}…` : first
    return {
      ok: false,
      message:
        `弥生形式のCSVは見出し行なしで出力されます。1行目の先頭の値「${shown}」が識別フラグ（4桁の数字）ではないため、` +
        '見出し行付きのファイルは取り込めません。見出し行を削除するか、形式の選択を確認してください。',
    }
  }
  return { ok: true, rows }
}

export async function prepareCsvStaging(
  format: CsvFormat,
  dataRows: string[][],
  target: CsvStagingTarget,
  sourceRows?: readonly number[],
) {
  const finishParse = startCsvImportMeasure('parse-and-match')
  let result
  try {
    result = format === 'yayoi'
      ? await parseYayoiCsvFile(dataRows, 1, target.companyId, undefined, sourceRows)
      : await parseCsvFile(dataRows, target.companyId, sourceRows)
  } finally {
    finishParse()
  }

  const skippedRows = result.warnings.filter(warning => warning.kind === 'unsupported-flag').map(warning => warning.row)
  const upload = result.errors.length === 0 && result.rows.length > 0
    ? prepareCsvImportUpload(result.rows, target, dataRows.length, skippedRows)
    : null
  return { ...result, upload }
}
