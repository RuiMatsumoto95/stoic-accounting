'use client'

import { useMemo, useRef, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from '@/components/ui/dialog'
import type { CsvImportError, CsvImportWarning } from '@/lib/csv-import'
import { startCsvImportMeasure } from '@/lib/csv-import-performance'
import { commitCsvImportUpload, discardCsvImportUpload, uploadStagingRows, type CsvStagingTarget, type PreparedCsvImportUpload } from '@/lib/csv-import-upload'
import { decodeCsvText, formatCsvImportSuccess, parseCsvRecords, prepareCsvRows, prepareCsvStaging, summarizeCsvImportWarnings, type CsvFormat } from '@/lib/csv-upload'
import { useCompany } from '@/contexts/CompanyContext'
import { createMappingRule } from '@/lib/mapping-rules'
import type { Account } from '@/lib/account-master'
import { hashCsvImportFile, isCsvImportDuplicateError, readCsvImportDuplicate, type CsvImportDuplicate } from '@/lib/csv-import-batches'
import { isAppError } from '@/lib/errors'
import { assertActiveCompany } from '@/lib/company-guard'
import CsvDuplicateNotice from './CsvDuplicateNotice'

type Props = {
  accounts: Pick<Account, 'id' | 'code' | 'name' | 'parent_id'>[]
  accountsStatus: 'loading' | 'ready' | 'error'
  periodId: string | null
  periodLabel: (id: string) => string
  discardedUploadIds: ReadonlySet<string>
  onUploaded: (batchId: string) => void | Promise<void>
  onUploadFinished: () => Promise<void>
  onUploadingChange: (uploading: boolean) => void
  onMappingRuleCreated: () => void
}

const ACCOUNT_COLUMNS = ['借方科目', '貸方科目', '借方勘定科目', '貸方勘定科目']
const INITIAL_DETAIL_LIMIT = 100
type CsvToParse = { bytes: ArrayBuffer; fileName: string; format: CsvFormat; target: CsvStagingTarget }
type PendingUpload = {
  upload: PreparedCsvImportUpload
  fileName: string
  successMessage: string
  confirmedBatchId: string | null
  duplicate: CsvImportDuplicate | null
}

export default function CsvUploader({
  accounts, accountsStatus, periodId, periodLabel, discardedUploadIds, onUploaded, onUploadFinished, onUploadingChange, onMappingRuleCreated,
}: Props) {
  const company = useCompany()
  const inputRef = useRef<HTMLInputElement>(null)
  const uploadingRef = useRef(false)
  const [format, setFormat] = useState<CsvFormat>('custom')
  const [uploading, setUploading] = useState(false)
  const [errors, setErrors] = useState<CsvImportError[]>([])
  const [warnings, setWarnings] = useState<CsvImportWarning[]>([])
  const [showAllErrors, setShowAllErrors] = useState(false)
  const [warningDetails, setWarningDetails] = useState<'closed' | 'preview' | 'all'>('closed')
  const warningSummary = useMemo(() => summarizeCsvImportWarnings(warnings), [warnings])
  const [parseError, setParseError] = useState('')
  const [successMessage, setSuccessMessage] = useState('')
  const [pendingRead, setPendingRead] = useState<(CsvToParse & { duplicate: CsvImportDuplicate }) | null>(null)
  const [preparedUpload, setPreparedUpload] = useState<PendingUpload | null>(null)
  const pendingUpload = preparedUpload && !discardedUploadIds.has(preparedUpload.upload.begin.p_upload_id) ? preparedUpload : null
  const duplicate = pendingRead?.duplicate ?? pendingUpload?.duplicate
  const [fileName, setFileName] = useState('')
  const [progress, setProgress] = useState<{ received: number; total: number } | null>(null)

  // 置換ルール登録Dialog
  const [mappingDialogOpen, setMappingDialogOpen] = useState(false)
  const [mappingTargetError, setMappingTargetError] = useState<CsvImportError | null>(null)
  const [mappingAccountId, setMappingAccountId] = useState('')
  const [mappingSubmitting, setMappingSubmitting] = useState(false)
  const [mappingRegisteredMessage, setMappingRegisteredMessage] = useState('')

  const mappingOptions = accounts.filter(a => a.parent_id === (mappingTargetError?.parentAccountId ?? null))
  const accountsReady = accountsStatus === 'ready' && !uploading

  const openMappingDialog = (error: CsvImportError) => {
    setMappingTargetError(error)
    setMappingAccountId('')
    setMappingDialogOpen(true)
  }

  const openSubAccountMaster = (parentAccountId: string, name: string) => {
    const query = new URLSearchParams({ newSub: parentAccountId, name })
    window.open(`/accounts?${query}`, '_blank', 'noopener,noreferrer')
  }

  const handleMappingSubmit = async () => {
    if (!mappingTargetError || !accountsReady || mappingSubmitting ||
      !mappingOptions.some(a => a.id === mappingAccountId)) return
    setMappingSubmitting(true)
    try {
      await createMappingRule({
        keyword: mappingTargetError.value,
        account_id: mappingAccountId,
        priority: 10,
      }, company.id)
      setMappingDialogOpen(false)
      setMappingRegisteredMessage(
        '置換ルールを登録しました。CSVを再度アップロードしてください。'
      )
      onMappingRuleCreated()
    } catch {
      setParseError('置換ルールの登録に失敗しました')
    } finally {
      setMappingSubmitting(false)
    }
  }

  const runUpload = async (action: () => Promise<void>) => {
    if (uploadingRef.current) return
    uploadingRef.current = true
    onUploadingChange(true)
    setParseError('')
    setUploading(true)
    try {
      await action()
    } catch (error) {
      setParseError(isAppError(error) ? error.message : 'アップロード結果を確認できませんでした。取込一覧を再読み込みしてください。')
    } finally {
      try {
        await onUploadFinished()
      } finally {
        uploadingRef.current = false
        onUploadingChange(false)
        setUploading(false)
        setProgress(null)
        setFileName('')
        if (inputRef.current) inputRef.current.value = ''
      }
    }
  }

  const sendPrepared = async (pending: PendingUpload, confirm?: CsvImportDuplicate) => {
    const { upload } = pending
    const confirmedBatchId = confirm?.id ?? pending.confirmedBatchId
    setPreparedUpload({ ...pending, duplicate: null, confirmedBatchId })
    setProgress({ received: confirm ? upload.chunks.length : 0, total: upload.chunks.length })
    try {
      if (confirm) await commitCsvImportUpload(upload, confirmedBatchId)
      else await uploadStagingRows(upload, confirmedBatchId, (received, total) => setProgress({ received, total }))
    } catch (error) {
      if (!isCsvImportDuplicateError(error)) throw error
      const duplicate = await readCsvImportDuplicate(upload.begin.p_company_id, { hash: upload.begin.p_hash })
      if (!duplicate) throw error
      setPreparedUpload({ ...pending, confirmedBatchId, duplicate })
      return
    }
    setPreparedUpload(null)
    setSuccessMessage(pending.successMessage)
    await onUploaded(upload.begin.p_upload_id)
  }

  const handleFileChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0]
    if (!file || !periodId) return
    const companyId = company.id
    const selectedPeriod = periodId
    const selectedFormat = format
    void runUpload(() => inspectFile(file, companyId, selectedPeriod, selectedFormat))
  }

  const inspectFile = async (file: File, companyId: string, selectedPeriod: string, selectedFormat: CsvFormat) => {
    setErrors([])
    setWarnings([])
    setShowAllErrors(false)
    setWarningDetails('closed')
    setSuccessMessage('')
    setMappingRegisteredMessage('')
    setPendingRead(null)
    setPreparedUpload(null)
    setFileName(file.name)

    const finishFileRead = startCsvImportMeasure('file-read')
    let bytes: ArrayBuffer
    try {
      bytes = await file.arrayBuffer()
    } finally {
      finishFileRead()
    }
    const target = {
      companyId, periodId: selectedPeriod, batchId: crypto.randomUUID(), hash: await hashCsvImportFile(bytes),
    }
    const source = { bytes, fileName: file.name, format: selectedFormat, target }
    const existing = await readCsvImportDuplicate(companyId, { hash: target.hash })
    if (existing) {
      setPendingRead({ ...source, duplicate: existing })
      return
    }
    await parseAndSend(source, null)
  }

  const parseAndSend = async ({ bytes, fileName, format: selectedFormat, target }: CsvToParse, confirmedBatchId: string | null) => {
    assertActiveCompany(target.companyId)
    setFileName(fileName)
    // 文字コードは UTF-8 / Shift-JIS を自動判定する（弥生の出力 CSV は Shift-JIS）
    const finishDecode = startCsvImportMeasure('decode')
    let decoded
    try {
      decoded = decodeCsvText(bytes)
    } finally {
      finishDecode()
    }
    const finishRecords = startCsvImportMeasure('csv-records')
    let parsed
    try {
      parsed = parseCsvRecords(decoded.text)
    } finally {
      finishRecords()
    }

    // 独自形式は先頭行を見出し行として捨てる。弥生形式は見出し行なしのため、先頭行も仕訳として扱う
    const prepared = prepareCsvRows(selectedFormat, parsed.rows)
    if (!prepared.ok) {
      setParseError(prepared.message)
      return
    }
    const dataRows = prepared.rows

    if (dataRows.length === 0) {
      setParseError('CSVにデータ行がありません。')
      return
    }

    const sourceRows = selectedFormat === 'custom' ? parsed.sourceRows.slice(1) : parsed.sourceRows
    const { rows, errors: parseErrors, warnings: parseWarnings, upload } = await prepareCsvStaging(selectedFormat, dataRows, target, sourceRows)

    if (parseErrors.length > 0) {
      setErrors(parseErrors)
      return
    }

    setWarnings(parseWarnings)
    if (!upload) {
      setParseError('有効な行がありませんでした。')
      return
    }

    await sendPrepared({ upload, fileName, successMessage: formatCsvImportSuccess(rows, parseWarnings), confirmedBatchId, duplicate: null })
  }

  const confirmDuplicate = () => void runUpload(async () => {
    if (pendingRead) {
      setPendingRead(null)
      await parseAndSend(pendingRead, pendingRead.duplicate.id)
    } else if (pendingUpload?.duplicate) {
      await sendPrepared(pendingUpload, pendingUpload.duplicate)
    }
  })

  const cancelDuplicate = () => {
    if (pendingRead) {
      setPendingRead(null)
    } else if (pendingUpload) {
      void runUpload(async () => {
        const { p_company_id, p_upload_id } = pendingUpload.upload.begin
        await discardCsvImportUpload(p_company_id, p_upload_id)
        setPreparedUpload(null)
      })
    }
  }

  return (
    <div className="border rounded-lg p-4 space-y-3">
      <h2 className="text-lg font-semibold">CSVアップロード</h2>
      {periodId && <p className="text-sm">登録先 {periodLabel(periodId)}</p>}

      {/* フォーマット選択 */}
      <div className="flex gap-5 text-sm">
        <label className="flex items-center gap-1.5 cursor-pointer">
          <input
            type="radio"
            name="csvFormat"
            value="custom"
            checked={format === 'custom'}
            onChange={() => setFormat('custom')}
          />
          独自形式
        </label>
        <label className="flex items-center gap-1.5 cursor-pointer">
          <input
            type="radio"
            name="csvFormat"
            value="yayoi"
            checked={format === 'yayoi'}
            onChange={() => setFormat('yayoi')}
          />
          弥生形式
        </label>
      </div>

      <p className="text-sm text-muted-foreground">
        {format === 'custom'
          ? '列順：日付・借方科目・借方補助・借方税区分・借方金額・貸方科目・貸方補助・貸方税区分・貸方金額・摘要'
          : '弥生会計のCSVを取り込みます。複合仕訳は振替伝票（タイプ3）のみ対応します。'}
      </p>

      <div className="flex items-center gap-3">
        <Button
          variant="outline"
          onClick={() => inputRef.current?.click()}
          disabled={uploading || !periodId}
        >
          {uploading ? '処理中...' : 'ファイルを選択'}
        </Button>
        <span className="break-all text-sm text-muted-foreground">{fileName || pendingRead?.fileName || pendingUpload?.fileName || 'CSVファイル (.csv)'}</span>
        <input
          ref={inputRef}
          type="file"
          accept=".csv,text/csv"
          className="hidden"
          onChange={handleFileChange}
        />
      </div>

      {progress && <p role="status" className="text-sm">送信中 {progress.received}／{progress.total}</p>}
      {duplicate && !uploading && <CsvDuplicateNotice duplicate={duplicate} periodLabel={periodLabel(duplicate.period_id)}
        onCancel={cancelDuplicate} onConfirm={confirmDuplicate} />}
      {pendingUpload && !pendingUpload.duplicate && !uploading && (
        <Button type="button" variant="outline" onClick={() => void runUpload(() => sendPrepared(pendingUpload))}>送信を再試行</Button>
      )}

      {parseError && <div className="text-sm text-red-500">{parseError}</div>}

      {successMessage && <div className="text-sm text-green-600">{successMessage}</div>}

      {errors.length > 0 && (
        <div>
          <p className="text-sm font-medium text-red-600 mb-1">
            取込エラー（{errors.length}件）
          </p>
          {mappingRegisteredMessage && (
            <p className="text-sm text-green-600 mb-2">{mappingRegisteredMessage}</p>
          )}
          {errors.some(e => e.parentAccountId &&
            accounts.some(a => a.id === e.parentAccountId && a.parent_id === null)) && (
            <p className="text-sm text-muted-foreground mb-2">補助科目を作成したらCSVを再アップロードしてください</p>
          )}
          <ul className="text-sm text-red-700 space-y-2">
            {(showAllErrors ? errors : errors.slice(0, INITIAL_DETAIL_LIMIT)).map((e, i) => {
              const parent = e.parentAccountId
                ? accounts.find(a => a.id === e.parentAccountId && a.parent_id === null)
                : undefined
              const hasSubAccounts = !!parent && accounts.some(a => a.parent_id === parent.id)
              return (
                <li key={i} className="flex flex-wrap items-center justify-between gap-x-4 gap-y-1">
                  <span className="wrap-anywhere">
                    {e.row}行目 {e.column}「{e.value}」：{e.message}
                  </span>
                  {e.parentAccountId ? (
                    <div className="flex flex-wrap items-center gap-2">
                      <Button size="sm" variant="outline" disabled={!accountsReady || !hasSubAccounts}
                        onClick={() => openMappingDialog(e)}>
                        既存の補助科目に変換
                      </Button>
                      {accountsReady && parent && (
                        <Button size="sm" variant="outline" aria-label="補助科目を新規作成（別タブ）"
                          onClick={() => openSubAccountMaster(parent.id, e.value)}>
                          補助科目を新規作成
                        </Button>
                      )}
                      {accountsReady && !hasSubAccounts && (
                        <span className="text-muted-foreground">
                          {parent ? 'この親科目に登録済みの補助科目がありません' : 'CSVの勘定科目欄に親科目を指定してください'}
                        </span>
                      )}
                    </div>
                  ) : ACCOUNT_COLUMNS.includes(e.column) && e.value !== '' && (
                    <Button size="sm" variant="outline" disabled={!accountsReady} onClick={() => openMappingDialog(e)}>
                      置換ルールを登録
                    </Button>
                  )}
                </li>
              )
            })}
          </ul>
          {!showAllErrors && errors.length > INITIAL_DETAIL_LIMIT && (
            <Button type="button" size="sm" variant="outline" className="mt-2" onClick={() => setShowAllErrors(true)}>すべて表示</Button>
          )}
        </div>
      )}

      {warnings.length > 0 && (
        <div>
          <p className="text-sm font-medium text-amber-600 mb-1">
            取込警告（{warnings.length}件）
          </p>
          <ul className="mb-2 flex flex-wrap gap-x-4 text-sm text-amber-700">
            {warningSummary.map(([label, count]) => <li key={label}>{label} {count}件</li>)}
          </ul>
          <Button type="button" size="sm" variant="outline" aria-expanded={warningDetails !== 'closed'}
            onClick={() => setWarningDetails(warningDetails === 'closed' ? 'preview' : 'closed')}>
            {warningDetails === 'closed' ? '警告の詳細を表示' : '警告の詳細を閉じる'}
          </Button>
          {warningDetails !== 'closed' && (
            <div className="mt-2 space-y-2">
              <ul className="text-sm text-amber-700 space-y-0.5">
                {(warningDetails === 'all' ? warnings : warnings.slice(0, INITIAL_DETAIL_LIMIT)).map((w, i) => (
                  <li key={i}>
                    {w.row}行目
                    {w.column
                      ? ` ${w.column}${w.value ? `「${w.value}」` : ''}：`
                      : '：'}
                    {w.message}
                  </li>
                ))}
              </ul>
              {warningDetails === 'preview' && warnings.length > INITIAL_DETAIL_LIMIT && (
                <Button type="button" size="sm" variant="outline" onClick={() => setWarningDetails('all')}>すべて表示</Button>
              )}
            </div>
          )}
        </div>
      )}

      {/* 置換ルール登録Dialog */}
      <Dialog open={mappingDialogOpen} onOpenChange={setMappingDialogOpen}>
        <DialogContent className="sm:max-w-md">
          <DialogHeader>
            <DialogTitle>置換ルールを登録</DialogTitle>
          </DialogHeader>
          <div className="space-y-4 py-2">
            <div className="space-y-1">
              <Label className="text-sm">CSV上の表記</Label>
              <Input value={mappingTargetError?.value ?? ''} readOnly className="bg-muted" />
            </div>
            <div className="space-y-1">
              <Label htmlFor="csv-mapping-account" className="text-sm">
                {mappingTargetError?.parentAccountId ? '正しい補助科目' : '正しい科目'}
              </Label>
              <select
                id="csv-mapping-account"
                className="block w-full border rounded px-3 py-2 text-sm bg-background"
                value={mappingAccountId}
                onChange={(e) => setMappingAccountId(e.target.value)}
              >
                <option value="">科目を選択</option>
                {mappingOptions.map((a) => (
                  <option key={a.id} value={a.id}>
                    {a.code}：{a.name}
                  </option>
                ))}
              </select>
            </div>
          </div>
          <DialogFooter>
            <Button variant="outline" onClick={() => setMappingDialogOpen(false)}>
              キャンセル
            </Button>
            <Button
              onClick={handleMappingSubmit}
              disabled={!accountsReady || !mappingAccountId || mappingSubmitting}
            >
              {mappingSubmitting ? '登録中...' : '登録'}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  )
}
