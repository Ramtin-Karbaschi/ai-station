
# Tools workspace. The same browser presents desktop apps, local endpoints and utilities.
$toolLayout = New-PageLayout $componentsTab @(94,48,0)
Add-PageHeading $toolLayout 'Tools' 'Launch installed tools and manage their local services.'

$toolToolbar = [Windows.Forms.FlowLayoutPanel]::new()
$toolToolbar.Dock = 'Fill'
$toolToolbar.Margin = [Windows.Forms.Padding]::new(0)
$toolToolbar.WrapContents = $false
$toolSearch = [Windows.Forms.TextBox]::new()
$toolSearch.AccessibleName = 'Search tools by name or capability'
Set-FieldStyle $toolSearch
$toolSearchFrame = New-FieldFrame $toolSearch -Search
$toolSearchFrame.Size = [Drawing.Size]::new(236,36)
$toolSearchFrame.Margin = [Windows.Forms.Padding]::new(0,0,8,0)
$toolSearchCue = 'Search tools…'
$toolSearch.Text = $toolSearchCue
$toolSearch.ForeColor = $theme.Muted
$toolSearch.Add_Enter({ if ($toolSearch.Text -eq $toolSearchCue) { $toolSearch.Clear(); $toolSearch.ForeColor = $theme.Ink } })
$toolSearch.Add_Leave({ if (!$toolSearch.Text) { $toolSearch.Text = $toolSearchCue; $toolSearch.ForeColor = $theme.Muted } })
$toolToolbar.Controls.Add($toolSearchFrame)

function New-ToolFilter([string]$Initial,[string[]]$Options,[int]$Width) {
    $button = New-Button "$Initial  ▾" $Width
    $button.AccessibleName = "$Initial filter"
    $button.AccessibleRole = 'ComboBox'
    $button.Margin = [Windows.Forms.Padding]::new(0,0,8,0)
    $menu = [AIStation.Visual.StationPopup]::new()
    $menu.Renderer = [AIStation.Visual.StationMenuRenderer]::new()
    $menu.ShowImageMargin = $false
    $menu.ShowCheckMargin = $true
    $menu.Font = New-StationFont 11
    $filter = @{ Button=$button; Menu=$menu; Value=$Initial }
    $button.Tag = $filter
    foreach ($option in $Options) {
        $item = $menu.Items.Add($option)
        $item.ForeColor = $theme.Ink
        $item.Tag = $filter
        $item.Add_Click({
            param($sender,$eventArgs)
            $sender.Tag.Value = $sender.Text
            $sender.Tag.Button.Text = "$($sender.Text)  ▾"
            $toolScroll.Value = 0
            Update-ToolGrid
        })
    }
    $menu.Add_Opening({ param($sender,$eventArgs)
        foreach ($item in $sender.Items) { $item.Checked = ($item.Text -eq $item.Tag.Value) }
    })
    $button.Add_Click({ param($sender,$eventArgs) $sender.Tag.Menu.ToggleFor($sender) })
    $button.Add_KeyDown({ param($sender,$eventArgs)
        if ($eventArgs.KeyCode -eq [Windows.Forms.Keys]::Down) {
            $sender.Tag.Menu.ToggleFor($sender)
            $eventArgs.SuppressKeyPress = $true
        }
    })
    $toolToolbar.Controls.Add($button)
    $filter
}
$toolCategory = New-ToolFilter 'All categories' @('All categories','Apps and workflows','Local services','Developer tools') 173
$toolStatusFilter = New-ToolFilter 'Any status' @('Any status','Ready','Installed','Stopped','Starting','Needs attention','Not installed') 131
$clearTools = New-Button 'Clear' 64
$clearTools.Margin = [Windows.Forms.Padding]::new(0)
$clearTools.AccessibleName = 'Clear tool search'
$clearTools.Add_Click({ $toolSearch.Clear(); [void]$toolSearch.Focus() })
$toolToolbar.Controls.Add($clearTools)
$toolLayout.Controls.Add($toolToolbar,0,1)

