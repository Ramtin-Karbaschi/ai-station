# Windows CPU and a verified, dedicated NVIDIA Vulkan device. All amounts are bytes.
function Get-StationProperty($Object,[string]$Name,$Default=0) {
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    return $property.Value
}

function Read-StationDeviceOutput([string]$Executable,[string]$Arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Executable
    $info.Arguments = $Arguments
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($info)
    try {
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(8000)) {
            $process.Kill()
            throw 'The device query timed out.'
        }
        if ($process.ExitCode -ne 0) { throw 'The device query failed.' }
        ($out.GetAwaiter().GetResult() + [Environment]::NewLine + $err.GetAwaiter().GetResult()) -split '\r?\n'
    } finally { $process.Dispose() }
}

function Get-StationCapacitySnapshot {
    [CmdletBinding()]
    param([string]$VulkanExecutable)

    $system = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $memory = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -ErrorAction SilentlyContinue
    $commitLimit = [long]$memory.CommitLimit
    $committed = [long]$memory.CommittedBytes
    $devices = @()
    $nvidia = Get-Command 'nvidia-smi.exe' -CommandType Application -ErrorAction SilentlyContinue
    if ($nvidia -and $VulkanExecutable -and (Test-Path -LiteralPath $VulkanExecutable -PathType Leaf)) {
        try {
            $nvml = @(
                foreach ($line in (Read-StationDeviceOutput $nvidia.Source '--query-gpu=name,memory.total,memory.free --format=csv,noheader,nounits')) {
                    $parts = $line.Split(',') | ForEach-Object { $_.Trim() }
                    if ($parts.Count -eq 3 -and $parts[1] -match '^\d+$' -and $parts[2] -match '^\d+$') {
                        [pscustomobject]@{ Device=$parts[0]; TotalBytes=[long]$parts[1]*1MB; FreeBytes=[long]$parts[2]*1MB }
                    }
                }
            )
            $devices = @(
                foreach ($line in (Read-StationDeviceOutput $VulkanExecutable '--list-devices')) {
                    if ([string]$line -notmatch '^\s*(?<device>Vulkan\d+):\s*(?<card>NVIDIA .+?) \(') { continue }
                    $device = $Matches.device
                    $card = $Matches.card
                    $matchesByName = @($nvml | Where-Object Device -eq $card)
                    if ($matchesByName.Count -eq 1) {
                        $matched = $matchesByName[0]
                        [pscustomobject]@{
                            Name=$device; Device=$card; VerifiedNvidia=$true
                            TotalBytes=$matched.TotalBytes; FreeBytes=$matched.FreeBytes
                            UsedBytes=$matched.TotalBytes-$matched.FreeBytes
                        }
                    }
                }
            )
        } catch { $devices = @() }
    }
    [pscustomobject]@{
        TotalRamBytes=[long]$system.TotalPhysicalMemory
        AvailableRamBytes=[long]$os.FreePhysicalMemory*1KB
        CommitLimitBytes=$commitLimit; CommitChargeBytes=$committed
        CommitAvailableBytes=[long][Math]::Max(0L,($commitLimit-$committed))
        GpuDevices=$devices
    }
}

function Find-StationModelPlacement {
    param(
        [long]$RamBudget,[long]$GpuBudget,[long]$Weights,[long]$KvCache,[long]$Projector,
        [long]$RamOverhead,[long]$GpuOverhead,[int]$Layers,[int]$MaxLayers,[string]$Backend
    )
    if ($Backend -ne 'CPU' -and $Layers -gt 0 -and $GpuBudget -gt $GpuOverhead) {
        # GGUF byte estimates retain a margin for uneven tensors and alignment.
        for ($count = [Math]::Min($MaxLayers,$Layers); $count -ge 1; $count--) {
            $portion = $count / [double]$Layers
            $offloaded = [long][Math]::Ceiling($Weights*$portion)
            $gpuKv = [long][Math]::Ceiling($KvCache*$portion)
            $vram = $offloaded+$gpuKv+$Projector+$GpuOverhead
            $ram = $Weights-$offloaded+$KvCache-$gpuKv+$Projector+$RamOverhead
            if ($vram -le $GpuBudget -and $ram -le $RamBudget) {
                return [pscustomobject]@{ Backend='Vulkan'; Layers=$count; Ram=$ram; Gpu=$vram }
            }
        }
    }
    $ram = $Weights+$KvCache+$Projector+$RamOverhead
    if ($Backend -ne 'Vulkan' -and $ram -le $RamBudget) {
        return [pscustomobject]@{ Backend='CPU'; Layers=0; Ram=$ram; Gpu=0L }
    }
}

