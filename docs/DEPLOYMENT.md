# Deployment — Cloudflare Pages + Supabase

Guia de publicação do **Profissionaliza Gestão**. O frontend é um SPA/PWA (React 19 + Vite) publicado via **Cloudflare Pages** conectado ao GitHub. O backend (PostgreSQL + Auth/RLS/RBAC) permanece no **Supabase**.

Nenhuma alteração é feita no banco por este processo — deploys de schema continuam via migrations do Supabase (`npx supabase db push`), conforme `docs/DATABASE.md`.

## Índice

1. [Arquitetura de deployment](#arquitetura-de-deployment)
2. [Pré-requisitos](#pré-requisitos)
3. [Preparação do repositório](#preparação-do-repositório)
4. [Configuração no Cloudflare Dashboard](#configuração-no-cloudflare-dashboard)
5. [Variáveis de ambiente](#variáveis-de-ambiente)
6. [Configuração de Auth no Supabase](#configuração-de-auth-no-supabase)
7. [Roteamento SPA e headers](#roteamento-spa-e-headers)
8. [Node versão](#node-versão)
9. [Validando antes de publicar](#validando-antes-de-publicar)
10. [Publicação e previews](#publicação-e-previews)
11. [Checagem pós-publicação](#checagem-pós-publicação)
12. [Segurança](#segurança)
13. [Ambientes futuros](#ambientes-futuros)

## Arquitetura de deployment

```
GitHub (main) ──► Cloudflare Pages (Git Integration)
   │                    │ build: npm run build
   │                    │ output: dist/
   │                    │ Node 22+
   └── env (VITE_*)     └── hosting estático + PWA
                              │
                              ▼
                    Supabase (URL + anon key)
                    Auth · RLS · RBAC · schema
```

- **Git Integration** é o mecanismo de deploy único. Não há etapa de deploy na GitHub Actions (a CI existente executa apenas lint/typecheck/test/build).
- Cada **branch** e **Pull Request** gera um **preview** com URL própria (`<hash>.<project>.pages.dev`).
- O branch de produção é `main`.

## Pré-requisitos

- Conta **Cloudflare** com acesso ao dashboard.
- Repositório GitHub `Rodrigo-Kotlin/profissionaliza-gestao` (este).
- Projeto Supabase Production controlado (ref `epjshcgsjvrydwuyqixi`).
- Acesso ao dashboard do Supabase para ajustar Auth.

## Preparação do repositório

Os arquivos já incluídos:

- `public/_redirects` — roteamento SPA (qualquer rota cai em `index.html`).
- `public/_headers` — headers de segurança (`CSP`, `Permissions-Policy`, `X-Content-Type-Options`, `Referrer-Policy`, `X-Frame-Options`).
- `.node-version` (`22`) + `engines.node` no `package.json` — consistência de versão em local/CI/Cloudflare.
- `VITE_APP_ENV` — `development` local ou `production` remoto; valores desconhecidos falham.
- `src/lib/env.ts` — helper central de ambiente.

Garanta que `.env.local` esteja ignorado (já está) e que nenhum segredo seja versionado.

## Configuração no Cloudflare Dashboard

1. Acesse **Workers & Pages → Create → Pages → Connect to Git**.
2. Autorize o GitHub App para o repositório `Rodrigo-Kotlin/profissionaliza-gestao` (se ainda não autorizado).
3. Configure o projeto:
   - **Production branch**: `main`
   - **Build command**: `npm run build`
   - **Output directory**: `dist`
   - **Build system / Node**: versão 22 ou superior (ou `22` em `.node-version`)
4. Salve o projeto. O nome gerado define a URL — registre o hostname real (ex.: `profissionaliza-gestao.pages.dev`).

Uma primeira build será disparada automaticamente ao conectar.

## Variáveis de ambiente

Configure no dashboard (**Settings → Environment Variables**) para o ambiente
Production apontando para o projeto remoto controlado. Não existe STAGING neste
momento. Preview deve ser usado apenas com smoke seguro e nunca com fixtures
destrutivos.

> Estado atual: o projeto remoto é classificado como Production controlado e
> ainda contém dados históricos de QA/piloto. A expansão para dados reais exige
> classificação manual, aprovação jurídica e checklist operacional.

| Variável | Valor |
| --- | --- |
| `VITE_SUPABASE_URL` | URL do projeto Supabase Production controlado |
| `VITE_SUPABASE_ANON_KEY` | Chave **anon** pública do projeto remoto |
| `VITE_APP_ENV` | `production` no Cloudflare; `development` somente local |

As Edge Functions de documentos usam a variável server-side
`SUPABASE_SECRET_KEYS`, em JSON com a chave `default`. Ela nunca deve ser
exposta em `VITE_*`. A legacy `SUPABASE_SERVICE_ROLE_KEY` não é usada pelo
código atual e não é removida nesta fase. Sua rotação/remoção exige uma fase
posterior de hardening e smoke autenticado aprovado.

> Nunca use `service_role`, senha do banco ou tokens no frontend. A chave `anon` é pública e os acessos são controlados por RLS/RBAC/RPC.

Após salvar, **redeploy/rebuild** do projeto para que as variáveis sejam injetadas.

## Configuração de Auth no Supabase

No **dashboard do Supabase → Authentication → URL Configuration** (projeto remoto controlado):

- **Site URL**: `https://<project>.pages.dev` (o hostname real do Pages).
- **Redirect URLs** — adicione:
  - `http://localhost:5173/**` (desenvolvimento local)
  - `https://<project>.pages.dev/**` (Production controlado)

A recuperação de senha redireciona para `/redefinir-senha` usando `window.location.origin` (não há `localhost` hardcoded nos fluxos publicados). O app usa `detectSessionInUrl` para capturar o token de recuperação na URL.

**Cadastro público**: sistema interno — mantenha o signup público desabilitado/restrito no Supabase (não alterar sem validação). A configuração versionada local não é prova da configuração remota.

## Roteamento SPA e headers

- `public/_redirects`:
  ```
  /*    /index.html   200
  ```
  Garante que rotas como `/alunos`, `/alunos/novo`, `/alunos/:id`, `/perfil`, `/administracao/usuarios` sirvam o `index.html`.

- `public/_headers`:
  ```
  /*
    X-Content-Type-Options: nosniff
    Referrer-Policy: strict-origin-when-cross-origin
    X-Frame-Options: DENY
    Content-Security-Policy: default-src 'self'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'; object-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; img-src 'self' data: blob:; font-src 'self' data: https://fonts.gstatic.com; connect-src 'self' https://epjshcgsjvrydwuyqixi.supabase.co https://viacep.com.br
    Permissions-Policy: camera=(), geolocation=(), microphone=(), payment=(), usb=()
  ```

  Este conjunto foi conferido contra o PWA, Supabase, ViaCEP e Google Fonts usados pelo app. HSTS continua uma decisão de domínio/Cloudflare e não deve usar `preload` automaticamente.

## Node versão

| Local | CI (GitHub Actions) | Cloudflare Pages |
| --- | --- | --- |
| Node 22+ | `node-version: 22` | Build system: Node 22+ |

`@supabase/supabase-js` e seus subpacotes exigem Node `>=22`. `engines.node`,
`.node-version` e o CI mantêm o runtime alinhado; o build system do Cloudflare
Pages deve usar Node 22 ou superior.

## Validando antes de publicar

Localmente, na raiz do repositório:

```bash
npm ci
npm run lint
npm run typecheck
npm run test
npm run build
```

Todos devem passar. O `dist/` deve conter `_redirects` e `_headers` copiados de `public/`.

```bash
dir dist\_redirects dist\_headers
```

## Publicação e previews

- **Produção**: merges em `main` disparam build automática e publicam o hostname de produção.
- **Preview**: cada push/PR gera uma URL temporária (`https://<hash>.<project>.pages.dev`) — ideal para revisar antes do merge.

O deploy do frontend não altera o banco. Evite cache agressivo (nunca cachear Supabase/Auth/dados).

## Checagem pós-publicação

1. Acesse o hostname real; entre com credenciais válidas.
2. Valide rotas profundas diretamente (recarregue): `/`, `/login`, `/alunos`, `/alunos/novo`, `/alunos/:id`, `/perfil`, `/administracao/usuarios`.
3. Teste o fluxo de recuperação de senha no URL publicado: solicitar → e-mail → abrir link → `/redefinir-senha` → atualizar → login.
4. Verifique PWA: manifest, service worker, ícones.
5. Responsividade mobile (390–1920px), Lighthouse, rede/console sem erro — sem *mixed content*, sem 404, sem chamadas a `localhost`.
6. Confirme que Production não exibe o selo "DEV".

## Segurança

- **Nunca versionar** `.env`, `service_role`, senha de banco, tokens Cloudflare/GitHub.
- Dependência de autorização está no Supabase (Auth/RLS/RBAC/RPC), não na UI.

## Readiness de Production — auditoria de backup (Etapa 04)

Auditoria somente leitura executada em 2026-12-01 para o projeto
`epjshcgsjvrydwuyqixi`:

- `supabase projects list`: projeto `ACTIVE_HEALTHY`, região `sa-east-1`,
  PostgreSQL 17.11.0.003.
- `supabase backups list --project-ref epjshcgsjvrydwuyqixi
  --output-format json`: `walg_enabled=true`, `pitr_enabled=false`,
  `backups=[]`, `physical_backup_data={}`.
- `supabase migration list --linked`: 45 migrations remotas; as migrations
  `20261130090000` e `20261130120000` permanecem locais/pendentes.
- Storage remoto: bucket `contract-documents`; a listagem recursiva retornou
  quatro objetos. Nenhum conteúdo foi baixado.
- `supabase functions list`: quatro Edge Functions ativas, com versões remotas
  registradas. Esta consulta não altera nem publica funções.
- `supabase secrets list`: somente nomes/metadados foram consultados; valores
  não foram registrados. O plano/tier não foi exposto pela CLI e permanece
  pendente de confirmação no Dashboard.

Conclusão: `PRODUCTION_BACKUP_NOT_VERIFIED`. A presença de WAL-G não prova a
existência de uma janela restaurável; PITR está desabilitado e não há backups
listados. As estatísticas de tabela foram consultadas apenas como metadados,
sem exportação de dados. A consulta de estatísticas gerais/roles não teve
conexão suficiente, portanto não é usada como evidência de recuperação.

### Plano aprovado para execução futura

1. Confirmar no Dashboard o plano, retenção e mecanismo de restore.
2. Gerar backup nativo disponível ou dump lógico autorizado, separado em
   roles, schema, dados e histórico de `supabase_migrations`.
3. Registrar manifesto, timestamp, responsável e SHA-256 em armazenamento
   criptografado com acesso restrito.
4. Proteger Storage separadamente: bucket/configuração, manifesto de objetos,
   metadados e arquivos físicos. Backups PostgreSQL não restauram os objetos
   do Storage.
5. Preservar separadamente código/versões das Edge Functions, configuração
   Cloudflare, nomes de secrets e referências de configuração; nunca exportar
   valores secretos para logs.
6. Restaurar a cópia em projeto isolado autorizado, sem tocar Production.
7. Validar schema, constraints, RLS, grants, Auth, migrations, Storage,
   documentos e hashes; somente então considerar a janela de implantação.

O procedimento futuro deve observar a documentação oficial do Supabase:
backups diários não incluem objetos do Storage nem senhas de roles customizadas,
e restore substitui o estado do banco. RPO/RTO continuam **não estimados** até
haver backup disponível e teste de restauração concluído.
- `public/_headers` aplica headers de segurança versionados.
- As Edge Functions documentais aceitam somente a origem Production e previews Pages de uma etiqueta; CORS não usa wildcard.
- `contract-documents` é privado e acessado por Edge Functions, nunca por policies permissivas no browser.
- HSTS deve ser confirmado/configurado no Cloudflare somente após validar todos os subdomínios.
- Reporte vulnerabilidades de forma privada — veja `SECURITY.md`.

## Production Safety Rules

- Não executar E2E destrutivo, fixture, cleanup automático ou reset no Production.
- Não usar `E2E_SECRET_KEY` automaticamente contra Production.
- Aplicar somente migrations versionadas.
- Fazer dry-run, revisar migration list e obter aprovação antes de `db push`.
- Não usar dump manual para mover dados.
- Manter o bucket `contract-documents` sem cleanup automático.
- Não remover contas Production automaticamente.
- Consultar `docs/ENVIRONMENTS.md` antes de qualquer operação remota.
