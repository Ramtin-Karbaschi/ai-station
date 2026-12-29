<#
.SYNOPSIS
    Unattended Windows workstation setup for AI Station.
.DESCRIPTION
    Installs the mandatory llama.cpp, LiteLLM and ComfyUI runtimes, plus the
    selected optional components. ComponentCsv is a comma-separated catalog
    selection. A fresh setup may optionally download one pinned starter GGUF;
    all other model weights and deferred workflow assets remain operator-managed.
.EXAMPLE
    .\Install-AIStationWorkstation.ps1 -InstallRoot C:\AIStation -Profile Daily
.EXAMPLE
    .\Install-AIStationWorkstation.ps1 -InstallRoot D:\AIStation -Profile Custom -ComponentCsv "berd,ffmpeg"
.EXAMPLE
    .\Install-AIStationWorkstation.ps1 -InstallRoot C:\AIStation -Profile Development -PlanOnly
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [ValidateSet('Daily','Development','Custom')][string]$Profile = 'Daily',
    [string]$ComponentCsv,
    [string]$DownloadDirectory,
    [switch]$StarterModel,
    [switch]$SetupProgress,
    [switch]$PlanOnly
)

$ErrorActionPreference = 'Stop'
if ($SetupProgress) { $env:AI_STATION_SETUP_PROGRESS = '1' }
. (Join-Path $PSScriptRoot 'native/InstallProgress.ps1')
. (Join-Path $PSScriptRoot 'native/Plan.ps1')
. (Join-Path $PSScriptRoot 'native/Packages.ps1')
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
. (Join-Path $PSScriptRoot 'native/WorkstationAddons.ps1')
. (Join-Path $PSScriptRoot 'native/SpeechPackages.ps1')
$webUiInstaller = Join-Path $PSScriptRoot 'native/OpenWebUI.ps1'
if (Test-Path -LiteralPath $webUiInstaller -PathType Leaf) { . $webUiInstaller }

function ConvertTo-ComponentIds {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return $null }
    if ([string]::IsNullOrWhiteSpace($Value)) { return @() }
    # Permit a small, explicit CSV file as well as the command-line form. The
    # file is read-only input; the installer never edits it.
    if ((Test-Path -LiteralPath $Value -PathType Leaf) -and
        ([IO.Path]::GetExtension($Value) -ieq '.csv')) {
        $Value = (Get-Content -LiteralPath $Value -Raw -ErrorAction Stop)
    }
    $ids = @($Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($ids.Count -and @($ids | Where-Object { $_ -notmatch '^[a-z][a-z0-9-]*$' }).Count) {
        throw 'ComponentCsv contains an invalid component ID.'
    }
    return $ids
}

function Get-WorkstationPlan {
    param([bool]$Explicit)
    if ($Explicit) {
        Get-AIStationNativePlan -Profile $Profile -Components (ConvertTo-ComponentIds $ComponentCsv)
    } else {
        Get-AIStationNativePlan -Profile $Profile
    }
}

function Get-WorkstationHardwareSummary {
    $nvidia = $false
    $querySucceeded = $false
    if ($env:OS -eq 'Windows_NT') {
        try {
            $querySucceeded = $true
            $controllers = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
            $nvidia = @($controllers | Where-Object { [string]$_.Name -match '(?i)nvidia' }).Count -gt 0
        } catch {
            $querySucceeded = $false
        }
    }
    [pscustomobject]@{
        nvidia_detected = $nvidia
        gpu_query_succeeded = $querySucceeded
        media_runtime = 'ComfyUI NVIDIA portable package'
        media_note = if ($nvidia) {
            'NVIDIA hardware was observed; workflow execution still requires a compatible driver and separately managed model weights.'
        } else {
            'No NVIDIA hardware was confirmed. The mandatory portable package can be provisioned, but this setup makes no equivalent media execution claim.'
        }
    }
}

