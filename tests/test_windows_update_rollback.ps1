$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot '../install/windows/Update-AIStationWindows.ps1'
$source = Get-Content -LiteralPath $scriptPath -Raw
$prefix = $source.Substring(0, $source.LastIndexOf("`ntry {"))
$prefix = $prefix.Substring($prefix.IndexOf('$ErrorActionPreference'))
. ([scriptblock]::Create($prefix))

function Assert-True([bool]$Value, [string]$Message) { if (!$Value) { throw $Message } }
$root = Join-Path ([IO.Path]::GetTempPath()) ('AI Station Upgrade Fixture ' + [guid]::NewGuid().ToString('N'))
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
    Set-Content -LiteralPath (Join-Path $managed 'old.ps1') -Value 'old-content' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $state 'profile.json') -Value '{"keep":true}' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $root 'test-desktop.lnk') -Value 'old shortcut'
    Set-Content -LiteralPath (Join-Path $root 'VERSION') -Value '0.1.0'
    $updates = Join-Path $root 'state/windows/updates'
    New-Item -ItemType Directory -Path $updates -Force | Out-Null
    Test-InstalledStartup $root '0.1.0'
    try {
        Test-InstalledStartup $root '0.1.4'
        throw 'Startup accepted the shortcut version instead of the installed VERSION.'
    } catch {
        if ($_.Exception.Message -notlike '*Setup wrote VERSION 0.1.0*') { throw }
    }

    $snapshot = New-RollbackSnapshot $root $updates
    Set-Content -LiteralPath (Join-Path $managed 'old.ps1') -Value 'partial-new-content' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $managed 'new-from-failed-setup.ps1') -Value 'new' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $root 'test-desktop.lnk') -Value 'new shortcut'
    Set-Content -LiteralPath (Join-Path $root 'VERSION') -Value '0.1.1'
    Set-Content -LiteralPath (Join-Path $root 'test-startmenu.lnk') -Value 'created shortcut'
    [IO.File]::Delete((Join-Path $managed 'native/StationAbout.ps1'))
    try {
        Test-InstalledStartup $root '0.1.1'
        throw 'The damaged update passed its actual app startup check.'
    } catch {
        if ($_.Exception.Message -notlike 'Updated AI Station startup check exited*') { throw }
    }
    Restore-RollbackSnapshot $root $snapshot

    Assert-True ((Get-Content (Join-Path $managed 'old.ps1') -Raw).Trim() -eq 'old-content') 'Existing app file was not restored.'
    Assert-True (!(Test-Path (Join-Path $managed 'new-from-failed-setup.ps1'))) 'New failed-setup file was not removed.'
    Assert-True ((Get-Content (Join-Path $state 'profile.json') -Raw).Trim() -eq '{"keep":true}') 'User state was modified.'
    Assert-True ((Get-Content (Join-Path $root 'VERSION') -Raw).Trim() -eq '0.1.0') 'The previous product version was not restored.'
    Assert-True ((Get-Content (Join-Path $root 'test-desktop.lnk') -Raw).Trim() -eq 'old shortcut') 'Existing shortcut was not restored.'
    Assert-True (!(Test-Path -LiteralPath (Join-Path $root 'test-startmenu.lnk'))) 'New failed-setup shortcut was not removed.'
    Test-InstalledStartup $root '0.1.0'
    Assert-True ((Assert-RollbackPath $root (Join-Path $root 'install/windows')) -like '*install*windows*') 'Managed path validation failed.'
    try { Assert-RollbackPath $root (Join-Path $root 'state/windows/profile.json') | Out-Null; throw 'State path was accepted.' } catch { if ($_.Exception.Message -eq 'State path was accepted.') { throw } }
    Write-Output 'Windows updater rollback fixture passed'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
