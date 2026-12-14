'use client'

import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { useCompany } from '@/contexts/CompanyContext'
import { Button } from '@/components/ui/button'
import PrintButton from '@/components/print/PrintButton'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { fetchAccountMaster } from '@/lib/account-master'
import { assertActiveCompany } from '@/lib/company-guard'
import { downloadCsv } from '@/lib/csv-export'
import { getAllTaxCodes } from '@/lib/tax-codes'
import { journalAccountName } from '@/lib/journal-query'
import {
  buildJournalHistoryCsv, getJournalEntryHistory, historyAccountDisplay, historyOperationLabel, historySideLabel,
  historyOriginLabel, historyTaxLabel, JOURNAL_HISTORY_PAGE_SIZE, searchJournalEntryHistories,
  type HistoryNames, type JournalHistoryCandidate, type JournalHistoryFilters, type JournalHistoryVersion,
} from '@/lib/journal-history'
import { formatJournalTimestamp } from '@/lib/journal-metadata'
import { isAppError } from '@/lib/errors'

const EMPTY_FILTERS: JournalHistoryFilters = {
  entryId: '', dateFrom: '', dateTo: '', referenceNumber: '', keyword: '',
}

type HistoryDetail = {
  entryId: string
  versions: JournalHistoryVersion[]
  names: HistoryNames
}

