'use client'

import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle, DialogTrigger } from '@/components/ui/dialog'
import { useToast } from '@/lib/toast'

export default function FixedJournalId({ id, inputTimestamp }: { id: string | null; inputTimestamp?: string }) {
  const toast = useToast()
  if (id === null) return <span className="no-print">保存中</span>

  async function copyId(value: string) {
    try {
      await navigator.clipboard.writeText(value)
      toast.success('固定IDをコピーしました')
    } catch {
      toast.error('固定IDをコピーできませんでした。詳細のIDを選択してコピーしてください。')
    }
  }

  return <>
    <span className="no-print" onClick={event => event.stopPropagation()}
      onDoubleClick={event => event.stopPropagation()} onKeyDown={event => event.stopPropagation()}>
      <Dialog>
        <DialogTrigger asChild>
          <button type="button" className="rounded text-left underline decoration-dotted">
            固定ID <span className="font-mono">{id.slice(0, 8)}</span>
          </button>
        </DialogTrigger>
        <DialogContent className="no-print">
          <DialogHeader>
            <DialogTitle>固定ID</DialogTitle>
            <DialogDescription>帳簿や仕訳履歴で同じ仕訳を照合できます。</DialogDescription>
          </DialogHeader>
          <code className="select-all break-all">{id}</code>
          {inputTimestamp && <p>入力日時 {inputTimestamp}</p>}
          <Button type="button" variant="outline" onClick={() => void copyId(id)}>固定IDをコピー</Button>
        </DialogContent>
      </Dialog>
    </span>
    <span className="print-only text-[0.85em] leading-tight [overflow-wrap:anywhere]">固定ID {id}</span>
  </>
}
