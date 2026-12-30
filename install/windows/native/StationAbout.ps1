# About and the opt-in Windows update action.
$stationUpdater = Join-Path $PSScriptRoot '../Update-AIStationWindows.ps1'
$updateResultPath = Join-Path $stateRoot 'updates/result.json'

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
    return [Diagnostics.Process]::Start($info)
}

function Read-StationUpdateResult {
    if (!(Test-Path -LiteralPath $updateResultPath -PathType Leaf)) { return }
    try {
        $result = Get-Content -LiteralPath $updateResultPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($result.status -eq 'applied' -and [version]$result.version -ne [version]$AppVersion) { return }
        $result
    } catch {}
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

    $email = 'Ramtin.karbaschi@gmail.com'
    $repository = 'https://github.com/Ramtin-Karbaschi/ai-station'
    $contact = @(
        @{ Caption='GitHub (external)'; Text=$repository; Target=$repository; Y=103; Description='Opens the AI Station repository in your default browser.' },
        @{ Caption='Email'; Text=$email; Target=('mailto:' + $email); Y=135; Description='Opens a new message in your default mail app.' }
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
    $check = New-Button 'Check for updates' 152 -Primary
    $check.Location = [Drawing.Point]::new(24,268)
    $close = New-Button 'Close' 86
    $close.Location = [Drawing.Point]::new(360,268)
    $close.DialogResult = 'Cancel'
    $dialog.CancelButton = $close
    $dialog.Controls.AddRange(@($heading,$status,$check,$close))

    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 220
    $view = @{ Dialog=$dialog; Check=$check; Close=$close; Status=$status; Timer=$timer; Job=$null }
    $dialog.Tag = $view
    $timer.Tag = $view
    $check.Tag = $view
    $dialog.ActiveControl = $check

    $check.Add_Click({ param($sender,$eventArgs)
        $view = $sender.Tag
        if ($componentLifecycle.Job -or $script:pendingService -or $script:toolRestartJob -or
            ($stationPower.Job -and $stationPower.Job.Action -ne 'Status') -or
            $modelBrowser.Job.Action -in @('HubDownload','MediaDownload','ActivateLocal','RemoveLocal','SwitchRouter')) {
            $view.Status.Text = 'Wait for the active tool or model operation to finish, then check again.'
            $view.Status.ForeColor = $theme.Alert
            return
        }
        try {
            $process = Start-StationUpdateWorker @('-Action','Prepare') -Capture
            $view.Job = @{
                Process=$process
                Output=$process.StandardOutput.ReadToEndAsync()
                Error=$process.StandardError.ReadToEndAsync()
            }
            $view.Check.Enabled = $false
            $view.Close.Enabled = $false
            $view.Status.Text = 'Checking for app updates. If available, the AI Station installer is downloaded and verified here.'
            $view.Status.ForeColor = $theme.Secondary
            $view.Timer.Start()
        } catch {
            $view.Status.Text = 'Windows could not start the update checker.'
            $view.Status.ForeColor = $theme.Alert
        }
    })
    $timer.Add_Tick({ param($sender,$eventArgs)
        $view = $sender.Tag
        $job = $view.Job
        if (!$job -or !$job.Process.HasExited -or !$job.Output.IsCompleted -or !$job.Error.IsCompleted) { return }
        $sender.Stop()
        $view.Job = $null
        $view.Check.Enabled = $true
        $view.Close.Enabled = $true
        try {
            $result = $job.Output.GetAwaiter().GetResult() | ConvertFrom-Json
            if (!$result) { throw 'The update checker did not return a result.' }
            if ($job.Process.ExitCode -ne 0 -or !$result.ok) { throw $(if ($result.message) { [string]$result.message } else { 'The update check failed.' }) }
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
                $view.Status.Text = [string]$result.message
                $view.Status.ForeColor = $theme.Secondary
            }
        } catch {
            $view.Status.Text = $_.Exception.Message
            $view.Status.ForeColor = $theme.Alert
        } finally { $job.Process.Dispose() }
    })
    $dialog.Add_FormClosing({ param($sender,$eventArgs)
        if ($sender.Tag.Job) { $eventArgs.Cancel = $true }
    })
    $dialog.Add_FormClosed({ param($sender,$eventArgs) $sender.Tag.Timer.Dispose() })
    return $dialog
}

function Show-StationAbout {
    $dialog = New-StationAboutDialog
    try { $result = $dialog.ShowDialog($form) } finally { $dialog.Dispose() }
    if ($result -eq 'OK') { $form.Close() }
}

$form.Add_Shown({
    $last = Read-StationUpdateResult
    if ($last.message) { Set-StationFeedback ([string]$last.message) -Source 'Services' }
})