export default function JournalHistoryPage() {
  const { id: companyId } = useCompany()
  const [filters, setFilters] = useState(EMPTY_FILTERS)
  const [submitted, setSubmitted] = useState(EMPTY_FILTERS)
  const [offset, setOffset] = useState(0)
  const [candidates, setCandidates] = useState<JournalHistoryCandidate[] | null>(null)
  const [detail, setDetail] = useState<HistoryDetail | null>(null)
  const [busy, setBusy] = useState<'search' | 'detail' | null>(null)
  const [searchError, setSearchError] = useState('')
  const [detailMessage, setDetailMessage] = useState('')

  function changeFilter(field: keyof JournalHistoryFilters, value: string) {
    setFilters(current => ({ ...current, [field]: value }))
  }

  async function search(query: JournalHistoryFilters, start: number) {
    setBusy('search')
    setSearchError('')
    setDetailMessage('')
    setDetail(null)
    setCandidates(null)
    try {
      const rows = await searchJournalEntryHistories(companyId, query, start)
      setOffset(start)
      setSubmitted(query)
      setCandidates(rows)
    } catch (error) {
      setSearchError(isAppError(error) ? error.message : '仕訳履歴の検索に失敗しました。再度お試しください。')
    } finally {
      setBusy(null)
    }
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!busy) void search(filters, 0)
  }

  const openHistory = useCallback(async (entryId: string) => {
    setBusy('detail')
    setDetailMessage('')
    setDetail(null)
    try {
      const versions = await getJournalEntryHistory(companyId, entryId)
      if (!versions.length) {
        setDetailMessage('仕訳履歴が見つかりません。')
        return
      }
      const [accounts, taxCodes] = await Promise.all([fetchAccountMaster(companyId), getAllTaxCodes()])
      assertActiveCompany(companyId)
      const accountMap = new Map(accounts.map(account => [account.id, account]))
      setDetail({
        entryId,
        versions,
        names: {
          accounts: new Map(accounts.map(account => [account.id, journalAccountName(account, accountMap)])),
          taxCodes: new Map(taxCodes.map(code => [code.id, code.short_name ?? code.name])),
        },
      })
    } catch (error) {
      setDetailMessage(isAppError(error) ? error.message : '仕訳履歴の取得に失敗しました。再度お試しください。')
    } finally {
      setBusy(null)
    }
  }, [companyId])

  useEffect(() => {
    const entryId = new URLSearchParams(window.location.search).get('entryId')
    if (entryId) {
      setFilters({ ...EMPTY_FILTERS, entryId })
      void openHistory(entryId)
    }
  }, [openHistory])

  function exportHistory(opened: HistoryDetail) {
    try {
      assertActiveCompany(companyId)
      downloadCsv(buildJournalHistoryCsv(opened.entryId, opened.versions, opened.names), `journal_history_${opened.entryId}.csv`)
    } catch (error) {
      setDetailMessage(isAppError(error) ? error.message : '仕訳履歴CSVの出力に失敗しました。')
    }
  }

  const total = candidates?.[0]?.total_count ?? 0

  return <main className="mx-auto max-w-6xl space-y-6">
    <header className="space-y-2">
      <h1 className="text-2xl font-bold">仕訳履歴</h1>
      <p className="text-sm text-muted-foreground">
        段階1で記録済みの版も表示します。履歴の完全性の起点は2026-12-03の段階2適用時点です。
        旧ログ（journal_entry_logs）は表示しません。
      </p>
    </header>
    <form onSubmit={submit} className="no-print space-y-3 rounded-lg border p-4">
      <fieldset disabled={Boolean(busy)} className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <div className="space-y-2">
          <Label htmlFor="history-id">固定ID（全桁）</Label>
          <Input id="history-id" value={filters.entryId} onChange={event => changeFilter('entryId', event.target.value)} />
        </div>
        <div className="space-y-2">
          <Label htmlFor="history-date-from">取引日（開始）</Label>
          <Input id="history-date-from" type="date" value={filters.dateFrom} onChange={event => changeFilter('dateFrom', event.target.value)} />
        </div>
        <div className="space-y-2">
          <Label htmlFor="history-date-to">取引日（終了）</Label>
          <Input id="history-date-to" type="date" value={filters.dateTo} onChange={event => changeFilter('dateTo', event.target.value)} />
        </div>
        <div className="space-y-2">
          <Label htmlFor="history-reference">伝票番号</Label>
          <Input id="history-reference" inputMode="numeric" value={filters.referenceNumber}
            onChange={event => changeFilter('referenceNumber', event.target.value)} />
        </div>
        <div className="space-y-2">
          <Label htmlFor="history-keyword">摘要・補足</Label>
          <Input id="history-keyword" value={filters.keyword} onChange={event => changeFilter('keyword', event.target.value)} />
        </div>
        <div className="self-end"><Button type="submit">検索</Button></div>
      </fieldset>
    </form>
    {busy === 'search' && <p role="status">検索中…</p>}
    {searchError && <p role="alert" className="text-destructive">{searchError}</p>}
    {candidates && <section aria-label="検索結果" className="no-print space-y-3">
      {candidates.length === 0 ? <p>仕訳履歴が見つかりません。</p> : <>
        <p className="text-sm">{total}件中 {offset + 1}～{offset + candidates.length}件</p>
        <div className="overflow-x-auto">
          <table className="w-full min-w-max text-left text-sm [&_td]:p-2 [&_th]:p-2">
            <thead className="bg-muted"><tr>
              <th scope="col">最新版の取引日</th><th scope="col">伝票番号</th><th scope="col">摘要</th>
              <th scope="col">固定ID</th><th scope="col">状態</th><th scope="col">版数</th><th scope="col">操作</th>
            </tr></thead>
            <tbody>{candidates.map(row => <tr key={row.entry_id} className="border-b">
              <td>{row.date}</td><td>{row.reference_number ?? '—'}</td><td className="max-w-64 break-words">{row.description}</td>
              <td className="font-mono">{row.entry_id}</td>
              <td>{row.last_op === 'DELETE' ? '削除済み' : historyOperationLabel(row.last_op)}</td>
              <td>{row.version_count}</td>
              <td><Button type="button" size="sm" variant="outline" disabled={Boolean(busy)}
                aria-label={`履歴を開く ${row.entry_id}`} onClick={() => void openHistory(row.entry_id)}>開く</Button></td>
            </tr>)}</tbody>
          </table>
        </div>
      </>}
      {(offset > 0 || offset + (candidates?.length ?? 0) < total) && <div className="flex gap-2">
        <Button type="button" variant="outline" disabled={offset === 0 || Boolean(busy)}
          onClick={() => void search(submitted, offset - JOURNAL_HISTORY_PAGE_SIZE)}>前のページ</Button>
        <Button type="button" variant="outline" disabled={offset + candidates.length >= total || Boolean(busy)}
          onClick={() => void search(submitted, offset + JOURNAL_HISTORY_PAGE_SIZE)}>次のページ</Button>
      </div>}
    </section>}
    {busy === 'detail' && <p role="status">仕訳の全版を取得中…</p>}
    {detailMessage && <p role="alert" className="text-destructive">{detailMessage}</p>}
    {detail && <HistoryVersions detail={detail} onExport={() => exportHistory(detail)} />}
  </main>
}

