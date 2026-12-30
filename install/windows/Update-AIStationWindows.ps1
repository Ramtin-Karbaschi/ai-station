[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Prepare', 'Apply')]
    [string]$Action,
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot,
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')]
    [string]$CurrentVersion,
    [int]$ParentPid,
    [string]$SetupPath,
    [string]$ReleaseVersion,
    [ValidatePattern('^[0-9a-fA-F]{64}$')]
    [string]$Sha256
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$repo = 'Ramtin-Karbaschi/ai-station'
$apiReleases = "https://api.github.com/repos/$repo/releases?per_page=20"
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

function Save-ApplyResult {
    param([string]$ResultJson, [string]$UpdatesPath)
    [IO.Directory]::CreateDirectory($UpdatesPath) | Out-Null
    $tempResult = Join-Path $UpdatesPath ("result.$([guid]::NewGuid().ToString('N')).tmp")
    $destination = Join-Path $UpdatesPath 'result.json'
    try {
        [IO.File]::WriteAllText($tempResult, $ResultJson + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($destination)) { [IO.File]::Replace($tempResult,$destination,[NullString]::Value) }
        else { [IO.File]::Move($tempResult,$destination) }
    } finally { [IO.File]::Delete($tempResult) }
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
    $actualHash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $ExpectedHash.ToLowerInvariant()) { throw 'Installer SHA-256 does not match the release digest.' }
    $product = Get-ProductVersion $Path
    if ((Convert-Version $product) -ne (Convert-Version $ExpectedVersion)) {
        throw "Installer ProductVersion '$product' does not match release version '$ExpectedVersion'."
    }
    return $actualHash
}

function Get-SecureJson {
    param([string]$Uri)
    $parsed = [Uri]$Uri
    if ($parsed.Scheme -ne 'https' -or $parsed.Host -ne 'api.github.com' -or $parsed.AbsolutePath -ne '/repos/Ramtin-Karbaschi/ai-station/releases') {
        throw 'Rejected non-canonical GitHub release API URL.'
    }
    $headers = @{ Accept = 'application/vnd.github+json' }
    Invoke-RestMethod -UseBasicParsing -Method Get -Uri $parsed.AbsoluteUri -Headers $headers -UserAgent 'AI-Station-Windows-Updater' -MaximumRedirection 0 -TimeoutSec 30
}

function Test-AssetUri {
    param([string]$Uri)
    $parsed = [Uri]$Uri
    if ($parsed.Scheme -ne 'https' -or !$parsed.IsDefaultPort -or $parsed.UserInfo) { return $false }
    if ($parsed.Host -notin @('github.com', 'release-assets.githubusercontent.com', 'objects.githubusercontent.com')) { return $false }
    if ($parsed.Host -eq 'github.com' -and $parsed.AbsolutePath -notmatch '^/Ramtin-Karbaschi/ai-station/releases/download/[^/]+/AIStation-Setup\.exe$') { return $false }
    return $true
}

function Get-ManagedRollbackRoots {
    # These are application files shipped by Setup.  State, downloads, model
    # bytes, service definitions and user profiles are intentionally excluded.
    @(
        'install/windows',
        'config/clients/comfyui/workflows',
        'config/clients/comfyui/manifest.json',
        'config/model-manifest.json',
        'scripts/windows_native_voice.py',
        'docs/windows/WORKSTATION_GUIDES.md',
        'LICENSE'
    )
}