function Get-WorkstationSpaceEstimate {
    param([string[]]$Components)
    $estimate = Get-AIStationSpaceEstimate $Components
    if ($Components -contains 'piper') { $estimate.InstallBytes += 700MB; $estimate.DownloadBytes += 140MB }
    if ($Components -contains 'asr') { $estimate.InstallBytes += 2600MB; $estimate.DownloadBytes += 2600MB }
    return $estimate
}

function Write-WorkstationReceipt {
    param(
        [string]$Path,
        [string]$Root,
        [string]$SelectedProfile,
        [object[]]$Entries,
        [object]$Hardware,
        [object[]]$PostSetup = @()
    )
    $parent = Split-Path -Parent $Path
    $null = New-Item -ItemType Directory -Force -Path $parent
    $installed = @($Entries | Where-Object status -eq 'installed' | ForEach-Object id)
    $deferred = @($Entries | Where-Object status -eq 'deferred' | ForEach-Object id)
    $failed = @($Entries | Where-Object status -eq 'failed' | ForEach-Object id)
    $receipt = [ordered]@{
        schema_version = 2
        generated_at_utc = [DateTime]::UtcNow.ToString('o')
        install_root = $Root
        profile = $SelectedProfile
        installed_components = $installed
        deferred_components = $deferred
        failed_components = $failed
        # The control center consumes this detailed, status-bearing array.
        # Entries with deferred/failed status are deliberately not duplicated
        # in installed_components above.
        components = @($Entries)
        component_status = @($Entries)
        hardware = $Hardware
        post_setup = @($PostSetup)
        readiness = [ordered]@{
            core = if (@($PostSetup | Where-Object { $_.id -eq 'core' -and $_.status -eq 'ready' }).Count) { 'ready' } else { 'not-ready' }
            media = if (@($PostSetup | Where-Object { $_.id -eq 'media' -and $_.status -eq 'ready' }).Count) { 'ready' } else { 'not-ready' }
            reason = if (@($PostSetup | Where-Object { $_.id -eq 'core' -and $_.status -eq 'blocked' }).Count) { 'Select and activate a local GGUF model before starting core inference.' } else { $null }
        }
    }
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $receipt | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $temporary -Encoding UTF8
        Move-Item -LiteralPath $temporary -Destination $Path -Force
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}

function Add-PostSetupResult {
    param([string]$Id, [ValidateSet('ready','blocked','failed','skipped')][string]$Status, [string]$Reason, [string]$Action)
    [pscustomobject]@{
        id = $Id
        status = $Status
        action = $Action
        reason = $Reason
        generated_at_utc = [DateTime]::UtcNow.ToString('o')
    }
}

function Wait-AIStationLoopback {
    param([Parameter(Mandatory)][string]$Uri, [hashtable]$Headers, [int]$TimeoutSeconds = 60)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri $Uri -Headers $Headers -TimeoutSec 4 -ErrorAction Stop
            if ($response.StatusCode -ge 200 -and $response.StatusCode -lt 400) { return $true }
        } catch { Start-Sleep -Seconds 2 }
    } while ([DateTime]::UtcNow -lt $deadline)
    return $false
}

function Get-AIStationProfileModel {
    param([Parameter(Mandatory)][string]$ProfilePath)
    if (!(Test-Path -LiteralPath $ProfilePath -PathType Leaf)) { return $null }
    try { $profile = Get-Content -LiteralPath $ProfilePath -Raw | ConvertFrom-Json } catch { throw "The existing native profile is invalid: $ProfilePath" }
    if (!$profile.Model) { return $null }
    if (!(Test-Path -LiteralPath ([string]$profile.Model) -PathType Leaf)) { return $null }
    return $profile
}

