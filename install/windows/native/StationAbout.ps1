# Show release availability and hand off user-initiated updates.
$stationUpdater = Join-Path $PSScriptRoot '../Update-AIStationWindows.ps1'
$updateResultPath = Join-Path $stateRoot 'updates/result.json'
$updateNoticePath = Join-Path $stateRoot 'updates/notice.json'
$updateMonitor = [Windows.Forms.Timer]::new()
$updateMonitor.Interval = 15000
$updateState = @{
    Job=$null; DialogOpen=$false; Online=$false; LastAttempt=[DateTimeOffset]::MinValue
    NextCheck=[DateTimeOffset]::MinValue; Retry=$false; AvailableVersion=''
}

function Start-StationUpdateWorker([string[]]$Arguments,[switch]$Capture) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
    $info.Arguments = Join-WindowsArguments (@(
        '-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File',$stationUpdater,
        '-InstallRoot',$InstallRoot,'-CurrentVersion',$AppVersion
    ) + $Arguments)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $Capture
    $info.RedirectStandardError = $Capture
    if ($Capture) { $info.StandardOutputEncoding = [Text.Encoding]::UTF8 }
    $info.EnvironmentVariables.Remove('PSModulePath')
    return [Diagnostics.Process]::Start($info)
}

function Start-StationUpdateJob([string[]]$Arguments) {
    $process = Start-StationUpdateWorker $Arguments -Capture
    @{
        Process=$process
        Output=$process.StandardOutput.ReadToEndAsync()
        Error=$process.StandardError.ReadToEndAsync()
    }
}

function Test-StationUpdateJobComplete($Job) {
    $Job -and $Job.Process.HasExited -and $Job.Output.IsCompleted -and $Job.Error.IsCompleted
}

function Receive-StationUpdateJob($Job) {
    try {
        $result = $Job.Output.GetAwaiter().GetResult() | ConvertFrom-Json
        if ($Job.Process.ExitCode -ne 0 -or !$result.ok) {
            throw $(if ($result.message) { [string]$result.message } else { 'The updater did not return a valid result.' })
        }
        return $result
    } finally { $Job.Process.Dispose() }
}

function Set-StationUpdateNotice($Notice) {
    $available = $Notice.status -eq 'available' -and $Notice.installedVersion -eq $AppVersion -and
        $Notice.version -match '^\d{1,8}\.\d{1,8}\.\d{1,8}(\.\d{1,8})?$' -and [version]$Notice.version -gt [version]$AppVersion
    $updateState.AvailableVersion = if ($available) { [string]$Notice.version } else { '' }
    if ($available) {
        $updateButton.Text = "Install v$($Notice.version)"
        $updateButton.AccessibleName = "Install AI Station update $($Notice.version)"
        $toolTips.SetToolTip($updateButton,'Download, verify, and install the stable update.')
    }
    $updateButton.Visible = $available
}

function Test-StationInternetConnection {
    # Network List Manager reports Windows' connectivity state without sending our own probe.
    $manager = $null
    try {
        $type = [type]::GetTypeFromCLSID([guid]'DCB00C01-570F-4A9B-8D69-199FDBA5723B')
        $manager = [Activator]::CreateInstance($type)
        return [bool]$manager.IsConnectedToInternet
    } catch {
        return [Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable()
    } finally {
        if ($manager) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($manager) }
    }
}

function Invoke-StationUpdateMonitor {
    $now = [DateTimeOffset]::UtcNow
    if ($updateState.Job) {
        if (!(Test-StationUpdateJobComplete $updateState.Job)) { return }
        $job = $updateState.Job
        $updateState.Job = $null
        try {
            $notice = Receive-StationUpdateJob $job
            Set-StationUpdateNotice $notice
            $updateState.NextCheck = [DateTimeOffset]::FromUnixTimeSeconds([long]$notice.checkedAt).AddDays(1)
            $updateState.Retry = $false
        } catch {
            $updateState.NextCheck = $now.AddHours(1)
            $updateState.Retry = $true
        }
        return
    }

    $online = Test-StationInternetConnection
    $reconnected = $online -and !$updateState.Online
    $updateState.Online = $online
    $retryAfterReconnect = $updateState.Retry -and $reconnected -and $now -ge $updateState.LastAttempt.AddMinutes(1)
    if (!$online -or $updateState.DialogOpen -or ($now -lt $updateState.NextCheck -and !$retryAfterReconnect)) { return }
    $updateState.LastAttempt = $now
    try {
        $updateState.Job = Start-StationUpdateJob @('-Action','Check','-UseCache')
    } catch {
        $updateState.NextCheck = $now.AddHours(1)
        $updateState.Retry = $true
    }
}

function Read-StationUpdateResult {
    if (!(Test-Path -LiteralPath $updateResultPath -PathType Leaf)) { return }
    try {
        $result = Get-Content -LiteralPath $updateResultPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($result.status -eq 'applied' -and [version]$result.version -ne [version]$AppVersion) { return }
        $result
    } catch {}
}

