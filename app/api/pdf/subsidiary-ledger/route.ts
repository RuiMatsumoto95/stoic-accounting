import type { NextRequest } from 'next/server'
import { ledgerPdfResponse } from '@/lib/pdf/ledger-route'

export const runtime = 'nodejs'

export function GET(req: NextRequest) {
  return ledgerPdfResponse(req, 'subsidiary')
}
