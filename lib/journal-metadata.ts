const tokyoDateTime = new Intl.DateTimeFormat('ja-JP', {
  timeZone: 'Asia/Tokyo',
  year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', second: '2-digit',
  hourCycle: 'h23',
})

export function formatJournalTimestamp(value: string | null | undefined): string {
  return value == null ? '入力日時不明' : tokyoDateTime.format(new Date(value))
}

export function journalFixedId(entry: { id: string; referenceNumberPending?: boolean }): string | null {
  return entry.referenceNumberPending ? null : entry.id
}
