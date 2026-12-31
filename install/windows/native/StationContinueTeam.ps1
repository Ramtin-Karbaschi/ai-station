$continueTeamPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Start-AIStationContinueTeam.ps1'
$script:continueTeamJob = $null
$continueTeamTimer = [Windows.Forms.Timer]::new()
$continueTeamTimer.Interval = 250

function Show-StationContinueTeam {
    if ($script:continueTeamJob) { return }
    $probe = & $continueTeamPath -InstallRoot $InstallRoot -Action Inspect | ConvertFrom-Json
    if (!$probe.ok) { throw [string]$probe.error }

    $picker = [Windows.Forms.FolderBrowserDialog]::new()
    $picker.Description = 'Choose the project folder for the Continue team.'
    $picker.ShowNewFolderButton = $false
    try {
        if ($picker.ShowDialog($form) -ne 'OK') { return }
        $project = $picker.SelectedPath
    } finally { $picker.Dispose() }

    $window = [Windows.Forms.Form]::new()
    $window.Text = 'Continue parallel team'
    $window.StartPosition = 'CenterParent'
    $window.FormBorderStyle = 'FixedDialog'
    $window.ShowInTaskbar = $false
    $window.MaximizeBox = $false
    $window.MinimizeBox = $false
    $window.BackColor = $theme.Surface
    $window.ClientSize = [Drawing.Size]::new(520,305)
    $title = New-Label 'Choose a model for each role' 14 -Heading
    $title.Location = [Drawing.Point]::new(20,18)
    $summary = New-Label 'Each role opens in a separate VS Code window with a shared handoff folder.' 10
    $summary.AutoSize = $false
    $summary.SetBounds(20,48,480,38)
    $window.Controls.AddRange(@($title,$summary))

    $pickers = @{}
    $defaultModels = @(foreach ($group in $probe.routes | Group-Object server) {
        $route = $group.Group[0]
        for ($slot = 0; $slot -lt $route.slots; $slot++) { $route.alias }
    })
    $roleNames = @('Lead','Planner','Implementer')
    for ($index = 0; $index -lt $roleNames.Count; $index++) {
        $role = $roleNames[$index]
        $top = 91 + 46 * $index
        $label = New-Label $role 11 -Heading
        $label.Location = [Drawing.Point]::new(20,($top + 6))
        $select = [Windows.Forms.ComboBox]::new()
        $select.SetBounds(144,$top,356,32)
        $select.AccessibleName = "$role chat model"
        $select.DropDownStyle = 'DropDownList'
        $select.Font = New-StationFont 11
        $select.DisplayMember = 'label'
        $rows = @(foreach ($route in $probe.routes) {
            [pscustomobject]@{alias=$route.alias; label="$($route.alias) ($($route.slots) slots)"}
        })
        $select.Items.AddRange($rows)
        $recommended = $defaultModels[$index % $defaultModels.Count]
        $select.SelectedItem = $rows | Where-Object alias -eq $recommended | Select-Object -First 1
        $pickers[$role] = $select
        $window.Controls.AddRange(@($label,$select))
    }

    $cancel = New-Button 'Cancel' 104
    $cancel.SetBounds(396,247,104,36)
    $cancel.DialogResult = 'Cancel'
    $start = New-Button 'Open three windows' 174 -Primary
    $start.SetBounds(210,247,174,36)
    $start.DialogResult = 'OK'
    $window.CancelButton = $cancel
    $window.AcceptButton = $start
    $window.Controls.AddRange(@($cancel,$start))
    try {
        if ($window.ShowDialog($form) -ne 'OK') { return }
        $options = @('-Action','Launch','-WorkspaceRoot',$project,
            '-LeadModel',[string]$pickers.Lead.SelectedItem.alias,
            '-PlannerModel',[string]$pickers.Planner.SelectedItem.alias,
            '-ImplementerModel',[string]$pickers.Implementer.SelectedItem.alias)
        $script:continueTeamJob = Start-StationToolWorker $continueTeamPath $options
        $componentFooter.Text = 'Preparing three Continue windows...'
        $continueTeamTimer.Start()
    } finally { $window.Dispose() }
}

$continueTeamTimer.Add_Tick({
    if (!(Test-StationToolWorker $script:continueTeamJob)) { return }
    $continueTeamTimer.Stop()
    try {
        $result = Receive-StationToolWorker $script:continueTeamJob
        $componentFooter.Text = "Opened $($result.sessions.Count) Continue windows. Use Team handoff to share progress."
    } catch { Show-Error $_.Exception.Message }
    finally {
        $script:continueTeamJob.Process.Dispose()
        $script:continueTeamJob = $null
    }
})
$form.Add_FormClosed({
    $continueTeamTimer.Dispose()
    if ($script:continueTeamJob) { $script:continueTeamJob.Process.Dispose() }
})
