# Local llama.cpp router. LiteLLM sees stable aliases while one selected GGUF is resident.
function Write-StationRouterPreset([string]$Path, [object[]]$Plans) {
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('version = 1')
    foreach ($plan in $Plans) {
        $model = $plan.model
        $fit = $plan.capacity
        if ($model.Name -notmatch '^[a-zA-Z0-9_.-]+$' -or $model.Path -match '[\r\n;#]' -or $model.Projector -match '[\r\n;#]') {
            throw 'The model name or path cannot be represented in a llama.cpp preset.'
        }
        $lines.Add("[$($model.Name)]")
        $lines.Add("model = $($model.Path.Replace('\','/'))")
        $lines.Add("ctx-size = $($fit.totalContextSize)")
        $lines.Add("n-gpu-layers = $($fit.gpuLayers)")
        $lines.Add("parallel = $($fit.parallelRequests)")
        $lines.Add('batch-size = 512')
        $lines.Add('ubatch-size = 256')
        $lines.Add('fit = off')
        if ($model.Projector) { $lines.Add("mmproj = $($model.Projector.Replace('\','/'))") }
        $device = if ($fit.backend -eq 'Vulkan') { $fit.gpuDevice } else { 'none' }
        $lines.Add("device = $device")
    }
    [IO.File]::WriteAllLines($Path,$lines,[Text.UTF8Encoding]::new($false))
}

function Invoke-StationRouterRequest {
    param([int]$Port,[string]$Key,[string]$Route,[string]$Model,[int]$Timeout = 10)
    $parameters = @{
        Uri = "http://127.0.0.1:${Port}$Route"
        Headers = @{Authorization="Bearer $Key"}
        TimeoutSec = $Timeout
        UseBasicParsing = $true
        MaximumRedirection = 0
        ErrorAction = 'Stop'
    }
    if ($Model) {
        $parameters.Method = 'Post'
        $parameters.ContentType = 'application/json'
        $parameters.Body = @{model=$Model} | ConvertTo-Json -Compress
    }
    Invoke-RestMethod @parameters
}

function Update-StationRouterPreset([string]$Preset,[object[]]$Plans,[int]$Port,[string]$Key) {
    $temporary = "$Preset.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        Write-StationRouterPreset $temporary $Plans
        [IO.File]::Replace($temporary,$Preset,[NullString]::Value)
        Invoke-StationRouterRequest $Port $Key '/models?reload=1' -Timeout 30
    } finally { [IO.File]::Delete($temporary) }
}

function Wait-StationRouterModel {
    param([int]$Port,[string]$Key,[string]$Name,[string]$State,[int]$Timeout = 180,$StopSignal)
    $until = [DateTime]::UtcNow.AddSeconds($Timeout)
    do {
        if ($StopSignal -and $StopSignal.WaitOne(0)) { throw 'The inference service is stopping.' }
        $row = (Invoke-StationRouterRequest $Port $Key '/models').data | Where-Object id -ceq $Name | Select-Object -First 1
        if ($row.status.value -eq $State) { return }
        if ($row.status.failed -and $State -eq 'loaded') { throw "llama.cpp could not load $Name (exit $($row.status.exit_code))." }
        Start-Sleep -Milliseconds 400
    } until ([DateTime]::UtcNow -ge $until)
    throw "Timed out waiting for $Name to become $State."
}

function Get-StationRouterCredential([string]$InstallRoot) {
    $protected = (Get-Content -LiteralPath (Join-Path $InstallRoot 'state/windows/router-key.dpapi') -Raw -ErrorAction Stop).Trim() | ConvertTo-SecureString
    [pscredential]::new('station-router',$protected).GetNetworkCredential().Password
}

function Get-StationLiveChatModel([string]$InstallRoot,[switch]$IncludePath) {
    $path = Join-Path $InstallRoot 'state/windows/chat-servers.json'
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Start the core with a configured chat model.' }
    $state = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if (!$state.routerPort -and $state.primary) {
        if (!$IncludePath) { return [string]$state.primary }
        return [pscustomobject]@{ Name=[string]$state.primary; Path=[string]$state.primaryPath }
    }
    if ($state.routerPort) {
        $key = Get-StationRouterCredential $InstallRoot
        $active = (Invoke-StationRouterRequest $state.routerPort $key '/models').data |
            Where-Object { $_.status.value -in @('loaded','sleeping') } | Select-Object -First 1
        if ($active) {
            if (!$IncludePath) { return [string]$active.id }
            $model = $state.routerModels | Where-Object { $_.model.Name -ceq $active.id } | Select-Object -First 1
            return [pscustomobject]@{ Name=[string]$active.id; Path=[string]$model.model.Path }
        }
    }
    throw 'Load a chat model on the Models page.'
}