function Start-StationAboutAction($View,[ValidateSet('Check','Prepare')][string]$Action) {
    if ($View.Job) { return }
    # Read-only inventory and status checks can finish during preparation.
    $changingTools = $componentLifecycle.Job -and $componentLifecycle.Job.Action -ne 'Inventory'
    if ($Action -eq 'Prepare' -and ($changingTools -or $script:pendingService -or $script:toolRestartJob -or
        ($stationPower.Job -and $stationPower.Job.Action -ne 'Status') -or
        $modelBrowser.Job.Action -in @('HubDownload','MediaDownload','ActivateLocal','RemoveLocal','SwitchRouter'))) {
        $View.Status.Text = 'Wait for the active tool or model operation to finish, then retry the update.'
        $View.Status.ForeColor = $theme.Alert
        return
    }
    try {
        if ($Action -eq 'Check' -and $updateState.Job) {
            # Let the dialog report the check already in flight.
            $View.Job = $updateState.Job
            $updateState.Job = $null
        } else {
            $View.Job = Start-StationUpdateJob @('-Action',$Action)
        }
        $View.Action = $Action
        foreach ($button in @($View.Check,$View.Install,$View.CheckAgain,$View.Close)) { $button.Enabled = $false }
        $View.Status.Text = if ($Action -eq 'Prepare') {
            'Downloading and verifying the stable installer. AI Station will reopen after installation.'
        } else { 'Checking for the latest stable release...' }
        $View.Status.ForeColor = $theme.Secondary
        $View.Timer.Start()
    } catch {
        $View.Status.Text = 'Windows could not start the update checker.'
        $View.Status.ForeColor = $theme.Alert
    }
}