$cardArea = [Windows.Forms.TableLayoutPanel]::new()
$cardArea.Dock = 'Fill'
$cardArea.Margin = [Windows.Forms.Padding]::new(0)
$cardArea.ColumnCount = 2
$cardArea.RowCount = 1
[void]$cardArea.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$cardArea.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',14))
$cardViewport = [Windows.Forms.Panel]::new()
$cardViewport.Dock = 'Fill'
$cardViewport.Margin = [Windows.Forms.Padding]::new(0,0,8,0)
$cardArea.Controls.Add($cardViewport,0,0)
$componentCards = [Windows.Forms.Panel]::new()
$cardViewport.Controls.Add($componentCards)
$toolScroll = [AIStation.Visual.StationScrollBar]::new()
$toolScroll.BackColor = $theme.Background
$toolScroll.Dock = 'Fill'
$toolScroll.Margin = [Windows.Forms.Padding]::new(0)
$toolScroll.AccessibleName = 'Scroll tools vertically'
$cardArea.Controls.Add($toolScroll,1,0)
$toolLayout.Controls.Add($cardArea,0,2)
$toolTips = [Windows.Forms.ToolTip]::new()
$toolTips.InitialDelay = 450
$script:selectedComponent = $null
$script:selectedCard = $null

$componentFooter = [Windows.Forms.Label]::new()
$componentFooter.Add_TextChanged({
    if ($componentFooter.Text) {
        Set-StationFeedback $componentFooter.Text -Source 'Tools' -Busy:([bool]($componentLifecycle.Job -or $script:pendingService -or $script:toolRestartJob))
    }
})
$componentNotice = New-Label '' 11
$componentNotice.Location = [Drawing.Point]::new(12,16)
$componentCards.Controls.Add($componentNotice)
$toolSections = [ordered]@{}
foreach ($group in @('Apps and workflows','Local services','Developer tools')) {
    $label = New-Label $group 15 -Heading
    $toolSections[$group] = $label
    $componentCards.Controls.Add($label)
}
$toolInventoryCards = [Collections.Generic.List[object]]::new()
$toolHealth = @{ Requests=@{}; Disposed=$false }
Add-Type -AssemblyName System.Net.Http
$healthHandler = [Net.Http.HttpClientHandler]::new()
$healthHandler.UseProxy = $false
$healthHandler.AllowAutoRedirect = $false
$healthClient = [Net.Http.HttpClient]::new($healthHandler)
$healthClient.Timeout = [TimeSpan]::FromSeconds(3)
$healthTimer = [Windows.Forms.Timer]::new()
$healthTimer.Interval = 180
$healthRefresh = [Windows.Forms.Timer]::new()
$healthRefresh.Interval = 20000

function Update-ToolGrid {
    $available = $cardViewport.ClientSize.Width
    if ($available -lt 160) { return }
    $gap = 12
    $columns = [int][Math]::Max(1,[Math]::Min(4,[Math]::Floor(($available + $gap) / (266 + $gap))))
    $width = [int][Math]::Floor(($available - ($columns - 1) * $gap) / $columns)
    $cardHeight = 144
    $top = 0
    $total = 0
    $query = $toolSearch.Text.Trim()
    if ($query -eq $toolSearchCue) { $query = '' }
    $clearTools.Enabled = [bool]$query
    $componentCards.SuspendLayout()
    try {
        foreach ($group in $toolSections.Keys) {
            $groupRows = @($toolInventoryCards | Where-Object { $_.Group -eq $group })
            $visible = [Collections.Generic.List[object]]::new()
            foreach ($selection in $groupRows) {
                $match = ($toolCategory.Value -in @('All categories',$group)) -and
                    ($toolStatusFilter.Value -in @('Any status',$selection.State)) -and
                    (!$query -or ("$($selection.Component.name) $($selection.Description)").IndexOf($query,[StringComparison]::OrdinalIgnoreCase) -ge 0)
                $selection.Card.Visible = $match
                if ($match) { $visible.Add($selection) }
            }
            $heading = $toolSections[$group]
            $heading.Visible = $visible.Count -gt 0
            if (!$visible.Count) { continue }
            $heading.Location = [Drawing.Point]::new(0,$top)
            $heading.Text = "$group  ·  $($visible.Count)"
            $top += [Math]::Max(34,$heading.PreferredHeight + 8)
            for ($i=0; $i -lt $visible.Count; $i++) {
                $x = $i % $columns * ($width + $gap)
                $y = $top + [Math]::Floor($i / $columns) * ($cardHeight + $gap)
                $visible[$i].Card.SetBounds($x,$y,$width,$cardHeight)
            }
            $top += [int][Math]::Ceiling($visible.Count / $columns) * ($cardHeight + $gap) + 8
            $total += $visible.Count
        }
        $componentNotice.Visible = $total -eq 0
        if ($componentNotice.Visible) {
            $componentNotice.Text = if (!$toolInventoryCards.Count) { 'Checking installed tools…' } else { 'No tools match. Change the search or filters.' }
            $componentNotice.MaximumSize = [Drawing.Size]::new(($available-20),0)
        }
        $page = [Math]::Max(1,$cardViewport.ClientSize.Height)
        $toolScroll.LargeChange = $page
        $toolScroll.SmallChange = $cardHeight + $gap
        $height = [Math]::Max(52,($top-8))
        $toolScroll.Maximum = $height - 1
        $toolScroll.Value = [Math]::Min($toolScroll.Value,$toolScroll.Limit)
        $toolScroll.Enabled = $toolScroll.Limit -gt 0
        $componentCards.SetBounds(0,(-$toolScroll.Value),$available,$height)
    } finally { $componentCards.ResumeLayout() }
}

