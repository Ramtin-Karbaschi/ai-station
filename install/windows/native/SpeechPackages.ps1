#Requires -Version 5.1
<# Pinned, root-scoped native speech packages.  Downloads are HTTPS, resumable,
   and SHA-256 verified; existing operator model/profile fields are preserved. #>
$ErrorActionPreference = 'Stop'

$script:AIStationPiperVersion = '1.8.0'
$script:AIStationPiperVoiceRevision = 'c6f97394e50f7b497d4c739188a49a0f1b532767'
$script:AIStationPiperVoices = @(
    [pscustomobject]@{ id='piper-fa'; file='fa.onnx'; source='fa/fa_IR/ganji/medium/fa_IR-ganji-medium.onnx'; size=63516050; sha256='6a98504bb77dc2fd3a863c977d37e67a6a525fdf661917385d569a3ff78e6cae' },
    [pscustomobject]@{ id='piper-fa-config'; file='fa.onnx.json'; source='fa/fa_IR/ganji/medium/fa_IR-ganji-medium.onnx.json'; size=4958; sha256='9d3e0c0cf00156d8bf38fb7f96bdfbcb21911b37e062a328da0632e3c2cbc465' },
    [pscustomobject]@{ id='piper-en'; file='en.onnx'; source='en/en_US/ljspeech/medium/en_US-ljspeech-medium.onnx'; size=63531379; sha256='6f52a751e2349abe7a76735eb09dc1875298c77ea2342ffd2fef79ff81b87f22' },
    [pscustomobject]@{ id='piper-en-config'; file='en.onnx.json'; source='en/en_US/ljspeech/medium/en_US-ljspeech-medium.onnx.json'; size=4972; sha256='141d612cc0a95ed7efc1ca936b845c2364967f2e9217c5dbfcf69fc4d6c65860' }
)
$script:AIStationPiperLegacyVoices = @{
    'fa.onnx' = [pscustomobject]@{ size=63516050; sha256='6a98504bb77dc2fd3a863c977d37e67a6a525fdf661917385d569a3ff78e6cae' }
    'fa.onnx.json' = [pscustomobject]@{ size=7089; sha256='315a65d95460c146fe6ab02c6f8251b13dcac28d23140fce5999b57866931b49' }
    'en.onnx' = [pscustomobject]@{ size=63531379; sha256='6f52a751e2349abe7a76735eb09dc1875298c77ea2342ffd2fef79ff81b87f22' }
    'en.onnx.json' = [pscustomobject]@{ size=4972; sha256='141d612cc0a95ed7efc1ca936b845c2364967f2e9217c5dbfcf69fc4d6c65860' }
}

