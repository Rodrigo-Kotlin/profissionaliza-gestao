# Backup independente do Supabase Production

Este procedimento prepara um backup local, criptografado e independente do
serviço pago de backups do Supabase. Ele **não foi executado** nesta etapa.

Projeto-alvo: `epjshcgsjvrydwuyqixi`.

## Ferramentas gratuitas necessárias

- PostgreSQL 17 client tools: `pg_dump`, `pg_dumpall`, `pg_restore`, `psql`.
- Supabase CLI autenticada.
- PowerShell 7.
- `age` e `age-keygen`.
- `tar` disponível no Windows.
- Windows Task Scheduler.

Docker/Podman não são necessários nem utilizados.

## Arquivos preparados

| Arquivo | Finalidade |
| --- | --- |
| `scripts/backup/Invoke-IndependentBackup.ps1` | Exporta, inventaria Storage/Edge e cria arquivo `age` criptografado |
| `scripts/backup/Test-IndependentBackup.ps1` | Valida SHA-256, descriptografa e testa a estrutura sem conectar a banco |
| `scripts/backup/Register-IndependentBackupTask.ps1` | Prepara agendamento semanal |

Todos exigem `-Execute`. Sem essa opção, falham deliberadamente para impedir
execução acidental.

## Layout do backup

O diretório deve ficar fora do repositório, por exemplo:

```text
D:\Backups\profissionaliza-gestao\
  epjshcgsjvrydwuyqixi-YYYYMMDD-HHMMSS\
    epjshcgsjvrydwuyqHHMMSS.tar.gz.age
    manifest.json
    SUCCESS.json
```

O script recusa diretórios dentro do Git. O arquivo criptografado contém:

- roles sem senhas;
- dump customizado de `public` e `supabase_migrations`;
- schema-only de `public` e `supabase_migrations`;
- opcionalmente, dump separado de `auth` e `storage`;
- estado remoto das migrations;
- inventário de Edge Functions sem secrets;
- nomes e timestamps de secrets, sem valores;
- manifesto do bucket e cópia dos objetos de `contract-documents`;
- metadados do backup.

`auth` e `storage` são tratados separadamente porque são schemas gerenciados
do Supabase. A restauração desses schemas deve ocorrer somente em ambiente
isolado e após revisão de compatibilidade.

## Proteção criptográfica

Gerar uma chave `age` fora do repositório:

```powershell
age-keygen -o "$env:USERPROFILE\.config\age\profissionaliza-prod.txt"
```

O arquivo privado deve possuir ACL restrita e nunca deve ser enviado ao GitHub.
O backup usa somente o recipient público (`age1...`). A chave privada é
necessária apenas para validação/restauração.

As credenciais devem ser fornecidas por ambiente protegido ou Windows
Credential Manager. Não colocar senha de banco ou service key no script,
logs, GitHub Actions ou manifesto. A conexão usada na execução deve ser
fornecida apenas no contexto protegido da tarefa/processo e nunca persistida
em arquivos do repositório ou em argumentos salvos do Agendador.

## Pré-requisitos para a primeira execução

Antes de executar, confirmar explicitamente:

- diretório externo ao repositório;
- espaço em disco;
- `pg_dump`/`pg_restore` versão 17;
- acesso read-only/backup ao banco;
- acesso controlado ao Storage privado;
- acesso ao Supabase CLI;
- recipient público `age`;
- localização protegida da chave privada;
- política de retenção;
- responsável pela execução;
- autorização para acessar dados pessoais e documentos privados.

Exemplo de validação **não executado automaticamente**:

```powershell
$env:SUPABASE_URL = "https://<project-ref>.supabase.co"
$env:SUPABASE_DB_URL = "<connection-string-protected>"
$env:SUPABASE_SERVICE_ROLE_KEY = "<protected-secret>"

pwsh .\scripts\backup\Invoke-IndependentBackup.ps1 `
  -BackupRoot "D:\Backups\profissionaliza-gestao" `
  -AgeRecipient "age1<recipient>" `
  -IncludeManagedSchemas `
  -Execute `
  -ConfirmProductionReadOnly
```

O script só grava `SUCCESS.json` após todos os dumps, inventários, downloads,
compactação, criptografia e SHA-256 concluírem. Qualquer falha encerra com
erro e não registra sucesso.

## Retenção recomendada

Política inicial, ajustável ao espaço disponível:

- 30 backups diários;
- 12 backups semanais;
- 12 backups mensais;
- retenção imediata de qualquer backup associado a uma implantação;
- exclusão somente após validação do backup seguinte e aprovação do responsável.

O diretório deve possuir ACL exclusiva para a conta operacional e, idealmente,
ser sincronizado posteriormente para mídia externa criptografada. Essa cópia
externa requer autorização separada e não está configurada nesta etapa.

## Agendamento

Após a primeira execução manual autorizada e validação do manifesto:

```powershell
pwsh .\scripts\backup\Register-IndependentBackupTask.ps1 `
  -BackupScript "$PWD\scripts\backup\Invoke-IndependentBackup.ps1" `
  -BackupRoot "D:\Backups\profissionaliza-gestao" `
  -AgeRecipient "age1<recipient>" `
  -Execute
```

O Task Scheduler deve executar com uma conta operacional que tenha:

- acesso ao diretório de backup;
- acesso às ferramentas PostgreSQL e `age`;
- credenciais protegidas disponíveis no contexto da tarefa;
- nenhum privilégio administrativo desnecessário.

Antes do registro, deve ser definido como a tarefa carregará
`SUPABASE_DB_URL`, `SUPABASE_URL` e `SUPABASE_SERVICE_ROLE_KEY` sem gravá-los
em texto claro. O script de registro não cria nem configura esse mecanismo.

## Validação e restauração isolada

Primeiro validar somente o arquivo, sem banco:

```powershell
pwsh .\scripts\backup\Test-IndependentBackup.ps1 `
  -EncryptedArchive "D:\Backups\...\backup.tar.gz.age" `
  -Manifest "D:\Backups\...\manifest.json" `
  -AgeIdentityFile "$env:USERPROFILE\.config\age\profissionaliza-prod.txt" `
  -Execute
```

Isso verifica SHA-256, descriptografia, integridade do tar e leitura dos dumps
por `pg_restore`. Não restaura dados.

Uma restauração posterior deve usar um projeto PostgreSQL/Supabase isolado,
explicitamente diferente de `epjshcgsjvrydwuyqixi`, e validar:

1. roles e grants;
2. schema e constraints;
3. `public`, `auth`, `storage` e `supabase_migrations`;
4. RLS e policies;
5. Auth e login de teste;
6. bucket e arquivos do Storage;
7. RPCs e Edge Functions;
8. documentos e SHA-256;
9. contadores e relações;
10. ausência de conexões ou efeitos externos.

O teste de restauração ainda está pendente. Não declarar
`BACKUP_VERIFIED` ou `RESTORE_PASS` antes de executar e documentar essas
verificações.

## Critérios de autorização

Não executar antes de obter confirmação registrada para:

- diretório de destino;
- método de fornecimento dos secrets;
- acesso a dados e documentos;
- retenção;
- recipient e custódia da chave privada;
- primeira execução;
- restauração isolada;
- eventual cópia externa;
- agendamento.

Merge do PR #39, `db push`, deploy de Edge Function e qualquer mutação em
Production permanecem proibidos.
