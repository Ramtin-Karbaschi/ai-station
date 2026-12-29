<# Run the pinned Windows llama.cpp router and LiteLLM using two local GGUF fixtures. #>
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][string]$FirstModel,
    [Parameter(Mandatory)][string]$SecondModel,
    [ValidateSet('CPU','Vulkan')][string]$Backend = 'CPU',
    [ValidateRange(1024,16384)][int]$ContextSize = 1024,
    [switch]$ReadOnlyWeights,
    [switch]$DiscoverInstalled
)
$ErrorActionPreference = 'Stop'
if ($DiscoverInstalled -and $ReadOnlyWeights) { throw 'Discovery needs copies inside the temporary managed model folder.' }
$windows = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../install/windows')).Path
. (Join-Path $windows 'native/ChatRouter.ps1')
. (Join-Path $windows 'native/ChatServingCapacity.ps1')
$fixture = Join-Path ([IO.Path]::GetTempPath()) "ai-station-router-test-$([guid]::NewGuid().ToString('N'))"
$state = Join-Path $fixture 'state/windows'
$junction = Join-Path $fixture 'runtime'
$process = $null
$models = $null
$extra = $null
$listeners = [Collections.Generic.List[Net.Sockets.TcpListener]]::new()
function Quote-Fixture([string]$Value) { "'" + $Value.Replace("'","''") + "'" }
try {
    [void][IO.Directory]::CreateDirectory($state)
    New-Item -Path $junction -ItemType Junction -Target (Join-Path $InstallRoot 'runtime') | Out-Null
    if ($ReadOnlyWeights) {
        $first = (Get-Item -LiteralPath $FirstModel).FullName
        $second = (Get-Item -LiteralPath $SecondModel).FullName
    } else {
        $models = Join-Path $fixture 'models'
        [void][IO.Directory]::CreateDirectory($models)
        $first = Join-Path $models 'first.gguf'
        $second = Join-Path $models 'second.gguf'
        Copy-Item -LiteralPath $FirstModel -Destination $first
        Copy-Item -LiteralPath $SecondModel -Destination $second
    }
    $ports = @(foreach ($index in 1..3) {
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
        $listeners.Add($listener)
        $listener.Start()
        $listener.LocalEndpoint.Port
    })
    foreach ($listener in $listeners) { $listener.Stop() }
    $apiPort,$routerPort,$unusedPort = $ports
    $companion = "@{Name='fixture-two';Path=$(Quote-Fixture $second);ContextSize=$ContextSize;Port=$unusedPort;Backend='$Backend';GpuLayers=999}"
    $command = "`$ProgressPreference = 'SilentlyContinue'; & $(Quote-Fixture (Join-Path $windows 'Start-AIStationNative.ps1')) -InstallRoot $(Quote-Fixture $fixture) -Model $(Quote-Fixture $first) -ModelName fixture-one -Backend $Backend -ContextSize $ContextSize -Port $apiPort -LlamaPort $routerPort -ConcurrentModels $companion -OnDemandModels -TimeoutSeconds 120"
    if ($DiscoverInstalled) { $command += ' -DiscoverChatModels' }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe"
    $info.Arguments = "-NoProfile -NonInteractive -EncodedCommand $encoded"
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.EnvironmentVariables.Remove('PSModulePath')
    $key = 'sk-' + [guid]::NewGuid().ToString('N')
    $info.EnvironmentVariables['AI_STATION_API_KEY'] = $key
    $process = [Diagnostics.Process]::Start($info)
    $out = $process.StandardOutput.ReadToEndAsync()
    $err = $process.StandardError.ReadToEndAsync()
    $gateway = "http://127.0.0.1:$apiPort/v1"
    $headers = @{Authorization="Bearer $key"}
    $receipt = Join-Path $state 'chat-servers.json'
    $end = [DateTime]::UtcNow.AddSeconds(140)
    while (![IO.File]::Exists($receipt) -and !$process.HasExited -and [DateTime]::UtcNow -lt $end) { Start-Sleep -Milliseconds 300 }
    if (![IO.File]::Exists($receipt)) {
        if ($process.HasExited) { throw ($err.GetAwaiter().GetResult()) }
        throw 'The router supervisor did not become ready.'
    }
    $routes = (Invoke-RestMethod "$gateway/models" -Headers $headers -TimeoutSec 10).data.id
    if ('fixture-one' -notin $routes -or 'fixture-two' -notin $routes) { throw 'Missing LiteLLM model routes.' }
    $routerKey = Get-StationRouterCredential $fixture
    function Confirm-Resident([string]$Name) {
        $loaded = @((Invoke-StationRouterRequest $routerPort $routerKey '/models').data | Where-Object { $_.status.value -eq 'loaded' })
        if ($loaded.Count -ne 1 -or $loaded[0].id -ne $Name) { throw "Expected only $Name in memory." }
        $body = @{model=$Name;messages=@(@{role='user';content='Say hello.'});max_tokens=6;stream=$true} | ConvertTo-Json -Depth 6
        $response = Invoke-WebRequest "$gateway/chat/completions" -UseBasicParsing -Headers $headers -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 45
        if ($response.Content -notmatch '\[DONE\]') { throw 'The routed streaming response was incomplete.' }
        Start-Sleep -Milliseconds 350
    }
    Confirm-Resident 'fixture-one'
    if ($DiscoverInstalled) {
        $extra = Join-Path $models 'newly-installed.gguf'
        Copy-Item -LiteralPath $FirstModel -Destination $extra
        $deadline = (Get-Date).AddSeconds(30)
        do {
            $aliases = (Invoke-RestMethod "$gateway/models" -Headers $headers -TimeoutSec 15).data.id
            if ('newly-installed' -in $aliases) { break }
            Start-Sleep -Seconds 2
        } while ((Get-Date) -lt $deadline)
        if ('newly-installed' -notin $aliases) { throw 'The new model was not discovered without restarting.' }
        $body = @{model='newly-installed';messages=@(@{role='user';content='Say hello.'});max_tokens=12;stream=$true} | ConvertTo-Json -Depth 6
        $response = Invoke-WebRequest "$gateway/chat/completions" -UseBasicParsing -Headers $headers -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 60
        if ($response.Content -notmatch '\[DONE\]') { throw 'The newly discovered model did not complete its first request.' }
        Confirm-Resident 'newly-installed'
        $null = Invoke-StationRouterSwitch $fixture $first
        [IO.File]::Delete($extra)
        $deadline = (Get-Date).AddSeconds(30)
        do {
            $aliases = (Invoke-RestMethod "$gateway/models" -Headers $headers -TimeoutSec 15).data.id
            if ('newly-installed' -notin $aliases) { break }
            Start-Sleep -Seconds 2
        } while ((Get-Date) -lt $deadline)
        if ('newly-installed' -in $aliases) { throw 'The removed model remained in the live catalog.' }
        'Installed and removed model detected without restarting; first request loaded the installed model.'
    }
    $null = Invoke-StationRouterSwitch $fixture $second
    Confirm-Resident 'fixture-two'
    $null = Invoke-StationRouterSwitch $fixture $first
    Confirm-Resident 'fixture-one'
    "Two $Backend models switched through the same authenticated gateway."
    if (!$ReadOnlyWeights) {
        [IO.File]::WriteAllText($second,'invalid GGUF')
        try {
            $null = Invoke-StationRouterSwitch $fixture $second
            throw 'The router accepted a corrupt target.'
        } catch {
            if ($_.Exception.Message -notmatch 'Restored fixture-one') { throw }
        }
        Confirm-Resident 'fixture-one'
        'Corrupt target restored the previous model.'
    }
} finally {
    foreach ($listener in $listeners) { $listener.Stop() }
    if ($process) {
        if (!$process.HasExited) { & (Join-Path $windows 'Start-AIStationNative.ps1') -InstallRoot $fixture -Action Stop | Out-Null }
        if (!$process.WaitForExit(25000)) { throw "Isolated supervisor did not close: $($process.Id)" }
        $process.Dispose()
    }
    if (Test-Path -LiteralPath $junction) { [IO.Directory]::Delete($junction) }
    if (!$ReadOnlyWeights -and $models -and (Test-Path -LiteralPath $models)) {
        foreach ($file in @($first,$second,$extra)) { if ($file) { [IO.File]::Delete($file) } }
        [IO.Directory]::Delete($models)
    }
}
