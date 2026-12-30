# The control center dot-sources this workspace after initializing its theme.
$modelManager = Join-Path $PSScriptRoot '../Manage-AIStationModels.ps1'
. (Join-Path $PSScriptRoot 'ChatRouter.ps1')
. (Join-Path $PSScriptRoot 'ChatServingCapacity.ps1')
$modelBrowser = @{ Job=$null; Installed=@(); Cursor=''; Cursors=@(''); Page=1; Search=$null; Asset=$null; Media=$false; SeenRepos=@{}; CachePath=(Join-Path $InstallRoot 'state/windows/model-browser-cache.json'); InitialSearch=$false; LoadingPage=$false; FilesSelectionPending=$false; Capacity=$null; CapacityKey='' }

function New-ModelList([string]$AccessibleName) {
    $hostPanel = [Windows.Forms.TableLayoutPanel]::new()
    $hostPanel.Dock = 'Fill'
    $hostPanel.BackColor = $theme.Surface
    $hostPanel.RowCount = 1
    $hostPanel.ColumnCount = 2
    [void]$hostPanel.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    [void]$hostPanel.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',16))
    $list = [AIStation.Visual.StationListBox]::new()
    $list.Dock = 'Top'
    $list.Margin = [Windows.Forms.Padding]::new(0)
    $list.DisplayMember = 'label'
    $list.AccessibleName = $AccessibleName
    Set-FieldStyle $list
    $hostPanel.Controls.Add($list,0,0)
    $scroll = [AIStation.Visual.StationScrollBar]::new()
    $scroll.Dock = 'Fill'
    $scroll.Margin = [Windows.Forms.Padding]::new(0)
    $scroll.BackColor = $theme.Surface
    $scroll.AccessibleName = "Scroll $AccessibleName"
    $scroll.SmallChange = 3
    $hostPanel.Controls.Add($scroll,1,0)
    $tooltip = [Windows.Forms.ToolTip]::new()
    $tooltip.AutoPopDelay = 12000
    $tooltip.InitialDelay = 350
    $tooltip.ReshowDelay = 100
    $parts = [pscustomobject]@{ Panel=$hostPanel; List=$list; Scroll=$scroll; Tooltip=$tooltip; Synchronizing=$false }
    $list.Tag = $parts
    $scroll.Tag = $parts
    $scroll.Add_ValueChanged({ param($sender,$eventData)
        if ($sender.Tag.List.Items.Count) { $sender.Tag.List.TopIndex = $sender.Value }
    })
    $list.Add_Resize({ param($sender,$eventData) Sync-ModelList $sender.Tag })
    $hostPanel.Tag = $parts
    $hostPanel.Add_Resize({ param($sender,$eventData) Sync-ModelList $sender.Tag })
    $list.Add_SelectedIndexChanged({ param($sender,$eventData) Sync-ModelList $sender.Tag })
    $list.Add_MouseWheel({ param($sender,$eventData)
        if ($eventData -is [Windows.Forms.HandledMouseEventArgs]) { $eventData.Handled = $true }
        $sender.Tag.Scroll.Value -= [Math]::Sign($eventData.Delta) * 3
    })
    $list.Add_MouseMove({ param($sender,$eventData)
        $index = $sender.IndexFromPoint($eventData.Location)
        if ($index -lt 0 -or $index -ge $sender.Items.Count) {
            $sender.Tag.Tooltip.SetToolTip($sender, '')
            return
        }
        $item = $sender.Items[$index]
        $tip = if ($item.tooltip) { [string]$item.tooltip } else { [string]$item.label }
        $sender.Tag.Tooltip.SetToolTip($sender, $tip)
    })
    $list.Add_MouseLeave({ param($sender,$eventData) $sender.Tag.Tooltip.SetToolTip($sender, '') })
    return $parts
}

function Sync-ModelList($Parts) {
    $list = $Parts.List
    $bar = $Parts.Scroll
    $list.HideNativeScrollBar()
    $available=$Parts.Panel.ClientSize.Height
    $page = [int][Math]::Max(1,[Math]::Floor($available / [double]$list.ItemHeight))
    $rowsHeight=[Math]::Min($available,$page*$list.ItemHeight)
    if ($list.Height -ne $rowsHeight) { $list.Height=$rowsHeight }
    $Parts.Synchronizing = $true
    try {
        $bar.LargeChange = $page
        $bar.Maximum = [Math]::Max(0,$list.Items.Count - 1)
        $bar.Enabled = $bar.Limit -gt 0
        if ($list.Items.Count) { $bar.Value = $list.TopIndex } else { $bar.Value = 0 }
    } finally { $Parts.Synchronizing = $false }
}

function Set-ModelListItems($Parts,$Rows) {
    $list = $Parts.List
    $list.BeginUpdate()
    try {
        $list.Items.Clear()
        foreach ($row in $Rows) { if ($row) { [void]$list.Items.Add($row) } }
    } finally { $list.EndUpdate() }
    Sync-ModelList $Parts
}

function New-ModelFilter([string]$Name,[int]$Width,[System.Collections.IDictionary]$Values) {
    $button = New-Button ("$Name  $([char]0x25BE)") $Width
    $button.Height = 32
    $button.AccessibleName = "$Name filter"
    $button.AccessibleRole = 'ComboBox'
    $popupType = 'AIStation.Visual.StationPopup' -as [type]
    $menu = if ($popupType) { [Activator]::CreateInstance($popupType) } else { [Windows.Forms.ContextMenuStrip]::new() }
    $menu.Renderer = [AIStation.Visual.StationMenuRenderer]::new()
    $menu.ShowImageMargin = $false
    $menu.ForeColor = $theme.Ink
    $menu.Font = New-StationFont 11
    $state = [pscustomobject]@{ Button=$button; Menu=$menu; Value=''; Name=$Name; OnChange=$null }
    $button.Tag = $state
    foreach ($key in $Values.Keys) {
        $row = $menu.Items.Add($key)
        $row.ForeColor = $theme.Ink
        $row.Tag = @{ State=$state; Value=$Values[$key] }
        $row.Add_Click({ param($sender,$eventData)
            $data = $sender.Tag
            $data.State.Value = $data.Value
            $data.State.Button.Text = "$($sender.Text)  $([char]0x25BE)"
            $data.State.Button.AccessibleName = "$($data.State.Name) filter: $($sender.Text)"
            if ($data.State.OnChange) { & $data.State.OnChange }
        })
    }
    $button.Add_Click({ param($sender,$eventData)
        if ($sender.Tag.Menu.PSObject.Methods.Name -contains 'ToggleFor') { $sender.Tag.Menu.ToggleFor($sender) }
        elseif ($sender.Tag.Menu.Visible) { $sender.Tag.Menu.Hide() }
        else { $sender.Tag.Menu.Show($sender,[Drawing.Point]::new(0,$sender.Height)) }
    })
    $button.Add_KeyDown({ param($sender,$eventData)
        if ($eventData.KeyCode -eq 'Down') {
            $eventData.SuppressKeyPress=$true
            if ($sender.Tag.Menu.PSObject.Methods.Name -contains 'ToggleFor') { $sender.Tag.Menu.ToggleFor($sender) }
            else { $sender.Tag.Menu.Show($sender,[Drawing.Point]::new(0,$sender.Height)) }
        }
    })
    return $state
}

function Format-ModelSize([long]$Size) {
    if ($Size -ge 1GB) { return ('{0:N2} GiB' -f ($Size / 1GB)) }
    return ('{0:N1} MiB' -f ($Size / 1MB))
}
function Format-ModelDisplayName([string]$Name) {
    if ($Name -and $Name.EndsWith('.gguf',[StringComparison]::OrdinalIgnoreCase)) { return $Name.Substring(0,$Name.Length-5) }
    return $Name
}
function Format-ModelError([string]$Message) {
    if (!$Message) { return 'The model operation failed.' }
    return ($Message -replace '(?i)https?://\S+','[remote service]' -replace '(?i)hugging\s*face','model service')
}
function Set-ModelFeedback([string]$Text,[switch]$Busy) {
    # Shared shell feedback is optional while this page is dot-sourced during startup.
    $feedback = Get-Command Set-StationFeedback -ErrorAction SilentlyContinue
    if ($feedback) {
        Set-StationFeedback $Text -Busy:$Busy -Source 'Models'
    }
}

$modelLayout = New-PageLayout $modelsTab @(86,40,0,52)
Add-PageHeading $modelLayout 'Models' 'Find files already on this PC or browse the catalog for downloads.'
$modelPageHeading = $modelLayout.GetControlFromPosition(0,0)
$modelTitleFont = $modelPageHeading.Controls[0].Font
$modelCompactTitleFont = New-StationFont 23 -Strong
$modelTabs=[Windows.Forms.FlowLayoutPanel]::new()
$modelTabs.Dock='Fill'; $modelTabs.Margin=[Windows.Forms.Padding]::new(0)
$installedModelTab=New-Button 'Installed' 110
$availableModelTab=New-Button 'Browse' 110
$modelFitTask = New-ModelFilter 'General chat' 184 ([ordered]@{ 'General chat'='chat'; 'Coding'='coding'; 'Reasoning'='reasoning' })
$modelFitTask.Value = 'chat'
$modelFitButton = New-Button 'Find a fit' 95
foreach ($section in @($installedModelTab,$availableModelTab,$modelFitTask.Button,$modelFitButton)) { $section.Height=32; $section.Margin=[Windows.Forms.Padding]::new(0,0,6,0) }
$modelTabs.Controls.AddRange(@($installedModelTab,$availableModelTab,$modelFitTask.Button,$modelFitButton))
$modelLayout.Controls.Add($modelTabs,0,1)
$modelCompactState=@{ Installed=$true; BrowseFiles=$false }
$modelSplit = [Windows.Forms.SplitContainer]::new()
$modelSplit.Size = [Drawing.Size]::new(900,530)
$modelSplit.SplitterDistance = 292
$modelSplit.Dock = 'Fill'
$modelSplit.Margin = [Windows.Forms.Padding]::new(0)
$modelSplit.SplitterWidth = 12
$modelSplit.BackColor = $theme.Background
$modelSplit.Panel1MinSize = 170
$modelSplit.Panel2MinSize = 248
$modelLayout.Controls.Add($modelSplit,0,2)