function Get-StationModelCapacity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][long]$ModelBytes,
        [Parameter(Mandatory)][ValidateRange(1024,1048576)][int]$ContextSize,
        $Metadata,
        [switch]$CatalogEstimate,
        [ValidateSet('Auto','CPU','Vulkan')][string]$Backend = 'Auto',
        [string]$GpuDevice = 'Auto',
        [ValidateRange(0,999)][int]$GpuLayers = 999,
        [long]$ProjectorBytes,
        [long]$AdditionalRamBytes,
        [ValidateRange(1,3)][int]$ParallelRequests = 1,
        $Snapshot
    )
    if (!$Snapshot) { $Snapshot = Get-StationCapacitySnapshot }
    $physical = [long]$Snapshot.TotalRamBytes
    $available = [long]$Snapshot.AvailableRamBytes
    $commitLimit = [long](Get-StationProperty $Snapshot 'CommitLimitBytes')
    $commit = [long](Get-StationProperty $Snapshot 'CommitAvailableBytes')
    # Keep a smaller floor on compact 8 GiB machines while retaining the
    # proportional reserve used by high-end hosts.
    $ramFloor = [long][Math]::Min([long]4GB,[long][Math]::Max([long]1536MB,[long][Math]::Ceiling($physical*0.25)))
    $reservedRam = [long][Math]::Max($ramFloor,[long][Math]::Ceiling($physical*0.12))
    $idleRam = [long][Math]::Max(0L,($physical-$reservedRam))
    $liveRam = [long][Math]::Max(0L,([Math]::Min($physical,$available)-$reservedRam))
    if ($commitLimit -gt 0 -or $commit -gt 0) {
        $commitReserve = [long][Math]::Min([long]2GB,[long][Math]::Max([long]512MB,[long][Math]::Ceiling($physical*0.10)))
        $liveRam = [long][Math]::Max(0L,[Math]::Min($liveRam,($commit-$commitReserve)))
    }
    $layers = [int](Get-StationProperty $Metadata 'LayerCount')
    $kvPerToken = [long](Get-StationProperty $Metadata 'KvBytesPerToken')
    $contextLimit = [long](Get-StationProperty $Metadata 'ContextLength')
    $unknownMetadata = ($layers -le 0 -or $kvPerToken -le 0)
    $estimateOnly = !$Metadata -or $CatalogEstimate
    if ($kvPerToken -le 0) { $kvPerToken = 768KB }
    # A catalog entry can estimate split placement before download. Only verified
    # installed GGUF layer counts can select real GPU layer counts at startup.
    if (!$Metadata) { $layers = 80 }
    $weights = [long][Math]::Ceiling($ModelBytes*1.08)
    $totalContextSize = $ContextSize * $ParallelRequests
    $kvBytes = $kvPerToken * [long]([Math]::Ceiling($totalContextSize / 256.0) * 256)
    $slotOverhead = [long](($ParallelRequests - 1) * 128MB)
    $placement = @{
        Weights=$weights; KvCache=$kvBytes; Projector=$ProjectorBytes
        RamOverhead=[long]1536MB+$AdditionalRamBytes+$slotOverhead; GpuOverhead=[long]1024MB+$slotOverhead
        Layers=$layers; MaxLayers=$GpuLayers; Backend=$Backend
    }
    $reasons = [Collections.Generic.List[string]]::new()
    if ($unknownMetadata) { $reasons.Add('Exact GGUF layout is unknown. Cache and capacity are estimates.') }
    $hostKnown = $physical -gt 0 -and $available -gt 0
    if (!$hostKnown) { $reasons.Add('Available physical RAM could not be verified.') }
    $contextAllowed = $contextLimit -le 0 -or $ContextSize -le $contextLimit
    if (!$contextAllowed) { $reasons.Add("This file advertises a maximum context of $contextLimit tokens.") }
    $idle = $null
    $live = $null
    $idleGpu = 0L
    $liveGpu = 0L
    $idleGpuDevice = $null
    $liveGpuDevice = $null
    if ($hostKnown -and $contextAllowed -and $ModelBytes -gt 0) {
        if ($Backend -eq 'CPU') {
            $cpuPlacement = Find-StationModelPlacement @placement -RamBudget $idleRam -GpuBudget 0
            $cpuLivePlacement = Find-StationModelPlacement @placement -RamBudget $liveRam -GpuBudget 0
            if ($cpuPlacement -and $cpuPlacement.Backend -eq 'CPU') { $idle = $cpuPlacement }
            if ($cpuLivePlacement -and $cpuLivePlacement.Backend -eq 'CPU') { $live = $cpuLivePlacement }
        } else {
            $candidateDevices = if ($GpuDevice -eq 'Auto') {
                @($Snapshot.GpuDevices | Where-Object { $_.VerifiedNvidia -and [long]$_.TotalBytes -gt 0 })
            } else {
                @($Snapshot.GpuDevices | Where-Object { $_.Name -eq $GpuDevice -and $_.VerifiedNvidia -and [long]$_.TotalBytes -gt 0 } | Select-Object -First 1)
            }
            foreach ($candidate in $candidateDevices) {
                $total = [long]$candidate.TotalBytes
                $free = [long][Math]::Min($total,[long]$candidate.FreeBytes)
                $reserved = [long][Math]::Max([long]1536MB,[long][Math]::Ceiling($total*0.10))
                $candidateIdleGpu = [long][Math]::Max(0L,($total-$reserved))
                $candidateLiveGpu = [long][Math]::Max(0L,($free-$reserved))
                if (Get-StationProperty $candidate 'Busy' $false) { $candidateLiveGpu = 0L }
                $idleGpu = [Math]::Max($idleGpu,$candidateIdleGpu)
                $liveGpu = [Math]::Max($liveGpu,$candidateLiveGpu)
                $candidateIdle = Find-StationModelPlacement @placement -RamBudget $idleRam -GpuBudget $candidateIdleGpu
                $candidateLive = Find-StationModelPlacement @placement -RamBudget $liveRam -GpuBudget $candidateLiveGpu
                if ($candidateIdle -and ($null -eq $idle -or $candidateIdle.Layers -gt $idle.Layers -or ($candidateIdle.Layers -eq $idle.Layers -and [string]$candidate.Name -lt [string]$idleGpuDevice.Name))) {
                    $idle = $candidateIdle; $idleGpuDevice = $candidate
                }
                if ($candidateLive -and ($null -eq $live -or $candidateLive.Layers -gt $live.Layers -or ($candidateLive.Layers -eq $live.Layers -and [string]$candidate.Name -lt [string]$liveGpuDevice.Name))) {
                    $live = $candidateLive; $liveGpuDevice = $candidate
                }
            }
            # Auto is also useful on CPU-only hosts. Do not turn an explicit
            # Vulkan request into a CPU plan when its selected device is absent.
            if ($Backend -eq 'Auto' -and !$candidateDevices.Count) {
                $cpuPlacement = Find-StationModelPlacement @placement -RamBudget $idleRam -GpuBudget 0
                $cpuLivePlacement = Find-StationModelPlacement @placement -RamBudget $liveRam -GpuBudget 0
                if ($cpuPlacement -and $cpuPlacement.Backend -eq 'CPU') { $idle = $cpuPlacement }
                if ($cpuLivePlacement -and $cpuLivePlacement.Backend -eq 'CPU') { $live = $cpuLivePlacement }
            }
        }
    }
    if (!$idle) { $reasons.Add('The model and requested context exceed the supported memory budget.') }
    elseif (!$live) { $reasons.Add('This host can fit the model at idle. Free RAM or dedicated VRAM and check again.') }
    elseif ($estimateOnly) { $reasons.Add('Expected to fit. The downloaded GGUF is checked again before loading.') }
    else { $reasons.Add("Fits at $ContextSize tokens with $($live.Layers) GPU layers.") }
    $proposed = if ($live) { $live } else { $idle }
    $proposedGpuDevice = if ($proposed -and $proposed.Backend -eq 'Vulkan') {
        if ($live -and $proposed -eq $live) { [string]$liveGpuDevice.Name } else { [string]$idleGpuDevice.Name }
    } else { '' }
    $proposedGpu = if ($live -and $proposed -eq $live) { $liveGpuDevice } else { $idleGpuDevice }
    $proposedGpuTotal = if ($proposedGpu) { [long]$proposedGpu.TotalBytes } else { 0L }
    $proposedGpuFree = if ($proposedGpu) { [long][Math]::Min($proposedGpuTotal,[long]$proposedGpu.FreeBytes) } else { 0L }
    $overhead = $kvBytes+$ProjectorBytes+$placement.RamOverhead
    $hostGpuAllowance = if ($layers -gt 0) { [Math]::Max(0L,($idleGpu-$placement.GpuOverhead-$ProjectorBytes)) } else { 0 }
    $liveGpuAllowance = if ($layers -gt 0) { [Math]::Max(0L,($liveGpu-$placement.GpuOverhead-$ProjectorBytes)) } else { 0 }
    [pscustomobject]@{
        fitsHost=[bool]$idle; canStart=[bool]$live; unknown=!$hostKnown; estimateOnly=$estimateOnly
        message=($reasons -join ' '); backend=if ($proposed) { $proposed.Backend } else { $Backend }
        gpuLayers=[int]$proposed.Layers; contextSize=$ContextSize; totalContextSize=$totalContextSize
        parallelRequests=$ParallelRequests; modelBytes=$ModelBytes
        gpuBytes=[long]$proposed.Gpu; ramBytes=[long]$proposed.Ram; availableRamBytes=$available
        availableGpuBytes=$proposedGpuFree
        gpuDevice=$proposedGpuDevice
        maxHostModelBytes=[Math]::Max(0L,[long][Math]::Floor(($idleRam+$hostGpuAllowance-$overhead)/1.08))
        maxLiveModelBytes=[Math]::Max(0L,[long][Math]::Floor(($liveRam+$liveGpuAllowance-$overhead)/1.08))
        reasons=$reasons.ToArray()
    }
}
