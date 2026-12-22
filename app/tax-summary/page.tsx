'use client'

import TaxSummaryPanel from '@/components/tax-summary/TaxSummaryPanel'
import { useCurrentPeriod } from '@/contexts/FiscalPeriodContext'

export default function TaxSummaryPage() {
  const { period } = useCurrentPeriod()

  if (!period) {
    return (
      <div className="max-w-3xl mx-auto p-6">
        <h1 className="text-2xl font-bold mb-6">消費税集計表</h1>
        <p className="text-muted-foreground text-sm">
          当期を読み込んでいます。表示が変わらない場合は、設定で会計期間を確認してください。
        </p>
      </div>
    )
  }

  // 期や期の日付が変わったら作り直し、前の期の入力範囲と集計結果を残さない。
  return <TaxSummaryPanel key={`${period.id}:${period.start_date}:${period.end_date}`} period={period} />
}
