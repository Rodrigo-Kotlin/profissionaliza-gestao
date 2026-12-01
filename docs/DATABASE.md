# Banco de Dados

## Visão geral

O banco utiliza **Supabase/PostgreSQL** com migrations versionadas em `supabase/migrations/`. O histórico Git deve permitir reconstruir a evolução do banco.

## Migrations

Cada migration cria/alteram o schema de forma idempotente e versionada por nome com timestamp:

```text
supabase/migrations/
  20260831000100_phase1_foundation.sql
```

### Conexão remota

```bash
npx supabase login
npx supabase link --project-ref <PROJECT_REF>
```

Docker não é necessário neste workflow. A validação remota ocorre contra o projeto Supabase Production controlado; testes destrutivos devem usar o banco local.

### Executar migrations

```bash
# Verificar status local vs remoto
npx supabase migration list

# Preview antes de aplicar (obrigatório)
npx supabase db push --dry-run

# Aplicar migrations
npx supabase db push
```

### Criar nova migration

Nunca modifique retrospectivamente uma migration já aplicada. Sempre crie uma nova:

```bash
npx supabase migration new <descricao>
```

Padrão de nome: `YYYYMMDDHHMMSS_<descricao>.sql`.

### Popular seed

Execute `supabase/seed.sql` pelo SQL Editor ou por um fluxo de seed local. O seed contém **apenas dados fictícios**: papéis, permissões e configurações básicas.

### Primeira conta ADMIN

1. Crie o primeiro usuário pelo Supabase Auth.
2. Atribua o papel `ADMIN` pelo SQL Editor com contexto privilegiado:

```sql
insert into public.user_roles (user_id, role_id)
select u.id, r.id
from auth.users u
cross join public.roles r
where u.email = 'admin@exemplo.com'
  and r.code = 'ADMIN'
on conflict do nothing;
```

Depois do bootstrap, a gestão de RBAC deve ocorrer apenas por usuários com `users.manage`.

## Princípios de modelagem

- **UUID** como chave primária.
- **Timestamps** `created_at` / `updated_at` em todas as tabelas.
- **RLS habilitado** em toda tabela.
- **Soft delete** para dados operacionais quando aplicável.
- Sem PII desnecessária; valores sensíveis protegidos por RLS.

## Convenções

- Nomes de tabelas em `snake_case`, plural.
- Constraints e índices nomeados de forma explícita.
- Funções `SECURITY DEFINER` apenas quando necessário, com `search_path` fixo e grants mínimos.

## RLS

Políticas baseadas em `has_role`, `has_permission`, `is_admin` e `get_my_permissions`. O acesso é definido no banco, nunca apenas na UI. Ver `docs/RBAC.md`.

## Gerar tipos TypeScript

Após aplicar migrations, gerar os tipos a partir do schema remoto:

```bash
npx supabase gen types --lang typescript --linked > src/types/database.types.ts
```

O arquivo `src/types/database.types.ts` é gerado automaticamente e não deve ser editado manualmente. O client Supabase em `src/lib/supabase.ts` utiliza esses tipos para queries tipadas.

## Seed

`supabase/seed.sql` contém apenas dados fictícios. Nunca versionar dumps de produção, backups ou credenciais.

## Fase 2.1 — Master Data (pessoas, alunos, responsáveis)

### Identidade central `people`

`public.people` é a identidade central de qualquer pessoa do sistema. Uma pessoa
existe **uma única vez**; os dados pessoais **não** são duplicados em `students`.
A tabela `students` referencia `people` por `people_id` e contém apenas atributos
de aluno (código, status, data de registro, origem, observações).

### Masking de dados sensíveis (LGPD)

O masking é decidido **no backend** por meio de RPCs `SECURITY DEFINER`:

- Usuários com `students.view` recebem CPF/telefone/whatsapp/e-mail/endereço
  **mascarados**.
- Apenas quem possui `students.view_sensitive` recebe os valores completos.
- O frontend **nunca** recebe o valor completo para mascarar — ele apenas exibe o
  que o back end retorna.
