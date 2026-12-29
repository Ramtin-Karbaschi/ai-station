[CmdletBinding()]
param(
    [ValidateSet('Start','Status')][string]$Action = 'Start',
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [ValidateRange(1,65535)][int]$Port = 18095
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
if (!$PSBoundParameters.ContainsKey('Port')) { $Port = (Get-AIStationNativePorts -InstallRoot $InstallRoot).voice }
if ($Action -eq 'Status') {
    Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 3
    return
}

$script = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'scripts/windows_native_voice.py'
$python = Join-Path $InstallRoot 'runtime/piper/Scripts/pythonw.exe'
if (!(Test-Path -LiteralPath $python -PathType Leaf)) { $python = (Get-Item -LiteralPath (Join-Path $InstallRoot 'runtime/piper/Scripts/python.exe')).FullName }
$ffmpeg = (Get-Item -LiteralPath (Join-Path $InstallRoot 'runtime/ffmpeg/bin/ffmpeg.exe')).FullName
$models = Join-Path $InstallRoot 'models/voice/piper'
foreach ($model in @('fa.onnx', 'fa.onnx.json', 'en.onnx', 'en.onnx.json')) {
    if (!(Test-Path -LiteralPath (Join-Path $models $model) -PathType Leaf)) { throw "Missing Piper asset $model." }
}

$env:PATH = (Split-Path -Parent $ffmpeg) + [IO.Path]::PathSeparator + $env:PATH
$env:PYTHONUTF8 = '1'
$env:AI_STATION_PIPER_FA_MODEL = Join-Path $models 'fa.onnx'
$env:AI_STATION_PIPER_EN_MODEL = Join-Path $models 'en.onnx'
$env:AI_STATION_TTS_HOST = '127.0.0.1'
$env:AI_STATION_TTS_PORT = [string]$Port
$info = [Diagnostics.ProcessStartInfo]::new()
$info.FileName = $python
$info.Arguments = '-B "' + $script + '"'
$info.WorkingDirectory = Split-Path -Parent $script
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$process = [Diagnostics.Process]::Start($info)
try {
    # Keep the service console-free even when this helper is run manually.
    $stdout = $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
    $stderr = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    $process.WaitForExit()
    [void][Threading.Tasks.Task]::WaitAll(@($stdout,$stderr),5000)
    if ($process.ExitCode -ne 0) { throw "Windows Station Voice exited with code $($process.ExitCode)." }
} finally {
    $process.Dispose()
}
