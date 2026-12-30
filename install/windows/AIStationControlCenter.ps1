#Requires -Version 5.1
<##
.SYNOPSIS
    Local Windows control center for an AI Station installation.
.DESCRIPTION
    This is a small, dependency-free WinForms operator console. It reads the
    installed component manifest under the selected install root and only
    offers launch actions for components marked installed in that manifest.
    Profile edits are saved atomically to state/windows/control-center-profiles.json.
    They do not change a running service until the operator explicitly applies
    the selected profile to state/windows/profile.json and restarts the service.
    No WSL, Docker, network service, or model bytes are required by this UI.
.PARAMETER Preview
    Emit a non-interactive JSON fixture preview. Useful for parser and CI checks.
#>
[CmdletBinding()]
param(
    [string]$InstallRoot,
    [ValidateSet('open-webui')][string]$OpenComponent,
    [ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$AppVersion,
    [switch]$Preview,
    [switch]$StartupCheck
)

$ErrorActionPreference = 'Stop'
if (!$InstallRoot) { $InstallRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$InstallRoot = [IO.Path]::GetFullPath($InstallRoot)
if ($InstallRoot -match '^(?i)\\\\wsl(?:\.localhost|\$)\\') { throw 'Choose a Windows install root; WSL paths are not supported by the native control center.' }
# Installed assets and the startup receipt share the version written by Setup.
$versionPath = Join-Path $InstallRoot 'VERSION'
if (Test-Path -LiteralPath $versionPath -PathType Leaf) {
    $installedVersion = (Get-Content -LiteralPath $versionPath -Raw -Encoding UTF8).Trim()
    if ($installedVersion -notmatch '^\d+\.\d+\.\d+(\.\d+)?$') { throw 'VERSION must contain a numeric product version.' }
    if ($StartupCheck -and $AppVersion -and [version]$AppVersion -ne [version]$installedVersion) {
        throw "Expected AI Station $AppVersion but Setup wrote VERSION $installedVersion."
    }
    $AppVersion = $installedVersion
} elseif ($StartupCheck -or !$AppVersion) {
    throw 'The AI Station VERSION file is missing. Run Windows Setup to repair the installation.'
}
$stateRoot = Join-Path $InstallRoot 'state/windows'
$manifestPath = Join-Path $stateRoot 'installed-components.json'
$profileStorePath = Join-Path $stateRoot 'control-center-profiles.json'
$runtimeProfilePath = Join-Path $stateRoot 'profile.json'
$helperPath = Join-Path $PSScriptRoot 'Manage-AIStationModels.ps1'
$portsHelperPath = Join-Path $PSScriptRoot 'native/Ports.ps1'
if (Test-Path -LiteralPath $portsHelperPath -PathType Leaf) { . $portsHelperPath }
. (Join-Path $PSScriptRoot 'native/SpeechPackages.ps1')

function Get-PropertyValue {
    param($Object, [string]$Name, $Default = $null)
    if ($Object -is [System.Collections.IDictionary] -and $Object.Contains($Name)) {
        $value = $Object[$Name]
        if ($null -ne $value) { return $value }
    }
    if ($null -ne $Object -and $Object.PSObject.Properties.Name -contains $Name) {
        $value = $Object.$Name
        if ($null -ne $value) { return $value }
    }
    return $Default
}

function Get-InstalledManifest {
    if (!(Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        return [pscustomobject]@{ Present = $false; Valid = $true; Components = @(); Message = 'No installed-components.json was found. Run the Windows installer first.' }
    }
    try {
        $document = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -eq $document -or $document.PSObject.Properties.Name -notcontains 'components') {
            throw 'The manifest must contain a components array.'
        }
        $items = @($document.components)
        foreach ($item in $items) {
            if ([string]::IsNullOrWhiteSpace([string](Get-PropertyValue $item 'id')) -or
                [string]::IsNullOrWhiteSpace([string](Get-PropertyValue $item 'name')) -or
                [string]::IsNullOrWhiteSpace([string](Get-PropertyValue $item 'status'))) {
                throw 'Every manifest component needs id, name, and status.'
            }
        }
        return [pscustomobject]@{ Present = $true; Valid = $true; Components = $items; Message = 'Manifest loaded.' }
    } catch {
        return [pscustomobject]@{ Present = $true; Valid = $false; Components = @(); Message = "Cannot read installed-components.json: $($_.Exception.Message)" }
    }
}

if ($StartupCheck) {
    $required = @(
        'install/windows/native/StationAbout.ps1',
        'install/windows/native/StationControls.cs',
        'install/windows/native/ToolsWorkspace.ps1',
        'install/windows/native/GuideWorkspace.ps1'
    )
    $missing = @($required | Where-Object { !(Test-Path -LiteralPath (Join-Path $InstallRoot $_) -PathType Leaf) })
    if ($missing.Count) { throw "Control-center startup check is missing: $($missing -join ', ')" }
    $manifest = Get-InstalledManifest
    if (!$manifest.Valid) { throw $manifest.Message }
}

function Test-InstalledStatus($Component) {
    $status = ([string](Get-PropertyValue $Component 'status')).Trim().ToLowerInvariant()
    return $status -in @('installed','ready','configured','active','running')
}

function Join-WindowsArguments([string[]]$Arguments) {
    ($Arguments | ForEach-Object {
        '"' + ($_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
    }) -join ' '
}

function Find-Executable([string[]]$Names) {
    foreach ($name in $Names) {
        $command = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { return $command.Source }
    }
    return $null
}

function Find-VSCode {
    $found = Find-Executable @('code.exe','code.cmd')
    if ($found -and [IO.Path]::GetExtension($found) -ieq '.exe') { return $found }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs/Microsoft VS Code/Code.exe'),
        (Join-Path ${env:ProgramFiles} 'Microsoft VS Code/Code.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft VS Code/Code.exe')
    )
    return @($candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1)[0]
}

function ConvertTo-LoopbackUrl([string]$Url) {
    if ([string]::IsNullOrWhiteSpace($Url)) { return $null }
    try {
        $uri = [Uri]$Url
        if ($uri.Scheme -notin @('http','https') -or $uri.IsAbsoluteUri -eq $false) { return $null }
        if ($uri.Host -notin @('127.0.0.1','localhost','::1','[::1]')) { return $null }
        return $uri.AbsoluteUri
    } catch { return $null }
}

function Get-ValidatedServiceTaskName($Launch, $Component) {
    $taskName = [string](Get-PropertyValue $Launch 'taskName' (Get-PropertyValue $Component 'taskName'))
    $id = [string](Get-PropertyValue $Component 'id')
    $allowed = @{
        'llama-cpp' = 'AI Station Native Core'
        'litellm' = 'AI Station Native Core'
        'asr' = 'AI Station Native Core'
        'comfyui' = 'AI Station Native Media'
        'n8n' = 'AI Station Native Workflows'
        'open-webui' = 'AI Station Native Desktop Pilot'
        'voice' = 'AI Station Native Voice'
        'embedding' = 'AI Station Native Retrieval'
        'reranker' = 'AI Station Native Retrieval'
    }
    if ($allowed[$id] -and $taskName -ceq $allowed[$id]) { return $taskName }
    return $null
}

function Get-AppliedServiceUrl([string]$Url, [string]$PortKey) {
    $safeUrl = ConvertTo-LoopbackUrl $Url
    if (!$safeUrl -or !$PortKey) { return $safeUrl }
    $ports = Get-NativePortMap
    if (!$ports -or !$ports.Contains($PortKey)) { return $safeUrl }
    $builder = [UriBuilder]::new($safeUrl)
    $builder.Port = [int]$ports[$PortKey]
    return $builder.Uri.AbsoluteUri
}

function Get-LaunchTarget($Component, $Profile) {
    $id = ([string](Get-PropertyValue $Component 'id')).ToLowerInvariant()
    if ($id -in @('comfyui-web','comfyui-desktop')) {
        $web = Get-AppliedServiceUrl 'http://127.0.0.1:8188/' 'comfyui'
        $health = Get-AppliedServiceUrl 'http://127.0.0.1:8188/system_stats' 'comfyui'
        return [pscustomobject]@{
            Kind='ServiceUrl'; FilePath=$web; WebUrl=$web; HealthUrl=$health
            ServiceTaskName=(Get-AIStationSpeechTaskName $InstallRoot 'Media')
            DesktopPath=if ($id -eq 'comfyui-desktop') { Join-Path $PSScriptRoot 'AIStationComfyHost.exe' } else { $null }
        }
    }
    if ($id -eq 'asr' -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'native/StationTranscription.ps1') -PathType Leaf)) {
        $health = Get-AppliedServiceUrl 'http://127.0.0.1:18092/health' 'asr'
        return [pscustomobject]@{ Kind='Transcription'; HealthUrl=$health; WebUrl=$health; ServiceTaskName=(Get-AIStationSpeechTaskName $InstallRoot 'Core') }
    }
    $explicitPath = $null
    if ($id -in @('tether','berd','vscode-continue','continue')) {
        $explicitPath = Get-PropertyValue $Component 'path' (Get-PropertyValue $Component 'executable' (Get-PropertyValue $Component 'launchPath'))
    }
    $explicitLaunch = Get-PropertyValue $Component 'launch'
    if ($explicitLaunch) {
        $explicitPath = Get-PropertyValue $explicitLaunch 'path' (Get-PropertyValue $explicitLaunch 'executable' $explicitPath)
        $explicitArguments = @(Get-PropertyValue $explicitLaunch 'arguments' @())
    } else { $explicitArguments = @() }
    if ($explicitPath -and -not [IO.Path]::IsPathRooted([string]$explicitPath)) { $explicitPath = Join-Path $InstallRoot $explicitPath }
    if ($explicitPath -and $explicitPath -notmatch '^(?i)\\\\wsl(?:\.localhost|\$)\\' -and (Test-Path -LiteralPath $explicitPath -PathType Leaf)) {
        return [pscustomobject]@{ Kind = 'Process'; FilePath = (Resolve-Path -LiteralPath $explicitPath).ProviderPath; Arguments = $explicitArguments }
    }
    $portKey = [string](Get-PropertyValue $explicitLaunch 'portKey')
    $receiptUrl = Get-AppliedServiceUrl ([string](Get-PropertyValue $explicitLaunch 'url' (Get-PropertyValue $Component 'url'))) $portKey
    $receiptHealth = Get-AppliedServiceUrl ([string](Get-PropertyValue $explicitLaunch 'healthUrl' (Get-PropertyValue $Component 'healthUrl'))) $portKey
    $receiptTask = Get-ValidatedServiceTaskName $explicitLaunch $Component
    if ($receiptUrl -or $receiptHealth -or $receiptTask) {
        if (!$receiptUrl) { $receiptUrl = $receiptHealth }
        if ($receiptUrl -and (!$receiptHealth)) { $receiptHealth = $receiptUrl }
        if ($receiptUrl -and ($receiptTask -or $receiptHealth)) {
            $kind = if ($id -in @('llama-cpp','voice','embedding','reranker','litellm','comfyui')) { 'ServiceStatus' } else { 'ServiceUrl' }
            return [pscustomobject]@{ Kind = $kind; FilePath = $receiptUrl; Arguments = $explicitArguments; WebUrl = $receiptUrl; HealthUrl = $receiptHealth; ServiceTaskName = $receiptTask }
        }
    }
    switch -Regex ($id) {
        '^tether$' {
            $path = @(
                (Join-Path $env:LOCALAPPDATA 'Programs/tether/tether.exe'),
                (Join-Path ${env:ProgramFiles} 'tether/tether.exe'),
                (Join-Path ${env:ProgramFiles(x86)} 'tether/tether.exe')
            ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
            if ($path) { return [pscustomobject]@{ Kind = 'Process'; FilePath = $path; Arguments = @() } }
        }
        '^berd$' {
            $path = Join-Path $env:LOCALAPPDATA 'Berd/Berd.exe'
            if (Test-Path -LiteralPath $path -PathType Leaf) { return [pscustomobject]@{ Kind = 'Process'; FilePath = $path; Arguments = @() } }
        }
        '^(vscode|vscode-continue|continue)$' {
            $path = Find-VSCode
            if ($path) { return [pscustomobject]@{ Kind = 'Process'; FilePath = $path; Arguments = @() } }
        }
        '^n8n$' {
            $script = Join-Path $PSScriptRoot 'Start-AIStationNativeN8n.ps1'
            $port = [int](Get-PropertyValue (Get-PropertyValue $Profile 'ports') 'N8n' 5678)
            $package = Join-Path $InstallRoot 'n8n/package/node_modules/n8n/bin/n8n'
            if ((Test-Path -LiteralPath $script -PathType Leaf) -and (Test-Path -LiteralPath $package -PathType Leaf)) {
                return [pscustomobject]@{ Kind = 'PowerShell'; FilePath = (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'); Arguments = @('-NoProfile','-ExecutionPolicy','RemoteSigned','-File',$script,'-Action','Start','-InstallRoot',$InstallRoot,'-Port',[string]$port); WebUrl="http://127.0.0.1:$port/"; HealthUrl="http://127.0.0.1:$port/healthz" }
            }
        }
        '^comfyui$' {
            $health = Get-AppliedServiceUrl 'http://127.0.0.1:8188/system_stats' 'comfyui'
            return [pscustomobject]@{ Kind='ServiceStatus'; WebUrl=$health; HealthUrl=$health; ServiceTaskName=(Get-AIStationSpeechTaskName $InstallRoot 'Media') }
        }
        '^(open-webui|openwebui)$' {
            $script = Join-Path $PSScriptRoot 'Start-AIStationNativeOpenWebUI.ps1'
            $port = [int](Get-PropertyValue (Get-PropertyValue $Profile 'ports') 'Pilot' 23002)
            if (Test-Path -LiteralPath $script -PathType Leaf) {
                return [pscustomobject]@{ Kind = 'PowerShell'; FilePath = (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'); Arguments = @('-NoProfile','-ExecutionPolicy','RemoteSigned','-File',$script,'-InstallRoot',$InstallRoot,'-Port',[string]$port); WebUrl="http://127.0.0.1:$port/"; HealthUrl="http://127.0.0.1:$port/health"; ManagedOpenWebUI=$true }
            }
        }
        '^voice$' {
            $health = Get-AppliedServiceUrl 'http://127.0.0.1:18095/health' 'voice'
            return [pscustomobject]@{ Kind='ServiceStatus'; WebUrl=$health; HealthUrl=$health; ServiceTaskName=(Get-AIStationSpeechTaskName $InstallRoot 'Voice') }
        }
        '^training$' {
            $python = Join-Path $InstallRoot 'runtime/training/Scripts/python.exe'
            if (Test-Path -LiteralPath $python -PathType Leaf) {
                return [pscustomobject]@{Kind='Process';FilePath=$python;Arguments=@('-i')}
            }
        }
        '^ffmpeg$' {
            $directory = Join-Path $InstallRoot 'runtime/ffmpeg/bin'
            if (Test-Path -LiteralPath (Join-Path $directory 'ffmpeg.exe') -PathType Leaf) {
                return [pscustomobject]@{Kind='Folder';FilePath=$directory;Arguments=@()}
            }
        }
        default {
            $url = ConvertTo-LoopbackUrl ([string](Get-PropertyValue $explicitLaunch 'url' (Get-PropertyValue $Component 'url')))
            if ($url) { return [pscustomobject]@{ Kind = 'Url'; FilePath = $url; Arguments = @() } }
        }
    }
    return $null
}

function Get-DefaultProfile {
    return [ordered]@{
        name = 'Default'
        modelName = 'local-model'
        modelRoot = (Join-Path $InstallRoot 'models/comfyui')
        ports = [ordered]@{ Api = 4000; Llama = 18083; Asr = 18092; ComfyUI = 8188; N8n = 5678; Voice = 18095; Embedding = 28990; Reranker = 28991; Pilot = 23002 }
    }
}

function Get-ProfileStore {
    if (!(Test-Path -LiteralPath $profileStorePath -PathType Leaf)) {
        return [pscustomobject]@{ schemaVersion = 1; activeProfile = ''; profiles = @() }
    }
    try {
        $store = Get-Content -LiteralPath $profileStorePath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($store.PSObject.Properties.Name -notcontains 'profiles') { throw 'The profile store needs a profiles array.' }
        return $store
    } catch {
        throw "Cannot read control-center-profiles.json: $($_.Exception.Message)"
    }
}

function Get-NativePortMap {
    try {
        $raw = $null
        if (Get-Command Get-AIStationNativePorts -ErrorAction SilentlyContinue) {
            $raw = Get-AIStationNativePorts -InstallRoot $InstallRoot
        } else {
            $path = Join-Path $stateRoot 'ports.json'
            if (Test-Path -LiteralPath $path -PathType Leaf) { $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json }
        }
        if (!$raw) { return $null }
        return [ordered]@{
            Api = [int](Get-PropertyValue $raw 'api' 4000); Llama = [int](Get-PropertyValue $raw 'llama' 18083); Asr = [int](Get-PropertyValue $raw 'asr' 18092)
            ComfyUI = [int](Get-PropertyValue $raw 'comfyui' 8188); N8n = [int](Get-PropertyValue $raw 'n8n' 5678); Voice = [int](Get-PropertyValue $raw 'voice' 18095)
            Embedding = [int](Get-PropertyValue $raw 'embedding' 28990); Reranker = [int](Get-PropertyValue $raw 'reranker' 28991); Pilot = [int](Get-PropertyValue $raw 'pilot' 23002)
        }
    } catch { return $null }
}

function Merge-NativePortsIntoProfile($Profile) {
    $live = Get-NativePortMap
    if ($live) { $Profile | Add-Member -NotePropertyName ports -NotePropertyValue ([pscustomobject]$live) -Force }
    return $Profile
}

function Write-JsonAtomic {
    param([string]$Path, $Value)
    $parent = Split-Path -Parent $Path
    [void][IO.Directory]::CreateDirectory($parent)
    $temp = Join-Path $parent ('.' + [IO.Path]::GetFileName($Path) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temp, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
        if (Test-Path -LiteralPath $Path -PathType Leaf) { [IO.File]::Replace($temp,$Path,[NullString]::Value,$true) } else { [IO.File]::Move($temp,$Path) }
    } finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue } }
}

function Get-ActiveProfile($Store) {
    $name = [string](Get-PropertyValue $Store 'activeProfile' '')
    $profile = $Store.profiles | Where-Object { [string]$_.name -eq $name } | Select-Object -First 1
    if (!$profile -and $Store.profiles) { $profile = @($Store.profiles)[0] }
    if (!$profile) { return (Merge-NativePortsIntoProfile ([pscustomobject](Get-DefaultProfile))) }
    return $profile
}

function Get-PreviewObject {
    $manifest = Get-InstalledManifest
    $store = Get-ProfileStore
    $components = @($manifest.Components | ForEach-Object {
        $target = if (Test-InstalledStatus $_) { Get-LaunchTarget $_ (Get-ActiveProfile $store) } else { $null }
        [pscustomobject]@{ id = [string]$_.id; name = [string]$_.name; status = [string]$_.status; launchable = [bool]$target }
    })
    [pscustomobject]@{ installRoot = $InstallRoot; manifestPath = $manifestPath; manifestPresent = $manifest.Present; manifestValid = $manifest.Valid; message = $manifest.Message; components = $components; profiles = @($store.profiles) }
}

if ($Preview) {
    Get-PreviewObject | ConvertTo-Json -Depth 12
    return
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
Add-Type -Path (Join-Path $PSScriptRoot 'native/StationControls.cs') -ReferencedAssemblies 'System.dll','System.Drawing.dll','System.Windows.Forms.dll','Accessibility.dll'
. (Join-Path $PSScriptRoot 'native/ToolIcons.ps1')
# Give the window its own Windows taskbar identity.
Add-Type -Namespace AIStation -Name WindowsTaskbar -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);
[System.Runtime.InteropServices.DllImport("dwmapi.dll")]
public static extern int DwmSetWindowAttribute(System.IntPtr window, int attribute, ref int value, int size);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern System.IntPtr SetThreadDpiAwarenessContext(System.IntPtr context);
[System.Runtime.InteropServices.DllImport("gdi32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern int AddFontResourceEx(string filename, uint flags, System.IntPtr reserved);
[System.Runtime.InteropServices.DllImport("gdi32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
[return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
public static extern bool RemoveFontResourceEx(string filename, uint flags, System.IntPtr reserved);
"@
$null = [AIStation.WindowsTaskbar]::SetCurrentProcessExplicitAppUserModelID('AIStation.ControlCenter')
$null = [AIStation.WindowsTaskbar]::SetThreadDpiAwarenessContext([IntPtr]::new(-4))

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)
$fontDirectory = Join-Path $PSScriptRoot 'native/fonts'
$privateFonts = [Drawing.Text.PrivateFontCollection]::new()
$stationFonts = @(
    foreach ($name in @('JosefinSans-Regular.ttf','JosefinSans-SemiBold.ttf','JosefinSans.ttf')) {
        $path = Join-Path $fontDirectory $name
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $privateFonts.AddFontFile($path)
            $null = [AIStation.WindowsTaskbar]::AddFontResourceEx($path,0x10,[IntPtr]::Zero)
            $path
        }
    }
)
$fontFamilies = @{}
foreach ($family in $privateFonts.Families) { $fontFamilies[$family.Name] = $family }
function New-StationFont([single]$Size,[switch]$Strong,[switch]$Brand) {
    # Layout dimensions use device pixels. Use the same unit for glyphs when
    # Windows reports a per-monitor DPI different from the design reference.
    $pixels = [single]($Size * 96 / 72)
    $uiFamily = if ($Strong) { 'Segoe UI Semibold' } else { 'Segoe UI' }
    if (!$Brand) { return [Drawing.Font]::new($uiFamily,$pixels,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel) }
    $name = if ($Strong) { 'Josefin Sans SemiBold' } else { 'Josefin Sans' }
    if ($fontFamilies[$name]) { return [Drawing.Font]::new($fontFamilies[$name],$pixels,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel) }
    if ($fontFamilies['Josefin Sans']) {
        $style = if ($Strong) { [Drawing.FontStyle]::Bold } else { [Drawing.FontStyle]::Regular }
        return [Drawing.Font]::new($fontFamilies['Josefin Sans'],$pixels,$style,[Drawing.GraphicsUnit]::Pixel)
    }
    return [Drawing.Font]::new($uiFamily,$pixels,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel)
}

$manifest = Get-InstalledManifest
$store = Get-ProfileStore
$activeProfile = Get-ActiveProfile $store
$script:manifest = $manifest
$script:store = $store
$script:activeProfile = $activeProfile

$theme = @{
    Background = [AIStation.Visual.StationPalette]::Background
    Sidebar = [AIStation.Visual.StationPalette]::Sidebar
    Surface = [AIStation.Visual.StationPalette]::Surface
    Selected = [AIStation.Visual.StationPalette]::Selected
    Border = [AIStation.Visual.StationPalette]::Border
    PanelBorder = [AIStation.Visual.StationPalette]::PanelBorder
    InputBorder = [AIStation.Visual.StationPalette]::InputBorder
    Ink = [AIStation.Visual.StationPalette]::Ink
    Secondary = [AIStation.Visual.StationPalette]::Secondary
    Muted = [AIStation.Visual.StationPalette]::Muted
    Accent = [AIStation.Visual.StationPalette]::Accent
    AccentInk = [AIStation.Visual.StationPalette]::AccentInk
    AccentText = [AIStation.Visual.StationPalette]::AccentText
    Focus = [AIStation.Visual.StationPalette]::Focus
    Online = [AIStation.Visual.StationPalette]::Online
    Alert = [AIStation.Visual.StationPalette]::Alert
    Danger = [AIStation.Visual.StationPalette]::Danger
    ErrorSurface = [AIStation.Visual.StationPalette]::ErrorSurface
    Hover = [AIStation.Visual.StationPalette]::Hover
    DisabledFill = [AIStation.Visual.StationPalette]::DisabledFill
    DisabledText = [AIStation.Visual.StationPalette]::DisabledText
}
$pageInsets = [Windows.Forms.Padding]::new(24,20,24,20)
$form = [Windows.Forms.Form]::new()
$form.Text = 'AI Station'
$form.StartPosition = 'CenterScreen'
$form.ClientSize = [Drawing.Size]::new(1320,860)
$form.MinimumSize = [Drawing.Size]::new(780,620)
$form.BackColor = $theme.Background
$form.ForeColor = $theme.Ink
$form.Font = New-StationFont 11
$form.KeyPreview = $true
$form.AutoScaleMode = 'None'
$form.Add_HandleCreated({
    param($sender,$eventData)
    $darkTitle = 1
    $null = [AIStation.WindowsTaskbar]::DwmSetWindowAttribute($sender.Handle,20,[ref]$darkTitle,4)
})
$iconPath = Join-Path $PSScriptRoot 'AIStation.ico'
if (Test-Path -LiteralPath $iconPath -PathType Leaf) {
    $form.Icon = [Drawing.Icon]::new($iconPath)
    $form.ShowIcon = $true
}

function New-Button([string]$Text,[int]$Width=140,[switch]$Primary) {
    $button = [AIStation.Visual.StationButton]::new()
    $button.Text = $Text
    $button.Size = [Drawing.Size]::new($Width,36)
    $button.FlatStyle = 'Flat'
    $button.UseVisualStyleBackColor = $false
    $button.BackColor = if ($Primary) { $theme.Accent } else { $theme.Surface }
    $button.ForeColor = if ($Primary) { $theme.AccentInk } else { $theme.Ink }
    $button.FlatAppearance.BorderColor = if ($Primary) { $theme.Accent } else { $theme.Border }
    $button.FlatAppearance.MouseOverBackColor = if ($Primary) { $theme.Focus } else { $theme.Hover }
    $button.Font = New-StationFont 11 -Strong
    $button.DisabledFill = $theme.DisabledFill
    $button.DisabledText = $theme.DisabledText
    $button.Cursor = 'Hand'
    return $button
}

function New-IconButton([string]$Glyph,[string]$Name,[int]$Size=42) {
    $button = [AIStation.Visual.StationIconButton]::new()
    $button.Glyph = $Glyph
    $button.AccessibleName = $Name
    $button.Size = [Drawing.Size]::new($Size,$Size)
    $button.ForeColor = $theme.Ink
    $button.DisabledInk = $theme.Muted
    $button.HoverFill = $theme.Selected
    return $button
}

function New-Label([string]$Text,[float]$Size,[switch]$Heading) {
    $label = [Windows.Forms.Label]::new()
    $label.Text = $Text
    $label.AutoSize = $true
    $label.ForeColor = if ($Heading) { $theme.Ink } else { $theme.Secondary }
    $label.Font = New-StationFont $Size -Strong:$Heading
    return $label
}

$shell = [Windows.Forms.TableLayoutPanel]::new()
$shell.Dock = 'Fill'
$shell.ColumnCount = 2
$shell.RowCount = 1
[void]$shell.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',208))
[void]$shell.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
$form.Controls.Add($shell)
$sidebar = [Windows.Forms.Panel]::new()
$sidebar.Dock = 'Fill'
$sidebar.Margin = [Windows.Forms.Padding]::new(0)
$sidebar.BackColor = $theme.Sidebar
$shell.Controls.Add($sidebar,0,0)
$brand = [Windows.Forms.PictureBox]::new()
$brand.Location = [Drawing.Point]::new(20,20)
$brand.Size = [Drawing.Size]::new(36,36)
$brand.SizeMode = 'Zoom'
$logoPath = Join-Path $PSScriptRoot 'AIStation.png'
if (Test-Path -LiteralPath $logoPath -PathType Leaf) {
    $logo = [Drawing.Image]::FromFile($logoPath)
    try { $brand.Image = [Drawing.Bitmap]::new($logo) } finally { $logo.Dispose() }
}
$sidebar.Controls.Add($brand)
$wordmark = New-Label 'AI Station' 17 -Heading
$wordmark.Font = New-StationFont 17 -Strong -Brand
$wordmark.Location = [Drawing.Point]::new(65,25)
$sidebar.Controls.Add($wordmark)

$desktopFrame = [Windows.Forms.TableLayoutPanel]::new()
$desktopFrame.Dock = 'Fill'
$desktopFrame.Margin = [Windows.Forms.Padding]::new(0)
$desktopFrame.RowCount = 3
$desktopFrame.ColumnCount = 1
[void]$desktopFrame.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$desktopFrame.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',68))
[void]$desktopFrame.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
[void]$desktopFrame.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',34))
$shell.Controls.Add($desktopFrame,1,0)

$topBar = [Windows.Forms.Panel]::new()
$topBar.Dock = 'Fill'
$topBar.Margin = [Windows.Forms.Padding]::new(0)
$topBar.BackColor = $theme.Sidebar
$desktopFrame.Controls.Add($topBar,0,0)
$powerStatus = New-Button 'Checking services…' 252
$powerStatus.AccessibleName = 'Show managed service status'
$powerStatus.TextAlign = 'MiddleLeft'
$powerStatus.Padding = [Windows.Forms.Padding]::new(9,0,0,0)
$powerStatus.Location = [Drawing.Point]::new(24,16)
$topBar.Controls.Add($powerStatus)
$powerActions = [Windows.Forms.Panel]::new()
$powerActions.Dock = 'Right'
$powerActions.Width = 312
$powerStart = New-IconButton 'Play' 'Start AI Station services'
$powerStop = New-IconButton 'Stop' 'Stop AI Station services'
$powerRestart = New-IconButton 'Restart' 'Restart AI Station services'
$powerStop.ForeColor = $theme.Danger
$controlScope = New-Label 'Service controls' 10.5
$controlScope.Location=[Drawing.Point]::new(4,26)
$powerActions.Controls.Add($controlScope)
$powerIndex=0
foreach ($powerEntry in @(@{ Button=$powerStart; Caption='Start' },@{ Button=$powerRestart; Caption='Restart' },@{ Button=$powerStop; Caption='Stop' })) {
    $left=128+($powerIndex*57)
    $powerEntry.Button.Location=[Drawing.Point]::new($left+5,4)
    $powerCaption=New-Label $powerEntry.Caption 10
    $powerCaption.AutoSize=$false
    $powerCaption.TextAlign='MiddleCenter'
    $powerCaption.SetBounds(($left-2),44,56,19)
    $powerActions.Controls.AddRange(@($powerEntry.Button,$powerCaption))
    $powerIndex++
}
$topBar.Add_SizeChanged({
    $controlScope.Visible = $topBar.ClientSize.Width -ge 620
    $powerStatus.Width = [Math]::Max(196,[Math]::Min(252,($topBar.ClientSize.Width - 340)))
})
$topBar.Controls.Add($powerActions)

$workspace = [Windows.Forms.Panel]::new()
$workspace.Dock = 'Fill'
$workspace.Margin = [Windows.Forms.Padding]::new(0)
$desktopFrame.Controls.Add($workspace,0,1)

$desktopFooter = [Windows.Forms.Panel]::new()
$desktopFooter.Dock = 'Fill'
$desktopFooter.Margin = [Windows.Forms.Padding]::new(0)
$desktopFooter.BackColor = $theme.Sidebar
$stationFeedback = New-Label '' 11
$stationFeedback.AccessibleName = 'Operation status'
$stationFeedback.AutoSize = $false
$stationFeedback.AutoEllipsis = $true
$stationFeedback.Dock = 'Fill'
$stationFeedback.Padding = [Windows.Forms.Padding]::new(24,0,8,0)
$stationFeedback.TextAlign = 'MiddleLeft'
$desktopFooter.Controls.Add($stationFeedback)
$stationVersion = New-Label "v$AppVersion" 10
$stationVersion.AccessibleName = "AI Station version $AppVersion"
$stationVersion.AutoSize = $false
$stationVersion.TextAlign = 'MiddleRight'
$stationVersion.SetBounds(0,0,96,36)
$stationVersion.Anchor = 'Top,Right'
$desktopFooter.Controls.Add($stationVersion)
$stationProgress = [Windows.Forms.ProgressBar]::new()
$stationProgress.Style = 'Marquee'
$stationProgress.MarqueeAnimationSpeed = 30
$stationProgress.Size = [Drawing.Size]::new(100,7)
$stationProgress.Anchor = 'Top,Right'
$desktopFooter.Controls.Add($stationProgress)
$desktopFooter.Add_SizeChanged({
    $stationVersion.Left = $desktopFooter.ClientSize.Width - 120
    $stationProgress.Location = [Drawing.Point]::new(($stationVersion.Left - 110),13)
})
$stationProgress.Visible = $false
$activeFeedback = [ordered]@{}
$workspaceFeedback = @{}
$script:currentWorkspace = 'Tools'
function Update-StationFeedback {
    $message = $activeFeedback[$script:currentWorkspace]
    if (!$message -and $activeFeedback.Count) { $message = @($activeFeedback.Values)[0] }
    if (!$message) { $message = $workspaceFeedback[$script:currentWorkspace] }
    if (!$message) { $message = $workspaceFeedback['Services'] }
    $stationFeedback.Text = [string]$message
    $stationProgress.Visible = $activeFeedback.Count -gt 0
    $stationFeedback.Padding = [Windows.Forms.Padding]::new(24,0,($(if ($activeFeedback.Count) { 244 } else { 126 })),0)
    $stationProgress.BringToFront()
    $stationVersion.BringToFront()
}
function Set-StationFeedback([string]$Message,[switch]$Busy,[string]$Source='Workspace') {
    if ($Source -eq 'Workspace') { $Source = $script:currentWorkspace }
    if ($Busy) { $activeFeedback[$Source] = $Message } else { $activeFeedback.Remove($Source) }
    if ($Message) { $workspaceFeedback[$Source] = $Message }
    else { $workspaceFeedback.Remove($Source) }
    Update-StationFeedback
}
$desktopFrame.Controls.Add($desktopFooter,0,2)
$componentsTab = [Windows.Forms.Panel]::new()
$modelsTab = [Windows.Forms.Panel]::new()
$profilesTab = [Windows.Forms.Panel]::new()
$guidesTab = [Windows.Forms.Panel]::new()
$views = @(
    @{ Title='Tools'; Page=$componentsTab }
    @{ Title='Models'; Page=$modelsTab }
    @{ Title='Ports'; Page=$profilesTab }
    @{ Title='Guides'; Page=$guidesTab }
)
$nav = [Windows.Forms.FlowLayoutPanel]::new()
$nav.FlowDirection = 'TopDown'
$nav.WrapContents = $false
$nav.Location = [Drawing.Point]::new(12,80)
$nav.Size = [Drawing.Size]::new(184,($views.Count * 51))
$sidebar.Controls.Add($nav)

function Show-WorkspaceView($View) {
    $script:currentWorkspace = $View.Title
    Update-StationFeedback
    foreach ($candidate in $views) {
        $active = $candidate.Title -eq $View.Title
        $candidate.Page.Visible = $active
        $candidate.Button.BackColor = if ($active) { $theme.Selected } else { $theme.Sidebar }
        $candidate.Button.ForeColor = if ($active) { $theme.Ink } else { $theme.Secondary }
        $candidate.Button.CurrentPage = $active
        $candidate.Button.AccessibleDescription = if ($active) { 'Current page' } else { '' }
        $candidate.Button.Invalidate()
    }
}

foreach ($view in $views) {
    $view.Page.Dock = 'Fill'
    $view.Page.BackColor = $theme.Background
    $workspace.Controls.Add($view.Page)
    $button = New-Button $view.Title 184
    $button.Height = 45
    $button.Text = $view.Title
    $button.AccessibleName = $view.Title
    $button.Font = New-StationFont 12 -Strong
    $button.TextAlign = 'MiddleLeft'
    $button.Padding = [Windows.Forms.Padding]::new(40,0,0,0)
    $button.NavigationIcon = $view.Title
    $button.Margin = [Windows.Forms.Padding]::new(0,0,0,6)
    $button.FlatAppearance.BorderSize = 0
    $button.Tag = $view
    $button.Add_Click({ param($sender,$eventData) Show-WorkspaceView $sender.Tag })
    $view.Button = $button
    $nav.Controls.Add($button)
}
Show-WorkspaceView $views[0]

$aboutButton = New-Button 'About' 184
$aboutButton.TextAlign = 'MiddleLeft'
$aboutButton.Padding = [Windows.Forms.Padding]::new(8,0,0,0)
$aboutButton.Anchor = 'Bottom,Left'
$aboutButton.Location = [Drawing.Point]::new(12,($sidebar.ClientSize.Height-46))
$aboutButton.Add_Click({ Show-StationAbout })
$sidebar.Controls.Add($aboutButton)

$updateButton = New-Button 'Install update' 184 -Primary
$updateButton.Anchor = 'Bottom,Left'
$updateButton.Location = [Drawing.Point]::new(12,($sidebar.ClientSize.Height-90))
$updateButton.Visible = $false
$sidebar.Controls.Add($updateButton)

function Resize-StationSidebar {
    $width = if ($form.ClientSize.Width -lt 860) { 176 } else { 208 }
    $shell.ColumnStyles[0].Width = $width
    $nav.Width = $width - 24
    $aboutButton.Width = $width - 24
    $updateButton.Width = $aboutButton.Width
    foreach ($entry in $views) { $entry.Button.Width = $nav.Width }
}
$form.Add_SizeChanged({ Resize-StationSidebar })
Resize-StationSidebar

function Show-Error([string]$Message) { Set-StationFeedback $Message; [Windows.Forms.MessageBox]::Show($form,$Message,'AI Station','OK','Error') | Out-Null }
function Show-Info([string]$Message) { [Windows.Forms.MessageBox]::Show($form,$Message,'AI Station','OK','Information') | Out-Null }
function Get-ProfilePorts($Profile) {
    $ports = Get-PropertyValue $Profile 'ports'
    if (!$ports) { $ports = [pscustomobject]@{} }
    return @{
        Api = [int](Get-PropertyValue $ports 'Api' 4000); Llama = [int](Get-PropertyValue $ports 'Llama' 18083); Asr = [int](Get-PropertyValue $ports 'Asr' 18092)
        N8n = [int](Get-PropertyValue $ports 'N8n' 5678); ComfyUI = [int](Get-PropertyValue $ports 'ComfyUI' 8188); Voice = [int](Get-PropertyValue $ports 'Voice' 18095)
        Embedding = [int](Get-PropertyValue $ports 'Embedding' 28990); Reranker = [int](Get-PropertyValue $ports 'Reranker' 28991); Pilot = [int](Get-PropertyValue $ports 'Pilot' 23002)
    }
}

function Test-ToolReady([string]$Url) {
    $safeUrl = ConvertTo-LoopbackUrl $Url
    if (!$safeUrl) { return $false }
    try { $response = Invoke-WebRequest -UseBasicParsing -Uri $safeUrl -TimeoutSec 1; $response.StatusCode -ge 200 -and $response.StatusCode -lt 500 }
    catch { $false }
}

function Get-ValidatedServiceTask($Target) {
    if (!$Target.ServiceTaskName) { return $null }
    $task = Get-ScheduledTask -TaskName $Target.ServiceTaskName -ErrorAction SilentlyContinue
    if (!$task -or $task.TaskName -cne $Target.ServiceTaskName -or $task.Description -notin @('Managed by AI Station Windows native launcher','AI Station Windows service migration')) { return $null }
    return $task
}

function Start-ValidatedService($Target) {
    $task = Get-ValidatedServiceTask $Target
    if (!$task) { return $false }
    Start-ScheduledTask -InputObject $task -ErrorAction Stop
    return $true
}

function Open-ReadyTool($Target,[string]$Name) {
    if ($Target.DesktopPath) {
        if (!(Test-Path -LiteralPath $Target.DesktopPath -PathType Leaf)) { throw 'The packaged ComfyUI desktop launcher is missing.' }
        Start-Process -FilePath $Target.DesktopPath -ArgumentList (Join-WindowsArguments @("--url=$($Target.WebUrl)"))
        return
    }
    switch ($Target.Kind) {
        'Transcription' { Show-StationSpeechTool }
        'ServiceStatus' { Show-Info ("$Name is responding." + [Environment]::NewLine + $Target.HealthUrl) }
        default { Start-Process -FilePath $Target.WebUrl }
    }
}

function Wait-ForLaunchTarget($Target, [string]$ComponentName,[switch]$ReadyOnly) {
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 1200
    $isCore = $Target.ServiceTaskName -like 'AI Station Native Core*'
    $timeout = if ($isCore) { 430 } else { 120 }
    $now = [DateTime]::UtcNow
    $script:pendingService = @{ Target=$Target; Name=$ComponentName; Deadline=$now.AddSeconds($timeout); RequestTime=$now; IsCore=$isCore; ReadyOnly=[bool]$ReadyOnly }
    foreach ($selection in $toolInventoryCards) { Set-ToolCardState $selection $selection.State }
    $componentFooter.Text = "Starting $ComponentName…"
    $timer.Add_Tick({
        param($sender,$eventData)
        $pending = $script:pendingService
        $ready = Test-ToolReady $pending.Target.HealthUrl
        $reason = ''
        if (!$ready -and $pending.IsCore) {
            $failure = Read-ModelRuntimeProfile (Join-Path $stateRoot 'chat-start-error.json')
            if ($failure -and ([datetime]$failure.time).ToUniversalTime() -ge $pending.RequestTime.AddSeconds(-3)) {
                $reason = [string]$failure.message
            }
        }
        if (!$ready -and !$reason -and [DateTime]::UtcNow -le $pending.Deadline) { return }
        $sender.Stop()
        $sender.Dispose()
        $script:pendingService = $null
        foreach ($selection in $toolInventoryCards) { Set-ToolCardState $selection $selection.State }
        Start-ToolHealthCheck
        if ($ready) {
            try {
                if (!$pending.ReadyOnly) { Open-ReadyTool $pending.Target $pending.Name }
                $componentFooter.Text = "Ready: $($pending.Name)"
            } catch { Show-Error $_.Exception.Message }
        } else {
            $componentFooter.Text = "Not ready: $($pending.Name)"
            if ($reason) { Show-Error $reason }
            else { Show-Error 'The selected tool did not become ready. Check its local service logs.' }
        }
    })
    $timer.Start()
}

function Open-SelectedComponent {
    $data = $script:selectedComponent
    if (!$data -or ($script:pendingService -and $data.Target.HealthUrl)) { return }
    if (!$data.Installed) { Show-Info 'This component is not marked installed in the manifest.'; return }
    if (!$data.Target) { Show-Info 'The component is installed in the manifest, but its local launcher was not found.'; return }
    try {
        if ($data.Component.id -eq 'berd') {
            $berd = & (Join-Path $PSScriptRoot 'Configure-AIStationNativeBerd.ps1') -InstallRoot $InstallRoot -DeferWithoutModel
            if ($berd.deferred) { Show-Info 'Activate a local chat model to use Berd. AI Station will configure the connection automatically.'; return }
        }
        if ($data.Target.WebUrl -and $data.Target.HealthUrl) {
            if (Test-ToolReady $data.Target.HealthUrl) {
                Open-ReadyTool $data.Target $data.Component.name
                $componentFooter.Text = "Ready: $($data.Component.name)"
                return
            }
            if ($data.Target.Kind -in @('ServiceUrl','ServiceStatus','Transcription')) {
                if (!(Start-ValidatedService $data.Target)) { throw 'The receipt references no valid AI Station Native service task.' }
                Wait-ForLaunchTarget $data.Target ([string]$data.Component.name)
                return
            }
        }
        if ($data.Target.Kind -in @('Url','Folder')) { Start-Process -FilePath $data.Target.FilePath }
        else {
            $launch = @{ FilePath=$data.Target.FilePath; WorkingDirectory=(Split-Path -Parent $data.Target.FilePath) }
            if ($data.Target.Arguments.Count) { $launch.ArgumentList = Join-WindowsArguments $data.Target.Arguments }
            if ($data.Target.Kind -eq 'PowerShell') {
                $info = [Diagnostics.ProcessStartInfo]::new($launch.FilePath,[string]$launch.ArgumentList)
                $info.WorkingDirectory = $launch.WorkingDirectory
                $info.UseShellExecute = $false
                $info.CreateNoWindow = $true
                [Diagnostics.Process]::Start($info).Dispose()
            } else { Start-Process @launch }
            if ($data.Target.HealthUrl) {
                Wait-ForLaunchTarget $data.Target ([string]$data.Component.name)
            }
        }
        $componentFooter.Text = "Launch requested: $($data.Component.name)"
    } catch { Show-Error $_.Exception.Message }
}
# Models workspace
function New-PageLayout($Page, [int[]]$Rows) {
    $layout = [Windows.Forms.TableLayoutPanel]::new()
    $layout.Dock = 'Fill'
    $layout.Padding = $pageInsets
    $layout.ColumnCount = 1
    $layout.RowCount = $Rows.Count
    [void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    foreach ($row in $Rows) {
        if ($row -eq 0) { [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100)) }
        else { [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',$row)) }
    }
    $Page.Controls.Add($layout)
    return $layout
}

function Add-PageHeading($Layout,[string]$Title,[string]$Description) {
    $head = [Windows.Forms.Panel]::new()
    $head.Dock = 'Fill'
    $head.Margin = [Windows.Forms.Padding]::new(0)
    $heading = New-Label $Title 27 -Heading
    $head.Controls.Add($heading)
    $copy = New-Label $Description 10.5
    $copy.Location = [Drawing.Point]::new(0,48)
    $head.Add_SizeChanged({ param($sender,$eventArgs)
        $sender.Controls[1].MaximumSize = [Drawing.Size]::new([Math]::Max(100,$sender.ClientSize.Width),0)
    })
    $head.Controls.Add($copy)
    $Layout.Controls.Add($head,0,0)
}

function Set-FieldStyle($Control) {
    $Control.BackColor = $theme.Surface
    $Control.ForeColor = $theme.Ink
    $Control.Font = New-StationFont 11
    if ($Control -is [Windows.Forms.TextBox]) {
        $Control.Multiline = $true
        $Control.Height = 30
        $Control.AcceptsReturn = $false
        $Control.WordWrap = $false
        $Control.Add_KeyPress({ param($sender,$eventData)
            if ($eventData.KeyChar -in @([char]13,[char]10)) { $eventData.Handled=$true }
        })
    }
}

function New-FieldFrame([Windows.Forms.TextBox]$InputBox,[switch]$Search) {
    $frame = [Windows.Forms.Panel]::new()
    $frame.BackColor = $theme.Surface
    $frame.Padding = [Windows.Forms.Padding]::new($(if ($Search) { 30 } else { 10 }),6,10,3)
    if ($Search) {
        $InputBox.Add_KeyDown({ param($sender,$eventArgs)
            if ($eventArgs.KeyCode -eq [Windows.Forms.Keys]::Escape -and $sender.Text) {
                $sender.Clear()
                $eventArgs.SuppressKeyPress = $true
            }
        })
    }
    $frame.Height = 30
    $frame.Margin = [Windows.Forms.Padding]::new(3,3,3,3)
    $frame.Tag = $InputBox
    $InputBox.BorderStyle = 'None'
    $InputBox.Dock = 'Fill'
    $frame.Controls.Add($InputBox)
    $frame.Add_Paint({ param($sender,$eventArgs)
        $color = if ($sender.Tag.Focused) { $theme.Focus } else { $theme.InputBorder }
        $pen = [Drawing.Pen]::new($color, $(if ($sender.Tag.Focused) { 2 } else { 1 }))
        try {
            $eventArgs.Graphics.DrawRectangle($pen,1,1,$sender.Width-3,$sender.Height-3)
            if ($sender.Padding.Left -eq 30) {
                $y = [int][Math]::Floor(($sender.Height-14)/2)
                $eventArgs.Graphics.SmoothingMode = 'AntiAlias'
                $eventArgs.Graphics.DrawEllipse($pen,10,$y,10,10)
                $eventArgs.Graphics.DrawLine($pen,18,($y+8),23,($y+13))
            }
        } finally { $pen.Dispose() }
    })
    $InputBox.Add_Enter({ param($sender,$eventArgs) $sender.Parent.Invalidate() })
    $InputBox.Add_Leave({ param($sender,$eventArgs) $sender.Parent.Invalidate() })
    $frame.Add_MouseDown({ param($sender,$eventArgs) [void]$sender.Tag.Focus() })
    return $frame
}

. (Join-Path $PSScriptRoot 'native/ToolsWorkspace.ps1')

. (Join-Path $PSScriptRoot 'native/ModelBrowserUI.ps1')
# Ports workspace
# The port editor intentionally stays self-contained: it is also used by older
# checkouts where native/Ports.ps1 is not present.
$portLayout = New-PageLayout $profilesTab @(79,67,30,0,49,40)
$portLayout.MaximumSize = [Drawing.Size]::new(1000,0)
$portLayout.RowCount = 7
[void]$portLayout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',0))
Add-PageHeading $portLayout 'Ports' 'Save profile keeps a preset. Apply changes updates service settings.'

$profileBar = [Windows.Forms.FlowLayoutPanel]::new()
$profileBar.Dock = 'Fill'
$profileBar.WrapContents = $false
$profileBar.Margin = [Windows.Forms.Padding]::new(0)
$profileSelect = New-Button 'Default settings' 154
$profileSelect.Height = 34
$profileSelect.TextAlign = 'MiddleLeft'
$profileSelect.Padding = [Windows.Forms.Padding]::new(8,0,0,0)
$profileSelect.AccessibleName = 'Choose a saved port profile'
$profileSelect.AccessibleRole = 'ComboBox'
$profileMenu = [AIStation.Visual.StationPopup]::new()
$profileMenu.Renderer = [AIStation.Visual.StationMenuRenderer]::new()
$profileMenu.Font = New-StationFont 11
$profileMenu.ForeColor = $theme.Ink
$profileMenu.ShowImageMargin = $false
$profileMenu.ShowCheckMargin = $true
$profileName = [Windows.Forms.TextBox]::new()
$profileName.Width = 155
$profileName.AccessibleName = 'Port profile name'
$profileName.AccessibleDescription = 'Enter a name to enable saving a new preset.'
$profileName.Text = ''
Set-FieldStyle $profileName
$toolTips.SetToolTip($profileName,'Name for a new or renamed saved profile')
$profileNameFrame = New-FieldFrame $profileName
$profileNameFrame.Width = 132
$profileNameFrame.Height = 34
$newProfile = New-Button 'New' 92
$newProfile.AccessibleName = 'Create a new port profile from the current values'
foreach ($field in @(@{ Title='Saved profiles'; Input=$profileSelect; Width=154 },@{ Title='Profile name'; Input=$profileNameFrame; Width=132 })) {
    $group = [Windows.Forms.Panel]::new()
    $group.Size = [Drawing.Size]::new($field.Width,68)
    $group.Margin = [Windows.Forms.Padding]::new(0,0,8,0)
    $caption = New-Label $field.Title 9.5
    $group.Controls.Add($caption)
    $field.Input.Location = [Drawing.Point]::new(0,24)
    $group.Controls.Add($field.Input)
    $profileBar.Controls.Add($group)
}
$newProfile.Height = 34
$newProfile.Margin = [Windows.Forms.Padding]::new(0,24,0,0)
$profileBar.Controls.Add($newProfile)
$portLayout.Controls.Add($profileBar,0,1)

$portArea = [Windows.Forms.TableLayoutPanel]::new()
$portArea.Dock = 'Fill'
$portArea.Margin = [Windows.Forms.Padding]::new(0)
$portArea.ColumnCount = 2
$portArea.RowCount = 1
[void]$portArea.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$portArea.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',20))
$portViewport = [Windows.Forms.Panel]::new()
$portViewport.Dock = 'Fill'
$portViewport.Margin = [Windows.Forms.Padding]::new(0,0,12,0)
$portArea.Controls.Add($portViewport,0,0)
$portPanel = [Windows.Forms.Panel]::new()
$portViewport.Controls.Add($portPanel)
$portScroll = [AIStation.Visual.StationScrollBar]::new()
$portScroll.Dock = 'Fill'
$portScroll.BackColor = $theme.Background
$portScroll.Margin = [Windows.Forms.Padding]::new(0)
$portScroll.AccessibleName = 'Scroll port settings'
$portScroll.Add_ValueChanged({ $portPanel.Top = -$portScroll.Value })
$portArea.Controls.Add($portScroll,1,0)
$portLayout.Controls.Add($portArea,0,3)
$portTableHeading = [Windows.Forms.Panel]::new()
$portTableHeading.Dock='Fill'; $portTableHeading.Margin=[Windows.Forms.Padding]::new(0,0,20,4)
$portNameHeading=New-Label 'Service' 11 -Heading
$portEditHeading=New-Label 'New port' 10 -Heading
$portEditHeading.AutoSize=$false
$portEditHeading.TextAlign='MiddleCenter'
$portConnectionHeading=New-Label 'Current address' 11 -Heading
$portTableHeading.Controls.AddRange(@($portNameHeading,$portEditHeading,$portConnectionHeading))
$portLayout.Controls.Add($portTableHeading,0,2)

$portInputs = @{}
$portNames = @(
    @('Api','LiteLLM',4000,'litellm','http://127.0.0.1:{0}/v1'),@('Llama','llama.cpp',18083,'llama-cpp','http://127.0.0.1:{0}'),@('Asr','Speech to text',18092,'asr','http://127.0.0.1:{0}'),
    @('ComfyUI','ComfyUI',8188,'comfyui','http://127.0.0.1:{0}'),@('N8n','n8n',5678,'n8n','http://127.0.0.1:{0}'),@('Voice','Piper voice',18095,'voice','http://127.0.0.1:{0}'),
    @('Embedding','Embeddings',28990,'embedding','http://127.0.0.1:{0}'),@('Reranker','Reranker',28991,'reranker','http://127.0.0.1:{0}'),@('Pilot','Open WebUI',23002,'open-webui','http://127.0.0.1:{0}')
)

$script:effectivePorts = Get-NativePortMap
$script:portBaseline = @{}
$script:portRows = @{}
$script:portStatusLabels = @{}
$script:portEndpointLabels = @{}
$script:portPending = @{}
$portPendingPath = Join-Path $stateRoot 'pending-port-restarts.json'
if (Test-Path -LiteralPath $portPendingPath -PathType Leaf) {
    try {
        $pending = Get-Content -LiteralPath $portPendingPath -Raw | ConvertFrom-Json
        foreach ($property in $pending.PSObject.Properties) {
            $number=0
            if ($property.Name -in @($portNames | ForEach-Object { $_[0] }) -and
                [int]::TryParse([string]$property.Value,[ref]$number) -and $number -ge 1024 -and $number -le 65535) {
                $script:portPending[$property.Name]=$number
            }
        }
    } catch {}
}

function Update-PortGrid {
    $width = $portViewport.ClientSize.Width
    if ($width -lt 100) { return }
    $portLeft=if ($width -lt 650) { 145 } else { 216 }
    $compact = $width -lt 560
    $endpointLeft = $portLeft + $(if ($compact) { 68 } else { 80 })
    $copyLeft = [Math]::Min(($width - $(if ($compact) { 62 } else { 88 })),($endpointLeft+215))
    $rowHeight = if ($compact) { 64 } else { 62 }
    $portNameHeading.Location=[Drawing.Point]::new(12,4)
    $portEditHeading.SetBounds(($portLeft-4),4,($(if ($compact) { 72 } else { 82 })),20)
    $portConnectionHeading.Location=[Drawing.Point]::new($endpointLeft,4)
    $height=0
    foreach ($cell in $portPanel.Controls) {
        $cell.SetBounds(0,$height,$width,$rowHeight)
        $cell.Tag.Title.SetBounds(48,7,($portLeft-52),($rowHeight-14))
        $cell.Tag.Field.Location=[Drawing.Point]::new($portLeft,13)
        $cell.Tag.Copy.Location=[Drawing.Point]::new($copyLeft,13)
        $cell.Tag.Copy.Width=if ($compact) { 54 } else { 75 }
        $cell.Tag.Field.Width=if ($compact) { 60 } else { 74 }
        $cell.Tag.Field.Tag.Width=$cell.Tag.Field.Width-10
        $cell.Tag.Endpoint.SetBounds($endpointLeft,16,[Math]::Max(42,($copyLeft-$endpointLeft-8)),22)
        $cell.Tag.Hint.SetBounds($portLeft,43,([Math]::Max(70,$copyLeft-$portLeft-8)),18)
        $height += $rowHeight + 4
    }
    $portScroll.LargeChange = [Math]::Max(1,$portViewport.ClientSize.Height)
    $portScroll.Maximum = [Math]::Max(0,$height - 1)
    $portScroll.SmallChange=$rowHeight+4
    $portScroll.Value = [Math]::Min($portScroll.Value,$portScroll.Limit)
    $portScroll.Enabled = $portScroll.Limit -gt 0
    $portPanel.SetBounds(0,(-$portScroll.Value),$width,$height)
}

function Resize-PortBody {
    $available = $portLayout.ClientSize.Height - $portLayout.Padding.Vertical
    foreach ($r in @(0,1,2,4,5)) { $available -= $portLayout.RowStyles[$r].Height }
    $natural = $portNames.Count * $(if ($portLayout.ClientSize.Width -lt 630) { 68 } else { 66 })
    $portLayout.SuspendLayout()
    try {
        if ($available -gt $natural) {
            $portLayout.RowStyles[3].SizeType = 'Absolute'
            $portLayout.RowStyles[3].Height = $natural
            $portLayout.RowStyles[6].SizeType = 'Percent'
            $portLayout.RowStyles[6].Height = 100
        } else {
            $portLayout.RowStyles[3].SizeType = 'Percent'
            $portLayout.RowStyles[3].Height = 100
            $portLayout.RowStyles[6].SizeType = 'Absolute'
            $portLayout.RowStyles[6].Height = 0
        }
    } finally { $portLayout.ResumeLayout() }
}
$portLayout.Add_SizeChanged({ Resize-PortBody })

function Scroll-PortGrid($WheelEvent) {
    if (!$portScroll.Enabled) { return }
    if ($WheelEvent -is [Windows.Forms.HandledMouseEventArgs]) { $WheelEvent.Handled = $true }
    $portScroll.Value -= [int][Math]::Round($WheelEvent.Delta / 120 * 54)
}
$portViewport.Add_Resize({ Update-PortGrid })
$portViewport.Add_MouseWheel({ param($sender,$eventData) Scroll-PortGrid $eventData })
$portPanel.Add_MouseWheel({ param($sender,$eventData) Scroll-PortGrid $eventData })
function Update-PortValidation {
    $values = @{}
    $errors = [ordered]@{}
    $portTitles = @{}
    foreach ($entry in $portNames) {
        $key = [string]$entry[0]
        $portTitles[$key] = [string]$entry[1]
        $text = $portInputs[$key].Text.Trim()
        $number = 0
        if ($text -notmatch '^[0-9]{1,5}$' -or ![int]::TryParse($text,[ref]$number) -or $number -lt 1024 -or $number -gt 65535) {
            $errors[$key] = 'Use a whole number from 1024 to 65535.'
        } else { $values[$key] = $number }
    }
    foreach ($group in @($values.GetEnumerator() | Group-Object Value | Where-Object Count -gt 1)) {
        $owner = $group.Group | Where-Object { $script:effectivePorts -and $script:effectivePorts[$_.Key] -eq $_.Value } | Select-Object -First 1
        foreach ($item in $group.Group) {
            if ($owner -and $item.Key -eq $owner.Key) { continue }
            $other = if ($owner) { $owner } else { $group.Group | Where-Object Key -ne $item.Key | Select-Object -First 1 }
            $label = $portTitles[$other.Key]
            $errors[$item.Key] = if ($owner) { "Port $($item.Value) is assigned to $label." } else { "Port $($item.Value) is also entered for $label." }
        }
    }
    if ($values.ContainsKey('N8n') -and $values.N8n -eq 65535) { $errors.N8n = 'n8n also needs the next port for its task broker.' }
    if ($values.ContainsKey('N8n') -and ($values.N8n+1) -in $values.Values) { $errors.N8n='The next port is reserved for the n8n broker.' }
    $configurationError = ''
    if (Get-Command Get-AIStationCompanionPortConflicts -ErrorAction SilentlyContinue) {
        try {
            $conflicts = Get-AIStationCompanionPortConflicts -InstallRoot $InstallRoot -Ports $values
            foreach ($key in $conflicts.Keys) { if (!$errors.Contains($key)) { $errors[$key] = $conflicts[$key] } }
        } catch { $configurationError = $_.Exception.Message }
    }
    $listening = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | ForEach-Object Port)
    if ($values.ContainsKey('N8n') -and !$errors.Contains('N8n') -and $values.N8n -ne $script:effectivePorts.N8n -and
        $values.N8n -ne $script:portPending.N8n -and ($values.N8n + 1) -in $listening) {
        $errors.N8n = "The n8n broker port $($values.N8n + 1) is already listening on this PC."
    }
    foreach ($key in $values.Keys) {
        if (!$errors.Contains($key) -and $script:effectivePorts -and $values[$key] -ne $script:effectivePorts[$key] -and
            $values[$key] -ne $script:portPending[$key] -and $values[$key] -in $listening) {
            $errors[$key] = "Port $($values[$key]) is already listening on this PC."
        }
    }
    foreach ($key in $portInputs.Keys) {
        $row = $portRows[$key]
        $status = $portStatusLabels[$key]
        $row.Tag.Invalid = $errors.Contains($key)
        if ($errors.Contains($key)) {
            $row.BackColor = $theme.ErrorSurface
            $status.Text = 'Check new port'
            $status.ForeColor = $theme.Danger
            $portInputs[$key].AccessibleDescription = $errors[$key]
        } else {
            $row.BackColor = $theme.Surface
            $changed = $script:effectivePorts -and ([int]$values[$key] -ne [int]$script:effectivePorts[$key])
            $status.Text = if ($changed) { 'Not applied' } elseif ($script:portPending.ContainsKey($key)) { 'Restart required' } else { '' }
            $status.ForeColor = if ($changed -or $script:portPending.ContainsKey($key)) { $theme.Alert } else { $theme.Muted }
            $portInputs[$key].AccessibleDescription = $status.Text
        }
        $toolTips.SetToolTip($status,$portInputs[$key].AccessibleDescription)
        $toolTips.SetToolTip($portInputs[$key],$portInputs[$key].AccessibleDescription)
        $row.Tag.Field.Invalidate()
        $row.Invalidate()
    }
    $script:portValidationErrors = $errors
    $applyCount=@($values.Keys | Where-Object { !$script:effectivePorts -or $values[$_] -ne $script:effectivePorts[$_] }).Count
    $profileApply.Enabled = (!$configurationError -and $errors.Count -eq 0 -and $applyCount -gt 0)
    $draftName=$profileName.Text.Trim()
    $profileSave.Enabled = (!$configurationError -and $errors.Count -eq 0 -and $draftName -and ((Test-PortDirty) -or $draftName -cne $script:editingProfileName))
    $portRestart.Enabled=$script:portPending.Count -gt 0
    $resetPorts.Enabled = ((Test-PortDirty) -or $draftName -cne [string]$script:editingProfileName)
    $dirtyCount = @($portInputs.Keys | Where-Object {
        $parsed = 0
        $script:portBaseline.ContainsKey($_) -and [int]::TryParse($portInputs[$_].Text,[ref]$parsed) -and $parsed -ne [int]$script:portBaseline[$_]
    }).Count
    if ($configurationError) {
        $profileHint.Text = $configurationError
        $profileHint.ForeColor = $theme.Danger
    } elseif ($errors.Count) {
        $first = $portInputs.Keys | Where-Object { $portInputs[$_].Focused -and $errors.Contains($_) } | Select-Object -First 1
        if (!$first) { $first = @($errors.Keys)[0] }
        $profileHint.Text = "$($portTitles[$first]): $($errors[$first])"
        if ($errors.Count -gt 1) { $profileHint.Text += " $($errors.Count - 1) more to review." }
        $profileHint.ForeColor = $theme.Danger
    } else {
        $profileHint.Text = if ($applyCount) { "$applyCount port changes to apply." } elseif ($script:portPending.Count) { "$($script:portPending.Count) ports waiting for restart." } elseif ($dirtyCount) { "$dirtyCount unsaved profile changes." } else { 'Ports are up to date.' }
        $profileHint.ForeColor = if ($applyCount -or $script:portPending.Count) { $theme.Alert } else { $theme.Secondary }
    }
    $profileHint.AccessibleDescription = $profileHint.Text
    $toolTips.SetToolTip($profileHint,$profileHint.Text)
}

function Test-PortDirty {
    foreach ($key in $portInputs.Keys) {
        $parsed = 0
        if (!$script:portBaseline.ContainsKey($key) -or ![int]::TryParse($portInputs[$key].Text,[ref]$parsed) -or $parsed -ne [int]$script:portBaseline[$key]) { return $true }
    }
    return $false
}

function New-PortRow($entry) {
    $cell = [Windows.Forms.Panel]::new()
    $cell.BackColor = $theme.Surface
    $cell.Size = [Drawing.Size]::new(240,83)
    $tool = $script:manifest.Components | Where-Object id -eq $entry[3] | Select-Object -First 1
    if (!$tool) { $tool = [pscustomobject]@{ id=$entry[3] } }
    $icon = New-ComponentIcon $null $tool 32
    $icon.Location = [Drawing.Point]::new(10,12)
    $cell.Controls.Add($icon)
    $label = New-Label ([string]$entry[1]) 11 -Heading
    $label.Location = [Drawing.Point]::new(49,13)
    $label.AutoSize = $false
    $label.UseCompatibleTextRendering = $true
    $label.Size = [Drawing.Size]::new(180,30)
    $label.TextAlign='MiddleLeft'
    $toolTips.SetToolTip($label,$label.Text)
    $cell.Controls.Add($label)
    $numberField = [Windows.Forms.Panel]::new()
    $numberField.BackColor = $theme.Background
    $numberField.Location = [Drawing.Point]::new(57,35)
    $numberField.Size = [Drawing.Size]::new(74,30)
    $numeric = [Windows.Forms.TextBox]::new()
    $numeric.Location = [Drawing.Point]::new(5,4)
    $numeric.MaxLength = 5
    $numeric.Text = [string]$entry[2]
    $numeric.AccessibleName = "$($entry[1]) port"
    Set-FieldStyle $numeric
    $numeric.Size = [Drawing.Size]::new(64,22)
    $numeric.BorderStyle = 'None'
    $numeric.BackColor = $numberField.BackColor
    $numeric.TextAlign = 'Center'
    $numeric.Font = [Drawing.Font]::new('Consolas',14,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel)
    $numberField.Tag = $numeric
    $numberField.Add_Paint({ param($sender,$eventData)
        $color = if ($sender.Parent.Tag.Invalid) { $theme.Danger } elseif ($sender.Tag.Focused) { $theme.Focus } else { $theme.Border }
        $pen = [Drawing.Pen]::new($color)
        try { $eventData.Graphics.DrawRectangle($pen,0,0,$sender.Width-1,$sender.Height-1) }
        finally { $pen.Dispose() }
    })
    $numeric.Add_KeyPress({ param($sender,$eventData)
        if (![char]::IsControl($eventData.KeyChar) -and $eventData.KeyChar -notmatch '^[0-9]$') { $eventData.Handled=$true }
    })
    $numeric.Add_Enter({
        param($sender,$eventData)
        $sender.Parent.Invalidate()
        $card = $sender.Parent.Parent
        if ($card.Top -lt $portScroll.Value) { $portScroll.Value = $card.Top }
        elseif ($card.Bottom -gt ($portScroll.Value + $portScroll.LargeChange)) { $portScroll.Value = $card.Bottom - $portScroll.LargeChange }
    })
    $numeric.Add_Leave({ param($sender,$eventData) $sender.Parent.Invalidate() })
    $numeric.Add_MouseWheel({ param($sender,$eventData) Scroll-PortGrid $eventData })
    $numberField.Controls.Add($numeric)
    $cell.Controls.Add($numberField)
    $endpoint = New-Label '' 9.5
    $endpoint.Location = [Drawing.Point]::new(162,37)
    $endpoint.AutoSize = $false
    $endpoint.Size = [Drawing.Size]::new(250,24)
    $endpoint.AutoEllipsis = $true
    $endpoint.Font = [Drawing.Font]::new('Consolas',12,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel)
    $endpoint.ForeColor = $theme.Ink
    $endpoint.Tag = $entry[4]
    $cell.Controls.Add($endpoint)
    $copy = New-Button 'Copy' 75
    $copy.Height = 28
    $copy.Location = [Drawing.Point]::new(0,0)
    $copy.AccessibleName = "Copy $($entry[1]) endpoint"
    $cell.Controls.Add($copy)
    $status = New-Label 'Current' 10
    $status.Location = [Drawing.Point]::new(162,59)
    $status.AutoSize = $false
    $status.Size = [Drawing.Size]::new(280,18)
    $status.AutoEllipsis = $true
    $cell.Controls.Add($status)
    $script:portRows[$entry[0]] = $cell
    $script:portStatusLabels[$entry[0]] = $status
    $script:portEndpointLabels[$entry[0]] = $endpoint
    $cell.Tag=@{ Title=$label; Field=$numberField; Endpoint=$endpoint; Hint=$status; Copy=$copy; Invalid=$false }
    $numeric.Add_TextChanged({ if (!$script:settingPortFields) { Update-PortValidation } })
    $numeric.Tag = $entry[4]
    $copy.Tag=$endpoint
    $copy.Add_Click({ param($sender,$eventData)
        try { [Windows.Forms.Clipboard]::SetText($sender.Tag.AccessibleDescription); Set-StationFeedback 'Connection address copied.' -Source 'Ports' }
        catch { Show-Error 'The clipboard is unavailable.' }
    })
    foreach ($control in @($cell,$label,$icon,$endpoint,$copy,$status,$numberField)) { $control.Add_MouseWheel({ param($sender,$eventData) Scroll-PortGrid $eventData }) }
    $portInputs[$entry[0]] = $numeric
    return $cell
}
foreach ($entry in $portNames) { $portPanel.Controls.Add((New-PortRow $entry)) }
Update-PortGrid

$portActions = [Windows.Forms.FlowLayoutPanel]::new()
$portActions.Dock = 'Fill'
$portActions.Padding = [Windows.Forms.Padding]::new(0,7,0,5)
$portActions.Margin = [Windows.Forms.Padding]::new(0)
$portActions.WrapContents = $false
$profileSave = New-Button 'Save profile' 101
$toolTips.SetToolTip($profileSave,'Save this named preset for later. Use Apply changes to update the service configuration.')
$profileApply = New-Button 'Apply changes' 132 -Primary
$profileApply.AccessibleName = 'Apply changed ports to the runtime'
$toolTips.SetToolTip($profileApply,'Write the new port settings, then use Restart affected to switch the services.')
$profileHint = New-Label 'Ports are up to date.' 10.5
$profileHint.Margin = [Windows.Forms.Padding]::new(0)
$profileHint.AutoSize = $false
$profileHint.TextAlign = 'MiddleLeft'
$profileHint.UseCompatibleTextRendering = $true
$profileHint.Dock='Fill'
$resetPorts = New-Button 'Discard' 106
$resetPorts.AccessibleName = 'Discard the current port edits'
$portRestart = New-Button 'Restart affected' 145
$portRestartMenu=[AIStation.Visual.StationPopup]::new()
$portRestartMenu.Renderer=[AIStation.Visual.StationMenuRenderer]::new()
$portRestartMenu.Font=New-StationFont 11
$portRestartMenu.ShowImageMargin=$false
$profileSave.Height=34
$profileSave.Margin=[Windows.Forms.Padding]::new(8,24,0,0)
$profileBar.Controls.Add($profileSave)
foreach ($action in @($profileApply,$portRestart,$resetPorts)) { $action.Margin = [Windows.Forms.Padding]::new(0,0,8,0) }
$portActions.Controls.AddRange(@($profileApply,$portRestart,$resetPorts))
$portLayout.Controls.Add($portActions,0,4)
$portLayout.Controls.Add($profileHint,0,5)
Resize-PortBody

function Update-PortEndpoints {
    foreach ($key in $script:portEndpointLabels.Keys) {
        $endpoint=$script:portEndpointLabels[$key]
        $port = if ($script:portPending.ContainsKey($key)) { $script:portPending[$key] }
            elseif ($script:effectivePorts -and $script:effectivePorts.Contains($key)) { $script:effectivePorts[$key] } else { $script:portBaseline[$key] }
        $url = $endpoint.Tag -f $port
        $endpoint.AccessibleDescription=$url
        $endpoint.Text = $url
        $toolTips.SetToolTip($endpoint,$url)
    }
}

function Set-ProfileEditor($Profile,[switch]$IsDraft) {
    $script:settingPortFields=$true
    $script:activeProfile = $Profile
    $script:editingProfileName = if ($IsDraft) { '' } else { [string]$Profile.name }
    $profileName.Text = if ($IsDraft -and $Profile.name -eq 'Default') { '' } else { [string]$Profile.name }
    $ports = Get-ProfilePorts $Profile
    $script:portBaseline = @{}
    foreach ($key in $portInputs.Keys) { $script:portBaseline[$key] = [int]$ports[$key]; $portInputs[$key].Text = [string]$ports[$key] }
    Update-PortEndpoints
    $label = if ($IsDraft) { if ($Profile.name -eq 'Default') { 'Default' } else { 'New profile' } } else { [string]$Profile.name }
    $profileSelect.Text = "$label  $([char]0x25BE)"
    $script:settingPortFields=$false
    Update-PortValidation
}

function Save-PortPresetStore($Profiles,[string]$Current) {
    $candidate = [pscustomobject]@{ schemaVersion=1; activeProfile=$Current; profiles=@($Profiles) }
    Write-JsonAtomic $profileStorePath $candidate
    $script:store = $candidate
}

function Confirm-DiscardPortEdits {
    if (!(Test-PortDirty) -and $profileName.Text.Trim() -ceq [string]$script:editingProfileName) { return $true }
    return [Windows.Forms.MessageBox]::Show($form,'Switching profiles clears the unsaved form edits. Continue?',
        'Unsaved port edits','YesNo','Question',[Windows.Forms.MessageBoxDefaultButton]::Button2) -eq 'Yes'
}

function Select-SavedPortProfile([string]$Name) {
    if (!(Confirm-DiscardPortEdits)) { return }
    $selected = $script:store.profiles | Where-Object { $_.name -ceq $Name } | Select-Object -First 1
    if (!$selected) { throw 'That profile is no longer available.' }
    Save-PortPresetStore $script:store.profiles $selected.name
    Set-ProfileEditor $selected
    $profileHint.Text = 'Profile selected. Apply it to change the runtime ports.'
}

function Show-PortProfileMenu {
    if ($profileMenu.Visible) { $profileMenu.ToggleFor($profileSelect); return }
    foreach ($item in @($profileMenu.Items)) { $item.Dispose() }
    foreach ($saved in $script:store.profiles) {
        $item = $profileMenu.Items.Add([string]$saved.name)
        $item.ForeColor = $theme.Ink
        $item.Checked = $saved.name -ceq $script:editingProfileName
        $item.Tag = [string]$saved.name
        $item.Add_Click({ param($sender,$eventData)
            try { Select-SavedPortProfile $sender.Tag } catch { Show-Error $_.Exception.Message }
        })
    }
    if (!$profileMenu.Items.Count) {
        $hint = [Windows.Forms.ToolStripLabel]::new('No personal presets saved')
        $hint.ForeColor = $theme.Secondary
        [void]$profileMenu.Items.Add($hint)
    }
    if ($profileMenu.Items.Count) { [void]$profileMenu.Items.Add([Windows.Forms.ToolStripSeparator]::new()) }
    $factory=$profileMenu.Items.Add('Use factory port values')
    $factory.ForeColor=$theme.Ink
    $factory.Add_Click({
        if (Confirm-DiscardPortEdits) {
            Set-ProfileEditor ([pscustomobject](Get-DefaultProfile)) -IsDraft
            $profileHint.Text='Factory ports loaded. Choose Apply changes to update the runtime.'
        }
    })
    if ($script:editingProfileName -and $script:editingProfileName -ne 'Default') {
        [void]$profileMenu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
        $remove=$profileMenu.Items.Add('Delete selected profile…')
        $remove.ForeColor=$theme.Danger
        $remove.Add_Click({ Remove-StationPortProfile })
    }
    $profileMenu.ToggleFor($profileSelect)
}

function Read-PortFields {
    $values = @{}
    foreach ($entry in $portNames) {
        $inputText = $portInputs[$entry[0]].Text.Trim()
        $port = 0
        if ($inputText -notmatch '^[0-9]{1,5}$' -or ![int]::TryParse($inputText,[ref]$port) -or $port -lt 1024 -or $port -gt 65535) {
            throw "$($entry[1]) needs a port between 1024 and 65535."
        }
        $values[$entry[0]] = $port
    }
    if (Get-Command Confirm-AIStationNativePorts -ErrorAction SilentlyContinue) { $null = Confirm-AIStationNativePorts -Ports $values }
    return $values
}
Set-ProfileEditor $activeProfile -IsDraft:(!$store.profiles.Count)
$profileName.Add_TextChanged({ if (!$script:settingPortFields) { Update-PortValidation } })
$profileSelect.Add_Click({ Show-PortProfileMenu })
$profileSelect.Add_KeyDown({ param($sender,$eventData)
    if ($eventData.KeyCode -eq 'Down') { $eventData.SuppressKeyPress=$true; Show-PortProfileMenu }
})
$newProfile.Add_Click({
    try {
        $ports = Read-PortFields
        $draft = [pscustomobject]@{ name='New profile'; ports=[pscustomobject]$ports; modelRoot=$script:activeProfile.modelRoot }
        Set-ProfileEditor $draft -IsDraft
        $profileName.Clear()
        [void]$profileName.Focus()
        $profileHint.Text = 'Enter a profile name, then choose Save profile.'
    } catch { Show-Error $_.Exception.Message }
})
$profileSave.Add_Click({
    try {
        $name = $profileName.Text.Trim()
        if (!$name -or $name.Length -gt 64 -or $name -match '[\x00-\x1F]') { throw 'Enter a profile name of 1–64 characters.' }
        $oldName = $script:editingProfileName
        if ($oldName -eq 'Default' -and $name -ne 'Default') { $oldName = '' }
        $name = if ($name -eq 'Default') { 'Default' } else { $name }
        $other = @($script:store.profiles | Where-Object { $_.name -ne $oldName })
        if ($other.name -contains $name) { throw 'That profile name is already in use.' }
        $copy = [pscustomobject]@{ name=$name; ports=[pscustomobject](Read-PortFields); modelRoot=$script:activeProfile.modelRoot }
        Save-PortPresetStore ($other + @($copy)) $name
        Set-ProfileEditor $copy
        $profileHint.Text = "Saved '$name'. Use Apply to publish these ports."
    } catch { Show-Error $_.Exception.Message }
})
function Remove-StationPortProfile {
    try {
        $name = $script:editingProfileName
        if (!$name -or $name -eq 'Default') { return }
        if ([Windows.Forms.MessageBox]::Show($form,"Delete the saved profile '$name'? Running ports will stay as they are.",
            'Delete port profile','YesNo','Warning',[Windows.Forms.MessageBoxDefaultButton]::Button2) -ne 'Yes') { return }
        $remaining = @($script:store.profiles | Where-Object { $_.name -cne $name })
        $next = if ($remaining.Count) { [string]$remaining[0].name } else { '' }
        Save-PortPresetStore $remaining $next
        Set-ProfileEditor (Get-ActiveProfile $script:store) -IsDraft:(!$remaining.Count)
        $profileHint.Text = "Deleted '$name' from the saved profiles."
    } catch { Show-Error $_.Exception.Message }
}
$resetPorts.Add_Click({
    Set-ProfileEditor $script:activeProfile -IsDraft:(!$script:editingProfileName)
    Set-StationFeedback 'Unsaved edits discarded.' -Source 'Ports'
})
function Confirm-StationPortEndpoint([string]$ComponentId,[Uri]$HealthUrl) {
    if (!$script:portPending.Count) { return }
    foreach ($entry in $portNames) {
        $key = [string]$entry[0]
        if ($entry[3] -ne $ComponentId -or !$script:portPending.ContainsKey($key) -or $HealthUrl.Port -ne $script:effectivePorts[$key]) { continue }
        $oldPort = $script:portPending[$key]
        $script:portPending.Remove($key)
        try { Write-JsonAtomic $portPendingPath $script:portPending }
        catch {
            $script:portPending[$key] = $oldPort
            Set-StationFeedback 'The updated endpoint responded. Its restart status could not be saved.' -Source 'Ports'
        }
        Update-PortEndpoints
        Update-PortValidation
        return
    }
}
$portRestart.Add_Click({
    if ($portRestartMenu.Visible) { $portRestartMenu.ToggleFor($portRestart); return }
    foreach ($old in @($portRestartMenu.Items)) { $old.Dispose() }
    $seen=@{}
    foreach ($entry in $portNames) {
        if (!$script:portPending.ContainsKey($entry[0])) { continue }
        $selection=$toolInventoryCards | Where-Object { $_.Component.id -eq $entry[3] } | Select-Object -First 1
        if (!$selection -or !$selection.Target) { continue }
        $task=[string]$selection.Target.ServiceTaskName
        if ($selection.Target.ManagedOpenWebUI) { $task='OpenWebUI' }
        if (!$task -or $seen[$task]) { continue }
        $seen[$task]=$true
        $item=$portRestartMenu.Items.Add($(if ($task -like 'AI Station Native Core*') { 'Restart core' } elseif ($task -like 'AI Station Native Retrieval*') { 'Restart retrieval' } else { 'Restart ' + $entry[1] }))
        $item.ForeColor=$theme.Ink; $item.Tag=$selection
        $item.Add_Click({ param($sender,$e) try { Restart-SelectedTool $sender.Tag } catch { Show-Error $_.Exception.Message } })
    }
    if (!$portRestartMenu.Items.Count) { $entry=$portRestartMenu.Items.Add('Restart the affected tool from Tools'); $entry.Enabled=$false }
    $portRestartMenu.ToggleFor($portRestart)
})
$form.Add_FormClosed({ $profileMenu.Dispose(); $portRestartMenu.Dispose() })
$profileApply.Add_Click({
    try {
        $ports = Read-PortFields
        Update-PortValidation
        if ($script:portValidationErrors.Count) { return }
        if (Get-Command Save-AIStationNativePorts -ErrorAction SilentlyContinue) {
            $flat = [ordered]@{ api = $ports.Api; llama = $ports.Llama; asr = $ports.Asr; comfyui = $ports.ComfyUI; n8n = $ports.N8n; voice = $ports.Voice; embedding = $ports.Embedding; reranker = $ports.Reranker; pilot = $ports.Pilot }
            $null = Save-AIStationNativePorts -InstallRoot $InstallRoot -Ports $flat
            foreach ($key in $ports.Keys) {
                if ($script:effectivePorts[$key] -eq $ports[$key]) { continue }
                if ($script:portPending.ContainsKey($key)) {
                    if ($script:portPending[$key] -eq $ports[$key]) { $script:portPending.Remove($key) }
                } else { $script:portPending[$key]=[int]$script:effectivePorts[$key] }
            }
            $script:effectivePorts = [ordered]@{ Api=$ports.Api; Llama=$ports.Llama; Asr=$ports.Asr; ComfyUI=$ports.ComfyUI; N8n=$ports.N8n; Voice=$ports.Voice; Embedding=$ports.Embedding; Reranker=$ports.Reranker; Pilot=$ports.Pilot }
            Write-JsonAtomic $portPendingPath $script:portPending
            Update-PortEndpoints
            Update-PortValidation
            Refresh-Components
            Set-StationFeedback 'Port configuration saved. Restart the affected services to use it.' -Source 'Ports'
        } elseif (Test-Path -LiteralPath $runtimeProfilePath -PathType Leaf) {
            # Compatibility fallback for a checkout before native/Ports.ps1.
            $runtime = Get-Content -LiteralPath $runtimeProfilePath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($key in @('Api','Llama','Asr','Voice')) { $runtime | Add-Member -NotePropertyName ($key + 'Port') -NotePropertyValue ([int]$ports[$key]) -Force }
            Write-JsonAtomic $runtimeProfilePath $runtime
            foreach ($key in $portInputs.Keys) { $script:portBaseline[$key] = [int]$ports[$key] }
            Update-PortValidation
            Show-Info 'Runtime profile updated atomically. Restart the core for new ports to take effect.'
        } else { throw 'The shared port helper is missing and no configured runtime profile exists.' }
    } catch { Show-Error $_.Exception.Message }
})

# Guides workspace
. (Join-Path $PSScriptRoot 'native/GuideWorkspace.ps1')

. (Join-Path $PSScriptRoot 'native/StationHeader.ps1')
. (Join-Path $PSScriptRoot 'native/StationAbout.ps1')

if ($OpenComponent) {
    $selection = @($componentCards.Controls | ForEach-Object Tag | Where-Object { $_.Component.id -eq $OpenComponent }) | Select-Object -First 1
    if ($selection -and $selection.Target) {
        if (Test-ToolReady $selection.Target.HealthUrl) {
            Start-Process -FilePath $selection.Target.WebUrl
            $form.Dispose()
            return
        }
        Select-ComponentCard $selection
        $form.Add_Shown({ Open-SelectedComponent })
    }
}
$form.Add_KeyDown({
    param($sender,$eventArgs)
    $page = -1
    if ($eventArgs.KeyCode -eq [Windows.Forms.Keys]::F1) { $page = 3 }
    elseif ($eventArgs.Control -and $eventArgs.KeyCode -ge [Windows.Forms.Keys]::D1 -and $eventArgs.KeyCode -le [Windows.Forms.Keys]::D4) {
        $page = [int]$eventArgs.KeyCode - [int][Windows.Forms.Keys]::D1
    }
    if ($page -ge 0) {
        Show-WorkspaceView $views[$page]
        [void]$views[$page].Button.Focus()
        $eventArgs.SuppressKeyPress = $true
        return
    }
    if ($eventArgs.Control -and $eventArgs.KeyCode -eq [Windows.Forms.Keys]::F) {
        $searchField = switch ($script:currentWorkspace) {
            'Tools' { $toolSearch }
            'Models' { if ($hubQuery.Visible) { $hubQuery } else { $localFilter } }
            'Guides' { $guideSearch }
        }
        if ($searchField -and $searchField.Focus()) { $eventArgs.SuppressKeyPress = $true }
    }
})
if ($StartupCheck) {
    # Construct the actual WinForms controls before reporting a successful update.
    $form.PerformLayout()
    [pscustomobject]@{ok=$true; manifestPresent=$manifest.Present; version=$AppVersion} | ConvertTo-Json -Compress
} else { [void]$form.ShowDialog() }
$toolTips.Dispose()
$form.Dispose()
foreach ($fontPath in $stationFonts) { $null = [AIStation.WindowsTaskbar]::RemoveFontResourceEx($fontPath,0x10,[IntPtr]::Zero) }
$privateFonts.Dispose()
