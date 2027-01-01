#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$transition = Join-Path $PSScriptRoot '../install/windows/setup/ServiceTransition.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('AIStation-SetupServices-' + [guid]::NewGuid().ToString('N'))
$native = Join-Path $root 'install/windows/native'
$receipt = Join-Path $root 'resume.json'
$started = [Collections.Generic.List[string]]::new()

$fixtureAuxiliaryTask = [pscustomobject]@{
    TaskName='Fixture auxiliary'
    State='Running'
    Principal=@{UserId=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value}
    Description='AI Station Windows service migration'
    Actions=@(@{
        Execute=Join-Path $root 'install/windows/AIStationLauncher.exe'
        Arguments='--task YQ==.Yg==.Yw=='
    })
}

function Get-ScheduledTask([string]$TaskPath) { $fixtureAuxiliaryTask }
function Stop-ScheduledTask($InputObject) {
    if ($InputObject -ne $fixtureAuxiliaryTask) { throw 'Unexpected scheduled task stop' }
    $fixtureAuxiliaryTask.State = 'Ready'
}
function Start-ScheduledTask([string]$TaskPath,[string]$TaskName,$InputObject) {
    if ($InputObject) {
        if ($InputObject -ne $fixtureAuxiliaryTask) { throw 'Unexpected scheduled task start' }
        $fixtureAuxiliaryTask.State = 'Running'
        $TaskName = $InputObject.TaskName
    }
    $started.Add($TaskName)
    [IO.File]::WriteAllText((Join-Path $root $TaskName),'running')
}

try {
    [void][IO.Directory]::CreateDirectory($native)
    @'
param([string]$InstallRoot,[string]$Action)
$stopped = Join-Path $InstallRoot 'stopped'
if ($Action -eq 'Stop') { [IO.File]::WriteAllText($stopped,''); '{"ok":true}'; exit 0 }
$running = !(Test-Path -LiteralPath $stopped)
@{ ok=$true; components=@(
    @{service='Core';taskName='Fixture Core';owned=$true;running=($running -or (Test-Path -LiteralPath (Join-Path $InstallRoot 'Fixture Core')))}
    @{service='Workflows';taskName='Fixture Workflows';owned=$true;running=($running -or (Test-Path -LiteralPath (Join-Path $InstallRoot 'Fixture Workflows')))}
    @{service='Voice';taskName='Fixture Voice';owned=$true;running=$false}
    @{service='Media';taskName='Foreign Media';owned=$false;running=$true}
)} | ConvertTo-Json -Depth 4 -Compress
exit 0
'@ | Set-Content -LiteralPath (Join-Path $native 'StationPower.ps1') -Encoding UTF8
    & $transition -Action Suspend -InstallRoot $root -ReceiptPath $receipt
    if (!(Test-Path -LiteralPath (Join-Path $root 'stopped'))) { throw 'Installed services were not paused.' }
    if ($fixtureAuxiliaryTask.State -ne 'Ready') { throw 'The shared launcher task was not paused.' }
    & $transition -Action Resume -InstallRoot $root -ReceiptPath $receipt
    if (($started -join ',') -cne 'Fixture Core,Fixture Workflows,Fixture auxiliary') { throw 'Resume did not restore exactly the services that were running.' }
    if ($fixtureAuxiliaryTask.State -ne 'Running') { throw 'The shared launcher task was not resumed.' }
    if (Test-Path -LiteralPath $receipt) { throw 'Resume receipt was not cleared.' }
    foreach ($name in @($started)) { [IO.File]::Delete((Join-Path $root $name)) }
    $started.Clear()
    # Simulate the 0.1.6 updater after it has already stopped the core services.
    [IO.File]::WriteAllText($receipt, '{"services":["Core","Workflows"]}')
    & $transition -Action Suspend -InstallRoot $root -ReceiptPath $receipt
    $legacyReceipt = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
    if (($legacyReceipt.services -join ',') -cne 'Core,Workflows' -or
        ($legacyReceipt.taskHosts -join ',') -cne 'Fixture auxiliary') {
        throw 'The compatibility check replaced the original service state or lost the shared launcher task.'
    }
    & $transition -Action Resume -InstallRoot $root -ReceiptPath $receipt
    if (($started -join ',') -cne 'Fixture Core,Fixture Workflows,Fixture auxiliary') {
        throw 'Resume did not restore the legacy service transaction.'
    }
    'Setup service transition passed.'
} finally {
    if ((Split-Path -Parent $root) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and (Split-Path -Leaf $root) -match '^AIStation-SetupServices-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}
