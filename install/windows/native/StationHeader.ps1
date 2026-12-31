# Always-available controls for the scheduled Windows services owned by this installation.
$powerScript = Join-Path $PSScriptRoot 'StationPower.ps1'
$stationPower = @{ Job=$null; Status=$null; StatusError=$false }
$powerTimer = [Windows.Forms.Timer]::new()
$powerTimer.Interval = 200
$powerMonitor = [Windows.Forms.Timer]::new()
$powerMonitor.Interval = 30000
$powerMenu = [AIStation.Visual.StationPopup]::new()
$powerMenu.Renderer = [AIStation.Visual.StationMenuRenderer]::new()
$powerMenu.ShowImageMargin = $false
$powerMenu.Font = New-StationFont 11
$powerTooltip = [Windows.Forms.ToolTip]::new()
$powerTooltip.SetToolTip($powerStart,'Start managed Windows services (Core and configured always-on services). ComfyUI remains on demand.')
$powerTooltip.SetToolTip($powerStop,'Stop the running managed Windows services. ComfyUI is included only if it is currently running.')
$powerTooltip.SetToolTip($powerRestart,'Restart the running managed Windows services, including the shared Core service.')
$powerTooltip.SetToolTip($powerStatus,'View managed Windows services first, then the separate local endpoint health summary.')
function Add-PowerMenuLabel([string]$Text,[Drawing.Color]$Color) {
    $item = [Windows.Forms.ToolStripLabel]::new($Text)
    $item.ForeColor = $Color
    $item.AccessibleRole = 'StaticText'
    [void]$powerMenu.Items.Add($item)
}
$powerStatus.Add_Click({
    if ($powerMenu.Visible) { $powerMenu.ToggleFor($powerStatus); return }
    foreach ($item in @($powerMenu.Items)) { $item.Dispose() }
    Add-PowerMenuLabel 'Managed Windows services' $theme.AccentText
    if ($stationPower.StatusError) { Add-PowerMenuLabel 'Status unavailable. Choose Refresh to retry.' $theme.Alert }
    elseif (!$stationPower.Status) { Add-PowerMenuLabel 'Checking Windows services…' $theme.Secondary }
    foreach ($task in @($stationPower.Status.components | Where-Object owned)) {
        $title = switch ($task.service) {
            'Core' { 'Core · llama.cpp, LiteLLM and speech recognition' }
            'Media' { 'ComfyUI' }
            'DesktopPilot' { 'Open WebUI' }
            'OpenWebUI' { 'Open WebUI' }
            'Retrieval' { 'Retrieval · embeddings and reranker' }
            'Voice' { 'Piper voice' }
            'Workflows' { 'n8n' }
            default { $task.service }
        }
        $caption = if ($task.running) { 'Running' } elseif ($task.service -eq 'Media') { 'On demand' } else { 'Stopped' }
        Add-PowerMenuLabel "$title  ·  $caption" $(if ($task.running) { $theme.Online } else { $theme.Secondary })
    }
    $endpoints = @($toolInventoryCards | Where-Object { $_.Target.HealthUrl })
    $ready = @($endpoints | Where-Object State -eq 'Ready').Count
    Add-PowerMenuLabel "Local endpoints: $ready of $($endpoints.Count) ready" $theme.Secondary
    Add-PowerMenuLabel 'One Windows service may host several endpoints; counts are separate.' $theme.Secondary
    [void]$powerMenu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
    $refresh = $powerMenu.Items.Add('Refresh service status')
    $refresh.ForeColor = $theme.Ink
    $refresh.Add_Click({ Invoke-StationPower 'Status'; Start-ToolHealthCheck })
    $copy = $powerMenu.Items.Add('Copy service status')
    $copy.ForeColor = $theme.Ink
    $copy.Enabled = [bool]($stationPower.Status -and !$stationPower.StatusError)
    $copy.Add_Click({
        $status = $stationPower.Status
        if (!$status) { return }
        $lines = @("AI Station $AppVersion", "$($status.runningCount) of $($status.ownedCount) Windows services running")
        foreach ($entry in $toolInventoryCards) {
            if ($entry.Target.HealthUrl) { $lines += "$($entry.Component.name): $($entry.State)" }
        }
        try {
            [Windows.Forms.Clipboard]::SetText($lines -join [Environment]::NewLine)
            Set-StationFeedback 'Service status copied.' -Source 'Services'
        } catch { Show-Error 'The clipboard is unavailable.' }
    })
    $powerMenu.ToggleFor($powerStatus)
})
$powerHover = @{ DisabledButton=$null }
$powerActions.Add_MouseMove({
    param($panel,$eventArgs)
    $button = $panel.GetChildAtPoint($eventArgs.Location)
    if (!$button -or $button.Enabled) { $button = $null }
    if ($button -eq $powerHover.DisabledButton) { return }
    if ($powerHover.DisabledButton) { $powerTooltip.Hide($panel) }
    $powerHover.DisabledButton = $button
    if ($button) {
        $reason = if ($stationPower.Job) { 'A service operation is in progress.' }
            elseif (!$stationPower.Status -or !$stationPower.Status.ownedCount) { 'No managed Windows services are configured.' }
            elseif ($button -eq $powerStart) { 'The always-on services are already running.' }
            else { 'No managed services are running.' }
        $powerTooltip.Show("$($button.AccessibleName). $reason",$panel,$button.Left,$button.Bottom + 3,5000)
    }
})
$powerActions.Add_MouseLeave({
    param($panel,$eventArgs)
    if ($powerHover.DisabledButton) { $powerTooltip.Hide($panel); $powerHover.DisabledButton = $null }
})

