<#
.SYNOPSIS
    Configure and operate the native AI Station services for the current Windows user.
.DESCRIPTION
    Configure registers native scheduled tasks. Core starts at sign-in, and
    media starts on demand. Keep this checkout on a local Windows drive.
#>
[CmdletBinding()]
param(
    [ValidateSet('Configure','Start','Stop','Status','Run')][string]$Action = 'Status',
    [ValidateSet('Core','Media','All')][string]$Service = 'All',
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [string]$Model,
    [ValidatePattern('^[a-zA-Z0-9_.-]+$')][string]$ModelName = 'Qwen3.8-27B-UD-Q4_K_M',
    [string]$Projector,
    [ValidatePattern('^[a-zA-Z0-9_.-]+$')][string]$AdditionalModelName,
    [ValidateRange(0,65535)][int]$VoicePort,
    [string]$ModelRoot,
    [ValidateRange(1024,1048576)][int]$ContextSize = 16384,
    [ValidateSet('Auto','CPU','Vulkan')][string]$Backend = 'CPU',
    [ValidatePattern('^(Auto|Vulkan[0-9]+)$')][string]$GpuDevice = 'Auto',
    [ValidateRange(1,999)][int]$GpuLayers = 999,
    [switch]$EnableASR,
    [switch]$AdaptiveStarter,
    [switch]$NoSignIn
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
. (Join-Path $PSScriptRoot 'native/TaskHost.ps1')
$InstallRoot = [IO.Path]::GetFullPath($InstallRoot)
$state = Join-Path $InstallRoot 'state/windows'
$profilePath = Join-Path $state 'profile.json'
$secretPath = Join-Path $state 'api-key.dpapi'
$launchers = @{
    Core = Join-Path $PSScriptRoot 'Start-AIStationNative.ps1'
    Media = Join-Path $PSScriptRoot 'Start-AIStationNativeComfy.ps1'
}
$defaultRoot = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'AIStation')).TrimEnd('\')
$taskSuffix = ''
if ($InstallRoot.TrimEnd('\') -ne $defaultRoot) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $identity = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($InstallRoot.TrimEnd('\').ToLowerInvariant()))).Replace('-','')
        $taskSuffix = ' ' + $identity.Substring(0,12)
    } finally { $hash.Dispose() }
}
$taskNames = @{ Core = "AI Station Native Core$taskSuffix"; Media = "AI Station Native Media$taskSuffix" }
$selection = if ($Service -eq 'All') { @('Core','Media') } else { @($Service) }

function Get-LocalPath([string]$Path, [string]$Kind) {
    if ($Path -notmatch '^[a-zA-Z]:[\\/]') { throw 'Supply a path on a local Windows drive.' }
    $resolved = (Resolve-Path -LiteralPath $Path).ProviderPath
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($resolved))
    if ($drive.DriveType -ne [IO.DriveType]::Fixed -or !(Test-Path -LiteralPath $resolved -PathType $Kind)) {
        throw "Expected a fixed Windows drive and an existing $Kind at $Path"
    }
    $resolved
}

