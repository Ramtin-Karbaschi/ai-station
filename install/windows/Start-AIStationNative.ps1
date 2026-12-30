<#
.SYNOPSIS
    Run or stop the Windows-native AI Station core in a foreground supervisor.
.DESCRIPTION
    Set AI_STATION_API_KEY in the environment before starting. The supervisor
    owns both child processes until stopped. Use -Action Stop from another
    terminal for the same install root, or press Ctrl+C in the first terminal.
#>
[CmdletBinding()]
param(
    [ValidateSet('Start','Stop','Status')][string]$Action = 'Start',
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [string]$Model,
    [ValidatePattern('^[a-zA-Z0-9_.-]+$')][string]$ModelName = 'local-model',
    [string]$Projector,
    [ValidatePattern('^[a-zA-Z0-9_.-]+$')][string]$AdditionalModelName,
    [ValidateRange(0,65535)][int]$VoicePort,
    [ValidateRange(1,65535)][int]$Port = 4000,
    [ValidateRange(1,65535)][int]$LlamaPort = 18083,
    [ValidateRange(0,1048576)][int]$ContextSize = 0,
    [ValidateSet('Auto','CPU','Vulkan')][string]$Backend = 'CPU',
    [ValidatePattern('^(Auto|Vulkan[0-9]+)$')][string]$GpuDevice = 'Auto',
    [ValidateRange(1,999)][int]$GpuLayers = 999,
    [object[]]$ConcurrentModels,
    [ValidateRange(1,3)][int]$PrimaryRequests = 1,
    [switch]$OnDemandModels,
    [switch]$DiscoverChatModels,
    [string]$AsrModel,
    [string]$AsrProjector,
    [ValidateRange(1,65535)][int]$AsrPort = 18092,
    [switch]$AdaptiveStarter,
    [ValidateRange(10,600)][int]$TimeoutSeconds = 120
)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\').ToLowerInvariant()
$sha = [Security.Cryptography.SHA256]::Create()
try { $id = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($root))).Replace('-','') }
finally { $sha.Dispose() }
$eventName = "Local\AIStationStop-$id"
$mutexName = "Local\AIStationRuntime-$id"

if ($Action -ne 'Start') {
    try { $signal = [Threading.EventWaitHandle]::OpenExisting($eventName) }
    catch [Threading.WaitHandleCannotBeOpenedException] { Write-Output 'Stopped'; return }
    try {
        if ($Action -eq 'Stop') { [void]$signal.Set(); Write-Output 'Stop requested' }
        else { Write-Output 'Supervisor running' }
    } finally { $signal.Dispose() }
    return
}

if ($Port -eq $LlamaPort) { throw 'The API and internal ports must differ.' }
if ($VoicePort -and $VoicePort -in @($Port,$LlamaPort)) { throw 'The voice port must differ from the API and chat backend ports.' }
$asrEnabled = [bool]($AsrModel -or $AsrProjector)
if ($asrEnabled -and $AsrPort -in @($Port,$LlamaPort,$VoicePort)) { throw 'The ASR port must differ from the API, chat backend, and voice ports.' }
if ($env:AI_STATION_API_KEY -notmatch '^sk-[A-Za-z0-9_-]{16,}$') { throw 'Set AI_STATION_API_KEY to an sk- prefixed key with at least 16 URL-safe characters.' }
if (-not $Model -or -not (Test-Path -LiteralPath $Model -PathType Leaf)) { throw 'Supply an existing GGUF file with -Model.' }
$modelPath = (Resolve-Path -LiteralPath $Model).Path
if ([IO.Path]::GetExtension($modelPath) -ne '.gguf') { throw 'The model must be a GGUF file.' }
if ($Projector) {
    if (!(Test-Path -LiteralPath $Projector -PathType Leaf)) { throw 'The projector file does not exist.' }
    $projectorPath = (Resolve-Path -LiteralPath $Projector).Path
    if ([IO.Path]::GetExtension($projectorPath) -ne '.gguf') { throw 'The projector must be a GGUF file.' }
}
if ($AdditionalModelName -and $AdditionalModelName -eq $ModelName) { throw 'The additional model name must differ from the primary model name.' }
$lite = Join-Path $InstallRoot 'runtime/litellm/Scripts/litellm.exe'
if (!(Test-Path -LiteralPath $lite -PathType Leaf)) { throw "Runtime executable missing: $lite" }
. (Join-Path $PSScriptRoot 'native/ChatServingCapacity.ps1')
. (Join-Path $PSScriptRoot 'native/ChatRouter.ps1')
if ($asrEnabled) {
    foreach ($path in @($AsrModel,$AsrProjector)) {
        if (!$path -or [IO.Path]::GetExtension($path) -ne '.gguf' -or !(Test-Path -LiteralPath $path -PathType Leaf)) {
            throw 'Supply both the ASR GGUF and its GGUF projector.'
        }
    }
    $asrPath = (Resolve-Path -LiteralPath $AsrModel).ProviderPath
    $asrProjectorPath = (Resolve-Path -LiteralPath $AsrProjector).ProviderPath
    $asrLlama = Join-Path $InstallRoot 'runtime/llama-cpp/llama-server.exe'
    if (!(Test-Path -LiteralPath $asrLlama -PathType Leaf)) { throw 'The CPU llama.cpp package is required for ASR.' }
}

