[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [string]$EncryptedArchive,

  [Parameter(Mandatory = $true)]
  [string]$Manifest,

  [Parameter(Mandatory = $true)]
  [string]$AgeIdentityFile,

  [string]$WorkRoot = (Join-Path $env:TEMP 'profissionaliza-backup-test'),
  [switch]$Execute,
  [switch]$PreserveExtracted
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $Execute) {
  throw 'Preparation-only guard: use -Execute only after authorizing isolated verification.'
}
foreach ($command in @('age', 'tar', 'pg_restore', 'psql')) {
  if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
    throw "Required command not found: $command"
  }
}
if (-not (Test-Path $EncryptedArchive) -or -not (Test-Path $Manifest) -or -not (Test-Path $AgeIdentityFile)) {
  throw 'Encrypted archive, manifest, and age identity file are required.'
}

$expected = (Get-Content $Manifest -Raw | ConvertFrom-Json).sha256
$actual = (Get-FileHash $EncryptedArchive -Algorithm SHA256).Hash.ToLowerInvariant()
if ($expected -ne $actual) {
  throw 'Manifest SHA-256 does not match the encrypted archive.'
}

$work = Join-Path $WorkRoot ([guid]::NewGuid().ToString('N'))
$decrypted = Join-Path $work 'backup.tar.gz'
$extract = Join-Path $work 'extracted'
New-Item -ItemType Directory -Force -Path $extract | Out-Null
try {
  & age -d -i $AgeIdentityFile -o $decrypted $EncryptedArchive
  if ($LASTEXITCODE -ne 0) { throw "age decryption failed: $LASTEXITCODE" }
  tar -tzf $decrypted | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "Archive listing failed: $LASTEXITCODE" }
  tar -xzf $decrypted -C $extract
  if ($LASTEXITCODE -ne 0) { throw "Archive extraction failed: $LASTEXITCODE" }

  $dumpFiles = Get-ChildItem $extract -Recurse -Filter '*.dump'
  foreach ($dump in $dumpFiles) {
    & pg_restore --list $dump.FullName | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "pg_restore validation failed: $($dump.Name)" }
  }
  $rolesFile = Get-ChildItem -Path $extract -Filter 'roles.sql' -Recurse -File |
    Select-Object -First 1
  if ($null -eq $rolesFile) {
    throw 'roles.sql was not found in the extracted archive.'
  }
  $metadataFile = Get-ChildItem -Path $extract -Filter 'backup-metadata.json' -Recurse -File |
    Select-Object -First 1
  $storageManifestFile = Get-ChildItem -Path $extract -Filter 'storage-manifest.json' -Recurse -File |
    Select-Object -First 1
  if ($null -eq $metadataFile -or $null -eq $storageManifestFile) {
    throw 'Backup metadata or Storage manifest is missing.'
  }
  $metadata = Get-Content $metadataFile.FullName -Raw | ConvertFrom-Json
  foreach ($required in @('public-and-migrations.dump', 'public-and-migrations-schema.dump')) {
    if (-not (Get-ChildItem -Path $extract -Filter $required -Recurse -File)) {
      throw "Required database dump is missing: $required"
    }
  }
  if ($metadata.managed_schemas -and
      -not (Get-ChildItem -Path $extract -Filter 'managed-auth-storage.dump' -Recurse -File)) {
    throw 'Managed schema dump is marked enabled but is missing.'
  }
  $storageManifest = @(Get-Content $storageManifestFile.FullName -Raw | ConvertFrom-Json)
  $storageRoot = Join-Path $storageManifestFile.DirectoryName 'storage'
  $storageRootFull = [IO.Path]::GetFullPath($storageRoot).TrimEnd('\') + '\'
  foreach ($object in $storageManifest) {
    $path = Join-Path $storageRoot ($object.path.Replace('/', [IO.Path]::DirectorySeparatorChar))
    if (-not [IO.Path]::GetFullPath($path).StartsWith(
        $storageRootFull, [StringComparison]::OrdinalIgnoreCase)) {
      throw "Unsafe Storage object path rejected: $($object.path)"
    }
    if (-not (Test-Path $path -PathType Leaf)) {
      throw "Storage object is missing: $($object.path)"
    }
    $item = Get-Item $path
    if ($item.Length -ne [int64]$object.bytes) {
      throw "Storage size mismatch: $($object.path)"
    }
    $hash = (Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $object.sha256) {
      throw "Storage SHA-256 mismatch: $($object.path)"
    }
  }
  Write-Output 'ARCHIVE_INTEGRITY_PASS'
  if ($PreserveExtracted) {
    Write-Output "Extracted validation directory preserved: $extract"
  }
  Write-Output 'No database connection or external restore was performed.'
} finally {
  if (-not $PreserveExtracted) {
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
  }
  Remove-Item -Force $decrypted -ErrorAction SilentlyContinue
}