- `public.people` **não** possui `select` direto para `authenticated`.
- As funções de masking são `mask_cpf`, `mask_phone` e `mask_email` (no banco).

### RPCs de domínio (acesso controlado)

Leituras e escritas de alunos/responsáveis ocorrem por RPCs, não por
`select * from people`:

| Função | Permissão exigida | Finalidade |
| --- | --- | --- |
| `create_student` | `students.create` | Cria aluno reutilizando `people` por CPF |
| `update_student` | `students.edit` | Edita dados da pessoa (CPF imutável) |
| `change_student_status` | `students.manage_status` | Transição de status + histórico + motivo |
| `search_students` | `students.view` | Busca filtrada/paginada + masking |
| `get_student_detail` | `students.view` | Perfil completo + masking |
| `list_guardians` | `guardians.view` | Responsáveis de um aluno |
| `link_guardian` / `unlink_guardian` | `guardians.manage` | Vínculo/desvínculo de responsável |
| `get_student_history` | `students.view` | Histórico de status |
| `student_kpis` | `dashboard.view` | Indicadores reais de alunos |

Todas as RPCs validam `auth.uid()`, checam permissão via `has_permission`,
definem `search_path = pg_catalog, public`, `set row_security = off` e concedem
`execute` apenas para `authenticated` (com revoke para `public`/`anon`).

### Regras de domínio

- **CPF** é normalizado (11 dígitos) com partial unique index `WHERE cpf IS NOT NULL`.
- **Aluno** (student) tem código `ALU-YYYY-NNNNNN` via sequence `student_code_seq`.
- **Status**: `PRE_CADASTRO`, `ATIVO`, `INATIVO`, `CANCELADO`, `CONCLUIDO`.
  - `students.manage_status` exige **motivo** para `INATIVO`, `CANCELADO` e `CONCLUIDO`.
- **Responsáveis**: `student_guardians` tem `unique(student_id, guardian_person_id)`,
  no máximo 1 `is_primary_contact = true` e 1 `is_financial_responsible = true`
  por aluno (partial unique indexes).
- **Auditoria** registra apenas `fields_changed`, status, código e ids — **nunca**
  CPF/RG/telefone completo/endereço em metadata.

### Migrations desta fase

```text
supabase/migrations/20260902000100_phase2_1_people_students.sql
supabase/migrations/20260902100000_phase2_1_student_update.sql
```

Ambas já aplicadas ao projeto remoto controlado (linked ref `epjshcgsjvrydwuyqixi`).

## Fase 2.4 — Contracts

### Modelo

`public.contracts` nasce obrigatoriamente de uma `sales` **CONFIRMED**
(`sale_id NOT NULL UNIQUE`, 1:0..1). Configurações comerciais e acadêmicas são
snapshots (`course_name_snapshot`, `course_workload_snapshot`, etc.) e o
contratante vem de `public.people` via `contractor_person_id`.

Ciclo de vida:

```text
DRAFT ──emitir──▶ PENDING_SIGNATURE ──assinar──▶ SIGNED
  │                    │
  └─────cancelar───────┴──────▶ CANCELED
```

- `DRAFT` / `PENDING_SIGNATURE` são canceláveis; `SIGNED` e `CANCELED` são terminais.
- Código `CTR-YYYY-NNNNNN` via sequence `contract_code_seq` global e
  concorrente-segura; o ano compõe apenas o prefixo e a sequence não é
  reiniciada anualmente.
- `status` é `text` com CHECK constraint (não ENUM do PostgreSQL).
- Auditoria e transições são **100% server-side** via RPCs; o frontend nunca grava
  em `contracts` diretamente.

### RPCs de domínio