function Start-WorkstationPowerShell([string]$Arguments,[string]$Root) {
    $info = [Diagnostics.ProcessStartInfo]::new(
        (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'),$Arguments
    )
    $info.WorkingDirectory = $Root
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    [Diagnostics.Process]::Start($info)
}

function Test-WorkstationAsrDeferred([string]$Root) {
    $chatState = Join-Path $Root 'state/windows/chat-servers.json'
    if (!(Test-Path -LiteralPath $chatState -PathType Leaf)) { return $false }
    try {
        $currentChat = Get-Content -LiteralPath $chatState -Raw | ConvertFrom-Json
        return $currentChat.asrDeferred -eq $true
    } catch { return $false }
}

function Invoke-WorkstationPostSetup {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][object[]]$Entries, [Parameter(Mandatory)][object]$Plan, [string]$StarterModelPath)
    $results = @()
    Write-AIStationInstallProgress stage 'Applying local configuration'
    $profilePath = Join-Path $Root 'state/windows/profile.json'
    $launcher = Join-Path $Root 'install/windows/Start-AIStationWindows.ps1'
    $selected = @($Plan.Components | ForEach-Object id)
    $voiceInstalled = @($Entries | Where-Object { $_.id -eq 'piper' -and $_.status -eq 'installed' }).Count -gt 0
    $asrInstalled = @($Entries | Where-Object { $_.id -eq 'asr' -and $_.status -eq 'installed' }).Count -gt 0
    $ports = Get-AIStationNativePorts -InstallRoot $Root
    $refreshCore = $false
    try {
        if (Test-Path -LiteralPath $profilePath -PathType Leaf) {
            if ($voiceInstalled) {
                $current = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json
                if (!$current.VoicePort) {
                    $current | Add-Member -NotePropertyName VoicePort -NotePropertyValue $ports.voice -Force
                    $temporary = "$profilePath.$([Guid]::NewGuid().ToString('N')).tmp"
                    try {
                        [IO.File]::WriteAllText($temporary,($current | ConvertTo-Json -Depth 10),[Text.UTF8Encoding]::new($false))
                        [IO.File]::Replace($temporary,$profilePath,[NullString]::Value)
                    } finally { if (Test-Path -LiteralPath $temporary) { [IO.File]::Delete($temporary) } }
                    $refreshCore = $true
                }
            }
            $results += Add-PostSetupResult 'profile' 'ready' 'Existing operator profile was preserved.' 'preserved'
        } else {
            $configure = @{ Action = 'Configure'; InstallRoot = $Root }
            if ($StarterModelPath) {
                $configure.Model = $StarterModelPath
                $configure.ModelName = 'qwen2.5-1.5b-instruct-q4-k-m'
                $configure.AdaptiveStarter = $true
            }
            if ($asrInstalled) { $configure.EnableASR = $true }
            if ($voiceInstalled) { $configure.VoicePort = $ports.voice }
            & $launcher @configure | Out-Null
            $results += Add-PostSetupResult 'profile' 'ready' $null 'configured'
        }
    } catch {
        $results += Add-PostSetupResult 'profile' 'failed' $_.Exception.Message 'configure'
        return $results
    }

    $profile = Get-AIStationProfileModel $profilePath
    $modelAvailable = $null -ne $profile
    $coreInstalled = @($Entries | Where-Object { $_.id -in @('llama-cpp','litellm') -and $_.status -eq 'installed' }).Count -eq 2
    if ($coreInstalled -and $modelAvailable) {
        try {
            Write-AIStationInstallProgress stage 'Starting the local model server and gateway'
            $coreStatus = & $launcher -Action Status -Service Core -InstallRoot $Root
            $asrHealth = "http://127.0.0.1:$($ports.asr)/health"
            $startAsr = $asrInstalled -and !(Test-WorkstationAsrDeferred $Root) -and !(Wait-AIStationLoopback -Uri $asrHealth -TimeoutSeconds 1)
            if ($coreStatus.Task -eq 'Running' -and ($refreshCore -or $startAsr)) {
                & $launcher -Action Stop -Service Core -InstallRoot $Root | Out-Null
                $deadline = [DateTime]::UtcNow.AddSeconds(15)
                do {
                    Start-Sleep -Milliseconds 500
                    $coreStatus = & $launcher -Action Status -Service Core -InstallRoot $Root
                } while ($coreStatus.Task -eq 'Running' -and [DateTime]::UtcNow -lt $deadline)
                if ($coreStatus.Task -eq 'Running') { throw 'The core did not stop to apply the selected speech services.' }
            }
            & $launcher -Action Start -Service Core -InstallRoot $Root | Out-Null
            $securePath = Join-Path $Root 'state/windows/api-key.dpapi'
            $headers = @{}
            if (Test-Path -LiteralPath $securePath -PathType Leaf) {
                $secure = (Get-Content -LiteralPath $securePath -Raw).Trim() | ConvertTo-SecureString
                $headers.Authorization = 'Bearer ' + ([pscredential]::new('ai-station',$secure)).GetNetworkCredential().Password
            }
            $ports = Get-AIStationNativePorts -InstallRoot $Root
            if (!(Wait-AIStationLoopback -Uri "http://127.0.0.1:$($ports.api)/v1/models" -Headers $headers -TimeoutSeconds 180)) { throw 'Core task started but the local API did not become ready within 180 seconds.' }
            $results += Add-PostSetupResult 'core' 'ready' $null 'started'
        } catch { $results += Add-PostSetupResult 'core' 'failed' $_.Exception.Message 'start' }
    } elseif (!$modelAvailable) {
        $results += Add-PostSetupResult 'core' 'blocked' 'No existing GGUF model is selected. Install or activate a model with Manage-AIStationModels.ps1 before starting inference.' 'deferred-no-model'
    } else {
        $results += Add-PostSetupResult 'core' 'failed' 'The mandatory llama.cpp or LiteLLM runtime was not installed.' 'start'
    }

    if ($asrInstalled) {
        if (!$modelAvailable) { $results += Add-PostSetupResult 'asr' 'blocked' 'Activate a local chat model to start the core and its speech service.' 'deferred-no-model' }
        elseif (Wait-AIStationLoopback -Uri "http://127.0.0.1:$($ports.asr)/health" -TimeoutSeconds 4) {
            $results += Add-PostSetupResult 'asr' 'ready' $null 'started'
        } else {
            # Core publishes its readiness record after the gateway starts listening.
            if (Test-WorkstationAsrDeferred $Root) {
                $results += Add-PostSetupResult 'asr' 'blocked' 'The starter chat model is running. Speech recognition needs more free memory and will be checked on the next Core start.' 'deferred-memory'
            } else {
                $results += Add-PostSetupResult 'asr' 'failed' 'The speech endpoint did not become ready.' 'start'
            }
        }
    }

    if (@($Entries | Where-Object { $_.id -eq 'comfyui' -and $_.status -eq 'installed' }).Count) {
        try {
            Write-AIStationInstallProgress stage 'Starting ComfyUI'
            & $launcher -Action Start -Service Media -InstallRoot $Root | Out-Null
            $ports = Get-AIStationNativePorts -InstallRoot $Root
            if (!(Wait-AIStationLoopback -Uri "http://127.0.0.1:$($ports.comfyui)/" -TimeoutSeconds 45)) { throw 'ComfyUI task started but its local endpoint did not become ready.' }
            $results += Add-PostSetupResult 'media' 'ready' $null 'started'
        } catch { $results += Add-PostSetupResult 'media' 'failed' $_.Exception.Message 'start' }
    }

    if ($selected -contains 'vscode-continue') {
        Write-AIStationInstallProgress stage 'Configuring VS Code and Continue'
        try {
            if (!$modelAvailable) { throw 'Continue was selected, but no local GGUF model is active.' }
            $continue = Join-Path $PSScriptRoot 'Configure-AIStationNativeContinue.ps1'
            & $continue -InstallRoot $Root -Apply | Out-Null
            $results += Add-PostSetupResult 'vscode-continue' 'ready' $null 'configured'
        } catch { $results += Add-PostSetupResult 'vscode-continue' 'failed' $_.Exception.Message 'configure' }
    }
    if ($selected -contains 'berd') {
        Write-AIStationInstallProgress stage 'Configuring Berd'
        if (!$modelAvailable) {
            $results += Add-PostSetupResult 'berd' 'blocked' 'Activate a local chat model to configure Berd.' 'deferred-no-model'
        } else {
            try {
                $berd = & (Join-Path $PSScriptRoot 'Configure-AIStationNativeBerd.ps1') -InstallRoot $Root
                if (!$berd.desktopConfigured) { throw 'Berd desktop preferences were not applied.' }
                if ($results | Where-Object { $_.id -eq 'core' -and $_.status -eq 'ready' }) {
                    $results += Add-PostSetupResult 'berd' 'ready' $null 'configured'
                } else {
                    $results += Add-PostSetupResult 'berd' 'blocked' 'Berd was configured and will connect when Core is ready.' 'deferred-core-not-ready'
                }
            } catch { $results += Add-PostSetupResult 'berd' 'failed' $_.Exception.Message 'configure' }
        }
    }
    if ($selected -contains 'open-webui') {
        Write-AIStationInstallProgress stage 'Starting Open WebUI'
        try {
            $openWebUi = Join-Path $Root 'install/windows/Start-AIStationNativeOpenWebUI.ps1'
            if (!(Test-Path -LiteralPath $openWebUi -PathType Leaf)) { throw 'Open WebUI launcher was not created by provisioning.' }
            $arguments = '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "{0}" -Action Start -InstallRoot "{1}"' -f $openWebUi,$Root.TrimEnd('\')
            $webProcess = Start-WorkstationPowerShell $arguments $Root
            try {
                if (!$webProcess.WaitForExit(20000) -or $webProcess.ExitCode -ne 0) { throw 'The Open WebUI launcher did not complete successfully.' }
            } finally { $webProcess.Dispose() }
            $ports = Get-AIStationNativePorts -InstallRoot $Root
            if (!(Wait-AIStationLoopback -Uri "http://127.0.0.1:$($ports.pilot)/health" -TimeoutSeconds 120)) { throw 'Open WebUI was launched but its local endpoint did not become ready.' }
            $results += Add-PostSetupResult 'open-webui' 'ready' $null 'started'
        } catch { $results += Add-PostSetupResult 'open-webui' 'failed' $_.Exception.Message 'start' }
    }
    if ($selected -contains 'n8n') {
        Write-AIStationInstallProgress stage 'Starting n8n'
        try {
            $ports = Get-AIStationNativePorts -InstallRoot $Root
            $health = "http://127.0.0.1:$($ports.n8n)/healthz/readiness"
            if (Wait-AIStationLoopback -Uri $health -TimeoutSeconds 1) {
                $results += Add-PostSetupResult 'n8n' 'ready' 'An existing local n8n instance is healthy.' 'already-running'
            } else {
                Start-AIStationWorkstationN8n -InstallRoot $Root | Out-Null
                if (!(Wait-AIStationLoopback -Uri $health -TimeoutSeconds 90)) { throw 'n8n was launched but its local health endpoint did not become ready.' }
                $results += Add-PostSetupResult 'n8n' 'ready' $null 'started'
            }
        } catch { $results += Add-PostSetupResult 'n8n' 'failed' $_.Exception.Message 'start' }
    }
    if ($voiceInstalled) {
        Write-AIStationInstallProgress stage 'Starting Piper speech synthesis'
        try {
            Start-AIStationSpeechPiper -InstallRoot $Root -Port $ports.voice | Out-Null
            $results += Add-PostSetupResult 'voice' 'ready' $null 'started'
        } catch { $results += Add-PostSetupResult 'voice' 'failed' $_.Exception.Message 'start' }
    }
    return $results
}

