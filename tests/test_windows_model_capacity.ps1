$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../install/windows/native/ChatServingCapacity.ps1')

$meta = [pscustomobject]@{LayerCount=80; KvBytesPerToken=327680L; ContextLength=32768}
function New-TestHost([long]$Ram,[long]$Available,[long]$Gpu,[long]$GpuFree,[bool]$Dedicated=$true) {
    [pscustomobject]@{
        TotalRamBytes=$Ram; AvailableRamBytes=$Available; CommitLimitBytes=96GB; CommitAvailableBytes=65GB
        GpuDevices=@([pscustomobject]@{Name='Vulkan0'; VerifiedNvidia=$Dedicated; TotalBytes=$Gpu; FreeBytes=$GpuFree})
    }
}
$idle = New-TestHost 64GB 54GB 24GB 22GB
$ready = Get-StationModelCapacity -ModelBytes 44GB -ContextSize 4096 -Metadata $meta -Snapshot $idle
if (!$ready.fitsHost -or !$ready.canStart -or $ready.backend -ne 'Vulkan' -or $ready.gpuLayers -le 0 -or $ready.gpuLayers -ge 80) {
    throw 'The 44 GiB model should get a bounded hybrid plan.'
}
$busy = New-TestHost 64GB 41GB 24GB 4GB
$blocked = Get-StationModelCapacity -ModelBytes 44GB -ContextSize 4096 -Metadata $meta -Snapshot $busy
if (!$blocked.fitsHost -or $blocked.canStart -or $blocked.maxLiveModelBytes -ge $blocked.maxHostModelBytes) {
    throw 'The ceiling must distinguish physical host capacity from live pressure.'
}
$weak = New-TestHost 16GB 12GB 8GB 7GB
$blocked = Get-StationModelCapacity -ModelBytes 44GB -ContextSize 4096 -Metadata $meta -Snapshot $weak
if ($blocked.fitsHost -or $blocked.canStart) { throw 'A weak host was incorrectly admitted.' }
$shared = New-TestHost 32GB 26GB 32GB 30GB $false
$blocked = Get-StationModelCapacity -ModelBytes 44GB -ContextSize 4096 -Metadata $meta -Snapshot $shared
if ($blocked.fitsHost -or $blocked.canStart) { throw 'Shared graphics memory was counted as dedicated VRAM.' }

# Auto evaluates each verified adapter independently; it must never combine
# two cards into one fictitious Vulkan heap. Equal candidates also tie-break by
# the stable Vulkan device name.
$multi = New-TestHost 64GB 54GB 8GB 7GB
$multi.GpuDevices = @(
    [pscustomobject]@{Name='Vulkan1'; VerifiedNvidia=$true; TotalBytes=8GB; FreeBytes=7GB}
    [pscustomobject]@{Name='Vulkan0'; VerifiedNvidia=$true; TotalBytes=8GB; FreeBytes=7GB}
)
$auto = Get-StationModelCapacity -ModelBytes 44GB -ContextSize 4096 -Metadata $meta -GpuDevice Auto -Snapshot $multi
if ($auto.gpuDevice -ne 'Vulkan0' -or $auto.gpuBytes -gt 8GB) {
    throw 'Auto must choose one deterministic device without summing VRAM.'
}
$multi.GpuDevices[0].TotalBytes = 12GB
$multi.GpuDevices[0].FreeBytes = 11GB
$auto = Get-StationModelCapacity -ModelBytes 44GB -ContextSize 4096 -Metadata $meta -GpuDevice Auto -Snapshot $multi
if ($auto.gpuDevice -ne 'Vulkan1' -or $auto.gpuLayers -le 0 -or $auto.gpuBytes -gt 12GB) {
    throw 'Auto must prefer the independently verified device with more layers.'
}

# Auto falls back to a CPU plan when no verified NVIDIA Vulkan device exists,
# including a compact but realistic 8 GiB host.
$compact = New-TestHost 8GB 7GB 0 0 $false
$cpu = Get-StationModelCapacity -ModelBytes 2500MB -ContextSize 1024 -Metadata $meta -GpuDevice Auto -Snapshot $compact
if (!$cpu.canStart -or $cpu.backend -ne 'CPU' -or $cpu.gpuDevice -ne '' -or $cpu.gpuBytes -ne 0) {
    throw 'An 8 GiB CPU-only host should receive a bounded CPU plan.'
}
$commit = New-TestHost 64GB 54GB 24GB 22GB
$commit.CommitAvailableBytes = 0
$blocked = Get-StationModelCapacity -ModelBytes 12GB -ContextSize 4096 -Metadata $meta -Backend CPU -Snapshot $commit
if ($blocked.canStart) { throw 'A known exhausted commit budget was ignored.' }
$blocked = Get-StationModelCapacity -ModelBytes 12GB -ContextSize 65536 -Metadata $meta -Snapshot $idle
if ($blocked.fitsHost -or $blocked.canStart) { throw 'An excessive context was admitted.' }