| Função | Permissão exigida | Finalidade |
| --- | --- | --- |
| `create_contract_from_sale` | `contracts.create` | Cria DRAFT a partir da venda (owner ou view_all) |
| `update_contract_draft` | `contracts.edit_draft` | Edita rascunho (reusabilidade do contractor + `person_id` reset) |
| `issue_contract` | `contracts.issue` | Emite (DRAFT → PENDING_SIGNATURE) |
| `mark_contract_signed` | `contracts.mark_signed` | Registra assinatura (PENDING_SIGNATURE → SIGNED) |
| `cancel_contract` | `contracts.cancel` | Cancela com motivo obrigatório |
| `list_contracts` | `contracts.view` | Lista filtrada/paginada + masking |
| `get_contract_detail` | `contracts.view` | Detalhe com snapshots e dados sensíveis conforme permissão |
| `get_contract_timeline` | `contracts.view` | Timeline de `audit_logs` do contrato |
| `search_contractor_people` | `contracts.view` | Busca de pessoas como contratantes (CPF/telefone sempre mascarados) |
| `create_person` | `people.create` | Cadastro de pessoa com reuso por CPF exato (`{ person_id, reused }`) |
| `get_sale_detail` | `sales.view` | Estendida: `contract_id`, `contract_code`, `contract_status` |

Regras de acesso:

- Ownership do vendedor: contrato criado por quem tem `contracts.create` **e** é
  `seller_user_id` da venda, **ou** quem tem `contracts.view_all` (`GERENTE_COMERCIAL`+).
- Todo fluxo valida estado na origem: emitir exige DRAFT, assinar exige
  PENDING_SIGNATURE, cancelar exige DRAFT/PENDING_SIGNATURE.
- Auditoria de pessoas sem PII; timeline do contrato reflete apenas eventos
  `contracts.*` (`created`, `updated_draft`, `issued`, `signed`, `canceled`).

### Migrations desta fase

```text
supabase/migrations/20260910210000_phase2_4_contracts_core.sql
supabase/migrations/20260910210001_phase2_4_contracts_rpcs.sql
```

Ambas aplicadas ao projeto remoto controlado (linked ref `epjshcgsjvrydwuyqixi`), Local = Remote.

## Fase 2.8A.6.4.6 — Contract Items Core

### Modelo

`public.contract_items` é a base relacional para `1 Contract -> N Contract Items`.
Cada linha congela um snapshot imutável de curso (`course_code_snapshot`,
`course_name_snapshot`, `course_workload_snapshot`, `course_modality_snapshot`)
e mantém `course_id` como referência ao catálogo. `sale_item_id` é opcional e
registra a procedência quando o item vem de uma venda; contratos históricos
podem ter `NULL` nessa coluna.

Campos e integridade:

- `position >= 1`, única por contrato (`contract_id, position`).
- Um mesmo curso não pode repetir no contrato (`contract_id, course_id`).
- Um `sale_item_id` não pode ser reutilizado em outro item (índice único parcial
  `WHERE sale_item_id IS NOT NULL`).
- `course_name_snapshot` não pode ficar em branco; workload, quando informado,
  deve ser `> 0`; modalidade, quando informada, é `PRESENCIAL`, `ONLINE` ou
  `HIBRIDO`.
- FKs: `contract_id -> contracts(id) ON DELETE RESTRICT`,
  `sale_item_id -> sale_items(id) ON DELETE RESTRICT`,
  `course_id -> courses(id) ON DELETE RESTRICT` e
  `created_by -> auth.users(id) ON DELETE SET NULL`.
- Índice adicional em `course_id`; não há índice redundante apenas em
  `contract_id` porque as constraints únicas já cobrem essa coluna.
- Não há colunas monetárias por item (`ITEM_PRICE_ALLOCATION_NOT_DEFINED`,
  `ITEM_DISCOUNT_ALLOCATION_NOT_DEFINED`), nem `updated_at`/`updated_by`.

### Acesso, ownership e imutabilidade

- RLS habilitado, zero policies e nenhum grant de tabela para `public`, `anon`
  ou `authenticated`.
- A leitura ocorre apenas pela RPC `list_contract_items(p_contract_id uuid)`,
  `SECURITY DEFINER`, com `search_path = pg_catalog, public` e
  `row_security = off`. Exige `auth.uid()` e `contracts.view`; respeita o mesmo
  limite de ownership de `contracts`/`get_contract_detail`: vendedor da venda ou
  `contracts.view_all`. Contratos históricos sem itens retornam `[]`.
