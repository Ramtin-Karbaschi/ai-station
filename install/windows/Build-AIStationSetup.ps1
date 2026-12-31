[CmdletBinding()]
param(
    [ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$Version,
    [string]$OutputDirectory,
    [string]$Compiler,
    [ValidatePattern('^[A-Fa-f0-9]{40}$')][string]$SigningThumbprint,
    [uri]$TimestampServer
)

$ErrorActionPreference = 'Stop'
$repository = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
if (!$Version) {
    $Version = (Get-Content -LiteralPath (Join-Path $repository 'VERSION') -Raw -Encoding UTF8).Trim()
    if ($Version -notmatch '^\d+\.\d+\.\d+(\.\d+)?$') { throw 'VERSION must contain a numeric product version.' }
}
if (!$OutputDirectory) { $OutputDirectory = Join-Path $repository 'dist/windows' }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$requiredSources = @(
    'install/workstation-ports.json',
    'install/windows/AIStationSetup.iss',
    'install/windows/Install-AIStationWorkstation.ps1',
    'install/windows/AIStationControlCenter.ps1',
    'install/windows/AIStationLauncher.cs',
    'install/windows/setup/ServiceTransition.ps1',
    'install/windows/AIStationComfyHost.cs',
    'install/windows/Update-AIStationWindows.ps1',
    'install/windows/native/StationAbout.ps1',
    'install/windows/Configure-AIStationNativeBerd.ps1',
    'install/windows/Start-AIStationContinueTeam.ps1',
    'install/windows/native/StationContinueTeam.ps1',
    'install/windows/native/Read-BerdGatewayKey.ps1',
    'install/windows/native/SpeechPackages.ps1',
    'install/windows/native/ToolsWorkspace.ps1',
    'install/windows/native/GuideWorkspace.ps1',
    'install/windows/native/ChatServingCapacity.ps1',
    'install/windows/native/ChatRouter.ps1',
    'install/windows/Sync-AIStationChatCatalog.ps1',
    'install/windows/native/ChatCatalogGateway.py',
    'install/windows/Start-AIStationNativeOpenWebUI.ps1',
    'install/windows/native/ServeOpenWebUI.py',
    'install/windows/native/ModelCapacity.ps1',
    'install/windows/native/ModelRecommendations.ps1',
    'install/windows/native/GgufModelProfile.ps1',
    'install/windows/Start-AIStationWindows.ps1',
    'install/windows/Start-AIStationNativeVoice.ps1',
    'install/windows/native/Plan.ps1',
    'install/windows/native/Packages.ps1',
    'install/windows/native/Ports.ps1',
    'install/windows/native/TaskHost.ps1',
    'install/windows/native/InstallProgress.ps1',
    'install/windows/native/StationProcessJob.cs',
    'install/windows/native/MediaModelDefaults.json',
    'install/windows/native/comfy_extensions/comfy_station_assets/__init__.py',
    'install/windows/native/Components.json',
    'install/windows/AIStation.ico'
)
$missingSources = @($requiredSources | Where-Object { !(Test-Path -LiteralPath (Join-Path $repository $_) -PathType Leaf) })
if ($missingSources.Count) { throw "Setup source preflight failed. Missing: $($missingSources -join ', ')" }
if (!$Compiler) {
    $onPath = Get-Command ISCC.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($onPath) { $Compiler = $onPath.Source }
    else {
        $locations = @(
            (Join-Path $env:LOCALAPPDATA 'Programs/Inno Setup 6/ISCC.exe'),
            (Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Inno Setup 6/ISCC.exe')
        )
        $Compiler = $locations | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    }
}
if (!$Compiler -or !(Test-Path -LiteralPath $Compiler -PathType Leaf)) {
    throw 'Inno Setup 6 is required. Install JRSoftware.InnoSetup or supply -Compiler.'
}

$components = ConvertFrom-Json -InputObject (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'native/Components.json') -Raw)
foreach ($core in @('llama-cpp','litellm','comfyui')) {
    $spec = @($components | Where-Object id -eq $core)
    if ($spec.Count -ne 1 -or !$spec[0].required -or !$spec[0].available) {
        throw "Missing mandatory installable component $core."
    }
}
$unavailable = @($components | Where-Object { !$_.available } | ForEach-Object { $_.name }) -join ', '
if ($unavailable -match '["\r\n]') { throw 'Unavailable component labels contain an unsupported character.' }
$unavailable = $unavailable.Replace("'", "''")

$entries = foreach ($component in $components | Where-Object available) {
    if ($component.id -notmatch '^[a-z][a-z0-9-]*$' -or $component.name -match '["\r\n]') {
        throw "Invalid setup component $($component.id)."
    }
    $name = $component.id.Replace('-', '_')
    $line = 'Name: "{0}"; Description: "{1}"' -f $name, $component.name
    if ($component.required) { "$line; Types: daily development custom; Flags: fixed" }
    else {
        $presets = @($component.profiles | ForEach-Object { $_.ToLowerInvariant() } | Where-Object { $_ -in @('daily','development') })
        if ($presets.Count) { "$line; Types: $($presets -join ' ')" }
        else { $line }
    }
}

[void][IO.Directory]::CreateDirectory($OutputDirectory)
$include = Join-Path ([IO.Path]::GetTempPath()) ('aistation-components-' + [guid]::NewGuid().ToString('N') + '.iss')
$launcher = [IO.Path]::ChangeExtension($include,'.exe')
$comfyHost = [IO.Path]::ChangeExtension($include,'.comfy.exe')
$versionManifest = [IO.Path]::ChangeExtension($include,'.version')
[IO.File]::WriteAllText($versionManifest, "$Version" + [Environment]::NewLine, [Text.Encoding]::ASCII)
$versionComponent = [ordered]@{
    type='file'; name='VERSION'
    hashes=@(@{alg='SHA-256';content=(Get-FileHash -LiteralPath $versionManifest -Algorithm SHA256).Hash.ToLowerInvariant()})
    properties=@(@{name='ai-station:installer-mode';value='all'})
}
$launcherSources = [ordered]@{ AIStationLauncher=$launcher; AIStationComfyHost=$comfyHost }
$csharp = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
[IO.File]::WriteAllLines($include, [string[]]$entries, [Text.UTF8Encoding]::new($true))
try {
    $launcherFiles = foreach ($name in $launcherSources.Keys) {
        $path = $launcherSources[$name]
        $sources = @(Join-Path $PSScriptRoot "$name.cs")
        if ($name -eq 'AIStationLauncher') { $sources += Join-Path $PSScriptRoot 'native/StationProcessJob.cs' }
        & $csharp /nologo /target:winexe /optimize+ /reference:System.Windows.Forms.dll "/out:$path" `
            "/win32icon:$(Join-Path $PSScriptRoot 'AIStation.ico')" @sources
        if ($LASTEXITCODE -ne 0) { throw "The $name graphical launcher failed to compile." }
        [ordered]@{
            type='file'; name="install/windows/$name.exe"
            hashes=@(@{alg='SHA-256';content=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()})
            properties=@(@{name='ai-station:installer-mode';value='all'})
        }
    }
    & $Compiler "/O$OutputDirectory" "/DRepoRoot=$repository" "/DSetupVersion=$Version" `
        "/DComponentInclude=$include" "/DVersionManifest=$versionManifest" "/DLauncherPath=$launcher" "/DComfyHostPath=$comfyHost" "/DUnavailableTools=$unavailable" (Join-Path $PSScriptRoot 'AIStationSetup.iss')
    if ($LASTEXITCODE -ne 0) { throw "The AI Station setup build failed with exit code $LASTEXITCODE." }
} finally {
    Remove-Item -LiteralPath $include,$launcher,$comfyHost,$versionManifest -ErrorAction SilentlyContinue
}

$setup = Get-Item -LiteralPath (Join-Path $OutputDirectory 'AIStation-Setup.exe')
$minimumSetupBytes = 100KB
if ($setup.Length -lt $minimumSetupBytes) { throw "Compiled setup is unexpectedly small ($($setup.Length) bytes)." }
if ($SigningThumbprint -or $TimestampServer) {
    if (!$SigningThumbprint -or !$TimestampServer -or !$TimestampServer.IsAbsoluteUri -or
        $TimestampServer.Scheme -ne 'https' -or $TimestampServer.UserInfo) {
        throw 'Provide a code-signing certificate thumbprint and an HTTPS timestamp server.'
    }
    $certificate = Get-ChildItem Cert:/CurrentUser/My,Cert:/LocalMachine/My -CodeSigningCert |
        Where-Object { $_.Thumbprint -eq $SigningThumbprint -and $_.HasPrivateKey } |
        Select-Object -First 1
    if (!$certificate -or $certificate.Subject -eq $certificate.Issuer -or $certificate.NotAfter -le (Get-Date)) {
        throw 'An approved, certificate-authority-issued code-signing certificate with a private key is required.'
    }
    $signature = Set-AuthenticodeSignature -LiteralPath $setup.FullName -Certificate $certificate -HashAlgorithm SHA256 -TimestampServer $TimestampServer.AbsoluteUri
    if ($signature.Status -ne 'Valid' -or !$signature.TimeStamperCertificate) {
        throw 'Windows did not validate the signed installer and its timestamp.'
    }
}
$hash = (Get-FileHash -LiteralPath $setup.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText("$($setup.FullName).sha256", "$hash  $($setup.Name)$([Environment]::NewLine)", [Text.Encoding]::ASCII)

# List installer payload files, including the files only copied in fresh setup.
$sources = Join-Path $PSScriptRoot 'AIStationSetup.iss'
$bomFiles = @(foreach ($line in Get-Content -LiteralPath $sources) {
    if ($line -notmatch '^Source: "\{#RepoRoot\}\\([^"]+)"(.*)$') { continue }
    $relative = $Matches[1]
    $settings = $Matches[2]
    $folder = Join-Path $repository (Split-Path -Parent $relative)
    $options = @{
        LiteralPath=$folder
        Filter=(Split-Path -Leaf $relative)
        File=$true
        Recurse=($settings -match '\brecursesubdirs\b')
    }
    $mode = if ($settings -match '\bWantsProvisioning\b') { 'new-install' } else { 'all' }
    foreach ($file in Get-ChildItem @options) {
        if ($file.FullName -match '(?:^|[\\/])__pycache__(?:[\\/]|$)' -or $file.Extension -ieq '.pyc' -or
            ($file.Extension -ieq '.ttf' -and $settings -match 'Excludes:')) { continue }
        $filePath = $file.FullName.Substring($repository.Length + 1).Replace('\','/')
        [ordered]@{
            type='file'
            name=$filePath
            hashes=@(@{alg='SHA-256';content=(Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant()})
            properties=@(@{name='ai-station:installer-mode';value=$mode})
        }
    }
})
$bomFiles += @($launcherFiles) + @($versionComponent)
if (!$bomFiles.Count) { throw 'No payload files were listed for the installer bill of materials.' }
$bom = [ordered]@{
    bomFormat='CycloneDX'
    specVersion='1.6'
    serialNumber=('urn:uuid:' + [guid]::NewGuid().ToString())
    version=1
    metadata=@{component=@{type='application'; name='AI Station Windows Setup'; version=$Version;
        hashes=@(@{alg='SHA-256';content=$hash})}}
    components=@($bomFiles | Sort-Object { $_.name })
}
$bomPath = Join-Path $OutputDirectory 'AIStation-Setup.cdx.json'
[IO.File]::WriteAllText($bomPath,($bom | ConvertTo-Json -Depth 12),[Text.UTF8Encoding]::new($false))
[pscustomobject]@{ Path=$setup.FullName; Bytes=$setup.Length; SHA256=$hash; Version=$Version; SourcePreflight='passed'; SBOM=$bomPath }