function Assert-FreePort([int]$Number) {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$Number)
    try { $listener.Start() } catch { throw "Loopback port $Number is unavailable." }
    finally { $listener.Stop() }
}
function Start-OwnedProcess([string]$Exe, [string]$Arguments, [hashtable]$Environment) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $Exe
    $info.Arguments = $Arguments
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($key in $Environment.Keys) { $info.EnvironmentVariables[$key] = $Environment[$key] }
    $info.EnvironmentVariables.Remove('DATABASE_URL')
    $process = [Diagnostics.Process]::Start($info)
    # Drain without persisting potentially sensitive runtime output.
    $null = $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
    $null = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    return $process
}
function Wait-Ready($Process, [string]$Url, [hashtable]$Headers) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($signal.WaitOne(0)) { return $false }
        if ($Process.HasExited) { throw "Runtime exited during startup (code $($Process.ExitCode))." }
        try { $null = Invoke-WebRequest -UseBasicParsing -Uri $Url -Headers $Headers -TimeoutSec 2; return $true }
        catch { Start-Sleep -Milliseconds 500 }
    }
    throw "Runtime readiness timed out at $Url."
}
function Stop-OwnedProcess($Process) {
    if ($null -eq $Process) { return }
    try { if (-not $Process.HasExited) { $Process.Kill(); [void]$Process.WaitForExit(5000) } }
    finally { $Process.Dispose() }
}

$models = @(Get-StationChatCapacitySpec $modelPath $ModelName $projectorPath $LlamaPort $ContextSize $Backend $GpuLayers $PrimaryRequests)
$names = @($ModelName,$AdditionalModelName,'piper','Qwen3-ASR-1.7B')
$occupied = @($Port,$LlamaPort,$AsrPort,$VoicePort)
foreach ($companion in $ConcurrentModels) {
    if ($companion.Name -notmatch '^[a-zA-Z0-9_.-]+$' -or $companion.Name -in $names -or
        $companion.Port -lt 1024 -or $companion.Port -gt 65535 -or $companion.Port -in $occupied) {
        throw 'Each companion model needs a unique name and an unused loopback port.'
    }
    if (!(Test-Path -LiteralPath $companion.Path -PathType Leaf) -or [IO.Path]::GetExtension($companion.Path) -ne '.gguf') {
        throw 'Each companion must be an existing GGUF model.'
    }
    $candidate = (Resolve-Path -LiteralPath $companion.Path).ProviderPath
    if ($candidate -in @($models | ForEach-Object Path)) { throw 'A GGUF can only be served once in this configuration.' }
    $models += Get-StationChatCapacitySpec $candidate $companion.Name '' $companion.Port $companion.ContextSize $companion.Backend $companion.GpuLayers $companion.ParallelRequests
    $names += $companion.Name
    $occupied += $companion.Port
}