function Install-AIStationSpeechPiper {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InstallRoot)
    . (Join-Path $PSScriptRoot 'ModelTransfer.ps1')
    $root = [IO.Path]::GetFullPath($InstallRoot)
    $uv = Join-Path $root 'runtime/uv/uv.exe'
    $managedPython = Join-Path $root 'runtime/litellm/Scripts/python.exe'
    if (!(Test-Path -LiteralPath $uv -PathType Leaf) -or !(Test-Path -LiteralPath $managedPython -PathType Leaf)) { throw 'Install the mandatory LiteLLM managed Python/uv runtime before Piper.' }
    $runtime = Join-Path $root 'runtime/piper'
    $python = Join-Path $runtime 'Scripts/python.exe'
    $marker = Join-Path $runtime '.ai-station-package'
    $pending = Join-Path $runtime '.ai-station-piper-installing'
    $pin = "piper-tts/$script:AIStationPiperVersion"
    if (!(Test-Path -LiteralPath $runtime)) {
        [void][IO.Directory]::CreateDirectory($runtime)
        Set-Content -LiteralPath $pending -Value $pin -Encoding ASCII
    }
    if ((Test-Path -LiteralPath $pending -PathType Leaf) -and (Get-Content -LiteralPath $pending -Raw).Trim() -eq $pin) {
        if (!(Test-Path -LiteralPath $python -PathType Leaf)) {
            & $uv --quiet --no-config venv --allow-existing --python $managedPython $runtime
            if ($LASTEXITCODE -ne 0) { throw 'Piper virtual environment creation failed.' }
        }
        & $uv --quiet --no-config pip install --index-url https://pypi.org/simple --python $python "piper-tts==$script:AIStationPiperVersion" 'fastapi==0.139.2' 'uvicorn[standard]==0.40.0'
        if ($LASTEXITCODE -ne 0) { throw 'Pinned Piper installation failed.' }
        Set-Content -LiteralPath $marker -Value $pin -Encoding ASCII
        [IO.File]::Delete($pending)
    } else {
        if (!(Test-Path -LiteralPath $python -PathType Leaf)) { throw "Incomplete Piper environment: $runtime" }
        if (Test-Path -LiteralPath $marker -PathType Leaf) {
            if ((Get-Content -LiteralPath $marker -Raw).Trim() -ne $pin) { throw "Piper environment has a different pinned version: $runtime" }
        } elseif (!(Get-ChildItem -LiteralPath (Join-Path $runtime 'Lib/site-packages') -Directory -Filter "piper_tts-$($script:AIStationPiperVersion).dist-info" -ErrorAction SilentlyContinue)) {
            throw "Unmanaged Piper environment: $runtime"
        } else {
            # Adopt a compatible migration runtime without replacing its files.
            & $python -B -c 'import piper, fastapi, uvicorn'
            if ($LASTEXITCODE -ne 0) { throw 'The existing Piper environment is missing service dependencies.' }
            Set-Content -LiteralPath $marker -Value $pin -Encoding ASCII
        }
    }
    foreach ($asset in $script:AIStationPiperVoices) {
        $destination = Join-Path (Join-Path $root 'models/voice/piper') $asset.file
        $legacy = $script:AIStationPiperLegacyVoices[$asset.file]
        if ($legacy -and (Test-Path -LiteralPath $destination -PathType Leaf) -and (Get-Item -LiteralPath $destination).Length -eq $legacy.size -and (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash.ToLowerInvariant() -eq $legacy.sha256) { continue }
        $url = "https://huggingface.co/rhasspy/piper-voices/resolve/$script:AIStationPiperVoiceRevision/$($asset.source)?download=true"
        $null = Invoke-AIStationModelTransfer -Url $url -Destination $destination -Size $asset.size -Sha256 $asset.sha256 -Resume
    }
    [pscustomobject]@{ id='piper'; status='installed'; version=$script:AIStationPiperVersion; runtime=$runtime; models=(Join-Path $root 'models/voice/piper') }
}

function Get-AIStationSpeechTaskName([string]$InstallRoot, [ValidateSet('Core','Voice','Media')][string]$Service) {
    $root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    $name = "AI Station Native $Service"
    if ($root -ieq (Join-Path $env:LOCALAPPDATA 'AIStation')) { return $name }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $suffix = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant()))).Replace('-','').Substring(0,12) }
    finally { $sha.Dispose() }
    return "$name $suffix"
}

function Start-AIStationSpeechPiper {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InstallRoot, [int]$Port = 18095, [int]$WaitSeconds = 60)
    $root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    . (Join-Path $PSScriptRoot 'TaskHost.ps1')
    $launcher = Join-Path $root 'install\windows\Start-AIStationNativeVoice.ps1'
    if (!(Test-Path -LiteralPath $launcher -PathType Leaf)) { throw "Piper launcher is missing: $launcher" }
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $name = Get-AIStationSpeechTaskName $root 'Voice'
    $description = 'Managed by AI Station Windows native launcher'
    $user = [Security.Principal.WindowsIdentity]::GetCurrent()
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue
    if ($task) {
        $action = Get-AIStationTaskTarget $task.Actions[0] $root
        $allowedOwner = @($user.Name,($user.Name -split '\\')[-1],$user.User.Value)
        $file = '-File "' + $launcher + '"'
        $rootArg = '-InstallRoot "' + $root + '"'
        $legacy = $name -eq 'AI Station Native Voice' -and !$action.Arguments.Contains('-InstallRoot ')
        if ($task.Description -notin @($description,'AI Station Windows service migration') -or
            $task.Principal.UserId -notin $allowedOwner -or @($task.Actions).Count -ne 1 -or
            $action.Execute -ine $powershell -or !$action.Arguments.Contains($file) -or
            (!$legacy -and !$action.Arguments.Contains($rootArg))) { throw "Refusing to start an unmanaged Windows task: $name" }
    } else {
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}" -InstallRoot "{1}"' -f $launcher,$root
        $task = Register-ScheduledTask -TaskName $name -TaskPath '\' -Description $description `
            -Action (New-AIStationTaskAction $root $powershell $arguments $root) `
            -Principal (New-ScheduledTaskPrincipal -UserId $user.Name -LogonType Interactive -RunLevel Limited) `
            -Settings (New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew)
    }
    if ($task.State -ne 'Running') { Start-ScheduledTask -InputObject $task }
    $deadline = [DateTime]::UtcNow.AddSeconds($WaitSeconds)
    do {
        try {
            $health = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 2
            if ($health.ready -and $health.engine -eq 'piper') { return [pscustomobject]@{ id='voice'; status='ready'; port=$Port; taskName=$name } }
        } catch { }
        Start-Sleep -Milliseconds 500
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Piper did not become ready on loopback port $Port."
}

