'use client'

import { createContext, useCallback, useContext, useEffect, useMemo, useState } from 'react'
import { usePathname } from 'next/navigation'
import { useCompany } from './CompanyContext'
import { isActiveCsvImportJob, watchCsvImportJobs, type CsvImportJob } from '@/lib/csv-import-jobs'

type JobList = {
  jobs: CsvImportJob[] | null
  failed: boolean
  refresh: () => void
}

function sameJobs(previous: CsvImportJob[] | null, next: CsvImportJob[]) {
  return previous !== null && previous.length === next.length && previous.every((job, index) => {
    const other = next[index]
    return job.id === other.id && job.company_id === other.company_id && job.period_id === other.period_id
      && job.batch_id === other.batch_id && job.request_id === other.request_id && job.status === other.status
      && job.error_code === other.error_code && job.error_source_row === other.error_source_row
  })
}

export function useCsvImportJobList(companyId: string, batchId?: string, enabled = true): JobList {
  const [version, setVersion] = useState(0)
  const refresh = useCallback(() => setVersion(v => v + 1), [])
  const [snapshot, setSnapshot] = useState<{
    companyId: string; batchId?: string; jobs: CsvImportJob[] | null; failed: boolean
  } | null>(null)
  useEffect(() => {
    if (!enabled) return
    return watchCsvImportJobs({ companyId, batchId },
      jobs => setSnapshot(previous => {
        if (previous?.companyId === companyId && previous.batchId === batchId && sameJobs(previous.jobs, jobs)) {
          return previous.failed ? { ...previous, failed: false } : previous
        }
        return { companyId, batchId, jobs, failed: false }
      }),
      () => setSnapshot(previous => {
        if (previous?.companyId === companyId && previous.batchId === batchId) {
          return previous.failed ? previous : { ...previous, failed: true }
        }
        return { companyId, batchId, jobs: null, failed: true }
      }),
    )
  }, [companyId, batchId, enabled, version])
  const current = enabled && snapshot?.companyId === companyId && snapshot.batchId === batchId ? snapshot : null
  return useMemo(() => ({ jobs: current?.jobs ?? null, failed: current?.failed ?? false, refresh }), [current, refresh])
}

const CsvImportJobsContext = createContext<JobList>({ jobs: null, failed: false, refresh: () => {} })
const jobRoutes = new Set(['/csv-import', '/journals', '/ledger', '/subsidiary-ledger', '/settings'])

export function CsvImportJobsProvider({ children }: { children: React.ReactNode }) {
  const { id } = useCompany()
  const pathname = usePathname()
  const state = useCsvImportJobList(id, undefined, jobRoutes.has(pathname))
  return <CsvImportJobsContext.Provider value={state}>{children}</CsvImportJobsContext.Provider>
}

export function useCompanyCsvImportJobs() {
  return useContext(CsvImportJobsContext)
}

export function useCsvImportPeriodInProgress(periodId?: string | null) {
  const { jobs } = useCompanyCsvImportJobs()
  return Boolean(periodId && jobs?.some(job => job.period_id === periodId && isActiveCsvImportJob(job)))
}