$mutex = $null; $signal = $null; $owned = $false; $asrProcess = $null; $liteProcess = $null; $temp = $null
$asrDeferred = $false
$asrDeferredReason = $null
$chatProcesses = [Collections.Generic.List[Diagnostics.Process]]::new()
$chatStatePath = Join-Path $InstallRoot 'state/windows/chat-servers.json'
$startErrorPath = Join-Path $InstallRoot 'state/windows/chat-start-error.json'
$publishedChatState = $false
$routerProcess = $null
$routerKey = $null
$routerKeyPath = Join-Path $InstallRoot 'state/windows/router-key.dpapi'
try {
    $mutex = [Threading.Mutex]::new($false,$mutexName)
    try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { throw 'A supervisor is already running for this install root.' }
    if ([IO.File]::Exists($startErrorPath)) { [IO.File]::Delete($startErrorPath) }
    Assert-FreePort $Port
    if ($OnDemandModels) { Assert-FreePort $LlamaPort }
    else { foreach ($chatModel in $models) { Assert-FreePort $chatModel.Port } }
    if ($asrEnabled) { Assert-FreePort $AsrPort }
    $asrReserve = if ($asrEnabled) { [long]((Get-Item -LiteralPath $asrPath).Length + (Get-Item -LiteralPath $asrProjectorPath).Length + 1536MB) } else { 0L }
    try {
        $plans = if ($OnDemandModels) {
            $snapshot = Get-StationChatHostSnapshot -InstallRoot $InstallRoot
            foreach ($modelSpec in $models) {
                Get-StationChatBatchCapacity -InstallRoot $InstallRoot -Models @($modelSpec) -GpuDevice $GpuDevice -AdditionalRamBytes $asrReserve -Snapshot $snapshot
            }
        } else {
            Get-StationChatBatchCapacity -InstallRoot $InstallRoot -Models $models -GpuDevice $GpuDevice -AdditionalRamBytes $asrReserve
        }
    } catch {
        $capacityError = $_
        $canAdapt = $AdaptiveStarter -and $asrEnabled -and ([string]$capacityError.Exception.Message -match '(?i)memory|budget|ram|vram|capacity|fit')
        if (!$canAdapt) { throw }
        try {
            $plans = if ($OnDemandModels) {
                foreach ($modelSpec in $models) {
                    Get-StationChatBatchCapacity -InstallRoot $InstallRoot -Models @($modelSpec) -GpuDevice $GpuDevice -AdditionalRamBytes 0 -Snapshot $snapshot
                }
            } else {
                Get-StationChatBatchCapacity -InstallRoot $InstallRoot -Models $models -GpuDevice $GpuDevice -AdditionalRamBytes 0
            }
        } catch { throw $capacityError }
        $asrEnabled = $false
        $asrReserve = 0L
        $asrDeferred = $true
        $asrDeferredReason = 'ASR deferred: chat fits, but chat plus ASR exceeds the available memory budget.'
    }
    $plans = @($plans)
    $signal = [Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::ManualReset,$eventName)
    $signal.Reset() | Out-Null
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('ai-station-runtime-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($temp)
    $config = Join-Path $temp 'litellm.yaml'
    $modelNames = @($ModelName)
    if ($AdditionalModelName) { $modelNames += $AdditionalModelName }
    $settings = @{
        model_list = @($modelNames | ForEach-Object {
            @{ model_name = $_; litellm_params = @{ model = "openai/$_"; api_base = "http://127.0.0.1:$LlamaPort/v1"; api_key = 'local-backend' } }
        })
        general_settings = @{ master_key = 'os.environ/AI_STATION_API_KEY' }
    }
    foreach ($chatModel in @($models | Select-Object -Skip 1)) {
        $settings.model_list += @{
            model_name=$chatModel.Name
            litellm_params=@{model="openai/$($chatModel.Name)"; api_base="http://127.0.0.1:$($chatModel.Port)/v1"; api_key='local-backend'}
        }
    }
    if ($OnDemandModels) {
        foreach ($route in $settings.model_list) {
            $route.litellm_params.api_base = "http://127.0.0.1:$LlamaPort/v1"
            $route.litellm_params.api_key = 'os.environ/AI_STATION_ROUTER_KEY'
            if ($AdditionalModelName -and $route.model_name -eq $AdditionalModelName) { $route.litellm_params.model = "openai/$ModelName" }
        }
    }
    if ($asrEnabled) {
        $settings.model_list += @{
            model_name = 'Qwen3-ASR-1.7B'
            litellm_params = @{ model = 'openai/ai-station-asr'; api_base = "http://127.0.0.1:$AsrPort/v1"; api_key = 'local-backend' }
            model_info = @{ mode = 'audio_transcription' }
        }
        $asrArguments = "--model `"$asrPath`" --mmproj `"$asrProjectorPath`" --alias ai-station-asr --host 127.0.0.1 --port $AsrPort -ngl 0 --ctx-size 8192"
        $asrProcess = Start-OwnedProcess $asrLlama $asrArguments @{}
    }
    if ($VoicePort) {
        $settings.model_list += @{
            model_name = 'piper'
            litellm_params = @{ model = 'openai/piper'; api_base = "http://127.0.0.1:$VoicePort/v1"; api_key = 'local-backend' }
            model_info = @{ mode = 'audio_speech' }
        }
    }
    [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
    if ($OnDemandModels) {
        $preset = Join-Path $temp 'models.ini'
        Write-StationRouterPreset $preset $plans
        $vulkanAvailable = Test-Path -LiteralPath (Join-Path $InstallRoot 'runtime/llama-vulkan/llama-server.exe') -PathType Leaf
        $directory = if ($plans.capacity.backend -contains 'Vulkan' -or ($DiscoverChatModels -and $vulkanAvailable)) { 'llama-vulkan' } else { 'llama-cpp' }
        $exe = Join-Path $InstallRoot "runtime/$directory/llama-server.exe"
        $routerKey = 'router-' + [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
        $arguments = "--models-preset `"$preset`" --host 127.0.0.1 --port $LlamaPort --models-max 1 --no-models-autoload --offline --no-webui"
        $routerProcess = Start-OwnedProcess $exe $arguments @{ LLAMA_API_KEY=$routerKey; LLAMA_CACHE=(Join-Path $temp 'model-cache') }
        $chatProcesses.Add($routerProcess)
        if (!(Wait-Ready $routerProcess "http://127.0.0.1:$LlamaPort/models" @{Authorization="Bearer $routerKey"})) { return }
    }
    if (!$OnDemandModels) { foreach ($item in $plans) {
        $chatModel = $item.model
        $plan = $item.capacity
        if ($chatProcesses.Count -gt 0) {
            $backendForCheck = if ($plan.backend -eq 'CPU') { 'CPU' } else { $chatModel.Backend }
            $plannedDevice = if ($plan.gpuDevice) { $plan.gpuDevice } else { 'Auto' }
            $live = Get-StationChatCapacity -InstallRoot $InstallRoot -ModelPath $chatModel.Path -ContextSize $chatModel.ContextSize -ParallelRequests $plan.parallelRequests -Backend $backendForCheck -GpuDevice $plannedDevice -GpuLayers $plan.gpuLayers
            if (!$live.canStart) { throw "$($chatModel.Name): $($live.message)" }
            $plan = $live
        }
        $directory = if ($plan.backend -eq 'Vulkan') { 'llama-vulkan' } else { 'llama-cpp' }
        $exe = Join-Path $InstallRoot "runtime/$directory/llama-server.exe"
        if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Runtime executable missing: $exe" }
        $aliases = if ($chatModel.Port -eq $LlamaPort) { $modelNames -join ',' } else { $chatModel.Name }
        $llamaArguments = "--model `"$($chatModel.Path)`" --alias $aliases --host 127.0.0.1 --port $($chatModel.Port) --ctx-size $($plan.totalContextSize) --parallel $($plan.parallelRequests) --batch-size 512 --ubatch-size 256 --n-gpu-layers $($plan.gpuLayers)"
        if ($chatModel.Projector) { $llamaArguments += " --mmproj `"$($chatModel.Projector)`"" }
        if ($plan.backend -eq 'Vulkan') { $llamaArguments += " --device $($plan.gpuDevice)" }
        $child = Start-OwnedProcess $exe $llamaArguments @{}
        $chatProcesses.Add($child)
        if (!(Wait-Ready $child "http://127.0.0.1:$($chatModel.Port)/health" @{})) { return }
        Write-Output "Loaded $($chatModel.Name): $($plan.backend), $($plan.gpuLayers) GPU layers, $($plan.contextSize) context."
    } }
    if ($asrProcess -and !(Wait-Ready $asrProcess "http://127.0.0.1:$AsrPort/health" @{})) { return }
    $liteEnvironment = @{ PYTHONUTF8 = '1'; LITELLM_LOCAL_MODEL_COST_MAP = 'True'; LITELLM_TELEMETRY = 'False' }
    if ($OnDemandModels) {
        Assert-StationRouterPlacement $InstallRoot $plans[0]
        $null = Invoke-StationRouterRequest $LlamaPort $routerKey '/models/load' $ModelName 45
        Wait-StationRouterModel $LlamaPort $routerKey $ModelName 'loaded' $TimeoutSeconds $signal
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $routerKeyPath))
        ConvertTo-SecureString $routerKey -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $routerKeyPath -Encoding ASCII
        $liteEnvironment.AI_STATION_ROUTER_KEY = $routerKey
    }
    if ($OnDemandModels -and $DiscoverChatModels) {
        $python = Join-Path $InstallRoot 'runtime/litellm/Scripts/pythonw.exe'
        if (!(Test-Path -LiteralPath $python -PathType Leaf)) { $python = Join-Path $InstallRoot 'runtime/litellm/Scripts/python.exe' }
        $gateway = Join-Path $PSScriptRoot 'native/ChatCatalogGateway.py'
        $liteEnvironment.CONFIG_FILE_PATH = $config
        $liteProcess = Start-OwnedProcess $python "`"$gateway`" --install-root `"$InstallRoot`" --port $Port" $liteEnvironment
    } else {
        $liteProcess = Start-OwnedProcess $lite "--config `"$config`" --host 127.0.0.1 --port $Port" $liteEnvironment
    }
    if (!(Wait-Ready $liteProcess "http://127.0.0.1:$Port/v1/models" @{ Authorization = "Bearer $env:AI_STATION_API_KEY" })) { return }
    $rejected = $false
    try { $null = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/v1/models" -TimeoutSec 3 }
    catch {
        if ([int]$_.Exception.Response.StatusCode -in @(401,403)) { $rejected = $true }
        else { throw }
    }
    if (-not $rejected) { throw 'LiteLLM accepted an unauthenticated request.' }
    $chatRoutes = @(
        foreach ($spec in $models) {
            [pscustomobject]@{
                alias=$spec.Name; server=$spec.Name; kind='chat'; slots=$spec.ParallelRequests; contextSize=$spec.ContextSize
                port=if ($OnDemandModels) { $LlamaPort } else { $spec.Port }
            }
        }
        if ($AdditionalModelName) {
            [pscustomobject]@{alias=$AdditionalModelName; server=$ModelName; kind='vision'; slots=$PrimaryRequests;
                contextSize=$models[0].ContextSize; port=$LlamaPort}
        }
    )
    $chatState = [pscustomobject]@{
        primary=$ModelName
        primaryPath=$modelPath
        companions=@($models | Select-Object -Skip 1 | ForEach-Object Name)
        companionPaths=@($models | Select-Object -Skip 1 | ForEach-Object Path)
        startedAt=[DateTime]::UtcNow.ToString('o')
        gatewayPort=$Port
        chatRoutes=$chatRoutes
        routerPort=if ($OnDemandModels) { $LlamaPort } else { 0 }
        routerModels=if ($OnDemandModels) { $plans } else { @() }
        routerPreset=if ($OnDemandModels -and $DiscoverChatModels) { $preset } else { '' }
        asrReserve=$asrReserve
        asrDeferred=$asrDeferred
        asrDeferredReason=$asrDeferredReason
        serviceModels=@(
            if ($asrEnabled) { @{id='Qwen3-ASR-1.7B';object='model';owned_by='ai-station';type='audio_transcription'} }
            if ($VoicePort) { @{id='piper';object='model';owned_by='ai-station';type='audio_speech'} }
        )
    }
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $chatStatePath))
    $stateTemporary = "$chatStatePath.$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($stateTemporary,($chatState | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($chatStatePath)) { [IO.File]::Replace($stateTemporary,$chatStatePath,[NullString]::Value) }
        else { [IO.File]::Move($stateTemporary,$chatStatePath) }
        $publishedChatState = $true
    } finally { [IO.File]::Delete($stateTemporary) }
    try {
        & (Join-Path $PSScriptRoot 'Configure-AIStationNativeBerd.ps1') -InstallRoot $InstallRoot -IfSelected -DeferWithoutModel | Out-Null
    } catch { Write-Warning "Berd configuration needs attention: $($_.Exception.Message)" }
    Write-Output "AI Station ready at http://127.0.0.1:$Port/v1 (Ctrl+C or -Action Stop to stop)."
    while (-not $signal.WaitOne(500)) {
        if (($chatProcesses | Where-Object HasExited) -or $liteProcess.HasExited -or ($asrProcess -and $asrProcess.HasExited)) { throw 'A runtime process exited unexpectedly.' }
    }
} catch {
    if ($owned -and !$publishedChatState) {
        $failure = [pscustomobject]@{ message=$_.Exception.Message; time=[DateTime]::UtcNow.ToString('o') }
        try {
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $startErrorPath))
            [IO.File]::WriteAllText($startErrorPath,($failure | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
        } catch {}
    }
    throw
} finally {
    Stop-OwnedProcess $liteProcess
    if ($routerProcess -and !$routerProcess.HasExited) {
        try {
            $rows = (Invoke-StationRouterRequest $LlamaPort $routerKey '/models' -Timeout 3).data
            foreach ($row in $rows | Where-Object { $_.status.value -in @('loaded','loading','sleeping') }) {
                $null = Invoke-StationRouterRequest $LlamaPort $routerKey '/models/unload?wait=1' $row.id 15
            }
        } catch {}
    }
    Stop-OwnedProcess $asrProcess
    foreach ($child in $chatProcesses) { Stop-OwnedProcess $child }
    if ($publishedChatState) { [IO.File]::Delete($chatStatePath) }
    if ($owned -and $OnDemandModels) { [IO.File]::Delete($routerKeyPath) }
    if ($signal) { $signal.Dispose() }
    if ($owned) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
    if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
