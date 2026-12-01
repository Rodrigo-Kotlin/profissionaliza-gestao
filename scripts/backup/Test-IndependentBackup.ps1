[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [string]$EncryptedArchive,

  [Parameter(Mandatory = $true)]
  [string]$Manifest,

  [Parameter(Mandatory = $true)]
  [string]$AgeIdentityFile,

  [string]$WorkRoot = (Join-Path $env:TEMP 'profissionaliza-backup-test'),
  [switch]$Execute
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
  Write-Output 'ARCHIVE_INTEGRITY_PASS'
  Write-Output "Extracted validation directory: $extract"
  Write-Output 'No database connection or external restore was performed.'
} finally {
  # Keep the extracted directory only when the operator explicitly needs it.
  Remove-Item -Force $decrypted -ErrorAction SilentlyContinue
}
