import { getCounters, setScenario, type Scenario } from './_test/supabase-js.mock.ts'

Deno.env.set('SUPABASE_URL', 'https://edge-test.invalid.supabase.co')
Deno.env.set('SUPABASE_ANON_KEY', 'edge-test-anon-key')
Deno.env.set('SUPABASE_SECRET_KEYS', '{"default":"edge-test-secret-key"}')
Deno.env.set('INSTITUTION_LEGAL_NAME', 'Instituição Teste')
Deno.env.set('INSTITUTION_TRADE_NAME', 'Instituição Teste')
Deno.env.set('INSTITUTION_CNPJ', '00000000000191')
Deno.env.set('INSTITUTION_ADDRESS', 'Rua Teste, 1')
Deno.env.set('INSTITUTION_CITY', 'Santarém')
Deno.env.set('INSTITUTION_STATE', 'PA')
Deno.env.set('INSTITUTION_CONTACT', 'contato@teste.invalid')

type Handler = (request: Request) => Promise<Response> | Response

const originalServe = Deno.serve
let handler: Handler | null = null
;(Deno as unknown as { serve: (next: Handler) => unknown }).serve = (next: Handler) => {
  handler = next
  return { shutdown: async () => {} }
}
await import('./index.ts')
;(Deno as unknown as { serve: unknown }).serve = originalServe

if (!handler) throw new Error('Edge Function handler was not captured')

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message)
}

function assertEqual(actual: unknown, expected: unknown, label: string): void {
  if (actual !== expected) throw new Error(`${label}: expected ${String(expected)}, got ${String(actual)}`)
}

function assertNoDocumentEffects(label: string): void {
  const counters = getCounters()
  assertEqual(counters.draftCalls, 0, `${label} draftCalls`)
  assertEqual(counters.uploads, 0, `${label} uploads`)
  assertEqual(counters.removes, 0, `${label} removes`)
  assertEqual(counters.finalizeCalls, 0, `${label} finalizeCalls`)
}

function snapshotCourses(count: number): Array<Record<string, unknown>> {
  return Array.from({ length: count }, (_unused, index) => ({
    course_id: `00000000-0000-0000-0000-00000000010${index}`,
    course_code_snapshot: `CUR-${index + 1}`,
    course_name_snapshot: `Curso ${index + 1}`,
    course_workload_snapshot: 120,
    course_modality_snapshot: 'PRESENCIAL'
  }))
}

function contractItems(count: number): Array<Record<string, unknown>> {
  return Array.from({ length: count }, (_unused, index) => ({
    id: `00000000-0000-0000-0000-00000000020${index}`,
    position: index + 1,
    sale_item_id: null,
    course_name_snapshot: `Curso ${index + 1}`
  }))
}

const baseContract: Record<string, unknown> = {
  contract_id: '00000000-0000-0000-0000-000000000001',
  contract_code: 'CTR-2026-000001',
  status: 'DRAFT',
  student_code: 'ALU-2026-000001',
  student_name: 'Aluno Teste',
  contractor_name: 'Contratante Teste',
  contractor_cpf: '11144477735',
  contractor_phone: null,
  contractor_email: null,
  contractor_address: null,
  course_name_snapshot: 'Curso Escalar LEGACY',
  course_workload_snapshot: 120,
  course_modality_snapshot: 'PRESENCIAL',
  gross_value_snapshot: 1200,
  discount_value_snapshot: 100,
  net_value_snapshot: 1100,
  payment_method_snapshot: 'PIX',
  installments_snapshot: 1,
  commercial_notes_snapshot: null,
  offer_code_snapshot: null,
  offer_name_snapshot: null,
  offer_type_snapshot: null,
  price_plan_code_snapshot: null,
  commercial_payment_method_snapshot: null,
  pricing_model_snapshot: null,
  installment_count_commercial_snapshot: null,
  installment_amount_snapshot: null,
  cash_price_snapshot: null,
  enrollment_fee_snapshot: null,
  total_amount_snapshot: null,
  contract_notes: null,
  created_at: '2026-10-07T12:00:00.000Z',
  issued_at: null
}

function makeContract(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return { ...baseContract, ...overrides }
}

function finalDraft(): Scenario['draft'] {
  return {
    document_id: '00000000-0000-0000-0000-000000000030',
    document_code: 'DOC-CTR-2026-000001-V01',
    version: 1,
    status: 'DRAFT'
  }
}

function successfulScenario(overrides: Record<string, unknown> = {}): Scenario {
  return {
    permissions: ['contracts.documents.generate'],
    contract: makeContract(overrides),
    documents: [],
    draft: finalDraft(),
    finalized: { document_id: finalDraft()?.document_id, status: 'FINAL' }
  }
}

async function invoke(
  body: Record<string, unknown>,
  options: { authorization?: string | null; permission?: boolean } = {}
): Promise<{ status: number; payload: Record<string, unknown> }> {
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    Origin: 'https://profissionaliza-gestao.pages.dev'
  }
  if (options.authorization !== null) headers.Authorization = options.authorization ?? 'Bearer edge-test-token'
  const request = new Request('https://edge-test.invalid/generate-contract-document', {
    method: 'POST',
    headers,
    body: JSON.stringify(body)
  })
  const response = await (handler as Handler)(request)
  const payload = await response.json() as Record<string, unknown>
  return { status: response.status, payload }
}

Deno.test('A - LEGACY items=[] courses_snapshot=[] permanece elegível', async () => {
  setScenario(successfulScenario({ item_count: 0, items: [], courses_snapshot: [] }))
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 200, 'A status')
  assertEqual(result.payload.idempotent, false, 'A idempotent')
  const counters = getCounters()
  assertEqual(counters.draftCalls, 1, 'A draftCalls')
  assertEqual(counters.uploads, 1, 'A uploads')
  assertEqual(counters.finalizeCalls, 1, 'A finalizeCalls')
})

