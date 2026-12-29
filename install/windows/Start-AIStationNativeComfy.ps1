<#
.SYNOPSIS
    Run or stop the Windows-native AI Station ComfyUI runtime in the foreground.
.DESCRIPTION
    ComfyUI 0.49.0 (and compatible builds) is started with its documented
    directory and extra-model-path arguments. ModelRoot must already exist;
    it is only referenced by the generated extra-model-paths configuration.
    Input, output, user state, and the generated configuration live below the
    installation root. The child is bound to loopback only.
#>
[CmdletBinding()]
param(
    [ValidateSet('Start','Stop','Status')][string]$Action = 'Start',
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [string]$ModelRoot,
    [ValidateRange(1,65535)][int]$Port = 8188,
    [ValidateSet('Auto','CPU','NVIDIA')][string]$ComputeBackend = 'Auto',
    [ValidateRange(10,600)][int]$TimeoutSeconds = 120
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
$InstallRoot = [IO.Path]::GetFullPath($InstallRoot)
if (!$PSBoundParameters.ContainsKey('Port')) { $Port = (Get-AIStationNativePorts -InstallRoot $InstallRoot).comfyui }
$root = $InstallRoot.TrimEnd('\').ToLowerInvariant()
$sha = [Security.Cryptography.SHA256]::Create()
try { $id = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($root))).Replace('-','') }
finally { $sha.Dispose() }
$eventName = "Local\AIStationComfyStop-$id"
$mutexName = "Local\AIStationComfyRuntime-$id"

if ($Action -ne 'Start') {
    try { $signal = [Threading.EventWaitHandle]::OpenExisting($eventName) }
    catch [Threading.WaitHandleCannotBeOpenedException] { Write-Output 'Stopped'; return }
    try {
        if ($Action -eq 'Stop') { [void]$signal.Set(); Write-Output 'Stop requested' }
        else { Write-Output 'Supervisor running' }
    } finally { $signal.Dispose() }
    return
}

if (-not $ModelRoot -or -not (Test-Path -LiteralPath $ModelRoot -PathType Container)) {
    throw 'Supply an existing directory with -ModelRoot. Model files are never copied or modified.'
}
$modelPath = (Resolve-Path -LiteralPath $ModelRoot).ProviderPath
$python = Join-Path $InstallRoot 'runtime/comfyui/python_embeded/python.exe'
$main = Join-Path $InstallRoot 'runtime/comfyui/ComfyUI/main.py'
foreach ($path in @($python,$main)) { if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "ComfyUI runtime file missing: $path" } }

function Assert-FreePort([int]$Number) {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$Number)
    try { $listener.Start() } catch { throw "Loopback port $Number is unavailable." }
    finally { $listener.Stop() }
}
function Quote-Argument([string]$Value) {
    # Valid Windows paths cannot contain a double quote. ProcessStartInfo uses
    # CreateProcess directly (UseShellExecute=false), so no shell is involved.
    return '"' + $Value + '"'
}
function Start-OwnedProcess([string]$Exe, [string]$Arguments, [string]$LogDirectory) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $Exe
    $info.Arguments = $Arguments
    $info.WorkingDirectory = [IO.Path]::GetDirectoryName($Exe)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.EnvironmentVariables['PYTHONUTF8'] = '1'
    $info.EnvironmentVariables['HF_HUB_OFFLINE'] = '1'
    $info.EnvironmentVariables['TRANSFORMERS_OFFLINE'] = '1'
    $info.EnvironmentVariables['HF_HUB_DISABLE_TELEMETRY'] = '1'
    $info.EnvironmentVariables['AI_STATION_INSTALL_ROOT'] = $InstallRoot
    $info.EnvironmentVariables['AI_STATION_COMFY_MODEL_ROOT'] = $modelPath
    $stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ')
    $stdout = [IO.File]::Open((Join-Path $LogDirectory "comfyui-$stamp.stdout.log"),[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::Read)
    $stderr = $null
    $process = $null
    try {
        $stderr = [IO.File]::Open((Join-Path $LogDirectory "comfyui-$stamp.stderr.log"),[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::Read)
        $process = [Diagnostics.Process]::Start($info)
        # Keep one diagnostic pair per run, separate from runtime and model bytes.
        $script:ComfyLogTasks = @($process.StandardOutput.BaseStream.CopyToAsync($stdout),$process.StandardError.BaseStream.CopyToAsync($stderr))
        $script:ComfyLogStreams = @($stdout,$stderr)
        return $process
    } catch {
        if ($process) { Stop-OwnedProcess $process }
        $stdout.Dispose()
        if ($stderr) { $stderr.Dispose() }
        throw
    }
}
function Wait-Ready($Process, [string]$Url) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($Process.HasExited) { throw "ComfyUI exited during startup (code $($Process.ExitCode))." }
        try { $null = Invoke-WebRequest -UseBasicParsing -Uri $Url -TimeoutSec 2; return }
        catch { Start-Sleep -Milliseconds 500 }
    }
    throw "ComfyUI readiness timed out at $Url."
}
function Stop-OwnedProcess($Process) {
    if ($null -eq $Process) { return }
    try { if (-not $Process.HasExited) { $Process.Kill(); [void]$Process.WaitForExit(5000) } }
    finally {
        foreach ($task in @($script:ComfyLogTasks)) { if ($task) { try { $task.Wait(5000) } catch {} } }
        foreach ($stream in @($script:ComfyLogStreams)) { if ($stream) { $stream.Dispose() } }
        $script:ComfyLogTasks = @()
        $script:ComfyLogStreams = @()
        $Process.Dispose()
    }
}

