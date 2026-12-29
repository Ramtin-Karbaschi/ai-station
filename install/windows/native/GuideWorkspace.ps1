
# Native topic reader for the bundled workstation guide.
$guideLayout=New-PageLayout $guidesTab @(86,48,0)
Add-PageHeading $guideLayout 'Guides' 'Find a task, follow its steps, or copy an example command.'
$guideToolbar=[Windows.Forms.FlowLayoutPanel]::new()
$guideToolbar.Dock='Fill'; $guideToolbar.Margin=[Windows.Forms.Padding]::new(0); $guideToolbar.WrapContents=$false
$guideSearch=[Windows.Forms.TextBox]::new()
$guideSearch.AccessibleName='Search guide topics and content'
Set-FieldStyle $guideSearch
$guideSearchFrame=New-FieldFrame $guideSearch -Search
$guideSearchFrame.Size=[Drawing.Size]::new(236,34)
$guideSearchFrame.Margin=[Windows.Forms.Padding]::new(0,0,8,0)
$guideCue='Search topics or text…'
$guideSearch.Text=$guideCue; $guideSearch.ForeColor=$theme.Muted
$guideSearch.Add_Enter({ if ($guideSearch.Text -eq $guideCue) { $guideSearch.Clear(); $guideSearch.ForeColor=$theme.Ink } })
$guideSearch.Add_Leave({ if (!$guideSearch.Text) { $guideSearch.Text=$guideCue; $guideSearch.ForeColor=$theme.Muted } })
$guideTopicsButton=New-Button 'Topics  ▾' 95
$guideTopicsButton.AccessibleName='Choose a guide topic'
$guideTopicMenu=[AIStation.Visual.StationPopup]::new()
$guideTopicMenu.Renderer=[AIStation.Visual.StationMenuRenderer]::new()
$guideTopicMenu.Font=New-StationFont 11; $guideTopicMenu.ShowImageMargin=$false
$guideModels=New-Button 'Models' 85
$guidePorts=New-Button 'Ports' 75
$guideClear=New-Button 'Clear' 68
$guideClear.AccessibleName='Clear guide search'
foreach ($action in @($guideTopicsButton,$guideModels,$guidePorts,$guideClear)) {
    $action.Height=34; $action.Margin=[Windows.Forms.Padding]::new(0,0,8,0)
}
$guideToolbar.Controls.AddRange(@($guideTopicsButton,$guideSearchFrame,$guideModels,$guidePorts,$guideClear))
$guideLayout.Controls.Add($guideToolbar,0,1)

$guideBody=[Windows.Forms.TableLayoutPanel]::new()
$guideBody.Dock='Fill'; $guideBody.Margin=[Windows.Forms.Padding]::new(0); $guideBody.ColumnCount=2
[void]$guideBody.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',222))
[void]$guideBody.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
$guideLayout.Controls.Add($guideBody,0,2)
$guideNav=[Windows.Forms.Panel]::new()
$guideNav.Dock='Fill'; $guideNav.BackColor=$theme.Surface
$guideNav.Margin=[Windows.Forms.Padding]::new(0,0,14,0); $guideNav.Padding=[Windows.Forms.Padding]::new(10)
$guideToc=[AIStation.Visual.StationListBox]::new()
$guideToc.Dock='Fill'; $guideToc.BackColor=$theme.Surface; $guideToc.ForeColor=$theme.Ink
$guideToc.Font=New-StationFont 11; $guideToc.ItemHeight=38
$guideToc.DisplayMember='Title'; $guideToc.AccessibleName='Guide topics'
$guideNav.Controls.Add($guideToc)
$guideBody.Controls.Add($guideNav,0,0)

