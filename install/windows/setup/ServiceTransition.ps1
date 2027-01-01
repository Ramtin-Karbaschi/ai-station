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

function Get-OwnedTaskHosts {
    # Some older installations have auxiliary tasks outside the service
    # manager's inventory. Their running host still maps the same launcher.
    $launcher = Join-Path $root 'install/windows/AIStationLauncher.exe'
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $owners = @($identity.Name, ($identity.Name -split '\\')[-1], $identity.User.Value)
    } finally { $identity.Dispose() }
    Get-ScheduledTask -TaskPath '\' | Where-Object {
        $_.Principal.UserId -in $owners -and
        $_.Description -cin @('Managed by AI Station Windows native launcher', 'AI Station Windows service migration') -and
        @($_.Actions).Count -eq 1 -and
        $_.Actions[0].Execute -ieq $launcher -and
        $_.Actions[0].Arguments -cmatch '^--task [a-zA-Z0-9+/=]+\.[a-zA-Z0-9+/=]*\.[a-zA-Z0-9+/=]*$'
    }
}

if ($Action -eq 'Suspend') {
    $status = Invoke-InstalledManager Status
    $running = @(Get-RunningServices $status)
    $managedTaskNames = @($status.components | Where-Object owned | ForEach-Object taskName)
    $auxiliary = @(Get-OwnedTaskHosts | Where-Object { $_.State -eq 'Running' -and $_.TaskName -notin $managedTaskNames })
    $receipt = if (Test-Path -LiteralPath $ReceiptPath -PathType Leaf) {
        Get-Content -LiteralPath $ReceiptPath -Raw | ConvertFrom-Json
    }
    if ($receipt -and !$receipt.PSObject.Properties['services']) {
        throw 'The service recovery receipt is missing its service list.'
    }
    if (!$receipt -or !$receipt.PSObject.Properties['taskHosts']) {
        # A pre-existing receipt records the services before the caller stopped them.
        $original = $running
        if ($receipt) { $original = @($receipt.services | Where-Object { $_ }) }
        $state = @{services=@($original); taskHosts=@($auxiliary | ForEach-Object TaskName)}
        $nextReceipt = "$ReceiptPath.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            [IO.File]::WriteAllText($nextReceipt, ($state | ConvertTo-Json -Compress))
            if ($receipt) { [IO.File]::Replace($nextReceipt, $ReceiptPath, [NullString]::Value) }
            else { [IO.File]::Move($nextReceipt, $ReceiptPath) }
        } finally { [IO.File]::Delete($nextReceipt) }
    }
    foreach ($task in $auxiliary) { Stop-ScheduledTask -InputObject $task }
    if ($running.Count) {
        $null = Invoke-InstalledManager Stop
        if (@(Get-RunningServices (Invoke-InstalledManager Status)).Count) {
            throw 'AI Station managed services did not stop.'
        }
    }
    if ($auxiliary.Count) {
        $deadline = [DateTime]::UtcNow.AddSeconds(10)
        do {
            $stillRunning = @(Get-OwnedTaskHosts | Where-Object { $_.State -eq 'Running' -and $_.TaskName -in $auxiliary.TaskName })
            if (!$stillRunning.Count) { break }
            Start-Sleep -Milliseconds 250
        } while ([DateTime]::UtcNow -lt $deadline)
        if ($stillRunning.Count) { throw 'An AI Station background task still holds the application launcher.' }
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
$requestedHosts = @()
if ($receipt.taskHosts) { $requestedHosts = @($receipt.taskHosts) }
if ($requestedHosts.Count) {
    $taskHosts = @(Get-OwnedTaskHosts)
    foreach ($name in $requestedHosts) {
        $task = $taskHosts | Where-Object TaskName -eq $name | Select-Object -First 1
        if (!$task) { throw 'A previously running AI Station task host is unavailable.' }
        if ($task.State -ne 'Running') { Start-ScheduledTask -InputObject $task }
    }
}
$deadline = [DateTime]::UtcNow.AddSeconds(45)
do {
    $running = @(Get-RunningServices (Invoke-InstalledManager Status))
    $missing = @($requested | Where-Object { $_ -notin $running })
    $extra = @()
    if ($KeepReceipt) { $extra = @($running | Where-Object { $_ -notin $requested }) }
    $missingHosts = @()
    if ($requestedHosts.Count) {
        $runningHosts = @(Get-OwnedTaskHosts | Where-Object State -eq 'Running' | ForEach-Object TaskName)
        $missingHosts = @($requestedHosts | Where-Object { $_ -notin $runningHosts })
    }
    if (!$missing.Count -and !$extra.Count -and !$missingHosts.Count) {
        if (!$KeepReceipt) { [IO.File]::Delete($ReceiptPath) }
        return
    }
    Start-Sleep -Milliseconds 250
} while ([DateTime]::UtcNow -lt $deadline)
throw "Service recovery did not match the previous state. Missing: $($missing -join ', '). Unexpected: $($extra -join ', '). Background tasks missing: $($missingHosts.Count)."