$script:ComfyLogStreams = @()
$script:ComfyLogTasks = @()
$mutex = $null; $signal = $null; $owned = $false; $process = $null
try {
    $mutex = [Threading.Mutex]::new($false,$mutexName)
    try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { throw 'A ComfyUI supervisor is already running for this install root.' }
    Assert-FreePort $Port
    $signal = [Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::ManualReset,$eventName)
    $signal.Reset() | Out-Null

    $state = Join-Path $InstallRoot 'state/comfyui'
    [void][IO.Directory]::CreateDirectory($state)
    $input = Join-Path $state 'input'; $output = Join-Path $state 'output'; $user = Join-Path $state 'user'
    foreach ($dir in @($input,$output,$user)) { [void][IO.Directory]::CreateDirectory($dir) }
    $extra = Join-Path $state 'extra-model-paths.yaml'
    $escapedModel = $modelPath.Replace('\','\\').Replace('"','\"')
    $yaml = "ai_station_models:`r`n  base_path: `"$escapedModel`"`r`n  is_default: true`r`n  checkpoints: checkpoints`r`n  diffusion_models: diffusion_models`r`n  loras: loras`r`n  vae: vae`r`n  text_encoders: text_encoders`r`n  controlnet: controlnet`r`n"
    $extensions = Join-Path $PSScriptRoot 'native/comfy_extensions'
    if (Test-Path -LiteralPath (Join-Path $extensions 'comfy_station_assets/__init__.py') -PathType Leaf) {
        $escapedExtensions = $extensions.Replace('\','\\').Replace('"','\"')
        $yaml += "ai_station_extensions:`r`n  custom_nodes: `"$escapedExtensions`"`r`n"
    }
    [IO.File]::WriteAllText($extra,$yaml,[Text.UTF8Encoding]::new($false))
    $launchArguments = @(
        (Quote-Argument $main), '--listen', '127.0.0.1', '--port', [string]$Port,
        '--input-directory', (Quote-Argument $input), '--output-directory', (Quote-Argument $output),
        '--user-directory', (Quote-Argument $user), '--extra-model-paths-config', (Quote-Argument $extra),
        '--disable-auto-launch', '--offline', '--cache-none'
    )
    if ($ComputeBackend -eq 'Auto') {
        $gpu = Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'NVIDIA' -and $_.Status -eq 'OK' } | Select-Object -First 1
        $ComputeBackend = if ($gpu) { 'NVIDIA' } else { 'CPU' }
    }
    if ($ComputeBackend -eq 'CPU') { $launchArguments += '--cpu' }
    $process = Start-OwnedProcess $python ($launchArguments -join ' ') $state
    Wait-Ready $process "http://127.0.0.1:$Port/system_stats"
    Write-Output "ComfyUI ready at http://127.0.0.1:$Port (Ctrl+C or -Action Stop to stop)."
    while (-not $signal.WaitOne(500)) { if ($process.HasExited) { throw 'ComfyUI exited unexpectedly.' } }
} finally {
    Stop-OwnedProcess $process
    if ($signal) { $signal.Dispose() }
    if ($owned) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
