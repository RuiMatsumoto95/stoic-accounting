import type { SupabaseClient } from '@supabase/supabase-js'

export type Row = Record<string, unknown>
type DbError = { message: string; code: string; details: string; hint: string; name: string }
type Result = { data: Row[] | Row | null; error: DbError | null; count: number | null }
type Operation = 'read' | 'insert' | 'update' | 'delete'
export type Call = { table: string; operation: Operation; filters: [string, string, unknown][]; values?: Row | Row[]; range?: [number, number] }

export function liveAccountNames(companyId: string, periodId: string, accounts: Row[]) {
  return { data: {
    company_id: companyId, period_id: periodId, source: 'LIVE', closed_at: null, captured_at: null, version_no: null,
    accounts: structuredClone(accounts), account_count: accounts.length,
  }, error: null }
}

export function accountNamesRpc(tables: Record<string, Row[]>, args: Row) {
  const companyId = String(args.p_company_id), periodId = String(args.p_period_id)
  if (!tables.fiscal_periods?.some(row => row.id === periodId && row.company_id === companyId)) {
    return { data: null, error: { code: 'P0001', message: 'PERIOD_NOT_FOUND' } }
  }
  const accounts = (tables.accounts ?? []).filter(row => row.company_id === companyId)
    .sort((a, b) => String(a.code).localeCompare(String(b.code)) || String(a.id).localeCompare(String(b.id)))
  return liveAccountNames(companyId, periodId, accounts)
}

export function companyDb(seed: Record<string, Row[]>, rowCap = Infinity) {
  const tables = structuredClone(seed)
  const calls: Call[] = []
  let fail: ((call: Call) => string | undefined) | undefined
  class Query implements PromiseLike<Result> {
    private filters: [string, string, unknown][] = []
    private operation: Operation = 'read'
    private values?: Row | Row[]
    private singleRow = false
    private ordering: { column: string; ascending: boolean }[] = []
    private max?: number
    private bounds?: [number, number]
    constructor(private table: string) {}
    select() { return this }
    eq(column: string, value: unknown) { this.filters.push([column, 'eq', value]); return this }
    in(column: string, value: unknown[]) { this.filters.push([column, 'in', value]); return this }
    lt(column: string, value: unknown) { this.filters.push([column, 'lt', value]); return this }
    gt(column: string, value: unknown) { this.filters.push([column, 'gt', value]); return this }
    gte(column: string, value: unknown) { this.filters.push([column, 'gte', value]); return this }
    lte(column: string, value: unknown) { this.filters.push([column, 'lte', value]); return this }
    is(column: string, value: unknown) { return this.eq(column, value) }
    order(column: string, options?: { ascending: boolean }) { this.ordering.push({ column, ascending: options?.ascending ?? true }); return this }
    limit(max: number) { this.max = max; return this }
    range(from: number, to: number) { this.bounds = [from, to]; return this }
    overrideTypes() { return this }
    single() { this.singleRow = true; return this }
    insert(values: Row | Row[]) { this.operation = 'insert'; this.values = values; return this }
    update(values: Row) { this.operation = 'update'; this.values = values; return this }
    delete() { this.operation = 'delete'; return this }
    then<T = Result, U = never>(resolve?: ((value: Result) => T | PromiseLike<T>) | null, reject?: ((error: unknown) => U | PromiseLike<U>) | null): Promise<T | U> {
      const call: Call = { table: this.table, operation: this.operation, filters: [...this.filters], values: this.values, range: this.bounds }
      calls.push(call)
      const message = fail?.(call)
      if (message) return Promise.resolve({ data: null, count: null, error: { message, code: 'TEST', details: '', hint: '', name: 'PostgrestError' } }).then(resolve, reject)
      const table = tables[this.table] ?? []
      let selected = table.filter(row => this.filters.every(([column, operator, value]) => {
        if (operator === 'eq') return row[column] === value
        if (operator === 'in') return (value as unknown[]).includes(row[column])
        if (operator === 'lt') return String(row[column]) < String(value)
        if (operator === 'gte') return String(row[column]) >= String(value)
        if (operator === 'lte') return String(row[column]) <= String(value)
        return String(row[column]) > String(value)
      }))
      const count = selected.length
      if (this.ordering.length) selected.sort((a, b) => {
        for (const { column, ascending } of this.ordering) {
          const first = a[column], second = b[column]
          const order = typeof first === 'number' && typeof second === 'number'
            ? first - second : String(first).localeCompare(String(second))
          if (order) return order * (ascending ? 1 : -1)
        }
        return 0
      })
      if (this.bounds) selected = selected.slice(this.bounds[0], Math.min(this.bounds[1] + 1, this.bounds[0] + rowCap))
      if (this.max !== undefined) selected = selected.slice(0, this.max)
      if (this.operation === 'insert') {
        selected = (Array.isArray(this.values) ? this.values : [this.values!]).map((row, index) => ({ id: `created-${index}`, ...row }))
        tables[this.table] = [...table, ...selected]
      }
      if (this.operation === 'update') selected.forEach(row => Object.assign(row, this.values))
      if (this.operation === 'delete') tables[this.table] = table.filter(row => !selected.includes(row))
      const error = this.singleRow && selected.length !== 1 ? { message: 'not single', code: 'PGRST116', details: '', hint: '', name: 'PostgrestError' } : null
      return Promise.resolve({ data: error ? null : structuredClone(this.singleRow ? selected[0] : selected), error, count }).then(resolve, reject)
    }
  }
  const client = {
    from: (table: string) => new Query(table),
    rpc: (fn: string, args: Row) => fn === 'get_period_account_names' ? Promise.resolve(accountNamesRpc(tables, args)) : new Query(fn),
  } as unknown as SupabaseClient
  return { client, tables, calls, failWith: (callback: (call: Call) => string | undefined) => { fail = callback } }
}

export function countedRpc<T>(response: Promise<{ data: T[] | null; error: unknown }>) {
  return {
    order: () => ({
      range: async (from: number, to: number) => {
        const { data, error } = await response
        return { data: data?.slice(from, to + 1) ?? null, error, count: data?.length ?? null }
      },
    }),
  }
}