function New-StationAboutDialog {
    $dialog = [Windows.Forms.Form]::new()
    $dialog.Text = 'About AI Station'
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.ClientSize = [Drawing.Size]::new(470,326)
    $dialog.AutoScaleMode = 'None'
    $dialog.ShowInTaskbar = $false
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.BackColor = $theme.Surface
    $dialog.ForeColor = $theme.Ink
    $dialog.Icon = $form.Icon
    $dialog.Add_HandleCreated({ param($sender,$eventArgs)
        $darkTitle = 1
        $null = [AIStation.WindowsTaskbar]::DwmSetWindowAttribute($sender.Handle,20,[ref]$darkTitle,4)
    })

    $title = New-Label "AI Station  v$AppVersion" 20 -Heading
    $title.Location = [Drawing.Point]::new(24,20)
    $credit = New-Label '© 2026 Ramtin Karbaschi' 11
    $credit.Location = [Drawing.Point]::new(24,63)
    $dialog.Controls.AddRange(@($title,$credit))

    $repository = 'https://github.com/Ramtin-Karbaschi/ai-station'
    $contact = @(
        @{ Caption='Project'; Text='GitHub repository'; Target=$repository; Y=103; Description='Open the AI Station repository.' },
        @{ Caption='Support'; Text='Report an issue'; Target=($repository + '/issues'); Y=135; Description='Open the public AI Station issue tracker.' }
    )
    foreach ($row in $contact) {
        $label = New-Label $row.Caption 11 -Heading
        $label.Location = [Drawing.Point]::new(24,$row.Y)
        $link = [Windows.Forms.LinkLabel]::new()
        $link.Font = New-StationFont 11
        $link.Text = $row.Text
        $link.LinkColor = $theme.AccentText
        $link.ActiveLinkColor = $theme.Focus
        $link.VisitedLinkColor = $theme.AccentText
        $link.LinkBehavior = 'AlwaysUnderline'
        $link.AutoSize = $true
        $link.Location = [Drawing.Point]::new(150,$row.Y)
        $link.Tag = $row.Target
        $link.AccessibleName = "$($row.Caption): $($row.Text)"
        $link.AccessibleDescription = $row.Description
        $link.Add_LinkClicked({ param($sender,$eventArgs)
            try { Start-Process -FilePath ([string]$sender.Tag) }
            catch { Show-Error 'Windows could not open this link.' }
        })
        $dialog.Controls.AddRange(@($label,$link))
    }

    $heading = New-Label 'AI Station app updates' 12 -Heading
    $heading.Location = [Drawing.Point]::new(24,182)
    $status = New-Label "AI Station $AppVersion is installed." 10.5
    $status.AutoSize = $false
    $status.SetBounds(24,212,422,45)
    $status.AccessibleName = 'Update status'
    $last = Read-StationUpdateResult
    if ($last.message) {
        $status.Text = [string]$last.message
        $status.ForeColor = if ($last.ok) { $theme.Online } else { $theme.Alert }
    }
    $check = New-Button 'Check for updates' 168 -Primary
    $install = New-Button 'Download and update' 168 -Primary
    $install.Location = [Drawing.Point]::new(24,268)
    $checkAgain = New-Button 'Check again' 130
    $checkAgain.Location = [Drawing.Point]::new(204,268)
    $check.Location = [Drawing.Point]::new(24,268)
    $close = New-Button 'Close' 86
    $close.Location = [Drawing.Point]::new(360,268)
    $close.DialogResult = 'Cancel'
    $dialog.CancelButton = $close
    $dialog.Controls.AddRange(@($heading,$status,$check,$install,$checkAgain,$close))

    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 220
    $view = @{ Dialog=$dialog; Check=$check; Install=$install; CheckAgain=$checkAgain
        Close=$close; Status=$status; Timer=$timer; Job=$null; Action='' }
    $dialog.Tag = $view
    $timer.Tag = $view
    $hasUpdate = [bool]$updateState.AvailableVersion
    $install.Visible = $hasUpdate
    $checkAgain.Visible = $hasUpdate
    $check.Visible = !$hasUpdate
    if ($hasUpdate -and !$last.message) {
        $status.Text = "AI Station $($updateState.AvailableVersion) is available. Download and install when you are ready."
    }
    $dialog.ActiveControl = if ($hasUpdate) { $install } else { $check }

    foreach ($button in @($check,$checkAgain,$install)) {
        $button.Tag = $view
        $button.Add_Click({ param($sender,$eventArgs)
            $view = $sender.Tag
            $action = if ($sender -eq $view.Install) { 'Prepare' } else { 'Check' }
            Start-StationAboutAction $view $action
        })
    }
    $timer.Add_Tick({ param($sender,$eventArgs)
        $view = $sender.Tag
        $job = $view.Job
        if (!(Test-StationUpdateJobComplete $job)) { return }
        $sender.Stop()
        $view.Job = $null
        foreach ($button in @($view.Check,$view.Install,$view.CheckAgain,$view.Close)) { $button.Enabled = $true }
        try {
            $result = Receive-StationUpdateJob $job
            if ($result.status -eq 'ready') {
                if (!$result.setupPath -or $result.sha256 -notmatch '^[a-fA-F0-9]{64}$' -or
                    $result.version -notmatch '^\d+\.\d+\.\d+(\.\d+)?$' -or [Version]$result.version -le [Version]$AppVersion) {
                    throw 'The downloaded installer did not pass the update handoff checks.'
                }
                $view.Status.Text = "Installing $($result.version). AI Station will reopen when setup finishes."
                $worker = Start-StationUpdateWorker @('-Action','Apply','-ParentPid',[string]$PID,
                    '-SetupPath',[string]$result.setupPath,'-ReleaseVersion',[string]$result.version,'-Sha256',[string]$result.sha256)
                $worker.Dispose()
                $view.Dialog.DialogResult = 'OK'
                $view.Dialog.Close()
            } else {
                Set-StationUpdateNotice $result
                if ($view.Action -eq 'Check') {
                    $updateState.NextCheck = [DateTimeOffset]::FromUnixTimeSeconds([long]$result.checkedAt).AddDays(1)
                    $updateState.Retry = $false
                }
                $hasUpdate = [bool]$updateState.AvailableVersion
                $view.Install.Visible = $hasUpdate
                $view.CheckAgain.Visible = $hasUpdate
                $view.Check.Visible = !$hasUpdate
                $view.Status.Text = [string]$result.message
                $view.Status.ForeColor = $theme.Secondary
            }
        } catch {
            $view.Status.Text = $_.Exception.Message
            $view.Status.ForeColor = $theme.Alert
        }
    })
    $dialog.Add_FormClosing({ param($sender,$eventArgs)
        if ($sender.Tag.Job) { $eventArgs.Cancel = $true }
    })
    $dialog.Add_FormClosed({ param($sender,$eventArgs) $sender.Tag.Timer.Dispose() })
    return $dialog
}

function Show-StationAbout([switch]$InstallAvailable) {
    $dialog = New-StationAboutDialog
    if ($InstallAvailable) {
        $dialog.Add_Shown({ param($sender,$eventArgs) Start-StationAboutAction $sender.Tag 'Prepare' })
    }
    $updateState.DialogOpen = $true
    try { $result = $dialog.ShowDialog($form) }
    finally {
        $updateState.DialogOpen = $false
        $dialog.Dispose()
    }
    if ($result -eq 'OK') { $form.Close() }
}

$updateButton.Add_Click({ Show-StationAbout -InstallAvailable })
$updateMonitor.Add_Tick({ Invoke-StationUpdateMonitor })
$form.Add_Shown({
    $last = Read-StationUpdateResult
    if ($last.message) { Set-StationFeedback ([string]$last.message) -Source 'Services' }
    try {
        $cached = Get-Item -LiteralPath $updateNoticePath -ErrorAction Stop
        if ($cached.Length -lt 4096 -and !($cached.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            Set-StationUpdateNotice (Get-Content -LiteralPath $updateNoticePath -Raw -Encoding UTF8 | ConvertFrom-Json)
        }
    } catch { }
    Invoke-StationUpdateMonitor
    $updateMonitor.Start()
})
$form.Add_FormClosed({
    $updateMonitor.Dispose()
    if ($updateState.Job) { $updateState.Job.Process.Dispose() }
})
