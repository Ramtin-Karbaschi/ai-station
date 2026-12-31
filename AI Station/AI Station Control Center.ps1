#Requires -Version 5.1
[CmdletBinding()]
param([switch]$StartChat, [switch]$SmokeTest)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'AI Station Manager.ps1') -LoadOnly
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = 'AI Station'
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object System.Drawing.Size(1080, 700)
$form.MinimumSize = New-Object System.Drawing.Size(790, 520)
$form.Font = New-Object System.Drawing.Font('Segoe UI', 10)
$form.AutoScaleMode = 'Dpi'
$form.BackColor = [System.Drawing.Color]::White
$form.Padding = New-Object System.Windows.Forms.Padding(16)
$webUi = 'http://127.0.0.1:3000'
$script:busy = $false
$script:lastCommandExit = 0
$script:actions = @(Get-AIStationActions | Where-Object { [string]$_.Id -ne '0' })
if ($script:actions.Count -eq 0) { throw 'No manager actions were loaded.' }

$layout = New-Object System.Windows.Forms.TableLayoutPanel
$layout.Dock = 'Fill'
$layout.ColumnCount = 1
$layout.RowCount = 4
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 60)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 48)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 34)))
$form.Controls.Add($layout)

$toolbar = New-Object System.Windows.Forms.FlowLayoutPanel
$toolbar.Dock = 'Fill'
$toolbar.WrapContents = $false
$layout.Controls.Add($toolbar, 0, 0)
$filters = New-Object System.Windows.Forms.FlowLayoutPanel
$filters.Dock = 'Fill'
$filters.WrapContents = $false
$layout.Controls.Add($filters, 0, 1)

function Add-StationButton {
    param($Parent, [string]$Text, [int]$Width = 118, [switch]$Primary)
    $item = New-Object System.Windows.Forms.Button
    $item.Text = $Text
    $item.Width = $Width
    $item.Height = 38
    $item.Margin = New-Object System.Windows.Forms.Padding(0, 3, 8, 3)
    $item.FlatStyle = 'Flat'
    $item.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F0F4F3')
    $item.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#15322F')
    $item.FlatAppearance.BorderColor = [System.Drawing.ColorTranslator]::FromHtml('#B6C7C3')
    if ($Primary) {
        $item.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#126D5E')
        $item.ForeColor = [System.Drawing.Color]::White
        $item.FlatAppearance.BorderSize = 0
    }
    $Parent.Controls.Add($item)
    return $item
}

$quick = Add-StationButton $toolbar 'Start and open chat' 185 -Primary
$open = Add-StationButton $toolbar 'Open chat' 108
$tether = Add-StationButton $toolbar 'Open Tether' 112
$check = Add-StationButton $toolbar 'Status' 90
$stop = Add-StationButton $toolbar 'Stop' 78
$clear = Add-StationButton $toolbar 'Clear output' 112

$searchLabel = New-Object System.Windows.Forms.Label
$searchLabel.Text = '&Search'
$searchLabel.AutoSize = $true
$searchLabel.Margin = New-Object System.Windows.Forms.Padding(0, 7, 4, 0)
$filters.Controls.Add($searchLabel)
$search = New-Object System.Windows.Forms.TextBox
$search.Width = 235
$search.AccessibleName = 'Search actions'
$filters.Controls.Add($search)
$category = New-Object System.Windows.Forms.ComboBox
$category.Width = 220
$category.DropDownStyle = 'DropDownList'
$category.AccessibleName = 'Action category'
[void]$category.Items.Add('All categories')
foreach ($group in @($script:actions.Category | Select-Object -Unique)) { [void]$category.Items.Add($group) }
$category.SelectedIndex = 0
$filters.Controls.Add($category)
$run = Add-StationButton $filters '&Run action' 110 -Primary

