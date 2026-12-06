import { Fragment, memo, useMemo, useRef, useState } from 'react'
import { supabase } from '@/lib/supabase'
import { useCompany } from '@/contexts/CompanyContext'
import { assertActiveCompany } from '@/lib/company-guard'
import { Button } from '@/components/ui/button'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table'
import type { StagingRow } from '@/lib/csv-import'
import { getStagingPage, type StagingEntry } from '@/lib/csv-import-groups'
import { excludeCsvImportEntry } from '@/lib/csv-import-batches'
import { isAppError } from '@/lib/errors'

type Account = {
  id: string
  code: string
  name: string
  parent_id: string | null
}

type TaxCode = {
  id: string
  name: string
  short_name: string | null
}

type Props = {
  batchId: string
  entries: StagingEntry[]
  accounts: Account[]
  taxCodes: TaxCode[]
  editsDisabled: boolean
  onWrite: (write: () => Promise<void>) => void
  onError: (message: string) => void
}

const SIDES = {
  借方: { account: 'predicted_account_id', subAccount: 'debit_sub_account_id', tax: 'debit_tax_code_id', amount: 'raw_debit_amount' },
  貸方: { account: 'counter_account_id', subAccount: 'credit_sub_account_id', tax: 'credit_tax_code_id', amount: 'raw_credit_amount' },
} as const

function formatDate(raw: string | null): string {
  return raw?.replace(/-/g, '/') ?? ''
}

const selectClass = 'block border rounded px-2 py-1 text-sm bg-background'