$guideContent=[Windows.Forms.Panel]::new()
$guideContent.Dock='Fill'; $guideContent.Margin=[Windows.Forms.Padding]::new(0)
$guideBody.Controls.Add($guideContent,1,0)
$guideSurface=[Windows.Forms.TableLayoutPanel]::new()
$guideSurface.BackColor=$theme.Surface; $guideSurface.Padding=[Windows.Forms.Padding]::new(20,16,12,10)
$guideSurface.ColumnCount=2; $guideSurface.RowCount=3
[void]$guideSurface.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$guideSurface.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',15))
[void]$guideSurface.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',44))
[void]$guideSurface.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
[void]$guideSurface.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',0))
$guideContent.Controls.Add($guideSurface)
$guideTitle=New-Label '' 17 -Heading
$guideTitle.Dock='Fill'; $guideTitle.AutoSize=$false; $guideTitle.AutoEllipsis=$true; $guideTitle.TextAlign='MiddleLeft'
$guideSurface.Controls.Add($guideTitle,0,0)
$guideArticle=[AIStation.Visual.StationGuideText]::new()
$guideArticle.Dock='Fill'; $guideArticle.Margin=[Windows.Forms.Padding]::new(3,5,10,4)
$guideArticle.ReadOnly=$true; $guideArticle.WordWrap=$true; $guideArticle.BorderStyle='None'; $guideArticle.DetectUrls=$false
$guideArticle.BackColor=$theme.Surface; $guideArticle.ForeColor=$theme.Ink; $guideArticle.Font=New-StationFont 11.5
$guideArticle.AccessibleName='Guide article'
$guideSurface.Controls.Add($guideArticle,0,1)
$guideScroll=[AIStation.Visual.StationScrollBar]::new()
$guideScroll.Dock='Fill'; $guideScroll.BackColor=$theme.Surface; $guideScroll.AccessibleName='Scroll guide article'; $guideScroll.SmallChange=3
$guideSurface.Controls.Add($guideScroll,1,1)
$guideCopyBar=[Windows.Forms.FlowLayoutPanel]::new()
$guideCopyBar.Dock='Fill'; $guideCopyBar.Margin=[Windows.Forms.Padding]::new(3,6,3,0)
$guideSurface.Controls.Add($guideCopyBar,0,2)
$guidePlainFont=$guideArticle.Font
$guideHeadingFont=New-StationFont 14 -Strong
$guideStrongFont=New-StationFont 11.5 -Strong
$guideCodeFont=[Drawing.Font]::new('Consolas',11,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel)
$guideState=@{ Updating=$false; Syncing=$false; Topic=$null; Links=[ordered]@{} }
$guideTopics = @(
    $path=Join-Path $InstallRoot 'docs/windows/WORKSTATION_GUIDES.md'
    $current=$null
    $fenced=$false
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        foreach ($line in [IO.File]::ReadAllLines($path,[Text.Encoding]::UTF8)) {
            if ($line -match '^\s*\x60{3}') { $fenced=!$fenced }
            if (!$fenced -and $line -match '^## +(.+)$') {
                if ($current) { $current }
                $title=$Matches[1]
                $current=[pscustomobject]@{ Title=$(switch ($title) { 'Choosing the local surfaces' { 'Local clients' } 'Optional workstation capabilities' { 'Optional tools' } default { $title } }); Lines=[Collections.Generic.List[string]]::new() }
            } elseif ($current) { $current.Lines.Add($line) }
        }
        if ($current) { $current }
    }
)

