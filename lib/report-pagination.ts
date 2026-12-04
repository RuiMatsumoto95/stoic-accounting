export function chunkItems<T>(items: readonly T[], size: number): T[][] {
  if (!Number.isInteger(size) || size <= 0) throw new Error('Invalid chunk size')
  return Array.from({ length: Math.ceil(items.length / size) }, (_, index) =>
    items.slice(index * size, (index + 1) * size))
}

// PostgREST の in.(...) はURLに載るため、UUIDを数百件並べると400になる。
// IDを塊に分け、塊ごとに全ページを安定した順序で読み切る。
export async function readAllPagesByIds<T>(
  ids: readonly string[],
  readPage: (chunk: string[], from: number, to: number) => PromiseLike<{ data: T[] | null; error: unknown }>,
  chunkSize = 100,
): Promise<T[]> {
  const rows: T[] = []
  for (const chunk of chunkItems(ids, chunkSize)) {
    const page = await readAllPages<T>((from, to) => readPage(chunk, from, to))
    for (const row of page) rows.push(row)
  }
  return rows
}

/** I/O は注入する。範囲は両端を含み、空ページまで含めて読み切る。 */
export async function readAllPages<T>(
  readPage: (from: number, to: number) => PromiseLike<{ data: T[] | null; error: unknown }>,
  pageSize = 1000,
): Promise<T[]> {
  if (!Number.isInteger(pageSize) || pageSize <= 0) throw new Error('Invalid page size')
  const rows: T[] = []
  for (let from = 0; ; from += pageSize) {
    const { data, error } = await readPage(from, from + pageSize - 1)
    if (error) throw error
    const page = data ?? []
    rows.push(...page)
    if (page.length < pageSize) return rows
  }
}

export async function readAllCountedPages<T extends { id: string }>(
  readPage: (from: number, to: number) => PromiseLike<{ data: T[] | null; count: number | null; error: unknown }>,
  pageSize = 1000,
): Promise<T[]> {
  if (!Number.isInteger(pageSize) || pageSize <= 0) throw new Error('Invalid page size')
  const rows: T[] = []
  const ids = new Set<string>()
  let total: number | null = null
  const incomplete = () => new Error('取得件数が一致しません。再取得してください。')

  do {
    const from = rows.length
    const { data, count, error } = await readPage(from, from + pageSize - 1)
    if (error && typeof error === 'object' && !(error instanceof Error) && 'message' in error && typeof error.message === 'string') {
      throw new Error(error.message, { cause: error })
    }
    if (error) throw error
    if (!data || count === null || !Number.isSafeInteger(count) || count < 0) throw incomplete()
    total ??= count
    if (count !== total || from + data.length > total || (!data.length && from < total)) throw incomplete()
    for (const row of data) {
      if (ids.has(row.id)) throw incomplete()
      ids.add(row.id)
      rows.push(row)
    }
  } while (rows.length < total)

  return rows
}
