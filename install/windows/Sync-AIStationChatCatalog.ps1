[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [ValidateSet('Refresh','Select')][string]$Action = 'Refresh',
    [ValidatePattern('^[a-zA-Z0-9_.-]+$')][string]$Alias
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
. (Join-Path $PSScriptRoot 'native/ChatServingCapacity.ps1')
. (Join-Path $PSScriptRoot 'native/ChatRouter.ps1')
. (Join-Path $PSScriptRoot 'native/LocalModelInventory.ps1')
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
$lock = Enter-AIStationConfigurationLock -InstallRoot $InstallRoot
try {
    $receiptPath = Join-Path $InstallRoot 'state/windows/chat-servers.json'
    $receipt = Get-Content -LiteralPath $receiptPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (!$receipt.routerPort -or !$receipt.routerPreset) { throw 'Start Core in on-demand mode first.' }
    if ($Action -eq 'Select') {
        $route = $receipt.chatRoutes | Where-Object alias -ceq $Alias | Select-Object -First 1
        $plan = $receipt.routerModels | Where-Object { $_.model.Name -ceq $route.server } | Select-Object -First 1
        if (!$plan) { throw 'This model is no longer in the local chat catalog.' }
        $null = Invoke-StationRouterSwitch $InstallRoot $plan.model.Path
        @{ok=$true; model=$route.server} | ConvertTo-Json -Compress
        return
    }

    $inventory = @( (Get-StationLocalModels $InstallRoot).models | Where-Object canActivate | Sort-Object relativePath )
    $fingerprint = ($inventory | ForEach-Object {
        "$($_.relativePath)|$($_.size)|$([IO.File]::GetLastWriteTimeUtc($_.path).Ticks)"
    }) -join "`n"
    if ($null -ne $receipt.inventoryFingerprint -and $receipt.inventoryFingerprint -ceq $fingerprint) {
        @{ok=$true} | ConvertTo-Json -Compress
        return
    }
    $pinned = @($receipt.routerModels | Where-Object { !$_.discovered })
    $pinnedNames = @($pinned.model.Name)
    $routes = @($receipt.chatRoutes | Where-Object server -in $pinnedNames)
    $knownAliases = @($routes.alias) + @('Qwen3-ASR-1.7B','piper')
    $plans = @($pinned)
    $snap = Get-StationChatHostSnapshot -InstallRoot $InstallRoot
    $snap.AvailableRamBytes = $snap.TotalRamBytes
    $snap.CommitAvailableBytes = $snap.CommitLimitBytes
    foreach ($gpu in $snap.GpuDevices) { $gpu.FreeBytes = $gpu.TotalBytes }
    foreach ($entry in $inventory) {
        if ($entry.path -in @($pinned.model.Path) -or $entry.path -match '[\r\n;#]') { continue }
        $name = ($entry.filename -replace '(?i)\.gguf$','') -replace '[^a-zA-Z0-9_.-]+','-'
        if (!$name) { continue }
        if ($name -in $knownAliases) {
            $tag = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($entry.relativePath))
            $hash = [Security.Cryptography.SHA256]::Create()
            try { $suffix = ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::ASCII.GetBytes($tag)))).Replace('-','').Substring(0,10).ToLowerInvariant() }
            finally { $hash.Dispose() }
            $name = "$name-$suffix"
        }
        try {
            foreach ($contextSize in @(16384,8192,4096)) {
                $plan = Get-StationChatCapacity -InstallRoot $InstallRoot -ModelPath $entry.path -ContextSize $contextSize -Snapshot $snap -AdditionalRamBytes ([long]$receipt.asrReserve)
                if ($plan.canStart) { break }
            }
            if (!$plan.canStart) { continue }
            $spec = Get-StationChatCapacitySpec $entry.path $name '' $receipt.routerPort $plan.contextSize 'Auto' 999 1
        } catch { continue }
        $plans += [pscustomobject]@{model=$spec;capacity=$plan;discovered=$true}
        $routes += [pscustomobject]@{alias=$name;server=$name;kind='chat';slots=1;contextSize=$plan.contextSize;port=$receipt.routerPort}
        $knownAliases += $name
    }
    $key = Get-StationRouterCredential $InstallRoot
    $native = (Update-StationRouterPreset $receipt.routerPreset $plans $receipt.routerPort $key).data
    $nativeNames = @($native.id)
    $receipt.routerModels = @($plans | Where-Object { $_.model.Name -cin $nativeNames })
    $receipt.chatRoutes = @($routes | Where-Object server -cin $nativeNames)
    $receipt | Add-Member -NotePropertyName inventoryFingerprint -NotePropertyValue $fingerprint -Force
    Save-StationChatProfile $receiptPath $receipt -KeepPrevious
    @{ok=$true} | ConvertTo-Json -Compress
} catch {
    @{ok=$false;error=$_.Exception.Message} | ConvertTo-Json -Compress
    exit 2
} finally {
    $lock.ReleaseMutex()
    $lock.Dispose()
}
