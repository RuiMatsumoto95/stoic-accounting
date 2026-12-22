'use client'

import { useCallback, useEffect, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import PDFButton from '@/components/pdf/PDFButton'
import PrintButton from '@/components/print/PrintButton'
import TaxSummaryTable from '@/components/tax-summary/TaxSummaryTable'
import { createRequestGeneration } from '@/lib/company'
import type { FiscalPeriod } from '@/lib/fiscal-period'
import { getTaxSummaryReport, type TaxSummaryReport } from '@/lib/reports/tax-summary'
import { getAllTaxCodes } from '@/lib/tax-codes'

type Result =
  | { status: 'loading' }
  | { status: 'ready'; report: TaxSummaryReport }
  | { status: 'error'; message: string }

function rangeError(startDate: string, endDate: string): string {
  if (!startDate || !endDate) return '開始日と終了日を入力してください。'
  if (startDate > endDate) return '開始日は終了日以前の日付にしてください。'
  return ''
}

export default function TaxSummaryPanel({ period }: { period: FiscalPeriod }) {
  const [generation] = useState(createRequestGeneration)
  const [startDate, setStartDate] = useState(period.start_date)
  const [endDate, setEndDate] = useState(period.end_date)
  const [result, setResult] = useState<Result>({ status: 'loading' })
  const { id: periodId, name: periodName } = period

  const load = useCallback(async (start: string, end: string) => {
    const request = generation.next()
    let next: Result
    try {
      const taxCodes = await getAllTaxCodes()
      const report = await getTaxSummaryReport({ periodId, periodName, startDate: start, endDate: end }, taxCodes)
      next = { status: 'ready', report }
    } catch (error) {
      const reason = error instanceof Error ? error.message : ''
      next = { status: 'error', message: `消費税集計表を取得できませんでした。${reason}` }
    }
    if (generation.isCurrent(request)) setResult(next)
  }, [generation, periodId, periodName])

  useEffect(() => {
    void load(period.start_date, period.end_date)
    return generation.invalidate
  }, [load, generation, period.start_date, period.end_date])

  const inputError = rangeError(startDate, endDate)
  const report = result.status === 'ready' ? result.report : null
  const pdfHref = `/api/pdf/tax-summary?${new URLSearchParams({ periodId, startDate, endDate })}`

  function handleSearch() {
    if (inputError) return
    setResult({ status: 'loading' })
    void load(startDate, endDate)
  }

  return (
    <div className="max-w-3xl mx-auto p-6">
      {/* 印刷時のみ表示するタイトル・集計期間 */}
      <div className="print-title mb-4">
        <h2 className="text-xl font-bold">消費税集計表</h2>
        <p className="text-sm mt-1">{periodName}</p>
      </div>
      {/* 入力欄の日付は「表示」を押すまで表の金額と一致しないため、集計した範囲を出す。 */}
      {report && (
        <div className="print-only text-sm text-muted-foreground mb-4">
          集計期間：{report.startDate} 〜 {report.endDate}
        </div>
      )}

      {/* 画面表示用ヘッダー（印刷時は非表示） */}
      <div className="flex items-center justify-between mb-6 no-print">
        <h1 className="text-2xl font-bold">消費税集計表</h1>
        <div className="flex items-center gap-2">
          <PrintButton disabled={!report} />
          <PDFButton
            href={pdfHref}
            filename={`消費税集計表_${periodName}_${startDate}_${endDate}.pdf`}
            disabled={Boolean(inputError)}
          />
        </div>
      </div>

      <div className="mb-6 no-print">
        <div className="flex items-end gap-4">
          <div className="grid gap-1.5">
            <Label htmlFor="start-date">開始日</Label>
            <Input
              id="start-date"
              type="date"
              value={startDate}
              onChange={(e) => setStartDate(e.target.value)}
              className="w-40"
            />
          </div>
          <div className="grid gap-1.5">
            <Label htmlFor="end-date">終了日</Label>
            <Input
              id="end-date"
              type="date"
              value={endDate}
              onChange={(e) => setEndDate(e.target.value)}
              className="w-40"
            />
          </div>
          <Button onClick={handleSearch} disabled={Boolean(inputError)}>表示</Button>
        </div>
        {inputError && <p role="alert" className="mt-2 text-sm text-destructive">{inputError}</p>}
      </div>

      {result.status === 'error' ? (
        <p role="alert" className="text-destructive">{result.message}</p>
      ) : (
        <TaxSummaryTable
          rows={report?.rows ?? []}
          grandDebit={report?.grandDebit ?? 0}
          grandCredit={report?.grandCredit ?? 0}
          loading={!report}
        />
      )}
    </div>
  )
}
