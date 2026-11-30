export type RpcError = { code?: string; message?: string; name?: string }
export type RpcResponse = { data?: unknown; error?: RpcError | null }
type StorageError = { name?: string; message?: string } | null

export type Scenario = {
  user?: { id: string } | null
  authError?: RpcError | null
  permissions?: string[] | null
  permissionError?: RpcError | null
  contract?: unknown
  contractError?: RpcError | null
  documents?: Array<Record<string, unknown>>
  documentsError?: RpcError | null
  draft?: { document_id: string; document_code: string; version: number; status: string }
  draftError?: RpcError | null
  finalized?: Record<string, unknown>
  finalizeError?: RpcError | null
  uploadError?: StorageError
}

const initialCounters = {
  permissionCalls: 0,
  detailCalls: 0,
  documentReads: 0,
  draftCalls: 0,
  uploads: 0,
  removes: 0,
  finalizeCalls: 0
}

let counters = { ...initialCounters }
let scenario: Scenario = {}

export function setScenario(next: Scenario): void {
  scenario = next
  counters = { ...initialCounters }
}

export function getCounters(): Readonly<typeof initialCounters> {
  return { ...counters }
}

type StorageApi = {
  from: (bucket: string) => {
    upload: (path: string, body: Uint8Array, options?: Record<string, unknown>) => Promise<{ error: StorageError }>
    remove: (paths: string[]) => Promise<{ error: StorageError }>
  }
}

export type MockClient = {
  auth: {
    getUser: () => Promise<{ data: { user: { id: string } | null }; error: RpcError | null }>
  }
  rpc: (name: string, args?: Record<string, unknown>) => Promise<RpcResponse>
  storage: StorageApi
}

export function createClient(url: string, key: string, options?: unknown): MockClient {
  void url
  void key
  void options

  return {
    auth: {
      getUser: async () => ({
        data: { user: scenario.user === undefined ? { id: 'test-user' } : scenario.user },
        error: scenario.authError ?? null
      })
    },
    rpc: async (name: string, args?: Record<string, unknown>): Promise<RpcResponse> => {
      void args
      switch (name) {
        case 'get_my_permissions':
          counters.permissionCalls += 1
          return { data: scenario.permissions ?? [], error: scenario.permissionError ?? null }
        case 'get_contract_detail':
          counters.detailCalls += 1
          return { data: scenario.contract ?? null, error: scenario.contractError ?? null }
        case 'list_contract_documents':
          counters.documentReads += 1
          return {
            data: { data: scenario.documents ?? [] },
            error: scenario.documentsError ?? null
          }
        case 'get_or_create_contract_document_draft':
          counters.draftCalls += 1
          return {
            data: scenario.draft ?? null,
            error: scenario.draftError ?? null
          }
        case 'finalize_contract_document':
          counters.finalizeCalls += 1
          return { data: scenario.finalized ?? null, error: scenario.finalizeError ?? null }
        default:
          return { data: null, error: { code: 'unexpected_rpc', message: name } }
      }
    },
    storage: {
      from: (bucket: string) => {
        void bucket
        return {
          upload: async (path: string, body: Uint8Array, options?: Record<string, unknown>) => {
            void path
            void body
            void options
            counters.uploads += 1
            return { error: scenario.uploadError ?? null }
          },
          remove: async (paths: string[]) => {
            void paths
            counters.removes += 1
            return { error: null }
          }
        }
      }
    }
  }
}
