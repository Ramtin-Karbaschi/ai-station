[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [string]$GooseConfigDirectory = (Join-Path $env:APPDATA 'Block/goose/config'),
    [string]$DesktopConfigPath,
    [switch]$IfSelected,
    [switch]$DeferWithoutModel,
    [switch]$SkipLiveDiscovery
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
$root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
if ($IfSelected) {
    $receiptPath = Join-Path $root 'state/windows/installed-components.json'
    if (!(Test-Path -LiteralPath $receiptPath -PathType Leaf)) { return }
    $receipt = Get-Content -LiteralPath $receiptPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (!($receipt.components | Where-Object { $_.id -eq 'berd' -and $_.status -eq 'installed' })) { return }
}
$berdDirectory = Join-Path $env:LOCALAPPDATA 'Berd'
$backend = Join-Path $berdDirectory 'goosed.exe'
if (!(Test-Path -LiteralPath $backend -PathType Leaf)) { throw 'Berd is not installed for this Windows user.' }
if (!$PSBoundParameters.ContainsKey('GooseConfigDirectory') -and !$DesktopConfigPath) {
    $DesktopConfigPath = Join-Path $berdDirectory 'runtime-config.json'
}

function Set-BerdConfigFile([string]$Path,[string]$Text) {
    if ([IO.File]::Exists($Path) -and [IO.File]::ReadAllText($Path) -ceq $Text) { return }
    $temporary = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary,$Text,[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary,$Path,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$Path) }
    } finally { [IO.File]::Delete($temporary) }
}
$profilePath = Join-Path $root 'state/windows/profile.json'
$profile = if (Test-Path -LiteralPath $profilePath -PathType Leaf) { Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json }
if (!$profile.ModelName -or !$profile.Model -or !(Test-Path -LiteralPath $profile.Model -PathType Leaf)) {
    if ($DeferWithoutModel) { return [pscustomobject]@{desktopConfigured=$false;deferred=$true} }
    throw 'Select an installed chat model in AI Station before configuring Berd.'
}
if (!(Test-Path -LiteralPath (Join-Path $root 'state/windows/api-key.dpapi') -PathType Leaf)) {
    if ($DeferWithoutModel) { return [pscustomobject]@{desktopConfigured=$false;deferred=$true} }
    throw 'The AI Station local gateway has not created its Windows credential.'
}
$credentialHelper = Join-Path $root 'install/windows/native/Read-BerdGatewayKey.ps1'
if (!(Test-Path -LiteralPath $credentialHelper -PathType Leaf)) { throw 'The Berd credential helper is missing from this installation.' }
$credentialLauncher = Join-Path $root 'install/windows/AIStationLauncher.exe'
if (!(Test-Path -LiteralPath $credentialLauncher -PathType Leaf)) { throw 'The console-free Berd authentication launcher is missing from this installation.' }

# Each Windows installation gets a distinct provider in Berd's bundled Goose.
$sha = [Security.Cryptography.SHA256]::Create()
try { $suffix = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant()))).Replace('-','').Substring(0,12).ToLowerInvariant() }
finally { $sha.Dispose() }
$providerId = "custom_ai_station_$suffix"
$directory = Join-Path $GooseConfigDirectory 'custom_providers'
[void][IO.Directory]::CreateDirectory($directory)
$path = Join-Path $directory "$providerId.json"
$port = (Get-AIStationNativePorts -InstallRoot $root).api
$description = 'AI Station managed Windows provider'
$apiBase = "http://127.0.0.1:$port/v1"

# The gateway is the source of truth for model aliases.  The profile is kept as
# a safe fallback because Berd may be configured while the core is still
# starting.  Non-chat helpers are intentionally excluded from Berd's picker.
$modelNames = @([string]$profile.ModelName)
$contextByAlias = @{}
$primaryContext = [int]$profile.ContextSize
if ($primaryContext -ge 1024) { $contextByAlias[[string]$profile.ModelName] = $primaryContext }
if ($profile.AdditionalModelName) { $modelNames += [string]$profile.AdditionalModelName }
if ($profile.AdditionalModelName -and $primaryContext -ge 1024) {
    $contextByAlias[[string]$profile.AdditionalModelName] = $primaryContext
}
foreach ($model in @($profile.ConcurrentModels)) {
    if ($model.Name) {
        $modelNames += [string]$model.Name
        if ([int]$model.ContextSize -ge 1024) { $contextByAlias[[string]$model.Name] = [int]$model.ContextSize }
    }
}
if (!$SkipLiveDiscovery) {
    try {
        $protected = (Get-Content -LiteralPath (Join-Path $root 'state/windows/api-key.dpapi') -Raw).Trim() | ConvertTo-SecureString
        $key = ([pscredential]::new('ai-station',$protected)).GetNetworkCredential().Password
        $response = Invoke-RestMethod -Uri "$apiBase/models" -Headers @{ Authorization = "Bearer $key" } -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 8
        foreach ($row in $response.data) {
            if ($row.id -and [int]$row.meta.n_ctx -ge 1024) { $contextByAlias[[string]$row.id] = [int]$row.meta.n_ctx }
        }
        $discovered = @($response.data | Where-Object {
            $_.id -and $_.type -notin @('audio_transcription','audio_speech','embedding','rerank') -and
            $_.id -notin @('Qwen3-ASR-1.7B','piper')
        } | ForEach-Object { [string]$_.id })
        if ($discovered) { $modelNames = $discovered }
    } catch {
        # Keep the verified profile model when the gateway is not ready yet.
    } finally {
        Remove-Variable key -ErrorAction SilentlyContinue
    }
}
$modelNames = @($modelNames | Where-Object { $_ } | Select-Object -Unique)
if (!$modelNames) { throw 'The native AI Station API returned no runnable chat models.' }
$provider = [ordered]@{
    name = $providerId
    engine = 'openai'
    display_name = 'AI Station Local'
    description = $description
    # Goose appends /chat/completions to an OpenAI provider base URL.
    base_url = $apiBase
    models = @(foreach ($alias in $modelNames) {
        $row = @{name=[string]$alias}
        if ($contextByAlias.ContainsKey($alias)) { $row.context_limit = $contextByAlias[$alias] }
        $row
    })
    supports_streaming = $true
    requires_auth = $true
    auth = [ordered]@{
        command = $credentialLauncher
        args = @('--berd-credential')
        refresh_interval = 3600
        timeout_seconds = 15
    }
}

