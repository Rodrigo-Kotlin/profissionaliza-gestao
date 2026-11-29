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
  alterado. A assinatura e o comportamento de `create_contract_from_sale`
  permanecem os mesmos.
- Esta etapa é estrutural: não cria itens automaticamente, não altera
  Enrollments e não implementa `ONLINE_CATALOG`. A validação da procedência de
  `sale_item_id` e a gravação dos itens ficam para uma RPC futura e confiável.
- A consolidação dos snapshots atuais de `contracts` em um campo
  `courses_snapshot` é dependência futura e não é realizada aqui.

### Arquivos desta fase

```text
supabase/migrations/20261128090000_phase2_8a6_4_6_contract_items_core.sql
supabase/tests/contract_items_core_phase_2_8a_6_4_6.sql
```

A migration está pendente de aplicação em Production. O smoke usa
`BEGIN`/`ROLLBACK`, não persiste fixtures e foi executado com sucesso em
ambiente PostgreSQL isolado e descartável, com as migrations aplicadas e
fixtures sintéticas. Nenhuma validação ou mutação foi feita em Production.

## Cuidado com db reset remoto

**NÃO** executar `npx supabase db reset --linked` sem autorização explícita. Esse comando é destrutivo e é proibido no Production controlado. Use o banco local para resets.
