<# Exercise disposable native LiteLLM and three real GGUF runners. #>
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][string]$FirstModel,
    [Parameter(Mandatory)][string]$SecondModel,
    [Parameter(Mandatory)][string]$ThirdModel,
    [switch]$LaunchWindows
)
$ErrorActionPreference = 'Stop'
$win = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../install/windows')).Path
$fixture = Join-Path ([IO.Path]::GetTempPath()) "ai-station-team-test-$([guid]::NewGuid().ToString('N'))"
$state = Join-Path $fixture 'state/windows'
$project = Join-Path $fixture 'Fixture project'
$runtime = Join-Path $fixture 'runtime'
$process = $null
$listeners = @()
$oldKey = $env:AI_STATION_API_KEY
function Literal([string]$Value) { "'" + $Value.Replace("'","''") + "'" }
try {
    foreach ($directory in @($state,$project)) { [void][IO.Directory]::CreateDirectory($directory) }
    [IO.File]::WriteAllText((Join-Path $project 'README.md'),"# Continue team fixture`r`nPlan a local library opening.")
    New-Item -Path $runtime -ItemType Junction -Target (Join-Path $InstallRoot 'runtime') | Out-Null
    foreach ($index in 1..4) {
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
        $listener.Start()
        $listeners += $listener
    }
    $gateway,$llama,$portB,$portC = @($listeners | ForEach-Object { $_.LocalEndpoint.Port })
    foreach ($listener in $listeners) { $listener.Stop() }
    $a=(Get-Item -LiteralPath $FirstModel).FullName
    $b=(Get-Item -LiteralPath $SecondModel).FullName
    $c=(Get-Item -LiteralPath $ThirdModel).FullName
    $script = Join-Path $win 'Start-AIStationNative.ps1'
    $peers = "@(@{Name='fixture-b';Path=$(Literal $b);ContextSize=1024;Port=$portB;Backend='CPU';GpuLayers=999},@{Name='fixture-c';Path=$(Literal $c);ContextSize=1024;Port=$portC;Backend='CPU';GpuLayers=999})"
    $command = "`$ProgressPreference = 'SilentlyContinue'; & $(Literal $script) -InstallRoot $(Literal $fixture) -Model $(Literal $a) -ModelName fixture-a -PrimaryRequests 2 -Backend CPU -ContextSize 1024 -Port $gateway -LlamaPort $llama -ConcurrentModels $peers -TimeoutSeconds 90"
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe"
    $info.Arguments = '-NoProfile -NonInteractive -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.EnvironmentVariables.Remove('PSModulePath')
    $key = 'sk-' + [guid]::NewGuid().ToString('N')
    $info.EnvironmentVariables['AI_STATION_API_KEY'] = $key
    $env:AI_STATION_API_KEY = $key
    ConvertTo-SecureString $key -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath (Join-Path $state 'api-key.dpapi') -Encoding ASCII
    $process = [Diagnostics.Process]::Start($info)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    $receipt = Join-Path $state 'chat-servers.json'
    $deadline = [DateTime]::UtcNow.AddSeconds(125)
    while (!(Test-Path -LiteralPath $receipt) -and !$process.HasExited -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 300
    }
    if (!(Test-Path -LiteralPath $receipt)) {
        if ($process.HasExited) { throw $stderr.GetAwaiter().GetResult() }
        throw 'The test gateway did not become ready.'
    }
    $team = Join-Path $win 'Start-AIStationContinueTeam.ps1'
    $inspect = & $team -InstallRoot $fixture -Action Inspect | ConvertFrom-Json
    if (!$inspect.ok -or $inspect.routes.Count -ne 3) {
        $published = Get-Content -LiteralPath $receipt -Raw
        throw ("The fixture gateway did not publish three live chat aliases. " + ($inspect | ConvertTo-Json -Depth 8 -Compress) + " Receipt: " + $published)
    }
    $reject = & $team -InstallRoot $fixture -Action Launch -PrepareOnly -WorkspaceRoot $project -LeadModel fixture-a -PlannerModel fixture-a -ImplementerModel fixture-a | ConvertFrom-Json
    if ($reject.ok -or $reject.error -notmatch 'request slot') { throw 'A three-role request exceeded the two-slot model and was not rejected.' }

    $launch = & $team -InstallRoot $fixture -Action Launch -PrepareOnly:(!$LaunchWindows) -WorkspaceRoot $project -LeadModel fixture-a -PlannerModel fixture-b -ImplementerModel fixture-a | ConvertFrom-Json
    if (!$launch.ok -or $launch.sessions.Count -ne 3) { throw "Team setup failed. $($launch.error)" }
    foreach ($session in $launch.sessions) {
        $yaml = Get-Content -LiteralPath (Join-Path $session.configRoot 'config.yaml') -Raw
        if ($yaml -notmatch ('(?m)^\s+model:\s+'+[regex]::Escape($session.alias)+'\s*$') -or
            $yaml -notmatch 'baseSystemMessage:' -or !$yaml.Contains($session.role) -or $yaml.Contains($key)) {
            throw "Unexpected Continue config for $($session.role)."
        }
        $workspace = Get-Content -LiteralPath $session.workspace -Raw | ConvertFrom-Json
        if ($workspace.folders[0].path -ne $project -or $workspace.folders[1].path -ne $launch.handoff) { throw 'Workspace handoff mismatch.' }
    }
    if ($LaunchWindows) {
        $end = [DateTime]::UtcNow.AddSeconds(38)
        do {
            $titles = @(Get-Process Code -ErrorAction SilentlyContinue | Where-Object MainWindowTitle | ForEach-Object MainWindowTitle)
            $present = @($launch.sessions | Where-Object { $role=$_.role; $titles | Where-Object { $_ -like "AI Station | $role | Fixture project*" } })
            if ($present.Count -lt 3) { Start-Sleep -Milliseconds 350 }
        } until ($present.Count -eq 3 -or [DateTime]::UtcNow -ge $end)
        if ($present.Count -ne 3) { throw 'Three dedicated VS Code windows were not found.' }
        'Three actual VS Code windows opened with independent Continue configuration and a shared handoff.'
    }

    foreach ($third in @('fixture-a','fixture-c')) {
        $probe = & python (Join-Path $PSScriptRoot 'windows_continue_parallel.py') --gateway "http://127.0.0.1:$gateway/v1" --alias fixture-a --alias fixture-b --alias $third --state $receipt --timeout 80 --max-tokens 192 | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or !$probe.ok -or !$probe.slot_overlap) { throw ($probe | ConvertTo-Json -Depth 10) }
        $probe | Select-Object aliases,overlap,slot_overlap,busy_peak | ConvertTo-Json -Depth 8 -Compress
    }
} finally {
    $env:AI_STATION_API_KEY = $oldKey
    foreach ($listener in $listeners) { $listener.Stop() }
    if ($LaunchWindows -and $launch.sessions) {
        foreach ($session in $launch.sessions) {
            $instances = Get-CimInstance Win32_Process -Filter "Name='Code.exe'" |
                Where-Object { $_.CommandLine -and $_.CommandLine.Contains($session.userData) -and $_.CommandLine -notmatch ' --type=' }
            foreach ($instance in $instances) {
                $window = Get-Process -Id $instance.ProcessId -ErrorAction SilentlyContinue
                if ($window -and $window.MainWindowHandle -ne [IntPtr]::Zero) { [void]$window.CloseMainWindow() }
            }
        }
    }
    if ($process) {
        if (!$process.HasExited) { & (Join-Path $win 'Start-AIStationNative.ps1') -InstallRoot $fixture -Action Stop | Out-Null }
        if (!$process.WaitForExit(25000)) { throw "The isolated test server is still running: $($process.Id)." }
        $process.Dispose()
    }
    if (Test-Path -LiteralPath $runtime) { [IO.Directory]::Delete($runtime) }
    [IO.File]::Delete((Join-Path $state 'api-key.dpapi'))
    if ($launch.sessions) { foreach ($session in $launch.sessions) { [IO.File]::Delete((Join-Path $session.configRoot '.env')) } }
}
