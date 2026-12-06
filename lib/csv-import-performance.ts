export function startCsvImportMeasure(stage: string, requestBytes?: () => number): () => void {
  if (typeof window === 'undefined') return () => {}

  const timing = window.performance
  const name = `csv-import:${stage}`
  const detail = requestBytes && timing.getEntriesByName('csv-import:measure-body', 'mark').length > 0
    ? { requestBytes: requestBytes() }
    : undefined
  const start = timing.mark(`${name}:start`)
  return () => {
    try {
      // 取得が重なっても、同じ名前の別の mark を参照しない。
      timing.measure(name, { start: start.startTime, end: timing.now(), detail })
    } finally {
      timing.clearMarks(start.name)
    }
  }
}
