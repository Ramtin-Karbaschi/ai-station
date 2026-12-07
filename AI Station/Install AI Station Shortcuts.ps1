#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$distro = if ($env:AI_STATION_WSL_DISTRO) { $env:AI_STATION_WSL_DISTRO } else { 'Ubuntu' }
if ($distro -notmatch '^[A-Za-z0-9._ -]+$') { throw 'Invalid AI Station WSL distribution name.' }
$controlCenter = "\\wsl.localhost\$distro\opt\ai-station\AI Station\AI Station Control Center.ps1"
if (-not (Test-Path -LiteralPath $controlCenter -PathType Leaf)) { throw "The Control Center is missing: $controlCenter" }
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$shortcutShell = New-Object -ComObject WScript.Shell

function Save-AIStationShortcut([string]$Folder, [string]$Name, [string]$ExtraArguments, [string]$Description) {
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { throw "Shortcut folder is missing: $Folder" }
    $path = Join-Path $Folder "$Name.lnk"
    $shortcut = $shortcutShell.CreateShortcut($path)
    if ((Test-Path -LiteralPath $path) -and $shortcut.Arguments -notmatch 'AI Station Control Center\.ps1') {
        $path = Join-Path $Folder "$Name (Control Center).lnk"
        $shortcut = $shortcutShell.CreateShortcut($path)
        if ((Test-Path -LiteralPath $path) -and $shortcut.Arguments -notmatch 'AI Station Control Center\.ps1') {
            throw "An unrelated shortcut already uses $path."
        }
    }
    $shortcut.TargetPath = $powershell
    $shortcut.Arguments = ('-NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" {1}' -f $controlCenter, $ExtraArguments).TrimEnd()
    $shortcut.WorkingDirectory = [Environment]::GetFolderPath('UserProfile')
    $shortcut.Description = $Description
    $shortcut.WindowStyle = 7
    $shortcut.Save()
    Write-Output $path
}

$desktop = [Environment]::GetFolderPath('DesktopDirectory')
$programs = [Environment]::GetFolderPath('Programs')
Save-AIStationShortcut $desktop 'AI Station' '' 'Open the AI Station Control Center'
Save-AIStationShortcut $programs 'AI Station' '' 'Open the AI Station Control Center'
Save-AIStationShortcut $programs 'AI Station Chat' '-StartChat' 'Start AI Station and open Open WebUI'