$plan = Get-WorkstationPlan ($PSBoundParameters.ContainsKey('ComponentCsv'))
$hardware = Get-WorkstationHardwareSummary
$preview = [ordered]@{
    schema_version = 1
    profile = $plan.Profile
    components = @($plan.Components)
    unavailable = @($plan.Unavailable | ForEach-Object {
        [pscustomobject]@{ id = $_.id; reason = $_.disabledReason }
    })
    hardware = $hardware
    space = Get-WorkstationSpaceEstimate @($plan.Components | ForEach-Object id)
}

if ($PlanOnly) {
    $preview | ConvertTo-Json -Depth 14
    return
}

if ($plan.Unavailable.Count) {
    $details = @($plan.Unavailable | ForEach-Object { "$($_.id): $($_.disabledReason)" }) -join '; '
    throw "The selected components have no proven native installer: $details"
}
if ([string]::IsNullOrWhiteSpace($InstallRoot) -or -not [IO.Path]::IsPathRooted($InstallRoot)) {
    throw 'InstallRoot must be an absolute local Windows path.'
}
$root = [IO.Path]::GetFullPath($InstallRoot)
if ([IO.Path]::GetPathRoot($root).StartsWith('\\')) {
    throw 'InstallRoot must be on a local drive, not a UNC path.'
}
$receiptPath = Join-Path $root 'state/windows/installed-components.json'

