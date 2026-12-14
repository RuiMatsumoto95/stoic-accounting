import { Document, Page, View, Text, StyleSheet } from '@react-pdf/renderer'
import type { LedgerReport } from '@/lib/reports/ledger'
import { PDFHeader } from '../common/PDFHeader'
import { PDFFooter } from '../common/PDFFooter'
import { fmt } from '@/lib/pdf/pdf-utils'
import { ledgerBalanceNote, ledgerCounterAccountName, ledgerReportSummary, ledgerTaxLabel } from '@/lib/ledger-output'

const s = StyleSheet.create({
  page: {
    fontFamily: 'NotoSansJP',
    fontSize: 8,
    paddingTop: 28,
    paddingBottom: 40,
    paddingHorizontal: 28,
    color: '#111',
  },
  accountInfoRow: {
    fontSize: 8,
    color: '#444',
    marginBottom: 8,
  },
  condition: { fontSize: 8, marginBottom: 3 },
  table: { width: '100%' },
  colHeader: {
    flexDirection: 'row',
    paddingVertical: 2,
    paddingHorizontal: 2,
    borderBottomWidth: 1,
    borderBottomColor: '#333',
    marginBottom: 1,
  },
  colHeaderText: { fontSize: 7, color: '#555' },
  row: {
    flexDirection: 'row',
    borderBottomWidth: 0.3,
    borderBottomColor: '#ddd',
    paddingVertical: 2,
    paddingHorizontal: 2,
    minHeight: 14,
    alignItems: 'center',
  },
  openingRow: {
    flexDirection: 'row',
    borderBottomWidth: 0.5,
    borderBottomColor: '#bbb',
    backgroundColor: '#f5f5f5',
    paddingVertical: 2,
    paddingHorizontal: 2,
    minHeight: 14,
    alignItems: 'center',
  },
  totalRow: {
    flexDirection: 'row',
    borderTopWidth: 1.5,
    borderTopColor: '#333',
    borderBottomWidth: 1,
    borderBottomColor: '#333',
    paddingVertical: 3,
    paddingHorizontal: 2,
    marginTop: 2,
    alignItems: 'center',
  },
  // 列幅（A4横 ~785pt）
  colDate:    { width: 52 },
  colRef:     { width: 42 },
  colAccount: { width: 78 },
  colCounter: { width: 88 },
  colTax:     { width: 66 },
  colDesc:    { flex: 1, minWidth: 0 },
  fixedId:    { fontSize: 6.5, color: '#555', marginTop: 1 },
  colAmount:  { width: 72, textAlign: 'right' },
  bold: { fontWeight: 'bold' },
  muted: { color: '#888' },
  emptyMsg: { fontSize: 8, color: '#888', marginTop: 8 },
})

function fmtOrEmpty(n: number | null, show: boolean): string {
  if (!show || n == null || n === 0) return ''
  return fmt(n)
}

type Props = { report: LedgerReport; taxNames: ReadonlyMap<string, string> }