$localLayout = New-PageLayout $modelSplit.Panel1 @(31,32,22,34,34,0,46,79)
$localLayout.Padding = [Windows.Forms.Padding]::new(12)
$localLayout.BackColor = $theme.Sidebar
$localHeading = New-Label 'Installed models' 14 -Heading
$localLayout.Controls.Add($localHeading,0,0)
$localCounts = New-Label 'Choose an installed model to see its runtime, size, and path.' 9.5
$localCounts.AutoSize = $false
$localCounts.Dock = 'Fill'
$localLayout.Controls.Add($localCounts,0,1)
$localFilter = [Windows.Forms.TextBox]::new()
$localFilter.AccessibleName = 'Filter installed models by filename or runtime'
Set-FieldStyle $localFilter
$localFilterFrame = New-FieldFrame $localFilter -Search
$localFilterFrame.Dock = 'Top'
$localFilterLabel = New-Label 'Find installed models' 9.5 -Heading
$localLayout.Controls.Add($localFilterLabel,0,2)
$localLayout.Controls.Add($localFilterFrame,0,3)
$localCategory = New-ModelFilter 'All categories' 160 ([ordered]@{
    'All categories'=''; 'Chat models'='chat models'; 'ComfyUI assets'='media assets'; 'Speech / ASR + retrieval'='speech and retrieval'; 'Support files'='support files'
})
$localLayout.Controls.Add($localCategory.Button,0,4)
$localTextCue = 'Filter by name or runtime'
$localFilter.Text = $localTextCue
$localFilter.ForeColor = $theme.Secondary
$localFilter.Add_Enter({ if ($localFilter.Text -eq $localTextCue) { $localFilter.Clear(); $localFilter.ForeColor=$theme.Ink } })
$localFilter.Add_Leave({ if (!$localFilter.Text) { $localFilter.Text=$localTextCue; $localFilter.ForeColor=$theme.Secondary } })
$localModelList = New-ModelList 'installed models'
$localModelList.List.ItemHeight = 54
$localLayout.Controls.Add($localModelList.Panel,0,5)
$localDetails = New-Label 'Reading local model files…' 9.5
$localDetails.AutoSize = $false
$localDetails.Dock = 'Fill'
$localDetails.AutoEllipsis = $true
$localDetails.Padding = [Windows.Forms.Padding]::new(0,5,0,3)
$localDetailRow = [Windows.Forms.TableLayoutPanel]::new()
$localDetailRow.Dock = 'Fill'; $localDetailRow.ColumnCount = 2; $localDetailRow.RowCount = 1
[void]$localDetailRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$localDetailRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',105))
$modelCopyPath = New-Button 'File details' 98
$modelCopyPath.Height = 28
$modelCopyPath.Margin = [Windows.Forms.Padding]::new(2,0,3,0)
$localDetailRow.Controls.Add($localDetails,0,0)
$localDetailRow.Controls.Add($modelCopyPath,1,0)
$localLayout.Controls.Add($localDetailRow,0,6)
$localActions = [Windows.Forms.TableLayoutPanel]::new()
$localActions.Dock = 'Fill'
$localActions.ColumnCount = 2
$localActions.RowCount = 2
for ($i=0; $i -lt 2; $i++) {
    [void]$localActions.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',50))
    [void]$localActions.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',50))
}
$modelActivate = New-Button 'Use as chat model' 128 -Primary
$modelFolder = New-Button 'Open folder' 113
$modelRefresh = New-Button 'Refresh' 83
$modelRemove = New-Button 'Remove local files' 118
$modelRemove.ForeColor=$theme.Danger
foreach ($button in @($modelActivate,$modelRemove,$modelFolder,$modelRefresh)) { $button.Dock = 'Fill' }
$localActions.Controls.Add($modelActivate,0,0)
$localActions.Controls.Add($modelRemove,1,0)
$localActions.Controls.Add($modelFolder,0,1)
$localActions.Controls.Add($modelRefresh,1,1)
$localLayout.Controls.Add($localActions,0,7)

$downloadLayout = New-PageLayout $modelSplit.Panel2 @(54,39,26,40,26,0,42,76,43)
$downloadLayout.Padding = [Windows.Forms.Padding]::new(12)
$downloadLayout.BackColor = $theme.Sidebar
$availableHead = [Windows.Forms.Panel]::new()
$availableHead.Dock = 'Fill'
$catalogBack = New-Button 'Back to catalog' 128
$catalogBack.Height = 30
$catalogBack.Location = [Drawing.Point]::new(0,2)
$catalogBack.Visible = $false
$catalogBack.Add_Click({
    $modelCompactState.BrowseFiles = $false
    Update-ModelLayout
    Set-ModelBrowserActions
    [void]$hubModelList.List.Focus()
})
$availableHead.Controls.Add((New-Label 'Available models' 14 -Heading))
$availableGuide = New-Label 'Search the catalog, select a repository, then download a verified file.' 9.5
$availableGuide.Location = [Drawing.Point]::new(0,27)
$availableHead.Controls.Add($availableGuide)
$fileRepoName = New-Label '' 10.5 -Heading
$fileRepoName.AutoSize = $false
$fileRepoName.AutoEllipsis = $true
$fileRepoName.TextAlign = 'MiddleLeft'
$fileRepoName.SetBounds(138,1,120,30)
$fileRepoName.Anchor = 'Top,Left,Right'
$fileRepoName.Visible = $false
$availableHead.Controls.AddRange(@($catalogBack,$fileRepoName))
$downloadLayout.Controls.Add($availableHead,0,0)
$searchRow = [Windows.Forms.TableLayoutPanel]::new()
$searchRow.ColumnCount = 2
$searchRow.RowCount = 1
$searchRow.Dock = 'Fill'
[void]$searchRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$searchRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',82))
$hubQuery = [Windows.Forms.TextBox]::new()
$hubQuery.AccessibleName = 'Search compatible models by name or repository'
Set-FieldStyle $hubQuery
$hubQueryFrame = New-FieldFrame $hubQuery -Search
$hubQueryFrame.Dock = 'Top'
$hubTextCue = 'Search models or publishers'
$hubQuery.Text = $hubTextCue
$hubQuery.ForeColor = $theme.Secondary
$hubQuery.Add_Enter({ if ($hubQuery.Text -eq $hubTextCue) { $hubQuery.Clear(); $hubQuery.ForeColor=$theme.Ink } })
$hubQuery.Add_Leave({ if (!$hubQuery.Text) { $hubQuery.Text=$hubTextCue; $hubQuery.ForeColor=$theme.Secondary } })
$hubSearch = New-Button 'Search' 76 -Primary
$hubSearch.Height = 30
$searchRow.Controls.Add($hubQueryFrame,0,0)
$searchRow.Controls.Add($hubSearch,1,0)
$downloadLayout.Controls.Add($searchRow,0,1)
$searchFilters = [Windows.Forms.FlowLayoutPanel]::new()
$searchFilters.Dock = 'Fill'
$searchFilters.Margin = [Windows.Forms.Padding]::new(3,0,3,0)
$searchFilters.WrapContents = $false
$taskFilter = New-ModelFilter 'All tasks' 113 ([ordered]@{
    'All tasks'=''; 'Text generation'='text-generation'; 'Text to text'='text2text-generation'
    'Image to text'='image-text-to-text'; 'Embeddings'='feature-extraction'
    'ComfyUI image'='media:image'; 'ComfyUI image edit'='media:image-editing'
    'ComfyUI video'='media:video'; 'ComfyUI audio'='media:audio'
})
$sortFilter = New-ModelFilter 'Top downloads' 148 ([ordered]@{
    'Top downloads'='downloads'; 'Most liked'='likes'; 'Recently updated'='lastModified'; 'Newest'='createdAt'
})
$sortFilter.Value = 'downloads'
foreach ($button in @($taskFilter.Button,$sortFilter.Button)) {
    $button.Margin = [Windows.Forms.Padding]::new(0,2,8,6)
}
$searchFilters.Controls.AddRange(@($taskFilter.Button,$sortFilter.Button))
$catalogFilterRow = [Windows.Forms.TableLayoutPanel]::new()
$catalogFilterRow.Dock = 'Fill'
$catalogFilterRow.Margin = [Windows.Forms.Padding]::new(3,0,3,0)
$catalogFilterRow.ColumnCount = 2
$catalogFilterRow.RowCount = 1
[void]$catalogFilterRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',110))
[void]$catalogFilterRow.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
$catalogFilterLabel = New-Label 'Catalog options' 9.5 -Heading
$catalogFilterLabel.Dock = 'Fill'
$catalogFilterLabel.Margin = [Windows.Forms.Padding]::new(0)
$catalogFilterLabel.TextAlign = 'MiddleLeft'
$catalogFilterRow.Controls.Add($catalogFilterLabel,0,0)
$downloadLayout.Controls.Add($catalogFilterRow,0,2)
$downloadLayout.Controls.Add($searchFilters,0,3)
$hubResultStatus = New-Label 'Compatible chat and media models will appear here.' 9.5
$hubResultStatus.AutoSize = $false
$hubResultStatus.Dock = 'Fill'
$hubResultStatus.AutoEllipsis = $true
$hubResultStatus.Margin = [Windows.Forms.Padding]::new(0)
$hubResultStatus.TextAlign = 'MiddleRight'
$hubResultStatus.Add_TextChanged({ $toolTips.SetToolTip($hubResultStatus,$hubResultStatus.Text) })
$catalogFilterRow.Controls.Add($hubResultStatus,1,0)
$hubModelList = New-ModelList 'Available model results'
$hubModelList.List.ItemHeight = 58
$downloadLayout.Controls.Add($hubModelList.Panel,0,5)
$hubFileList = New-ModelList 'compatible files'
$hubFileList.List.ItemHeight = 52
$filesHeading = [Windows.Forms.Panel]::new()
$filesHeading.Dock = 'Fill'
$filesHeading.Margin = [Windows.Forms.Padding]::new(3,3,3,0)
$filesTitle = New-Label 'Compatible files' 10.5 -Heading
$filesHeading.Controls.Add($filesTitle)
$filesStatus = New-Label 'Select a model to see its files.' 9
$filesStatus.AutoSize = $false
$filesStatus.AutoEllipsis = $true
$filesStatus.Bounds = [Drawing.Rectangle]::new(0,20,$filesHeading.ClientSize.Width,17)
$filesStatus.Anchor = 'Top,Left,Right'
$filesHeading.Controls.Add($filesStatus)
$filesRetry = New-Button 'Retry files' 86
$filesRetry.Height = 25
$filesRetry.Location = [Drawing.Point]::new(($filesHeading.ClientSize.Width - 86),0)
$filesRetry.Anchor = 'Top,Right'
$filesRetry.Visible = $false
$filesRetry.Add_Click({ Select-HubRepo })
$filesHeading.Controls.Add($filesRetry)
$toolTips.SetToolTip($filesTitle,'For chat, these are standalone GGUF files with verified catalog metadata. RAM and VRAM needs depend on model size and context.')
$downloadLayout.Controls.Add($filesHeading,0,6)
$downloadLayout.Controls.Add($hubFileList.Panel,0,7)
$fileDetail = [Windows.Forms.TableLayoutPanel]::new()
$fileDetail.Dock = 'Fill'; $fileDetail.ColumnCount = 2; $fileDetail.RowCount = 1
$fileDetail.Margin = [Windows.Forms.Padding]::new(3,6,3,0)
[void]$fileDetail.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100)); [void]$fileDetail.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',154))
$hubFileDetail = New-Label 'Select a file to see its full name, size, format, and install destination.' 9.5
$hubFileDetail.AutoSize = $false; $hubFileDetail.Dock = 'Fill'; $hubFileDetail.AutoEllipsis = $true; $hubFileDetail.TextAlign = 'MiddleLeft'
$hubCopyPath = New-Button 'File details' 98
$hubCopyPath.Height = 31
$hubInstall = New-Button 'Download file' 142 -Primary
$hubInstall.Height = 31
$fileDetail.ColumnCount = 3
[void]$fileDetail.ColumnStyles.Clear()
[void]$fileDetail.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$fileDetail.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',105))
[void]$fileDetail.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',154))
$fileDetail.Controls.Add($hubFileDetail,0,0); $fileDetail.Controls.Add($hubCopyPath,1,0); $fileDetail.Controls.Add($hubInstall,2,0)
$downloadLayout.Controls.Add($fileDetail,0,8)
$modelStatus = New-Label '' 9.5
$modelStatus.AutoSize = $false
$modelStatus.AutoEllipsis = $true
$modelStatus.Dock = 'Fill'
$modelStatus.TextAlign = 'MiddleLeft'
$modelStatus.Margin = [Windows.Forms.Padding]::new(0)
$modelFooter = [Windows.Forms.TableLayoutPanel]::new()
$modelFooter.Dock = 'Fill'; $modelFooter.ColumnCount = 3; $modelFooter.RowCount = 1
$modelFooter.Margin = [Windows.Forms.Padding]::new(0,7,0,0)
[void]$modelFooter.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$modelFooter.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',132))
[void]$modelFooter.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',112))
[void]$modelFooter.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
$modelLegends = [Windows.Forms.FlowLayoutPanel]::new()
$modelLegends.Dock = 'Fill'
$modelLegends.Margin = [Windows.Forms.Padding]::new(0)
$modelLegends.WrapContents = $false
$modelLegend = New-Label '● Selected chat model' 9.5
$modelLegend.ForeColor = $theme.Online
$modelLegend.Margin = [Windows.Forms.Padding]::new(0,3,0,0)
$modelLegend.AutoSize = $false
$modelLegend.AutoEllipsis = $true
$modelLegend.Height = 26
$modelLegend.TextAlign = 'MiddleLeft'
$modelLegend.AccessibleName = 'Chat model status'
$modelLegends.Controls.Add($modelLegend)
$modelLegends.Add_SizeChanged({ $modelLegend.Width = $modelLegends.ClientSize.Width })
$modelFooter.Controls.Add($modelLegends,0,0)
$modelRestart = New-Button 'Restart core' 108
$modelRestart.Height=36
$modelRestart.Enabled=$false
$modelServing = New-Button 'Serving mode' 126
$modelServing.Height = 36
$modelFooter.Controls.Add($modelServing,1,0)
$modelFooter.Controls.Add($modelRestart,2,0)
$modelLayout.Controls.Add($modelFooter,0,3)
$modelStatus.AccessibleName='Model activity'