- `execute` concedido a `authenticated` e `service_role`; revogado de `public`
  e `anon`. `created_by` não é exposto pela RPC.
- Trigger `contract_items_guard_mutation` bloqueia `UPDATE` e `DELETE` de
  snapshots. A única exceção é a ação referencial
  `created_by -> auth.users(id) ON DELETE SET NULL`, que o PostgreSQL executa
  como `UPDATE` e apenas zera `created_by`; qualquer outra alteração é
  rejeitada. Não há bypass para papéis de API, inclusive `service_role`.

### Compatibilidade histórica e limitações

- Não há backfill: contratos já emitidos/assinados permanecem com snapshots
  escalares em `contracts` e continuam retornando uma lista vazia pela RPC.
- Nenhum contrato, documento FINAL, hash, matrícula, venda ou PDF existente é
  alterado. A assinatura e a compatibilidade LEGACY/COURSE de
  `create_contract_from_sale` permanecem os mesmos; a nova projeção só atua na
  criação de contratos futuros.
- A criação de itens agora é feita apenas pela RPC confiável de contratos,
  dentro da mesma transação do contrato. Enrollments não são alterados e
  `ONLINE_CATALOG` continua bloqueado no backend.
- A consolidação dos snapshots atuais de `contracts` em um campo
  `courses_snapshot` é tratada na Fase 2.8A.6.4.7, sem backfill e sem Writer.

### Arquivos desta fase

```text
supabase/migrations/20261128090000_phase2_8a6_4_6_contract_items_core.sql
supabase/tests/contract_items_core_phase_2_8a_6_4_6.sql
```

A migration `20261128090000` está aplicada em Production (45/45 migrations
sincronizadas). O smoke usa `BEGIN`/`ROLLBACK` e não persiste fixtures; o smoke
completo não foi executado em Production por ausência de usuário sem
`contracts.view`, sendo substituído por sonda transacional mínima de leitura.
Nenhum contrato, documento, hash ou matrícula foi alterado em Production.

## Fase 2.8A.6.4.7 — Contract Snapshot (Etapa 01)

### Modelo e validação

- `contracts.courses_snapshot JSONB NOT NULL DEFAULT '[]'::jsonb` com CHECK
  `jsonb_typeof(courses_snapshot) = 'array'` e validação estrutural adicional.
- Cada elemento aceita **exatamente** as chaves `position`, `course_id`,
  `course_code_snapshot`, `course_name_snapshot`, `course_workload_snapshot` e
  `course_modality_snapshot`. Não há valor monetário, CPF ou outro dado pessoal
  no snapshot.
- `position` e workload são inteiros positivos (`<= 2147483647`); `course_id` é
  UUID canônico e único no array; nome não pode ficar em branco; modalidade é
  `PRESENCIAL`, `ONLINE`, `HIBRIDO` ou `null`. A ordem canônica é `position` e,
  como desempate documentado, `course_id`. Posições devem ser únicas e
  estritamente crescentes; **não é exigida contiguidade** (`1, 3` é válido).
- `_validate_contract_courses_snapshot(jsonb)` é `IMMUTABLE`, `SECURITY
  INVOKER`, com `search_path = pg_catalog, public`. Não consulta tabelas,
  catálogo, relógio ou estado de sessão. `EXECUTE` foi revogado de `public`,
  `anon` e `authenticated`, e concedido a `service_role`. Isso é necessário
  porque o PostgreSQL verifica `EXECUTE` da função do CHECK contra o papel que
  faz `INSERT`/`UPDATE`; `service_role` já possui DML direto em `contracts`, e
  as RPCs de escrita usam o proprietário `postgres`.
- `[]` em contrato histórico significa **LEGACY**: a fonte da verdade continua
  sendo o snapshot escalar em `contracts`. Nunca significa ausência do curso e
  nunca autoriza backfill.

### Imutabilidade

- Trigger `contracts_guard_courses_snapshot` (`BEFORE UPDATE`, `SECURITY
  DEFINER`, `row_security = off`) rejeita qualquer mudança da coluna, inclusive
  por papéis de API. Atualizações legítimas de DRAFT (contratante/notas) e as
  transições `DRAFT → PENDING_SIGNATURE → SIGNED` não tocam a coluna e seguem
  funcionando.
