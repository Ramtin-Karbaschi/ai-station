<# Regression check for service-port collision validation; no runtime is started. #>
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '../install/windows/Start-AIStationNative.ps1'
$pwsh = (Get-Command pwsh -ErrorAction Stop).Source
$cases = @(
    @{ args = '-Port 19400 -LlamaPort 19883 -VoicePort 19400'; text = 'voice port must differ' }
    @{ args = '-Port 19400 -LlamaPort 19883 -VoicePort 18092 -AsrModel x.gguf -AsrProjector y.gguf'; text = 'ASR port must differ' }
)
foreach ($case in $cases) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $pwsh
    $info.Arguments = "-NoProfile -File `"$script`" -InstallRoot `"$PSScriptRoot`" -Model `"missing.gguf`" $($case.args)"
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.EnvironmentVariables['AI_STATION_API_KEY'] = 'sk-' + ('a' * 32)
    $process = [Diagnostics.Process]::Start($info)
    try {
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $combined = "$stdout`n$stderr"
        if ($process.ExitCode -eq 0 -or $combined -notmatch [regex]::Escape($case.text)) {
            throw "Expected collision validation for $($case.args). Output: $combined"
        }
    } finally { $process.Dispose() }
}

. (Join-Path $PSScriptRoot '../install/windows/native/Ports.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) "ai-station-ports-$([guid]::NewGuid().ToString('N'))"
$state = Join-Path $root 'state/windows'
$profile = Join-Path $state 'profile.json'
$portsPath = Join-Path $state 'ports.json'
try {
    $null = Save-AIStationNativePorts -InstallRoot $root -Ports @{ n8n=15678 }
    '{"ConcurrentModels":[{"Name":"second-chat","Port":18183,"Path":"second.gguf"}]}' |
        Set-Content -LiteralPath $profile -Encoding ASCII
    $original = Get-Content -LiteralPath $portsPath -Raw
    foreach ($case in @(
        @{ ports = @{ embedding=18183 }; message = 'reserved for companion model second-chat' }
        @{ ports = @{ n8n=18182 }; message = 'n8n needs port 18183 for its task broker' }
    )) {
        try {
            $null = Save-AIStationNativePorts -InstallRoot $root -Ports $case.ports
            throw 'A conflicting port was accepted.'
        } catch {
            if ($_.Exception.Message -notlike "*$($case.message)*") { throw }
        }
        if ((Get-Content -LiteralPath $portsPath -Raw) -ne $original) { throw 'A failed save changed the port settings.' }
    }
    '{invalid profile' | Set-Content -LiteralPath $profile -Encoding ASCII
    try {
        $null = Save-AIStationNativePorts -InstallRoot $root -Ports @{ n8n=15678 }
        throw 'A malformed model profile was accepted.'
    } catch {
        if ($_.Exception.Message -notlike 'Cannot check companion model ports:*') { throw }
    }
    if ((Get-AIStationNativePorts -InstallRoot $root).n8n -ne 15678) { throw 'The saved port could not be read.' }
} finally {
    foreach ($file in @($portsPath,$profile)) { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
    foreach ($folder in @($state,(Join-Path $root 'state'),$root)) { if (Test-Path -LiteralPath $folder) { [IO.Directory]::Delete($folder) } }
}
Write-Output 'Native service and companion model port collision validation passed.'