$toolScroll.Add_ValueChanged({ $componentCards.Top = -$toolScroll.Value })
$cardViewport.Add_Resize({ Update-ToolGrid })
$toolSearch.Add_TextChanged({ $toolScroll.Value = 0; Update-ToolGrid })
$toolLayout.Add_SizeChanged({
    $room = $toolLayout.ClientSize.Width - $toolLayout.Padding.Horizontal
    # Keep the fixed-height toolbar usable at the supported narrow width. The
    # search field yields space first; Reset is hidden only when no room remains.
    $compact = $room -lt 560
    $toolSearchFrame.Width = [Math]::Min(236,[Math]::Max(112,($room - $(if ($compact) { 248 } else { 327 }))))
    $clearTools.Visible = $room -ge 525
    $toolCategory.Button.Width = if ($compact) { 126 } else { 173 }
    $toolStatusFilter.Button.Width = if ($compact) { 108 } else { 131 }
})
function Scroll-ToolGrid($WheelEvent) {
    if (!$toolScroll.Enabled) { return }
    if ($WheelEvent -is [Windows.Forms.HandledMouseEventArgs]) { $WheelEvent.Handled = $true }
    $toolScroll.Value -= [Math]::Sign($WheelEvent.Delta) * $toolScroll.SmallChange
}
function Reveal-ToolCard($Card) {
    if (!$toolScroll.Enabled) { return }
    if ($Card.Top -lt $toolScroll.Value) { $toolScroll.Value = $Card.Top }
    elseif ($Card.Bottom -gt ($toolScroll.Value + $cardViewport.ClientSize.Height)) {
        $toolScroll.Value = $Card.Bottom - $cardViewport.ClientSize.Height
    }
}
$cardViewport.Add_MouseWheel({ param($sender,$eventArgs) Scroll-ToolGrid $eventArgs })
$componentCards.Add_MouseWheel({ param($sender,$eventArgs) Scroll-ToolGrid $eventArgs })

function New-ComponentIcon($Target, $Component, [int]$Size = 46) {
    $id = [string]$Component.id
    if ($id -in @('comfyui-web','comfyui-desktop')) { $id='comfyui' }
    $assets = @{
        comfyui = 'runtime/comfyui/python_embeded/Lib/site-packages/comfyui_frontend_package/static/assets/favicon.ico'
        n8n = 'n8n/package/node_modules/n8n-editor-ui/dist/favicon.ico'
    }
    $asset = [string](Get-PropertyValue $Component 'iconPath' $assets[$id])
    $path = if ($asset) { Join-Path $InstallRoot $asset }
        elseif ($Target.Kind -eq 'Process' -and $id -ne 'training') { $Target.FilePath }
    $picture = [Windows.Forms.PictureBox]::new()
    $picture.Size = [Drawing.Size]::new($Size,$Size)
    $picture.SizeMode = 'CenterImage'
    $picture.BackColor = $theme.Background
    $picture.Image = Get-AIStationToolImage -Id $id -AssetPath $path -Size ([Math]::Max(18,($Size-8)))
    $picture
}

function Select-ComponentCard($Selection) {
    $script:selectedComponent = $Selection
    $script:selectedCard = $Selection.Card
}