export function LedgerDocument({ report, taxNames }: Props) {
  const {
    kind, periodName, accountCode, accountName, parentName, openingBalance, periodStartDate, rows,
  } = report
  const total = ledgerReportSummary(report)
  const subsidiary = kind === 'subsidiary'

  return (
    <Document>
      <Page size="A4" orientation="landscape" style={s.page}>
        <PDFHeader title={subsidiary ? '補助元帳' : '総勘定元帳'} periodName={periodName} />

        <Text style={s.accountInfoRow}>
          {'コード：' + accountCode + (subsidiary ? '　親科目：' + parentName + '　補助科目：' + accountName : '　科目名：' + accountName)}
        </Text>
        {report.accountNamesNotice && <Text style={s.condition}>{report.accountNamesNotice}</Text>}
        <Text style={s.condition}>{total.conditions}</Text>
        <Text style={s.condition}>{total.countLabel}　{total.openingRule}　{ledgerBalanceNote}</Text>

        <View style={s.table}>
          {/* 列ヘッダー */}
          <View style={s.colHeader}>
            <Text style={[s.colDate,    s.colHeaderText]}>日付</Text>
            <Text style={[s.colRef,     s.colHeaderText]}>伝票No</Text>
            {!subsidiary && <Text style={[s.colAccount, s.colHeaderText]}>科目</Text>}
            <Text style={[s.colCounter, s.colHeaderText]}>相手科目</Text>
            <Text style={[s.colDesc,    s.colHeaderText]}>摘要</Text>
            <Text style={[s.colTax,     s.colHeaderText]}>税区分</Text>
            <Text style={[s.colAmount,  s.colHeaderText]}>借方</Text>
            <Text style={[s.colAmount,  s.colHeaderText]}>貸方</Text>
            <Text style={[s.colAmount,  s.colHeaderText]}>残高</Text>
          </View>

          {/* 前期繰越行 */}
          {total.showOpening && (
            <View style={s.openingRow} wrap={false}>
              <Text style={s.colDate}>{periodStartDate}</Text>
              <Text style={[s.colRef,     s.muted]}>-</Text>
              {!subsidiary && <Text style={[s.colAccount, s.muted]}>-</Text>}
              <Text style={[s.colCounter, s.muted]}>-</Text>
              <Text style={[s.colDesc,    s.bold]}>{total.filtered ? '前期繰越（参考）' : '前期繰越'}</Text>
              <Text style={s.colTax} />
              <Text style={s.colAmount}>
                {fmtOrEmpty(total.openingDebit, true)}
              </Text>
              <Text style={s.colAmount}>
                {fmtOrEmpty(total.openingCredit, true)}
              </Text>
              <Text style={[s.colAmount, s.bold]}>
                {fmt(Math.abs(openingBalance))}
              </Text>
            </View>
          )}

          {/* 明細行なし */}
          {rows.length === 0 && !total.showOpening && !total.filtered && (
            <Text style={s.emptyMsg}>この科目の仕訳データがありません。</Text>
          )}

          {/* 明細行 */}
          {rows.map((row) => (
            <View key={`${row.id}-${row.line_number}`} style={s.row} wrap={false}>
              <Text style={s.colDate}>{row.date}</Text>
              <Text style={s.colRef}>{row.reference_number ?? '-'}</Text>
              {!subsidiary && <Text style={s.colAccount}>{row.account_name}</Text>}
              <Text style={s.colCounter}>{ledgerCounterAccountName(row) || '-'}</Text>
              <View style={s.colDesc}>
                <Text>{row.entry_description ?? ''}</Text>
                <Text style={s.fixedId}>固定ID {row.entry_id}</Text>
              </View>
              <Text style={s.colTax}>{ledgerTaxLabel(row.tax_code, taxNames)}</Text>
              <Text style={s.colAmount}>
                {fmtOrEmpty(row.amount, row.side === 'DEBIT')}
              </Text>
              <Text style={s.colAmount}>
                {fmtOrEmpty(row.amount, row.side === 'CREDIT')}
              </Text>
              <Text style={s.colAmount}>{fmt(row.balance)}</Text>
            </View>
          ))}

          {/* 合計行 */}
          {(rows.length > 0 || total.showOpening) && (
            <View style={s.totalRow} wrap={false}>
              <Text style={[s.colDate, s.bold]}>合計</Text>
              <Text style={s.colRef} />
              {!subsidiary && <Text style={s.colAccount} />}
              <Text style={s.colCounter} />
              <Text style={s.colDesc}>{total.filtered && total.lastBalance !== null ? '残高欄は最終該当行時点の残高' : ''}</Text>
              <Text style={s.colTax} />
              <Text style={[s.colAmount, s.bold]}>{fmt(total.totalDebit)}</Text>
              <Text style={[s.colAmount, s.bold]}>{fmt(total.totalCredit)}</Text>
              <Text style={[s.colAmount, s.bold]}>{total.lastBalance === null ? '' : fmt(total.lastBalance)}</Text>
            </View>
          )}
        </View>

        <PDFFooter />
      </Page>
    </Document>
  )
}