# A workflow ID is intentionally deferred: installing the ComfyUI runtime does
# not install large model weights. Every actual package is invoked separately
# so a failure can be recorded without ever claiming it was installed.
$entries = @($plan.Components | ForEach-Object {
    $status = if ($_.PSObject.Properties.Name -contains 'deferredReason') { 'deferred' } else { 'planned' }
    $reason = if ($status -eq 'deferred') { $_.deferredReason } else { $null }
    [pscustomobject]@{ id = $_.id; name = $_.name; status = $status; reason = $reason }
})
$runtimeIds = @($plan.Components | Where-Object {
    $_.PSObject.Properties.Name -notcontains 'deferredReason'
} | ForEach-Object {
    if ($_.PSObject.Properties.Name -contains 'installId') { $_.installId } else { $_.id }
} | Select-Object -Unique)

$currentStep = 0
foreach ($runtimeId in $runtimeIds) {
    try {
        $currentStep++
        $componentName = ($plan.Components | Where-Object id -eq $runtimeId | Select-Object -First 1).name
        if (!$componentName) { $componentName = $runtimeId }
        Write-AIStationInstallProgress stage "Installing $componentName ($currentStep of $($runtimeIds.Count))"
        $arguments = @{ InstallRoot = $root; Components = @($runtimeId) }
        if (-not [string]::IsNullOrWhiteSpace($DownloadDirectory)) {
            $arguments.DownloadDirectory = [IO.Path]::GetFullPath($DownloadDirectory)
        }
        switch ($runtimeId) {
            'n8n' { Install-AIStationWorkstationN8n -InstallRoot $root | Out-Null }
            'training' { Install-AIStationTraining -InstallRoot $root | Out-Null }
            'open-webui' { Install-AIStationOpenWebUI -InstallRoot $root | Out-Null }
            'tether' { Install-AIStationTether -InstallRoot $root | Out-Null }
            'comfyui-desktop' { Assert-AIStationComfyDesktop $root }
            'piper' { Install-AIStationSpeechPiper -InstallRoot $root | Out-Null }
            'asr' { Install-AIStationSpeechAsr -InstallRoot $root | Out-Null }
            default { Install-AIStationNativePackages @arguments -DeferContinueConfiguration }
        }
        foreach ($entry in $entries) {
            $item = @($plan.Components | Where-Object id -eq $entry.id)[0]
            $mapsToRuntime = (($item.PSObject.Properties.Name -contains 'installId' -and $item.installId -eq $runtimeId) -or
                ($item.PSObject.Properties.Name -notcontains 'installId' -and $item.id -eq $runtimeId))
            if ($mapsToRuntime -and $entry.status -eq 'planned') {
                $entry.status = 'installed'
                $entry.reason = $null
            }
        }
    } catch {
        foreach ($entry in $entries) {
            $item = @($plan.Components | Where-Object id -eq $entry.id)[0]
            if ($entry.status -eq 'planned' -and
                (($item.PSObject.Properties.Name -contains 'installId' -and $item.installId -eq $runtimeId) -or
                 ($item.PSObject.Properties.Name -notcontains 'installId' -and $item.id -eq $runtimeId))) {
                $entry.status = 'failed'
                $entry.reason = $_.Exception.Message
            }
        }
        Write-WorkstationReceipt -Path $receiptPath -Root $root -SelectedProfile $plan.Profile -Entries $entries -Hardware $hardware
        throw
    }
}

