# Backup independente do Supabase Production

Este procedimento prepara um backup local, criptografado e independente do
serviço pago de backups do Supabase. Ele **não foi executado** nesta etapa.

Projeto-alvo: `epjshcgsjvrydwuyqixi`.

## Etapa 02 — diagnóstico local

Verificação realizada sem conexão ao Supabase e sem leitura de documentos:

- D: existe, é NTFS, saudável, com aproximadamente **928.8 GB** totais e
  **554.4 GB** livres.
- D: está **FullyDecrypted**, com BitLocker `Off` e 0% de criptografia.
Portanto, a primeira execução está bloqueada até a proteção do volume ser
habilitada e confirmada.
- `D:\Backups\profissionaliza-gestao` está fora do repositório Git.
- As pastas `backups`, `logs`, `manifests` e `restore-tests` foram criadas com
  ACL protegida, sem herança, limitada à conta operacional atual,
  Administrators e SYSTEM.
- Supabase CLI `2.109.1` e `tar` estão disponíveis.
- PowerShell 7, `pg_dump`, `pg_dumpall`, `pg_restore`, `psql`, `age` e
  `age-keygen` estão ausentes. Nenhum componente foi instalado
  automaticamente.

Até que um volume BitLocker ou VeraCrypt seja configurado e as ferramentas
pendentes sejam instaladas, o estado é `BACKUP_KIT_REQUIRES_CORRECTIONS`, não
`BACKUP_KIT_READY_FOR_FIRST_EXECUTION`.

## Etapa 03 — preparação do Windows

Diagnóstico local realizado sem acesso ao Supabase:

- Windows 10 Home Single Language, 64-bit, versão 26H2, build 26300.10075.
- TPM presente, pronto, habilitado e ativado; fabricante Intel,
  firmware `500.14.0.0`.
- Cmdlets BitLocker estão disponíveis, mas D: está
  `FullyDecrypted`, `ProtectionStatus=Off`, sem protetores de chave.
- A política `PreventDeviceEncryption=1` está registrada.
- Windows RE está habilitado.
- A conta atual pertence a Administrators, mas a sessão não está elevada;
  habilitar criptografia exigirá uma sessão administrativa aprovada.
- `winget` está disponível e apenas consultou o catálogo:
  PowerShell `7.7.0.0`, PostgreSQL 17 `17.12-2` e age `1.4.0`.
- PowerShell 7, PostgreSQL Client Tools e age ainda não estão instalados.

Nenhuma instalação, alteração de BitLocker, geração de chave ou conexão
externa foi realizada.

## Etapa 05 — plano de instalação e container V:

Diagnóstico atualizado: D: continua com aproximadamente 554,4 GB livres; V:
não existe e VeraCrypt não está instalado. O diretório de backup continua
vazio e protegido por ACL.

### Instalação controlada — não executada

Após autorização específica, instalar e validar separadamente:

```powershell
winget install --id Microsoft.PowerShell --source winget
winget install --id PostgreSQL.PostgreSQL.17 --source winget
winget install --id FiloSottile.age --source winget
```

VeraCrypt deve ser baixado somente da página oficial, com verificação da
assinatura PGP e do SHA-256/SHA-512 do instalador. Não foi usado `winget` para
VeraCrypt nem executado instalador.

Validação posterior obrigatória:

```powershell
pwsh --version
pg_dump --version
pg_dumpall --version
pg_restore --version
psql --version
age --version
age-keygen --version
veracrypt.exe /version
```

Os clientes PostgreSQL devem ser 17.x, compatíveis com o PostgreSQL 17.11 do
Supabase. Não é necessário instalar o servidor PostgreSQL local.

### Dimensionamento sem acesso a Production

Nenhum tamanho real foi calculado porque a medição do banco e do Storage ainda
não foi autorizada. A fórmula de planejamento é:

```text
container >= 1,25 × (retenção × tamanho_do_arquivo_age
                     + maior_staging_simultâneo
                     + manifests/logs/restore-tests)
```

Para 30 diários + 12 semanais + 12 mensais, usar 54 cópias como cenário
conservador. O tamanho do arquivo `.age` deve ser medido após uma execução
autorizada; o staging deve considerar dumps, arquivos físicos do Storage,
TAR e arquivo plaintext temporário. O espaço livre de D: não é tratado como
tamanho automaticamente aprovado.

### Container planejado

Proposta não executada:

```text
Arquivo: D:\BackupContainers\profissionaliza-prod.hc
Montagem: V:
Destino: V:\Backups\profissionaliza-gestao
Sistema interno: NTFS
```

O arquivo-container deve ser fixo, com tamanho aprovado após a medição, e não
deve sobrescrever nem formatar D:. V: deve ser montado antes do processo e
desmontado depois. Em desligamento inesperado, deve-se remontar somente após
verificar a integridade do volume; nunca usar reparo destrutivo sem cópia.

