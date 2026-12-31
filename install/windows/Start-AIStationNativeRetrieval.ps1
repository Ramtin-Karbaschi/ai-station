<#
.SYNOPSIS
    Run the native CPU embedding and reranker servers.
.DESCRIPTION
    This is deliberately independent of the production 4000/8090/8091 stack.
    Start owns both llama-server children; Stop and Status address only this
    install-root supervisor.
#>
[CmdletBinding()]
param(
    [ValidateSet('Start','Stop','Status')][string]$Action = 'Start',
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [ValidateRange(1,65535)][int]$EmbeddingPort = 18090,
    [ValidateRange(1,65535)][int]$RerankerPort = 18091,
    [ValidateRange(10,600)][int]$TimeoutSeconds = 180
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
$ports = Get-AIStationNativePorts -InstallRoot $InstallRoot
if (!$PSBoundParameters.ContainsKey('EmbeddingPort')) { $EmbeddingPort = $ports.embedding }
if (!$PSBoundParameters.ContainsKey('RerankerPort')) { $RerankerPort = $ports.reranker }
$root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\').ToLowerInvariant()
$sha = [Security.Cryptography.SHA256]::Create(); try { $id = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($root))).Replace('-','') } finally { $sha.Dispose() }
$eventName = "Local\AIStationRetrievalStop-$id"; $mutexName = "Local\AIStationRetrievalRuntime-$id"
if ($Action -ne 'Start') {
    try { $signal = [Threading.EventWaitHandle]::OpenExisting($eventName) } catch [Threading.WaitHandleCannotBeOpenedException] { Write-Output 'Stopped'; return }
    try { if ($Action -eq 'Stop') { [void]$signal.Set(); Write-Output 'Stop requested' } else { Write-Output 'Supervisor running' } } finally { $signal.Dispose() }
    return
}
if ($EmbeddingPort -eq $RerankerPort) { throw 'Embedding and reranker ports must differ.' }
$runtime = Join-Path $InstallRoot 'runtime/llama-cpp/llama-server.exe'
$models = Join-Path $InstallRoot 'models'
$embedding = Join-Path $models 'embedding/qwen3-embedding-8b-q4_k_m.gguf'
$reranker = Join-Path $models 'reranker/qwen3-reranker-4b-q6_k.gguf'
$expectedHashes = @{
    $embedding = '3fcd3febec8b3fd64435204db75bf0dd73b91e8d0661e0331acfe7e7c3120b85'
    $reranker = '33e92e5d354031bbf370894dd30a447c6368ec0f7b70e5810424f5925aec7384'
}
foreach ($p in @($runtime,$embedding,$reranker)) { if (!(Test-Path -LiteralPath $p -PathType Leaf)) { throw "Missing required file: $p" } }
foreach ($p in @($embedding,$reranker)) {
    $actual = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($expectedHashes[$p] -ne $actual) { throw "SHA-256 mismatch: $p" }
}
function Assert-FreePort([int]$n) { $l=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$n); try{$l.Start()}catch{throw "Loopback port $n is unavailable."}finally{$l.Stop()} }
function Start-Owned([string]$exe,[string]$arguments) {
    $i=[Diagnostics.ProcessStartInfo]::new(); $i.FileName=$exe; $i.Arguments=$arguments; $i.UseShellExecute=$false; $i.CreateNoWindow=$true; $i.RedirectStandardOutput=$true; $i.RedirectStandardError=$true
    $p=[Diagnostics.Process]::Start($i); $null=$p.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null); $null=$p.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null); return $p
}
function Wait-Ready($p,[string]$url) { $deadline=[DateTime]::UtcNow.AddSeconds($TimeoutSeconds); while([DateTime]::UtcNow -lt $deadline){ if($p.HasExited){throw "llama-server exited during startup (code $($p.ExitCode))."}; try{$r=Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 2; if($r.StatusCode -ge 200){return}}catch{}; Start-Sleep -Milliseconds 500 }; throw "Readiness timed out: $url" }
function Stop-Owned($p) { if($null -ne $p){try{if(!$p.HasExited){$p.Kill();[void]$p.WaitForExit(5000)}}finally{$p.Dispose()}} }
$mutex=$null;$signal=$null;$owned=$false;$ep=$null;$rp=$null
try {
    Assert-FreePort $EmbeddingPort; Assert-FreePort $RerankerPort
    $mutex=[Threading.Mutex]::new($false,$mutexName); try{$owned=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$owned=$true}; if(!$owned){throw 'A retrieval supervisor is already running for this install root.'}
    $signal=[Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::ManualReset,$eventName); $signal.Reset() | Out-Null
    $ep=Start-Owned $runtime "--model `"$embedding`" --alias ai-station-embedding --host 127.0.0.1 --port $EmbeddingPort --ctx-size 8192 --embedding --pooling last --no-webui --n-gpu-layers 0"
    $rp=Start-Owned $runtime "--model `"$reranker`" --alias ai-station-reranker --host 127.0.0.1 --port $RerankerPort --ctx-size 4096 --embedding --pooling rank --rerank --no-webui --n-gpu-layers 0"
    Wait-Ready $ep "http://127.0.0.1:$EmbeddingPort/health"; Wait-Ready $rp "http://127.0.0.1:$RerankerPort/health"
    Write-Output "Native retrieval ready: embedding=$EmbeddingPort reranker=$RerankerPort"
    while(!$signal.WaitOne(500)){if($ep.HasExited -or $rp.HasExited){throw 'A retrieval runtime exited unexpectedly.'}}
} finally { Stop-Owned $rp; Stop-Owned $ep; if($signal){$signal.Dispose()}; if($owned){$mutex.ReleaseMutex()}; if($mutex){$mutex.Dispose()} }
