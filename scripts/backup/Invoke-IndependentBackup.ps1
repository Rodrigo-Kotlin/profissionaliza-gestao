[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [string]$BackupRoot,

  [Parameter(Mandatory = $true)]
  [string]$AgeRecipient,

  [string]$ProjectRef = 'epjshcgsjvrydwuyqixi',
  [string]$Bucket = 'contract-documents',
  [string]$SupabaseUrl = $env:SUPABASE_URL,
  [string]$DatabaseUrl = $env:SUPABASE_DB_URL,
  [ValidateSet('BitLocker', 'VeraCrypt')]
  [string]$EncryptionProvider = 'BitLocker',
  [string]$VeraCryptExecutable = 'veracrypt.exe',
  [switch]$IncludeManagedSchemas,
  [switch]$Execute,
  [switch]$ConfirmProductionReadOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Require-Command([string]$Name) {
  if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
    throw "Required command not found: $Name"
  }
}

function Invoke-Native([string]$File, [string[]]$Arguments) {
  & $File @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "$File failed with exit code $LASTEXITCODE"
  }
}

function Assert-ExternalPath([string]$Path) {
  $full = [IO.Path]::GetFullPath($Path)
  $repo = (& git rev-parse --show-toplevel 2>$null).Trim()
  if ($LASTEXITCODE -eq 0 -and $repo) {
    $repoFull = [IO.Path]::GetFullPath($repo).TrimEnd('\') + '\'
    if ($full.StartsWith($repoFull, [StringComparison]::OrdinalIgnoreCase)) {
      throw "BackupRoot must be outside the Git repository: $full"
    }
  }
  return $full
}

function Protect-Directory([string]$Path) {
  New-Item -ItemType Directory -Force -Path $Path | Out-Null
  $acl = New-Object System.Security.AccessControl.DirectorySecurity
  $acl.SetAccessRuleProtection($true, $false)
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
  foreach ($principal in @($identity, 'BUILTIN\Administrators', 'NT AUTHORITY\SYSTEM')) {
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
      $principal, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'
    )
    $acl.AddAccessRule($rule)
  }
  Set-Acl -Path $Path -AclObject $acl
}

function Assert-EncryptedVolume([string]$Path) {
  $drive = [IO.Path]::GetPathRoot($Path)
  if ($EncryptionProvider -eq 'VeraCrypt') {
    $command = Get-Command $VeraCryptExecutable -ErrorAction SilentlyContinue
    if ($null -eq $command) {
      throw "VeraCrypt executable not found: $VeraCryptExecutable"
    }
    $mounted = @(& $command.Source /text /list /silent 2>$null)
    if ($LASTEXITCODE -ne 0 -or
        -not (($mounted -join "`n") -match [regex]::Escape($drive))) {
      throw "BackupRoot is not proven to be a mounted VeraCrypt volume: $drive"
    }
    return
  }
  if ($drive -ne 'D:\') {
    throw "BackupRoot must be on D: for the BitLocker configuration: $Path"
  }
  $volume = Get-BitLockerVolume -MountPoint 'D:' -ErrorAction Stop
  if ($volume.VolumeStatus -ne 'FullyEncrypted' -or $volume.ProtectionStatus -ne 'On') {
    throw 'D: must be fully encrypted and BitLocker protection must be On before backup execution.'
  }
}

function Get-Header([string]$Value) {
  return @{
    apikey        = $Value
    Authorization = "Bearer $Value"
  }
}