O container não deve ser montado automaticamente pelo Task Scheduler até que
a custódia da senha/keyfile esteja resolvida. O guard VeraCrypt exige que a
letra de destino apareça na listagem do executável VeraCrypt.

### Segunda cópia

Planejar cópia posterior somente dos arquivos `.age` e manifests para HD
externo criptografado, com ACL restrita e retenção independente. A cópia não
será feita nesta etapa. O container em D: sozinho não cobre falha física,
corrupção ou perda da unidade.

### Testes sintéticos autorizáveis

Depois da instalação e montagem manual, executar somente com dados fictícios:

1. Montar V: e confirmar a listagem VeraCrypt.
2. Criar um arquivo sintético sem dados pessoais.
3. Gerar chave age descartável em diretório temporário protegido.
4. Compactar, criptografar, descriptografar e comparar SHA-256.
5. Executar `tar -tzf` e `pg_restore --list` sobre um dump fictício.
6. Simular falhas de ferramenta, credencial e volume desmontado.
7. Confirmar remoção do staging e ausência de `SUCCESS.json` em falhas.
8. Desmontar V: e confirmar que o destino deixa de estar acessível.

Esses testes não comprovam `BACKUP_VERIFIED` nem `RESTORE_PASS`.

### Procedimento aprovado somente após autorização

1. Confirmar se a licença/política do Windows Home permite a criptografia de
   volume de dados necessária. Se não permitir, usar Windows Pro/Enterprise
   aprovado ou solução de volume criptografado compatível, sem remover o
   bloqueio do script.
2. Registrar a recovery key em cofre/mídia separada antes de iniciar.
3. Abrir PowerShell elevado e habilitar a proteção conforme política
   corporativa. O comando `Enable-BitLocker` não foi executado.
4. Confirmar `FullyEncrypted`, `ProtectionStatus=On` e existência de
   `KeyProtector` antes de qualquer backup.
5. Instalar somente os clientes oficiais, após aprovação:

   ```powershell
   winget install --id Microsoft.PowerShell --source winget
   winget install --id PostgreSQL.PostgreSQL.17 --source winget
   winget install --id FiloSottile.age --source winget
   ```

   Os comandos acima são somente um plano; não foram executados.
6. Validar `pwsh --version`, `pg_dump --version`, `pg_restore --version`,
   `psql --version` e `age --version`, verificando PostgreSQL 17.x.

O Windows Home e a política `PreventDeviceEncryption=1` são o principal
bloqueio atual. Não é permitido contornar esse bloqueio alterando o script
para aceitar D: sem criptografia.

### Alternativa VeraCrypt

VeraCrypt é uma alternativa gratuita viável para um **container dedicado**
armazenado em D: e montado em outra letra, por exemplo `V:`. O backup deve
então usar `V:\Backups\profissionaliza-gestao`, e não gravar staging
plaintext no D: físico. Não se recomenda alterar partições nem transformar o
D: atual em volume VeraCrypt nesta etapa.

Fonte oficial consultada: VeraCrypt 1.26.31, com instalador Windows, assinatura
PGP e hashes SHA-256/SHA-512 publicados em
<https://www.veracrypt.fr/en/Downloads.html>.

Referências de instalação controlada:

- PowerShell 7: <https://learn.microsoft.com/powershell/scripting/install/install-powershell-on-windows>
- PostgreSQL Windows/client binaries: <https://www.postgresql.org/download/windows/>
- age releases: <https://github.com/FiloSottile/age/releases>

O `age` 1.4.0 disponível no catálogo consultado usa chaves pós-quânticas por
padrão; a identidade privada deve ser gerada somente após aprovação e nunca
deve ser enviada ao repositório.

O script aceita `-EncryptionProvider VeraCrypt` e só prossegue se o executável
VeraCrypt listar a letra de montagem informada. Esse teste não foi executado
porque VeraCrypt não está instalado. A senha do volume, keyfiles e recovery
material devem permanecer fora do Git, dos manifests e da máquina de backup
isoladamente; deve existir uma cópia protegida em mídia separada.

O container precisa ser montado antes da tarefa e desmontado depois. Se o
Agendador não puder fazer isso com uma conta operacional segura, a tarefa não
deve ser registrada. O guard BitLocker continua sendo o padrão.

### Credenciais para o Task Scheduler

A tarefa não deve receber credenciais em argumentos. O mecanismo ainda precisa
ser escolhido e aprovado. Opções aceitáveis são um cofre corporativo
integrado ao contexto da conta operacional ou um bootstrap local protegido por
DPAPI/ACL, fora do Git e fora dos manifests, que injete as variáveis somente
em memória no processo filho e limpe o ambiente ao terminar.