$starterResult = $null
$starterModelPath = $null
$profilePath = Join-Path $root 'state/windows/profile.json'
$starterId = 'qwen2.5-1.5b-instruct-q4-k-m'
if ($StarterModel -and (Test-Path -LiteralPath $profilePath -PathType Leaf)) {
    $starterResult = Add-PostSetupResult 'starter-model' 'skipped' 'An existing operator profile was found; its model choice was preserved.' 'preserved-existing-model'
} elseif (!$StarterModel) {
    $starterResult = Add-PostSetupResult 'starter-model' 'skipped' 'The optional starter model task was unchecked.' 'disabled-by-operator'
} else {
    try {
        Write-AIStationInstallProgress stage 'Preparing the starter chat model'
        $modelManager = Join-Path $PSScriptRoot 'Manage-AIStationModels.ps1'
        $downloadArgs = @('-NoProfile','-ExecutionPolicy','RemoteSigned','-File',$modelManager,'-InstallRoot',$root,'-Action','Download','-ModelId',$starterId,'-Resume')
        $downloadOutput = @(& (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') @downloadArgs |
            ForEach-Object {
                if ($SetupProgress -and [string]$_ -clike 'AISTATION_PROGRESS|*') { [Console]::WriteLine([string]$_) }
                else { $_ }
            })
        if ($LASTEXITCODE -ne 0) { throw (($downloadOutput -join [Environment]::NewLine) -replace '\s+$','') }
        $downloadReceipt = $downloadOutput -join [Environment]::NewLine | ConvertFrom-Json
        if (!$downloadReceipt.ok -or !$downloadReceipt.path -or !(Test-Path -LiteralPath $downloadReceipt.path -PathType Leaf)) { throw 'Starter model helper did not return an existing verified model path.' }
        $starterModelPath = [IO.Path]::GetFullPath([string]$downloadReceipt.path)
        $starterResult = Add-PostSetupResult 'starter-model' 'ready' 'Pinned Qwen2.5 1.5B Instruct Q4_K_M was downloaded and SHA-256 verified.' 'downloaded-verified'
    } catch {
        $starterResult = Add-PostSetupResult 'starter-model' 'failed' $_.Exception.Message 'download'
    }
}
$postSetup = @()
Write-WorkstationReceipt -Path $receiptPath -Root $root -SelectedProfile $plan.Profile -Entries $entries -Hardware $hardware -PostSetup $postSetup
$postSetup = @($starterResult) + @(Invoke-WorkstationPostSetup -Root $root -Entries $entries -Plan $plan -StarterModelPath $starterModelPath)
Write-WorkstationReceipt -Path $receiptPath -Root $root -SelectedProfile $plan.Profile -Entries $entries -Hardware $hardware -PostSetup $postSetup
$postSetupLog = Join-Path $root 'state/windows/post-setup.log'
try {
    $postSetup | ForEach-Object { "[$($_.generated_at_utc)] $($_.status.ToUpperInvariant()) $($_.id) action=$($_.action) reason=$($_.reason)" } |
        Set-Content -LiteralPath $postSetupLog -Encoding UTF8
} catch { Write-Warning "Could not write post-setup log: $($_.Exception.Message)" }
$attention = @($postSetup | Where-Object status -in @('blocked','failed'))
if ($attention.Count) {
    Write-Output "AI Station workstation setup completed with actions requiring attention. Receipt: $receiptPath"
    $attention | ForEach-Object { Write-Output ("[{0}] {1}: {2}" -f $_.status,$_.id,$_.reason) }
} else {
    Write-Output "AI Station workstation setup completed and selected local services were activated. Receipt: $receiptPath"
}
if ($starterResult -and $starterResult.status -eq 'skipped') {
    Write-Output "[skipped] starter-model: $($starterResult.reason)"
}
Write-AIStationInstallProgress stage 'Finished provisioning selected components'
