[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Check', 'Prepare', 'Apply', 'PrepareManagedSetup', 'BeginSetup', 'CompleteSetup', 'RollbackSetup')]
    [string]$Action,
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot,
    [ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')]
    [string]$CurrentVersion,
    [switch]$UseCache,
    [int]$ParentPid,
    [string]$SetupPath,
    [string]$ReleaseVersion,
    [ValidatePattern('^[0-9a-fA-F]{64}$')]
    [string]$Sha256
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$repo = 'Ramtin-Karbaschi/ai-station'
$latestReleaseApi = "https://api.github.com/repos/$repo/releases/latest"
$assetName = 'AIStation-Setup.exe'
$maxSetupBytes = 500MB
$downloadTimeoutSeconds = 180

function Write-Result {
    param([bool]$Ok, [string]$Status, [string]$Version = '', [string]$Path = '', [string]$Hash = '', [string]$Message = '')
    [pscustomobject]@{
        ok = $Ok
        status = $Status
        version = $Version
        setupPath = $Path
        sha256 = $Hash
        message = $Message
    } | ConvertTo-Json -Compress
}

function Fail-Json {
    param([string]$Message)
    Write-Output (Write-Result $false 'unavailable' '' '' '' $Message)
    exit 1
}

function Save-UpdateJson {
    param([string]$Json, [string]$Destination)
    Assert-NotReparse $Destination
    $temp = "$Destination.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temp, $Json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Destination)) { [IO.File]::Replace($temp,$Destination,[NullString]::Value) }
        else { [IO.File]::Move($temp,$Destination) }
    } finally { [IO.File]::Delete($temp) }
}

function Get-FullPath {
    param([string]$Path)
    [IO.Path]::GetFullPath($Path)
}

function Convert-Version {
    param([string]$Version)
    $parsed = [Version]$Version
    [Version]::new($parsed.Major,$parsed.Minor,$parsed.Build,[Math]::Max(0,$parsed.Revision))
}

function Get-ProductVersion {
    param([string]$Path)
    $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
    $product = ([string]$info.ProductVersion).Trim()
    if ($product -notmatch '^\d+\.\d+\.\d+(\.\d+)?$') {
        throw 'Installer ProductVersion is missing or not numeric.'
    }
    $product
}

function Test-Installer {
    param([string]$Path, [string]$ExpectedVersion, [string]$ExpectedHash)
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { throw 'Staged installer does not exist.' }
    $item = Get-Item -LiteralPath $Path
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -le 0 -or $item.Length -gt $maxSetupBytes) {
        throw 'The staged installer must be a regular file within the permitted size.'
    }
    $hasher = [Security.Cryptography.SHA256]::Create()
    try {
        $inputFile = [IO.File]::OpenRead($Path)
        try { $actualHash = [BitConverter]::ToString($hasher.ComputeHash($inputFile)).Replace('-','').ToLowerInvariant() }
        finally { $inputFile.Dispose() }
    } finally { $hasher.Dispose() }
    if ($actualHash -ne $ExpectedHash.ToLowerInvariant()) { throw 'Installer SHA-256 does not match the release digest.' }
    $product = Get-ProductVersion $Path
    if ((Convert-Version $product) -ne (Convert-Version $ExpectedVersion)) {
        throw "Installer ProductVersion '$product' does not match release version '$ExpectedVersion'."
    }
    return $actualHash
}

function Get-PublishedRelease {
    param([string]$ETag)
    $headers = @{ Accept = 'application/vnd.github+json' }
    if ($ETag) { $headers['If-None-Match'] = $ETag }
    try {
        $response = Invoke-WebRequest -UseBasicParsing -Uri $latestReleaseApi -Headers $headers -UserAgent 'AI-Station-Windows-Updater' -MaximumRedirection 0 -TimeoutSec 15
        if ($ETag -and [int]$response.StatusCode -eq 304) { return @{ Unchanged = $true } }
        if ([int]$response.StatusCode -ne 200) { throw 'Unexpected release API response.' }
        return @{ Release = ($response.Content | ConvertFrom-Json); ETag = [string]($response.Headers['ETag'] | Select-Object -First 1) }
    } catch {
        if ($ETag -and [int]$_.Exception.Response.StatusCode -eq 304) { return @{ Unchanged = $true } }
        throw 'The release check could not reach GitHub. Check the internet connection and try again.'
    }
}