function Assert-RollbackPath {
    param([string]$Root, [string]$Path)
    $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $fullPath = [IO.Path]::GetFullPath($Path)
    if (!$fullPath.StartsWith($fullRoot, [StringComparison]::OrdinalIgnoreCase)) { throw "Rollback path escaped the install root: root=$fullRoot path=$fullPath" }
    $relative = $fullPath.Substring($fullRoot.Length).Replace('\','/')
    if ($relative -match '^(?i)state(?:/|$)|^(?i)downloads(?:/|$)|^(?i)models(?:/|$)') { throw 'Rollback cannot touch user state or model paths.' }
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
    $records = @()
    foreach ($relative in Get-ManagedRollbackRoots) {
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

function Restore-RollbackSnapshot {
    param([string]$Root, [string]$Snapshot)
    $manifestPath = Join-Path $Snapshot 'manifest.json'
    if (!(Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'Rollback snapshot manifest is missing.' }
    Assert-NotReparse $Snapshot -Tree
    $records = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $managed = Get-ManagedRollbackRoots
    foreach ($record in $records | Where-Object { $_.kind -eq 'directory' -or $_.kind -eq 'file' }) {
        if ($record.relative -notin $managed) { throw 'Rollback contains an unexpected application path.' }
        $target = Assert-RollbackPath $Root (Join-Path $Root ($record.relative -replace '/', '\\'))
        Assert-NotReparse $target -Tree
        if ($record.kind -eq 'directory') {
            if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
            [IO.Directory]::CreateDirectory($target) | Out-Null
            Get-ChildItem -LiteralPath (Join-Path (Join-Path $Snapshot 'files') ($record.relative -replace '/', '\\')) -Force | Copy-Item -Destination $target -Recurse -Force | Out-Null
        } else {
            [IO.Directory]::CreateDirectory((Split-Path -Parent $target)) | Out-Null
            Copy-Item -LiteralPath (Join-Path (Join-Path $Snapshot 'files') ($record.relative -replace '/', '\\')) -Destination $target -Force | Out-Null
        }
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
    $lockPath = Join-Path $updates 'update.lock'
    if ([IO.File]::Exists($lockPath) -and ([IO.File]::GetAttributes($lockPath) -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Invalid updater lock file.'
    }

    if ($Action -eq 'Prepare') {
        $current = Convert-Version $CurrentVersion
        $releases = @(Get-SecureJson $apiReleases)
        $candidate = $null
        $publishedWindows = $false
        foreach ($release in $releases) {
            if ($release.draft -or $release.prerelease) { continue }
            if (!$release.tag_name -or $release.tag_name -notmatch '^v?(\d+\.\d+\.\d+(\.\d+)?)$') { continue }
            $version = $Matches[1]
            $asset = @($release.assets | Where-Object { $_.name -eq $assetName }) | Select-Object -First 1
            $assetUrl = "https://github.com/$repo/releases/download/$($release.tag_name)/$assetName"
            if (!$asset -or $asset.state -ne 'uploaded' -or $asset.size -le 0 -or $asset.size -gt $maxSetupBytes -or
                $asset.digest -notmatch '^sha256:[0-9a-fA-F]{64}$' -or $asset.browser_download_url -ine $assetUrl) { continue }
            $publishedWindows = $true
            if ((Convert-Version $version) -le $current) { continue }
            if (!$candidate -or (Convert-Version $version) -gt (Convert-Version $candidate.Version)) {
                $candidate = [pscustomobject]@{ Version = $version; Asset = $asset }
            }
        }
        if (!$candidate) {
            if ($publishedWindows) {
                Write-Output (Write-Result $true 'current' $CurrentVersion '' '' 'No newer stable Windows release is available.')
            } else {
                Write-Output (Write-Result $true 'unavailable' $CurrentVersion '' '' 'GitHub does not currently have a verified Windows installer for AI Station.')
            }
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
        [void](Test-Installer $SetupPath $ReleaseVersion $Sha256)
        $rollbackPath = New-RollbackSnapshot $InstallRoot $updates
        $shortcut = Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'AI Station.lnk'
        $arguments = @('/AISTATIONUPDATE=1','/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/NOCLOSEAPPLICATIONS',('/DIR="' + $InstallRoot.TrimEnd('\') + '"'))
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
        $launchVersion = $ReleaseVersion
        $result = Write-Result $true 'applied' $ReleaseVersion $SetupPath $Sha256.ToLowerInvariant() "Updated AI Station to $ReleaseVersion."
        Save-ApplyResult $result $updates
        Write-Output $result
} catch {
    if ($Action -eq 'Apply') {
        $rollbackMessage = ''
        if ($rollbackPath) {
            try { Restore-RollbackSnapshot $InstallRoot $rollbackPath; $rollbackMessage = ' The previous application files and shortcuts were restored.' }
            catch { $rollbackMessage = " Rollback also failed: $($_.Exception.Message)" }
        }
        $failure = Write-Result $false 'failed' $ReleaseVersion '' '' (("Update could not be installed. " + $_.Exception.Message) + $rollbackMessage)
        if ($canReopen) { try { Save-ApplyResult $failure $updates } catch {} }
        Write-Output $failure
        exit 1
    }
    Fail-Json $_.Exception.Message
} finally {
    if ($applyLock) { $applyLock.Dispose() }
    if ($Action -eq 'Apply' -and $canReopen -and (Test-Path -LiteralPath $control -PathType Leaf)) {
        $command = @(
            '-NoProfile','-STA','-ExecutionPolicy','RemoteSigned','-WindowStyle','Hidden','-File',('"' + $control + '"'),
            '-InstallRoot',('"' + $InstallRoot.TrimEnd('\') + '"'),'-AppVersion',$launchVersion
        )
        $info = [Diagnostics.ProcessStartInfo]::new()
        $info.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
        $info.Arguments = $command -join ' '
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        [Diagnostics.Process]::Start($info).Dispose()
    }
}
