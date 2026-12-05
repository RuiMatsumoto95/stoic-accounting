'use client'

import { useCallback, useEffect, useState } from 'react'
import Link from 'next/link'
import { Button } from '@/components/ui/button'
import { createRequestGeneration } from '@/lib/company'
import { assertActiveCompany } from '@/lib/company-guard'
import { downloadCsv } from '@/lib/csv-export'
import { readCsvImportResultRows, type CsvImportBatch, type CsvImportResultRow } from '@/lib/csv-import-batches'
import { buildCsvImportReconciliation, CSV_IMPORT_REJECTION_NOTE, csvImportOutcome, csvImportResultAmounts, csvImportResultCounts } from '@/lib/csv-import-output'
import { formatJournalTimestamp } from '@/lib/journal-metadata'

const PAGE_SIZE = 50

export default function CsvImportResult({ batch, companyName, periodName }: {
  batch: CsvImportBatch; companyName: string; periodName: string
}) {
  const [generation] = useState(createRequestGeneration)
  const [rows, setRows] = useState<CsvImportResultRow[] | null>(null)
  const [readError, setReadError] = useState(false)
  const [exportError, setExportError] = useState(false)
  const [page, setPage] = useState(0)

  const load = useCallback(async () => {
    const request = generation.next()
    setRows(null)
    setReadError(false)
    setExportError(false)
    setPage(0)
    try {
      const result = await readCsvImportResultRows(batch)
      if (generation.isCurrent(request)) setRows(result)
    } catch {
      if (generation.isCurrent(request)) setReadError(true)
    }
  }, [batch, generation])

  useEffect(() => {
    void load()
    return generation.invalidate
  }, [load, generation])

  function exportResult() {
    if (!rows || readError) return
    setExportError(false)
    try {
      assertActiveCompany(batch.company_id)
      downloadCsv(buildCsvImportReconciliation(batch, rows, { companyName, periodName }), `csv_import_${batch.id}.csv`)
    } catch {
      setExportError(true)
    }
  }

  return <div className="space-y-4">
    <div className="space-y-1 text-sm">
      <p>{companyName} ／ {periodName} ／ {batch.legacy ? '取込元不明（既存）' : batch.is_reimport ? '再取込' : '初回取込'}</p>
      <p>本登録 {formatJournalTimestamp(batch.committed_at)}</p>
      <p className="break-all">取込バッチID <code>{batch.id}</code></p>
      {batch.reimport_of_batch_id && <p className="break-all">再取込元 <code>{batch.reimport_of_batch_id}</code></p>}
    </div>
    <dl className="grid grid-cols-2 gap-2 text-sm sm:grid-cols-3">
      {csvImportResultCounts(batch).map(([label, value]) => <div key={label} className="rounded border p-2">
        <dt className="text-muted-foreground">{label}</dt><dd className="font-semibold tabular-nums">{value}</dd>
      </div>)}
    </dl>
    <p className="text-sm text-muted-foreground">{CSV_IMPORT_REJECTION_NOTE}</p>
    <div className="overflow-x-auto">
      <table className="w-full text-sm">
        <thead><tr className="border-b"><th scope="col" className="text-left">貸借合計</th><th scope="col" className="text-right">借方</th><th scope="col" className="text-right">貸方</th></tr></thead>
        <tbody>{csvImportResultAmounts(batch).map(([label, debit, credit]) => <tr key={label} className="border-b">
          <th scope="row" className="py-1 text-left font-normal">{label}</th><td className="text-right tabular-nums">{debit}</td><td className="text-right tabular-nums">{credit}</td>
        </tr>)}</tbody>
      </table>
    </div>
    <div className="flex flex-wrap items-center gap-3 text-sm">
      <Button type="button" variant="outline" onClick={exportResult} disabled={rows === null}>照合CSVを出力</Button>
      {rows === null && !readError && <p role="status">照合明細を取得中です</p>}
      {readError && <><p role="alert" className="text-destructive">照合明細を取得できませんでした。</p>
        <Button type="button" variant="outline" onClick={load}>照合明細を再取得</Button></>}
      {exportError && <p role="alert" className="text-destructive">照合CSVを出力できませんでした。</p>}
    </div>
    {rows && (rows.length === 0 ? <p className="text-sm">照合明細は0件です。</p> : <div className="space-y-2">
      <div className="overflow-x-auto">
        <table className="w-full text-left text-sm">
          <thead><tr className="border-b">
            {['元CSV行', '中間行ID', '仕訳の固定ID', '日付', '借方金額', '貸方金額', '結果'].map(label => <th key={label} scope="col" className="p-1">{label}</th>)}
          </tr></thead>
          <tbody>{rows.slice(page * PAGE_SIZE, (page + 1) * PAGE_SIZE).map(row => {
            const [outcome, reason] = csvImportOutcome(row)
            return <tr key={row.id} className="border-b">
              <td className="p-1">{row.source_row ?? '不明'}</td><td className="break-all p-1">{row.staging_id}</td>
              <td className="break-all p-1">{row.entry_id && <Link className="underline" href={`/journal-history?entryId=${encodeURIComponent(row.entry_id)}`}>{row.entry_id}</Link>}</td>
              <td className="p-1">{row.entry_date}</td><td className="p-1 text-right tabular-nums">{row.debit_amount}</td>
              <td className="p-1 text-right tabular-nums">{row.credit_amount}</td><td className="p-1">{outcome}{reason && `（${reason}）`}</td>
            </tr>
          })}</tbody>
        </table>
      </div>
      <div className="flex flex-wrap items-center gap-2 text-sm">
        <Button type="button" variant="outline" size="sm" disabled={page === 0} onClick={() => setPage(page - 1)}>前へ</Button>
        <span>{page * PAGE_SIZE + 1}〜{Math.min((page + 1) * PAGE_SIZE, rows.length)} / {rows.length}行</span>
        <Button type="button" variant="outline" size="sm" disabled={(page + 1) * PAGE_SIZE >= rows.length} onClick={() => setPage(page + 1)}>次へ</Button>
      </div>
    </div>)}
  </div>
}
