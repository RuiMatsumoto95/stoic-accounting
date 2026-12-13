import { beforeEach, describe, expect, it, vi } from 'vitest'
import { readCompanyEntryCycles, saveCompanyEntryCycle } from '@/lib/entry-cycle-rpc'

const mock = vi.hoisted(() => ({ fetch: vi.fn(), assert: vi.fn() }))
vi.mock('@/lib/company-guard', () => ({ assertActiveCompany: mock.assert }))
vi.mock('@/lib/supabase', async () => {
  const { createClient } = await import('@supabase/supabase-js')
  return { supabase: createClient('http://127.0.0.1:1', 'fixture-anon-key', {
    global: { fetch: mock.fetch },
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  }) }
})

beforeEach(() => {
  vi.resetAllMocks()
})

describe('処理サイクルRPCのHTTP経路', () => {
  it('会社を照合してから保存RPCへPOSTする', async () => {
    mock.fetch.mockResolvedValue(new Response(null, { status: 204 }))
    await saveCompanyEntryCycle('fixture-company', {
      cycle: 'MONTHLY', deadlineRule: 'NEXT_MONTH_END', graceDays: 0, effectiveFrom: '2099-01-02',
    })
    expect(mock.assert).toHaveBeenCalledWith('fixture-company')
    expect(mock.assert).toHaveBeenCalledBefore(mock.fetch)
    const [url, init] = mock.fetch.mock.calls[0]
    expect(String(url)).toContain('/rest/v1/rpc/save_company_entry_cycle')
    expect(init.method).toBe('POST')
    expect(JSON.parse(init.body)).toEqual({
      p_company_id: 'fixture-company', p_effective_from: '2099-01-02',
      p_cycle: 'MONTHLY', p_deadline_rule: 'NEXT_MONTH_END', p_grace_days: 0,
    })
  })

  it('設定履歴を件数付きで読み取り、空履歴を取得失敗と区別する', async () => {
    mock.fetch.mockResolvedValueOnce(new Response('[]', {
      headers: { 'Content-Type': 'application/json', 'Content-Range': '*/0' },
    }))
    expect(await readCompanyEntryCycles('fixture-company')).toEqual([])
    const [url, init] = mock.fetch.mock.calls[0]
    expect(new URL(url).searchParams.get('order')).toBe('effective_from.desc')
    expect(new Headers(init.headers).get('prefer')).toContain('count=exact')
    mock.fetch.mockResolvedValueOnce(new Response('[]', { headers: { 'Content-Type': 'application/json' } }))
    await expect(readCompanyEntryCycles('fixture-company')).rejects.toThrow('取得件数が一致しません')
  })
})
