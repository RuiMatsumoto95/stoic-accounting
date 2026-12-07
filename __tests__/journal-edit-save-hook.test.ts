import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PostgrestError } from '@supabase/supabase-js'
import { companyDb } from './helpers/company-supabase'

vi.mock('@/lib/supabase', () => ({ supabase: { from: vi.fn(), rpc: vi.fn() } }))
vi.mock('@/lib/toast', () => ({ useToast: () => ({ error: toastError }) }))
vi.mock('@/contexts/CsvImportJobsContext', () => ({ useCsvImportPeriodInProgress: () => false }))

import { registerActiveCompany } from '@/lib/company-guard'
import { ERROR_CODES } from '@/lib/errors'
import { supabase } from '@/lib/supabase'
import { useJournalEditSave } from '@/lib/use-journal-edit-save'

const toastError = vi.fn()
const edit = {
  entryId: 'entry', isOpeningBalance: false, date: '2026-11-30', description: '検証仕訳',
  lines: [{ side: 'DEBIT' as const, account_id: 'debit', amount: '1.25' }, { side: 'CREDIT' as const, account_id: 'credit', amount: '1.25' }],
}
const version = '2026-11-30T01:02:03.123456+00:00'

beforeEach(() => {
  vi.resetAllMocks()
  registerActiveCompany('company')
  vi.stubGlobal('document', { cookie: 'sa_company_id=company' })
  const fixture = companyDb({ journal_entries: [{ id: 'entry', company_id: 'company' }, { id: 'other-entry', company_id: 'other' }] })
  vi.mocked(supabase.from).mockImplementation(table => fixture.client.from(table))
})
afterEach(() => { registerActiveCompany(null); vi.unstubAllGlobals() })

describe('仕訳の行内保存フック', () => {
  it('旧呼び出しの引数を保ち、版指定時はマイクロ秒を維持する', async () => {
    vi.mocked(supabase.rpc).mockResolvedValue({ success: true, error: null, data: null, count: null, status: 204, statusText: 'No Content' })
    const save = useJournalEditSave('company', false)
    await expect(save(edit)).resolves.toBe(true)
    expect(vi.mocked(supabase.rpc).mock.calls[0][1]).not.toHaveProperty('p_expected_updated_at')
    await expect(save({ ...edit, expectedUpdatedAt: version })).resolves.toBe(true)
    expect(supabase.rpc).toHaveBeenLastCalledWith('update_journal_entry', expect.objectContaining({ p_expected_updated_at: version }))
    await expect(save({ ...edit, expectedUpdatedAt: null })).resolves.toBe(true)
    expect(supabase.rpc).toHaveBeenLastCalledWith('update_journal_entry', expect.objectContaining({ p_expected_updated_at: null }))
  })

  it('作業中の会社と仕訳の所属会社を照合する', async () => {
    const save = useJournalEditSave('company', false)
    await expect(save({ ...edit, entryId: 'other-entry' })).rejects.toMatchObject({ code: 'COMPANY_MISMATCH' })
    document.cookie = 'sa_company_id=other'
    await expect(save(edit)).rejects.toMatchObject({ code: 'STALE_COMPANY' })
    expect(supabase.rpc).not.toHaveBeenCalled()
  })

  it('ENTRY_MODIFIED をトーストに表示し、呼び出し元にも返す', async () => {
    const error = new PostgrestError({ code: 'P0001', message: 'ENTRY_MODIFIED', details: '', hint: '' })
    vi.mocked(supabase.rpc).mockResolvedValue({ success: false, error, data: null, count: null, status: 400, statusText: 'Bad Request' })
    await expect(useJournalEditSave('company', false)({ ...edit, expectedUpdatedAt: version })).rejects.toMatchObject({ code: 'ENTRY_MODIFIED' })
    expect(toastError).toHaveBeenCalledWith(ERROR_CODES.ENTRY_MODIFIED.message)
  })

  it('確定済みの期と期首残高仕訳を保存しない', async () => {
    await expect(useJournalEditSave('company', true)(edit)).rejects.toMatchObject({ code: 'PERIOD_CLOSED' })
    await expect(useJournalEditSave('company', false)({ ...edit, isOpeningBalance: true })).resolves.toBe(false)
    expect(supabase.rpc).not.toHaveBeenCalled()
  })
})
