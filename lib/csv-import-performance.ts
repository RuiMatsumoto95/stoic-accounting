export function startCsvImportMeasure(stage: string): () => void {
  if (typeof window === 'undefined') return () => {}

  const timing = window.performance
  const name = `csv-import:${stage}`
  const start = timing.mark(`${name}:start`)
  return () => {
    try {
      // 取得が重なっても、同じ名前の別の mark を参照しない。
      timing.measure(name, { start: start.startTime, end: timing.now() })
    } finally {
      timing.clearMarks(start.name)
    }
  }
}