function Update-ModelLayout {
    if ($modelCompactState.Layout) { return }
    $modelCompactState.Layout=$true
    try {
    $width = $modelSplit.ClientSize.Width
    $compact = $width -lt 690
    $modelLayout.RowStyles[1].Height=38
    $installedModelTab.Visible=$compact
    $availableModelTab.Visible=$compact
    if (!$compact) {
        $modelSplit.Panel1Collapsed=$false; $modelSplit.Panel2Collapsed=$false
        $target=[int][Math]::Min(395,[Math]::Max(255,$width * .35))
        $modelSplit.SplitterDistance=[Math]::Min($target,($width-$modelSplit.Panel2MinSize-$modelSplit.SplitterWidth))
    } elseif ($modelCompactState.Installed) {
        $modelSplit.Panel1Collapsed=$false; $modelSplit.Panel2Collapsed=$true
    } else {
        $modelSplit.Panel2Collapsed=$false; $modelSplit.Panel1Collapsed=$true
    }
    $installedModelTab.BackColor=if ($modelCompactState.Installed) { $theme.Selected } else { $theme.Surface }
    $availableModelTab.BackColor=if (!$modelCompactState.Installed) { $theme.Selected } else { $theme.Surface }
    $taskFilter.Button.Width=124; $sortFilter.Button.Width=148; $localCategory.Button.Width=160
    $short = $modelLayout.ClientSize.Height -lt 530
    $modelLayout.RowStyles[0].Height=if ($short) { 46 } else { 86 }
    $modelPageHeading.Controls[0].Font = if ($short) { $modelCompactTitleFont } else { $modelTitleFont }
    $modelPageHeading.Controls[1].Visible = !$short
    $modelLayout.RowStyles[3].Height = 46
    $localLayout.RowStyles[0].Height = if ($short -and $compact) { 0 } else { 31 }
    $localHeading.Visible = !($short -and $compact)
    $localLayout.RowStyles[1].Height=25
    $localLayout.RowStyles[2].Height=if ($short) { 0 } else { 22 }
    $localFilterLabel.Visible=!$short
    $localLayout.RowStyles[6].Height=if ($short) { 31 } else { 46 }
    $downloadLayout.RowStyles[0].Height = if ($short -and $compact) { 0 } elseif ($short) { 33 } else { 54 }
    $availableHead.Visible = !($short -and $compact)
    $downloadLayout.RowStyles[2].Height = if ($short) { 20 } else { 26 }
    $downloadLayout.Padding = if ($short) { [Windows.Forms.Padding]::new(12,8,12,8) } else { [Windows.Forms.Padding]::new(12) }
    $downloadLayout.RowStyles[3].Height = 40
    $downloadLayout.RowStyles[4].Height = if ($short) { 6 } else { 8 }
    $availableGuide.Visible = !$short
    $downloadLayout.RowStyles[6].Height=if ($short) { 32 } else { 42 }
    if ($short) {
        $right = if ($modelBrowser.FilesFetchFailed) { 92 } else { 0 }
        $filesStatus.SetBounds(131,2,[Math]::Max(0,($filesHeading.ClientSize.Width-131-$right)),20)
        $filesStatus.TextAlign = 'MiddleRight'
    } else {
        $filesStatus.SetBounds(0,20,$filesHeading.ClientSize.Width,17)
        $filesStatus.TextAlign = 'MiddleLeft'
    }
    $separate = $short -and $compact
    $showModelFiles = !$separate -or $modelCompactState.BrowseFiles
    $showCatalog = !$separate -or !$modelCompactState.BrowseFiles
    foreach ($control in @($searchRow,$catalogFilterRow,$searchFilters,$hubModelList.Panel)) { $control.Visible = $showCatalog }
    foreach ($control in @($filesHeading,$hubFileList.Panel,$fileDetail)) { $control.Visible = $showModelFiles }
    $catalogBack.Visible = !$showCatalog
    $fileRepoName.Visible = !$showCatalog
    if (!$showCatalog) {
        $selectedRepo = $hubModelList.List.SelectedItem
        $fileRepoName.Text = if ($selectedRepo.repo) { $selectedRepo.repo } else { $selectedRepo.PrimaryText }
        $toolTips.SetToolTip($fileRepoName,$fileRepoName.Text)
        $fileRepoName.Width = [Math]::Max(20,$availableHead.ClientSize.Width-138)
        $availableHead.Visible = $true
        $availableHead.Controls[0].Visible = $false
        $downloadLayout.RowStyles[0].Height = 40
        foreach ($row in 1..5) { $downloadLayout.RowStyles[$row].SizeType = 'Absolute'; $downloadLayout.RowStyles[$row].Height = 0 }
        $downloadLayout.RowStyles[7].SizeType = 'Percent'
        $downloadLayout.RowStyles[7].Height = 100
    } else {
        $availableHead.Controls[0].Visible = $true
        $downloadLayout.RowStyles[1].Height = 39
        $downloadLayout.RowStyles[5].SizeType = 'Percent'
        $downloadLayout.RowStyles[5].Height = 100
        $downloadLayout.RowStyles[7].SizeType = 'Absolute'
        $downloadLayout.RowStyles[7].Height = if ($showModelFiles) {
            [int][Math]::Max(58,[Math]::Min(175,$downloadLayout.ClientSize.Height * .19))
        } else { 0 }
    }
    if (!$showModelFiles) { $downloadLayout.RowStyles[6].Height = 0 }
    $downloadLayout.RowStyles[8].Height = if ($showModelFiles) { 54 } else { 0 }
    $localLayout.RowStyles[7].Height = if ($short) { 66 } else { 79 }
    $localModelList.List.ItemHeight = if ($short) { 36 } else { 54 }
    $hubModelList.List.ItemHeight = if ($short) { 40 } else { 52 }
    $hubFileList.List.ItemHeight = if ($short) { 40 } else { 52 }
    $modelLayout.PerformLayout()
    $localLayout.PerformLayout()
    $downloadLayout.PerformLayout()
    $results = $hubModelList.List
    if ($results.Visible -and $results.SelectedIndex -ge 0) {
        $page = [Math]::Max(1,[Math]::Floor($hubModelList.Panel.ClientSize.Height / [double]$results.ItemHeight))
        if ($results.SelectedIndex -lt $results.TopIndex -or $results.SelectedIndex -ge ($results.TopIndex + $page)) {
            $results.TopIndex = $results.SelectedIndex
        }
    }
    Sync-ModelList $localModelList
    Sync-ModelList $hubModelList
    Sync-ModelList $hubFileList
    } finally { $modelCompactState.Layout=$false }
}
$installedModelTab.Add_Click({
    $modelCompactState.Installed=$true
    Update-ModelLayout
    if (!$modelBrowser.Job) { Set-ModelFeedback '' }
})
$availableModelTab.Add_Click({
    $modelCompactState.Installed=$false
    $modelCompactState.BrowseFiles=$false
    Update-ModelLayout
    Set-ModelBrowserActions
})
$modelSplit.Add_SizeChanged({ Update-ModelLayout })
$modelsTab.Add_VisibleChanged({ if ($modelsTab.Visible) { Update-ModelLayout } })

