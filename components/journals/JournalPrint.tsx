'use client'

import { useEffect, useState } from 'react'
import { flushSync } from 'react-dom'
import type { JournalEntryWithLines } from './JournalForm'
import { expandEntry } from '@/lib/journal-paging'
import { formatJournalTimestamp } from '@/lib/journal-metadata'
import { journalDeadlineLabels } from '@/lib/journal-late-entry'
import { journalAccountName, type JournalAccount } from '@/lib/journal-query'
import type { TaxCode } from '@/lib/tax-codes'
import styles from './journal-print.module.css'

type PrintData = {
  entries: JournalEntryWithLines[]
  accounts: JournalAccount[]
  conditions: string
}

export function JournalPrintContent({ data, periodName, taxCodes }: {
  data: PrintData | null
  periodName: string
  taxCodes: TaxCode[]
}) {
  if (!data) return <p>仕訳の検索結果を取得できていません。画面で再取得してから印刷してください。</p>

  const accounts = new Map(data.accounts.map(account => [account.id, account]))
  const taxes = new Map(taxCodes.map(tax => [tax.id, tax.short_name || tax.name]))
  return (
    <>
      <h2 className="mb-2 text-xl font-bold">仕訳日記帳</h2>
      {periodName && <p className="mb-2">{periodName}</p>}
      {data.conditions && <p className={styles.conditions}>{data.conditions}</p>}
      {data.entries.length === 0 ? <p>該当する仕訳はありません。</p> : (
        <table className={styles.table} aria-label="仕訳日記帳の全明細">
          <thead>
            <tr>
              <th scope="col" className={styles.date}>日付</th>
              <th scope="col" className={styles.reference}>伝票No</th>
              <th scope="col" className={styles.account}>借方科目</th>
              <th scope="col" className={styles.amount}>借方金額</th>
              <th scope="col" className={styles.account}>貸方科目</th>
              <th scope="col" className={styles.amount}>貸方金額</th>
              <th scope="col">摘要</th>
            </tr>
          </thead>
          <tbody>
            {data.entries.flatMap(entry => expandEntry(entry).map(({ isFirstRow, rowIndex, debitLine, creditLine }) => (
              <tr key={`${entry.id}-${rowIndex}`}>
                <td>{isFirstRow ? entry.date.replaceAll('-', '/') : ''}</td>
                <td>{isFirstRow ? entry.reference_number : ''}</td>
                {[debitLine, creditLine].map((line, index) => (
                  <JournalPrintLine key={index} line={line} accounts={accounts} taxes={taxes} />
                ))}
                <td>
                  {isFirstRow && <div>{entry.is_opening_balance && '[期首] '}{entry.description}</div>}
                  <div className={styles.metadata}>固定ID {entry.id}</div>
                  {isFirstRow && <div className={styles.metadata}>入力日時 {formatJournalTimestamp(entry.created_at)}</div>}
                  {isFirstRow && entry.deadlineEvidence && journalDeadlineLabels(entry.deadlineEvidence).map(label => (
                    <div key={label} className={styles.metadata}>{label}</div>
                  ))}
                </td>
              </tr>
            )))}
          </tbody>
        </table>
      )}
    </>
  )
}

function JournalPrintLine({ line, accounts, taxes }: {
  line: JournalEntryWithLines['journal_lines'][number] | null
  accounts: ReadonlyMap<string, JournalAccount>
  taxes: ReadonlyMap<string, string>
}) {
  return (
    <>
      <td>
        {line?.accounts && journalAccountName(line.accounts, accounts)}
        {line?.tax_code && <div className={styles.metadata}>{taxes.get(line.tax_code) ?? line.tax_code}</div>}
      </td>
      <td className={styles.amount}>{line && Number(line.amount).toLocaleString('ja-JP')}</td>
    </>
  )
}

export default function JournalPrint(props: Parameters<typeof JournalPrintContent>[0]) {
  const [printing, setPrinting] = useState(false)
  useEffect(() => {
    const beforePrint = () => flushSync(() => setPrinting(true))
    const afterPrint = () => setPrinting(false)
    window.addEventListener('beforeprint', beforePrint)
    window.addEventListener('afterprint', afterPrint)
    return () => {
      window.removeEventListener('beforeprint', beforePrint)
      window.removeEventListener('afterprint', afterPrint)
    }
  }, [])

  return printing && <section className="print-only"><JournalPrintContent {...props} /></section>
}
