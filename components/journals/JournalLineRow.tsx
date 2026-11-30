'use client'

import { useState, useEffect } from 'react'
import { Input } from '@/components/ui/input'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { Button } from '@/components/ui/button'
import { X } from 'lucide-react'
import { AccountWithAliases } from '@/lib/account-search'
import { TaxCode } from '@/lib/tax-codes'
import AccountCombobox from './AccountCombobox'

export type { AccountWithAliases as Account }

export type LineState = {
  side: 'DEBIT' | 'CREDIT'
  account_id: string
  amount: string
  tax_code: string
  description: string
}

type Props = {
  line: LineState
  index: number
  // 同じ側の中での位置（0始まり）。表示用。
  sideIndex?: number
  accounts: AccountWithAliases[]
  taxcodes: TaxCode[]
  onChange: (index: number, field: keyof LineState, value: string) => void
  onRemove: (index: number) => void
  canRemove: boolean
  showSubAccount?: boolean
  showTaxClass?: boolean
}

export default function JournalLineRow({
  line,
  index,
  sideIndex = 0,
  accounts,
  taxcodes,
  onChange,
  onRemove,
  canRemove,
  showSubAccount,
  showTaxClass,
}: Props) {
  const [selectedAccountId, setSelectedAccountId] = useState<string>('')
  const [selectedSubAccountId, setSelectedSubAccountId] = useState<string | null>(null)

  useEffect(() => {
    const account = accounts.find(a => a.id === line.account_id)
    if (account?.parent_id) {
      setSelectedAccountId(account.parent_id)
      setSelectedSubAccountId(account.id)
    } else {
      setSelectedAccountId(account?.id ?? '')
      setSelectedSubAccountId(null)
    }
  }, [line.account_id, accounts])

  const parentAccounts = accounts.filter(a => a.parent_id === null)
  const subAccounts = accounts.filter(a => a.parent_id === selectedAccountId)
  const hasSubAccounts = subAccounts.length > 0

  const handleAccountChange = (newAccountId: string) => {
    setSelectedAccountId(newAccountId)
    setSelectedSubAccountId(null)
    onChange(index, 'account_id', newAccountId)
  }

  const handleSubAccountChange = (newSubAccountId: string) => {
    setSelectedSubAccountId(newSubAccountId)
    onChange(index, 'account_id', newSubAccountId)
  }

  // 借方・貸方は呼び出し側の列で決まる。区分の選択欄は持たない。
  const label = line.side === 'DEBIT' ? '借方' : '貸方'
  return (
    <div className="grid grid-cols-[minmax(0,1.4fr)_minmax(0,1fr)_8rem_9rem_2rem] items-center gap-1 mb-1" role="group" aria-label={`${label}${sideIndex + 1}行目`}>
      {/* 勘定科目（親科目のみ） */}
      <div>
        <AccountCombobox
          accounts={parentAccounts}
          value={selectedAccountId}
          onChange={handleAccountChange}
        />
      </div>

      {/* 補助科目 */}
      <div>
        {showSubAccount !== false && hasSubAccounts && (
          <AccountCombobox
            accounts={subAccounts}
            value={selectedSubAccountId ?? ''}
            onChange={handleSubAccountChange}
            showCode={false}
          />
        )}
      </div>

      {/* 金額 */}
      <Input
        type="number"
        className="text-right"
        aria-label={`${label}${sideIndex + 1}行目の金額`}
        value={line.amount}
        onChange={(e) => onChange(index, 'amount', e.target.value)}
        onKeyDown={(e) => {
          if (e.key === '/' || e.key === '.') {
            e.preventDefault()
            if (line.amount) {
              onChange(index, 'amount', line.amount + '000')
            }
          }
        }}
        placeholder="0"
      />

      {/* 税区分 */}
      <div>
        {showTaxClass !== false && (
          <Select
            value={line.tax_code}
            onValueChange={(v) => onChange(index, 'tax_code', v)}
          >
            <SelectTrigger className="w-full">
              <SelectValue placeholder="税区分" />
            </SelectTrigger>
            <SelectContent>
              {taxcodes.map((t) => (
                <SelectItem key={t.id} value={t.id}>
                  {t.name}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        )}
      </div>

      {/* 削除ボタン */}
      <Button
        type="button"
        variant="ghost"
        size="icon"
        aria-label={`${label}${sideIndex + 1}行目を削除`}
        onClick={() => onRemove(index)}
        disabled={!canRemove}
      >
        <X className="h-4 w-4" />
      </Button>
    </div>
  )
}