function Set-ModelBrowserActions {
    $idle = !$modelBrowser.Job
    $current = $localModelList.List.SelectedItem
    $selection = $hubFileList.List.SelectedItem
    $localKey = if ($current) { Get-ModelCapacityKey $current } else { '' }
    $localBlocked = $localKey -and $localKey -eq $modelBrowser.CapacityKey -and !$modelBrowser.Capacity.fitsHost
    $residentChoice = $current -and $current.path -in @($modelRuntimeState.RouterPaths)
    $modelActivate.Text = if ($residentChoice) { 'Load now' } else { 'Use as chat model' }
    $modelActivate.Enabled = $idle -and $current -and $current.canActivate -and !$localBlocked -and
        $(if ($residentChoice) { !$current.ActiveIndicator } else { !$current.active })
    $modelServing.Enabled = $idle -and (Test-Path -LiteralPath $runtimeProfilePath -PathType Leaf)
    $modelRemove.Enabled = $idle -and $current -and [bool]$current.removable -and !$current.active -and !$current.ActiveIndicator
    $modelFolder.Enabled = Test-Path -LiteralPath (Join-Path $InstallRoot 'models') -PathType Container
    $modelRefresh.Enabled = $idle
    $modelFitButton.Enabled = $idle
    $modelFitTask.Button.Enabled = $idle
    $hubSearch.Enabled = $idle
    $taskFilter.Button.Enabled = $idle
    $sortFilter.Button.Enabled = $idle
    $capacityKey = if ($selection) { Get-ModelCapacityKey $selection } else { '' }
    $needsCapacity = $selection -and !$selection.assetId -and !(Test-ModelAlreadyOnDisk $selection)
    $capacityReady = [bool](!$needsCapacity -or ($capacityKey -and $modelBrowser.CapacityKey -eq $capacityKey -and $modelBrowser.Capacity))
    $capacityBlocked = $needsCapacity -and $capacityReady -and ![bool]$modelBrowser.Capacity.fitsHost
    $hubInstall.Enabled = $idle -and [bool]$selection -and $hubFileList.List.Visible -and
        $hubFileList.List.ClientSize.Height -ge $hubFileList.List.ItemHeight -and $capacityReady -and !$capacityBlocked
    $hubInstall.Text = if (!$selection) { 'Select file first' } elseif (!$capacityReady) { 'Checking capacity…' }
        elseif ($capacityBlocked) { 'Download blocked' } elseif (Test-ModelAlreadyOnDisk $selection) { 'Verify local file' } else { 'Download file' }
    $modelCopyPath.Enabled = [bool]$current
    $hubCopyPath.Enabled = [bool]$selection
}

function Show-ModelSlotSettings($Owner,[string]$Path,[int]$Current) {
    $prompt = [Windows.Forms.Form]::new()
    $prompt.Text = 'Concurrent requests'
    $prompt.StartPosition = 'CenterParent'
    $prompt.FormBorderStyle = 'FixedDialog'
    $prompt.ShowInTaskbar = $false
    $prompt.MaximizeBox = $false
    $prompt.MinimizeBox = $false
    $prompt.BackColor = $theme.Surface
    $prompt.ClientSize = [Drawing.Size]::new(442,155)
    $label = New-Label 'Simultaneous requests to this model' 11 -Heading
    $label.Location = [Drawing.Point]::new(20,18)
    $note = New-Label 'Each slot reserves its own context. Restart Core to apply.' 10
    $note.Location = [Drawing.Point]::new(20,45)
    $number = [Windows.Forms.NumericUpDown]::new()
    $number.SetBounds(20,92,68,31)
    $number.AccessibleName = 'Concurrent requests per model'
    $number.Minimum = 1; $number.Maximum = 3
    $number.Value = [Math]::Max(1,[Math]::Min(3,$Current))
    Set-FieldStyle $number
    $apply = New-Button 'Save' 94 -Primary
    $apply.SetBounds(220,92,94,34)
    $apply.DialogResult = 'OK'
    $cancel = New-Button 'Cancel' 94
    $cancel.SetBounds(326,92,94,34)
    $cancel.DialogResult = 'Cancel'
    $prompt.AcceptButton = $apply
    $prompt.CancelButton = $cancel
    $prompt.Controls.AddRange(@($label,$note,$number,$apply,$cancel))
    try {
        if ($prompt.ShowDialog($Owner) -eq 'OK') {
            Invoke-ModelBrowserAction 'SetModelSlots' @{LocalPath=$Path; ParallelRequests=[int]$number.Value} 'Checking the model memory budget…'
            $Owner.Close()
        }
    } finally { $prompt.Dispose() }
}

function Show-ModelFileDetails([string]$FileName,[string]$Path,[string]$Details,[switch]$LocalChat) {
    $dialog = [Windows.Forms.Form]::new()
    $dialog.Text = 'Model file details'
    $dialog.StartPosition = 'CenterParent'
    $dialog.ClientSize = [Drawing.Size]::new(502,250)
    $dialog.MinimumSize = [Drawing.Size]::new(518,240)
    $dialog.ShowInTaskbar = $false
    $dialog.AutoScaleMode = 'None'
    $dialog.BackColor = $theme.Surface
    $dialog.ForeColor = $theme.Ink
    $dialog.Icon = $form.Icon
    $dialog.Add_HandleCreated({ param($sender,$eventArgs)
        $dark = 1
        $null = [AIStation.WindowsTaskbar]::DwmSetWindowAttribute($sender.Handle,20,[ref]$dark,4)
    })
    $text = [Windows.Forms.TextBox]::new()
    $text.SetBounds(20,20,462,162)
    $text.Anchor = 'Top,Bottom,Left,Right'
    $text.Font = New-StationFont 11
    $text.Multiline = $true
    $text.ReadOnly = $true
    $text.ScrollBars = 'Vertical'
    $text.BackColor = $theme.Background
    $text.ForeColor = $theme.Ink
    $text.AccessibleName = 'File name, full path, and model details'
    $text.Text = "$FileName`r`n`r`n$Path`r`n`r`n$Details"
    $copy = New-Button 'Copy path' 112
    $copy.SetBounds(20,196,112,34)
    $copy.Anchor = 'Bottom,Left'
    $copy.Tag = $Path
    $copy.Add_Click({ param($sender,$eventArgs)
        try { [Windows.Forms.Clipboard]::SetText([string]$sender.Tag); $sender.Text = 'Path copied' }
        catch { Show-Error 'The clipboard is unavailable.' }
    })
    $close = New-Button 'Close' 88
    $close.SetBounds(394,196,88,34)
    $close.Anchor = 'Bottom,Right'
    $close.DialogResult = 'OK'
    $dialog.AcceptButton = $close
    $dialog.CancelButton = $close
    $dialog.Controls.AddRange(@($text,$copy,$close))
    if ($LocalChat) {
        $profile = Read-ModelRuntimeProfile $runtimeProfilePath
        $companionSpec = $profile.ConcurrentModels | Where-Object Path -eq $Path | Select-Object -First 1
        if ($profile.Model -eq $Path -or $companionSpec) {
            $slots = if ($companionSpec) { [int]$companionSpec.ParallelRequests } else { [int]$profile.PrimaryRequests }
            $settings = New-Button 'Slots…' 66
            $settings.SetBounds(323,196,66,34)
            $settings.Anchor = 'Bottom,Left'
            $settings.AccessibleName = 'Set concurrent requests for this model'
            $settings.Tag = @{Path=$Path; Count=$slots}
            $settings.Add_Click({ param($sender,$eventData)
                Show-ModelSlotSettings ($sender.FindForm()) $sender.Tag.Path $sender.Tag.Count
            })
            $dialog.Controls.Add($settings)
        }
        if ($profile.Model -and $profile.Model -ne $Path) {
            $isCompanion = $Path -in @($profile.ConcurrentModels | ForEach-Object Path)
            $caption = if ($isCompanion) { 'Remove from serving' }
                elseif (Test-StationOnDemandMode $profile) { 'Configure on-demand model' } else { 'Use as companion' }
            $companion = New-Button $caption 176
            $companion.SetBounds(142,196,176,34)
            $companion.Anchor = 'Bottom,Left'
            $companion.Tag = @{Path=$Path; Clear=$isCompanion; OnDemand=(Test-StationOnDemandMode $profile)}
            $companion.Add_Click({ param($sender,$eventArgs)
                $owner = $sender.FindForm()
                $settings = $sender.Tag
                $message = if ($settings.Clear) { 'Remove the companion from the configuration? Restart Core to apply.' }
                    elseif ($settings.OnDemand) { 'Save custom serving settings for this on-demand model? Restart Core to apply.' }
                    else { 'Serve this file alongside the other configured chat models? The combined memory budget is checked before saving. Restart Core to apply.' }
                if ([Windows.Forms.MessageBox]::Show($owner,$message,'Companion model','YesNo','Question',[Windows.Forms.MessageBoxDefaultButton]::Button2) -ne 'Yes') { return }
                $options = @{ LocalPath=$settings.Path; ClearCompanion=$settings.Clear }
                Invoke-ModelBrowserAction 'ConfigureCompanion' $options 'Updating the model serving list…'
                $owner.Close()
            })
            $dialog.Controls.Add($companion)
        }
    }
    $dialog.ActiveControl = $close
    try { [void]$dialog.ShowDialog($form) } finally { $dialog.Dispose() }
}

