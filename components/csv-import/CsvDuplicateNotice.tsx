import { Button } from '@/components/ui/button'
import { formatJournalTimestamp } from '@/lib/journal-metadata'
import type { CsvImportDuplicate } from '@/lib/csv-import-batches'

export default function CsvDuplicateNotice({ duplicate, periodLabel, onConfirm, onCancel }: {
  duplicate: CsvImportDuplicate
  periodLabel: string
  onConfirm: () => void
  onCancel: () => void
}) {
  return <div role="alert" className="space-y-2 rounded border border-amber-300 p-3 text-sm">
    <p className="font-medium">同じファイルの取込があります。再取込すると別の仕訳として登録されます。</p>
    <p>前回の読込 {formatJournalTimestamp(duplicate.loaded_at)} ／ {periodLabel} ／ 元CSV {duplicate.source_row_count}行 ／ 本登録 {duplicate.registered_entry_count}件</p>
    <div className="flex flex-wrap gap-2">
      <Button type="button" size="sm" onClick={onConfirm}>再取込を確認する</Button>
      <Button type="button" size="sm" variant="outline" onClick={onCancel}>キャンセル</Button>
    </div>
  </div>
}