function Set-PowerButtons {
    $status = $stationPower.Status
    $idle = !$stationPower.Job -and !$stationPower.StatusError
    $configured = $status -and $status.ownedCount -gt 0
    $components = if ($status) { @($status.components) } else { @() }
    $standby = @($components | Where-Object { $_.owned -and $_.available -and $_.service -ne 'Media' -and !$_.running }).Count
    $powerStart.Enabled = $idle -and $configured -and $standby -gt 0
    $powerStop.Enabled = $idle -and $configured -and $status.runningCount -gt 0
    $powerRestart.Enabled = $idle -and $configured -and $status.runningCount -gt 0
}

function Set-PowerDisplay($Status) {
    $stationPower.Status = $Status
    $stationPower.StatusError = $false
    $badge = if ($Status.runningCount -gt 0) { '●' } else { '○' }
    $powerStatus.Text = if ($Status.ownedCount) { "$badge  Windows $($Status.runningCount)/$($Status.ownedCount) running  ▾" } else { '○  No Windows tasks  ▾' }
    $powerStatus.AccessibleDescription = "$($Status.runningCount) of $($Status.ownedCount) managed Windows service tasks running; local endpoint health is shown separately."
    $powerStatus.ForeColor = if ($Status.runningCount -gt 0) { $theme.Online } else { $theme.Secondary }
    Set-PowerButtons
}

function Invoke-StationPower([string]$Action) {
    if ($stationPower.Job) { return }
    try {
        $info = [Diagnostics.ProcessStartInfo]::new()
        $info.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
        $info.Arguments = Join-WindowsArguments @('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned',
            '-File',$powerScript,'-InstallRoot',$InstallRoot,'-Action',$Action)
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $process = [Diagnostics.Process]::Start($info)
        $stationPower.Job = @{
            Action=$Action; Process=$process
            Stdout=$process.StandardOutput.ReadToEndAsync(); Stderr=$process.StandardError.ReadToEndAsync()
        }
        if ($Action -ne 'Status') {
            $powerStatus.ForeColor = $theme.AccentText
            $powerStatus.Text = switch ($Action) {
                'Start' { 'Starting Windows services…' }
                'Stop' { 'Stopping Windows services…' }
                'Restart' { 'Restarting Windows services…' }
            }
            Set-StationFeedback $powerStatus.Text -Busy -Source 'Services'
        }
        Set-PowerButtons
        $powerTimer.Start()
    } catch {
        $stationPower.Status = $null
        $stationPower.StatusError = $true
        $powerStatus.Text = 'Service status error  ▾'
        $powerStatus.AccessibleDescription = 'Service status error.'
        Set-PowerButtons
        if ($Action -ne 'Status') { Show-Error $_.Exception.Message }
    }
}

$powerTimer.Add_Tick({
    $job=$stationPower.Job
    if (!$job.Process.HasExited -or !$job.Stdout.IsCompleted -or !$job.Stderr.IsCompleted) { return }
    $powerTimer.Stop()
    $stationPower.Job=$null
    try {
        $result = $job.Stdout.GetAwaiter().GetResult() | ConvertFrom-Json
        if (!$result.ok -or $job.Process.ExitCode -ne 0) {
            $detail = $result.error
            if (!$detail) { $detail = $job.Stderr.GetAwaiter().GetResult().Trim() }
            throw $detail
        }
        $status = if ($job.Action -eq 'Status') { $result } else { $result.status }
        Set-PowerDisplay $status
        if ($job.Action -ne 'Status') {
            Set-StationFeedback "$($status.runningCount) of $($status.ownedCount) Windows services running. ComfyUI starts on demand." -Source 'Services'
            Refresh-Components
        }
    } catch {
        $stationPower.Status = $null
        $stationPower.StatusError = $true
        $powerStatus.Text='Status unavailable  ▾'
        $powerStatus.AccessibleDescription = 'Service status unavailable.'
        $powerStatus.ForeColor=$theme.Alert
        if ($job.Action -ne 'Status') { Set-StationFeedback 'Service operation failed.' -Source 'Services'; Show-Error $_.Exception.Message }
        Set-PowerButtons
    } finally { $job.Process.Dispose() }
})

$powerStart.Add_Click({ Invoke-StationPower 'Start' })
$powerStop.Add_Click({
    if ([Windows.Forms.MessageBox]::Show($form,'Stop the running managed Windows services? ComfyUI is included only if it is running. Requests and workflows will be interrupted.',
        'Stop AI Station','YesNo','Warning',[Windows.Forms.MessageBoxDefaultButton]::Button2) -eq 'Yes') { Invoke-StationPower 'Stop' }
})
$powerRestart.Add_Click({
    if ([Windows.Forms.MessageBox]::Show($form,'Restart the running managed Windows services? The shared Core service hosts llama.cpp, LiteLLM and speech recognition. Requests and workflows will be interrupted.',
        'Restart AI Station','YesNo','Warning',[Windows.Forms.MessageBoxDefaultButton]::Button2) -eq 'Yes') { Invoke-StationPower 'Restart' }
})
$powerMonitor.Add_Tick({ Invoke-StationPower 'Status' })
$form.Add_Shown({ Invoke-StationPower 'Status'; $powerMonitor.Start() })
$form.Add_FormClosed({ $powerTimer.Dispose(); $powerMonitor.Dispose(); $powerTooltip.Dispose(); $powerMenu.Dispose() })
Set-PowerButtons