$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'
$split.Orientation = 'Vertical'
$layout.Controls.Add($split, 0, 2)
$entries = New-Object System.Windows.Forms.ListView
$entries.Dock = 'Fill'
$entries.View = 'Details'
$entries.FullRowSelect = $true
$entries.MultiSelect = $false
$entries.HideSelection = $false
$entries.AccessibleName = 'AI Station actions'
[void]$entries.Columns.Add('Action', 223)
[void]$entries.Columns.Add('Category', 160)
$split.Panel1.Controls.Add($entries)
$output = New-Object System.Windows.Forms.TextBox
$output.Dock = 'Fill'
$output.Multiline = $true
$output.ReadOnly = $true
$output.WordWrap = $false
$output.ScrollBars = 'Both'
$output.Font = New-Object System.Drawing.Font('Consolas', 10)
$output.AccessibleName = 'Operation output'
$split.Panel2.Controls.Add($output)
$status = New-Object System.Windows.Forms.Label
$status.Dock = 'Fill'
$status.TextAlign = 'MiddleLeft'
$status.Text = 'Ready'
$layout.Controls.Add($status, 0, 3)

function Add-StationOutput([string]$Text) {
    if (-not $Text) { return }
    $normalized = $Text -replace '\r?\n', [Environment]::NewLine
    $output.AppendText($normalized)
    if (-not $normalized.EndsWith([Environment]::NewLine)) { $output.AppendText([Environment]::NewLine) }
}

function Write-Host {
    param([Parameter(Position=0, ValueFromRemainingArguments)][object[]]$Object,
          [System.ConsoleColor]$ForegroundColor)
    Add-StationOutput ($Object -join ' ')
}

function Wait-ForEnter {}

