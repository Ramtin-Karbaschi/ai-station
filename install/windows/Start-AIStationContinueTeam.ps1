#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [ValidateSet('Inspect','Launch')][string]$Action = 'Inspect',
    [string]$WorkspaceRoot,
    [string]$LeadModel,
    [string]$PlannerModel,
    [string]$ImplementerModel,
    [switch]$PrepareOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
. (Join-Path $PSScriptRoot 'native/Packages.ps1')
. (Join-Path $PSScriptRoot 'native/Ports.ps1')

function Write-TeamJson($Value) { $Value | ConvertTo-Json -Compress -Depth 9 }
function Read-TeamRoutes([string]$Root) {
    $receipt = Join-Path $Root 'state/windows/chat-servers.json'
    if (!(Test-Path -LiteralPath $receipt -PathType Leaf)) { throw 'Start the AI Station Core service first.' }
    $live = Get-Content -LiteralPath $receipt -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($live.routerPort -and !$live.routerPreset) { throw 'Select Parallel serving in Models and restart Core before opening a Continue team.' }
    if (!$live.chatRoutes -or [int]$live.gatewayPort -lt 1024 -or [int]$live.gatewayPort -gt 65535) {
        throw 'Restart Core to publish the current chat models and request slots.'
    }
    $stored = (Get-Content -LiteralPath (Join-Path $Root 'state/windows/api-key.dpapi') -Raw).Trim() | ConvertTo-SecureString
    $key = [pscredential]::new('ai-station',$stored).GetNetworkCredential().Password
    $hostUrl = "http://127.0.0.1:$([int]$live.gatewayPort)/v1/models"
    $models = Invoke-RestMethod $hostUrl -Headers @{Authorization="Bearer $key"} -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 6
    foreach ($route in $live.chatRoutes) {
        if ($route.alias -cmatch '^[a-zA-Z0-9_.-]+$' -and [string]$route.alias -cin @($models.data.id) -and
            [int]$route.slots -in 1..3 -and [int]$route.port -ge 1024 -and [int]$route.port -le 65535) {
            $route | Add-Member -NotePropertyName singleResident -NotePropertyValue ([bool]$live.routerPort) -Force
            $route
        }
    }
}

