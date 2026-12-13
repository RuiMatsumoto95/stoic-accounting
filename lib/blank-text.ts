/** 空文字・NULL・空白（全角スペースを含む）だけの値を空欄とみなす。仕訳帳と元帳の空欄検索で共通に使う。 */
export function isBlankText(value: string | null | undefined): boolean {
  return !(value ?? '').trim()
}