function Assert-StationRouterPlacement([string]$InstallRoot, $Plan) {
    $model = $Plan.model
    $fit = $Plan.capacity
    $device = if ($fit.gpuDevice) { [string]$fit.gpuDevice } else { 'Auto' }
    $limit = if ($fit.gpuLayers -gt 0) { [int]$fit.gpuLayers } else { 999 }
    $available = Get-StationChatCapacity -InstallRoot $InstallRoot -ModelPath $model.Path -Projector $model.Projector `
        -ContextSize $fit.contextSize -ParallelRequests (Get-StationParallelRequests $fit.parallelRequests) -Backend $fit.backend -GpuDevice $device -GpuLayers $limit
    if (!$available.canStart -or $available.gpuLayers -ne $fit.gpuLayers) {
        throw "$($model.Name) cannot use its configured placement with the resources currently free. $($available.message)"
    }
}

function Invoke-StationRouterSwitch([string]$InstallRoot,[string]$Path) {
    $receiptPath = Join-Path $InstallRoot 'state/windows/chat-servers.json'
    $state = Get-Content -LiteralPath $receiptPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (!$state.routerPort -or !$state.routerModels) { throw 'Start the core in on-demand mode before switching models.' }
    $port = [int]$state.routerPort
    $target = $state.routerModels | Where-Object { $_.model.Path -eq $Path } | Select-Object -First 1
    if (!$target) { throw 'Add this model to the serving list and restart the core to make it available on demand.' }
    $key = Get-StationRouterCredential $InstallRoot
    $models = (Invoke-StationRouterRequest $port $key '/models').data
    if ($models | Where-Object { $_.status.value -in @('loading','unloading') }) { throw 'Wait for the current model operation to finish.' }
    $current = $models | Where-Object { $_.status.value -in @('loaded','sleeping') } | Select-Object -First 1
    $name = [string]$target.model.Name
    if ($current.id -ceq $name) { return $name }
    if (!(Test-Path -LiteralPath $target.model.Path -PathType Leaf)) { throw 'The requested model file is missing.' }
    $previous = $null
    if ($current) {
        $previous = $state.routerModels | Where-Object { $_.model.Name -ceq $current.id } | Select-Object -First 1
        if (!$previous) { throw 'The running model is outside the serving profile.' }
        if ($current.status.value -eq 'loaded') {
            $encoded = [Uri]::EscapeDataString([string]$current.id)
            $response = Invoke-StationRouterRequest $port $key "/slots?model=$encoded&autoload=false"
            $slots = @($response | Where-Object { $null -ne $_ })
            if (!$slots.Count -or ($slots | Where-Object { !$_.PSObject.Properties['is_processing'] -or $_.is_processing })) {
                throw 'Wait for the active chat request to finish before switching.'
            }
        }
        $null = Invoke-StationRouterRequest $port $key '/models/unload?wait=1' $current.id 45
        Wait-StationRouterModel $port $key $current.id 'unloaded' 45
    }
    try {
        if ($target.discovered -and $state.routerPreset) {
            $placement = Get-StationChatCapacity -InstallRoot $InstallRoot -ModelPath $target.model.Path -ContextSize $target.model.ContextSize
            if (!$placement.canStart) { throw "$name cannot fit the currently available memory. $($placement.message)" }
            $target.capacity = $placement
            $updated = Update-StationRouterPreset $state.routerPreset $state.routerModels $port $key
            if ($name -cnotin @($updated.data.id)) { throw 'The router did not register the selected model.' }
        } else {
            Assert-StationRouterPlacement $InstallRoot $target
        }
        $null = Invoke-StationRouterRequest $port $key '/models/load' $name 45
        Wait-StationRouterModel $port $key $name 'loaded'
        if ($target.discovered) { Save-StationChatProfile $receiptPath $state -KeepPrevious }
        return $name
    } catch {
        $cause = $_.Exception.Message
        if (!$previous) { throw }
        try {
            $row = (Invoke-StationRouterRequest $port $key '/models').data | Where-Object id -ceq $name
            if ($row.status.value -and $row.status.value -ne 'unloaded') {
                $null = Invoke-StationRouterRequest $port $key '/models/unload?wait=1' $name 45
                Wait-StationRouterModel $port $key $name 'unloaded' 45
            }
            Assert-StationRouterPlacement $InstallRoot $previous
            $null = Invoke-StationRouterRequest $port $key '/models/load' $previous.model.Name 45
            Wait-StationRouterModel $port $key $previous.model.Name 'loaded'
        } catch { throw "$cause The previous model could not be restored: $($_.Exception.Message)" }
        throw "$cause Restored $($previous.model.Name)."
    }
}