- O writer local materializa `courses_snapshot` no `INSERT` de `contracts` e
  cria os `contract_items` na mesma transação. A projeção suporta LEGACY,
  COURSE e 1–5 itens estruturais, mas o backend rejeita `ONLINE_CATALOG` e
  qualquer contrato MULTIPLE até `CONTRACT_PF_V2`, aprovação jurídica e o
  desenho de N matrículas.
- Para LEGACY sem `sale_items`, é criado um Contract Item sintético com
  `sale_item_id = NULL`; snapshots válidos da Sale têm precedência e não há
  backfill. A partir da Fase 2.8A.6.4.10, apenas para venda LEGACY sem
  `offer_id` e com snapshot de modalidade/carga ausente, o writer completa os
  campos nulos a partir do curso quando a modalidade é inequívoca e compatível
  (`PRESENCIAL`, `ONLINE` ou `HIBRIDO`). Modalidade ambígua, curso ausente ou
  snapshot inválido falham explicitamente; nenhum valor é inventado.
- Para COURSE, o único Sale Item é a fonte do Contract Item e do snapshot
  acadêmico. O writer exige posições contíguas `1..N`, cursos distintos,
  snapshots válidos e presença de `sales.course_id` na coleção.

### Leitura aditiva

- `get_contract_detail(p_contract_id uuid)` mantém assinatura, todas as chaves
  anteriores, RBAC, ownership, máscara de PII e vínculo de matrícula. Acrescenta
  `courses_snapshot`, `items` (via `list_contract_items`) e `item_count`, sem
  JOIN multiplicador e sem nova rota de autorização.
- `list_contracts(...)` mantém assinatura, filtro escalar, um contrato por linha,
  `total`/`page`/`page_size` e o limite de paginação. O filtro por curso passa a
  usar `EXISTS` em `contract_items` sem duplicar linhas. A ordenação passou a
  incluir `c.id` como desempate de `created_at`, estabilizando páginas. Acrescenta
  apenas `item_count`, `course_display_mode` e `course_summary`; o JSONB completo
  não é carregado na listagem.
- `course_display_mode` é `LEGACY`, `SINGLE` ou `MULTIPLE` e descreve apenas a
  quantidade de cursos congelados — nunca o tipo comercial da venda.
- O normalizador puro `src/features/contracts/contract-read-model.ts` deriva
  `items`, `courses`, `item_count`, `course_display_mode`, `course_summary` e
  `item_count_matches_courses`. Ele usa o mesmo conjunto exato de seis chaves do
  SQL e associa itens por `course_id` (com `position` como desempate), nomeando
  divergências de `position`, `course_id`, código, nome, carga e modalidade.
  Divergências são expostas para auditoria, nunca corrigidas automaticamente.
  Nenhuma leitura consulta catálogo vivo, rede ou relógio.

### Estado desta etapa

- Migrations:
  `supabase/migrations/20261129090000_phase2_8a6_4_7_contract_snapshot.sql`.
  Ela está alinhada em Production como migration 45/45, com
  `courses_snapshot` presente. A migration desta etapa é
  `supabase/migrations/20261130090000_phase2_8a6_4_8_contract_snapshot_writer.sql`
  e permanece apenas local.
- Smoke transacional:
  `supabase/tests/contract_snapshot_phase_2_8a_6_4_7.sql`, com `BEGIN`/
  `ROLLBACK`, sem `COMMIT`, fixtures apenas em transação e limpeza explícita de
  `request.jwt.claim.sub` e `request.jwt.claims`.
- Resultado do smoke: `SQL_VALIDATED` em ambiente isolado (Etapa 03); nenhuma
  execução em Production.
- Nenhum contrato, item, documento FINAL, hash, matrícula ou PDF foi alterado em
  Production.

## Fase 2.8A.6.4.8 — Contract Creation Multi-Item (implementação local)

