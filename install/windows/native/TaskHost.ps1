function Get-AIStationTaskTarget($Action,[string]$InstallRoot) {
    $launcher = Join-Path $InstallRoot 'install/windows/AIStationLauncher.exe'
    if ($Action.Execute -ine $launcher) { return $Action }
    if ($Action.Arguments -cnotmatch '^--task ([a-zA-Z0-9+/=]+)\.([a-zA-Z0-9+/=]*)\.([a-zA-Z0-9+/=]*)$') { return }
    try {
        $values = @(1..3 | ForEach-Object {
            [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches[$_]))
        })
        [pscustomobject]@{Execute=$values[0];Arguments=$values[1];WorkingDirectory=$values[2]}
    } catch {}
}

function New-AIStationTaskAction([string]$InstallRoot,[string]$Executable,[string]$Arguments,[string]$WorkingDirectory) {
    $launcher = Join-Path $InstallRoot 'install/windows/AIStationLauncher.exe'
    if (!(Test-Path -LiteralPath $launcher -PathType Leaf)) { throw 'The AI Station task launcher is missing.' }
    $encoded = foreach ($value in @($Executable,$Arguments,$WorkingDirectory)) {
        [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($value))
    }
    New-ScheduledTaskAction -Execute $launcher -Argument ('--task ' + ($encoded -join '.')) -WorkingDirectory $InstallRoot
}
