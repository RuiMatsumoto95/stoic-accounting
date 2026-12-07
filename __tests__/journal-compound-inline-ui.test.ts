import { beforeEach, describe, expect, it, vi } from 'vitest'
import { Children, isValidElement, type ReactNode, type ReactElement, type ComponentProps } from 'react'

// journal-reference-ui.test.ts と同じ方法：DOM を使わず、コンポーネントのハンドラーを直接呼ぶ。
// ブラウザーのフォーカス・IME・見た目は実機確認が必要。
const hooks = vi.hoisted(() => {
  let slots: unknown[] = []
  let cursor = 0
  let mounted = false
  let effects: (() => unknown)[] = []
  return {
    reset() { slots = []; cursor = 0; mounted = false; effects = [] },
    begin() { cursor = 0 },
    flush() { mounted = true; const pending = effects; effects = []; pending.forEach(effect => effect()) },
    useState<T>(initial: T | (() => T)) {
      const index = cursor++
      if (!(index in slots)) slots[index] = typeof initial === 'function' ? (initial as () => T)() : initial
      return [slots[index] as T, (next: T | ((current: T) => T)) => {
        slots[index] = typeof next === 'function' ? (next as (current: T) => T)(slots[index] as T) : next
      }] as const
    },
    useRef<T>(initial: T) {
      const index = cursor++
      if (!(index in slots)) slots[index] = { current: initial }
      return slots[index] as { current: T }
    },
    useEffect(effect: () => unknown) { if (!mounted) effects.push(effect) },
  }
})

vi.mock('react', async importOriginal => ({
  ...await importOriginal<typeof import('react')>(),
  useState: hooks.useState,
  useRef: hooks.useRef,
  useEffect: hooks.useEffect,
  useCallback: <T,>(callback: T) => callback,
  useImperativeHandle: () => {},
  forwardRef: <P,>(render: (props: P, ref: null) => ReactNode) => (props: P) => render(props, null),
}))
vi.mock('@/contexts/FiscalPeriodContext', () => ({ useCurrentPeriod: () => ({ period: { id: 'p', start_date: '2026-01-01', end_date: '2026-12-31' } }) }))
vi.mock('@/contexts/CompanyContext', () => ({ useCompany: () => ({ id: 'fixture-company' }) }))
vi.mock('@/contexts/CsvImportJobsContext', () => ({ useCsvImportPeriodInProgress: () => false }))
vi.mock('@/contexts/DisplaySettingsContext', () => ({ useDisplaySettings: () => [{ showSubAccount: false, showTaxClass: false }] }))
vi.mock('@/lib/tax-codes', () => ({ getTaxMethod: async () => 'EXEMPT', getAllTaxCodes: async () => [], filterTaxCodes: () => [] }))
vi.mock('@/lib/supabase', () => ({ supabase: {} }))
vi.mock('@/lib/toast', () => ({ useToast: () => ({ error: vi.fn() }) }))

import InlineCompoundEditRow from '@/components/journals/InlineCompoundEditRow'
import JournalLineRow from '@/components/journals/JournalLineRow'
import JournalForm, { type JournalEntryWithLines } from '@/components/journals/JournalForm'

type ElementProps = {
  children?: ReactNode
  onClick?: () => unknown
  onKeyDown?: (event: unknown) => void
  ['aria-label']?: string
}

function elements(node: ReactNode): ReactElement<ElementProps>[] {
  return Children.toArray(node).flatMap(child => isValidElement<ElementProps>(child)
    ? [child, ...elements(child.props.children)] : [])
}
function mount(render: () => ReactNode) {
  const rerender = () => { hooks.begin(); return render() }
  rerender()
  hooks.flush()
  return rerender
}
function button(node: ReactNode, label: string) {
  const found = elements(node).find(item => item.props.onClick && String(item.props.children) === label)
  if (!found?.props.onClick) throw new Error(`ボタンがありません: ${label}`)
  return found.props.onClick
}
const text = (node: ReactNode) => elements(node)
  .map(item => Children.toArray(item.props.children).filter(child => typeof child === 'string').join('')).join('|')

const accounts = [
  { id: 'rent', name: '地代家賃', code: '723', type: 'expense', parent_id: null, default_tax_code: null, account_aliases: [] },
  { id: 'prepaid', name: '前払費用', code: '161', type: 'expense', parent_id: null, default_tax_code: null, account_aliases: [] },
  { id: 'owner', name: '事業主貸', code: '291', type: 'expense', parent_id: null, default_tax_code: null, account_aliases: [] },
]
// 借方2明細・貸方1明細の複合仕訳（行番号は借方・貸方が交互）
const compound: JournalEntryWithLines = {
  id: 'e1', date: '2026-01-01', description: '', supplement: null, reference_number: 1, is_opening_balance: false,
  journal_lines: [
    { id: 'l1', line_number: 1, side: 'DEBIT', account_id: 'rent', amount: 29709, tax_code: null, description: null, accounts: null },
    { id: 'l2', line_number: 2, side: 'CREDIT', account_id: 'prepaid', amount: 99030, tax_code: null, description: null, accounts: null },
    { id: 'l3', line_number: 3, side: 'DEBIT', account_id: 'owner', amount: 69321, tax_code: null, description: null, accounts: null },
  ],
}