function Add-StationGuideText([string]$Text,$Font,$Color,[switch]$Code) {
    $guideArticle.Select($guideArticle.TextLength,0)
    $guideArticle.SelectionFont=$Font
    $guideArticle.SelectionColor=$Color
    $guideArticle.SelectionBackColor=if ($Code) { $theme.Background } else { $theme.Surface }
    $guideArticle.AppendText($Text)
}
function Add-StationGuideParagraph([string]$Text) {
    foreach ($part in [regex]::Split($Text,'(\[[^]]+\]\([^)]+\)|\x60[^\x60]+\x60|\*\*[^*]+\*\*)')) {
        if (!$part) { continue }
        if ($part -match '^\[([^]]+)\]\(([^)]+)\)$') {
            $title = $Matches[1]
            $link = $null
            if ([Uri]::TryCreate($Matches[2],[UriKind]::Absolute,[ref]$link) -and $link.Scheme -eq 'https' -and !$link.UserInfo) {
                $guideState.Links[$title] = $link.AbsoluteUri
                Add-StationGuideText $title $guideStrongFont $theme.AccentText
            } else { Add-StationGuideText $title $guideStrongFont $theme.Ink }
        } elseif ($part -match '^\x60.*\x60$') {
            Add-StationGuideText $part.Substring(1,$part.Length-2) $guideCodeFont $theme.AccentText -Code
        } elseif ($part.StartsWith('**') -and $part.EndsWith('**')) {
            Add-StationGuideText $part.Substring(2,$part.Length-4) $guideStrongFont $theme.Ink
        } else { Add-StationGuideText $part $guidePlainFont $theme.Ink }
    }
    Add-StationGuideText ([Environment]::NewLine + [Environment]::NewLine) $guidePlainFont $theme.Ink
}
function Update-StationGuideScroll {
    $guideState.Syncing=$true
    try {
        $guideScroll.Maximum=[Math]::Max(0,$guideArticle.DisplayLineCount-1)
        $guideScroll.LargeChange=[Math]::Max(1,[int][Math]::Floor($guideArticle.Height/[double]$guidePlainFont.Height))
        $guideScroll.Value=$guideArticle.VisibleLine
        $guideScroll.Enabled=$guideScroll.Limit -gt 0
    } finally { $guideState.Syncing=$false }
}
function Show-StationGuideTopic($Topic) {
    if ($guideState.Topic -eq $Topic -and $Topic) { return }
    $guideState.Topic=$Topic
    $guideArticle.Clear()
    $guideState.Links.Clear()
    foreach ($old in @($guideCopyBar.Controls)) { $old.Dispose() }
    if (!$Topic) {
        $guideTitle.Text=if ($guideTopics.Count) { 'No matching topics' } else { 'Guides unavailable' }
        Add-StationGuideParagraph $(if ($guideTopics.Count) { 'Try a tool name, service, or short phrase. Clear the search to browse every topic.' } else { 'The bundled guide could not be found.' })
        $guideSurface.RowStyles[2].Height=0
        Update-StationGuideScroll
        return
    }
    $guideTitle.Text=$Topic.Title
    if ($Topic.Title -eq 'Core path' -and $portEndpointLabels.Api.AccessibleDescription) {
        Add-StationGuideParagraph ('Current LiteLLM address: `' + $portEndpointLabels.Api.AccessibleDescription + '`. To change it, open Ports.')
    }
    $paragraph=[Collections.Generic.List[string]]::new()
    $lines=[Collections.Generic.List[string]]::new()
    $inside=$false
    $codeIndent=0
    $blocks=0
    foreach ($line in (@($Topic.Lines.ToArray())+'')) {
        if ($line -match '^(\s*)\x60{3}') {
            if (!$inside) { $codeIndent = $Matches[1].Length }
            if ($paragraph.Count) { Add-StationGuideParagraph ($paragraph -join ' '); $paragraph.Clear() }
            if ($inside) {
                $code=$lines -join [Environment]::NewLine
                Add-StationGuideText ($code + [Environment]::NewLine) $guideCodeFont $theme.AccentText -Code
                Add-StationGuideText ([Environment]::NewLine) $guidePlainFont $theme.Ink
                $blocks++
                $copy=New-Button $(if ($blocks -eq 1) {'Copy command'} else {"Copy command $blocks"}) 116
                $copy.Height=28; $copy.Tag=$code; $copy.AccessibleName="Copy command block $blocks"
                $copy.Add_Click({ param($sender,$eventArgs)
                    try { [Windows.Forms.Clipboard]::SetText([string]$sender.Tag); Set-StationFeedback 'Guide command copied.' -Source 'Guides' }
                    catch { Show-Error 'The clipboard is unavailable.' }
                })
                $guideCopyBar.Controls.Add($copy)
                $lines.Clear()
            }
            $inside=!$inside
        } elseif ($inside) {
            $indent = [Math]::Min($codeIndent,($line.Length - $line.TrimStart().Length))
            $lines.Add($line.Substring($indent))
        }
        elseif ($line -match '^### +(.+)$') {
            if ($paragraph.Count) { Add-StationGuideParagraph ($paragraph -join ' '); $paragraph.Clear() }
            Add-StationGuideText ($Matches[1] + [Environment]::NewLine + [Environment]::NewLine) $guideHeadingFont $theme.AccentText
        } elseif ($line -match '^[-*] +(.+)$') {
            if ($paragraph.Count) { Add-StationGuideParagraph ($paragraph -join ' '); $paragraph.Clear() }
            $paragraph.Add('•  ' + $Matches[1])
        } elseif ($line -match '^\d+\. +') {
            if ($paragraph.Count) { Add-StationGuideParagraph ($paragraph -join ' '); $paragraph.Clear() }
            $paragraph.Add($line)
        } elseif (!$line.Trim()) {
            if ($paragraph.Count) { Add-StationGuideParagraph ($paragraph -join ' '); $paragraph.Clear() }
        } else { $paragraph.Add($line.Trim()) }
    }
    foreach ($link in $guideState.Links.GetEnumerator()) {
        $open = New-Button ([string]$link.Key + ' ↗') 216
        $open.Height = 28
        $open.Tag = $link.Value
        $open.AccessibleDescription = 'Opens HTTPS documentation in your default browser.'
        $toolTips.SetToolTip($open,$link.Value)
        $open.Add_Click({ param($sender,$eventArgs)
            try { Start-Process -FilePath ([string]$sender.Tag) }
            catch { Show-Error 'The documentation link could not be opened.' }
        })
        $guideCopyBar.Controls.Add($open)
    }
    Update-StationGuideActions
    $guideArticle.Select(0,0); $guideArticle.ScrollToCaret()
    Update-StationGuideScroll
}
function Update-StationGuideActions {
    $width = [Math]::Max(1,($guideSurface.ClientSize.Width - $guideSurface.Padding.Horizontal - 21))
    $rows = 0
    $used = 0
    foreach ($action in $guideCopyBar.Controls) {
        $itemWidth = $action.Width + $action.Margin.Horizontal
        if (!$rows -or ($used -and ($used + $itemWidth) -gt $width)) { $rows++; $used = 0 }
        $used += $itemWidth
    }
    $guideSurface.RowStyles[2].Height = if ($rows) { 8 + ($rows * 34) } else { 0 }
}
function Update-StationGuideTopics {
    $query=$guideSearch.Text.Trim()
    if ($query -eq $guideCue) { $query='' }
    $guideState.Updating=$true
    $previous=$guideState.Topic
    try {
        $guideToc.Items.Clear()
        foreach ($topic in $guideTopics) {
            if (!$query -or ("$($topic.Title) $($topic.Lines -join ' ')").IndexOf($query,[StringComparison]::OrdinalIgnoreCase) -ge 0) { [void]$guideToc.Items.Add($topic) }
        }
        if ($guideToc.Items.Count) {
            $index=if ($previous) { [Math]::Max(0,$guideToc.Items.IndexOf($previous)) } else { 0 }
            $guideToc.SelectedIndex=$index
        }
    } finally { $guideState.Updating=$false }
    Show-StationGuideTopic $guideToc.SelectedItem
}
$guideToc.Add_SelectedIndexChanged({ if (!$guideState.Updating) { Show-StationGuideTopic $guideToc.SelectedItem } })
$guideSearch.Add_TextChanged({ Update-StationGuideTopics })
$guideClear.Add_Click({ $guideSearch.Clear(); $guideSearch.Focus() })
$guideScroll.Add_ValueChanged({ if (!$guideState.Syncing) { $guideArticle.ShowLine($guideScroll.Value) } })
$guideArticle.Add_Resize({ Update-StationGuideScroll })
$guideArticle.Add_VScroll({ Update-StationGuideScroll })
$guideArticle.Add_MouseWheel({ param($sender,$e)
    if ($e -is [Windows.Forms.HandledMouseEventArgs]) { $e.Handled=$true }
    $guideScroll.Value -= [Math]::Sign($e.Delta) * 3
})
$guideModels.Add_Click({ Show-WorkspaceView $views[1] })
$guidePorts.Add_Click({ Show-WorkspaceView $views[2] })
$guideTopicsButton.Add_Click({
    if ($guideTopicMenu.Visible) { $guideTopicMenu.ToggleFor($guideTopicsButton); return }
    foreach ($item in @($guideTopicMenu.Items)) { $item.Dispose() }
    foreach ($topic in $guideToc.Items) {
        $item=$guideTopicMenu.Items.Add($topic.Title)
        $item.Tag=$topic; $item.ForeColor=$theme.Ink
        $item.Add_Click({ param($sender,$e) $guideToc.SelectedItem=$sender.Tag })
    }
    if (!$guideTopicMenu.Items.Count) { $item=$guideTopicMenu.Items.Add('No matching topics'); $item.Enabled=$false }
    $guideTopicMenu.ToggleFor($guideTopicsButton)
})
function Resize-StationGuideArticle {
    $width = [Math]::Min(838,$guideContent.ClientSize.Width)
    $left = if ($guideContent.ClientSize.Width -lt 700) { 0 } else { [int][Math]::Floor(($guideContent.ClientSize.Width-$width)/2) }
    $guideSurface.SetBounds($left,0,$width,$guideContent.ClientSize.Height)
    Update-StationGuideActions
}
$guideContent.Add_SizeChanged({ Resize-StationGuideArticle })
function Resize-StationGuideLayout {
    $parts=$guideLayout.ClientSize.Width - $guideLayout.Padding.Horizontal
    $compact=$parts -lt 700
    $guideBody.ColumnStyles[0].Width=if ($compact) { 0 } else { 222 }
    $guideNav.Visible=!$compact
    $guideTopicsButton.Visible=$compact
    $guideSearchFrame.Width=if ($compact) { [Math]::Min(236,[Math]::Max(170,($parts - 331))) } else { 236 }
    $guideClear.Visible = $compact
}
$guideLayout.Add_SizeChanged({ Resize-StationGuideLayout })
$guidesTab.Add_VisibleChanged({ if ($guidesTab.Visible) {
    Resize-StationGuideLayout
    Resize-StationGuideArticle
    Update-StationGuideScroll
} })
$form.Add_FormClosed({ $guideTopicMenu.Dispose(); $guideCodeFont.Dispose(); $guideHeadingFont.Dispose(); $guideStrongFont.Dispose() })
Resize-StationGuideLayout
Update-StationGuideTopics