function Set-ToolCardState($Selection,[string]$State) {
    $Selection.State = $State
    $colors = switch ($State) {
        'Ready'        { @('●','Ready',$theme.Online) }
        'Installed'    { @('✓','Installed',$theme.Secondary) }
        'Starting'     { @('◌','Starting',$theme.Alert) }
        'Stopped'      { @('○','Stopped',$theme.Muted) }
        'Needs attention' { @('!','Needs attention',$theme.Danger) }
        'Checking'     { @('◌','Checking…',$theme.Muted) }
        default        { @('○','Not installed',$theme.Muted) }
    }
    $statusText = "$($colors[0])  $($colors[1])"
    if ($Selection.Component.id -in @('comfyui-web','comfyui-desktop') -and $State -eq 'Stopped') { $statusText = '○  Stopped · starts on open' }
    $Selection.StatusLabel.Text = $statusText
    $Selection.StatusLabel.ForeColor = $colors[2]
    $Selection.StatusLabel.AccessibleName = "$($Selection.Component.name) $State"
    $toolTips.SetToolTip($Selection.StatusLabel, $(switch ($State) {
        'Ready' { 'The local health endpoint answered successfully.' }
        'Stopped' {
            if ($Selection.Component.id -in @('comfyui-web','comfyui-desktop')) { 'ComfyUI starts when you open this client.' }
            else { 'The local endpoint is unavailable. Open this tool to start it.' }
        }
        'Needs attention' { 'The expected local health response is missing or unhealthy.' }
        'Installed' { 'The app is installed. Its window can be opened on demand.' }
        default { $colors[1] }
    }))
    if ($Selection.Target.Kind -eq 'ServiceStatus') {
        $Selection.ActionButton.Text = if ($State -eq 'Ready') { 'View status' } else { 'Start service' }
    }
    if ($Selection.Component.id -in @('comfyui-web','comfyui-desktop') -and $Selection.ActionButton.Tag.Action -eq 'Open') {
        $Selection.ActionButton.Text = if ($State -eq 'Ready') { 'Open app' } else { 'Start and open' }
    }
    $Selection.ActionButton.AccessibleName = "$($Selection.ActionButton.Text) $($Selection.Component.name)"
    $busyTask = [string]$Selection.Target.ServiceTaskName
    $restartTask = if ($script:toolRestartJob) { [string]$script:toolRestartJob.Selection.Target.ServiceTaskName } else { '' }
    if ($Selection.ActionButton.Tag.Action -ne 'Install') {
        $Selection.ActionButton.Enabled = !$componentLifecycle.Job -and !($script:pendingService -and $Selection.Target.HealthUrl) -and
            !($busyTask -and $busyTask -eq $restartTask)
    }
}

function Start-ToolHealthCheck {
    if ($toolHealth.Requests.Count -or $toolHealth.Disposed) { return }
    foreach ($selection in $toolInventoryCards) {
        $url = ConvertTo-LoopbackUrl $selection.Target.HealthUrl
        if (!$url) { continue }
        $toolHealth.Requests[$selection.Component.id] = @{
            Url = $url
            Response = $healthClient.GetAsync([Uri]$url)
        }
    }
    if ($toolHealth.Requests.Count) { $healthTimer.Start() }
}
$healthTimer.Add_Tick({
    if (@($toolHealth.Requests.Values | Where-Object { !$_.Response.IsCompleted }).Count) { return }
    $healthTimer.Stop()
    foreach ($selection in $toolInventoryCards) {
        $request = $toolHealth.Requests[$selection.Component.id]
        if (!$request) { continue }
        $state = 'Stopped'
        try {
            $response = $request.Response.GetAwaiter().GetResult()
            try {
                if ($request.Url -ne (ConvertTo-LoopbackUrl $selection.Target.HealthUrl)) { continue }
                if ($response.IsSuccessStatusCode) {
                    $state = 'Ready'
                    if ($selection.Component.id -eq 'voice') {
                        $voiceHealth = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
                        if (!$voiceHealth.ready) { $state = 'Needs attention' }
                    }
                } else { $state = 'Needs attention' }
            } finally { $response.Dispose() }
        } catch {
            $task = $stationPower.Status.components | Where-Object taskName -eq $selection.Target.ServiceTaskName | Select-Object -First 1
            if (($script:pendingService -and (($script:pendingService.Target.HealthUrl -eq $selection.Target.HealthUrl) -or
                ($selection.Target.ServiceTaskName -and $script:pendingService.Target.ServiceTaskName -eq $selection.Target.ServiceTaskName))) -or
                ($script:toolRestartJob -and $script:toolRestartJob.Selection.Target.ServiceTaskName -eq $selection.Target.ServiceTaskName)) { $state = 'Starting' }
            elseif ($task.running) { $state = 'Needs attention' }
        }
        if ($request.Url -ne (ConvertTo-LoopbackUrl $selection.Target.HealthUrl)) { continue }
        Set-ToolCardState $selection $state
        if ($state -eq 'Ready') { Confirm-StationPortEndpoint $selection.Component.id ([Uri]$request.Url) }
    }
    $toolHealth.Requests.Clear()
    Update-ToolGrid
})
$healthRefresh.Add_Tick({ Start-ToolHealthCheck })
$form.Add_Shown({ Start-ToolHealthCheck; $healthRefresh.Start() })
$form.Add_FormClosed({
    $toolHealth.Disposed = $true
    $healthRefresh.Dispose()
    $healthTimer.Dispose()
    $healthClient.Dispose()
    $toolCategory.Menu.Dispose()
    $toolStatusFilter.Menu.Dispose()
    $componentFooter.Dispose()
})

