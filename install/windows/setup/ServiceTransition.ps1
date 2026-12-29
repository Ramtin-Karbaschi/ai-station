#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Suspend','Resume')][string]$Action,
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][string]$ReceiptPath
)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath($InstallRoot)
$manager = Join-Path $root 'install/windows/native/StationPower.ps1'

function Invoke-InstalledManager([string]$Operation) {
    $result = & $manager -InstallRoot $root -Action $Operation | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or !$result.ok) {
        throw "AI Station service operation $Operation failed. $($result.error)"
    }
    return $result
}

if ($Action -eq 'Suspend') {
    $status = Invoke-InstalledManager Status
    $running = @($status.components | Where-Object { $_.owned -and $_.running } | ForEach-Object service)
    if ($running.Count) {
        [IO.File]::WriteAllText($ReceiptPath, (@{ services=$running } | ConvertTo-Json -Compress))
        $null = Invoke-InstalledManager Stop
    }
    return
}

if (!(Test-Path -LiteralPath $ReceiptPath -PathType Leaf)) { return }
$receipt = Get-Content -LiteralPath $ReceiptPath -Raw | ConvertFrom-Json
$requested = $receipt.services
$status = Invoke-InstalledManager Status
foreach ($component in $status.components) {
    if ($component.service -notin $requested -or !$component.owned -or $component.running) { continue }
    if ($component.service -eq 'OpenWebUI') {
        $null = & (Join-Path $root 'install/windows/Start-AIStationNativeOpenWebUI.ps1') -InstallRoot $root -Action Start
    } elseif ($component.taskName) {
        Start-ScheduledTask -TaskPath '\' -TaskName $component.taskName
    }
}
[IO.File]::Delete($ReceiptPath)