function Get-WindowsReleaseAsset {
    param($Release)
    if (!$Release -or $Release.draft -or $Release.prerelease -or
        $Release.tag_name -notmatch '^v?(\d+\.\d+\.\d+(\.\d+)?)$') { return }
    $version = $Matches[1]
    $asset = $Release.assets | Where-Object { $_.name -ceq $assetName } | Select-Object -First 1
    $assetUrl = "https://github.com/$repo/releases/download/$($Release.tag_name)/$assetName"
    if (!$asset -or $asset.state -ne 'uploaded' -or $asset.size -le 0 -or $asset.size -gt $maxSetupBytes -or
        $asset.digest -notmatch '^sha256:[0-9a-fA-F]{64}$' -or $asset.browser_download_url -cne $assetUrl) { return }
    [pscustomobject]@{ Version = $version; Asset = $asset }
}

function Get-UpdateNotice {
    param([string]$NoticePath)
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $saved = $null
    Assert-NotReparse $NoticePath
    if ([IO.File]::Exists($NoticePath) -and [IO.FileInfo]::new($NoticePath).Length -lt 4096) {
        try {
            $saved = Get-Content -LiteralPath $NoticePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $checkedAt = 0L
            if (![long]::TryParse([string]$saved.checkedAt,[ref]$checkedAt) -or $checkedAt -le 0 -or
                $saved.installedVersion -ne $CurrentVersion -or $saved.status -notin @('current','available','unavailable') -or
                $saved.version -notmatch '^\d+\.\d+\.\d+(\.\d+)?$' -or $checkedAt -gt $now) { $saved = $null }
        } catch { $saved = $null }
    }
    if ($UseCache -and $saved -and ($now - [long]$saved.checkedAt) -lt 86400) { return $saved }

    $etag = ''
    if ($saved.etag -match '^(W/)?"[^\x00-\x20"]{1,200}"$') { $etag = $saved.etag }
    $reply = Get-PublishedRelease $etag
    if ($reply.Unchanged) {
        $saved.checkedAt = $now
        return $saved
    }

    $candidate = Get-WindowsReleaseAsset $reply.Release
    $notice = [pscustomobject]@{
        ok = $true
        checkedAt = $now
        installedVersion = $CurrentVersion
        etag = $reply.ETag
        status = 'unavailable'
        version = $CurrentVersion
        message = 'No verified Windows installer is available on the stable release.'
    }
    if ($candidate) {
        if ((Convert-Version $candidate.Version) -gt (Convert-Version $CurrentVersion)) {
            $notice.status = 'available'
            $notice.version = $candidate.Version
            $notice.message = "AI Station $($candidate.Version) is available to download and install."
        } else {
            $notice.status = 'current'
            $notice.message = 'No newer stable Windows release is available.'
        }
    }
    return $notice
}

function Test-AssetUri {
    param([string]$Uri)
    $parsed = [Uri]$Uri
    if ($parsed.Scheme -ne 'https' -or !$parsed.IsDefaultPort -or $parsed.UserInfo) { return $false }
    if ($parsed.Host -notin @('github.com', 'release-assets.githubusercontent.com', 'objects.githubusercontent.com')) { return $false }
    if ($parsed.Host -eq 'github.com' -and $parsed.AbsolutePath -notmatch '^/Ramtin-Karbaschi/ai-station/releases/download/[^/]+/AIStation-Setup\.exe$') { return $false }
    return $true
}

function Get-StationRegistrationPath {
    'Software\Microsoft\Windows\CurrentVersion\Uninstall\{5DF4D0F8-66CB-464E-BE51-948CA5E48731}_is1'
}

function Assert-RegistrationOwner($Key,[string]$Root) {
    $location = [string]$Key.GetValue('InstallLocation')
    if (!$location -or (Get-FullPath $location).TrimEnd('\') -ine $Root.TrimEnd('\') -or $Key.SubKeyCount -ne 0) {
        throw 'The Windows installer registration belongs to another installation or contains unexpected subkeys.'
    }
}

function Read-StationRegistration([string]$Root) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey((Get-StationRegistrationPath))
    if (!$key) { return @{ Present=$false; Values=@() } }
    try {
        Assert-RegistrationOwner $key $Root
        $values = @(foreach ($name in $key.GetValueNames()) {
            $kind = $key.GetValueKind($name)
            $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($kind -eq 'Binary') { $value = [Convert]::ToBase64String($value) }
            if ($kind -eq 'QWord') { $value = [string]$value }
            [pscustomobject]@{ Name=$name; Kind=[string]$kind; Value=$value }
        })
        @{ Present=$true; Values=$values }
    } finally { $key.Dispose() }
}

