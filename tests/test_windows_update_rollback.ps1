$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot '../install/windows/Update-AIStationWindows.ps1'
$source = Get-Content -LiteralPath $scriptPath -Raw
$prefix = $source.Substring(0, $source.LastIndexOf("`ntry {"))
$prefix = $prefix.Substring($prefix.IndexOf('$ErrorActionPreference'))
. ([scriptblock]::Create($prefix))

function Assert-True([bool]$Value, [string]$Message) { if (!$Value) { throw $Message } }
$root = Join-Path ([IO.Path]::GetTempPath()) ('AI Station Upgrade Fixture ' + [guid]::NewGuid().ToString('N'))
$fixtureKey = 'Software\AIStationRollbackFixture-' + [guid]::NewGuid().ToString('N')
function Get-StationRegistrationPath { $fixtureKey }
function Get-StationShortcutPaths {
    @{
        'desktop.lnk' = Join-Path $root 'test-desktop.lnk'
        'startmenu.lnk' = Join-Path $root 'test-startmenu.lnk'
    }
}
try {
    $managed = Join-Path $root 'install/windows'
    $state = Join-Path $root 'state/windows'
    New-Item -ItemType Directory -Path $managed,$state -Force | Out-Null
    $sourceRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
    Get-ChildItem -LiteralPath (Join-Path $sourceRoot 'install/windows') -Force | Copy-Item -Destination $managed -Recurse
    Copy-Item -LiteralPath (Join-Path $sourceRoot 'install/workstation-ports.json') -Destination (Join-Path $root 'install')
    Set-Content -LiteralPath (Join-Path $managed 'old.ps1') -Value 'old-content' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $state 'profile.json') -Value '{"keep":true}' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $state 'ports.json') -Value '{"api":24081}'
    Set-Content -LiteralPath (Join-Path $root 'test-desktop.lnk') -Value 'old shortcut'
    Set-Content -LiteralPath (Join-Path $root 'VERSION') -Value '0.1.0'
    $updates = Join-Path $root 'state/windows/updates'
    New-Item -ItemType Directory -Path $updates -Force | Out-Null
    $registry = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($fixtureKey)
    try {
        $registry.SetValue('InstallLocation', $root)
        $registry.SetValue('DisplayVersion', '0.1.0')
        $registry.SetValue('FixtureBinary', [byte[]]@(71,80), [Microsoft.Win32.RegistryValueKind]::Binary)
    } finally { $registry.Dispose() }
    Set-Content -LiteralPath (Join-Path $root 'unins000.dat') -Value 'old uninstaller metadata'
    Test-InstalledStartup $root '0.1.0'
    try {
        Test-InstalledStartup $root '0.1.4'
        throw 'Startup accepted the shortcut version instead of the installed VERSION.'
    } catch {
        if ($_.Exception.Message -notlike '*Setup wrote VERSION 0.1.0*') { throw }
    }

    $lockedLauncher = Join-Path $managed 'unchanged-executable.exe'
    Set-Content -LiteralPath $lockedLauncher -Value 'bytes shared with the running launcher'
    $snapshot = New-RollbackSnapshot $root $updates
    Set-Content -LiteralPath (Join-Path $managed 'old.ps1') -Value 'partial-new-content' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $managed 'new-from-failed-setup.ps1') -Value 'new' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $root 'test-desktop.lnk') -Value 'new shortcut'
    Set-Content -LiteralPath (Join-Path $root 'VERSION') -Value '0.1.1'
    Set-Content -LiteralPath (Join-Path $root 'unins000.dat') -Value 'replacement metadata'
    Set-Content -LiteralPath (Join-Path $root 'unins001.dat') -Value 'new installer metadata'
    Set-Content -LiteralPath (Join-Path $state 'profile.json') -Value '{"keep":false}' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $state 'ports.json') -Value '{"api":24082}'
    $registry = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($fixtureKey,$true)
    try {
        $registry.SetValue('DisplayVersion', '0.1.1')
        $registry.SetValue('FixtureBinary', [byte[]]@(1), [Microsoft.Win32.RegistryValueKind]::Binary)
        $registry.SetValue('NewValue', 'failed update')
    } finally { $registry.Dispose() }

    Set-Content -LiteralPath (Join-Path $root 'test-startmenu.lnk') -Value 'created shortcut'
    [IO.File]::Delete((Join-Path $managed 'native/StationAbout.ps1'))
    try {
        Test-InstalledStartup $root '0.1.1'
        throw 'The damaged update passed its actual app startup check.'
    } catch {
        if ($_.Exception.Message -notlike 'Updated AI Station startup check exited*') { throw }
    }
    $launcherHandle = [IO.File]::Open($lockedLauncher, 'Open', 'Read', 'Read')
    try { Restore-RollbackSnapshot $root $snapshot }
    finally { $launcherHandle.Dispose() }
    Assert-True ((Get-Content -LiteralPath $lockedLauncher -Raw).Trim() -eq 'bytes shared with the running launcher') 'Rollback modified a locked, unchanged launcher.'

    Assert-True ((Get-Content (Join-Path $root 'unins000.dat') -Raw).Trim() -eq 'old uninstaller metadata') 'The previous uninstaller metadata was not restored.'
    Assert-True (!(Test-Path -LiteralPath (Join-Path $root 'unins001.dat'))) 'New uninstaller metadata was retained.'
    $registry = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($fixtureKey)
    try {
        Assert-True ($registry.GetValue('DisplayVersion') -eq '0.1.0') 'The registered version was not restored.'
        Assert-True (($registry.GetValue('FixtureBinary') -join ',') -eq '71,80') 'The registration value type or bytes changed.'
        Assert-True ($null -eq $registry.GetValue('NewValue')) 'The failed registration value was retained.'
    } finally { $registry.Dispose() }
    Assert-True ((Get-Content (Join-Path $managed 'old.ps1') -Raw).Trim() -eq 'old-content') 'Existing app file was not restored.'
    Assert-True (!(Test-Path (Join-Path $managed 'new-from-failed-setup.ps1'))) 'New failed-setup file was not removed.'
    Assert-True ((Get-Content (Join-Path $state 'profile.json') -Raw).Trim() -eq '{"keep":true}') 'User state was modified.'
    Assert-True ((Get-Content (Join-Path $state 'ports.json') -Raw).Trim() -eq '{"api":24081}') 'Prior ports were not restored.'
    Assert-True ((Get-Content (Join-Path $root 'VERSION') -Raw).Trim() -eq '0.1.0') 'The previous product version was not restored.'
    Assert-True ((Get-Content (Join-Path $root 'test-desktop.lnk') -Raw).Trim() -eq 'old shortcut') 'Existing shortcut was not restored.'
    Assert-True (!(Test-Path -LiteralPath (Join-Path $root 'test-startmenu.lnk'))) 'New failed-setup shortcut was not removed.'
    Test-InstalledStartup $root '0.1.0'
    Assert-True ((Assert-RollbackPath $root (Join-Path $root 'install/windows')) -like '*install*windows*') 'Managed path validation failed.'
    try { Assert-RollbackPath $root (Join-Path $root 'state/windows/chat-history.sqlite') | Out-Null; throw 'State path was accepted.' } catch { if ($_.Exception.Message -eq 'State path was accepted.') { throw } }

    $invalidSnapshot = Join-Path $updates 'not-a-rollback-snapshot'
    New-Item -ItemType Directory -Path $invalidSnapshot -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $updates 'pending.json') -Value '{"snapshot":"not-a-rollback-snapshot"}' -Encoding UTF8
    $failed = $false
    try { Finish-StationUpgrade $updates $invalidSnapshot } catch { $failed = $true }
    Assert-True $failed 'An invalid completed-upgrade snapshot was accepted.'
    Assert-True (Test-Path -LiteralPath (Join-Path $updates 'pending.json') -PathType Leaf) 'The recovery journal was deleted after snapshot validation failed.'
    Remove-Item -LiteralPath (Join-Path $updates 'pending.json') -Force
    Remove-Item -LiteralPath $invalidSnapshot -Recurse -Force

    Write-Output 'Windows updater rollback fixture passed'
} finally {
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKey($fixtureKey,$false)
    if ((Split-Path -Parent $root) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        (Split-Path -Leaf $root) -match '^AI Station Upgrade Fixture [a-f0-9]{32}$' -and
        (Test-Path -LiteralPath $root)) { Remove-Item -LiteralPath $root -Recurse -Force }
}