function Show-StationModelFit($Recommendations) {
    $dialog = [Windows.Forms.Form]::new()
    $roleName = @{chat='general chat'; coding='coding'; reasoning='reasoning'}[$Recommendations.role]
    $dialog.Text = "Model fit for $roleName"
    $dialog.StartPosition = 'CenterParent'
    $dialog.ClientSize = [Drawing.Size]::new(650,430)
    $dialog.MinimumSize = [Drawing.Size]::new(550,388)
    $dialog.ShowInTaskbar = $false
    $dialog.BackColor = $theme.Surface
    $dialog.ForeColor = $theme.Ink
    $dialog.Icon = $form.Icon
    $dialog.Add_HandleCreated({ param($sender,$eventArgs)
        $darkTitle=1
        $null=[AIStation.WindowsTaskbar]::DwmSetWindowAttribute($sender.Handle,20,[ref]$darkTitle,4)
    })
    $layout = New-PageLayout $dialog @(55,0,64,32,44)
    $layout.Padding = [Windows.Forms.Padding]::new(18)
    $resources = "$($Recommendations.contextSize) tokens · $(Format-ModelSize $Recommendations.availableRamBytes) free RAM"
    if ($Recommendations.gpuDevices.Count) {
        $names = @($Recommendations.gpuDevices | ForEach-Object { "$($_.Name) $(Format-ModelSize $_.FreeBytes) free" })
        $resources += ' · ' + ($names -join ' · ')
    }
    $summary = New-Label "Compare local models for $roleName.`r`n$resources" 10
    $summary.AutoSize = $false
    $summary.Dock = 'Fill'
    $layout.Controls.Add($summary,0,0)

    $choiceList = New-ModelList 'Model fit results'
    $choices = $choiceList.List
    $choices.ItemHeight = 48
    $labels = @{fitsNow='Fits now'; needsFreeMemory='Needs free memory'; selected='Already selected';
                tooLarge='Exceeds capacity'; needsDisk='Needs disk space'; unknown='Capacity unknown'}
    $rows = @(foreach ($candidate in @($Recommendations.catalog) + @($Recommendations.installed)) {
        if (!$candidate) { continue }
        $source = if ($candidate.path) { 'Installed' } else { 'Download' }
        $name = Format-ModelDisplayName $candidate.name
        $placement = if ($candidate.capacity.gpuDevice) { "$($candidate.capacity.backend) $($candidate.capacity.gpuDevice)" } else { [string]$candidate.capacity.backend }
        $hint = if (!$candidate.path) { '' }
            elseif ($Recommendations.onDemand) { ' On-demand mode loads one model at a time.' }
            elseif ($Recommendations.companionCount) { ' Core checks your companion models together when you apply a change.' }
            else { '' }
        $description = "$(Format-ModelSize $candidate.size) · $placement`r`n$($candidate.capacity.message)$hint"
        if ($candidate.status -eq 'needsDisk') { $description = 'This download needs more space on the models drive, including its reserve.' }
        [pscustomobject]@{
            PrimaryText=$name
            SecondaryText=(@($candidate.developer,$source,$labels[$candidate.status]) | Where-Object { $_ }) -join ' · '
            label="$name · $source · $($labels[$candidate.status])"
            Item=$candidate
            Description=$description
        }
    })
    Set-ModelListItems $choiceList $rows
    $layout.Controls.Add($choiceList.Panel,0,1)
    $detail = New-Label 'There are no candidates for this task.' 9.5
    $detail.AutoSize = $false
    $detail.AutoEllipsis = $true
    $detail.Dock = 'Fill'
    $detail.Padding = [Windows.Forms.Padding]::new(0,5,0,2)
    $layout.Controls.Add($detail,0,2)
    $note = New-Label 'These are suggestions based on hardware fit. You can browse other models in the full catalog.' 9.5
    $note.AutoSize = $false
    $note.Dock = 'Fill'
    $layout.Controls.Add($note,0,3)
    $actions = [Windows.Forms.FlowLayoutPanel]::new()
    $actions.Dock = 'Fill'
    $actions.FlowDirection = 'RightToLeft'
    $actions.WrapContents = $false
    $close = New-Button 'Close' 96
    $close.DialogResult = 'Cancel'
    $dialog.CancelButton = $close
    $apply = New-Button 'Use as chat model' 154 -Primary
    foreach ($button in @($close,$apply)) { $button.Margin = [Windows.Forms.Padding]::new(8,0,0,0) }
    $apply.DialogResult = 'OK'
    $choices.Add_SelectedIndexChanged({
        $item = $choices.SelectedItem.Item
        $apply.Enabled = $item -and $item.status -in @('fitsNow','needsFreeMemory')
        $apply.Text = if ($item.id) { 'Download model' } else { 'Use as chat model' }
        if (!$item) { return }
        $detail.Text = $choices.SelectedItem.Description
        $detail.AccessibleDescription = $detail.Text
    }.GetNewClosure())
    $apply.Enabled = $false
    $actions.Controls.AddRange(@($close,$apply))
    $layout.Controls.Add($actions,0,4)
    if ($rows) {
        $choice = $rows | Where-Object { $_.Item.status -eq 'fitsNow' } | Select-Object -First 1
        if (!$choice) { $choice = $rows | Where-Object { $_.Item.status -eq 'needsFreeMemory' } | Select-Object -First 1 }
        if ($choice) { $choices.SelectedItem = $choice } else { $choices.SelectedIndex = 0 }
    }
    $dialog.ActiveControl = $choices
    try {
        if ($dialog.ShowDialog($form) -ne 'OK' -or !$choices.SelectedItem) { return }
        $item = $choices.SelectedItem.Item
        if ($item.id) {
            Invoke-ModelBrowserAction 'Download' @{ ModelId=$item.id; Resume=$true } 'Downloading and verifying the model…'
        } elseif ($item.path) {
            Invoke-ModelBrowserAction 'ActivateLocal' @{ LocalPath=$item.path; ContextSize=$Recommendations.contextSize } 'Saving selected model…'
        }
    } finally { $dialog.Dispose() }
}