function Restore-StationRegistration([string]$Root,$Snapshot) {
    $path = Get-StationRegistrationPath
    $registry = [Microsoft.Win32.Registry]::CurrentUser
    $key = $registry.OpenSubKey($path,$true)
    try {
        if ($key) { Assert-RegistrationOwner $key $Root }
        if (!$Snapshot.Present) {
            if ($key) {
                $key.Dispose()
                $key = $null
                $registry.DeleteSubKey($path,$false)
            }
            return
        }
        if (!$key) { $key = $registry.CreateSubKey($path) }
        foreach ($name in $key.GetValueNames()) {
            if ($name -notin $Snapshot.Values.Name) { $key.DeleteValue($name,$false) }
        }
        foreach ($entry in $Snapshot.Values) {
            $kind = [Microsoft.Win32.RegistryValueKind]$entry.Kind
            $value = switch ($kind) {
                'Binary' { ,([Convert]::FromBase64String([string]$entry.Value)) }
                'MultiString' { ,([string[]]$entry.Value) }
                'QWord' { [long]$entry.Value }
                'DWord' { [int]$entry.Value }
                'String' { [string]$entry.Value }
                'ExpandString' { [string]$entry.Value }
                default { throw 'The installer registration snapshot contains an unsupported value type.' }
            }
            $key.SetValue($entry.Name,$value,$kind)
        }
    } finally { if ($key) { $key.Dispose() } }
}

function Get-ManagedConfigurationPaths {
    'state/windows/profile.json'
    'state/windows/ports.json'
    'state/windows/control-center-profiles.json'
    'state/windows/installed-components.json'
}

function Get-StationUninstallerPaths([string]$Root) {
    Get-ChildItem -LiteralPath $Root -File -Filter 'unins*' |
        Where-Object { $_.Name -match '^unins\d{3,}\.(exe|dat|msg)$' } | ForEach-Object Name
}

function Get-ManagedRollbackRoots {
    # Application files shipped by Setup. The bounded configuration list and
    # installer registration are captured separately.
    @(
        'install/windows',
        'install/workstation-ports.json',
        'config/clients/comfyui/workflows',
        'config/clients/comfyui/manifest.json',
        'config/model-manifest.json',
        'scripts/windows_native_voice.py',
        'docs/windows/WORKSTATION_GUIDES.md',
        'VERSION',
        'LICENSE',
        'NOTICE.md',
        'THIRD_PARTY_NOTICES.md'
    )
}

function Assert-RollbackPath {
    param([string]$Root, [string]$Path)
    $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $fullPath = [IO.Path]::GetFullPath($Path)
    if (!$fullPath.StartsWith($fullRoot, [StringComparison]::OrdinalIgnoreCase)) { throw "Rollback path escaped the install root: root=$fullRoot path=$fullPath" }
    $relative = $fullPath.Substring($fullRoot.Length).Replace('\','/')
    if ($relative -match '^(?i)(state|downloads|models)(?:/|$)' -and $relative -notin (Get-ManagedConfigurationPaths)) {
        throw 'Rollback cannot touch user state or model paths.'
    }
    $parent = [IO.Path]::GetDirectoryName($fullPath)
    while ($parent -and $parent.StartsWith($fullRoot.TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase)) {
        Assert-NotReparse $parent
        if ($parent -eq $fullRoot.TrimEnd('\')) { break }
        $parent = [IO.Path]::GetDirectoryName($parent)
    }
    $fullPath
}

function Assert-NotReparse([string]$Path,[switch]$Tree) {
    if (!(Test-Path -LiteralPath $Path)) { return }
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count) {
        $current = $pending.Pop()
        $kind = [IO.File]::GetAttributes($current)
        if ($kind -band [IO.FileAttributes]::ReparsePoint) { throw "Rollback refused a reparse target: $current" }
        if ($Tree -and ($kind -band [IO.FileAttributes]::Directory)) {
            foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($current)) { $pending.Push($child) }
        }
    }
}

function Get-StationShortcutPaths {
    @{
        'desktop.lnk' = Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'AI Station.lnk'
        'startmenu.lnk' = Join-Path ([Environment]::GetFolderPath('Programs')) 'AI Station/AI Station.lnk'
    }
}

function New-RollbackSnapshot {
    param([string]$Root, [string]$UpdatesPath)
    $snapshot = Join-Path $UpdatesPath ('rollback.' + [guid]::NewGuid().ToString('N'))
    $payload = Join-Path $snapshot 'files'
    [IO.Directory]::CreateDirectory($payload) | Out-Null
    $registration = Read-StationRegistration $Root
    Save-UpdateJson ($registration | ConvertTo-Json -Depth 8 -Compress) (Join-Path $snapshot 'registration.json')
    $records = @()
    $paths = @(Get-ManagedRollbackRoots) + @(Get-ManagedConfigurationPaths) + @(Get-StationUninstallerPaths $Root)
    foreach ($relative in $paths) {
        $source = Assert-RollbackPath $Root (Join-Path $Root ($relative -replace '/', '\\'))
        Assert-NotReparse $source -Tree
        if (!(Test-Path -LiteralPath $source)) { continue }
        $destination = Join-Path $payload ($relative -replace '/', '\\')
        if (Test-Path -LiteralPath $source -PathType Container) {
            [IO.Directory]::CreateDirectory($destination) | Out-Null
            Get-ChildItem -LiteralPath $source -Force | Copy-Item -Destination $destination -Recurse -Force -ErrorAction Stop | Out-Null
            $kind = 'directory'
        } else {
            [IO.Directory]::CreateDirectory((Split-Path -Parent $destination)) | Out-Null
            Copy-Item -LiteralPath $source -Destination $destination -Force | Out-Null
            $kind = 'file'
        }
        $records += [pscustomobject]@{ relative = $relative; kind = $kind }
    }
    $shortcuts = Get-StationShortcutPaths
    foreach ($name in $shortcuts.Keys) {
        $shortcut = $shortcuts[$name]
        Assert-NotReparse $shortcut
        if (Test-Path -LiteralPath $shortcut -PathType Leaf) {
            Copy-Item -LiteralPath $shortcut -Destination (Join-Path $snapshot $name) -Force | Out-Null
            $records += [pscustomobject]@{ relative = $name; kind = 'shortcut'; original = $shortcut }
        }
    }
    $records | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $snapshot 'manifest.json') -Encoding UTF8
    return $snapshot
}