- `create_contract_from_sale(uuid, uuid, text)` mantém assinatura, grants,
  `SECURITY DEFINER`, `search_path`, `row_security`, ownership, lock da Sale,
  estado `CONFIRMED`, unicidade `contracts.sale_id` e envelope de retorno.
- `_build_contract_items_from_sale(uuid)` é interno e não possui EXECUTE para
  papéis de API. Ordena por `position, id`, exige posições `1..N`, valida
  snapshots sem consultar catálogo e constrói a projeção de itens e o JSONB
  acadêmico de seis chaves.
- `courses_snapshot` é preenchido diretamente no `INSERT` de `contracts`; os
  itens são inseridos e a auditoria `contracts.created` registra `item_count`,
  `course_ids` e `contract_item_ids`. Qualquer falha reverte tudo.
- `sales.course_id` continua obrigatório e deve pertencer aos Sale Items.
  Não há colunas monetárias por item nem rateio; os marcadores de política
  financeira permanecem.
- `issue_contract`, os dois RPCs de document draft, a Edge Function e a helper
  de matrícula possuem bloqueio defensivo para contratos MULTIPLE. Nenhum PDF
  V1, documento FINAL ou matrícula singular pode representar vários cursos.
- Smoke local: `supabase/tests/contract_snapshot_writer_phase_2_8a_6_4_8.sql`,
  com atores e fixtures sintéticos em `BEGIN`/`ROLLBACK`, sem contagens fixas de
  Production e sem dependência de usuário real sem permissão.

### Revisão independente (Etapa 02)

- Corrigido o teste de imutabilidade do smoke: a tentativa anterior atualizava
  `[]` para `[]` (no-op) e não exercitava o guard; agora usa um snapshot válido
  e diferente.
- Corrigida a ACL do validador: `service_role` mantém `EXECUTE` porque o
  PostgreSQL verifica essa permissão durante `INSERT`/`UPDATE` do CHECK.
- Corrigida a estabilidade da paginação (`created_at desc, id desc`) e a
  robustez das asserções de lista (busca pelo código sintético, sem depender da
  posição da linha).
- O normalizador TypeScript passou a rejeitar chaves extras, respeitar o limite
  superior de `position` e reportar divergências campo a campo.
- Nenhuma RPC de escrita, documento FINAL, hash, matrícula, PDF ou Edge Function
  foi alterado na revisão.

### Versionamento, PR e validação isolada (Etapa 03)

- Branch `feature/phase2-8a6-4-7-contract-snapshot`, baseline `84af4ef`,
  commits `eae7efa` (implementação) e `d24e7a4` (smoke corrigido para
  `jsonb_array_length`). PR #37, base `main`, sem merge.
- Quality gates locais: `646 PASS` em 57 arquivos, `typecheck`, `lint`,
  `audit --omit=dev` sem vulnerabilidades, build com `VITE_APP_ENV=production`,
  `supabase db lint --linked` sem erros e `git diff --check` limpo.
- Validação SQL isolada no PR temporário #38 (workflow descartável, commit
  `7091b35`, run `46326972557`, job `141547910336`, Supabase CLI 2.116.0).
  `supabase db reset` aplicou **45 migrations** (44 + a nova): `new_migration=1`,
  coluna `NO:'[]'::jsonb`, CHECK e trigger presentes.
- ACL em runtime: `postgres` e `service_role` com `EXECUTE` no validador;
  `authenticated` e `anon` sem `EXECUTE`; `PUBLIC` com zero entradas `EXECUTE` na
  ACL; execução direta como `service_role` retornou `t`.
- Smoke: `NOTICE: contract snapshot smoke passed`, sequência `BEGIN`/`DO`/
  `ROLLBACK`, sem `COMMIT`, exit code zero. Após o rollback: `contract_items=0`,
  `non_legacy_snapshots=0` e `temporary_roles=0`; `supabase stop` concluído.
- PR #38 foi encerrado sem merge e a branch temporária foi excluída. O workflow
  temporário não existe em `main` nem na branch da feature.