export default memo(function StagingTable({ batchId, entries, accounts, taxCodes, editsDisabled, onWrite, onError }: Props) {
  const company = useCompany()
  const [page, setPage] = useState(0)
  const [needsReviewOnly, setNeedsReviewOnly] = useState(false)
  const table = useRef<HTMLFieldSetElement>(null)
  const visible = useMemo(() => getStagingPage(entries, page, needsReviewOnly), [entries, page, needsReviewOnly])
  const { parentAccounts, subAccountsByParent } = useMemo(() => {
    const parentAccounts: Account[] = []
    const subAccountsByParent = new Map<string, Account[]>()
    for (const account of accounts) {
      if (account.parent_id === null) {
        parentAccounts.push(account)
      } else {
        const subAccounts = subAccountsByParent.get(account.parent_id)
        if (subAccounts) subAccounts.push(account)
        else subAccountsByParent.set(account.parent_id, [account])
      }
    }
    return { parentAccounts, subAccountsByParent }
  }, [accounts])
  if (page !== visible.page) setPage(visible.page)

  if (entries.length === 0) {
    return <p className="text-sm text-muted-foreground">インポートデータがありません</p>
  }

  const blurAmountInput = () => {
    // ボタンにフォーカスを移さないブラウザーでも、行のアンマウント前に onBlur で保存する。
    const active = table.current?.ownerDocument.activeElement
    if (active && active instanceof HTMLInputElement && table.current?.contains(active)) active.blur()
  }

  const goToPage = (nextPage: number) => {
    blurAmountInput()
    setPage(nextPage)
  }

  const canWrite = () => {
    try {
      assertActiveCompany(company.id)
      return true
    } catch (error) {
      onError(error instanceof Error ? error.message : '会社を確認してください')
      return false
    }
  }

  const persist = (write: () => Promise<void>, failureMessage: string) => {
    if (!canWrite()) return
    onWrite(async () => {
      try {
        await write()
      } catch (error) {
        onError(isAppError(error) ? error.message : failureMessage)
      }
    })
  }

  const updateRow = (id: string, values: Partial<Omit<StagingRow, 'raw_debit_amount' | 'raw_credit_amount'>> & {
    raw_debit_amount?: string; raw_credit_amount?: string
  }, failureMessage: string) => persist(async () => {
    const { data, error } = await supabase.from('import_staging').update(values)
      .eq('company_id', company.id).eq('csv_import_batch_id', batchId).not('is_processed', 'is', true)
      .eq('id', id).select('id')
    if (error || !data || data.length !== 1) throw new Error(failureMessage)
  }, failureMessage)

  const handleDelete = (entry: StagingEntry) => {
    persist(() => excludeCsvImportEntry(company.id, batchId, entry.rows[0].id), '仕訳の除外に失敗しました')
  }

  const renderSide = (row: StagingRow, side: keyof typeof SIDES, compound: boolean) => {
    const fields = SIDES[side]
    const amount = row[fields.amount] ?? 0
    if (compound && amount <= 0) return <TableCell colSpan={4} />

    const parentId = row[fields.account]
    const subAccounts = parentId ? subAccountsByParent.get(parentId) : undefined
    return (
      <>
        <TableCell>
          <select
            aria-label={side + '科目'}
            className={selectClass + ' w-36'}
            value={parentId ?? ''}
            onChange={event => updateRow(row.id, {
              [fields.account]: event.target.value || null,
              [fields.subAccount]: null,
            }, '科目の更新に失敗しました')}
          >
            <option value="">科目を選択</option>
            {parentAccounts.map(account => (
              <option key={account.id} value={account.id}>{account.code}：{account.name}</option>
            ))}
          </select>
        </TableCell>
        <TableCell>
          {subAccounts && (
            <select
              aria-label={side + '補助科目'}
              className={selectClass + ' w-28'}
              value={row[fields.subAccount] ?? ''}
              onChange={event => updateRow(row.id, {
                [fields.subAccount]: event.target.value || null,
              }, '補助科目の更新に失敗しました')}
            >
              <option value="">なし</option>
              {subAccounts.map(account => <option key={account.id} value={account.id}>{account.name}</option>)}
            </select>
          )}
        </TableCell>
        <TableCell>
          <select
            aria-label={side + '税区分'}
            className={selectClass + ' w-28'}
            value={row[fields.tax] ?? ''}
            onChange={event => updateRow(row.id, {
              [fields.tax]: event.target.value || null,
            }, '税区分の更新に失敗しました')}
          >
            <option value="">なし</option>
            {taxCodes.map(tax => <option key={tax.id} value={tax.id}>{tax.short_name ?? tax.name}</option>)}
          </select>
        </TableCell>
        <TableCell className="text-right">
          <input key={`${row.id}-${amount}`} aria-label={side + '金額'} inputMode="decimal"
            className={selectClass + ' w-28 text-right'} defaultValue={amount === 0 ? '' : String(amount)}
            onBlur={event => {
              const value = event.currentTarget.value.trim().replace(/,/g, '') || '0'
              if (!/^\d{1,13}(?:\.\d{1,2})?$/.test(value) || (compound && Number(value) === 0)) {
                event.currentTarget.value = amount === 0 ? '' : String(amount)
                onError(compound ? '金額は小数第2位までの正の数を入力してください' : '金額は小数第2位までの0以上の数を入力してください')
                return
              }
              if (Number(value) !== amount) updateRow(row.id, { [fields.amount]: value }, '金額の更新に失敗しました')
            }} />
        </TableCell>
      </>
    )
  }

  const renderTable = () => (
    <Table>
      <TableHeader>
        <TableRow>
          <TableHead>日付</TableHead>
          <TableHead>摘要</TableHead>
          <TableHead>借方科目</TableHead>
          <TableHead>借方補助</TableHead>
          <TableHead>借方税区分</TableHead>
          <TableHead className="text-right">借方金額</TableHead>
          <TableHead>貸方科目</TableHead>
          <TableHead>貸方補助</TableHead>
          <TableHead>貸方税区分</TableHead>
          <TableHead className="text-right">貸方金額</TableHead>
          <TableHead><span className="sr-only">操作</span></TableHead>
        </TableRow>
      </TableHeader>
      <TableBody>
        {visible.entries.map(entry => {
          const compound = entry.groupId !== null
          const first = entry.rows[0]
          // DBの btrim と同じく半角空白だけの摘要を除外し、最初に現れた値を表示する。
          const summary = compound
            ? entry.rows.find(row => row.raw_description && /[^ ]/.test(row.raw_description))?.raw_description
            : null
          return (
            <Fragment key={compound ? 'group:' + entry.groupId : first.id}>
              {compound && (
                <TableRow className="border-t-2 bg-muted/50">
                  <TableCell colSpan={10} className="whitespace-normal">
                    <div className="flex flex-wrap items-baseline gap-x-3 gap-y-1">
                      <span className="font-semibold">複合仕訳（{entry.rows.length}明細）</span>
                      <span>{formatDate(first.raw_date)}</span>
                      {summary && <span>{summary}</span>}
                    </div>
                  </TableCell>
                  <TableCell>
                    <Button variant="ghost" size="sm" onClick={() => handleDelete(entry)} className="text-destructive">
                      仕訳ごと除外（{entry.rows.length}行）
                    </Button>
                  </TableCell>
                </TableRow>
              )}
              {entry.rows.map(row => (
                <TableRow key={row.id} className={row.parse_warnings?.length ? 'bg-amber-50' : undefined}>
                  <TableCell>{compound ? '' : formatDate(row.raw_date)}</TableCell>
                  <TableCell className="max-w-[12rem]">
                    <div className="truncate">{row.raw_description}</div>
                    {Boolean(row.parse_warnings?.length) && (
                      <div className="mt-0.5 whitespace-normal text-xs text-amber-700">
                        {row.parse_warnings?.join(' / ')}
                      </div>
                    )}
                  </TableCell>
                  {renderSide(row, '借方', compound)}
                  {renderSide(row, '貸方', compound)}
                  <TableCell>
                    {!compound && (
                      <Button variant="ghost" size="sm" onClick={() => handleDelete(entry)} className="text-destructive">
                        除外
                      </Button>
                    )}
                  </TableCell>
                </TableRow>
              ))}
            </Fragment>
          )
        })}
      </TableBody>
    </Table>
  )

  return (
    <div className="space-y-2">
      <div className="flex flex-wrap items-center gap-x-4 gap-y-2 text-sm">
        <label className="flex items-center gap-2">
          <input type="checkbox" checked={needsReviewOnly} onChange={event => {
            blurAmountInput()
            setNeedsReviewOnly(event.currentTarget.checked)
            setPage(0)
          }} />
          要確認のみ
        </label>
        {visible.total > 0 && (
          <nav aria-label="確認一覧のページ" className="flex flex-wrap items-center gap-2">
            <Button type="button" variant="outline" size="sm" aria-label="最初のページ" disabled={visible.page === 0} onClick={() => goToPage(0)}>«</Button>
            <Button type="button" variant="outline" size="sm" aria-label="前のページ" disabled={visible.page === 0} onClick={() => goToPage(visible.page - 1)}>‹</Button>
            <span aria-live="polite">{visible.start + 1}〜{visible.end}件目 / 全{visible.total}件</span>
            <Button type="button" variant="outline" size="sm" aria-label="次のページ" disabled={visible.page === visible.pageCount - 1} onClick={() => goToPage(visible.page + 1)}>›</Button>
            <Button type="button" variant="outline" size="sm" aria-label="最後のページ" disabled={visible.page === visible.pageCount - 1} onClick={() => goToPage(visible.pageCount - 1)}>»</Button>
          </nav>
        )}
      </div>
      {visible.total === 0 ? <p role="status" className="text-sm text-muted-foreground">要確認の仕訳はありません。</p>
        : <fieldset ref={table} disabled={editsDisabled} className="min-w-0">{renderTable()}</fieldset>}
    </div>
  )
})
