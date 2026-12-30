# Shared chat preflight for the model manager and the serving supervisor.
. (Join-Path $PSScriptRoot 'ModelCapacity.ps1')
. (Join-Path $PSScriptRoot 'GgufModelProfile.ps1')

function Test-StationOnDemandMode($Profile) {
    if (!$Profile) { return $false }
    if ($null -ne $Profile.OnDemandModels) { return [bool]$Profile.OnDemandModels }
    return !$Profile.ConcurrentModels
}

function Get-StationChatCapacity {
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [string]$ModelPath,
        [long]$ModelBytes,
        $CatalogLayout,
        [int]$ContextSize = 4096,
        [string]$Projector,
        [ValidateSet('Auto','CPU','Vulkan')][string]$Backend = 'Auto',
        [string]$GpuDevice = 'Auto',
        [int]$GpuLayers = 999,
        [long]$AdditionalRamBytes,
        [ValidateRange(1,3)][int]$ParallelRequests = 1,
        $Snapshot
    )

    $metadata = $CatalogLayout
    if ($ModelPath) {
        $metadata = Get-StationGgufProfile -ModelPath $ModelPath
        $ModelBytes = $metadata.ModelBytes
    }
    if ($ModelBytes -le 0) { throw 'Select a GGUF model with a known file size.' }
    $projectorBytes = if ($Projector) { (Get-Item -LiteralPath $Projector -ErrorAction Stop).Length } else { 0L }
    $vulkan = Join-Path $InstallRoot 'runtime/llama-vulkan/llama-server.exe'
    if (!(Test-Path -LiteralPath $vulkan -PathType Leaf)) {
        if ($Backend -eq 'Vulkan') { throw 'Install the Vulkan package before selecting this backend.' }
        $Backend = 'CPU'
    }
    if (!$Snapshot) { $Snapshot = Get-StationChatHostSnapshot -InstallRoot $InstallRoot -CpuOnly:($Backend -eq 'CPU') }
    $arguments = @{
        ModelBytes=$ModelBytes; ContextSize=$ContextSize; Metadata=$metadata
        CatalogEstimate=![bool]$ModelPath
        Backend=$Backend; GpuDevice=$GpuDevice; GpuLayers=$GpuLayers; ProjectorBytes=$projectorBytes
        AdditionalRamBytes=$AdditionalRamBytes; ParallelRequests=$ParallelRequests; Snapshot=$Snapshot
    }
    Get-StationModelCapacity @arguments
}

function Get-StationChatHostSnapshot {
    param([string]$InstallRoot,[switch]$CpuOnly)
    if ($CpuOnly) { return Get-StationCapacitySnapshot }
    Get-StationCapacitySnapshot -VulkanExecutable (Join-Path $InstallRoot 'runtime/llama-vulkan/llama-server.exe')
}

function Assert-StationChatDownloadFits {
    param([string]$InstallRoot, [long]$ModelBytes, $CatalogLayout)
    $plan = Get-StationChatCapacity -InstallRoot $InstallRoot -ModelBytes $ModelBytes -CatalogLayout $CatalogLayout
    if (!$plan.fitsHost) { throw $plan.message }
}

function Get-StationChatBatchCapacity {
    param(
        [string]$InstallRoot,
        [object[]]$Models,
        [string]$GpuDevice = 'Auto',
        [long]$AdditionalRamBytes,
        [switch]$AssumeIdle,
        $Snapshot
    )
    if (!$Snapshot) {
        $Snapshot = Get-StationChatHostSnapshot -InstallRoot $InstallRoot
    }
    $budget = $Snapshot | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    if ($AssumeIdle) {
        $budget.AvailableRamBytes = $budget.TotalRamBytes
        $budget.CommitAvailableBytes = $budget.CommitLimitBytes
        foreach ($gpu in $budget.GpuDevices) {
            $gpu.FreeBytes = $gpu.TotalBytes
        }
    }
    $planned = 0
    foreach ($model in $Models) {
        $request = @{
            InstallRoot=$InstallRoot; ModelPath=$model.Path; Projector=$model.Projector
            ContextSize=$model.ContextSize; Backend=$model.Backend; GpuDevice=$GpuDevice; GpuLayers=$model.GpuLayers
            AdditionalRamBytes=$AdditionalRamBytes; ParallelRequests=(Get-StationParallelRequests $model.ParallelRequests); Snapshot=$budget
        }
        $plan = Get-StationChatCapacity @request
        if (!$plan.canStart) {
            $reason = if ($planned) { "Combined memory budget exceeded. $($plan.message)" } else { $plan.message }
            throw "$($model.Name): $reason"
        }
        $budget.AvailableRamBytes = [Math]::Max(0L,[long]($budget.AvailableRamBytes - $plan.ramBytes))
        $budget.CommitAvailableBytes = [Math]::Max(0L,[long]($budget.CommitAvailableBytes - $plan.ramBytes))
        if ($plan.gpuBytes -gt 0) {
            $gpu = $budget.GpuDevices | Where-Object Name -eq $plan.gpuDevice | Select-Object -First 1
            $gpu.FreeBytes = [Math]::Max(0L,[long]($gpu.FreeBytes - $plan.gpuBytes))
        }
        $AdditionalRamBytes = 0
        $planned++
        [pscustomobject]@{ model=$model; capacity=$plan }
    }
}

function Get-StationParallelRequests($Value) {
    if ($null -eq $Value) { return 1 }
    $count = 0
    if (![int]::TryParse([string]$Value,[ref]$count) -or $count -lt 1 -or $count -gt 3) {
        throw 'Chat models support 1 to 3 concurrent requests per model.'
    }
    return $count
}

function Get-StationChatCapacitySpec {
    param([string]$Path,[string]$Name,[string]$Projector,[int]$Port,[int]$ContextSize,[string]$Backend,[int]$GpuLayers,$ParallelRequests)
    [pscustomobject]@{
        Path=$Path; Name=$Name; Projector=$Projector; Port=$Port
        ContextSize=if ($ContextSize -ge 1024) { $ContextSize } else { 4096 }
        Backend=if ($Backend -in @('CPU','Vulkan','Auto')) { $Backend } else { 'Auto' }
        GpuLayers=if ($GpuLayers -gt 0) { $GpuLayers } else { 999 }
        ParallelRequests=Get-StationParallelRequests $ParallelRequests
    }
}

function Save-StationChatProfile {
    param([string]$Path, $Profile, [switch]$KeepPrevious)
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary,($Profile | ConvertTo-Json -Depth 12),[Text.UTF8Encoding]::new($false))
        if ($KeepPrevious) { [IO.File]::Replace($temporary,$Path,[NullString]::Value) }
        else { [IO.File]::Replace($temporary,$Path,"$Path.previous") }
    } finally { [IO.File]::Delete($temporary) }
}