if ($Action -eq 'Configure') {
    $null = Get-LocalPath $InstallRoot 'Container'
    $scriptPath = Get-LocalPath $PSCommandPath 'Leaf'
    if (!$Model) {
        $existingModel = Join-Path $InstallRoot 'models/qwen38/qwen3.8-27b-ud-q4_k_m.gguf'
        if (Test-Path -LiteralPath $existingModel -PathType Leaf) { $Model = $existingModel }
    }
    if (!$ModelRoot) { $ModelRoot = Join-Path $InstallRoot 'models/comfyui' }
    [void][IO.Directory]::CreateDirectory($ModelRoot)
    $profile = @{
        Model = if ($Model) { Get-LocalPath $Model 'Leaf' } else { $null }
        ModelRoot = Get-LocalPath $ModelRoot 'Container'
        ModelName = $ModelName
        Projector = if ($Projector) { Get-LocalPath $Projector 'Leaf' } else { $null }
        AdditionalModelName = $AdditionalModelName
        VoicePort = $VoicePort
        ContextSize = $ContextSize
        Backend = $Backend
        GpuDevice = $GpuDevice
        GpuLayers = $GpuLayers
        AdaptiveStarter = [bool]$AdaptiveStarter
    }
    if ($EnableASR) {
        $profile.AsrModel = Get-LocalPath (Join-Path $InstallRoot 'models/asr/qwen3-asr-1.7b-q8_0.gguf') 'Leaf'
        $profile.AsrProjector = Get-LocalPath (Join-Path $InstallRoot 'models/asr/mmproj-qwen3-asr-1.7b-q8_0.gguf') 'Leaf'
    }
    foreach ($task in $taskNames.Values) {
        $existing = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
        if ($existing -and $existing.Description -ne 'Managed by AI Station Windows native launcher') {
            throw "The task name is already owned by a different application: $task"
        }
        if ($existing.State -eq 'Running') { throw "Stop $task before updating its configuration." }
    }
    [void][IO.Directory]::CreateDirectory($state)
    if (!(Test-Path -LiteralPath $secretPath -PathType Leaf)) {
        $bytes = [byte[]]::new(32)
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        $key = 'sk-' + [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+','-').Replace('/','_')
        ConvertTo-SecureString -String $key -AsPlainText -Force | ConvertFrom-SecureString |
            Set-Content -LiteralPath $secretPath -Encoding ASCII
        Remove-Variable key
    }
    $profile | ConvertTo-Json | Set-Content -LiteralPath $profilePath -Encoding UTF8
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
    foreach ($name in @('Core','Media')) {
        $arguments = "-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File `"$scriptPath`" -Action Run -Service $name -InstallRoot `"$InstallRoot`""
        $taskArguments = @{
            TaskName = $taskNames[$name]
            Action = New-AIStationTaskAction $InstallRoot $powershell $arguments $InstallRoot
            Principal = $principal
            Settings = $settings
            Description = 'Managed by AI Station Windows native launcher'
            Force = $true
        }
        if ($name -eq 'Core' -and !$NoSignIn) { $taskArguments.Trigger = New-ScheduledTaskTrigger -AtLogOn -User $user }
        Register-ScheduledTask @taskArguments | Out-Null
    }
    'AI Station Windows tasks configured.'
    return
}

if ($Action -eq 'Run') {
    if ($Service -eq 'All') { throw 'Run one supervisor per task.' }
    $profile = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json
    $ports = Get-AIStationNativePorts -InstallRoot $InstallRoot
    if ($Service -eq 'Media') {
        & $launchers.Media -InstallRoot $InstallRoot -ModelRoot (Get-LocalPath $profile.ModelRoot 'Container') -Port $ports.comfyui
        return
    }
    if (!$profile.Model) {
        'Select and activate a local chat model in AI Station to start the inference gateway.'
        return
    }
    $secure = (Get-Content -LiteralPath $secretPath -Raw).Trim() | ConvertTo-SecureString
    $env:AI_STATION_API_KEY = ([pscredential]::new('ai-station',$secure)).GetNetworkCredential().Password
    try {
        $arguments = @{
            InstallRoot = $InstallRoot
            Model = Get-LocalPath $profile.Model 'Leaf'
            ModelName = $profile.ModelName
            Projector = if ($profile.Projector) { Get-LocalPath $profile.Projector 'Leaf' } else { $null }
            VoicePort = if ($profile.VoicePort -and (Test-Path -LiteralPath (Join-Path $state 'ports.json'))) { $ports.voice } else { [int]$profile.VoicePort }
            Port = $ports.api
            LlamaPort = $ports.llama
            AsrPort = $ports.asr
            ContextSize = $profile.ContextSize
            TimeoutSeconds = 420
            Backend = if ($profile.AutomaticCapacity) { 'Auto' } elseif ($profile.Backend) { $profile.Backend } else { 'CPU' }
        }
        if ($profile.AdditionalModelName) { $arguments.AdditionalModelName = $profile.AdditionalModelName }
        . (Join-Path $PSScriptRoot 'native/ChatServingCapacity.ps1')
        if (Test-StationOnDemandMode $profile) {
            $arguments.OnDemandModels = $true
            $arguments.DiscoverChatModels = $true
        }
        if ($null -ne $profile.PrimaryRequests) { $arguments.PrimaryRequests = $profile.PrimaryRequests }
        if ($profile.GpuDevice) { $arguments.GpuDevice = $profile.GpuDevice }
        if ($profile.GpuLayers) { $arguments.GpuLayers = $profile.GpuLayers }
        if ($profile.ConcurrentModels) {
            $arguments.ConcurrentModels = @(
                foreach ($chatModel in $profile.ConcurrentModels) {
                    if ($chatModel.Port -in @($ports.Values) -or $chatModel.Port -eq ($ports.n8n+1)) {
                        throw 'A companion model port is now assigned to another service.'
                    }
                    [pscustomobject]@{
                        Path = Get-LocalPath $chatModel.Path 'Leaf'
                        Name = [string]$chatModel.Name
                        Port = [int]$chatModel.Port
                        ContextSize = [int]$chatModel.ContextSize
                        Backend = [string]$chatModel.Backend
                        GpuLayers = [int]$chatModel.GpuLayers
                        ParallelRequests = $chatModel.ParallelRequests
                    }
                }
            )
        }
        if ($profile.AsrModel -and $profile.AsrProjector) {
            $arguments.AsrModel = Get-LocalPath $profile.AsrModel 'Leaf'
            $arguments.AsrProjector = Get-LocalPath $profile.AsrProjector 'Leaf'
        }
        if ($profile.AdaptiveStarter) { $arguments.AdaptiveStarter = $true }
        & $launchers.Core @arguments
    } finally {
        Remove-Item Env:AI_STATION_API_KEY -ErrorAction SilentlyContinue
    }
    return
}

foreach ($name in $selection) {
    $task = Get-ScheduledTask -TaskName $taskNames[$name] -ErrorAction SilentlyContinue
    if (!$task -or $task.Description -ne 'Managed by AI Station Windows native launcher') {
        if ($Action -eq 'Status') {
            [pscustomobject]@{Service=$name; Task='Unconfigured'; Supervisor='Stopped'}
            continue
        }
        throw "Run Configure before managing $name."
    }
    switch ($Action) {
        'Start' { Start-ScheduledTask -InputObject $task }
        'Stop' { & $launchers[$name] -Action Stop -InstallRoot $InstallRoot }
        'Status' {
            $supervisor = & $launchers[$name] -Action Status -InstallRoot $InstallRoot
            [pscustomobject]@{Service=$name; Task=$task.State; Supervisor=$supervisor}
        }
    }
}
