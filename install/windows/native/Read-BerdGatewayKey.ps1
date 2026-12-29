# Goose's credential command captures stdout. The key stays in DPAPI on disk.
$ErrorActionPreference = 'Stop'
Import-Module -Name (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Security/Microsoft.PowerShell.Security.psd1')
$path = Join-Path $PSScriptRoot '../../../state/windows/api-key.dpapi'
$secret = (Get-Content -LiteralPath $path -Raw).Trim() | ConvertTo-SecureString
$credential = [pscredential]::new('ai-station',$secret)
[Console]::WriteLine($credential.GetNetworkCredential().Password)