function props(overrides: Partial<ComponentProps<typeof InlineCompoundEditRow>> = {}): ComponentProps<typeof InlineCompoundEditRow> {
  return { entry: compound, accounts, allTaxCodes: [], taxMethod: 'EXEMPT', onSave: vi.fn().mockResolvedValue(true), onCancel: vi.fn(), ...overrides }
}

beforeEach(() => { hooks.reset(); vi.clearAllMocks() })

describe('複合仕訳の行内編集', () => {
  it('保存時は借方を先に、各側の順序を保って渡す', async () => {
    const p = props()
    const render = mount(() => InlineCompoundEditRow(p))
    await button(render(), '保存')()
    expect(p.onSave).toHaveBeenCalledOnce()
    const [updated, reference] = vi.mocked(p.onSave).mock.calls[0]
    expect(updated.journal_lines.map(l => [l.side, l.account_id, l.amount, l.line_number])).toEqual([
      ['DEBIT', 'rent', 29709, 1], ['DEBIT', 'owner', 69321, 2], ['CREDIT', 'prepaid', 99030, 3],
    ])
    expect(reference).toBe(1)
  })
  it('貸借が一致しないときは保存せず、理由を表示する', async () => {
    const p = props({ entry: { ...compound, journal_lines: compound.journal_lines.slice(0, 2) } })
    const render = mount(() => InlineCompoundEditRow(p))
    await button(render(), '保存')()
    expect(p.onSave).not.toHaveBeenCalled()
    expect(text(render())).toContain('借方合計と貸方合計が一致していません。')
  })
  it('借方+で空の明細を足すと科目未選択で保存できず、各側の最後の1行は削除できない', async () => {
    const p = props()
    const render = mount(() => InlineCompoundEditRow(p))
    button(render(), '借方+')()
    await button(render(), '保存')()
    expect(p.onSave).not.toHaveBeenCalled()
    expect(text(render())).toContain('借方3行目の科目を選択してください。')
    const labels = elements(render()).map(item => item.props['aria-label'])
    expect(labels).not.toContain('貸方1行目を削除')
    expect(labels).toContain('借方1行目を削除')
  })
  it('Escで取り消し、変換中のEscは取り消さない', () => {
    const p = props()
    const render = mount(() => InlineCompoundEditRow(p))
    const fieldset = elements(render()).find(item => item.props['aria-label'] === '複合仕訳の編集')!
    const key = (isComposing: boolean) => ({
      key: 'Escape', preventDefault: vi.fn(), stopPropagation: vi.fn(), target: { tagName: 'INPUT' },
      nativeEvent: { key: 'Escape', isComposing, keyCode: isComposing ? 229 : 27 },
    })
    fieldset.props.onKeyDown?.(key(true))
    expect(p.onCancel).not.toHaveBeenCalled()
    fieldset.props.onKeyDown?.(key(false))
    expect(p.onCancel).toHaveBeenCalledOnce()
  })
  it('保存の失敗理由を表示し、入力は残す', async () => {
    const p = props({ onSave: vi.fn().mockRejectedValue(new Error('x')) })
    const render = mount(() => InlineCompoundEditRow(p))
    await button(render(), '保存')()
    expect(text(render())).toContain('保存に失敗しました。再度お試しください。')
    await button(render(), '保存')()
    expect(p.onSave).toHaveBeenCalledTimes(2)
  })
})

describe('複合仕訳フォームの貸借左右', () => {
  it('借方・貸方の列ごとに明細を並べ、各側の最後の1行は削除できない', () => {
    const render = mount(() => JournalForm({ accounts, editTarget: compound, onNewAdd: vi.fn(), onNewCommit: vi.fn(), onNewRollback: vi.fn(), onEditSave: vi.fn(), onCancel: vi.fn() }))
    const rows = elements(render()).filter(item => item.type === JournalLineRow) as unknown as ReactElement<ComponentProps<typeof JournalLineRow>>[]
    expect(rows.map(r => [r.props.line.side, r.props.sideIndex, r.props.canRemove])).toEqual([
      ['DEBIT', 0, true], ['DEBIT', 1, true], ['CREDIT', 0, false],
    ])
    expect(text(render())).toContain('＋ 借方行を追加')
    expect(text(render())).toContain('＋ 貸方行を追加')
  })
})