function Read-Host {
    param([string]$Prompt)
    if ($Prompt -match '^Type (ADD|INSTALL|REMOVE|RESTORE)\b') {
        $answer = $Matches[1]
        $choice = [System.Windows.Forms.MessageBox]::Show($form, $Prompt, 'Confirm action',
            [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning,
            [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
        if ($choice -eq 'Yes') { return $answer }
        throw [System.OperationCanceledException]::new('Input cancelled by user.')
    }
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'AI Station input'
    $dialog.Font = $form.Font
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MinimizeBox = $false
    $dialog.MaximizeBox = $false
    $dialog.ClientSize = New-Object System.Drawing.Size(470, 130)
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Prompt
    $label.SetBounds(12, 12, 445, 22)
    $input = New-Object System.Windows.Forms.TextBox
    $input.AccessibleName = $Prompt
    $input.SetBounds(12, 37, 445, 28)
    $accept = New-Object System.Windows.Forms.Button
    $accept.Text = 'Continue'
    $accept.DialogResult = 'OK'
    $accept.SetBounds(245, 83, 100, 32)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.DialogResult = 'Cancel'
    $cancel.SetBounds(357, 83, 100, 32)
    $dialog.Controls.AddRange(@($label, $input, $accept, $cancel))
    $dialog.AcceptButton = $accept
    $dialog.CancelButton = $cancel
    try {
        if ($dialog.ShowDialog($form) -eq 'OK') { return $input.Text }
        throw [System.OperationCanceledException]::new('Input cancelled by user.')
    } finally { $dialog.Dispose() }
}

function Join-WindowsArgumentList([string[]]$Arguments) {
    return (($Arguments | ForEach-Object {
        if ($_ -and $_ -notmatch '[\s"]') { return $_ }
        $escaped = [regex]::Replace($_, '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1'
        '"' + $escaped + '"'
    }) -join ' ')
}

function Invoke-AIStation {
    param([Parameter(Mandatory)][string[]]$AiArgs)
    $command = New-Object System.Diagnostics.Process
    $command.StartInfo.FileName = (Get-Command wsl.exe -ErrorAction Stop).Source
    $command.StartInfo.Arguments = Join-WindowsArgumentList (@('-d', $Distro, '--user', 'root', '--', $AiPath) + $AiArgs)
    $command.StartInfo.UseShellExecute = $false
    $command.StartInfo.CreateNoWindow = $true
    $command.StartInfo.RedirectStandardOutput = $true
    $command.StartInfo.RedirectStandardError = $true
    $command.StartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $command.StartInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    try {
        if (-not $command.Start()) { throw 'Could not start the WSL command.' }
        $stdout = $command.StandardOutput.ReadToEndAsync()
        $stderr = $command.StandardError.ReadToEndAsync()
        while (-not $command.WaitForExit(90)) { [System.Windows.Forms.Application]::DoEvents() }
        Add-StationOutput ($stdout.GetAwaiter().GetResult())
        Add-StationOutput ($stderr.GetAwaiter().GetResult())
        $script:AiExitCode = $command.ExitCode
        if ($command.ExitCode -ne 0) {
            $script:lastCommandExit = $command.ExitCode
            Add-StationOutput "Command failed (exit $($command.ExitCode))."
        }
        return ($command.ExitCode -eq 0)
    } finally { $command.Dispose() }
}

function Update-ActionList {
    $entries.BeginUpdate()
    try {
        $entries.Items.Clear()
        $query = $search.Text.Trim()
        foreach ($action in $script:actions) {
            if ($category.SelectedIndex -gt 0 -and $action.Category -ne $category.SelectedItem) { continue }
            if ($query -and "$($action.Label) $($action.Category)".IndexOf($query, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $row = New-Object System.Windows.Forms.ListViewItem([string]$action.Label)
            [void]$row.SubItems.Add([string]$action.Category)
            $row.Tag = $action
            [void]$entries.Items.Add($row)
        }
        if ($entries.Items.Count -gt 0) { $entries.Items[0].Selected = $true }
    } finally { $entries.EndUpdate() }
    $run.Enabled = $entries.SelectedItems.Count -eq 1 -and -not $script:busy
}

function Test-WebUiReady {
    try {
        $reply = Invoke-WebRequest "$webUi/api/config" -UseBasicParsing -TimeoutSec 2
        return $reply.StatusCode -eq 200
    } catch { return $false }
}

function Open-WebUiAfterStart {
    if (-not (Test-WebUiReady)) {
        if (-not (Invoke-AIStation @('start'))) { return }
        $deadline = [DateTime]::UtcNow.AddMinutes(3)
        while ([DateTime]::UtcNow -lt $deadline -and -not (Test-WebUiReady)) {
            for ($i = 0; $i -lt 8; $i++) {
                [System.Windows.Forms.Application]::DoEvents()
                [System.Threading.Thread]::Sleep(80)
            }
        }
        if (-not (Test-WebUiReady)) { throw "Open WebUI did not become ready at $webUi." }
    }
    Start-Process $webUi
    Add-StationOutput "Open WebUI: $webUi"
}

function Invoke-ControlAction([string]$Id, [switch]$QuickStart) {
    if ($script:busy) { return }
    $action = $script:actions | Where-Object { [string]$_.Id -eq $Id } | Select-Object -First 1
    if (-not $action -and -not $QuickStart) { return }
    $label = if ($QuickStart) { 'Start and open chat' } else { $action.Label }
    if ($Id -in @('2', '3', '25', '27', '38', '47', '50')) {
        $message = switch ($Id) {
            '27' { 'Show LiteLLM admin sign-in details in this window?' }
            '38' { 'Reset the local Open WebUI password and show the new password in this window?' }
            default { "Continue with $label?" }
        }
        if ([System.Windows.Forms.MessageBox]::Show($form, $message, 'Confirm action',
                [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning,
                [System.Windows.Forms.MessageBoxDefaultButton]::Button2) -ne 'Yes') { return }
    }
    $script:busy = $true
    $script:lastCommandExit = 0
    $toolbar.Enabled = $false
    $filters.Enabled = $false
    $entries.Enabled = $false
    $status.Text = "Running $label..."
    $output.Clear()
    try {
        if ($QuickStart) { Open-WebUiAfterStart } else { Invoke-AIStationAction -Choice $Id | Out-Null }
        $status.Text = if ($script:lastCommandExit) { "$label failed ($script:lastCommandExit)" } else { "$label finished" }
    } catch {
        $script:lastCommandExit = 1
        $status.Text = "$label failed"
        Add-StationOutput $_.Exception.Message
    } finally {
        $script:busy = $false
        $toolbar.Enabled = $true
        $filters.Enabled = $true
        $entries.Enabled = $true
        $run.Enabled = $entries.SelectedItems.Count -eq 1
    }
}

$search.Add_TextChanged({ Update-ActionList })
$category.Add_SelectedIndexChanged({ Update-ActionList })
$entries.Add_SelectedIndexChanged({ $run.Enabled = $entries.SelectedItems.Count -eq 1 -and -not $script:busy })
$run.Add_Click({ if ($entries.SelectedItems.Count) { Invoke-ControlAction $entries.SelectedItems[0].Tag.Id } })
$entries.Add_DoubleClick({ $run.PerformClick() })
$entries.Add_KeyDown({ param($sender, $event) if ($event.KeyCode -eq 'Enter') {
    $event.Handled = $true
    $event.SuppressKeyPress = $true
    $run.PerformClick()
} })
$quick.Add_Click({ Invoke-ControlAction -QuickStart })
$open.Add_Click({ Invoke-ControlAction '6' })
$tether.Add_Click({
    $path = Join-Path $env:LOCALAPPDATA 'Programs\tether\tether.exe'
    try {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw 'Tether was not found in the default per-user install folder.'
        }
        Start-Process -FilePath $path
        $status.Text = 'Tether opened. Select the paired device in Open WebUI.'
    } catch {
        $status.Text = 'Tether could not open.'
        Add-StationOutput $_.Exception.Message
    }
})
$check.Add_Click({ Invoke-ControlAction '4' })
$stop.Add_Click({ Invoke-ControlAction '2' })
$clear.Add_Click({ $output.Clear() })
$form.Add_FormClosing({ param($sender, $event) if ($script:busy) { $event.Cancel = $true } })
$form.Add_Shown({
    $split.SplitterDistance = [Math]::Min(395, $split.Width - 150)
    if ($StartChat) { Invoke-ControlAction -QuickStart }
})
Update-ActionList

if ($SmokeTest) {
    $expected = @($script:actions.Id | Sort-Object -Unique).Count
    if ($entries.Items.Count -ne $expected -or $expected -lt 51) { throw 'Manager action catalog is incomplete.' }
    $dispatcher = (Get-Command Invoke-AIStationAction).ScriptBlock.Ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.SwitchStatementAst]
    }, $true)
    $dispatchIds = @($dispatcher.Clauses | ForEach-Object { $_.Item1.Value } | Where-Object { $_ -ne '0' })
    if (Compare-Object $dispatchIds $script:actions.Id) { throw 'Manager commands and Control Center actions differ.' }
    $search.Text = 'status'
    if ($entries.Items.Count -eq 0 -or $entries.Items.Count -ge $expected) { throw 'Action search is not working.' }
    $search.Clear()
    Invoke-ControlAction '4'
    if ($script:lastCommandExit -or $output.Text -notmatch '=== Platform ===') {
        $details = if ($output.Text.Length -gt 600) { $output.Text.Substring(0, 600) } else { $output.Text }
        throw "The native Status action failed (exit $script:lastCommandExit). $details"
    }
    $form.Dispose()
    Microsoft.PowerShell.Utility\Write-Output "Control Center smoke test passed ($expected actions match the dispatcher, search, live WSL status)."
    exit 0
}

try { [void]$form.ShowDialog() } finally { $form.Dispose() }
