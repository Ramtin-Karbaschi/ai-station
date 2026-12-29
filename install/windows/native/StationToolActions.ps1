# Long-running install/remove and transcription jobs execute in child processes.
$componentManagerPath = Join-Path $PSScriptRoot 'StationComponents.ps1'
$speechWorkerPath = Join-Path $PSScriptRoot 'StationTranscription.ps1'
$componentLifecycle = @{ Job=$null; Inventory=$null }
$componentTimer = [Windows.Forms.Timer]::new()
$componentTimer.Interval = 250

function Start-StationToolWorker([string]$Path,[string[]]$Arguments,[hashtable]$Environment = @{}) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Required helper is missing: $([IO.Path]::GetFileName($Path))." }
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
    $info.Arguments = Join-WindowsArguments (@('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File',$Path,'-InstallRoot',$InstallRoot) + $Arguments)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    # This worker runs Windows PowerShell 5.1 even when the app was launched through pwsh.
    $info.EnvironmentVariables.Remove('PSModulePath')
    foreach ($key in $Environment.Keys) { $info.EnvironmentVariables[$key] = [string]$Environment[$key] }
    $process = [Diagnostics.Process]::Start($info)
    [pscustomobject]@{Process=$process;Output=$process.StandardOutput.ReadToEndAsync();Errors=$process.StandardError.ReadToEndAsync()}
}

function Test-StationToolWorker($Worker) {
    $Worker.Process.HasExited -and $Worker.Output.IsCompleted -and $Worker.Errors.IsCompleted
}

function Receive-StationToolWorker($Worker) {
    $raw = $Worker.Output.GetAwaiter().GetResult()
    $json = ($raw -split '\r?\n' | Where-Object { $_.TrimStart().StartsWith('{') } | Select-Object -Last 1)
    if (!$json) { throw 'The worker did not report a result. Refresh the tools and try again.' }
    $result = $json | ConvertFrom-Json
    if (!$result.ok -or $Worker.Process.ExitCode -ne 0) {
        if ($result.error) { throw [string]$result.error }
        throw 'The requested operation did not complete.'
    }
    return $result
}

function Get-ToolInventoryRows {
    if ($componentLifecycle.Inventory) { return $componentLifecycle.Inventory.components }
    return $script:manifest.Components
}

function Get-ToolManagementReason($Component) {
    if ($Component.protected -or $Component.required) {
        return 'Required by AI Station. Use Repair if its package is missing or incomplete.'
    }
    if ($Component.reason) { return [string]$Component.reason }
    if ($Component.id -in @('asr','voice','embedding','reranker')) {
        return 'This service uses the installed runtime and managed model files.'
    }
    if ($Component.installed -and $Component.ownership -ne 'managed') {
        return 'This application is shared with Windows. Manage it in Windows Installed apps.'
    }
    return 'No separate management action is available for this component.'
}

function Invoke-ToolManagement([string]$Action,$Component) {
    if ($componentLifecycle.Job) { return }
    $arguments = @('-Action',$Action)
    if ($Component) { $arguments += @('-ComponentId',[string]$Component.id) }
    if ($Action -eq 'Remove') { $arguments += '-StopIfRunning' }
    try {
        $worker = Start-StationToolWorker $componentManagerPath $arguments
        $componentLifecycle.Job = @{Action=$Action;Component=$Component;Worker=$worker}
        $componentFooter.Text = switch ($Action) {
            'Inventory' { 'Checking installed tools…' }
            'Install' { "Installing $($Component.name)…" }
            'Remove' { "Removing $($Component.name)…" }
        }
        $componentTimer.Start()
        if ($Action -ne 'Inventory') { Refresh-Components }
    } catch { $componentFooter.Text=$_.Exception.Message }
}

$componentTimer.Add_Tick({
    $job = $componentLifecycle.Job
    if (!$job -or !(Test-StationToolWorker $job.Worker)) { return }
    $componentTimer.Stop()
    $componentLifecycle.Job=$null
    $notice=''
    try {
        $result = Receive-StationToolWorker $job.Worker
        if ($job.Action -eq 'Inventory') { $componentLifecycle.Inventory=$result; Set-StationFeedback '' -Source 'Tools' }
        else {
            if ($result.inventory -and $result.inventory.components) { $componentLifecycle.Inventory=$result.inventory }
            $notice = if ($job.Action -eq 'Remove') { "$($job.Component.name) removed." }
                elseif ($job.Component.id -eq 'asr') { 'Speech models installed. Restart the core to start transcription.' }
                else { "$($job.Component.name) is ready." }
        }
        Refresh-Components
        if ($job.Action -ne 'Inventory' -and !$result.inventory) { Invoke-ToolManagement 'Inventory' $null }
        if ($notice) { $componentFooter.Text=$notice }
    } catch {
        Refresh-Components
        $componentFooter.Text=$_.Exception.Message
        if ($job.Action -ne 'Inventory') { Show-Error $_.Exception.Message }
    } finally {
        $job.Worker.Process.Dispose()
    }
})