function Restore-RollbackFile([string]$Source,[string]$Target) {
    if (Test-Path -LiteralPath $Target -PathType Leaf) {
        $before = Get-Item -LiteralPath $Source
        $after = Get-Item -LiteralPath $Target
        # A service can still hold a handle on an unchanged executable.
        if ($before.Length -eq $after.Length -and
            (Get-FileHash -LiteralPath $Source).Hash -eq (Get-FileHash -LiteralPath $Target).Hash) { return }
    }
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Target)) | Out-Null
    Copy-Item -LiteralPath $Source -Destination $Target -Force
}

function Restore-RollbackDirectory([string]$Source,[string]$Target) {
    [IO.Directory]::CreateDirectory($Target) | Out-Null
    foreach ($item in Get-ChildItem -LiteralPath $Target -Force) {
        $previous = Join-Path $Source $item.Name
        if (!(Test-Path -LiteralPath $previous) -or
            (Test-Path -LiteralPath $previous -PathType Container) -ne $item.PSIsContainer) {
            Remove-Item -LiteralPath $item.FullName -Recurse -Force
        }
    }
    foreach ($item in Get-ChildItem -LiteralPath $Source -Force) {
        $destination = Join-Path $Target $item.Name
        if ($item.PSIsContainer) { Restore-RollbackDirectory $item.FullName $destination }
        else { Restore-RollbackFile $item.FullName $destination }
    }
}

