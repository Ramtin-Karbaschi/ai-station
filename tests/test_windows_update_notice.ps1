$ErrorActionPreference = 'Stop'
$path = Join-Path $PSScriptRoot '../install/windows/Update-AIStationWindows.ps1'
$tokens = $errors = $null
$source = [Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
if ($errors) { throw $errors[0] }

# Use the production helpers while substituting a deterministic release service.
foreach ($name in @('Assert-NotReparse','Convert-Version','Get-PublishedRelease','Get-WindowsReleaseAsset','Get-UpdateNotice','Save-UpdateJson')) {
    $definition = $source.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $false)
    . ([scriptblock]::Create($definition.Extent.Text))
}

function Assert-Equal($Actual,$Expected,[string]$Reason) {
    if ($Actual -ne $Expected) { throw "$Reason Expected '$Expected', got '$Actual'." }
}

$latestReleaseApi = 'https://api.github.com/repos/Ramtin-Karbaschi/ai-station/releases/latest'
function Invoke-WebRequest {
    param([switch]$UseBasicParsing, $Uri, $Headers, $UserAgent, $MaximumRedirection, $TimeoutSec)
    Assert-Equal $Uri $latestReleaseApi 'Request only the canonical release endpoint.'
    Assert-Equal $Headers['If-None-Match'] '"unchanged"' 'Forward If-None-Match.'
    [pscustomobject]@{ StatusCode=304; Content='' }
}
Assert-Equal (Get-PublishedRelease '"unchanged"').Unchanged $true 'PowerShell may return a 304 without throwing.'
Remove-Item -LiteralPath Function:\Invoke-WebRequest

$repo = 'Ramtin-Karbaschi/ai-station'
$maxSetupBytes = 500MB
$assetName = 'AIStation-Setup.exe'
$CurrentVersion = '0.1.0'
$release = [pscustomobject]@{
    tag_name='v0.2.0'; draft=$false; prerelease=$false
    assets=@([pscustomobject]@{
        name=$assetName; size=20000; state='uploaded'; digest=('sha256:' + 'a' * 64)
        browser_download_url="https://github.com/$repo/releases/download/v0.2.0/$assetName"
    })
}
$script:Calls = 0
$script:LastETag = ''
$script:Unchanged = $false
function Get-PublishedRelease([string]$ETag) {
    $script:Calls++
    $script:LastETag = $ETag
    if ($script:Unchanged) { return @{Unchanged=$true} }
    @{Release=$release; ETag='W/"release-1"'}
}

$root = [IO.Path]::Combine([IO.Path]::GetTempPath(), "ai-station-notice-$([guid]::NewGuid().ToString('N'))")
[void][IO.Directory]::CreateDirectory($root)
$noticePath = Join-Path $root 'notice.json'
try {
    $notice = Get-UpdateNotice $noticePath
    Assert-Equal $notice.status 'available' 'A verified newer stable asset must be offered.'
    Assert-Equal $notice.version '0.2.0' 'Use the published version.'
    Save-UpdateJson ($notice | ConvertTo-Json -Compress) $noticePath

    $UseCache = $true
    $cached = Get-UpdateNotice $noticePath
    Assert-Equal $cached.status 'available' 'The cached notice should survive app restart.'
    Assert-Equal $script:Calls 1 'A current cache must avoid a network request.'
    $cached.checkedAt = $cached.checkedAt - 86401
    Save-UpdateJson ($cached | ConvertTo-Json -Compress) $noticePath

    $script:Unchanged = $true
    $revalidated = Get-UpdateNotice $noticePath
    Assert-Equal $script:LastETag 'W/"release-1"' 'Revalidation must send the saved ETag.'
    Assert-Equal $revalidated.status 'available' 'A 304 retains the known release.'
    Assert-Equal ($revalidated.checkedAt -gt $cached.checkedAt) $true 'A successful revalidation refreshes the cache.'

    $UseCache = $false
    $script:Unchanged = $false
    $release.prerelease = $true
    Assert-Equal (Get-UpdateNotice $noticePath).status 'unavailable' 'Prereleases must not be offered.'
    $release.prerelease = $false
    $CurrentVersion = '0.2.0'
    Assert-Equal (Get-UpdateNotice $noticePath).status 'current' 'Never offer the installed release.'
    Assert-Equal $script:LastETag '' 'Discard cache information for a different installed version.'
    $CurrentVersion = '0.1.0'
    $release.assets[0].browser_download_url = 'https://example.invalid/AIStation-Setup.exe'
    Assert-Equal (Get-UpdateNotice $noticePath).status 'unavailable' 'Reject an installer from outside the release repository.'
    $aboutFile = Join-Path $PSScriptRoot '../install/windows/native/StationAbout.ps1'
    $about = [Management.Automation.Language.Parser]::ParseFile($aboutFile,[ref]$tokens,[ref]$errors)
    if ($errors) { throw $errors[0] }
    $actionDefinition = $about.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq 'Start-StationAboutAction'
    }, $false)
    . ([scriptblock]::Create($actionDefinition.Extent.Text))
    function Start-StationUpdateJob([string[]]$Arguments) { @{ Action=$Arguments[-1] } }
    $componentLifecycle = @{ Job=@{Action='Inventory'} }
    $stationPower = @{ Job=@{Action='Status'} }
    $modelBrowser = @{ Job=$null }
    $theme = @{ Alert='alert'; Secondary='secondary' }
    $timer = [pscustomobject]@{ Started=$false }
    $timer | Add-Member -MemberType ScriptMethod -Name Start -Value { $this.Started = $true }
    $view = @{
        Job=$null; Action=''; Timer=$timer
        Status=[pscustomobject]@{Text=''; ForeColor=''}
    }
    foreach ($button in @('Check','Install','CheckAgain','Close')) {
        $view[$button] = [pscustomobject]@{Enabled=$true}
    }
    Start-StationAboutAction $view 'Prepare'
    Assert-Equal $view.Job.Action 'Prepare' 'A read-only inventory must not block the sidebar update.'
    Assert-Equal $timer.Started $true 'The download job must be monitored.'
    $view.Job = $null
    $componentLifecycle.Job.Action = 'Install'
    Start-StationAboutAction $view 'Prepare'
    Assert-Equal ([bool]$view.Job) $false 'Wait for an active tool installation before updating.'

    Write-Output 'Windows update notice fixture passed'
} finally {
    if ([IO.File]::Exists($noticePath)) { [IO.File]::Delete($noticePath) }
    [IO.Directory]::Delete($root)
}
