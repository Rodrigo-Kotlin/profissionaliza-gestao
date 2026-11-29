import { supabase } from '@/lib/supabase'
import { assertOnline, withTimeout } from '@/lib/offline'
import type { Database, Json } from '@/types/database.types'
import type {
  ContractListParams,
  ContractListResponse,
  ContractDetail,
  ContractItem,
  ContractTimelineResponse,
  ContractorDetail,
  ContractorSearchResponse,
  CreateContractResult,
  CreatePersonResult,
  ContractDocumentListResponse,
  DownloadContractDocumentResult,
  GenerateContractDocumentResult,
  ContractExecutionMethod,
  ContractExecutionListResponse,
  ContractExecutionResult,
  CompleteContractExecutionResult,
  PersonFormPayload,
  UpdatePersonPayload
} from './contracts-types'
import type { CancelContractInput, EditDraftInput } from './contracts-schemas'
import { normalizeContractSnapshotPresentation } from './contract-read-model'
import {
  normalizeCep,
  normalizeCpf,
  normalizeEmail,
  normalizePhone,
  normalizeState
} from '../students/students-utils'

type Functions = Database['public']['Functions']

type RpcArgs<K extends keyof Functions> = Functions[K] extends { Args: infer A } ? A : Record<string, never>
type RpcReturns<K extends keyof Functions> = Functions[K] extends { Returns: infer R } ? R : unknown

/**
 * Generic typed RPC wrapper. Contains one localized `as any` cast because
 * Supabase's generated Rpc function signature does not expose a fully typed
 * overload for every function name. All calls are otherwise type-safe through
 * the RpcArgs/RpcReturns helpers derived from database.types.ts.
 */
async function rpc<K extends keyof Functions>(
  fn: K,
  args?: RpcArgs<K>,
  timeoutMs?: number
): Promise<{ data: RpcReturns<K> | null; error: unknown }> {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const request = (supabase.rpc as any)(fn, args ?? {}) as Promise<unknown>
  const res = await (timeoutMs ? withTimeout(request, timeoutMs) : request)
  return res as { data: RpcReturns<K> | null; error: unknown }
}

function emptyToUndefined<T>(v: T | '' | null | undefined): T | undefined {
  return v === '' || v === null ? undefined : v
}

const FH = (v?: string | null) => (v === '' || v === null ? undefined : v)
const normalize = {
  cpf: (v?: string) => (v ? normalizeCpf(v) : undefined),
  email: (v?: string) => (v ? normalizeEmail(v) : undefined),
  phone: (v?: string) => (v ? normalizePhone(v) : undefined),
  cep: (v?: string) => (v ? normalizeCep(v) : undefined),
  state: (v?: string) => (v ? normalizeState(v) : undefined)
}

