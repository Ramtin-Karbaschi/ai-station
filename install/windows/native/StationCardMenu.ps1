# Context actions are scoped to the tool whose overflow button opened the menu.
. (Join-Path $PSScriptRoot 'StationContinueTeam.ps1')
$toolCardMenu = [AIStation.Visual.StationPopup]::new()
$toolCardMenu.Renderer = [AIStation.Visual.StationMenuRenderer]::new()
$toolCardMenu.BackColor = $theme.Surface
$toolCardMenu.ForeColor = $theme.Ink
$toolCardMenu.Font = New-StationFont 11
$toolCardMenu.ShowImageMargin = $false
$toolRestartTimer = [Windows.Forms.Timer]::new()
$toolRestartTimer.Interval = 250
$script:toolRestartJob = $null

function Add-ToolMenuItem($Collection,[string]$Label,[string]$Action,$Selection) {
    $item = $Collection.Add($Label)
    $item.ForeColor = $theme.Ink
    $item.Tag = @{ Action=$Action; Selection=$Selection }
    $item.Add_Click({ param($sender,$eventData)
        $data = $sender.Tag
        try {
            switch ($data.Action) {
                'Restart' { Restart-SelectedTool $data.Selection }
                'Refresh' { Invoke-ToolManagement 'Inventory' $null }
                'CopyEndpoint' {
                    $url = $data.Selection.Target.WebUrl
                    if (!$url) { throw 'This tool has no local web address.' }
                    [Windows.Forms.Clipboard]::SetText($url)
                    $componentFooter.Text = 'Local address copied.'
                }
                'CopyGateway' {
                    [Windows.Forms.Clipboard]::SetText("http://127.0.0.1:$((Get-NativePortMap).Api)/v1")
                    $componentFooter.Text = 'Gateway address copied.'
                }
                'CopyOpenWebUI' {
                    [Windows.Forms.Clipboard]::SetText("http://127.0.0.1:$((Get-NativePortMap).Pilot)/")
                    $componentFooter.Text = 'Open WebUI address copied.'
                }
                'CopyKey' {
                    $keyPath = Join-Path $stateRoot 'api-key.dpapi'
                    if (!(Test-Path -LiteralPath $keyPath -PathType Leaf)) { throw 'The core has not generated a local key yet.' }
                    $secret = (Get-Content -LiteralPath $keyPath -Raw).Trim() | ConvertTo-SecureString
                    $credential = [pscredential]::new('ai-station',$secret)
                    [Windows.Forms.Clipboard]::SetText($credential.GetNetworkCredential().Password)
                    $componentFooter.Text = 'Local gateway key copied.'
                }
                'Continue' { Start-ContinueConfiguration }
                'ContinueTeam' { Show-StationContinueTeam }
                default { Invoke-SelectedToolAction $data.Selection $data.Action }
            }
        } catch { Show-Error $_.Exception.Message }
    })
    return $item
}

function Show-ToolCardMenu($Anchor) {
    if ($toolCardMenu.Visible -and $toolCardMenu.SourceControl -eq $Anchor) {
        $toolCardMenu.ToggleFor($Anchor)
        return
    }
    foreach ($old in @($toolCardMenu.Items)) { $old.Dispose() }
    $selection = $Anchor.Tag
    $component = $selection.Component
    if ($component.id -eq 'vscode-continue' -and $selection.Installed) {
        $team = Add-ToolMenuItem $toolCardMenu.Items 'Launch parallel team…' 'ContinueTeam' $selection
        $team.Enabled = !$script:continueTeamJob
    }
    $selectTask = [string]$selection.Target.ServiceTaskName
    if ($selectTask -or ($selection.Installed -and $selection.Target.ManagedOpenWebUI)) {
        $caption = if ($selectTask -like 'AI Station Native Core*') { 'Restart core (llama.cpp, LiteLLM, speech)' } else { 'Restart this service' }
        $entry = Add-ToolMenuItem $toolCardMenu.Items $caption 'Restart' $selection
        $entry.Enabled = !$script:pendingService -and !$script:toolRestartJob
    }
    $connectionIds = @('llama-cpp','litellm','open-webui','tether','berd','n8n','vscode-continue','embedding','reranker','voice')
    if ($selection.Installed -and ($selection.Target.WebUrl -or $component.id -in $connectionIds)) {
        $options = [Windows.Forms.ToolStripMenuItem]::new('Connection')
        $options.ForeColor = $theme.Ink
        [void]$toolCardMenu.Items.Add($options)
        if ($selection.Target.WebUrl) { $null = Add-ToolMenuItem $options.DropDownItems 'Copy tool address' 'CopyEndpoint' $selection }
        if ($component.id -eq 'tether') { $null = Add-ToolMenuItem $options.DropDownItems 'Copy Open WebUI address' 'CopyOpenWebUI' $selection }
        elseif ($component.id -in $connectionIds) { $null = Add-ToolMenuItem $options.DropDownItems 'Copy gateway address' 'CopyGateway' $selection }
        if ($component.id -in @('litellm','berd','n8n','vscode-continue')) { $null = Add-ToolMenuItem $options.DropDownItems 'Copy local API key' 'CopyKey' $selection }
        if ($component.id -eq 'vscode-continue') {
            $entry = Add-ToolMenuItem $options.DropDownItems 'Repair Continue connection' 'Continue' $selection
            $entry.Enabled = !$componentLifecycle.Job
        }
    }
    if ($component.removeSupported) {
        # Keep the destructive action visually and spatially separate from
        # refresh/details, and name the affected tool in the menu itself.
        [void]$toolCardMenu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
        $remove = Add-ToolMenuItem $toolCardMenu.Items "Remove $($component.name)…" 'Remove' $selection
        $remove.ForeColor = $theme.Danger
        $remove.Enabled = !$componentLifecycle.Job
    }
    $refresh = Add-ToolMenuItem $toolCardMenu.Items 'Refresh status' 'Refresh' $selection
    $refresh.Enabled = !$componentLifecycle.Job
    $null = Add-ToolMenuItem $toolCardMenu.Items 'Details' 'Info' $selection
    $toolCardMenu.ToggleFor($Anchor)
}