function Restore-RollbackSnapshot {
    param([string]$Root, [string]$Snapshot)
    $manifestPath = Join-Path $Snapshot 'manifest.json'
    if (!(Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'Rollback snapshot manifest is missing.' }
    Assert-NotReparse $Snapshot -Tree
    $records = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $managed = @(Get-ManagedRollbackRoots) + @(Get-ManagedConfigurationPaths) + @(Get-StationUninstallerPaths $Root)
    $registration = Get-Content -LiteralPath (Join-Path $Snapshot 'registration.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($record in $records | Where-Object { $_.kind -eq 'directory' -or $_.kind -eq 'file' }) {
        if ($record.relative -notin $managed -and $record.relative -notmatch '^unins\d{3,}\.(exe|dat|msg)$') {
            throw 'Rollback contains an unexpected application path.'
        }
        $target = Assert-RollbackPath $Root (Join-Path $Root ($record.relative -replace '/', '\\'))
        Assert-NotReparse $target -Tree
        $source = Join-Path (Join-Path $Snapshot 'files') $record.relative
        if ($record.kind -eq 'directory') { Restore-RollbackDirectory $source $target }
        else { Restore-RollbackFile $source $target }
    }
    $shortcuts = Get-StationShortcutPaths
    foreach ($shortcut in $shortcuts.Values) {
        Assert-NotReparse $shortcut
        if (Test-Path -LiteralPath $shortcut) { Remove-Item -LiteralPath $shortcut -Force }
    }
    foreach ($record in $records | Where-Object { $_.kind -eq 'shortcut' }) {
        if ($shortcuts[$record.relative] -ne $record.original) { throw 'Rollback shortcut target was not an approved path.' }
        [IO.Directory]::CreateDirectory((Split-Path -Parent $record.original)) | Out-Null
        Copy-Item -LiteralPath (Join-Path $Snapshot $record.relative) -Destination $record.original -Force | Out-Null
    }
    # Setup may have introduced files that were not in the snapshot. Remove
    # only managed roots, never the install root or any user-data directory.
    foreach ($relative in $managed) {
        if ($records.relative -contains $relative) { continue }
        $target = Assert-RollbackPath $Root (Join-Path $Root ($relative -replace '/', '\\'))
        Assert-NotReparse $target -Tree
        if (Test-Path -LiteralPath $target) {
            if ((Get-Item -LiteralPath $target -Force).PSIsContainer) { Remove-Item -LiteralPath $target -Recurse -Force }
            else { Remove-Item -LiteralPath $target -Force }
        }
    }
    Restore-StationRegistration $Root $registration
}

function Test-InstalledStartup {
    param([string]$Root, [string]$Version)
    $control = Join-Path $Root 'install/windows/AIStationControlCenter.ps1'
    if (!(Test-Path -LiteralPath $control -PathType Leaf)) { throw 'Updated control center is missing.' }
    $powershell = Join-Path $env:WINDIR 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $powershell
    $info.Arguments = '-NoProfile -STA -ExecutionPolicy RemoteSigned -NonInteractive -File "' + $control + '" -InstallRoot "' + $Root + '" -AppVersion "' + $Version + '" -StartupCheck'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.EnvironmentVariables.Remove('PSModulePath')
    $check = [Diagnostics.Process]::Start($info)
    try {
        $output = $check.StandardOutput.ReadToEndAsync()
        $errors = $check.StandardError.ReadToEndAsync()
        if (!$check.WaitForExit(30000)) {
            try { $check.Kill() } catch {}
            throw 'Updated AI Station startup check timed out after 30 seconds.'
        }
        if ($check.ExitCode -ne 0) {
            throw "Updated AI Station startup check exited with code $($check.ExitCode). $($errors.GetAwaiter().GetResult().Trim())"
        }
        $receipt = $output.GetAwaiter().GetResult() | ConvertFrom-Json
        if (!$receipt.ok -or (Convert-Version $receipt.version) -ne (Convert-Version $Version)) {
            throw 'The updated application did not return a valid startup receipt.'
        }
    } finally {
        $check.Dispose()
    }
}

function Start-InstalledControlCenter([string]$Root,[string]$Version) {
    $control = Join-Path $Root 'install/windows/AIStationControlCenter.ps1'
    if (!(Test-Path -LiteralPath $control -PathType Leaf)) { throw 'The control center is missing.' }
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
    $info.Arguments = '-NoProfile -STA -ExecutionPolicy RemoteSigned -File "' + $control + '" -InstallRoot "' + $Root.TrimEnd('\') + '" -AppVersion "' + $Version + '"'
    $info.WorkingDirectory = $Root
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.EnvironmentVariables.Remove('PSModulePath')
    $process = [Diagnostics.Process]::Start($info)
    try {
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        do {
            if ($process.WaitForExit(250)) { throw "The control center exited with code $($process.ExitCode)." }
            $process.Refresh()
            if ($process.MainWindowHandle -ne [IntPtr]::Zero -and $process.MainWindowTitle -eq 'AI Station') { return }
        } while ([DateTime]::UtcNow -lt $deadline)
        throw 'The control center did not show its window within 30 seconds.'
    } finally { $process.Dispose() }
}

function Get-UpgradeServiceHelper {
    $helper = Join-Path $PSScriptRoot 'setup/ServiceTransition.ps1'
    if (!(Test-Path -LiteralPath $helper -PathType Leaf)) { $helper = Join-Path $PSScriptRoot 'ServiceTransition.ps1' }
    $helper
}

function Invoke-UpgradeServices([string]$Root,[string]$Snapshot,[string]$Operation) {
    Assert-NotReparse $Snapshot
    $helper = Join-Path $Snapshot 'ServiceTransition.ps1'
    Assert-NotReparse $helper
    & $helper -Action $Operation -InstallRoot $Root -ReceiptPath (Join-Path $Snapshot 'services.json') -KeepReceipt
}

function Read-UpgradeSnapshot([string]$Updates) {
    $path = Join-Path $Updates 'pending.json'
    Assert-NotReparse $path
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $pending = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($pending.snapshot -notmatch '^rollback\.[a-f0-9]{32}$') { throw 'Invalid Windows upgrade recovery journal.' }
    Join-Path $Updates $pending.snapshot
}

function Begin-StationUpgrade([string]$Root,[string]$Updates) {
    $snapshot = New-RollbackSnapshot $Root $Updates
    Copy-Item -LiteralPath (Get-UpgradeServiceHelper) -Destination (Join-Path $snapshot 'ServiceTransition.ps1')
    $json = @{snapshot=(Split-Path -Leaf $snapshot)} | ConvertTo-Json -Compress
    Save-UpdateJson $json (Join-Path $Updates 'pending.json')
    $snapshot
}

function Finish-StationUpgrade([string]$Updates,[string]$Snapshot) {
    $fullSnapshot = Get-FullPath $Snapshot
    if ((Split-Path -Parent $fullSnapshot) -ine (Get-FullPath $Updates) -or
        (Split-Path -Leaf $fullSnapshot) -notmatch '^rollback\.[a-f0-9]{32}$') { throw 'Unexpected backup path.' }
    Assert-NotReparse $fullSnapshot -Tree
    $pending = Read-UpgradeSnapshot $Updates
    if (!$pending -or (Get-FullPath $pending) -ine $fullSnapshot) {
        throw 'The recovery journal does not match the completed upgrade.'
    }
    # Commit recovery before removing backup files so interruption cannot leave
    # an active journal pointing to a partially deleted backup.
    [IO.File]::Delete((Join-Path $Updates 'pending.json'))
    try { Remove-Item -LiteralPath $fullSnapshot -Recurse -Force -ErrorAction Stop }
    catch { [Console]::Error.WriteLine('Could not remove the completed upgrade backup. ' + $_.Exception.Message) }
}

function Undo-StationUpgrade([string]$Root,[string]$Updates,[string]$Snapshot) {
    if (Test-Path -LiteralPath (Join-Path $Snapshot 'services.json') -PathType Leaf) {
        try { Invoke-UpgradeServices $Root $Snapshot Suspend }
        catch {
            # Restore application code even if the candidate manager could not
            # stop its services. The restored manager validates the receipt.
            [Console]::Error.WriteLine($_.Exception.Message)
        }
    }
    Restore-RollbackSnapshot $Root $Snapshot
    Invoke-UpgradeServices $Root $Snapshot Resume
    Finish-StationUpgrade $Updates $Snapshot
}

function Download-Asset {
    param([string]$Uri, [string]$Destination)
    Add-Type -AssemblyName System.Net.Http
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $lease = [Threading.CancellationTokenSource]::new($downloadTimeoutSeconds * 1000)
    try {
        for ($hop=0; $hop -lt 5; $hop++) {
            if (!(Test-AssetUri $Uri)) { throw 'Rejected installer download URL.' }
            $response = $client.GetAsync([Uri]$Uri,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$lease.Token).GetAwaiter().GetResult()
            try {
                if ([int]$response.StatusCode -in @(301,302,303,307,308)) {
                    $Uri = [string]$response.Headers.Location
                    continue
                }
                if ([int]$response.StatusCode -ne 200) { throw "Installer download returned HTTP $([int]$response.StatusCode)." }
                if ($response.Content.Headers.ContentLength -gt $maxSetupBytes) { throw 'Installer exceeds the permitted download size.' }
                $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                $file = [IO.File]::Open($Destination,'CreateNew','Write','None')
                try {
                    $buffer = New-Object byte[] (1024 * 1024)
                    $total = 0L
                    while (($read = $stream.ReadAsync($buffer,0,$buffer.Length,$lease.Token).GetAwaiter().GetResult()) -gt 0) {
                        $total += $read
                        if ($total -gt $maxSetupBytes) { throw 'Installer exceeds the permitted download size.' }
                        $file.Write($buffer,0,$read)
                    }
                } finally { $file.Dispose(); $stream.Dispose() }
                return
            } finally { $response.Dispose() }
        }
        throw 'Too many redirects while downloading the installer.'
    } finally { $lease.Dispose(); $client.Dispose() }
}

try {
    $canReopen = $false
    $resultDirectoryReady = $false
    $rollbackPath = $null
    $InstallRoot = Get-FullPath $InstallRoot
    $updates = Join-Path $InstallRoot 'state/windows/updates'
    $control = Join-Path $InstallRoot 'install/windows/AIStationControlCenter.ps1'
    if (!(Test-Path -LiteralPath $control -PathType Leaf)) { throw 'The Windows installation was not found.' }
    foreach ($directory in @($InstallRoot,(Join-Path $InstallRoot 'state'),(Join-Path $InstallRoot 'state/windows'),$updates)) {
        if ([IO.Directory]::Exists($directory) -and ([IO.File]::GetAttributes($directory) -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'The updater cannot use a redirected state folder.'
        }
    }
    [IO.Directory]::CreateDirectory($updates) | Out-Null
    $resultDirectoryReady = $true
    $lockPath = Join-Path $updates 'update.lock'
    if ([IO.File]::Exists($lockPath) -and ([IO.File]::GetAttributes($lockPath) -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Invalid updater lock file.'
    }

    if ($Action -eq 'PrepareManagedSetup') {
        # The parent updater owns the transaction and reuses this helper on
        # success and rollback. Setup can extend an older service receipt here.
        $pending = Read-UpgradeSnapshot $updates
        if (!$pending) { throw 'The managed update is missing its recovery journal.' }
        Assert-NotReparse $pending
        $receiptPath = Join-Path $pending 'services.json'
        $helper = Join-Path $pending 'ServiceTransition.ps1'
        Assert-NotReparse $receiptPath
        Assert-NotReparse $helper
        $receipt = Get-Content -LiteralPath $receiptPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if (!$receipt.PSObject.Properties['taskHosts']) {
            $nextHelper = "$helper.$([guid]::NewGuid().ToString('N')).tmp"
            try {
                Copy-Item -LiteralPath (Get-UpgradeServiceHelper) -Destination $nextHelper
                [IO.File]::Replace($nextHelper, $helper, [NullString]::Value)
            } finally { [IO.File]::Delete($nextHelper) }
            Invoke-UpgradeServices $InstallRoot $pending Suspend
        }
        exit 0
    }

    # Older desktop updaters hold update.lock while they wait for Setup.
    # Setup's transaction phases must be able to run inside that invocation.
    $transactionLockPath = Join-Path $updates 'transaction.lock'
    Assert-NotReparse $transactionLockPath
    if ($Action -in @('BeginSetup','CompleteSetup','RollbackSetup')) {
        $applyLock = [IO.File]::Open($transactionLockPath,'OpenOrCreate','ReadWrite','None')
        $pending = Read-UpgradeSnapshot $updates
        if ($Action -eq 'BeginSetup') {
            if ($pending) { Undo-StationUpgrade $InstallRoot $updates $pending }
            $rollbackPath = Begin-StationUpgrade $InstallRoot $updates
            Invoke-UpgradeServices $InstallRoot $rollbackPath Suspend
        } elseif ($pending) {
            if ($Action -eq 'RollbackSetup') { Undo-StationUpgrade $InstallRoot $updates $pending }
            else {
                $rollbackPath = $pending
                Test-InstalledStartup $InstallRoot $ReleaseVersion
                Invoke-UpgradeServices $InstallRoot $pending Resume
                Finish-StationUpgrade $updates $pending
            }
        } elseif ($Action -eq 'CompleteSetup') {
            throw 'The Windows upgrade recovery journal is missing.'
        }
        exit 0
    }

    if (!$CurrentVersion) { throw 'CurrentVersion is required for this updater action.' }

    if ($Action -eq 'Check') {
        # Serialize checks so simultaneous windows can reuse the same cache.
        $noticeLockPath = Join-Path $updates 'notice.lock'
        Assert-NotReparse $noticeLockPath
        $checkLock = [IO.File]::Open($noticeLockPath,'OpenOrCreate','ReadWrite','None')
        try {
            $noticePath = Join-Path $updates 'notice.json'
            $notice = Get-UpdateNotice $noticePath
            $json = $notice | ConvertTo-Json -Compress
            Save-UpdateJson $json $noticePath
            Write-Output $json
        } finally { $checkLock.Dispose() }
        exit 0
    }

    if ($Action -eq 'Prepare') {
        # Refresh release metadata before downloading. The notice cache never authorizes an install.
        $reply = Get-PublishedRelease
        $candidate = Get-WindowsReleaseAsset $reply.Release
        if (!$candidate) {
            Write-Output (Write-Result $true 'unavailable' $CurrentVersion '' '' 'No verified Windows installer is available on the stable release.')
            exit 0
        }
        if ((Convert-Version $candidate.Version) -le (Convert-Version $CurrentVersion)) {
            Write-Output (Write-Result $true 'current' $CurrentVersion '' '' 'No newer stable Windows release is available.')
            exit 0
        }
        $expectedHash = $candidate.Asset.digest.Substring(7).ToLowerInvariant()
        $final = Join-Path $updates ("AIStation-Setup-$($candidate.Version).exe")
        $partial = "$final.$([guid]::NewGuid().ToString('N')).partial"
        $lock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
        try {
            $actual = $null
            if ([IO.File]::Exists($final)) { try { $actual = Test-Installer $final $candidate.Version $expectedHash } catch {} }
            if (!$actual) {
                Download-Asset $candidate.Asset.browser_download_url $partial
                $actual = Test-Installer $partial $candidate.Version $expectedHash
                if ([IO.File]::Exists($final)) {
                    if ([IO.File]::GetAttributes($final) -band [IO.FileAttributes]::ReparsePoint) { throw 'The staged installer path is redirected.' }
                    [IO.File]::Replace($partial,$final,[NullString]::Value)
                } else { [IO.File]::Move($partial,$final) }
            }
        } finally { [IO.File]::Delete($partial); $lock.Dispose() }
        Write-Output (Write-Result $true 'ready' $candidate.Version $final $actual 'Verified stable GitHub release installer is ready to apply.')
        exit 0
    }

    if (!$ParentPid -or !$SetupPath -or !$ReleaseVersion -or !$Sha256) { throw 'Apply requires ParentPid, SetupPath, ReleaseVersion, and Sha256.' }
    if ($ReleaseVersion -notmatch '^\d+\.\d+\.\d+(\.\d+)?$' -or (Convert-Version $ReleaseVersion) -le (Convert-Version $CurrentVersion)) {
        throw 'The update must be newer than the installed version.'
    }
    $SetupPath = Get-FullPath $SetupPath
    if ($SetupPath -ine (Join-Path $updates "AIStation-Setup-$ReleaseVersion.exe")) { throw 'Invalid staged installer path.' }
    $launchVersion = $CurrentVersion
    $parent = Get-Process -Id $ParentPid -ErrorAction SilentlyContinue
    $canReopen = !$parent -or $parent.WaitForExit(30000)
    if (!$canReopen) { throw 'Close AI Station and check again to install the update.' }
    $applyLock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $transactionLock = [IO.File]::Open($transactionLockPath,'OpenOrCreate','ReadWrite','None')
    [void](Test-Installer $SetupPath $ReleaseVersion $Sha256)
    $pending = Read-UpgradeSnapshot $updates
    if ($pending) { throw 'A setup transaction is pending. Run Windows Setup in update mode to recover it first.' }
    $rollbackPath = Begin-StationUpgrade $InstallRoot $updates
    Invoke-UpgradeServices $InstallRoot $rollbackPath Suspend
    $shortcut = Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'AI Station.lnk'
    $arguments = @('/AISTATIONUPDATE=1','/AISTATIONMANAGEDUPDATE=1','/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/NOCLOSEAPPLICATIONS',('/DIR="' + $InstallRoot.TrimEnd('\') + '"'))
    if (Test-Path -LiteralPath $shortcut -PathType Leaf) {
        try {
            $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
            $launcher = Join-Path (Split-Path -Parent $control) 'AIStationLauncher.exe'
            if ($link.TargetPath -ieq $launcher -or $link.Arguments.IndexOf($control,[StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $arguments += '/DESKTOPSHORTCUT=1'
            }
        } catch {}
    }
    $process = Start-Process -FilePath $SetupPath -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    if ($process.ExitCode -ne 0) { throw "Windows Setup exited with code $($process.ExitCode)." }
    Test-InstalledStartup $InstallRoot $ReleaseVersion
    Invoke-UpgradeServices $InstallRoot $rollbackPath Resume
    Finish-StationUpgrade $updates $rollbackPath
    $rollbackPath = $null
    $launchVersion = $ReleaseVersion
    $result = Write-Result $true 'applied' $ReleaseVersion $SetupPath $Sha256.ToLowerInvariant() "Updated AI Station to $ReleaseVersion."
    try { Save-UpdateJson $result (Join-Path $updates 'result.json') }
    catch { [Console]::Error.WriteLine('The update was applied, but its result could not be saved.') }
    Write-Output $result
} catch {
    if ($Action -in @('Apply','BeginSetup','CompleteSetup','RollbackSetup')) {
        $rollbackMessage = ''
        if ($rollbackPath) {
            try { Undo-StationUpgrade $InstallRoot $updates $rollbackPath; $rollbackMessage = ' The previous application, settings, registration, and services were restored.' }
            catch { $rollbackMessage = " Rollback also failed: $($_.Exception.Message)" }
        }
        $failure = Write-Result $false 'failed' $ReleaseVersion '' '' (("Update could not be installed. " + $_.Exception.Message) + $rollbackMessage)
        if ($resultDirectoryReady -and ($canReopen -or $Action -ne 'Apply')) {
            try { Save-UpdateJson $failure (Join-Path $updates 'result.json') } catch {}
        }
        Write-Output $failure
        exit 1
    }
    Fail-Json $_.Exception.Message
} finally {
    if ($transactionLock) { $transactionLock.Dispose() }
    if ($applyLock) { $applyLock.Dispose() }
    if ($Action -eq 'Apply' -and $canReopen) {
        try { Start-InstalledControlCenter $InstallRoot $launchVersion }
        catch {
            $message = 'AI Station could not reopen automatically. ' + $_.Exception.Message
            [Console]::Error.WriteLine($message)
            try { [IO.File]::WriteAllText((Join-Path $updates 'relaunch.log'), $message) } catch {}
        }
    }
}
