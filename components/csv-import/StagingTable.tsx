import { Fragment } from 'react'
import { supabase } from '@/lib/supabase'
import { useCompany } from '@/contexts/CompanyContext'
import { assertActiveCompany } from '@/lib/company-guard'
import { Button } from '@/components/ui/button'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table'
import type { StagingRow } from '@/lib/csv-import'
import type { StagingEntry } from '@/lib/csv-import-groups'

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
  entries: StagingEntry[]
  accounts: Account[]
  taxCodes: TaxCode[]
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

export default function StagingTable({ entries, accounts, taxCodes, onWrite, onError }: Props) {
  const company = useCompany()
  if (entries.length === 0) {
    return <p className="text-sm text-muted-foreground">インポートデータがありません</p>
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

  const parentAccounts = accounts.filter(account => account.parent_id === null)

  const persist = (write: () => PromiseLike<{ error: unknown }>, failureMessage: string) => {
    if (!canWrite()) return
    onWrite(async () => {
      try {
        const { error } = await write()
        if (error) throw error
      } catch (error) {
        console.error(error)
        onError(failureMessage)
      }
    })
  }

  const updateRow = (id: string, values: Partial<StagingRow>, failureMessage: string) =>
    persist(() => supabase.from('import_staging')
      .update(values)
      .eq('company_id', company.id)
      .eq('is_processed', false)
      .eq('id', id), failureMessage)

  const handleDelete = (entry: StagingEntry) => {
    persist(() => {
      const query = supabase.from('import_staging').delete()
        .eq('company_id', company.id)
        .eq('is_processed', false)
      return entry.groupId === null ? query.eq('id', entry.rows[0].id) : query.eq('entry_group_id', entry.groupId)
    }, entry.groupId === null ? '行の削除に失敗しました' : '複合仕訳の削除に失敗しました')
  }

  const renderSide = (row: StagingRow, side: keyof typeof SIDES, compound: boolean) => {
    const fields = SIDES[side]
    const amount = row[fields.amount] ?? 0
    if (compound && amount <= 0) return <TableCell colSpan={4} />

    const parentId = row[fields.account]
    const subAccounts = parentId ? accounts.filter(account => account.parent_id === parentId) : []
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
          {subAccounts.length > 0 && (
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
        <TableCell className="text-right">{amount !== 0 ? amount.toLocaleString() : ''}</TableCell>
      </>
    )
  }

  return (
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
        {entries.map(entry => {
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
                      仕訳ごと削除（{entry.rows.length}行）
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
                        削除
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
}
