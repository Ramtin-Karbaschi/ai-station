[CmdletBinding()]
param(
    [ValidateSet('Start','Stop','Restart','Status')][string]$Action = 'Start',
    [string]$InstallRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [ValidateRange(1024,65535)][int]$Port,
    [switch]$SkipHealth
)
$ErrorActionPreference = 'Stop'
$InstallRoot = [IO.Path]::GetFullPath($InstallRoot)
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
$ports = Get-AIStationNativePorts -InstallRoot $InstallRoot
if (!$PSBoundParameters.ContainsKey('Port')) { $Port = $ports.pilot }
$runtime = Join-Path $InstallRoot 'runtime/open-webui'
$python = Join-Path $runtime 'Scripts/python.exe'
$pythonw = Join-Path $runtime 'Scripts/pythonw.exe'
$cli = Join-Path $runtime 'Scripts/open-webui.exe'
$state = Join-Path $InstallRoot 'state/windows/open-webui'
$pidPath = Join-Path $state 'open-webui.pid.json'
$stdoutLog = Join-Path $state 'open-webui.stdout.log'
$stderrLog = Join-Path $state 'open-webui.stderr.log'
$data = Join-Path $state 'data'
$tmp = Join-Path $state 'tmp'

function Read-OpenWebUIPid {
    if (!(Test-Path -LiteralPath $pidPath -PathType Leaf)) { return $null }
    try { return (Get-Content -LiteralPath $pidPath -Raw | ConvertFrom-Json) } catch { return $null }
}
function Get-OpenWebUIProcess($record) {
    if ($null -eq $record -or !$record.pid -or !$record.created) { return $null }
    try {
        $found = Get-Process -Id ([int]$record.pid) -ErrorAction Stop
        if ($found.Path -in @($cli,$python,$pythonw) -and $found.StartTime.ToFileTimeUtc() -eq [long]$record.created) { return $found }
    } catch {}
    return $null
}
if ($Action -eq 'Status') {
    $record = Read-OpenWebUIPid
    $process = Get-OpenWebUIProcess $record
    $healthy = $false
    if ($process -and !$SkipHealth) {
        try { $response = Invoke-WebRequest -Uri ("http://127.0.0.1:{0}/health" -f $record.port) -UseBasicParsing -TimeoutSec 3; $healthy = $response.StatusCode -eq 200 } catch {}
    }
    [pscustomobject]@{ running = [bool]$process; healthy = $healthy; pid = if ($process) { $process.Id } else { $null }; port = if ($record) { $record.port } else { $Port } } | ConvertTo-Json
    return
}
function Stop-OpenWebUI {
    $record = Read-OpenWebUIPid
    $process = Get-OpenWebUIProcess $record
    if (!$process) { return }
    if ($record.stopId -cmatch '^[0-9a-f]{32}$') {
        $signal = Join-Path $state ("stop-" + $record.stopId)
        try {
            [IO.File]::WriteAllText($signal, '')
            if ($process.WaitForExit(12000)) { return }
        } finally { [IO.File]::Delete($signal) }
    }
    # Older installs and unresponsive servers need the venv redirector's child stopped too.
    if (!(Get-OpenWebUIProcess $record)) { return }
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path ([Environment]::SystemDirectory) 'taskkill.exe'
    $info.Arguments = "/PID $($process.Id) /T /F"
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $stopper = [Diagnostics.Process]::Start($info)
    try {
        if (!$stopper.WaitForExit(8000) -or ($stopper.ExitCode -ne 0 -and (Get-OpenWebUIProcess $record))) {
            throw 'Open WebUI did not stop.'
        }
    } finally { $stopper.Dispose() }
    if (!$process.WaitForExit(3000)) { throw 'Open WebUI did not exit.' }
}
if ($Action -in @('Stop','Restart')) { Stop-OpenWebUI }
if ($Action -eq 'Stop') { return }
if (!(Test-Path -LiteralPath $python -PathType Leaf) -or !(Test-Path -LiteralPath $cli -PathType Leaf)) { throw 'The Open WebUI environment is incomplete. Run the workstation installer again.' }
$existing = Get-OpenWebUIProcess (Read-OpenWebUIPid)
if ($existing) { Write-Output "Open WebUI is already running (PID $($existing.Id))."; return }
$null = New-Item -ItemType Directory -Force -Path $state,$data,$tmp
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$Port)
try { $listener.Start() } catch { throw "Open WebUI port $Port is in use." } finally { $listener.Stop() }
$signingPath = Join-Path $state 'session-key.dpapi'
if (!(Test-Path -LiteralPath $signingPath -PathType Leaf)) {
    $bytes = New-Object byte[] 48
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($bytes) } finally { $random.Dispose() }
    ConvertTo-SecureString -String ([Convert]::ToBase64String($bytes)) -AsPlainText -Force |
        ConvertFrom-SecureString | Set-Content -LiteralPath $signingPath -Encoding ASCII
}
function Read-LocalKey([string]$Path) {
    $secure = (Get-Content -LiteralPath $Path -Raw).Trim() | ConvertTo-SecureString
    ([pscredential]::new('ai-station', $secure)).GetNetworkCredential().Password
}
$env:DATA_DIR = $data
$env:TMP = $tmp
$env:TEMP = $tmp
$env:WEBUI_URL = ("http://127.0.0.1:{0}" -f $Port)
$env:WEBUI_NAME = 'AI Station'
$env:WEBUI_AUTH = 'true'
$env:WEBUI_SECRET_KEY = Read-LocalKey $signingPath
$env:ENABLE_OPENAI_API = 'true'
$env:ENABLE_OLLAMA_API = 'false'
$env:OPENAI_API_BASE_URLS = "http://127.0.0.1:$($ports.api)/v1"
$env:OPENAI_API_KEYS = Read-LocalKey (Join-Path $InstallRoot 'state/windows/api-key.dpapi')
$env:ENABLE_VERSION_UPDATE_CHECK = 'false'
$env:ENABLE_BASE_MODELS_CACHE = 'false'
$env:RAG_EMBEDDING_ENGINE = 'openai'
$env:RAG_OPENAI_API_BASE_URL = $env:OPENAI_API_BASE_URLS
$env:RAG_OPENAI_API_KEY = $env:OPENAI_API_KEYS
$env:OFFLINE_MODE = 'true'
$env:HF_HUB_OFFLINE = '1'
$server = Join-Path $PSScriptRoot 'native/ServeOpenWebUI.py'
$interpreter = if (Test-Path -LiteralPath $pythonw -PathType Leaf) { $pythonw } else { $python }
$stopId = [guid]::NewGuid().ToString('N')
$signal = Join-Path $state ("stop-" + $stopId)
$process = Start-Process -FilePath $interpreter -ArgumentList @(('"' + $server + '"'),'--port',[string]$Port,'--stop-file',('"' + $signal + '"')) -WorkingDirectory $InstallRoot -WindowStyle Hidden -RedirectStandardOutput $stdoutLog -RedirectStandardError $stderrLog -PassThru
[ordered]@{ pid = $process.Id; port = $Port; created = $process.StartTime.ToFileTimeUtc(); stopId = $stopId } | ConvertTo-Json | Set-Content -LiteralPath $pidPath -Encoding UTF8
Write-Output ("Open WebUI starting at http://127.0.0.1:{0}" -f $Port)
