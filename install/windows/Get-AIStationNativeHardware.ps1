<# Read-only Windows hardware inventory. NPU detection does not establish inference support. #>
[CmdletBinding()]
param([switch]$AsObject)

$ErrorActionPreference = 'Stop'

function Get-NpuObservation {
    param([object[]]$Devices, [bool]$QuerySucceeded = $true)
    $observations = @()
    foreach ($device in $Devices) {
        $name = [string]$device.Name
        $class = [string]$device.PNPClass
        $isKnown = $name -match '(?i)\b(Intel(?:\(R\))?\s+AI\s+Boost|AMD\s+IPU|NPU|Neural Processing Unit)\b'
        if ($class -eq 'ComputeAccelerator' -or $isKnown) {
            $observations += [pscustomobject]@{
                name = $name
                pnp_class = $class
                status = [string]$device.Status
                problem_code = $device.ConfigManagerErrorCode
                evidence = $(if ($isKnown) { 'name_match' } else { 'compute_accelerator_class' })
                state = $(if ($isKnown -and $device.ConfigManagerErrorCode -eq 0) { 'found' } else { 'candidate' })
            }
        }
    }
    $state = if (-not $QuerySucceeded) { 'unavailable' } elseif (@($observations | Where-Object state -eq 'found').Count) { 'found' } elseif ($observations.Count) { 'candidate' } else { 'not_found' }
    [pscustomobject]@{ state = $state; devices = @($observations); serving_supported = $false; support_reason = 'Driver, backend and benchmark acceptance required' }
}

function Read-HardwareClass {
    param([string]$ClassName)
    try {
        $items = @(Get-CimInstance -ClassName $ClassName -ErrorAction Stop)
        [pscustomobject]@{ succeeded = $true; items = $items }
    } catch {
        [pscustomobject]@{ succeeded = $false; items = @() }
    }
}

if ($MyInvocation.InvocationName -eq '.') { return }
if ($env:OS -ne 'Windows_NT') { throw 'Windows is required for native hardware discovery.' }
$cpu = Read-HardwareClass 'Win32_Processor'
$system = Read-HardwareClass 'Win32_ComputerSystem'
$gpu = Read-HardwareClass 'Win32_VideoController'
$os = Read-HardwareClass 'Win32_OperatingSystem'
$pnp = Read-HardwareClass 'Win32_PnPEntity'
$result = [pscustomobject]@{
    schema_version = 1
    cpu = [pscustomobject]@{ query_succeeded = $cpu.succeeded; devices = @($cpu.items | Select-Object Name, Manufacturer, NumberOfCores, NumberOfLogicalProcessors) }
    system = [pscustomobject]@{ query_succeeded = $system.succeeded; devices = @($system.items | Select-Object Manufacturer, Model, TotalPhysicalMemory) }
    gpu = [pscustomobject]@{ query_succeeded = $gpu.succeeded; devices = @($gpu.items | Select-Object Name, DriverVersion, Status) }
    os = [pscustomobject]@{ query_succeeded = $os.succeeded; devices = @($os.items | Select-Object Caption, Version, BuildNumber, OSArchitecture) }
    npu = Get-NpuObservation -Devices $pnp.items -QuerySucceeded $pnp.succeeded
}
if ($AsObject) { $result } else { $result | ConvertTo-Json -Depth 8 }