export const contractsService = {
  async createFromSale(input: {
    sale_id: string
    contractor_person_id: string
    contract_notes?: string
  }): Promise<CreateContractResult> {
    assertOnline()
    const { data, error } = await rpc('create_contract_from_sale', {
      p_sale_id: input.sale_id,
      p_contractor_person_id: input.contractor_person_id,
      p_contract_notes: emptyToUndefined(input.contract_notes)
    })
    if (error) throw error
    return data as CreateContractResult
  },

  async updateDraft(input: EditDraftInput & { contract_id: string }): Promise<CreateContractResult> {
    assertOnline()
    const { data, error } = await rpc('update_contract_draft', {
      p_contract_id: input.contract_id,
      p_contractor_person_id: input.contractor_person_id,
      p_contract_notes: input.contract_notes ?? ''
    })
    if (error) throw error
    return data as CreateContractResult
  },

  async issue(contractId: string): Promise<CreateContractResult> {
    assertOnline()
    const { data, error } = await rpc('issue_contract', { p_contract_id: contractId })
    if (error) throw error
    return data as CreateContractResult
  },

  async cancel(input: CancelContractInput & { contract_id: string }): Promise<CreateContractResult> {
    assertOnline()
    const { data, error } = await rpc('cancel_contract', {
      p_contract_id: input.contract_id,
      p_reason: input.cancellation_reason
    })
    if (error) throw error
    return data as CreateContractResult
  },

  async list(params: ContractListParams): Promise<ContractListResponse> {
    const { data, error } = await rpc('list_contracts', {
      p_search: emptyToUndefined(params.search),
      p_status: emptyToUndefined(params.status),
      p_seller_user_id: emptyToUndefined(params.seller_user_id),
      p_course_id: emptyToUndefined(params.course_id),
      p_date_from: emptyToUndefined(params.date_from),
      p_date_to: emptyToUndefined(params.date_to),
      p_page: params.page ?? 1,
      p_page_size: params.page_size ?? 25
    })
    if (error) throw error
    return data as ContractListResponse
  },

  async detail(contractId: string): Promise<ContractDetail> {
    const { data, error } = await rpc('get_contract_detail', { p_contract_id: contractId })
    if (error) throw error
    const detail = data as unknown as ContractDetail
    if (!data) return detail
    return { ...detail, ...normalizeContractSnapshotPresentation(detail) }
  },

  async timeline(contractId: string): Promise<ContractTimelineResponse> {
    const { data, error } = await rpc('get_contract_timeline', { p_contract_id: contractId })
    if (error) throw error
    return data as ContractTimelineResponse
  },

  async listItems(contractId: string): Promise<ContractItem[]> {
    const { data, error } = await rpc('list_contract_items', { p_contract_id: contractId })
    if (error) throw error
    return (data ?? []) as ContractItem[]
  },

  async listDocuments(contractId: string): Promise<ContractDocumentListResponse> {
    const { data, error } = await rpc('list_contract_documents', { p_contract_id: contractId })
    if (error) throw error
    return data as ContractDocumentListResponse
  },

  async generateDocument(contractId: string): Promise<GenerateContractDocumentResult> {
    assertOnline()
    const { data, error } = await supabase.functions.invoke('generate-contract-document', {
      body: { contract_id: contractId }
    })
    if (error) throw error
    return data as GenerateContractDocumentResult
  },

  async downloadDocument(documentId: string): Promise<DownloadContractDocumentResult> {
    const { data, error } = await supabase.functions.invoke('download-contract-document', {
      body: { document_id: documentId }
    })
    if (error) throw error
    return data as DownloadContractDocumentResult
  },

  async listExecutions(documentId: string): Promise<ContractExecutionListResponse> {
    const { data, error } = await rpc('list_contract_executions', { p_document_id: documentId })
    if (error) throw error
    return data as ContractExecutionListResponse
  },

  async createExecution(input: {
    document_id: string
    execution_method: ContractExecutionMethod
    signer_person_id: string
    signer_name_snapshot: string
    signed_at?: string | null
  }): Promise<ContractExecutionResult> {
    assertOnline()
    const { data, error } = await rpc('create_contract_execution', {
      p_contract_document_id: input.document_id,
      p_execution_method: input.execution_method,
      p_signer_person_id: input.signer_person_id,
      p_signer_name_snapshot: input.signer_name_snapshot,
      p_signed_at: input.signed_at ?? undefined
    })
    if (error) throw error
    return data as ContractExecutionResult
  },

  async uploadExecution(input: {
    execution_id: string
    file: File
    signed_at?: string | null
    evidence_json?: Record<string, unknown> | null
  }): Promise<ContractExecutionResult> {
    assertOnline()
    const form = new FormData()
    form.append('execution_id', input.execution_id)
    form.append('file', input.file)
    if (input.signed_at) form.append('signed_at', input.signed_at)
    if (input.evidence_json) form.append('evidence_json', JSON.stringify(input.evidence_json))
    const { data, error } = await withTimeout(
      supabase.functions.invoke('upload-contract-execution', { body: form }),
      45_000
    )
    if (error) throw error
    return data as ContractExecutionResult
  },

  async downloadExecution(executionId: string): Promise<DownloadContractDocumentResult> {
    const { data, error } = await supabase.functions.invoke('download-contract-execution', {
      body: { execution_id: executionId }
    })
    if (error) throw error
    return data as DownloadContractDocumentResult
  },

  async verifyExecution(input: {
    execution_id: string
    verification_method: 'GOV_BR_VALIDAR_MANUAL' | 'PHYSICAL_IN_PERSON'
    verification_notes?: string | null
    signed_at: string
    evidence_json?: Record<string, unknown> | null
  }): Promise<ContractExecutionResult> {
    assertOnline()
    const { data, error } = await rpc('verify_contract_execution', {
      p_execution_id: input.execution_id,
      p_verification_method: input.verification_method,
      p_verification_notes: input.verification_notes ?? undefined,
      p_signed_at: input.signed_at,
      p_evidence_json: input.evidence_json ? input.evidence_json as Json : undefined
    }, 15_000)
    if (error) throw error
    return data as ContractExecutionResult
  },

  async rejectExecution(input: { execution_id: string; rejection_reason: string }): Promise<ContractExecutionResult> {
    assertOnline()
    const { data, error } = await rpc('reject_contract_execution', {
      p_execution_id: input.execution_id,
      p_rejection_reason: input.rejection_reason
    }, 15_000)
    if (error) throw error
    return data as ContractExecutionResult
  },

  async completeExecution(executionId: string): Promise<CompleteContractExecutionResult> {
    assertOnline()
    const { data, error } = await rpc('complete_contract_from_verified_execution', {
      p_execution_id: executionId
    })
    if (error) throw error
    return data as CompleteContractExecutionResult
  },

  async searchContractorPeople(input: { query?: string; limit?: number }): Promise<ContractorSearchResponse> {
    const { data, error } = await rpc('search_contractor_people', {
      p_query: emptyToUndefined(input.query),
      p_limit: input.limit ?? 8
    })
    if (error) throw error
    return data as ContractorSearchResponse
  },

  async createPerson(input: PersonFormPayload): Promise<CreatePersonResult> {
    assertOnline()
    const { data, error } = await rpc('create_person', {
      p_full_name: input.full_name,
      p_preferred_name: FH(input.preferred_name),
      p_cpf: normalize.cpf(input.cpf),
      p_rg: FH(input.rg),
      p_birth_date: FH(input.birth_date),
      p_email: normalize.email(input.email),
      p_phone: normalize.phone(input.phone),
      p_whatsapp: normalize.phone(input.whatsapp),
      p_postal_code: normalize.cep(input.postal_code),
      p_street: FH(input.street),
      p_number: FH(input.number),
      p_complement: FH(input.complement),
      p_district: FH(input.district),
      p_city: FH(input.city),
      p_state: normalize.state(input.state),
      p_emergency_contact_name: FH(input.emergency_contact_name),
      p_emergency_contact_phone: normalize.phone(input.emergency_contact_phone),
      p_notes: FH(input.notes)
    })
    if (error) throw error
    return data as CreatePersonResult
  },

  async getContractorDetail(personId: string): Promise<ContractorDetail> {
    const { data, error } = await rpc('get_contractor_detail', { p_person_id: personId })
    if (error) throw error
    return data as ContractorDetail
  },

  async updatePerson(input: UpdatePersonPayload): Promise<{ person_id: string; updated: boolean }> {
    assertOnline()
    const { data, error } = await rpc('update_person', {
      p_person_id: input.person_id,
      p_full_name: input.full_name,
      p_preferred_name: FH(input.preferred_name),
      p_birth_date: FH(input.birth_date),
      p_email: normalize.email(input.email),
      p_phone: normalize.phone(input.phone),
      p_whatsapp: normalize.phone(input.whatsapp),
      p_postal_code: normalize.cep(input.postal_code),
      p_street: FH(input.street),
      p_number: FH(input.number),
      p_complement: FH(input.complement),
      p_district: FH(input.district),
      p_city: FH(input.city),
      p_state: normalize.state(input.state),
      p_emergency_contact_name: FH(input.emergency_contact_name),
      p_emergency_contact_phone: normalize.phone(input.emergency_contact_phone),
      p_notes: FH(input.notes)
    })
    if (error) throw error
    return data as { person_id: string; updated: boolean }
  }
}