Não usar `.env`, argumentos do Agendador, logs, `cmdkey` como armazenamento de
segredos recuperáveis ou arquivos plaintext. Nenhuma credencial real foi
solicitada ou alterada.

### Testes sintéticos

Os testes de ACL, caminho fora do Git e guardas de execução foram realizados.
Os testes sintéticos de age, TAR e `pg_restore` permanecem pendentes até a
instalação autorizada das ferramentas. Não foram usados documentos reais nem
dados de Production.

Após autorização formal e definição da custódia da chave de recuperação, um
administrador poderá habilitar BitLocker em D: com a política corporativa
aprovada (por exemplo, `Enable-BitLocker` com XTS-AES e escrow da recovery key).
Esse comando não foi executado. A chave de recuperação deve ser armazenada
separadamente; sem ela, não há garantia de acesso ao backup em caso de falha
do computador.

### Instalação pendente — somente após aprovação

Não foram executados comandos de instalação. Após aprovação do responsável,
instalar somente fontes oficiais e validar os binários por versão/hash:

1. PowerShell 7 pelo instalador oficial da Microsoft.
2. PostgreSQL 17 **Command Line Tools** pelo instalador oficial PostgreSQL/
   EDB ou distribuição corporativa aprovada; não é necessário instalar o
   servidor local.
3. `age`/`age-keygen` por release oficial do projeto `FiloSottile/age`,
   armazenando os executáveis em diretório protegido e validando o checksum.
4. Manter `tar` do Windows e Supabase CLI já disponíveis.

Após a instalação, confirmar `pg_dump --version`/`pg_restore --version` como
PostgreSQL 17.x, `pwsh --version` como PowerShell 7.x e `age --version`.

## Ferramentas gratuitas necessárias

- PostgreSQL 17 client tools: `pg_dump`, `pg_dumpall`, `pg_restore`, `psql`.
- Supabase CLI autenticada.
- PowerShell 7.
- `age` e `age-keygen`.
- `tar` disponível no Windows.
- Windows Task Scheduler.

Docker/Podman não são necessários nem utilizados. Para a configuração
hardened da unidade D:, o volume deve estar protegido por BitLocker antes da
primeira execução; criptografar apenas o arquivo final não protege o staging
plaintext durante a exportação.

## Arquivos preparados

| Arquivo | Finalidade |
| --- | --- |
| `scripts/backup/Invoke-IndependentBackup.ps1` | Exporta, inventaria Storage/Edge e cria arquivo `age` criptografado |
| `scripts/backup/Test-IndependentBackup.ps1` | Valida SHA-256, descriptografa e testa a estrutura sem conectar a banco |
| `scripts/backup/Register-IndependentBackupTask.ps1` | Prepara agendamento diário às 02:00 |

Todos exigem `-Execute`. Sem essa opção, falham deliberadamente para impedir
execução acidental.

## Layout do backup

O diretório deve ficar fora do repositório, por exemplo:

```text
D:\Backups\profissionaliza-gestao\
  backups\epjshcgsjvrydwuyqixi-YYYYMMDD-HHMMSS\
    epjshcgsjvrydwuyqixi-YYYYMMDD-HHMMSS.tar.gz.age
  manifests\
    epjshcgsjvrydwuyqixi-YYYYMMDD-HHMMSS.json
    epjshcgsjvrydwuyqixi-YYYYMMDD-HHMMSS.SUCCESS.json
  logs\
  restore-tests\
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

O script recusa execução quando o provedor selecionado não comprova a
criptografia do volume de destino. Falhas removem staging, arquivo plaintext e
artefatos parciais; `SUCCESS.json` só é criado após descriptografia de
verificação, leitura do tar, hash SHA-256 e conclusão de todas as etapas.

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

O Task Scheduler está preparado para execução diária às 02:00 e deve executar
com uma conta operacional que tenha:

- acesso ao diretório de backup;
- acesso às ferramentas PostgreSQL e `age`;
- credenciais protegidas disponíveis no contexto da tarefa;
- nenhum privilégio administrativo desnecessário.

Antes do registro, deve ser definido como a tarefa carregará
`SUPABASE_DB_URL`, `SUPABASE_URL` e `SUPABASE_SERVICE_ROLE_KEY` sem gravá-los
em texto claro. O script de registro não cria nem configura esse mecanismo.
O registro da tarefa ainda não foi realizado.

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

Isso verifica SHA-256, descriptografia, integridade do tar, leitura dos dumps
por `pg_restore` e os hashes dos objetos do Storage. Por padrão, remove todo
o conteúdo extraído ao finalizar. Não restaura dados e não declara
`RESTORE_PASS`.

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