function Set-InstalledModelRows {
    $query = $localFilter.Text.Trim()
    if ($query -eq $localTextCue) { $query = '' }
    $queryKey = $query -replace '[\s_-]+',''
    $rows = foreach ($entry in $modelBrowser.Installed) {
        if (!$entry) { continue }
        $match = "$($entry.filename) $($entry.runtime) $($entry.category) $($entry.relativePath)"
        if ($queryKey -and ($match -replace '[\s_-]+','').IndexOf($queryKey,[StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        if ($localCategory.Value -and ([string]$entry.category).ToLowerInvariant() -ne $localCategory.Value) { continue }
        $entry
    }
    $preferredPath = $localModelList.List.SelectedItem.path
    $modelBrowser.UpdatingInstalled = $true
    try {
        Set-ModelListItems $localModelList $rows
        if ($localModelList.List.Items.Count) {
            $preferred = $rows | Where-Object path -eq $preferredPath | Select-Object -First 1
            $localModelList.List.SelectedIndex = if ($preferred) { $localModelList.List.Items.IndexOf($preferred) } else { 0 }
        } else {
            $localDetails.Text = if ($modelBrowser.Installed.Count) { 'No installed models match this filter.' } else { 'No installed models were found. Download a verified model from the catalog.' }
        }
    } finally { $modelBrowser.UpdatingInstalled = $false }
    Set-ModelBrowserActions
}

function Invoke-ModelBrowserAction([string]$Action,[hashtable]$Options,[string]$Message) {
    if ($modelBrowser.Job) { return }
    try {
        $literalRoot = "'" + $InstallRoot.Replace("'","''") + "'"
        $literalManager = "'" + $modelManager.Replace("'","''") + "'"
        $command = "& $literalManager -InstallRoot $literalRoot -Action '$Action'"
        foreach ($key in $Options.Keys) {
            if ($key -in @('Append','CapacityKey')) { continue }
            $value = $Options[$key]
            if ($null -eq $value -or $value -eq '') { continue }
            if ($key -in @('Resume','ClearCompanion')) { if ($value) { $command += " -$key" }; continue }
            $literal = "'" + ([string]$value).Replace("'","''") + "'"
            $command += " -$key $literal"
        }
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $info = [Diagnostics.ProcessStartInfo]::new()
        $info.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
        $info.Arguments = '-NoLogo -NoProfile -NonInteractive -EncodedCommand ' + $encoded
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.StandardOutputEncoding = [Text.Encoding]::UTF8
        $info.EnvironmentVariables.Remove('PSModulePath')
        $process = [Diagnostics.Process]::Start($info)
        $modelBrowser.Job = @{
            Action=$Action; Options=$Options; Process=$process
            Stdout=$process.StandardOutput.ReadToEndAsync(); Stderr=$process.StandardError.ReadToEndAsync()
        }
        $modelStatus.Text = $Message
        Set-ModelFeedback $Message -Busy
        Set-ModelBrowserActions
        $modelBrowserTimer.Start()
    } catch {
        $modelBrowser.LoadingPage = $false
        $modelStatus.Text = Format-ModelError $_.Exception.Message
        Set-ModelFeedback $modelStatus.Text
        Set-ModelBrowserActions
    }
}

function Show-ModelResults($Result,[bool]$Media,[bool]$Append) {
    $rows = foreach ($entry in $Result.results) {
        if (!$entry) { continue }
        if ($Media) {
            $publisher = ([string]$entry.repoId -split '/',2)[0]
            $displayName = Format-ModelDisplayName $entry.name
            $size = if ($entry.sizeBytes) { Format-ModelSize $entry.sizeBytes } else { 'size unavailable' }
            [pscustomobject]@{label="$displayName  ·  $publisher"; PrimaryText=$displayName; SecondaryText=$publisher; tooltip="$displayName`r`nPublisher: $publisher`r`nSize: $size`r`nAsset: $($entry.id)"; asset=$entry}
        } else {
            $repoParts = ([string]$entry.repo) -split '/',2
            $publisher = if ($repoParts.Count -gt 1) { $repoParts[0] } else { '' }
            $modelNameRaw = if ($repoParts.Count -gt 1) { $repoParts[1] } else { [string]$entry.repo }
            $modelName = Format-ModelDisplayName $modelNameRaw
            $task = if ($entry.pipelineTag) { [string]$entry.pipelineTag } else { 'task not reported' }
            [pscustomobject]@{label="$modelName  ·  $publisher"; PrimaryText=$modelName; SecondaryText=$publisher; tooltip="$modelName`r`nRepository: $($entry.repo)`r`nTask: $task"; repo=$entry.repo; task=$entry.pipelineTag}
        }
    }
    if ($Append) {
        foreach ($row in $rows) {
            $key = if ($row.repo) { $row.repo } else { $row.asset.id }
            if (!$modelBrowser.SeenRepos.ContainsKey($key)) { $modelBrowser.SeenRepos[$key] = $true; [void]$hubModelList.List.Items.Add($row) }
        }
        Sync-ModelList $hubModelList
    } else {
        Set-ModelListItems $hubModelList $rows
        foreach ($row in $rows) {
            $key = if ($row.repo) { $row.repo } else { $row.asset.id }
            if ($key) { $modelBrowser.SeenRepos[$key]=$true }
        }
        Set-ModelListItems $hubFileList @()
    }
    $count = $hubModelList.List.Items.Count
    $hubResultStatus.Text = if ($Media) { "$count supported media assets" } else { "$count compatible models" }
    if (!$count) { $hubResultStatus.Text += ' · Try another search or filter.' }
}

$modelBrowserTimer = [Windows.Forms.Timer]::new()
$modelBrowserTimer.Interval = 180
$modelBrowserTimer.Add_Tick({
    $job = $modelBrowser.Job
    if (!$job.Process.HasExited -or !$job.Stdout.IsCompleted -or !$job.Stderr.IsCompleted) { return }
    $modelBrowserTimer.Stop()
    $modelBrowser.Job = $null
    try {
        $raw = $job.Stdout.GetAwaiter().GetResult()
        $result = $raw | ConvertFrom-Json
        if (!$result.ok -or $job.Process.ExitCode -ne 0) {
            if ($result.error) { throw $result.error }
            $errorText = $job.Stderr.GetAwaiter().GetResult().Trim()
            if (!$errorText) { $errorText = 'The model manager did not return a result.' }
            throw $errorText
        }
        switch ($job.Action) {
            'Installed' {
                $modelBrowser.Installed = @(foreach ($entry in ($result.models | Sort-Object -Property @{Expression='active';Descending=$true}, runtime, filename)) {
                    if (!$entry) { continue }
                    $displayName = Format-ModelDisplayName $entry.filename
                    $entry | Add-Member -NotePropertyName label -NotePropertyValue "$displayName  ·  $($entry.category)" -Force
                    $entry | Add-Member -NotePropertyName PrimaryText -NotePropertyValue $displayName -Force
                    $detail = if ($entry.expectedParts) { "$($entry.partCount)/$($entry.expectedParts) GGUF parts" } else { "$($entry.category)  ·  $($entry.runtime)" }
                    $entry | Add-Member -NotePropertyName SecondaryText -NotePropertyValue "$detail  ·  $(Format-ModelSize $entry.size)" -Force
                    $entry | Add-Member -NotePropertyName tooltip -NotePropertyValue "$displayName`r`n$detail`r`nSize: $(Format-ModelSize $entry.size)`r`nPath: $($entry.path)`r`n$($entry.inventoryNote)".Trim() -Force
                    $entry | Add-Member -NotePropertyName ActiveIndicator -NotePropertyValue ([bool]($entry.path -eq $modelRuntimeState.ActivePath)) -Force
                    $entry
                })
                Set-InstalledModelRows
                $counts = "$($result.chatCount) chat models  ·  $($result.assetCount) assets"
                $localCounts.Text = $counts
                $localHeading.AccessibleDescription = $counts
                $modelStatus.Text = "$($result.chatCount) chat models and $($result.assetCount) supporting files."
                if ($modelBrowser.InitialSearch) { $modelBrowser.InitialSearch = $false; Start-ModelSearch 1 }
            }
            'Search' {
                $modelBrowser.Cursor = $result.nextCursor
                $modelBrowser.Page = [int]$result.page
                $append = [bool]$job.Options.Append
                Show-ModelResults $result $false $append
                if (!$append) {
                    try {
                        $cache = [pscustomobject]@{ savedAt=(Get-Date).ToString('o'); query=$modelBrowser.Search.Query; task=$modelBrowser.Search.Task; sort=$modelBrowser.Search.Sort; result=$result }
                        Write-JsonAtomic $modelBrowser.CachePath $cache
                    } catch {}
                }
                $modelStatus.Text = 'Select a repository to load verified files.'
            }
            'MediaSearch' {
                Show-ModelResults $result $true $false
                $modelStatus.Text = 'Select an asset to see its install details.'
            }
            'Files' {
                if ($modelBrowser.FilesSelectionPending -or $hubModelList.List.SelectedItem.repo -ne $job.Options.RepoId) { break }
                $rows = foreach ($file in $result.details.files) {
                    if (!$file) { continue }
                    $fileName = Format-ModelDisplayName $file.filename
                    $size = Format-ModelSize $file.size
                    [pscustomobject]@{
                        label="$fileName  ·  $size"; PrimaryText=$fileName; SecondaryText=$size
                        tooltip="$file.filename`r`nSize: $size`r`nRevision: $($result.details.revision)`r`nRepository: $($result.details.repo)"
                        file=$file.filename; size=$file.size; repo=$result.details.repo; revision=$result.details.revision
                        path=Join-Path $InstallRoot ("models/hub/$($result.details.repo)/$($result.details.revision)/$($file.filename)")
                    }
                }
                Set-ModelListItems $hubFileList $rows
                if ($hubFileList.List.Items.Count) {
                    $hubFileList.List.SelectedIndex=-1
                    $filesStatus.Text = 'Select a file, review its details, then download it.'
                    $modelStatus.Text = "$($hubFileList.List.Items.Count) compatible files available."
                } else {
                    $filesStatus.Text = 'No verified GGUF files found.'
                    $modelStatus.Text = $filesStatus.Text
                }
            }
            { $_ -in @('Download','HubDownload','MediaDownload') } {
                if ($result.verified) { Invoke-ModelBrowserAction 'Installed' @{} 'Download verified. Refreshing the installed models…' }
            }
            'Recommend' {
                $modelStatus.Text = 'Model fit checked for current hardware.'
                Show-StationModelFit $result.recommendations
            }
            'Capacity' {
                $modelBrowser.Capacity = $result.capacity
                $modelBrowser.CapacityKey = [string]$job.Options.CapacityKey
                $capacity = $result.capacity
                if ($capacity) {
                    $fits = [bool]$capacity.fitsHost
                    $canStart = [bool]$capacity.canStart
                    $state = if ($capacity.unknown) { 'Capacity unknown' } elseif (!$fits) { 'Will not fit this host' } elseif (!$canStart) { 'Fits, but the host is busy' } else { 'Fits this host' }
                    $resources = @()
                    if ($capacity.modelBytes) { $resources += "model $(Format-ModelSize $capacity.modelBytes)" }
                    if ($capacity.availableRamBytes) { $resources += "RAM free $(Format-ModelSize $capacity.availableRamBytes)" }
                    if ($capacity.availableGpuBytes) { $resources += "GPU free $(Format-ModelSize $capacity.availableGpuBytes)" }
                    if ($capacity.backend -and $canStart) { $resources += "$($capacity.backend), $($capacity.gpuLayers) GPU layers, $($capacity.contextSize) context" }
                    $recommendation = if ($capacity.message) { [string]$capacity.message } elseif ($capacity.reasons) { (@($capacity.reasons) -join ' ') } else { '' }
                    $summary = ($state + $(if ($resources.Count) { ' · ' + ($resources -join ', ') } else { '' }))
                    if ($recommendation) { $summary += "`r`n$recommendation" }
                    if ($job.Options.LocalPath -and $localModelList.List.SelectedItem -and $localModelList.List.SelectedItem.path -eq $job.Options.LocalPath) {
                        $localDetails.Text = $summary
                        $localDetails.AccessibleDescription = $summary
                    } elseif ($hubFileList.List.SelectedItem -and (Get-ModelCapacityKey $hubFileList.List.SelectedItem) -eq $modelBrowser.CapacityKey) {
                        $hubFileDetail.Text = $hubFileDetail.Text.Split("`r`n")[0] + "`r`n" + $summary
                        $hubFileDetail.AccessibleDescription = $summary
                        $toolTips.SetToolTip($hubFileDetail,$summary)
                    }
                    $modelStatus.Text = $state
                }
            }
            'RemoveLocal' {
                Invoke-ModelBrowserAction 'Installed' @{} "Removed $($result.filename). Refreshing the installed models…"
            }
            'ConfigureCompanion' {
                $modelStatus.Text = 'Companion configuration saved. Choose Restart core to apply it.'
                $modelRuntimeState.Next = [DateTime]::MinValue
                $modelRestart.Enabled = $true
            }
            'SetServingMode' {
                $modelStatus.Text = if ($result.restartRequired) { 'Serving mode saved. Restart the core to apply it.' } else { 'Serving mode is already configured.' }
                $modelRuntimeState.Next = [DateTime]::MinValue
            }
            'SetModelSlots' {
                $modelStatus.Text = if ($result.restartRequired) { 'Request slots saved. Restart the core to apply them.' } else { 'Request slot count is already configured.' }
                $modelRuntimeState.Next = [DateTime]::MinValue
            }
            'SwitchRouter' {
                $modelStatus.Text = "Loaded $($result.modelName). Select this model in your AI client."
                $modelRuntimeState.Next = [DateTime]::MinValue
            }
            'ActivateLocal' {
                $modelBrowser.ActiveMessage = if ($result.restartRequired) { 'Chat model selected. Choose Restart core to load it.' } else { 'This chat model is already configured.' }
                $modelRuntimeState.Next = [DateTime]::MinValue
                Invoke-ModelBrowserAction 'Installed' @{} $modelBrowser.ActiveMessage
            }
        }
        if ($job.Action -eq 'Installed' -and $modelBrowser.ActiveMessage) {
            $modelStatus.Text = $modelBrowser.ActiveMessage
            $modelBrowser.ActiveMessage = $null
        }
    } catch {
        $modelStatus.Text = Format-ModelError $_.Exception.Message
        Set-ModelFeedback $modelStatus.Text
        if ($job.Action -eq 'Files') {
            $filesStatus.Text = 'Could not load compatible files.'
            $modelBrowser.FilesFetchFailed = $true
            $filesRetry.Visible = $true
            Update-ModelLayout
        }
        if ($job.Action -eq 'Installed') { $localDetails.Text='Reading installed models failed.' }
        if ($job.Action -eq 'Search') {
            try {
                if (Test-Path -LiteralPath $modelBrowser.CachePath -PathType Leaf) {
                    $cache = Get-Content -LiteralPath $modelBrowser.CachePath -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ($cache.query -ne $modelBrowser.Search.Query -or $cache.task -ne $modelBrowser.Search.Task -or $cache.sort -ne $modelBrowser.Search.Sort) { throw 'No cache for these filters.' }
                    $modelBrowser.Cursor = ''
                    Show-ModelResults $cache.result $false $false
                    $when = ([DateTime]::Parse($cache.savedAt)).ToLocalTime().ToString('g')
                    $hubResultStatus.Text = "Offline · cached $when. Search again to retry."
                } else { throw 'no cache' }
            } catch { $hubResultStatus.Text='Search unavailable. Check connectivity and try again.' }
        }
        if ($job.Action -eq 'MediaSearch') { $hubResultStatus.Text='Media search unavailable. Check connectivity and try again.' }
        if ($job.Action -eq 'Capacity') {
            $modelBrowser.Capacity = [pscustomobject]@{ unknown=$true; message='Capacity is unknown. The manager could not inspect this host.' }
            $modelBrowser.CapacityKey = [string]$job.Options.CapacityKey
            if ($job.Options.LocalPath) { $localDetails.Text = 'Capacity unknown · the model manager could not inspect this host.' }
            else { $hubFileDetail.Text = $hubFileDetail.Text.Split("`r`n")[0] + "`r`nCapacity unknown · check again before starting a large model." }
        }
    } finally {
        $job.Process.Dispose()
        $modelBrowser.LoadingPage = $false
        if (!$modelBrowser.Job -and $modelBrowser.FilesSelectionPending) { Select-HubRepo }
        if (!$modelBrowser.Job) {
            $offPane = $modelTabs.Visible -and $modelCompactState.Installed -and $job.Action -in @('Search','MediaSearch','Files')
            Set-ModelFeedback $(if (!$offPane) { $modelStatus.Text } else { '' })
        }
        Set-ModelBrowserActions
        if (!$modelBrowser.Job -and $modelBrowser.PendingCapacity) {
            $pending = $modelBrowser.PendingCapacity
            $modelBrowser.PendingCapacity = $null
            Start-ModelCapacity $pending.File $pending.LocalPath
        }
    }
})

$hubModelList.Scroll.Add_ValueChanged({
    param($sender,$eventData)
    if (!$sender.Tag.Synchronizing -and !$modelBrowser.Media -and !$modelBrowser.Job -and !$modelBrowser.LoadingPage -and $modelBrowser.Cursor -and $sender.Value -ge $sender.Limit) {
        $nextPage = $modelBrowser.Page + 1
        if ($modelBrowser.Cursors.Count -lt $nextPage) { $modelBrowser.Cursors += $modelBrowser.Cursor }
        Start-ModelSearch $nextPage
    }
})

function Start-ModelSearch([int]$Page) {
    if ($modelBrowser.Job) { return }
    if ($modelBrowser.LoadingPage) { return }
    $modelBrowser.LoadingPage = $true
    if ($Page -eq 1) {
        $modelCompactState.BrowseFiles=$false
        $query = $hubQuery.Text.Trim()
        if ($query -eq $hubTextCue) { $query = '' }
        $modelBrowser.Search = @{ Query=$query; Task=$taskFilter.Value; Sort=$sortFilter.Value; PageSize=30 }
        $modelBrowser.Cursors = @('')
        $modelBrowser.Cursor = ''
        $modelBrowser.SeenRepos = @{}
    }
    $params = $modelBrowser.Search.Clone()
    $modelBrowser.Media = $params.Task -like 'media:*'
    $hubResultStatus.Text = 'Searching…'
    if ($Page -eq 1) { Set-ModelListItems $hubModelList @(); Set-ModelListItems $hubFileList @() }
    if ($modelBrowser.Media) {
        Invoke-ModelBrowserAction 'MediaSearch' @{ Query=$params.Query; Task=$params.Task.Substring(6) } 'Reading compatible ComfyUI assets…'
    } else {
        $params.Page = $Page
        $params.Cursor = $modelBrowser.Cursors[$Page-1]
        $params.Append = ($Page -gt 1)
        Invoke-ModelBrowserAction 'Search' $params 'Searching compatible model index…'
    }
}

function Select-HubRepo {
    $row = $hubModelList.List.SelectedItem
    Set-ModelListItems $hubFileList @()
    $filesStatus.Text = 'Select a model to see its files.'
    $modelBrowser.FilesFetchFailed = $false
    $filesRetry.Visible = $false
    $modelBrowser.FilesSelectionPending = [bool]($row -and $modelBrowser.Job)
    if (!$row) { return }
    if ($modelBrowser.Job) {
        $filesStatus.Text = 'Waiting to load files for this model…'
        return
    }
    if ($modelBrowser.Media) {
        $asset = $row.asset
        $assetSize = Format-ModelSize $asset.sizeBytes
        Set-ModelListItems $hubFileList @([pscustomobject]@{
            label="$($asset.filename)  ·  $assetSize"; PrimaryText=$asset.filename; SecondaryText=$assetSize
            tooltip="$($asset.filename)`r`nSize: $assetSize`r`nAsset: $($asset.id)"
            assetId=$asset.id; size=$asset.sizeBytes; file=$asset.filename; path=$asset.path
        })
        $hubFileList.List.SelectedIndex = -1
        $filesStatus.Text = 'Select the asset, review its details, then download it.'
        $modelStatus.Text = "ComfyUI   ·   $($asset.repoId)   ·   $(Format-ModelSize $asset.sizeBytes)"
    } else {
        $filesStatus.Text = 'Reading files and revision metadata…'
        Invoke-ModelBrowserAction 'Files' @{ RepoId=$row.repo } 'Reading compatible files…'
    }
    Set-ModelBrowserActions
}

function Test-ModelAlreadyOnDisk($File) {
    if (!$File.path -or !$File.size) { return $false }
    return [bool]($modelBrowser.Installed | Where-Object { $_.path -eq $File.path -and $_.size -eq $File.size } | Select-Object -First 1)
}
function Get-ModelCapacityKey($File) {
    if (!$File) { return '' }
    $size = if ($null -ne $File.size) { [long]$File.size } else { 0L }
    return "$(if ($File.path) { [string]$File.path } else { [string]$File.file }):$size"
}
function Start-ModelCapacity($File,[string]$LocalPath) {
    if (!$File -or (!$LocalPath -and ($File.assetId -or (Test-ModelAlreadyOnDisk $File)))) { return }
    $key = Get-ModelCapacityKey $File
    if (!$key -or $modelBrowser.CapacityKey -eq $key) { return }
    if ($modelBrowser.Job) {
        $modelBrowser.PendingCapacity = @{ File=$File; LocalPath=$LocalPath }
        return
    }
    $modelBrowser.Capacity = $null
    $modelBrowser.CapacityKey = ''
    $options = @{ CapacityKey=$key }
    if ($LocalPath) { $options.LocalPath = $LocalPath } else { $options.FileBytes = [long]$File.size }
    Invoke-ModelBrowserAction 'Capacity' $options 'Checking estimated RAM, VRAM, and host capacity…'
}
function Start-ModelTransfer {
    $file = $hubFileList.List.SelectedItem
    if (!$file -or !$hubInstall.Enabled -or $modelBrowser.Job) { return }
    $size = Format-ModelSize $file.size
    $purpose = if (Test-ModelAlreadyOnDisk $file) { 'AI Station checks the local file and reports any integrity mismatch.' }
        else { 'AI Station verifies the file before it appears in Installed models.' }
    $caption = if (Test-ModelAlreadyOnDisk $file) { 'Verify local model' } else { 'Download model' }
    if ([Windows.Forms.MessageBox]::Show($form,"$($file.file)`r`n$size`r`n`r`n$purpose`r`n`r`nDestination:`r`n$($file.path)",
        $caption,'YesNo','Question',[Windows.Forms.MessageBoxDefaultButton]::Button2) -ne 'Yes') { return }
    $params = if ($file.assetId) { @{AssetId=$file.assetId} } else { @{RepoId=$file.repo;Filename=$file.file;Revision=$file.revision} }
    $action = if ($file.assetId) { 'MediaDownload' } else { 'HubDownload' }
    $params.Resume=$true
    Invoke-ModelBrowserAction $action $params 'Installing and verifying. You can keep using the other tabs.'
}

$modelRefresh.Add_Click({ Invoke-ModelBrowserAction 'Installed' @{} 'Refreshing local models…' })
$modelFitButton.Add_Click({
    Invoke-ModelBrowserAction 'Recommend' @{ Role=$modelFitTask.Value } 'Checking model fit for this PC…'
})
$modelRemove.Add_Click({
    $entry = $localModelList.List.SelectedItem
    if (!$entry -or !$entry.removable -or $entry.active -or $entry.ActiveIndicator) { return }
    $warning = if ($entry.removalWarning) { "`r`n$($entry.removalWarning)" } else { '' }
    if ([Windows.Forms.MessageBox]::Show($form,"Remove '$(Format-ModelDisplayName $entry.filename)' from this AI Station installation? This cannot be undone.$warning",'Remove local model','YesNo','Warning',[Windows.Forms.MessageBoxDefaultButton]::Button2) -eq 'Yes') {
        Invoke-ModelBrowserAction 'RemoveLocal' @{ LocalPath=$entry.path } 'Removing selected local model…'
    }
})
$modelsTab.Add_VisibleChanged({
    if ($modelsTab.Visible -and !$modelBrowser.Loaded) {
        $modelBrowser.Loaded = $true
        $modelBrowser.InitialSearch = $true
        Invoke-ModelBrowserAction 'Installed' @{} 'Scanning local model folders…'
    }
})
$localFilter.Add_TextChanged({ Set-InstalledModelRows })
$localModelList.List.Add_SelectedIndexChanged({
    $entry = $localModelList.List.SelectedItem
    if ($entry) {
        $localDetails.Text = if ($entry.inventoryNote) { $entry.inventoryNote } else {
            "Runtime: $($entry.runtime)  ·  $(Format-ModelSize $entry.size)" + [Environment]::NewLine +
                $(if ($entry.ActiveIndicator) { 'This model is running.' } elseif (!$entry.removable) { 'This file is protected.' } else { '' })
        }
        $localDetails.AccessibleDescription = "Full path: $($entry.path)"
        $toolTips.SetToolTip($localDetails, ($localDetails.Text + [Environment]::NewLine + "Full path: $($entry.path)" + [Environment]::NewLine + $entry.removalReason).Trim())
    }
    if ($entry.canActivate -and !$modelBrowser.UpdatingInstalled) { Start-ModelCapacity $entry ([string]$entry.path) }
    Set-ModelBrowserActions
})
$modelCopyPath.Add_Click({
    $entry = $localModelList.List.SelectedItem
    if ($entry -and $entry.path) {
        Show-ModelFileDetails $entry.filename $entry.path ($localDetails.Text + "`r`n" + $entry.removalReason) -LocalChat:$entry.canActivate
    }
})
$modelFolder.Add_Click({
    $entry = $localModelList.List.SelectedItem
    $folder = if ($entry) { Split-Path -Parent $entry.path } else { Join-Path $InstallRoot 'models' }
    if (Test-Path -LiteralPath $folder -PathType Container) { Start-Process -FilePath $folder }
})
$modelActivate.Add_Click({
    $entry = $localModelList.List.SelectedItem
    if (!$entry -or !$entry.canActivate) { return }
    if ($entry.path -in @($modelRuntimeState.RouterPaths)) {
        Invoke-ModelBrowserAction 'SwitchRouter' @{ LocalPath=$entry.path } 'Checking available resources and loading the model…'
        return
    }
    if ($entry.active) { return }
    if ([Windows.Forms.MessageBox]::Show($form,"Use '$(Format-ModelDisplayName $entry.filename)' as the chat model after restart?",
        'Activate model','YesNo','Question') -eq 'Yes') {
        Invoke-ModelBrowserAction 'ActivateLocal' @{ LocalPath=$entry.path } 'Saving selected model…'
    }
})
$modelServing.Add_Click({
    $profile = Read-ModelRuntimeProfile $runtimeProfilePath
    if (!$profile.Model) { Show-Info 'Select a primary chat model first.'; return }
    $message = "Choose Yes to discover installed chat models and load them as needed, one at a time. Choose No to serve the configured models in parallel."
    $choice = [Windows.Forms.MessageBox]::Show($form,$message,'Chat serving mode','YesNoCancel','Question')
    if ($choice -eq 'Cancel') { return }
    $mode = if ($choice -eq 'Yes') { 'OnDemand' } else { 'Parallel' }
    Invoke-ModelBrowserAction 'SetServingMode' @{ ServingMode=$mode } 'Checking chat serving mode…'
})
$hubSearch.Add_Click({ Start-ModelSearch 1 })
$taskFilter.OnChange = { Start-ModelSearch 1 }
$sortFilter.OnChange = { Start-ModelSearch 1 }
$localCategory.OnChange = { Set-InstalledModelRows }
$hubQuery.Add_KeyDown({ param($sender,$eventData)
    if ($eventData.KeyCode -eq 'Enter') { $eventData.SuppressKeyPress=$true; Start-ModelSearch 1 }
})
$hubModelList.List.Add_SelectedIndexChanged({
    $modelCompactState.BrowseFiles = [bool]$hubModelList.List.SelectedItem
    Select-HubRepo
    Update-ModelLayout
    Set-ModelBrowserActions
})
$hubModelList.List.Add_MouseUp({ param($sender,$eventArgs)
    if ($eventArgs.Button -eq 'Left' -and $sender.SelectedItem -and !$modelCompactState.BrowseFiles -and
        $sender.IndexFromPoint($eventArgs.Location) -eq $sender.SelectedIndex) {
        $modelCompactState.BrowseFiles = $true
        Update-ModelLayout
        Set-ModelBrowserActions
    }
})
$hubModelList.List.Add_KeyDown({ param($sender,$eventArgs)
    if ($eventArgs.KeyCode -eq 'Enter' -and $sender.SelectedItem -and !$modelCompactState.BrowseFiles) {
        $modelCompactState.BrowseFiles = $true
        Update-ModelLayout
        [void]$hubFileList.List.Focus()
        Set-ModelBrowserActions
        $eventArgs.SuppressKeyPress = $true
    }
})
$hubFileList.List.Add_SelectedIndexChanged({
    $file = $hubFileList.List.SelectedItem
    if ($file) {
        $name = if ($file.file) { $file.file } else { $file.label }
        $size = if ($file.size) { Format-ModelSize $file.size } else { 'size unavailable' }
        $destination = $file.path
        $format = [IO.Path]::GetExtension([string]$file.file).TrimStart('.').ToUpperInvariant()
        $free = try { Format-ModelSize ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($destination)).AvailableFreeSpace) } catch { 'unknown' }
        $hubFileDetail.Text = "$name`r`n$format  ·  $size  ·  $free free"
        $hubFileDetail.AccessibleDescription = "$name. Full path: $destination. Install under $destination. Free disk space: $free. Format compatibility does not predict RAM or VRAM requirements."
        $toolTips.SetToolTip($hubFileDetail,$hubFileDetail.AccessibleDescription)
        Start-ModelCapacity $file
    } else { $hubFileDetail.Text = 'Select a file to see its full name, size, format, and install destination.'; $hubFileDetail.AccessibleDescription = $hubFileDetail.Text }
    Set-ModelBrowserActions
})
$hubCopyPath.Add_Click({
    $file = $hubFileList.List.SelectedItem
    if ($file -and $file.path) { Show-ModelFileDetails $file.file $file.path (Format-ModelSize $file.size) }
})
$hubInstall.Add_Click({ Start-ModelTransfer })
$modelRuntimeState=@{ Task=$null; Next=[DateTime]::MinValue; Running=''; ActivePath=''; NeedRestart=$false; RouterPaths=@(); QueryRouter=$false }
function Read-ModelRuntimeProfile([string]$Path) {
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        try { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch {}
    }
}
function Update-ModelRuntimeDisplay {
    $profile = Read-ModelRuntimeProfile $runtimeProfilePath
    $configured = [string]$profile.ModelName
    $running = [string]$modelRuntimeState.Running
    $modelRuntimeState.ActivePath = ''
    if ($running -and $running -eq $configured) { $modelRuntimeState.ActivePath = [string]$profile.Model }
    elseif ($running) {
        $previous = Read-ModelRuntimeProfile "$runtimeProfilePath.previous"
        if ($running -eq [string]$previous.ModelName) { $modelRuntimeState.ActivePath = [string]$previous.Model }
    }
    $runtimeModels = Read-ModelRuntimeProfile (Join-Path $stateRoot 'chat-servers.json')
    $modelRuntimeState.RouterPaths = @($runtimeModels.routerModels | ForEach-Object { $_.model.Path })
    $activePaths = @($modelRuntimeState.ActivePath)
    if ($runtimeModels.routerPort) {
        $activePaths = @($runtimeModels.routerModels | Where-Object { $_.model.Name -eq $running } | ForEach-Object { $_.model.Path })
        $modelRuntimeState.ActivePath = [string]($activePaths | Select-Object -First 1)
    } elseif ($running -and $runtimeModels.primary -eq $running) { $activePaths += @($runtimeModels.companionPaths) }
    foreach ($row in $modelBrowser.Installed) {
        $row.ActiveIndicator = [bool]($row.path -and $row.path -in $activePaths)
    }
    $localModelList.List.Invalidate()
    $wantedCompanions = @($profile.ConcurrentModels | ForEach-Object Name | Sort-Object) -join ','
    $liveCompanions = if (!$runtimeModels.routerPort -and $running -and $runtimeModels.primary -eq $running) {
        @($runtimeModels.companions | Sort-Object) -join ','
    } else { '' }
    $appliedPrimary = if ($runtimeModels.routerPort) { [string]$runtimeModels.primary } else { $running }
    $appliedCompanions = if ($runtimeModels.routerPort) { @($runtimeModels.companions | Sort-Object) -join ',' } else { $liveCompanions }
    $configuredSlots = @(@{Name=$configured; ParallelRequests=$profile.PrimaryRequests}) + @($profile.ConcurrentModels)
    $slotsChanged = $false
    foreach ($spec in $configuredSlots) {
        $applied = $runtimeModels.chatRoutes | Where-Object alias -eq $spec.Name | Select-Object -First 1
        if ([Math]::Max(1,[int]$spec.ParallelRequests) -ne [Math]::Max(1,[int]$applied.slots)) { $slotsChanged = $true }
    }
    $modelRuntimeState.NeedRestart = [bool]($configured -and ($appliedPrimary -ne $configured -or
        $wantedCompanions -ne $appliedCompanions -or $slotsChanged -or (Test-StationOnDemandMode $profile) -ne [bool]$runtimeModels.routerPort))
    $modelRestart.Enabled = $modelRuntimeState.NeedRestart -and !$script:pendingService -and !$script:toolRestartJob
    $modelLegend.Text = if (!$configured) { '○ No chat model configured' } elseif (!$running) { '○ No model responding' }
        elseif ($modelRuntimeState.NeedRestart) { "◌ $running running · Selection needs restart" } else { "● $running running" }
    $modelLegend.ForeColor = if ($modelRuntimeState.NeedRestart) { $theme.Alert } elseif ($running) { $theme.Online } else { $theme.Muted }
    $modelLegend.AccessibleDescription = if ($liveCompanions) { "Running models: $running, $liveCompanions." }
        elseif ($running) { "Running model: $running." } else { 'No running model could be verified.' }
    $toolTips.SetToolTip($modelLegend,$modelLegend.AccessibleDescription)
    Set-ModelBrowserActions
}
$modelRuntimeTimer=[Windows.Forms.Timer]::new()
$modelRuntimeTimer.Interval=600
$modelRuntimeTimer.Add_Tick({
    if (!$modelsTab.Visible -and !$modelRuntimeState.Task) { return }
    if ($modelRuntimeState.Task) {
        if (!$modelRuntimeState.Task.IsCompleted) { return }
        $modelRuntimeState.Running=''
        try {
            $response=$modelRuntimeState.Task.GetAwaiter().GetResult()
            try {
                if ($response.IsSuccessStatusCode) {
                    $loaded=$response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
                    if ($modelRuntimeState.QueryRouter) {
                        $resident = $loaded.data | Where-Object { $_.status.value -in @('loaded','sleeping') } | Select-Object -First 1
                        $modelRuntimeState.Running = [string]$resident.id
                    } elseif ($loaded.data.Count) { $modelRuntimeState.Running=[string]$loaded.data[0].id }
                }
            } finally { $response.Dispose() }
        } catch {}
        $modelRuntimeState.Task=$null
        $modelRuntimeState.Next=[DateTime]::UtcNow.AddSeconds(8)
        Update-ModelRuntimeDisplay
    } elseif ([DateTime]::UtcNow -gt $modelRuntimeState.Next) {
        $ports=Get-NativePortMap
        if ($ports -and $ports.Llama) {
            $port = if ($script:portPending.ContainsKey('Llama')) { $script:portPending.Llama } else { $ports.Llama }
            $runtime = Read-ModelRuntimeProfile (Join-Path $stateRoot 'chat-servers.json')
            $modelRuntimeState.QueryRouter = [bool]$runtime.routerPort
            if ($runtime.routerPort) {
                try {
                    $request = [Net.Http.HttpRequestMessage]::new('GET',[Uri]"http://127.0.0.1:$([int]$runtime.routerPort)/models")
                    $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',(Get-StationRouterCredential $InstallRoot))
                    $modelRuntimeState.Task = $healthClient.SendAsync($request)
                } catch { $modelRuntimeState.Next=[DateTime]::UtcNow.AddSeconds(8) }
            } else {
                $modelRuntimeState.Task = $healthClient.GetAsync([Uri]"http://127.0.0.1:$port/v1/models")
            }
        }
    }
})
$modelsTab.Add_VisibleChanged({ if ($modelsTab.Visible) { $modelRuntimeState.Next=[DateTime]::MinValue; $modelRuntimeTimer.Start() } })
$modelRestart.Add_Click({
    $selection=$toolInventoryCards | Where-Object { $_.Component.id -eq 'llama-cpp' } | Select-Object -First 1
    if ($selection) { try { Restart-SelectedTool $selection } catch { Show-Error $_.Exception.Message } }
})
Set-ModelBrowserActions
$form.Add_FormClosed({ $modelBrowserTimer.Dispose(); $modelRuntimeTimer.Dispose(); $modelStatus.Dispose(); $modelCompactTitleFont.Dispose() })