function Refresh-Components {
    $script:manifest = Get-InstalledManifest
    $script:selectedComponent = $null
    $script:selectedCard = $null
    foreach ($selection in $toolInventoryCards) {
        if ($selection.Icon.Image) { $selection.Icon.Image.Dispose() }
        $selection.Card.Dispose()
    }
    $toolInventoryCards.Clear()
    $appIds = @('open-webui','tether','berd','comfyui-web','comfyui-desktop','n8n')
    $devIds = @('vscode-continue','training','ffmpeg')
    $order = $appIds + @('litellm','llama-cpp','comfyui','voice','asr','embedding','reranker') + $devIds
    $copy = @{
        'open-webui'='Chat with models and documents.'
        tether='Connect your desktop to Open WebUI.'
        berd='Work with a local AI desktop agent.'
        comfyui='Run local image, video and audio workflows.'
        'comfyui-web'='Create media in your web browser.'
        'comfyui-desktop'='Create media in a desktop window.'
        n8n='Build and run local automations.'
        'vscode-continue'='Use local AI in your editor.'
        training='Train adapters in a Python console.'
        litellm='Connect apps to local models.'
        'llama-cpp'='Run the selected chat model.'
        voice='Generate English and Persian speech.'
        asr='Convert an audio file into text.'
        embedding='Convert text into vectors for retrieval.'
        reranker='Rank documents by relevance to a query.'
        ffmpeg='Convert and inspect local media files.'
    }
    $rows = Get-ToolInventoryRows | Where-Object { (Test-InstalledStatus $_) -or $_.installSupported -or $_.status -eq 'error' }
    foreach ($item in $rows | Sort-Object @{Expression={ $i=[Array]::IndexOf($order,[string]$_.id); if ($i -lt 0) { $order.Length } else { $i } }},name) {
        $id = [string]$item.id
        $installed = Test-InstalledStatus $item
        $target = if ($installed) { Get-LaunchTarget $item $script:activeProfile }
        $card = [Windows.Forms.Panel]::new()
        $card.Size = [Drawing.Size]::new(280,144)
        $card.BackColor = $theme.Surface
        $card.Add_Paint({
            param($sender,$eventArgs)
            $pen = [Drawing.Pen]::new($theme.PanelBorder)
            try { $eventArgs.Graphics.DrawRectangle($pen,0,0,($sender.Width-1),($sender.Height-1)) } finally { $pen.Dispose() }
        })
        $icon = New-ComponentIcon $target $item 42
        $icon.Location = [Drawing.Point]::new(12,12)
        $card.Controls.Add($icon)
        $cardName = switch ($id) {
            'asr' { 'Speech to text' }
            'tether' { 'WebUI Tether' }
            'comfyui-desktop' { 'ComfyUI Desktop' }
            default { [string]$item.name }
        }
        $name = New-Label $cardName 11.25 -Heading
        $name.AutoSize = $false
        $name.AutoEllipsis = $true
        $name.SetBounds(64,10,174,24)
        $toolTips.SetToolTip($name,[string]$item.name)
        $name.Anchor = 'Top,Left,Right'
        $card.Controls.Add($name)
        $state = New-Label '' 10
        $state.Location = [Drawing.Point]::new(64,35)
        $card.Controls.Add($state)
        $desc = New-Label ([string]$(if ($copy[$id]) { $copy[$id] } else { $item.description })) 10.5
        $desc.AutoSize = $false
        $desc.UseCompatibleTextRendering = $true
        $desc.SetBounds(12,62,256,36)
        $desc.Anchor = 'Top,Left,Right'
        $card.Controls.Add($desc)
        $group = if ($id -in $appIds) { 'Apps and workflows' } elseif ($id -in $devIds) { 'Developer tools' } else { 'Local services' }
        $selection = [pscustomobject]@{ Component=$item; Target=$target; Installed=$installed; Card=$card; Icon=$icon
            Group=$group; Description=$desc.Text; State=''; StatusLabel=$state; ActionButton=$null }
        $action = if ($installed -and $target) { 'Open' } elseif ($item.installSupported) { 'Install' } else { 'Info' }
        $caption = switch ($action) {
            'Install' { if ($item.status -eq 'error') { 'Repair' } else { 'Install' } }
            'Info' { 'View details' }
            default {
                switch ($id) {
                    'asr' { 'Transcribe file' }
                    'training' { 'Open console' }
                    'vscode-continue' { 'Open editor' }
                    'ffmpeg' { 'Open folder' }
                    default { if ($target.Kind -eq 'ServiceStatus') { 'View status' } else { 'Open app' } }
                }
            }
        }
        $button = New-Button $caption 116
        $button.SetBounds(12,101,116,32)
        $button.Tag = @{ Selection=$selection; Action=$action }
        $button.Enabled = !$componentLifecycle.Job -or $action -ne 'Install'
        $selection.ActionButton = $button
        $button.Add_Click({ param($sender,$eventArgs) Invoke-SelectedToolAction $sender.Tag.Selection $sender.Tag.Action })
        $card.Controls.Add($button)
        $more = New-IconButton 'More' "More actions for $($name.Text)" 36
        $more.Location = [Drawing.Point]::new(236,9)
        $more.Anchor = 'Top,Right'
        $more.Tag = $selection
        $more.Add_Click({ param($sender,$eventArgs) Show-ToolCardMenu $sender })
        $card.Controls.Add($more)
        $toolTips.SetToolTip($more,"More actions for $($name.Text)")
        $toolTips.SetToolTip($desc,$desc.Text)
        if ($target.ServiceTaskName -and $target.Kind -eq 'ServiceStatus') {
            $restart = New-Button 'Restart' 82
            $restart.SetBounds(138,101,82,32)
            $restart.Tag = $selection
            $restart.AccessibleName = "Restart service for $($name.Text)"
            $restart.Add_Click({ param($sender,$eventArgs) try { Restart-SelectedTool $sender.Tag } catch { Show-Error $_.Exception.Message } })
            $restart.Add_Enter({ param($sender,$eventArgs) Reveal-ToolCard $sender.Parent })
            $card.Controls.Add($restart)
        } elseif ($target.WebUrl) {
            $endpoint = New-Label "Port $(([Uri]$target.WebUrl).Port)" 10
            $endpoint.Location = [Drawing.Point]::new(140,109)
            $card.Controls.Add($endpoint)
            $toolTips.SetToolTip($endpoint,$target.WebUrl)
        }
        $initial = if (!$installed) { if ($item.status -eq 'error') {'Needs attention'} else {'Not installed'} }
            elseif (!$target) { 'Needs attention' } elseif ($target.HealthUrl) { 'Checking' } else { 'Installed' }
        Set-ToolCardState $selection $initial
        foreach ($control in @($card.Controls) + @($card)) {
            $control.Add_MouseWheel({ param($sender,$eventArgs) Scroll-ToolGrid $eventArgs })
            if ($control -is [Windows.Forms.Button]) { $control.Add_Enter({ param($sender,$eventArgs) Reveal-ToolCard $sender.Parent }) }
        }
        $card.Tag = $selection
        $toolInventoryCards.Add($selection)
        $componentCards.Controls.Add($card)
    }
    Update-ToolGrid
    Start-ToolHealthCheck
}

. (Join-Path $PSScriptRoot 'StationToolActions.ps1')
. (Join-Path $PSScriptRoot 'StationCardMenu.ps1')
Refresh-Components