function Invoke-SelectedToolAction($Selection,[string]$Action) {
    if (!$Selection) { return }
    Select-ComponentCard $Selection
    switch ($Action) {
        'Open' { Open-SelectedComponent }
        'Info' { Show-Info (Get-ToolManagementReason $Selection.Component) }
        'Install' { Invoke-ToolManagement 'Install' $Selection.Component }
        'Remove' {
            $name = $Selection.Component.name
            $message = switch ($Selection.Component.uninstallKind) {
                'vendor' { "Open the Windows uninstaller for $name? Follow the uninstaller prompts to complete or cancel removal." }
                'extension' { 'Remove the Continue extension? Visual Studio Code and your project files will stay installed.' }
                default { "Remove $name from this installation? Its service may stop, and its user data will be kept." }
            }
            if ([Windows.Forms.MessageBox]::Show($form,$message,
                'Remove tool','YesNo','Question',[Windows.Forms.MessageBoxDefaultButton]::Button2) -eq 'Yes') {
                Invoke-ToolManagement 'Remove' $Selection.Component
            }
        }
    }
}

function Show-StationSpeechTool {
    $window = [Windows.Forms.Form]::new()
    $window.Text='Speech to text'
    $window.StartPosition='CenterParent'
    $window.ClientSize=[Drawing.Size]::new(610,390)
    $window.MinimumSize=[Drawing.Size]::new(440,280)
    $window.Font=New-StationFont 11
    $window.BackColor=$theme.Background
    $window.ForeColor=$theme.Ink
    $window.Icon=$form.Icon
    $layout=New-PageLayout $window @(40,45,0,52)
    $title=New-Label 'Transcribe an audio file' 17 -Heading
    $layout.Controls.Add($title,0,0)
    $summary=New-Label 'The recording is processed by the local speech engine.' 11
    $summary.AutoSize=$false
    $summary.Dock='Fill'
    $layout.Controls.Add($summary,0,1)
    $result=[Windows.Forms.RichTextBox]::new()
    $result.Dock='Fill'
    $result.ReadOnly=$true
    $result.BorderStyle='None'
    $result.BackColor=$theme.Surface
    $result.ForeColor=$theme.Ink
    $result.Font=New-StationFont 12
    $result.AccessibleName='Transcription result'
    $transcriptSurface=[Windows.Forms.Panel]::new()
    $transcriptSurface.Dock='Fill'
    $transcriptSurface.BackColor=$theme.Surface
    $transcriptSurface.Padding=[Windows.Forms.Padding]::new(12)
    $transcriptSurface.Controls.Add($result)
    $layout.Controls.Add($transcriptSurface,0,2)
    $actions=[Windows.Forms.FlowLayoutPanel]::new()
    $actions.Dock='Fill'
    $actions.Padding=[Windows.Forms.Padding]::new(0,6,0,0)
    $choose=New-Button 'Choose audio' 140 -Primary
    $copy=New-Button 'Copy transcript' 145
    $copy.Enabled=$false
    $actions.Controls.AddRange(@($choose,$copy))
    $layout.Controls.Add($actions,0,3)
    $timer=[Windows.Forms.Timer]::new()
    $timer.Interval=180
    $session=@{Window=$window;Summary=$summary;Result=$result;Choose=$choose;Copy=$copy;Timer=$timer;Worker=$null}
    $choose.Tag=$session
    $copy.Tag=$session
    $window.Tag=$session
    $script:speechDialog=$session
    $choose.Add_Click({ param($sender,$eventData)
        $session=$sender.Tag
        $pick=[Windows.Forms.OpenFileDialog]::new()
        $pick.Filter='Audio recordings|*.wav;*.mp3;*.m4a;*.flac;*.ogg;*.webm'
        $pick.Multiselect=$false
        try {
            if ($pick.ShowDialog($session.Window) -ne 'OK') { return }
            $session.Worker=Start-StationToolWorker $speechWorkerPath @('-AudioFile',$pick.FileName)
            $session.Summary.Text="Transcribing $([IO.Path]::GetFileName($pick.FileName))…"
            $session.Result.Clear()
            $session.Choose.Enabled=$false
            $session.Copy.Enabled=$false
            $session.Timer.Start()
        } catch { $session.Summary.Text=$_.Exception.Message } finally { $pick.Dispose() }
    })
    $copy.Add_Click({ param($sender,$eventData)
        try { [Windows.Forms.Clipboard]::SetText($sender.Tag.Result.Text); $sender.Tag.Summary.Text='Transcript copied.' }
        catch { $sender.Tag.Summary.Text='The clipboard is unavailable. Select and copy the transcript directly.' }
    })
    $timer.Add_Tick({
        $session=$script:speechDialog
        if (!(Test-StationToolWorker $session.Worker)) { return }
        $session.Timer.Stop()
        try {
            $answer=Receive-StationToolWorker $session.Worker
            $session.Result.Text=$answer.text
            $session.Copy.Enabled=[bool]$answer.text
            $session.Summary.Text=if ($answer.text) { 'Transcription complete.' } else { 'No speech was detected.' }
        } catch { $session.Summary.Text=$_.Exception.Message } finally {
            $session.Worker.Process.Dispose()
            $session.Worker=$null
            $session.Choose.Enabled=$true
        }
    })
    $window.Add_FormClosed({param($sender,$eventData)
        $session=$sender.Tag
        $session.Timer.Dispose()
        if ($session.Worker) {
            try { if (!$session.Worker.Process.HasExited) { $session.Worker.Process.Kill() } } catch {}
            $session.Worker.Process.Dispose()
        }
        $script:speechDialog=$null
    })
    [void]$window.ShowDialog($form)
    $window.Dispose()
}

$form.Add_Shown({ Invoke-ToolManagement 'Inventory' $null })
$form.Add_FormClosed({ $componentTimer.Dispose() })