function HistoryVersions({ detail, onExport }: { detail: HistoryDetail; onExport: () => void }) {
  const { entryId, versions, names } = detail
  const lineCount = versions.reduce((count, version) => count + version.snapshot.lines.length, 0)
  return <section aria-label="仕訳の全版" className="space-y-4 border-t pt-4">
    <div className="flex flex-wrap items-start justify-between gap-3">
      <div>
        <h2 className="text-xl font-semibold">仕訳の全版</h2>
        <p className="break-all text-sm">固定ID <code>{entryId}</code></p>
        <p className="text-sm">{versions.length}版・明細{lineCount}行</p>
      </div>
      <div className="no-print flex gap-2">
        <PrintButton />
        <Button type="button" variant="outline" onClick={onExport}>この仕訳の履歴CSV</Button>
      </div>
    </div>
    {versions.map(({ version_no, op, recorded_at, period_id, snapshot: { entry, lines } }) => <article key={version_no}
      className="space-y-3 rounded-lg border p-4">
      <h3 className="font-semibold">第{version_no}版 · {historyOperationLabel(op)}</h3>
      <dl className="flex flex-wrap gap-x-6 gap-y-2 text-sm">
        <div><dt className="text-muted-foreground">取引日</dt><dd>{entry.date}</dd></div>
        <div><dt className="text-muted-foreground">当初の入力日時</dt><dd>{formatJournalTimestamp(entry.created_at)}</dd></div>
        <div><dt className="text-muted-foreground">各版の記録日時</dt><dd>{formatJournalTimestamp(recorded_at)}</dd></div>
        <div><dt className="text-muted-foreground">伝票番号</dt><dd>{entry.reference_number ?? '—'}</dd></div>
        <div><dt className="text-muted-foreground">期ID</dt><dd><code>{period_id}</code></dd></div>
        <div><dt className="text-muted-foreground">生成元</dt><dd className="break-all">{historyOriginLabel(entry)}</dd></div>
        <div className="w-full"><dt className="text-muted-foreground">摘要</dt><dd className="whitespace-pre-wrap break-words">{entry.description}</dd></div>
        {entry.supplement && <div className="w-full"><dt className="text-muted-foreground">補足</dt>
          <dd className="whitespace-pre-wrap break-words">{entry.supplement}</dd></div>}
      </dl>
      <div className="overflow-x-auto">
        <table className="w-full text-left text-sm [&_td]:p-2 [&_th]:p-2">
          <thead className="bg-muted"><tr>
            <th scope="col">明細行</th><th scope="col">借貸</th><th scope="col">科目</th><th scope="col" className="text-right">金額</th>
            <th scope="col">税区分</th><th scope="col">明細摘要</th>
          </tr></thead>
          <tbody>{lines.map(line => {
            const account = historyAccountDisplay(line, names)
            return <tr key={line.id} className="border-b">
            <td>{line.line_number}</td><td>{historySideLabel(line.side)}</td>
            <td>
              {[account.code && [account.parentCode, account.code].filter(Boolean).join('/'), account.name].filter(Boolean).join(' ')}
              {account.source === '当時の名称なし' && <span className="block text-xs text-muted-foreground">{account.source}</span>}
            </td>
            <td className="text-right tabular-nums">{line.amount.toLocaleString('ja-JP')}</td>
            <td>{historyTaxLabel(line.tax_code, names)}</td><td className="whitespace-pre-wrap">{line.description}</td>
            </tr>
          })}</tbody>
        </table>
      </div>
    </article>)}
  </section>
}