if (Test-Path -LiteralPath $path -PathType Leaf) {
    $current = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    $knownAuth = $current.auth.args[-1] -ieq $credentialHelper -or
        ($current.auth.command -ieq $credentialLauncher -and $current.auth.args[-1] -ceq '--berd-credential')
    if ($current.description -cne $description -or !$knownAuth) {
        throw 'A different Berd provider already uses the AI Station provider ID.'
    }
}
$defaultsPath = Join-Path $GooseConfigDirectory 'config.yaml'
$content = if (Test-Path -LiteralPath $defaultsPath -PathType Leaf) { Get-Content -LiteralPath $defaultsPath -Raw } else { '' }
$selectedModel = $modelNames[0]
if ($content -match "(?m)^GOOSE_PROVIDER:\s*['`"]?$([regex]::Escape($providerId))['`"]?\s*$" -and
    $content -match '(?m)^GOOSE_MODEL:\s*(?<alias>[^\r\n]+)') {
    $candidate = $Matches.alias.Trim().Trim([char]34,[char]39)
    if ($candidate -cin $modelNames) { $selectedModel = $candidate }
}
$model = ConvertTo-Json -InputObject ([string]$selectedModel) -Compress
$lines = @($content -split "`r?`n" | Where-Object { $_ -notmatch '^\s*(GOOSE_PROVIDER|GOOSE_MODEL|active_provider):' })
$lines += "GOOSE_PROVIDER: $providerId"
$lines += "GOOSE_MODEL: $model"
$lines += "active_provider: $providerId"
$newDefaults = (($lines -join "`n").TrimEnd("`n") + "`n")

# The desktop app resolves its saved provider independently of Goose's defaults.
# Use Berd's bundled policy so reopening a chat also repairs a stale selection.
if ($DesktopConfigPath) {
    $desktop = Get-Content -LiteralPath $DesktopConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($desktop.schemaVersion -ne 1 -or !$desktop.goose -or !$desktop.goose.PSObject.Properties['modelProviders']) {
        throw 'This Berd runtime configuration format is unsupported.'
    }
    $existingProviders = @($desktop.goose.modelProviders | Where-Object { $null -ne $_ })
    if ($existingProviders | Where-Object { $_.id -eq $providerId -and $_.description -cne $description }) {
        throw 'A different desktop provider already uses the AI Station provider ID.'
    }
    $desktopProvider = [ordered]@{
        id=$providerId
        displayName='AI Station Local'
        description=$description
        setupMethod='local'
        group='default'
        modelInventoryMode='refreshable'
        models=@(foreach($row in $provider.models) {
            $item = [ordered]@{ id=$row.name; name=$row.name; recommended=($row.name -ceq $selectedModel) }
            if ($row.context_limit) { $item.contextLimit = $row.context_limit }
            $item
        })
    }
    $desktop.goose.modelProviders = @($desktopProvider) + @($existingProviders | Where-Object {
        $_.description -cne $description -or $_.id -notmatch '^custom_ai_station_[a-f0-9]{12}$'
    })
    $desktop.goose | Add-Member -NotePropertyName defaultModelProviderId -NotePropertyValue $providerId -Force
    $desktop.goose | Add-Member -NotePropertyName defaultModelId -NotePropertyValue $selectedModel -Force
}
Set-BerdConfigFile $path ($provider | ConvertTo-Json -Depth 8)
Set-BerdConfigFile $defaultsPath $newDefaults
if ($DesktopConfigPath) { Set-BerdConfigFile $DesktopConfigPath ($desktop | ConvertTo-Json -Depth 24) }
[pscustomobject]@{ provider = $providerId; model = $selectedModel; models = $modelNames; backend = $backend; path = $path; desktopConfigured=[bool]$DesktopConfigPath }