- A sonda histórica de `2026-11-30T00:11:57Z` foi supersedida pela validação
  read-only posterior: `courses_snapshot_exists=1`, `applied_migrations=45`,
  `contracts_count=12`, `contract_items_count=0`, `scalar_course_filled=12`,
  `final_docs=4`, `legal_text_pending=4`; as assinaturas de
  `get_contract_detail` e `list_contracts` permanecem inalteradas.

### Arquivos desta etapa

```text
supabase/migrations/20261129090000_phase2_8a6_4_7_contract_snapshot.sql
supabase/tests/contract_snapshot_phase_2_8a_6_4_7.sql
supabase/migrations/20261130090000_phase2_8a6_4_8_contract_snapshot_writer.sql
supabase/tests/contract_snapshot_writer_phase_2_8a_6_4_8.sql
src/features/contracts/contract-read-model.ts
src/features/contracts/contract-read-model.test.ts
docs/DATABASE.md
```

## Fase 2.8A.6.4.10 — Compatibilidade contratual legada (correção local)

- Migration forward-only:
  `supabase/migrations/20261130120000_phase2_8a6_4_10_legacy_contract_compatibility.sql`.
  Ela não altera a migration 46 homologada nem o SHA
  `2ecd9f8c72d2b17fcf64729595d79603d260c91da63e8cd0a59146d1694cd9e7`.
- Causa-raiz: o writer da 2.8A.6.3 (e anteriores) usava o curso vivo
  (`courses.modality` e `courses.workload_hours`) para vendas não comerciais.
  A migration 46 passou a exigir os snapshots acadêmicos completos da Sale; três
  vendas LEGACY `CONFIRMED`, sem contrato, têm modalidade e carga nulas e
  passaram a falhar.
- Regra de compatibilidade: o fallback para o curso só ocorre quando há zero
  `sale_items`, `offer_id` é nulo e o snapshot correspondente é nulo. Snapshots
  presentes e válidos sempre prevalecem. Modalidade de curso fora de
  `PRESENCIAL`/`ONLINE`/`HIBRIDO`, curso ausente, snapshot inválido ou venda
  comercial com zero itens falham com erro explícito.
- As proteções `COURSE` e `MULTIPLE` permanecem: itens exigem snapshots
  completos, `ONLINE_CATALOG` e `CONTRACT_PF_V2` continuam bloqueados, e
  `issue_contract`, drafts documentais e matrícula continuam rejeitando
  contratos com múltiplos cursos.
- Nenhuma tabela é reescrita, nenhum backfill é executado e nenhum dado de Sale,
  Contract, Contract Item, documento ou matrícula é alterado.
- Smoke transacional:
  `supabase/tests/contract_snapshot_writer_legacy_phase_2_8a_6_4_10.sql`, com
  `BEGIN`/`ROLLBACK`, sem `COMMIT`, cobrindo os cenários LEGACY, COURSE,
  MULTIPLE, contagem inconsistente, snapshot manipulado, contrato existente,
  repetição e falha de leitura.
- Validação isolada em runner efêmero (runs `46489876279` e `46491447912`,
  artefato final em `f508062`): com apenas a migration 46, o smoke falhou em
  `Legacy sale academic snapshots are incomplete`; após aplicar a migration 47,
  `migration_47=1`, `migrations=47`, `NOTICE: legacy contract compatibility
  smoke passed`, `BEGIN`/`DO`/`ROLLBACK`, exit code zero. Depois do rollback:
  `contracts=0`, `contract_items=0`, `contract_documents=0`, `enrollments=0`,
  `temporary_roles=0`. O SHA da migration 46 foi conferido antes da execução.
- Integração ao PR #39 por `fast-forward` a partir de `adfecb3`: HEAD passou a
  `8f3b366`, mantendo a migration 46 byte-idêntica. O SHA canonical do blob da
  migration 47 executado no CI é
  `a7e3e182b4f645fc91ae985531e2005c6e79930d764410bf060be552c7a7aad2` (o
  checkout Windows converte CRLF e produz `bb2fa74407fa6ff4aa7588e318bf31bb1c10646c4d6b5ca178e7ad0c3438d282`).
