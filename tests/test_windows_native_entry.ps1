$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) "ai-station-entry-test-$([guid]::NewGuid().ToString('N'))"
$source = Join-Path $PSScriptRoot '../install/windows'
try {
    $null = New-Item -ItemType Directory -Path (Join-Path $root 'native') -Force
    Copy-Item -LiteralPath (Join-Path $source 'Install-AIStationNative.ps1') -Destination $root
    foreach ($file in @('Plan.ps1','Components.json')) {
        Copy-Item -LiteralPath (Join-Path $source "native/$file") -Destination (Join-Path $root 'native')
    }
    Copy-Item -LiteralPath (Join-Path $source 'native/Packages.ps1') -Destination (Join-Path $root 'native')
    @'
function Install-AIStationNativePackages {
    param([string]$InstallRoot, [string[]]$Components, [string]$DownloadDirectory = (Join-Path $InstallRoot 'downloads'))
    Set-Content -LiteralPath (Join-Path $InstallRoot 'observed.txt') -Value $DownloadDirectory
}
'@ | Add-Content -LiteralPath (Join-Path $root 'native/Packages.ps1')
    function Read-Host { 'y' }
    $entry = Join-Path $root 'Install-AIStationNative.ps1'
    & $entry -Profile Custom -InstallRoot $root -Console
    if ((Get-Content -LiteralPath (Join-Path $root 'observed.txt') -Raw).Trim() -ne (Join-Path $root 'downloads')) {
        throw 'Default download directory was not preserved.'
    }
    $custom = Join-Path $root 'cache'
    & $entry -Profile Custom -InstallRoot $root -DownloadDirectory $custom -Console
    if ((Get-Content -LiteralPath (Join-Path $root 'observed.txt') -Raw).Trim() -ne $custom) {
        throw 'Explicit download directory was not forwarded.'
    }
    'Native entry tests passed.'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