function Install-AIStationSpeechAsr {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InstallRoot)
    . (Join-Path $PSScriptRoot 'ModelTransfer.ps1')
    $root = [IO.Path]::GetFullPath($InstallRoot)
    $manifestPath = Join-Path $PSScriptRoot 'MediaModelDefaults.json'
    if (!(Test-Path -LiteralPath $manifestPath -PathType Leaf)) { $manifestPath = Join-Path $root 'config/model-manifest.json' }
    if (!(Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'The verified model manifest is missing.' }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $paths = @('models/asr/qwen3-asr-1.7b-q8_0.gguf','models/asr/mmproj-qwen3-asr-1.7b-q8_0.gguf')
    $assets = @($manifest.models | Where-Object { $_.destination -cin $paths })
    if (@($assets.destination | Select-Object -Unique).Count -ne 2 -or $assets.Count -ne 2 -or
        @($assets | Where-Object { $_.repo_id -ne 'ggml-org/Qwen3-ASR-1.7B-GGUF' -or $_.revision -notmatch '^[a-f0-9]{40}$' -or $_.sha256 -notmatch '^[a-f0-9]{64}$' -or $_.filename -notmatch '^[a-zA-Z0-9_.-]+\.gguf$' }).Count) {
        throw 'The pinned Qwen3-ASR model pair is incomplete or untrusted.'
    }
    $profilePath = Join-Path $root 'state/windows/profile.json'
    $speechPaths = @{}
    foreach ($asset in $assets) {
        $destination = Join-Path $root ([string]$asset.destination -replace '/', [IO.Path]::DirectorySeparatorChar)
        $url = "https://huggingface.co/$($asset.repo_id)/resolve/$($asset.revision)/$($asset.filename)?download=true"
        $null = Invoke-AIStationModelTransfer -Url $url -Destination $destination -Size ([int64]$asset.size_bytes) -Sha256 $asset.sha256 -Resume
        $property = if ($asset.destination -like '*mmproj*') { 'AsrProjector' } else { 'AsrModel' }
        $speechPaths[$property] = $destination
    }
    $updated = $false
    if (Test-Path -LiteralPath $profilePath -PathType Leaf) {
        $profile = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json
        foreach ($property in $speechPaths.Keys) {
            if ($profile.$property -ieq $speechPaths[$property]) { continue }
            $profile | Add-Member -NotePropertyName $property -NotePropertyValue $speechPaths[$property] -Force
            $updated = $true
        }
    }
    if ($updated) {
        $temporary = "$profilePath.$([Guid]::NewGuid().ToString('N')).tmp"
        try { [IO.File]::WriteAllText($temporary,($profile | ConvertTo-Json -Depth 10),[Text.UTF8Encoding]::new($false)); [IO.File]::Replace($temporary,$profilePath,[NullString]::Value) }
        finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force } }
    }
    [pscustomobject]@{ id='asr'; status='installed'; model=$speechPaths.AsrModel; projector=$speechPaths.AsrProjector; profileUpdated=$updated }
}
