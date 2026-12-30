<# Run against an isolated installed core and an existing GGUF file. #>
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][string]$Model,
    [int]$Port = 19400,
    [int]$LlamaPort = 19883,
    [ValidateRange(0,1048576)][int]$ContextSize = 0,
    [string]$Projector,
    [string]$AdditionalModelName,
    [ValidateRange(10,600)][int]$TimeoutSeconds = 60
)
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '../install/windows/Start-AIStationNative.ps1'
$key = 'sk-' + [guid]::NewGuid().ToString('N')
$info = New-Object Diagnostics.ProcessStartInfo
$info.FileName = (Get-Command pwsh).Source
$optional = ''
if ($Projector) { $optional += " -Projector `"$Projector`"" }
if ($AdditionalModelName) { $optional += " -AdditionalModelName `"$AdditionalModelName`"" }
$info.Arguments = "-NoProfile -File `"$script`" -InstallRoot `"$InstallRoot`" -Model `"$Model`" -Port $Port -LlamaPort $LlamaPort -ContextSize $ContextSize -TimeoutSeconds $TimeoutSeconds$optional"
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$info.EnvironmentVariables['AI_STATION_API_KEY'] = $key
$process = [Diagnostics.Process]::Start($info)
$null = $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
$null = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
try {
    $headers = @{ Authorization = "Bearer $key" }
    $base = "http://127.0.0.1:$Port/v1"
    $ready = $false
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds + 20)
    while ([DateTime]::UtcNow -lt $deadline -and -not $process.HasExited) {
        try {
            $models = Invoke-RestMethod "$base/models" -Headers $headers -TimeoutSec 2
            $requiredModels = @('local-model')
            if ($AdditionalModelName) { $requiredModels += $AdditionalModelName }
            if (@($requiredModels | Where-Object { $models.data.id -contains $_ }).Count -eq $requiredModels.Count) { $ready = $true; break }
        } catch { Start-Sleep -Milliseconds 500 }
    }
    if (-not $ready) { throw 'Runtime failed to become ready.' }
    $unauthorized = $false
    try { $null = Invoke-WebRequest "$base/models" -UseBasicParsing -TimeoutSec 3 }
    catch {
        $status = [int]$_.Exception.Response.StatusCode
        if ($status -in @(401,403)) { $unauthorized = $true } else { throw }
    }
    if (-not $unauthorized) { throw 'Unauthenticated access was accepted.' }
    $request = @{ model = 'local-model'; messages = @(@{ role = 'user'; content = 'Hello' }); max_tokens = 4 }
    $body = $request | ConvertTo-Json -Depth 5
    $chat = Invoke-RestMethod "$base/chat/completions" -Method Post -Headers $headers -ContentType 'application/json' -Body $body -TimeoutSec $TimeoutSeconds
    if (-not $chat.choices) { throw 'Chat response missing choices.' }
    $request.stream = $true
    $body = $request | ConvertTo-Json -Depth 5
    $stream = Invoke-WebRequest "$base/chat/completions" -UseBasicParsing -Method Post -Headers $headers -ContentType 'application/json' -Body $body -TimeoutSec $TimeoutSeconds
    if ($stream.Content -notmatch '\[DONE\]') { throw 'Streaming response did not complete.' }
    Write-Output 'Authenticated chat and streaming passed. Unauthenticated access rejected.'
} finally {
    & $script -Action Stop -InstallRoot $InstallRoot | Out-Null
    if (-not $process.WaitForExit(12000)) { throw 'Supervisor failed to stop.' }
    $process.Dispose()
}
foreach ($number in @($Port,$LlamaPort)) {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$number)
    try { $listener.Start() } finally { $listener.Stop() }
}
Write-Output 'Both ports released.'
