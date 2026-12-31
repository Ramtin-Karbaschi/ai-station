<#
.SYNOPSIS
    Open the Windows-native AI Station setup wizard.
.DESCRIPTION
    Use -Console for a text-based installation preview and confirmation, or
    -PlanOnly to emit JSON without displaying a window or installing anything.
    Components replaces profile defaults. An empty array selects only core.
.EXAMPLE
    .\Install-AIStationNative.ps1 -Profile Custom -Components berd -PlanOnly
.EXAMPLE
    .\Install-AIStationNative.ps1 -Profile Daily -Console
#>
[CmdletBinding()]
param(
    [ValidateSet('Daily','Development','Custom')][string]$Profile = 'Daily',
    [AllowEmptyCollection()][string[]]$Components,
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [string]$DownloadDirectory,
    [switch]$PlanOnly,
    [switch]$Console
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'native/Plan.ps1')
. (Join-Path $PSScriptRoot 'native/Packages.ps1')

function Get-SizePreview($Plan) {
    $estimate = Get-AIStationSpaceEstimate @($Plan.Components | ForEach-Object id)
    "Estimated install space: $([math]::Ceiling($estimate.InstallBytes / 1MB)) MiB; download cache: $([math]::Ceiling($estimate.DownloadBytes / 1MB)) MiB"
}

function Get-SelectedPlan {
    param([string]$SelectedProfile, [string[]]$SelectedComponents, [bool]$Explicit)
    if ($Explicit) { Get-AIStationNativePlan -Profile $SelectedProfile -Components $SelectedComponents }
    else { Get-AIStationNativePlan -Profile $SelectedProfile }
}

if ($PlanOnly) {
    $plan = Get-SelectedPlan $Profile $Components ($PSBoundParameters.ContainsKey('Components'))
    $plan | ConvertTo-Json -Depth 12
    return
}

function Invoke-SelectedInstallation {
    param($Plan, [string]$Root)
    if ($Plan.Unavailable.Count) { throw 'The selection includes components pending Windows acceptance.' }
    if ([string]::IsNullOrWhiteSpace($Root) -or -not [IO.Path]::IsPathRooted($Root)) { throw 'Choose an absolute install folder.' }
    # Workflow choices are catalog selections, not separate downloadable
    # packages. Resolve them to their owning runtime and install each package
    # once; model weights remain an explicit operator provision step.
    $ids = @($Plan.Components | ForEach-Object {
        if ($_.PSObject.Properties.Name -contains 'installId') { $_.installId } else { $_.id }
    } | Select-Object -Unique)
    $arguments = @{ InstallRoot = [IO.Path]::GetFullPath($Root); Components = $ids }
    if (-not [string]::IsNullOrWhiteSpace($DownloadDirectory)) {
        $arguments.DownloadDirectory = [IO.Path]::GetFullPath($DownloadDirectory)
    }
    Install-AIStationNativePackages @arguments
}

