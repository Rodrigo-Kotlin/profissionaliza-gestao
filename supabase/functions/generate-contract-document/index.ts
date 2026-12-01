import { createClient } from 'npm:@supabase/supabase-js@2.56.1'
import {
  buildContractDocumentPayload,
  canonicalize,
  CONTRACT_DOCUMENT_TYPE,
  CONTRACT_TEMPLATE_VERSION,
  sha256Hex,
  type ContractDocumentContract
} from '../_shared/contract-document.ts'
import { getInstitutionSnapshot } from '../_shared/institution.ts'
import { renderContractPdf } from '../_shared/contract-pdf.ts'
import { getSupabaseSecretKey } from '../_shared/supabase-admin.ts'
import { corsHeaders, originIsPresentAndDenied } from '../_shared/cors.ts'

const json = (body: unknown, status = 200, origin: string | null = null) => new Response(JSON.stringify(body), {
  status,
  headers: { ...corsHeaders(origin), 'Content-Type': 'application/json' }
})

Deno.serve(async (request) => {
  const origin = request.headers.get('Origin')
  if (originIsPresentAndDenied(origin)) return json({ error: 'Origin not allowed' }, 403, origin)
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(origin) })
  if (request.method !== 'POST') return json({ error: 'Method not allowed' }, 405, origin)

  const authorization = request.headers.get('Authorization')
  if (!authorization) return json({ error: 'Authentication required' }, 401, origin)
  const supabaseUrl = Deno.env.get('SUPABASE_URL')
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY')
  if (!supabaseUrl || !anonKey) return json({ error: 'Server configuration error' }, 500, origin)

  const userClient = createClient(supabaseUrl, anonKey, { global: { headers: { Authorization: authorization } } })
  let adminClient: ReturnType<typeof createClient>
  try {
    adminClient = createClient(supabaseUrl, getSupabaseSecretKey())
  } catch {
    return json({ error: 'Server configuration error' }, 500, origin)
  }
  const { data: authData, error: authError } = await userClient.auth.getUser()
  if (authError || !authData.user) return json({ error: 'Authentication required' }, 401, origin)

  const { data: permissions, error: permissionError } = await userClient.rpc('get_my_permissions')
  if (permissionError || !(permissions as string[] | null)?.includes('contracts.documents.generate')) {
    return json({ error: 'Permission denied' }, 403, origin)
  }

  let body: { contract_id?: string }
  try { body = await request.json() } catch { return json({ error: 'Invalid JSON body' }, 400, origin) }
  if (!body.contract_id) return json({ error: 'contract_id is required' }, 400, origin)

  const { data: contractData, error: contractError } = await userClient.rpc('get_contract_detail', { p_contract_id: body.contract_id })
  if (contractError || !contractData) return json({ error: 'Contract not found or not authorized' }, 404, origin)
  const contract = contractData as unknown as ContractDocumentContract
  if (contract.status !== 'DRAFT') return json({ error: 'Only draft contracts can generate documents' }, 409, origin)
  const contractWithItems = contractData as unknown as {
    item_count?: number | null
    courses_snapshot?: unknown[] | null
    items?: unknown[] | null
    course_display_mode?: string | null
  }
  const rawItemCount = contractWithItems.item_count
  const itemCount = typeof rawItemCount === 'number' && Number.isFinite(rawItemCount) ? rawItemCount : 0
  const snapshotCount = Array.isArray(contractWithItems.courses_snapshot) ? contractWithItems.courses_snapshot.length : 0
  const itemsCount = Array.isArray(contractWithItems.items) ? contractWithItems.items.length : 0
  if (
    itemCount > 1
    || snapshotCount > 1
    || itemsCount > 1
    || contractWithItems.course_display_mode === 'MULTIPLE'
  ) {
    return json({ error: 'Multi-course contracts require CONTRACT_PF_V2 approval' }, 409, origin)
  }

  const { data: existingData, error: existingError } = await userClient.rpc('list_contract_documents', { p_contract_id: body.contract_id })
  if (existingError) return json({ error: 'Unable to read contract documents' }, 502, origin)
  const existing = (existingData as { data?: Array<Record<string, unknown>> } | null)?.data ?? []
  const finalDocument = existing.find((document) => document.status === 'FINAL')
  if (finalDocument) return json({ document: finalDocument, idempotent: true }, 200, origin)

  const payloadBase = buildContractDocumentPayload(contract, getInstitutionSnapshot(Deno.env))
  const payloadForDraft = payloadBase
  const { data: draftData, error: draftError } = await userClient.rpc('get_or_create_contract_document_draft', {
    p_contract_id: body.contract_id,
    p_document_type: CONTRACT_DOCUMENT_TYPE,
    p_template_version: CONTRACT_TEMPLATE_VERSION,
    p_document_payload: payloadForDraft
  })
  if (draftError || !draftData) return json({ error: 'Unable to prepare document draft' }, 502, origin)
  const draft = draftData as { document_id: string; document_code: string; version: number; status: string }
  if (draft.status === 'FINAL') return json({ document: draft, idempotent: true }, 200, origin)

  const payload = buildContractDocumentPayload(contract, getInstitutionSnapshot(Deno.env), draft.version, draft.document_code)
  const canonicalPayload = canonicalize(payload)
  const canonicalPayloadHash = await sha256Hex(canonicalPayload)
  payload.document.canonicalPayloadHash = canonicalPayloadHash
  const pdfBytes = await renderContractPdf(payload)
  const originalSha256 = await sha256Hex(pdfBytes)
  const path = `contracts/${body.contract_id}/v${draft.version}/original.pdf`

  let uploadError = (await adminClient.storage.from('contract-documents').upload(path, pdfBytes, {
    contentType: 'application/pdf',
    cacheControl: '3600',
    upsert: false
  })).error
  if (uploadError) {
    await adminClient.storage.from('contract-documents').remove([path])
    uploadError = (await adminClient.storage.from('contract-documents').upload(path, pdfBytes, {
      contentType: 'application/pdf', cacheControl: '3600', upsert: false
    })).error
  }
  if (uploadError) {
    console.error('contract document upload failed', { code: uploadError.name ?? 'storage_error' })
    return json({ error: 'Unable to store contract document' }, 502, origin)
  }

  const { data: finalizedData, error: finalizeError } = await userClient.rpc('finalize_contract_document', {
    p_document_id: draft.document_id,
    p_document_payload: payload,
    p_canonical_payload_hash: canonicalPayloadHash,
    p_original_file_path: path,
    p_original_file_name: 'original.pdf',
    p_original_file_size: pdfBytes.byteLength,
    p_original_sha256: originalSha256
  })
  if (finalizeError || !finalizedData) {
    await adminClient.storage.from('contract-documents').remove([path])
    console.error('contract document finalization failed', { code: finalizeError?.code ?? 'database_error' })
    return json({ error: 'Unable to finalize contract document' }, 502, origin)
  }

  return json({ document: finalizedData, idempotent: false }, 200, origin)
})
