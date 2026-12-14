import { Button } from '@/components/ui/button'
import { Dialog, DialogClose, DialogContent, DialogDescription, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { formatJournalTimestamp } from '@/lib/journal-metadata'
import type { JournalAccount } from '@/lib/journal-query'
import { ledgerJournalDetails, type LedgerJournalViewState } from '@/lib/ledger-journal-view'
import { useToast } from '@/lib/toast'

type Props = {
  view: LedgerJournalViewState | null
  accounts: ReadonlyMap<string, JournalAccount>
  taxNames: ReadonlyMap<string, string>
  accountNamesNotice?: string
  onClose: () => void
  onCloseAutoFocus: (event: Event) => void
}

export default function JournalEntryViewDialog({ view, accounts, taxNames, accountNamesNotice, onClose, onCloseAutoFocus }: Props) {
  return <Dialog open={view !== null} onOpenChange={open => { if (!open) onClose() }}>
    <DialogContent className="no-print max-h-[calc(100dvh-2rem)] overflow-y-auto sm:max-w-4xl" overlayClassName="no-print"
      showCloseButton={false} onCloseAutoFocus={onCloseAutoFocus}>
      <DialogHeader>
        <DialogTitle>仕訳全体</DialogTitle>
        <DialogDescription>読み取り専用</DialogDescription>
      </DialogHeader>
      {accountNamesNotice && <p className="text-sm">{accountNamesNotice}</p>}
      {view?.status === 'loading' && <p role="status">仕訳を取得中…</p>}
      {view?.status === 'error' && <p role="alert" className="text-destructive">{view.message}</p>}
      {view?.status === 'missing' && <p role="status">{view.message}</p>}
      {view?.status === 'ready' && <JournalDetails view={view} accounts={accounts} taxNames={taxNames} />}
      <div className="flex justify-end">
        <DialogClose asChild><Button type="button" variant="outline">閉じる</Button></DialogClose>
      </div>
    </DialogContent>
  </Dialog>
}

function JournalDetails({ view, accounts, taxNames }: Pick<Props, 'accounts' | 'taxNames'> & {
  view: Extract<LedgerJournalViewState, { status: 'ready' }>
}) {
  const toast = useToast()
  const { entry, notice } = view
  const { lines, debit, credit } = ledgerJournalDetails(view, accounts, taxNames)
  const metadata = [
    ['日付', entry.date], ['伝票No', entry.reference_number ?? '—'],
    ['摘要', entry.description || '—'], ['補足', entry.supplement || '—'],
    ['入力日時', formatJournalTimestamp(entry.created_at)],
  ]

  async function copyId() {
    try {
      await navigator.clipboard.writeText(entry.id)
      toast.success('固定IDをコピーしました')
    } catch {
      toast.error('固定IDをコピーできませんでした。詳細のIDを選択してコピーしてください。')
    }
  }

  return <>
    <dl className="grid gap-x-5 gap-y-2 sm:grid-cols-2">
      {metadata.map(([label, value]) => <div key={label} className="min-w-0">
        <dt className="text-xs text-muted-foreground">{label}</dt>
        <dd className="whitespace-pre-wrap wrap-anywhere">{value}</dd>
      </div>)}
      <div className="min-w-0 sm:col-span-2">
        <dt className="text-xs text-muted-foreground">固定ID</dt>
        <dd className="flex flex-wrap items-center gap-2">
          <code className="select-all break-all">{entry.id}</code>
          <Button type="button" variant="outline" size="sm" onClick={() => void copyId()}>固定IDをコピー</Button>
        </dd>
      </div>
    </dl>
    {notice && <p role="status">{notice}</p>}
    <div className="overflow-x-auto">
      <table aria-label="仕訳の全明細" className="w-full border-collapse text-sm">
        <thead className="border-b text-left text-muted-foreground">
          <tr>
            <th scope="col" className="px-2 py-2 whitespace-nowrap">明細番号</th>
            <th scope="col" className="px-2 py-2 whitespace-nowrap">借方／貸方</th>
            <th scope="col" className="px-2 py-2">科目</th>
            <th scope="col" className="px-2 py-2 whitespace-nowrap">税区分</th>
            <th scope="col" className="px-2 py-2 text-right">金額</th>
            <th scope="col" className="px-2 py-2 whitespace-nowrap">明細摘要</th>
          </tr>
        </thead>
        <tbody>
          {lines.map(line => <tr key={line.id} className={line.selected ? 'border-b bg-accent text-accent-foreground' : 'border-b'}>
            <th scope="row" className="px-2 py-2 text-left font-normal">
              {line.number}
              {line.selected && <span className="block text-xs font-semibold">元帳で選択した明細</span>}
            </th>
            <td className="px-2 py-2 whitespace-nowrap">{line.side}</td>
            <td className="px-2 py-2 wrap-anywhere">{line.account}</td>
            <td className="px-2 py-2">{line.tax}</td>
            <td className="px-2 py-2 text-right whitespace-nowrap tabular-nums">{line.amount}</td>
            <td className="px-2 py-2 whitespace-pre-wrap wrap-anywhere">{line.description}</td>
          </tr>)}
        </tbody>
        <tfoot className="bg-muted/50 font-semibold">
          <tr>
            <th scope="row" colSpan={4} className="px-2 py-2 text-left">借方合計</th>
            <td className="px-2 py-2 text-right tabular-nums">{debit}</td><td />
          </tr>
          <tr>
            <th scope="row" colSpan={4} className="px-2 py-2 text-left">貸方合計</th>
            <td className="px-2 py-2 text-right tabular-nums">{credit}</td><td />
          </tr>
        </tfoot>
      </table>
    </div>
  </>
}
