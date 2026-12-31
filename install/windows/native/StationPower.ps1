[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [Parameter(Mandatory)][ValidateSet('Start','Stop','Restart','Status','ConfigureHidden')][string]$Action
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TaskHost.ps1')

function Emit([object]$Value) { $Value | ConvertTo-Json -Depth 12 -Compress }
function Fail([string]$Message) { Emit ([pscustomobject]@{ ok=$false; action=$Action; error=$Message }); exit 2 }
function Get-TaskSuffix([string]$Root) {
    $defaultRoot = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'AIStation')).TrimEnd('\')
    if ($Root.TrimEnd('\') -eq $defaultRoot) { return '' }
    $hash = [Security.Cryptography.SHA256]::Create()
    try { return ' ' + ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Root.TrimEnd('\').ToLowerInvariant()))).Replace('-','').Substring(0,12)) }
    finally { $hash.Dispose() }
}
function Get-TaskInfo([object]$Spec, [string]$Root) {
    $name = $Spec.name
    $task = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
    if (!$task) {
        return [pscustomobject]@{ service=$Spec.service; taskName=$name; configured=$false; available=$Spec.available; owned=$false; state='Unconfigured'; spec=$Spec }
    }
    $defaultRoot = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'AIStation')).TrimEnd('\')
    $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [string]$task.Principal.UserId
    $allowedOwners = @($currentIdentity.Name,($currentIdentity.Name -split '\\')[-1],$currentIdentity.User.Value)
    $owned = $task.Description -cin @($Spec.description) -and $principal -in $allowedOwners -and @($task.Actions).Count -eq 1
    if ($owned) {
        $entry = Get-AIStationTaskTarget $task.Actions[0] $Root
        $arguments = [string]$entry.Arguments
        $allowedShells = @(
            (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe')
            (Join-Path $env:ProgramFiles 'PowerShell/7/pwsh.exe')
        )
        $fileArg = '-File "' + $Spec.script + '"'
        $rootArg = '-InstallRoot "' + $Root + '"'
        $usesRoot = $arguments.Contains($rootArg) -or ($Root.TrimEnd('\') -eq $defaultRoot -and $arguments -notmatch '(?i)(?:^| )-InstallRoot(?: |$)')
        $usesAction = !$Spec.action -or $arguments -match ('(?:^| )-Action ' + [regex]::Escape($Spec.action) + '(?: |$)')
        if ($Spec.service -in @('Voice','Retrieval') -and $arguments -notmatch '(?i)(?:^| )-Action(?: |$)') { $usesAction = $true }
        $usesService = $Spec.service -notin @('Core','Media') -or $arguments -match ('(?:^| )-Service ' + $Spec.service + '(?: |$)')
        $owned = $entry -and $entry.Execute -in $allowedShells -and $arguments.Contains($fileArg) -and $usesRoot -and $usesAction -and $usesService
    }
    [pscustomobject]@{service=$Spec.service; taskName=$name; configured=$true; available=$Spec.available; owned=$owned; state=[string]$task.State; task=$task; spec=$Spec}
}
function Assert-Installed([string]$Root, [string]$Script) {
    if (![IO.Path]::IsPathRooted($Root)) { throw 'InstallRoot must be absolute.' }
    $Root = [IO.Path]::GetFullPath($Root)
    if (!(Test-Path -LiteralPath $Script -PathType Leaf)) { throw 'Start-AIStationWindows.ps1 is not installed.' }
    $suffix = Get-TaskSuffix $Root
    $specs = @(
        [pscustomobject]@{name="AI Station Native Core$suffix";service='Core';script=$Script;action='Run';available=$true;description='Managed by AI Station Windows native launcher'}
        [pscustomobject]@{name="AI Station Native Media$suffix";service='Media';script=$Script;action='Run';available=$true;description='Managed by AI Station Windows native launcher'}
    )
    $voiceScript = Join-Path $Root 'install\windows\Start-AIStationNativeVoice.ps1'
    $voiceAvailable = (Test-Path -LiteralPath $voiceScript -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $Root 'runtime/piper/Scripts/python.exe') -PathType Leaf)
    $specs += [pscustomobject]@{
        name="AI Station Native Voice$suffix";service='Voice';script=$voiceScript;action='Start';available=$voiceAvailable
        description=@('Managed by AI Station Windows native launcher','AI Station Windows service migration')
    }
    $n8nScript = Join-Path $Root 'install\windows\Start-AIStationNativeN8n.ps1'
    $n8nAvailable = (Test-Path -LiteralPath $n8nScript -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $Root 'n8n/package/node_modules/n8n/bin/n8n') -PathType Leaf)
    $specs += [pscustomobject]@{
        name="AI Station Native Workflows$suffix";service='Workflows';script=$n8nScript;action='Start'
        available=$n8nAvailable;description='AI Station Windows service migration'
    }
    if (!$suffix) {
        $optional = @(
            @{name='Retrieval';service='Retrieval';file='install/windows/Start-AIStationNativeRetrieval.ps1';action='Start';required='runtime/llama-cpp/llama-server.exe'}
            @{name='Desktop Pilot';service='DesktopPilot';file='migration/native-data-restore/Start-WindowsDesktopPilot.ps1';action='';required='migration/native-data-restore/native-pilot-data/migration-receipt.json'}
        )
        foreach ($candidate in $optional) {
            $candidateScript = (Join-Path $Root $candidate.file).Replace('/','\')
            $available = (Test-Path -LiteralPath $candidateScript -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $Root $candidate.required) -PathType Leaf)
            $specs += [pscustomobject]@{name="AI Station Native $($candidate.name)";service=$candidate.service;script=$candidateScript;action=$candidate.action;available=$available;description='AI Station Windows service migration'}
        }
    }
    $items = @($specs | ForEach-Object { Get-TaskInfo $_ $Root })
    $webScript = Join-Path $Root 'install/windows/Start-AIStationNativeOpenWebUI.ps1'
    if ((Test-Path -LiteralPath $webScript -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $Root 'runtime/open-webui/Scripts/open-webui.exe') -PathType Leaf)) {
        $web = & $webScript -Action Status -InstallRoot $Root -SkipHealth | ConvertFrom-Json
        $items += [pscustomobject]@{
            service='OpenWebUI'; taskName=$null; configured=$true; available=$true; owned=$true
            state=$(if ($web.running) {'Running'} else {'Ready'}); spec=@{script=$webScript}
        }
    }
    foreach ($item in $items) {
        if ($item.configured -and !$item.owned) {
            if ($item.service -in @('Core','Media')) { throw "Refusing to control task $($item.taskName): it is not an AI Station-owned task." }
            $item | Add-Member -NotePropertyName excluded -NotePropertyValue $true -Force
        }
    }
    [pscustomobject]@{ root=$Root; script=$Script; items=$items }
}
function Get-Status([object]$Context) {
    $components = @($Context.items | ForEach-Object {
        [pscustomobject]@{ service=$_.service; taskName=$_.taskName; configured=$_.configured; available=$_.available; owned=$_.owned; excluded=[bool]$_.excluded; taskState=$_.state; running=($_.owned -and $_.state -eq 'Running') }
    })
    $runningCount = @($components | Where-Object running).Count
    $ownedCount = @($components | Where-Object owned).Count
    $excludedCount = @($components | Where-Object excluded).Count
    $core = $components | Where-Object service -eq 'Core'
    $media = $components | Where-Object service -eq 'Media'
    $suite = if ($core.running) { 'Running' } elseif ($runningCount) { 'Partial' } elseif ($ownedCount) { 'Stopped' } else { 'Unconfigured' }
    [pscustomobject]@{
        ok=$true; action='Status'; installRoot=$Context.root; suiteState=$suite
        ownedCount=$ownedCount; runningCount=$runningCount; excludedCount=$excludedCount
        components=$components; lazyMedia=(!$media.running)
    }
}
function Stop-ManagedTask($Item,[string]$Root) {
    if ($Item.service -eq 'OpenWebUI') {
        $null = & $Item.spec.script -Action Stop -InstallRoot $Root
        return
    }
    if ($Item.service -in @('Core','Media')) {
        $null = & $Item.spec.script -Action Stop -Service $Item.service -InstallRoot $Root
    } elseif ($Item.service -eq 'Retrieval') {
        $null = & $Item.spec.script -Action Stop -InstallRoot $Root
    } else {
        Stop-ScheduledTask -InputObject $Item.task
    }
    if (!(Wait-Task $Item 'Ready' 10)) {
        Stop-ScheduledTask -InputObject $Item.task
        if (!(Wait-Task $Item 'Ready' 5)) { throw "The $($Item.service) task did not stop." }
    }
}
function Wait-Task([object]$Info, [string]$Desired, [int]$Seconds = 15) {
    $until = [DateTime]::UtcNow.AddSeconds($Seconds)
    while ([DateTime]::UtcNow -lt $until) {
        $task = Get-ScheduledTask -TaskName $Info.taskName -TaskPath '\' -ErrorAction SilentlyContinue
        if (!$task -or [string]$task.State -eq $Desired) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Set-HiddenStationTasks($Context) {
    $root = $Context.root
    $launcher = Join-Path $root 'install/windows/AIStationLauncher.exe'
    $tasks = @($Context.items | Where-Object { $_.owned -and $_.task } | ForEach-Object task)
    if (!(Get-TaskSuffix $root)) {
        $bridge = Get-ScheduledTask -TaskPath '\' -TaskName 'AI Station Native Private Bridge' -ErrorAction SilentlyContinue
        $user = [Security.Principal.WindowsIdentity]::GetCurrent()
        if ($bridge -and $bridge.Description -ceq 'AI Station Windows service migration' -and
            $bridge.Principal.UserId -in @($user.Name,($user.Name -split '\\')[-1],$user.User.Value) -and
            @($bridge.Actions).Count -eq 1) {
            $entry = Get-AIStationTaskTarget $bridge.Actions[0] $root
            $pythonRoot = (Join-Path $root 'runtime/python') + '\'
            if ($entry.Execute -and $entry.Execute.StartsWith($pythonRoot,[StringComparison]::OrdinalIgnoreCase) -and
                [IO.Path]::GetFileName($entry.Execute) -ieq 'python.exe' -and $entry.Arguments -match '\bapp\.job_agent\.n8n_bridge\b') {
                $tasks += $bridge
            }
        }
    }
    foreach ($task in $tasks) {
        $entry = $task.Actions[0]
        if ($entry.Execute -ieq $launcher) { continue }
        $newAction = New-AIStationTaskAction $root $entry.Execute $entry.Arguments $entry.WorkingDirectory
        Set-ScheduledTask -TaskPath $task.TaskPath -TaskName $task.TaskName -Action $newAction | Out-Null
        $task.TaskName
    }
}

try {
    $root = [IO.Path]::GetFullPath($InstallRoot)
    $script = Join-Path $root 'install\windows\Start-AIStationWindows.ps1'
    $script = [IO.Path]::GetFullPath($script)
    $context = Assert-Installed $root $script
    if ($Action -eq 'Status') { Emit (Get-Status $context); exit 0 }
    if ($Action -eq 'ConfigureHidden') {
        Emit ([pscustomobject]@{ok=$true;action=$Action;updated=@(Set-HiddenStationTasks $context)})
        exit 0
    }
    $before = @(Get-Status $context).components
    $events = @()
    if ($Action -in @('Stop','Restart')) {
        for ($i=$context.items.Count-1; $i -ge 0; $i--) {
            $item = $context.items[$i]
            if ($item.owned -and $item.state -eq 'Running') {
                Stop-ManagedTask $item $root
                $events += [pscustomobject]@{service=$item.service; stopped=$true}
            }
        }
        if ($Action -eq 'Restart') { $context = Assert-Installed $root $script }
    }
    if ($Action -in @('Start','Restart')) {
        $ordered = @($context.items | Sort-Object @{Expression={switch($_.service){'Core'{0};'Workflows'{1};'Voice'{2};'Retrieval'{3};'DesktopPilot'{4};'OpenWebUI'{5};'Media'{6};default{9}}}})
        foreach ($item in $ordered) {
            $wasRunning = @($before | Where-Object service -eq $item.service)[0].running
            $shouldStart = if ($Action -eq 'Start') { $item.service -eq 'Core' -or ($item.service -ne 'Media' -and $item.available) } else { $item.service -eq 'Core' -or $wasRunning }
            if ($item.owned -and $item.available -and $shouldStart -and $item.state -ne 'Running') {
                if ($item.service -eq 'OpenWebUI') {
                    if ($Action -eq 'Start' -and ($context.items | Where-Object { $_.service -eq 'DesktopPilot' -and $_.owned -and $_.available -and $_.state -ne 'Disabled' })) { continue }
                    $null = & $item.spec.script -Action Start -InstallRoot $root
                } else { Start-ScheduledTask -InputObject $item.task }
                $events += [pscustomobject]@{service=$item.service; started=$true}
            }
        }
    }
    $afterContext = Assert-Installed $root $script
    $status = Get-Status $afterContext
    Emit ([pscustomobject]@{ok=$true; action=$Action; installRoot=$root; completed=$true; operationId=([guid]::NewGuid().ToString('N')); events=$events; status=$status; note=$(if($Action -eq 'Start'){'Always-on services requested; Media starts on demand.'}else{$null})})
} catch { Fail $_.Exception.Message }