function Get-StationGgufProfile([string]$ModelPath) {
    [pscustomobject]@{ModelBytes=9GB; LayerCount=24; KvBytesPerToken=131072L; ContextLength=8192}
}
$modelSet = @(
    Get-StationChatCapacitySpec 'first.gguf' 'first' '' 18183 1024 'CPU' 999
    Get-StationChatCapacitySpec 'second.gguf' 'second' '' 18184 1024 'CPU' 999
    Get-StationChatCapacitySpec 'third.gguf' 'third' '' 18185 1024 'CPU' 999
)
$testRoot = (Resolve-Path $PSScriptRoot).Path
$plans = @(Get-StationChatBatchCapacity -InstallRoot $testRoot -Models $modelSet -Snapshot $idle)
if ($plans.Count -ne 3 -or ($plans.model.Name -join ',') -ne 'first,second,third') {
    throw 'All three fitted chat models must retain their identity and ports.'
}
$admitted = $true
try { $null = @(Get-StationChatBatchCapacity -InstallRoot $testRoot -Models $modelSet -Snapshot $busy) }
catch {
    if ($_.Exception.Message -notmatch '^third:') { throw }
    $admitted = $false
}
if ($admitted) { throw 'The third model was admitted after prior models reserved the remaining RAM.' }

$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('ai-station-capacity-' + [guid]::NewGuid().ToString('N'))
$vulkan = Join-Path $fixtureRoot 'runtime/llama-vulkan/llama-server.exe'
try {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $vulkan))
    [IO.File]::WriteAllBytes($vulkan,[byte[]]@())
    $dual = New-TestHost 32GB 27GB 10GB 10GB
    $dual.GpuDevices += @([pscustomobject]@{Name='Vulkan1'; VerifiedNvidia=$true; TotalBytes=10GB; FreeBytes=10GB})
    $pair = @(
        Get-StationChatCapacitySpec 'first.gguf' 'first' '' 18183 1024 'Auto' 999
        Get-StationChatCapacitySpec 'second.gguf' 'second' '' 18184 1024 'Auto' 999
    )
    $placements = @(Get-StationChatBatchCapacity -InstallRoot $fixtureRoot -Models $pair -Snapshot $dual)
    if (($placements.capacity.gpuDevice -join ',') -ne 'Vulkan0,Vulkan1') {
        throw 'The next model must use the capacity left on each specific GPU.'
    }

    . (Join-Path $PSScriptRoot '../install/windows/native/ModelRecommendations.ps1')
    function Get-StationLocalModels($Root) { [pscustomobject]@{models=@()} }
    function Get-StationModelProfile($Root) { $null }
    $catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../install/windows/native/models.json') -Raw | ConvertFrom-Json
    $entryHost = New-TestHost 8GB 5GB 0 0 $false
    $entryAdvice = Get-StationModelRecommendations -InstallRoot $fixtureRoot -Role 'chat' -ContextSize 4096 -Catalog $catalog -Snapshot $entryHost
    $readyChat = @($entryAdvice.catalog | Where-Object status -eq 'fitsNow')
    $starter = $readyChat | Where-Object id -eq 'qwen2.5-1.5b-instruct-q4-k-m'
    if (!$starter -or $starter.capacity.backend -ne 'CPU' -or !$starter.capacity.estimateOnly -or
        $readyChat[0].size -gt $starter.size) {
        throw 'An 8 GiB CPU-only machine should see a realistic compact chat option.'
    }
    $coding = Get-StationModelRecommendations -InstallRoot $fixtureRoot -Role 'coding' -ContextSize 4096 -Catalog $catalog -Snapshot $entryHost
    $expectedCoding = @($catalog | Where-Object { 'coding' -in (@($_.role) + @($_.roles)) } | ForEach-Object id)
    if (Compare-Object @($expectedCoding | Sort-Object) @($coding.catalog.id | Sort-Object)) {
        throw 'Coding fit should match the models tagged for coding.'
    }
} finally {
    if ([IO.File]::Exists($vulkan)) { [IO.File]::Delete($vulkan) }
    $vulkanDir = Split-Path -Parent $vulkan
    foreach ($directory in @($vulkanDir,(Split-Path -Parent $vulkanDir),$fixtureRoot)) {
        if ([IO.Directory]::Exists($directory)) { [IO.Directory]::Delete($directory) }
    }
}
'Windows model capacity fixtures passed.'