- Validação conjunta em banco efêmero (run `46658559053`): as 47 migrations
  foram aplicadas em ordem (`migrations=47`, `migration_46=1`, `migration_47=1`,
  `last_version=20261130120000`) sobre baseline sintético
  `sales=15`, `contracts=12`, status `DRAFT:2,PENDING_SIGNATURE:4,SIGNED:6`.
  Os três smokes rodaram no mesmo banco com `ON_ERROR_STOP=1`: 4.8
  (`smoke48_exit=0`, `contract snapshot writer smoke passed`), 4.6.3
  (`smoke463_exit=0`, `contract snapshot compatibility static smoke passed` e
  `commercial Sale RPC static smoke passed`) e 4.10
  (`smoke410_exit=0`, `legacy contract compatibility smoke passed`). Todos
  emitiram `BEGIN`/`ROLLBACK`, nenhum `COMMIT`, nenhum warning de arquivo
  ignorado e os deltas de integridade final foram idênticos ao baseline.
- Para manter a asserção 4.6.3 compatível com a regra da 47, o cenário LEGACY
  incompleto passou a usar nome de curso em branco — ainda rejeitado — enquanto
  a ausência de modalidade/carga é coberta pelo fallback controlado do smoke
  4.10. O guard comercial original permanece inalterado.
- Limitação de auditoria: o evento `contracts.created` registra `course_ids`,
  `item_count` e snapshots, mas não identifica se um item LEGACY veio de
  snapshots explícitos ou do fallback controlado do catálogo. A correção não
  altera esse contrato documental. Recomendação aditiva, fora deste escopo:
  incluir `items_source` (`SALE_ITEM`, `LEGACY_SNAPSHOT`,
  `LEGACY_CATALOG_FALLBACK`) no metadata do evento em migration futura.
- Production não foi alterada: sem `db push`, sem aplicação das migrations 46/47
  no projeto linked, sem deploy de Edge Function e sem merge na `main`.

## Etapa 03 — homologação complementar

- O `npm audit --omit=dev` inicial encontrou duas entradas: `react-router`
  transitivo em `7.18.3` (alto, GHSA-2rq8-3rm6-2w8f/CVE-2026-139995 e
  advisories relacionados de prototype pollution/XSS) e `react-router-dom`
  direto em `7.18.3` (moderado). O aplicativo é SPA com `createBrowserRouter`,
  sem SSR/RSC, mas a correção mínima compatível foi aplicada para `7.18.7`,
  atualizando também `react-router`; `npm audit --omit=dev` passou com zero
  vulnerabilidades e `npm ls` ficou sem problemas.
- Homologação Edge integrada no run
  `46680581823`: banco efêmero com 47 migrations, Edge Function servida
  localmente e usuários criados pelo GoTrue Admin API. LEGACY e COURSE
  retornaram HTTP 200; MULTIPLE de 2 e 5 cursos e payload inconsistente
  retornaram HTTP 409; anônimo 401; sem permissão 403; não proprietário 404;
  repetição idempotente HTTP 200. O run marcou
  `EDGE_INTEGRATION_RUNTIME_PASS`, com `multiple_document_rows=0` para os
  bloqueios MULTIPLE. O teste unitário Deno também passou.
- Concorrência real com duas sessões PostgreSQL no mesmo run:
  `session_a_exit=0`, `session_b_exit=3`, `concurrency_contracts=1`,
  `concurrency_items=1`, `concurrency_audits=1`,
  `concurrency_enrollments=0`, com `CONCURRENCY_RUNTIME_PASS`. A segunda
  sessão foi rejeitada após o lock/guarda de duplicidade; não houve contrato,
  item, auditoria ou matrícula parcial adicional.
- A auditoria de backup de Production permanece somente leitura e sem
  evidência nova de PITR/restauração: `PRODUCTION_BACKUP_NOT_VERIFIED`.
  Nenhum backup, restore, migration, deploy ou mutação foi executado.

## Cuidado com db reset remoto

**NÃO** executar `npx supabase db reset --linked` sem autorização explícita. Esse comando é destrutivo e é proibido no Production controlado. Use o banco local para resets.
