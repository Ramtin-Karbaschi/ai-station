#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Suspend','Resume')][string]$Action,
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][string]$ReceiptPath,
    [switch]$KeepReceipt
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

function Get-RunningServices($Status) {
    $Status.components | Where-Object { $_.owned -and $_.running } | ForEach-Object service
}

if ($Action -eq 'Suspend') {
    $status = Invoke-InstalledManager Status
    $running = @(Get-RunningServices $status)
    if (!(Test-Path -LiteralPath $ReceiptPath -PathType Leaf)) {
        [IO.File]::WriteAllText($ReceiptPath, (@{ services=$running } | ConvertTo-Json -Compress))
    }
    if ($running.Count) {
        $null = Invoke-InstalledManager Stop
        if (@(Get-RunningServices (Invoke-InstalledManager Status)).Count) {
            throw 'AI Station managed services did not stop.'
        }
    }
    return
}

if (!(Test-Path -LiteralPath $ReceiptPath -PathType Leaf)) { return }
$receipt = Get-Content -LiteralPath $ReceiptPath -Raw | ConvertFrom-Json
if (!$receipt.PSObject.Properties['services']) { throw 'The service recovery receipt is missing its service list.' }
$requested = @($receipt.services)
$status = Invoke-InstalledManager Status
foreach ($name in $requested) {
    $component = $status.components | Where-Object { $_.service -eq $name -and $_.owned } | Select-Object -First 1
    if (!$component) { throw "Previously running service $name is unavailable." }
    if ($component.running) { continue }
    if ($component.service -eq 'OpenWebUI') {
        $null = & (Join-Path $root 'install/windows/Start-AIStationNativeOpenWebUI.ps1') -InstallRoot $root -Action Start
        if ($LASTEXITCODE -ne 0) { throw 'Open WebUI did not restart.' }
    } elseif ($component.taskName) {
        Start-ScheduledTask -TaskPath '\' -TaskName $component.taskName
    } else {
        throw "Previously running service $name cannot be restarted."
    }
}
$deadline = [DateTime]::UtcNow.AddSeconds(45)
do {
    $running = @(Get-RunningServices (Invoke-InstalledManager Status))
    $missing = @($requested | Where-Object { $_ -notin $running })
    $extra = @()
    if ($KeepReceipt) { $extra = @($running | Where-Object { $_ -notin $requested }) }
    if (!$missing.Count -and !$extra.Count) {
        if (!$KeepReceipt) { [IO.File]::Delete($ReceiptPath) }
        return
    }
    Start-Sleep -Milliseconds 250
} while ([DateTime]::UtcNow -lt $deadline)
throw "Service recovery did not match the previous state. Missing: $($missing -join ', '). Unexpected: $($extra -join ', ')."