Deno.test('B - COURSE item_count=1 courses_snapshot=1 permanece elegível', async () => {
  setScenario(successfulScenario({
    item_count: 1,
    items: contractItems(1),
    courses_snapshot: snapshotCourses(1),
    course_name_snapshot: 'Curso Único'
  }))
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 200, 'B status')
  assertEqual(getCounters().uploads, 1, 'B uploads')
})

Deno.test('C - MULTIPLE com 2 cursos retorna 409 sem efeitos', async () => {
  setScenario(successfulScenario({
    item_count: 2,
    items: contractItems(2),
    courses_snapshot: snapshotCourses(2)
  }))
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 409, 'C status')
  assertEqual(result.payload.error, 'Multi-course contracts require CONTRACT_PF_V2 approval', 'C error')
  assertEqual(getCounters().documentReads, 0, 'C documentReads')
  assertNoDocumentEffects('C')
})

Deno.test('D - MULTIPLE com 5 cursos retorna 409 sem efeitos', async () => {
  setScenario(successfulScenario({
    item_count: 5,
    items: contractItems(5),
    courses_snapshot: snapshotCourses(5)
  }))
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 409, 'D status')
  assertEqual(getCounters().documentReads, 0, 'D documentReads')
  assertNoDocumentEffects('D')
})

Deno.test('E - payload manipulado pelo cliente não autoriza emissão', async () => {
  setScenario(successfulScenario({
    item_count: 2,
    items: contractItems(2),
    courses_snapshot: snapshotCourses(2)
  }))
  const result = await invoke({ contract_id: baseContract.contract_id, item_count: 1, courses_snapshot: [] })
  assertEqual(result.status, 409, 'E status')
  assertNoDocumentEffects('E')
})

Deno.test('F - snapshot inconsistente item_count=1 courses_snapshot=2 bloqueia', async () => {
  setScenario(successfulScenario({
    item_count: 1,
    items: contractItems(1),
    courses_snapshot: snapshotCourses(2)
  }))
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 409, 'F status')
  assertNoDocumentEffects('F')
})

Deno.test('F2 - contagem ausente com items=2 não autoriza emissão', async () => {
  setScenario(successfulScenario({
    items: contractItems(2),
    courses_snapshot: []
  }))
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 409, 'F2 status')
  assertNoDocumentEffects('F2')
})

Deno.test('F3 - course_display_mode=MULTIPLE bloqueia mesmo com contagens ausentes', async () => {
  setScenario(successfulScenario({
    items: [],
    courses_snapshot: [],
    course_display_mode: 'MULTIPLE'
  }))
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 409, 'F3 status')
  assertNoDocumentEffects('F3')
})

Deno.test('G - falha na leitura contratual retorna 404 genérico sem efeitos', async () => {
  setScenario({
    permissions: ['contracts.documents.generate'],
    contract: null,
    contractError: { code: 'P0002', message: 'internal read model details must not leak' }
  })
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 404, 'G status')
  assertEqual(result.payload.error, 'Contract not found or not authorized', 'G error')
  assert(!JSON.stringify(result.payload).includes('internal read model'), 'G leaked internal detail')
  assertEqual(getCounters().detailCalls, 1, 'G detailCalls')
  assertNoDocumentEffects('G')
})

Deno.test('H - requisição sem autenticação é negada sem efeitos', async () => {
  setScenario(successfulScenario())
  const result = await invoke({ contract_id: baseContract.contract_id }, { authorization: null })
  assertEqual(result.status, 401, 'H status')
  assertEqual(result.payload.error, 'Authentication required', 'H error')
  const counters = getCounters()
  assertEqual(counters.permissionCalls, 0, 'H permissionCalls')
  assertEqual(counters.detailCalls, 0, 'H detailCalls')
  assertNoDocumentEffects('H')
})

Deno.test('H2 - usuário sem permissão é negado sem efeitos', async () => {
  setScenario({ ...successfulScenario(), permissions: ['contracts.view'] })
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 403, 'H2 status')
  assertEqual(result.payload.error, 'Permission denied', 'H2 error')
  assertEqual(getCounters().permissionCalls, 1, 'H2 permissionCalls')
  assertEqual(getCounters().detailCalls, 0, 'H2 detailCalls')
  assertNoDocumentEffects('H2')
})

Deno.test('I - documento FINAL existente é recuperado sem mutação', async () => {
  const finalDocument = { id: 'doc-final', status: 'FINAL', document_code: 'DOC-FINAL' }
  setScenario({
    ...successfulScenario({ item_count: 0, items: [], courses_snapshot: [] }),
    documents: [finalDocument]
  })
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 200, 'I status')
  assertEqual(result.payload.idempotent, true, 'I idempotent')
  assertEqual(getCounters().documentReads, 1, 'I documentReads')
  assertNoDocumentEffects('I')
})

Deno.test('I2 - MULTIPLE com documento FINAL依然存在 não usa fluxo V1', async () => {
  setScenario({
    ...successfulScenario({
      item_count: 2,
      items: contractItems(2),
      courses_snapshot: snapshotCourses(2)
    }),
    documents: [{ id: 'doc-final', status: 'FINAL' }]
  })
  const result = await invoke({ contract_id: baseContract.contract_id })
  assertEqual(result.status, 409, 'I2 status')
  assertEqual(getCounters().documentReads, 0, 'I2 documentReads')
  assertNoDocumentEffects('I2')
})