if ($Console) {
    $plan = Get-SelectedPlan $Profile $Components ($PSBoundParameters.ContainsKey('Components'))
    $plan | ConvertTo-Json -Depth 12 | Write-Host
    Write-Host (Get-SizePreview $plan)
    Write-Host "Install folder: $InstallRoot"
    if ((Read-Host 'Install these components? [y/N]') -eq 'y') {
        Invoke-SelectedInstallation $plan $InstallRoot
    }
    return
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$form = New-Object System.Windows.Forms.Form
$form.Text = 'AI Station Setup'
$form.Size = New-Object System.Drawing.Size(740,650)
$form.StartPosition = 'CenterScreen'
$form.AutoScroll = $true
function Add-Control($Control, $X, $Y, $Width, $Height) {
    $Control.Location = New-Object System.Drawing.Point($X,$Y)
    $Control.Size = New-Object System.Drawing.Size($Width,$Height)
    $form.Controls.Add($Control)
}
$heading = New-Object System.Windows.Forms.Label
$heading.Text = 'Choose a profile and components'
Add-Control $heading 18 15 650 25
$profiles = @{}
$x = 18
foreach ($name in @('Daily','Development','Custom')) {
    $radio = New-Object System.Windows.Forms.RadioButton
    $radio.Text = $name
    Add-Control $radio $x 42 150 25
    $profiles[$name] = $radio
    $x += 155
}
$panel = New-Object System.Windows.Forms.Panel
$panel.AutoScroll = $true
$panel.BorderStyle = 'FixedSingle'
Add-Control $panel 18 78 685 390
$catalog = @(Get-AIStationNativeCatalog)
$boxes = @{}
$y = 8
foreach ($component in $catalog) {
    $box = New-Object System.Windows.Forms.CheckBox
    $box.Text = "$($component.name) - $($component.description)"
    if (-not $component.available) { $box.Text += ' (pending Windows acceptance)' }
    $box.Enabled = [bool]$component.available -and -not $component.required
    $box.Location = New-Object System.Drawing.Point(8,$y)
    $box.Size = New-Object System.Drawing.Size(640,38)
    $panel.Controls.Add($box)
    $boxes[$component.id] = $box
    $y += 40
}
$rootLabel = New-Object System.Windows.Forms.Label
$rootLabel.Text = 'Install folder'
Add-Control $rootLabel 18 480 120 23
$rootBox = New-Object System.Windows.Forms.TextBox
$rootBox.Text = $InstallRoot
Add-Control $rootBox 18 505 565 25
$browse = New-Object System.Windows.Forms.Button
$browse.Text = 'Browse'
Add-Control $browse 592 503 110 28
$browse.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.SelectedPath = $rootBox.Text
    if ($dialog.ShowDialog($form) -eq 'OK') { $rootBox.Text = $dialog.SelectedPath }
    $dialog.Dispose()
})
function Set-ProfileBoxes($Name) {
    $selection = Get-AIStationNativePlan -Profile $Name
    $ids = @($selection.Components | ForEach-Object { $_.id })
    foreach ($item in $catalog) { $boxes[$item.id].Checked = $ids -contains $item.id }
}
foreach ($name in @('Daily','Development','Custom')) {
    $profiles[$name].Add_CheckedChanged({
        if ($this.Checked) { Set-ProfileBoxes $this.Text }
    })
}
$profiles[$Profile].Checked = $true
if ($PSBoundParameters.ContainsKey('Components')) {
    $initial = Get-AIStationNativePlan -Profile $Profile -Components $Components
    $ids = @($initial.Components | ForEach-Object { $_.id })
    foreach ($item in $catalog) { $boxes[$item.id].Checked = $ids -contains $item.id }
}
$preview = New-Object System.Windows.Forms.Button
$preview.Text = 'Preview installation'
Add-Control $preview 490 550 212 34
$preview.Add_Click({
    try {
        $chosenProfile = @($profiles.Keys | Where-Object { $profiles[$_].Checked })[0]
        $chosen = @($catalog | Where-Object { $boxes[$_.id].Checked } | ForEach-Object { $_.id })
        $plan = Get-AIStationNativePlan -Profile $chosenProfile -Components $chosen
        if ($plan.Unavailable.Count) { throw 'The selection includes components pending Windows acceptance.' }
        if ([string]::IsNullOrWhiteSpace($rootBox.Text) -or -not [IO.Path]::IsPathRooted($rootBox.Text)) { throw 'Choose an absolute install folder.' }
        $ids = @($plan.Components | ForEach-Object { $_.id })
        $message = "Profile: $chosenProfile`nFolder: $($rootBox.Text)`nComponents: $($ids -join ', ')`n$(Get-SizePreview $plan)`n`nInstall these components?"
        if ([System.Windows.Forms.MessageBox]::Show($form,$message,'Installation preview','YesNo','Question') -ne 'Yes') { return }
        $form.Enabled = $false
        try {
            Invoke-SelectedInstallation $plan $rootBox.Text
        } finally { $form.Enabled = $true }
        [System.Windows.Forms.MessageBox]::Show($form,'Installation completed.','AI Station Setup') | Out-Null
        $form.Close()
    } catch {
        [System.Windows.Forms.MessageBox]::Show($form,$_.Exception.Message,'Installation failed') | Out-Null
    }
})
[void]$form.ShowDialog()
$form.Dispose()
