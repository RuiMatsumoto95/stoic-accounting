import { AccountingError, ERROR_CODES, isAppError } from '@/lib/errors'
import { updateJournalEntry } from '@/lib/journal-save'
import { useToast } from '@/lib/toast'

type JournalEdit = Omit<Parameters<typeof updateJournalEntry>[0], 'companyId'> & {
  isOpeningBalance: boolean | null | undefined
}

export function useJournalEditSave(companyId: string, closed: boolean) {
  const toast = useToast()

  return async function saveJournalEdit({ isOpeningBalance, ...input }: JournalEdit): Promise<boolean> {
    if (closed) throw new AccountingError(ERROR_CODES.PERIOD_CLOSED.code, ERROR_CODES.PERIOD_CLOSED.message)
    if (isOpeningBalance) {
      toast.error(ERROR_CODES.OPENING_BALANCE_EDIT_FORBIDDEN.message)
      return false
    }

    try {
      await updateJournalEntry({ ...input, companyId })
      return true
    } catch (error) {
      toast.error(isAppError(error) ? error.message : '保存に失敗しました。再度お試しください。')
      // 呼び出し元にエラーを返し、編集中の入力と理由を表示できるようにする。
      throw error
    }
  }
}
