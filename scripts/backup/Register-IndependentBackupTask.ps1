[CmdletBinding()]
param(
  [string]$TaskName = 'ProfissionalizaGestao-IndependentBackup',
  [Parameter(Mandatory = $true)]
  [string]$BackupScript,
  [Parameter(Mandatory = $true)]
  [string]$BackupRoot,
  [Parameter(Mandatory = $true)]
  [string]$AgeRecipient,
  [ValidateSet('BitLocker', 'VeraCrypt')]
  [string]$EncryptionProvider = 'BitLocker',
  [string]$VeraCryptExecutable = 'veracrypt.exe',
  [string]$PowerShell = 'pwsh.exe',
  [string]$Time = '02:00',
  [switch]$Execute
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $Execute) {
  throw 'Preparation-only guard: use -Execute only after reviewing the task action and storage policy.'
}
if (-not (Test-Path $BackupScript)) { throw "Backup script not found: $BackupScript" }
if ([IO.Path]::GetFullPath($BackupRoot).StartsWith(
    ([IO.Path]::GetFullPath((git rev-parse --show-toplevel)).TrimEnd('\') + '\'),
    [StringComparison]::OrdinalIgnoreCase)) {
  throw 'BackupRoot must be outside the Git repository.'
}

$action = New-ScheduledTaskAction -Execute $PowerShell -Argument (
  "-NoLogo -NoProfile -NonInteractive -File `"$BackupScript`" " +
  "-BackupRoot `"$BackupRoot`" -AgeRecipient `"$AgeRecipient`" " +
  "-EncryptionProvider $EncryptionProvider -VeraCryptExecutable `"$VeraCryptExecutable`" " +
  '-IncludeManagedSchemas -Execute -ConfirmProductionReadOnly'
)
$trigger = New-ScheduledTaskTrigger -Daily -At $Time
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
  -Settings $settings -Description 'Encrypted independent Supabase backup; secrets come from protected environment.' `
  -Force | Out-Null
Write-Output "Scheduled task registered: $TaskName"