function Get-StorageObjects(
  [string]$Url,
  [hashtable]$Headers,
  [string]$BucketName,
  [string]$Prefix = ''
) {
  $offset = 0
  $objects = @()
  do {
    $body = @{
      prefix = $Prefix
      limit  = 1000
      offset = $offset
      sortBy = @{ column = 'name'; order = 'asc' }
    } | ConvertTo-Json -Compress
    $page = Invoke-RestMethod `
      -Method Post `
      -Uri "$Url/storage/v1/object/list/$BucketName" `
      -Headers $Headers `
      -ContentType 'application/json' `
      -Body $body
    $page = @($page)
    foreach ($item in $page) {
      $relative = if ($Prefix) { "$Prefix/$($item.name)" } else { $item.name }
      if ($null -eq $item.metadata) {
        $objects += Get-StorageObjects -Url $Url -Headers $Headers -BucketName $BucketName -Prefix $relative
      } else {
        $objects += [pscustomobject]@{
          path     = $relative
          metadata = $item.metadata
          created  = $item.created_at
          updated  = $item.updated_at
          id       = $item.id
        }
      }
    }
    $offset += $page.Count
  } while ($page.Count -eq 1000)
  return $objects
}

if (-not $Execute -or -not $ConfirmProductionReadOnly) {
  throw 'Preparation-only guard: execution requires both -Execute and -ConfirmProductionReadOnly.'
}
if ([string]::IsNullOrWhiteSpace($DatabaseUrl)) {
  throw 'SUPABASE_DB_URL or -DatabaseUrl is required.'
}
if ([string]::IsNullOrWhiteSpace($SupabaseUrl)) {
  throw 'SUPABASE_URL or -SupabaseUrl is required.'
}
if ([string]::IsNullOrWhiteSpace($env:SUPABASE_SERVICE_ROLE_KEY)) {
  throw 'SUPABASE_SERVICE_ROLE_KEY must be supplied through a protected environment/secret store.'
}
if ($AgeRecipient -notmatch '^age1[a-z0-9]+$') {
  throw 'AgeRecipient must be an age public recipient, not a private key or passphrase.'
}

Require-Command 'pg_dump'
Require-Command 'pg_dumpall'
Require-Command 'supabase'
Require-Command 'tar'
Require-Command 'age'

$root = Assert-ExternalPath $BackupRoot
Assert-EncryptedVolume $root
$backupRoot = Join-Path $root 'backups'
$manifestRoot = Join-Path $root 'manifests'
$logRoot = Join-Path $root 'logs'
Protect-Directory $backupRoot
Protect-Directory $manifestRoot
Protect-Directory $logRoot
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$runRoot = Join-Path $backupRoot "$ProjectRef-$timestamp"
$staging = Join-Path $runRoot 'staging'
$archivePlain = Join-Path $runRoot "$ProjectRef-$timestamp.tar.gz"
$archiveEncrypted = "$archivePlain.age"
$manifestPath = Join-Path $manifestRoot "$ProjectRef-$timestamp.json"
$completePath = Join-Path $manifestRoot "$ProjectRef-$timestamp.SUCCESS.json"
$logPath = Join-Path $logRoot "$ProjectRef-$timestamp.status.json"
$verificationPlain = $null

Protect-Directory $runRoot
Protect-Directory $staging
$headers = Get-Header $env:SUPABASE_SERVICE_ROLE_KEY

try {
  # The database URL is never written to output or metadata.
  Invoke-Native 'pg_dumpall' @(
    '--roles-only', '--no-role-passwords', '--no-comments',
    '--database', $DatabaseUrl,
    '--file', (Join-Path $staging 'roles.sql')
  )

  Invoke-Native 'pg_dump' @(
    '--format=custom', '--compress=9',
    '--schema=public', '--schema=supabase_migrations',
    '--file', (Join-Path $staging 'public-and-migrations.dump'),
    $DatabaseUrl
  )

  Invoke-Native 'pg_dump' @(
    '--format=custom', '--compress=9',
    '--schema-only', '--schema=public', '--schema=supabase_migrations',
    '--file', (Join-Path $staging 'public-and-migrations-schema.dump'),
    $DatabaseUrl
  )

  if ($IncludeManagedSchemas) {
    Invoke-Native 'pg_dump' @(
      '--format=custom', '--compress=9',
      '--schema=auth', '--schema=storage',
      '--file', (Join-Path $staging 'managed-auth-storage.dump'),
      $DatabaseUrl
    )
  }

  # This records migration state without exporting row contents.
  $migrationJson = & supabase migration list --linked --output-format json
  if ($LASTEXITCODE -ne 0) { throw 'supabase migration list failed' }
  $migrationJson | Set-Content -Encoding utf8 (Join-Path $staging 'migration-list.json')

  $functionJson = & supabase functions list --project-ref $ProjectRef --output-format json
  if ($LASTEXITCODE -ne 0) { throw 'supabase functions list failed' }
  $functionInventory = ($functionJson | ConvertFrom-Json).functions |
    Select-Object id, slug, name, status, version, verify_jwt, import_map, ezbr_sha256
  $functionInventory | ConvertTo-Json -Depth 5 |
    Set-Content -Encoding utf8 (Join-Path $staging 'edge-functions.json')

  $secretJson = & supabase secrets list --project-ref $ProjectRef --output-format json
  if ($LASTEXITCODE -ne 0) { throw 'supabase secrets list failed' }
  $secretInventory = ($secretJson | ConvertFrom-Json).secrets |
    Select-Object name, updated_at
  $secretInventory | ConvertTo-Json -Depth 3 |
    Set-Content -Encoding utf8 (Join-Path $staging 'secret-names-only.json')

  $objects = @(Get-StorageObjects -Url $SupabaseUrl -Headers $headers -BucketName $Bucket)
  $storageDir = Join-Path $staging 'storage'
  New-Item -ItemType Directory -Force -Path $storageDir | Out-Null
  $storageRoot = [IO.Path]::GetFullPath($storageDir).TrimEnd('\') + '\'
  foreach ($object in $objects) {
    $safePath = $object.path.Replace('/', [IO.Path]::DirectorySeparatorChar)
    $destination = Join-Path $storageDir $safePath
    $destinationFull = [IO.Path]::GetFullPath($destination)
    if (-not $destinationFull.StartsWith($storageRoot, [StringComparison]::OrdinalIgnoreCase)) {
      throw "Unsafe Storage object path rejected: $($object.path)"
    }
    $parent = Split-Path -Parent $destination
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $encodedPath = (($object.path -split '/') | ForEach-Object {
      [Uri]::EscapeDataString($_)
    }) -join '/'
    Invoke-WebRequest `
      -Uri "$SupabaseUrl/storage/v1/object/authenticated/$Bucket/$encodedPath" `
      -Headers $headers `
      -OutFile $destination
    $object | Add-Member -NotePropertyName bytes -NotePropertyValue (Get-Item $destination).Length
    $object | Add-Member -NotePropertyName sha256 -NotePropertyValue (
      (Get-FileHash $destination -Algorithm SHA256).Hash.ToLowerInvariant()
    )
  }
  ConvertTo-Json -InputObject @($objects) -Depth 10 |
    Set-Content -Encoding utf8 (Join-Path $staging 'storage-manifest.json')

  $metadata = [ordered]@{
    project_ref       = $ProjectRef
    generated_at_utc  = (Get-Date).ToUniversalTime().ToString('o')
    database_version  = 'PostgreSQL 17 required'
    managed_schemas   = [bool]$IncludeManagedSchemas
    storage_bucket    = $Bucket
    storage_object_count = $objects.Count
    encryption        = 'age recipient encryption'
    secrets_included  = $false
  }
  $metadata | ConvertTo-Json | Set-Content -Encoding utf8 (Join-Path $staging 'backup-metadata.json')

  $parent = Split-Path -Parent $staging
  $leaf = Split-Path -Leaf $staging
  Invoke-Native 'tar' @('-czf', $archivePlain, '-C', $parent, $leaf)
  Invoke-Native 'age' @('-r', $AgeRecipient, '-o', $archiveEncrypted, $archivePlain)
  Remove-Item -Force $archivePlain
  $verificationPlain = Join-Path $runRoot 'verification.tar.gz'
  Invoke-Native 'age' @('-d', '-o', $verificationPlain, $archiveEncrypted)
  Invoke-Native 'tar' @('-tzf', $verificationPlain)
  Remove-Item -Force $verificationPlain

  $hash = (Get-FileHash $archiveEncrypted -Algorithm SHA256).Hash.ToLowerInvariant()
  $manifest = [ordered]@{
    status             = 'SUCCESS'
    project_ref        = $ProjectRef
    generated_at_utc   = $metadata.generated_at_utc
    encrypted_archive  = (Split-Path -Leaf $archiveEncrypted)
    sha256             = $hash
    bytes              = (Get-Item $archiveEncrypted).Length
    storage_objects    = $objects.Count
    secrets_included   = $false
  }
  $manifest | ConvertTo-Json | Set-Content -Encoding utf8 $manifestPath
  $manifest | ConvertTo-Json | Set-Content -Encoding utf8 $completePath
  Remove-Item -Recurse -Force $staging
  [ordered]@{
    status = 'SUCCESS'
    project_ref = $ProjectRef
    generated_at_utc = $metadata.generated_at_utc
    archive = (Split-Path -Leaf $archiveEncrypted)
  } | ConvertTo-Json | Set-Content -Encoding utf8 $logPath

  Write-Output "Independent backup completed: $archiveEncrypted"
  Write-Output "Manifest: $manifestPath"
} catch {
  Remove-Item -Force $archivePlain -ErrorAction SilentlyContinue
  Remove-Item -Force $archiveEncrypted -ErrorAction SilentlyContinue
  Remove-Item -Force $verificationPlain -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue
  Remove-Item -Force $manifestPath -ErrorAction SilentlyContinue
  Remove-Item -Force $completePath -ErrorAction SilentlyContinue
  [ordered]@{
    status = 'FAILED'
    project_ref = $ProjectRef
    generated_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    error_type = $_.Exception.GetType().FullName
  } | ConvertTo-Json | Set-Content -Encoding utf8 $logPath
  throw
}
