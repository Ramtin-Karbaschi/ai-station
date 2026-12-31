$ErrorActionPreference = 'Stop'
$probe = Join-Path $PSScriptRoot '../install/windows/Get-AIStationNativeHardware.ps1'
. $probe
function Assert-Equal($Actual, $Expected) {
    if ($Actual -ne $Expected) { throw "Expected '$Expected', got '$Actual'" }
}
$intel = [pscustomobject]@{ Name = 'Intel(R) AI Boost'; PNPClass = 'ComputeAccelerator'; Status = 'OK'; ConfigManagerErrorCode = 0 }
$unknown = [pscustomobject]@{ Name = 'Other accelerator'; PNPClass = 'ComputeAccelerator'; Status = 'OK'; ConfigManagerErrorCode = 0 }
Assert-Equal (Get-NpuObservation @($intel)).state 'found'
Assert-Equal (Get-NpuObservation @($unknown)).state 'candidate'
Assert-Equal (Get-NpuObservation @()).state 'not_found'
Assert-Equal (Get-NpuObservation @() $false).state 'unavailable'
$intel.ConfigManagerErrorCode = 28
Assert-Equal (Get-NpuObservation @($intel)).state 'candidate'
Assert-Equal (Get-NpuObservation @($intel)).serving_supported $false
if ($env:OS -eq 'Windows_NT') {
    $live = & $probe -AsObject
    Assert-Equal $live.schema_version 1
    Assert-Equal $live.npu.serving_supported $false
    $null = (& $probe) | ConvertFrom-Json
}
Write-Output 'Native hardware discovery tests passed.'