function Restart-SelectedTool($Selection) {
    if (!$Selection -or $script:pendingService -or $script:toolRestartJob) { return }
    $task = Get-ValidatedServiceTask $Selection.Target
    $managedWeb = $Selection.Installed -and $Selection.Target.ManagedOpenWebUI
    if (!$task -and !$managedWeb) { throw 'This item has no verified Windows service.' }
    $name = $Selection.Component.name
    $scope = if ($task.TaskName -like 'AI Station Native Core*') {
        'This restarts the shared Core service used by llama.cpp, LiteLLM and speech recognition.'
    } else { 'Only this managed Windows service will be restarted.' }
    if ([Windows.Forms.MessageBox]::Show($form,"Restart $name?`r`n$scope`r`nRequests in progress may be interrupted.",
        'Restart service','YesNo','Question',[Windows.Forms.MessageBoxDefaultButton]::Button2) -ne 'Yes') { return }
    $operation = @{ Selection=$Selection; StopProcess=$null; Deadline=[DateTime]::UtcNow.AddSeconds(35); ManagedWeb=$managedWeb }
    if ($managedWeb) {
        $args = Join-WindowsArguments ($Selection.Target.Arguments + @('-Action','Restart'))
        $operation.StopProcess = Start-Process -FilePath $Selection.Target.FilePath -ArgumentList $args -WindowStyle Hidden -PassThru
    } elseif ($task.State -eq 'Running') {
        $service = switch -Wildcard ($task.TaskName) { 'AI Station Native Core*' {'Core'} 'AI Station Native Media*' {'Media'} default {''} }
        if ($service) {
            $path = Join-Path $InstallRoot 'install/windows/Start-AIStationWindows.ps1'
            $args = Join-WindowsArguments @('-NoProfile','-ExecutionPolicy','RemoteSigned','-File',$path,'-Action','Stop','-Service',$service,'-InstallRoot',$InstallRoot)
            $operation.StopProcess = Start-Process -FilePath (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe') -ArgumentList $args -WindowStyle Hidden -PassThru
        } else { Stop-ScheduledTask -InputObject $task -ErrorAction Stop }
    }
    $script:toolRestartJob = $operation
    $componentFooter.Text = "Restarting $name…"
    $toolRestartTimer.Start()
}
$toolRestartTimer.Add_Tick({
    $operation = $script:toolRestartJob
    $data = $operation.Selection
    try {
        if ($operation.ManagedWeb) {
            if (!$operation.StopProcess.HasExited) { return }
            if ($operation.StopProcess.ExitCode -ne 0) { throw 'Open WebUI could not restart. Check that the selected port is available.' }
            $toolRestartTimer.Stop()
            $script:toolRestartJob = $null
            Wait-ForLaunchTarget $data.Target ([string]$data.Component.name) -ReadyOnly
            return
        }
        $task = Get-ValidatedServiceTask $data.Target
        if (!$task) { throw 'The service task is no longer available.' }
        if ($operation.StopProcess -and $operation.StopProcess.HasExited -and $operation.StopProcess.ExitCode -ne 0) {
            throw 'The service did not accept the stop request.'
        }
        if ($task.State -eq 'Running') {
            if ([DateTime]::UtcNow -gt $operation.Deadline) { throw 'The service did not finish stopping.' }
            return
        }
        $toolRestartTimer.Stop()
        $script:toolRestartJob = $null
        if (!(Start-ValidatedService $data.Target)) { throw 'The managed service task was not found.' }
        Wait-ForLaunchTarget $data.Target ([string]$data.Component.name) -ReadyOnly
    } catch {
        $toolRestartTimer.Stop()
        $script:toolRestartJob = $null
        Show-Error $_.Exception.Message
    } finally {
        if (!$script:toolRestartJob -and $operation.StopProcess) { $operation.StopProcess.Dispose() }
    }
})

function Start-ContinueConfiguration {
    if ($script:continueConfigJob) { return }
    $helper = Join-Path $InstallRoot 'install/windows/Configure-AIStationNativeContinue.ps1'
    $arguments = Join-WindowsArguments @('-NoProfile','-ExecutionPolicy','RemoteSigned','-File',$helper,'-InstallRoot',$InstallRoot,'-Apply')
    $process = Start-Process -FilePath (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe') -ArgumentList $arguments -WindowStyle Hidden -PassThru
    $script:continueConfigJob = $process
    $continueConfigTimer.Start()
    $componentFooter.Text = 'Checking the Continue connection…'
}
$continueConfigTimer = [Windows.Forms.Timer]::new()
$continueConfigTimer.Interval = 250
$continueConfigTimer.Add_Tick({
    if (!$script:continueConfigJob.HasExited) { return }
    $continueConfigTimer.Stop()
    $code = $script:continueConfigJob.ExitCode
    $script:continueConfigJob.Dispose()
    $script:continueConfigJob = $null
    if ($code -eq 0) { $componentFooter.Text = 'Continue is configured for the local gateway.' }
    else { Show-Error 'Continue could not be configured. Start the core with a local model and check the Continue installation.' }
})
$form.Add_FormClosed({
    $toolCardMenu.Dispose()
    $toolRestartTimer.Dispose()
    $continueConfigTimer.Dispose()
})
