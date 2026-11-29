import { describe, expect, it } from 'vitest'
import { readAllPagesByIds } from '@/lib/report-pagination'

describe('readAllPagesByIds', () => {
  it('IDを指定サイズの塊に分け、塊ごとに全ページを読む', async () => {
    const ids = Array.from({ length: 250 }, (_, i) => `id-${i}`)
    const calls: number[] = []
    const rows = await readAllPagesByIds<string>(ids, async (chunk, from) => {
      calls.push(chunk.length)
      // 各塊で1000行ちょうど返し、次ページで空を返す
      return { data: from === 0 ? Array.from({ length: 1000 }, () => chunk[0]) : [], error: null }
    }, 100)
    // 3塊（100/100/50）× 2ページ（1000行 + 空ページ）
    expect(calls).toEqual([100, 100, 100, 100, 50, 50])
    expect(rows).toHaveLength(3000)
  })

  it('IDが空なら読み込まない', async () => {
    let called = false
    const rows = await readAllPagesByIds<string>([], async () => { called = true; return { data: [], error: null } })
    expect(rows).toEqual([])
    expect(called).toBe(false)
  })

  it('エラーは握りつぶさず投げる', async () => {
    await expect(readAllPagesByIds<string>(['a'], async () => ({ data: null, error: new Error('bad') })))
      .rejects.toThrow('bad')
  })
})