try {
    $root = [IO.Path]::GetFullPath($InstallRoot)
    if ($root -notmatch '^[a-zA-Z]:[\\/]') { throw 'AI Station requires a local Windows install folder.' }
    $routes = @(Read-TeamRoutes $root)
    if (!$routes.Count) { throw 'There are no ready chat models on the local gateway.' }
    if ($Action -eq 'Inspect') {
        Write-TeamJson @{ok=$true; routes=$routes}
        exit 0
    }
    if (!$WorkspaceRoot) { throw 'Choose a local project folder.' }
    $project = Get-Item -LiteralPath $WorkspaceRoot
    if (!$project.PSIsContainer -or $project.FullName -notmatch '^[a-zA-Z]:[\\/]') { throw 'Choose a local project folder.' }
    $roles = @(
        @{id='lead'; label='Lead'; alias=$LeadModel; file='decisions.md';
            brief='Set the acceptance criteria and make the project decisions. Read plan.md and implementation.md. Record decisions and approvals in decisions.md. Use Chat or Plan mode for source analysis. Leave project source edits to the Implementer.'},
        @{id='planner'; label='Planner'; alias=$PlannerModel; file='plan.md';
            brief='Read decisions.md and implementation.md. Write an actionable plan with file ownership, dependencies, and tests in plan.md. Surface unresolved decisions to the Lead. Leave project source edits to the Implementer.'},
        @{id='implementer'; label='Implementer'; alias=$ImplementerModel; file='implementation.md';
            brief='Read decisions.md and plan.md before changing project source. Implement approved tasks and run their tests. Record results, changed files, and blockers in implementation.md. Ask the Lead to resolve conflicts or unapproved scope changes.'}
    )
    $requests = @{}
    foreach ($role in $roles) {
        $route = $routes | Where-Object { $_.alias -ceq $role.alias } | Select-Object -First 1
        if (!$route) { throw "Select a ready chat model for the $($role.label)." }
        $requests[$route.server] = 1 + [int]$requests[$route.server]
        if ($requests[$route.server] -gt $route.slots) {
            throw "$($route.alias) has $($route.slots) request slot(s) but the team needs $($requests[$route.server]). Set more slots in the model's File details and restart Core."
        }
    }
    if ($routes[0].singleResident -and $requests.Count -gt 1) {
        throw 'For simultaneous requests to different models, use Parallel serving in Models and restart Core.'
    }
    $codeCli = Find-AIStationVSCode
    if (!$codeCli) { throw 'Install Windows VS Code and Continue from Tools first.' }
    $code = Join-Path (Split-Path -Parent (Split-Path -Parent $codeCli)) 'Code.exe'
    if (!(Test-Path -LiteralPath $code -PathType Leaf)) { throw 'The Windows VS Code executable could not be found.' }
    $extensions = if ($env:VSCODE_EXTENSIONS) { $env:VSCODE_EXTENSIONS } else { Join-Path $env:USERPROFILE '.vscode/extensions' }
    if (!(Test-Path -LiteralPath $extensions -PathType Container)) { throw 'The shared VS Code extensions folder is missing.' }
    $extensions = (Get-Item -LiteralPath $extensions).FullName
    $config = Join-Path $PSScriptRoot 'Configure-AIStationNativeContinue.ps1'
    $group = Join-Path $root "state/windows/continue-teams/$([guid]::NewGuid().ToString('N'))"
    $handoff = Join-Path $group 'handoff'
    [void][IO.Directory]::CreateDirectory($handoff)
    $encoding = [Text.UTF8Encoding]::new($false)
    $readme = @(
        '# Team handoff', '',
        'Use these files to share decisions and progress across the three Continue windows.',
        'Lead owns decisions.md. Planner owns plan.md. Implementer owns implementation.md and project source edits.',
        'Attach the latest handoff files to Continue when sending a follow-up that depends on a decision or a change.'
    ) -join "`r`n"
    [IO.File]::WriteAllText((Join-Path $handoff 'README.md'),$readme,$encoding)
    $sessions = @(foreach ($role in $roles) {
        $directory = Join-Path $group $role.id
        $continue = Join-Path $directory 'continue'
        $userData = Join-Path $directory 'vscode'
        [void][IO.Directory]::CreateDirectory($continue)
        $userSettings = Join-Path $userData 'User'
        [void][IO.Directory]::CreateDirectory($userSettings)
        $localSettings = @{
            'telemetry.telemetryLevel'='off'
            'extensions.autoUpdate'=$false
            'extensions.autoCheckUpdates'=$false
            'workbench.startupEditor'='none'
        }
        [IO.File]::WriteAllText((Join-Path $userSettings 'settings.json'),($localSettings | ConvertTo-Json),$encoding)
        $file = Join-Path $handoff $role.file
        [IO.File]::WriteAllText($file,"# $($role.label)`r`n",$encoding)
        $workspace = Join-Path $directory "$($role.label).code-workspace"
        $settings = @{
            folders=@(@{name='Project';path=$project.FullName},@{name='Team handoff';path=$handoff})
            settings=@{'window.title'="AI Station | $($role.label) | $($project.Name)"}
            extensions=@{recommendations=@('continue.continue')}
        }
        [IO.File]::WriteAllText($workspace,($settings | ConvertTo-Json -Depth 8),$encoding)
        $brief = "Your role is $($role.label). $($role.brief) The Team handoff folder is shared by the Windows team. Reply in the user's chosen language."
        $null = & $config -InstallRoot $root -Apply -ConfigRoot $continue -ModelAlias $role.alias -RoleBrief $brief
        [pscustomobject]@{role=$role.label; alias=$role.alias; workspace=$workspace; configRoot=$continue; userData=$userData}
    })
    if (!$PrepareOnly) {
        $installed = @(& $codeCli --list-extensions --extensions-dir $extensions)
        if ($LASTEXITCODE -ne 0 -or 'continue.continue' -notin $installed) { throw 'The shared VS Code extensions must include Continue.' }
        $disabled = @(foreach ($extension in $installed) {
            if ($extension -match '^[a-zA-Z0-9_-]+\.[a-zA-Z0-9_.-]+$' -and $extension -ne 'continue.continue') { "--disable-extension $extension" }
        }) -join ' '
        $oldContinueHome = $env:CONTINUE_GLOBAL_DIR
        $oldGatewayToken = $env:AI_STATION_API_KEY
        try {
            $env:AI_STATION_API_KEY = $null
            foreach ($session in $sessions) {
                $sharedData = Join-Path (Split-Path -Parent $session.userData) 'vscode-shared'
                $env:CONTINUE_GLOBAL_DIR = $session.configRoot
                $arguments = "--new-window --user-data-dir `"$($session.userData)`" --shared-data-dir=`"$sharedData`" --extensions-dir `"$extensions`" $disabled `"$($session.workspace)`""
                Start-Process -FilePath $code -ArgumentList $arguments -WorkingDirectory $project.FullName -WindowStyle Normal
            }
        } finally {
            $env:CONTINUE_GLOBAL_DIR = $oldContinueHome
            $env:AI_STATION_API_KEY = $oldGatewayToken
        }
    }
    Write-TeamJson @{ok=$true; handoff=$handoff; sessions=$sessions; launched=!$PrepareOnly}
    exit 0
} catch {
    Write-TeamJson @{ok=$false; error=$_.Exception.Message}
    exit 2
}
