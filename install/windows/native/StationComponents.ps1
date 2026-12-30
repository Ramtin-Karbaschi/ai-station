[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][ValidateSet('Inventory','Install','Remove')][string]$Action,
    [string]$ComponentId,
    [switch]$StopIfRunning
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
. (Join-Path $PSScriptRoot 'Plan.ps1')

function Read-ComponentJson([string]$Path) {
    if (Test-Path -LiteralPath $Path -PathType Leaf) { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
}

function Save-ComponentReceipt($Receipt) {
    $parent = Split-Path -Parent $receiptPath
    [void][IO.Directory]::CreateDirectory($parent)
    $tmp = "$receiptPath.$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        $Receipt | Add-Member -NotePropertyName generated_at_utc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
        $ids = @($Receipt.components | Where-Object status -eq 'installed' | ForEach-Object id)
        $Receipt | Add-Member -NotePropertyName installed_components -NotePropertyValue $ids -Force
        [IO.File]::WriteAllText($tmp,($Receipt | ConvertTo-Json -Depth 14),[Text.UTF8Encoding]::new($false))
        if (Test-Path -LiteralPath $receiptPath) { [IO.File]::Replace($tmp,$receiptPath,[NullString]::Value) }
        else { [IO.File]::Move($tmp,$receiptPath) }
    } finally { if (Test-Path -LiteralPath $tmp) { [IO.File]::Delete($tmp) } }
}

function New-ComponentEntry([string]$Id,[string]$Name,[string]$Description) {
    [pscustomobject]@{id=$Id; name=$Name; description=$Description}
}

function Get-ComponentStatuses {
    $saved = Read-ComponentJson $receiptPath
    $existing = @{}
    foreach ($row in $saved.components) { if ($row.id) { $existing[$row.id]=$row } }
    if (!$existing['voice'] -and $existing['piper']) { $existing['voice'] = $existing['piper'] }
    $profile = Read-ComponentJson (Join-Path $root 'state/windows/profile.json')
    $codePath = @(
        (Join-Path $env:ProgramFiles 'Microsoft VS Code/Code.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs/Microsoft VS Code/Code.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    $extensionsRoot = Join-Path $env:USERPROFILE '.vscode/extensions'
    $extensionIndex = Join-Path $extensionsRoot 'extensions.json'
    $hasContinue = if (Test-Path -LiteralPath $extensionIndex -PathType Leaf) {
        @(Read-ComponentJson $extensionIndex | Where-Object { $_.identifier.id -eq 'continue.continue' }).Count -gt 0
    } else {
        @(Get-ChildItem -LiteralPath $extensionsRoot -Filter 'continue.continue-*' -Directory -ErrorAction SilentlyContinue |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'package.json') -PathType Leaf }).Count -gt 0
    }
    $known = @{}
    foreach ($entry in $catalog) {
        if (!$entry.deferredReason) { $known[$entry.id]=$entry }
    }
    $known.Remove('piper')
    $known.Remove('rag')
    $known['voice']=New-ComponentEntry 'voice' 'Piper voice' 'Local text-to-speech service for Persian and English.'
    $known['voice'] | Add-Member -NotePropertyName dependsOn -NotePropertyValue @('ffmpeg')
    $known['embedding']=New-ComponentEntry 'embedding' 'Embeddings' 'Local embedding service for retrieval.'
    $known['reranker']=New-ComponentEntry 'reranker' 'Reranker' 'Local document reranking service.'
    $migratedWebUI = Join-Path $root 'migration/native-data-restore/openwebui-0.13.5'
    $checks = @{
        'llama-cpp'='runtime/llama-cpp/llama-server.exe'; 'litellm'='runtime/litellm/Scripts/litellm.exe'
        'comfyui'='runtime/comfyui/python_embeded/python.exe'; 'open-webui'='runtime/open-webui/Scripts/open-webui.exe'
        'training'='runtime/training/.ai-station-training'; 'n8n'='n8n/package/node_modules/n8n/bin/n8n'
        'ffmpeg'='runtime/ffmpeg/bin/ffmpeg.exe'; 'voice'='runtime/piper/Scripts/python.exe'
        'embedding'='models/embedding/qwen3-embedding-8b-q4_k_m.gguf'
        'reranker'='models/reranker/qwen3-reranker-4b-q6_k.gguf'
    }
    foreach ($id in $known.Keys) {
        $entry=$known[$id]; $prior=$existing[$id]
        $installed=$false; $owner='managed'; $path=$null
        if ($checks[$id]) {
            $path=Join-Path $root $checks[$id]
            $installed=Test-Path -LiteralPath $path -PathType Leaf
        }
        switch ($id) {
            'llama-cpp' {
                if ($profile.Backend -eq 'Vulkan') { $installed = $installed -and (Test-Path -LiteralPath (Join-Path $root 'runtime/llama-vulkan/llama-server.exe') -PathType Leaf) }
            }
            'training' { $installed = $installed -and (Test-Path -LiteralPath (Join-Path $root 'runtime/training/Scripts/python.exe') -PathType Leaf) }
            'comfyui' { $installed = $installed -and (Test-Path -LiteralPath (Join-Path $root 'runtime/comfyui/ComfyUI/main.py') -PathType Leaf) }
            { $_ -in @('comfyui-web','comfyui-desktop') } {
                $legacyWeb = $id -eq 'comfyui-web' -and !$prior -and [int]$saved.schema_version -lt 2 -and $existing.comfyui.status -eq 'installed'
                $installed = ($prior.status -eq 'installed' -or $legacyWeb) -and
                    (Test-Path -LiteralPath (Join-Path $root 'runtime/comfyui/ComfyUI/main.py') -PathType Leaf)
                if ($id -eq 'comfyui-desktop') {
                    $path = Join-Path $root 'install/windows/AIStationComfyHost.exe'
                    $installed = $installed -and (Test-Path -LiteralPath $path -PathType Leaf)
                }
            }
            'open-webui' {
                if (!$installed -and (Test-Path -LiteralPath (Join-Path $migratedWebUI 'Scripts/open-webui.exe') -PathType Leaf)) {
                    $installed=$true; $owner='migrated'; $path=Join-Path $migratedWebUI 'Scripts/open-webui.exe'
                }
            }
            'berd' {
                $path=Join-Path $env:LOCALAPPDATA 'Berd/Berd.exe'
                $installed=Test-Path -LiteralPath $path -PathType Leaf; $owner='external'
            }
            'tether' {
                $path=$prior.launch.path
                if (!$path) { $path=Join-Path $env:LOCALAPPDATA 'Programs/tether/tether.exe' }
                $installed=Test-Path -LiteralPath $path -PathType Leaf; $owner='external'
            }
            'vscode-continue' { $path=$codePath; $installed=[bool]$path -and $hasContinue; $owner='external' }
            'voice' {
                foreach ($file in @('fa.onnx','fa.onnx.json','en.onnx','en.onnx.json')) {
                    $installed = $installed -and (Test-Path -LiteralPath (Join-Path $root "models/voice/piper/$file") -PathType Leaf)
                }
            }
            'asr' {
                $installed=[bool]($profile.AsrModel -and $profile.AsrProjector -and
                    (Test-Path -LiteralPath $profile.AsrModel -PathType Leaf) -and (Test-Path -LiteralPath $profile.AsrProjector -PathType Leaf))
                $entry.name='Speech to text'
                $entry.description='Transcribe an audio file with the local Qwen speech engine.'
            }
        }
        $protected = $id -in @('llama-cpp','litellm','comfyui')
        $canInstall = $id -in @('llama-cpp','litellm','comfyui','comfyui-web','comfyui-desktop','n8n','training','ffmpeg','open-webui','tether','vscode-continue','berd','asr','voice')
        $uninstaller = if ($installed -and $owner -eq 'external') { Get-KnownUninstaller $id $path }
        $canRemove = $installed -and ($id -in @('training','ffmpeg','n8n','open-webui','comfyui-web','comfyui-desktop') -or $uninstaller)
        $description = if ($prior.description -and $id -ne 'asr') { $prior.description } else { $entry.description }
        $reason=''
        if (!$installed -and !$canInstall) {
            $reason = if ($entry.disabledReason) { $entry.disabledReason } else { 'Only the existing migrated installation is supported for this service.' }
        } elseif ($protected -and $installed) { $reason='Required runtime. Removing it would disable dependent tools.' }
        elseif ($prior.status -eq 'installed' -and !$installed) { $reason='A required package file is missing. Use Repair to recover the tool.' }
        elseif ($owner -eq 'external' -and $installed -and !$uninstaller) { $reason='A matching uninstaller could not be verified. Use Windows Installed apps for removal.' }
        $row = [pscustomobject]@{
            id=$id;name=$entry.name;description=$description;category=$entry.category
            required=$protected;protected=$protected;installed=$installed
            status=$(if ($installed) {'installed'} elseif ($canInstall -and $prior.status -eq 'installed') {'error'} elseif ($canInstall) {'not-installed'} else {'unavailable'})
            launch=$prior.launch;iconPath=$prior.iconPath;runtimePath=$path;ownership=$owner
            installSupported=$canInstall;removeSupported=$canRemove;reason=$reason;dependsOn=@($entry.dependsOn)
            quarantine=$prior.quarantine;originalPath=$prior.originalPath;uninstallKind=$uninstaller.kind
        }
        if (!$row.launch -and $installed -and $owner -eq 'external') { $row.launch=@{path=$path} }
        $row
    }
}

function Get-KnownUninstaller([string]$Id,[string]$Exe) {
    if (!$Exe -or !(Test-Path -LiteralPath $Exe -PathType Leaf)) { return }
    if ($Id -eq 'vscode-continue') {
        $cli=Join-Path (Split-Path -Parent $Exe) 'bin/code.cmd'
        if (Test-Path -LiteralPath $cli -PathType Leaf) { return @{kind='extension';path=$cli} }
        return
    }
    $spec = switch ($Id) {
        'berd' { @{name='Berd';publisher='block';file='uninstall.exe';arguments=@()} }
        'tether' { @{name='Open WebUI Tether';publisher='Open WebUI Inc.';file='Uninstall tether.exe';arguments=@('/currentuser')} }
        default { return }
    }
    $target = Join-Path (Split-Path -Parent $Exe) $spec.file
    if (!(Test-Path -LiteralPath $target -PathType Leaf)) { return }
    if ((Get-Item -LiteralPath $target -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
    $prefix = '"{0}"' -f $target
    $expectedCommand = $prefix
    if ($spec.arguments.Count) { $expectedCommand += ' ' + ($spec.arguments -join ' ') }
    foreach ($key in Get-ChildItem -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue) {
        $record = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
        if ($record.DisplayName -ceq $spec.name -and $record.Publisher -ceq $spec.publisher -and
            [string]$record.UninstallString -eq $expectedCommand) {
            return @{kind='vendor';path=$target;arguments=$spec.arguments}
        }
    }
}

function Get-ComponentInventory {
    [pscustomobject]@{ ok=$true; action='Inventory'; components=@(Get-ComponentStatuses) }
}

function Get-OwnedComponentTask($Item) {
    $name = switch ($Item.id) { 'n8n' {'AI Station Native Workflows'} 'open-webui' {'AI Station Native Desktop Pilot'} default {''} }
    if (!$name -or $Item.launch.taskName -cne $name) { return }
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue
    if (!$task) { return }
    $startFile = if ($Item.id -eq 'n8n') {'install\windows\Start-AIStationNativeN8n.ps1'} else {'migration\native-data-restore\Start-WindowsDesktopPilot.ps1'}
    $fileArg = '-File "' + (Join-Path $root $startFile) + '"'
    . (Join-Path $PSScriptRoot 'TaskHost.ps1')
    $target=Get-AIStationTaskTarget $task.Actions[0] $root
    if ($task.Description -cne 'AI Station Windows service migration' -or @($task.Actions).Count -ne 1 -or !$target -or
        [IO.Path]::GetFileName($target.Execute) -notin @('powershell.exe','pwsh.exe') -or
        !$target.Arguments.Contains($fileArg)) { throw "The $name task has an unexpected definition." }
    return $task
}

function Get-PackageLocation($Item) {
    switch ($Item.id) {
        'ffmpeg' { 'runtime/ffmpeg' }
        'training' { 'runtime/training' }
        'n8n' { 'n8n/package' }
        'open-webui' { if ($Item.ownership -eq 'migrated') {'migration/native-data-restore/openwebui-0.13.5'} else {'runtime/open-webui'} }
        default { throw 'This tool has no separately managed package.' }
    }
}

function Assert-ManagedComponentLocation([string]$Path) {
    $absolute=[IO.Path]::GetFullPath($Path)
    if (!$absolute.StartsWith($root + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'The package is outside this installation.' }
    for ($cursor=$absolute; $cursor -ne $root; $cursor=[IO.Path]::GetDirectoryName($cursor)) {
        if (Test-Path -LiteralPath $cursor) {
            $item=Get-Item -LiteralPath $cursor -Force
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'The package directory points outside this installation.' }
        }
    }
    $absolute
}

function Update-ComponentEntry($Receipt,$Item,[string]$NewStatus,$Changes) {
    $record = $Receipt.components | Where-Object id -eq $Item.id | Select-Object -First 1
    if (!$record) {
        $record = [pscustomobject]@{ id=$Item.id; name=$Item.name; description=$Item.description }
        $Receipt.components = @($Receipt.components) + @($record)
    }
    $record | Add-Member -NotePropertyName status -NotePropertyValue $NewStatus -Force
    foreach ($key in $Changes.Keys) { $record | Add-Member -NotePropertyName $key -NotePropertyValue $Changes[$key] -Force }
}

function Install-SelectedComponent($Item) {
    switch ($Item.id) {
        'n8n' { $null = Install-AIStationWorkstationN8n -InstallRoot $root }
        'training' { $null = Install-AIStationTraining -InstallRoot $root }
        'open-webui' { $null = Install-AIStationOpenWebUI -InstallRoot $root }
        'tether' { $null = Install-AIStationTether -InstallRoot $root }
        'asr' {
            if (!(Test-Path -LiteralPath (Join-Path $root 'state/windows/profile.json') -PathType Leaf)) { throw 'Configure the core before installing speech recognition.' }
            $null = Install-AIStationSpeechAsr -InstallRoot $root
        }
        'voice' {
            $null = Install-AIStationSpeechPiper -InstallRoot $root
            $null = Start-AIStationSpeechPiper -InstallRoot $root -Port (Get-AIStationNativePorts -InstallRoot $root).voice
        }
        'llama-cpp' {
            $profile = Read-ComponentJson (Join-Path $root 'state/windows/profile.json')
            $packages = @('llama-cpp')
            if ($profile.Backend -eq 'Vulkan') { $packages += 'llama-cpp-vulkan' }
            $null = Install-AIStationNativePackages -InstallRoot $root -Components $packages
        }
        default { $null = Install-AIStationNativePackages -InstallRoot $root -Components @($Item.id) }
    }
}

function Invoke-VerifiedComponentInstall($Item) {
    $files = switch ($Item.id) {
        'llama-cpp' {
            @{dir='runtime/llama-cpp';expected=@('llama-server.exe')}
            if ((Read-ComponentJson (Join-Path $root 'state/windows/profile.json')).Backend -eq 'Vulkan') {
                @{dir='runtime/llama-vulkan';expected=@('llama-server.exe')}
            }
        }
        'litellm' { @{dir='runtime/litellm';expected=@('Scripts/litellm.exe')} }
        'comfyui' { @{dir='runtime/comfyui';expected=@('python_embeded/python.exe','ComfyUI/main.py')} }
        'ffmpeg' { @{dir='runtime/ffmpeg';expected=@('bin/ffmpeg.exe')} }
    }
    $moved = @()
    try {
        foreach ($spec in $files) {
            $path = Assert-ManagedComponentLocation (Join-Path $root $spec.dir)
            if (!(Test-Path -LiteralPath $path -PathType Container)) { continue }
            $missing = @($spec.expected | Where-Object { !(Test-Path -LiteralPath (Join-Path $path $_) -PathType Leaf) })
            if (!$missing.Count) { continue }
            if (!(Test-Path -LiteralPath (Join-Path $path '.ai-station-package') -PathType Leaf)) {
                throw 'An incomplete folder has no AI Station package marker. Its files were kept.'
            }
            if (Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue | Where-Object {
                $_.ExecutablePath -and $_.ExecutablePath.StartsWith($path + '',[StringComparison]::OrdinalIgnoreCase)
            }) { throw 'Stop the affected service before repairing its package.' }
            $backup = Assert-ManagedComponentLocation (Join-Path $root ('.ai-station-quarantine/repair-' + [Guid]::NewGuid().ToString('N')))
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $backup))
            [IO.Directory]::Move($path,$backup)
            $moved += [pscustomobject]@{Path=$path;Backup=$backup}
        }
        Install-SelectedComponent $Item
    } catch {
        foreach ($package in $moved) {
            if (!(Test-Path -LiteralPath $package.Path)) { [IO.Directory]::Move($package.Backup,$package.Path) }
        }
        throw
    }
}

function Install-ComponentTree([string]$Id,[hashtable]$Resolved) {
    if ($Resolved[$Id]) { return }
    $item = Get-ComponentStatuses | Where-Object id -eq $Id | Select-Object -First 1
    if (!$item) { throw "Unknown dependency: $Id" }
    if ($item.installed) { $Resolved[$Id]=$true; return }
    if (!$item.installSupported) { throw "Cannot install $($item.name). $($item.reason)" }
    foreach ($dependency in $item.dependsOn) { if ($dependency) { Install-ComponentTree $dependency $Resolved } }
    if ($Id -in @('comfyui-web','comfyui-desktop')) {
        if ($Id -eq 'comfyui-desktop') { Assert-AIStationComfyDesktop $root }
        Update-ComponentEntry $receipt $item 'installed' @{}
        Save-ComponentReceipt $receipt
        $Resolved[$Id] = $true
        return
    }
    $restore = $null
    if ($item.quarantine -and $item.originalPath -and (Test-Path -LiteralPath $item.quarantine -PathType Container)) {
        $restore = Assert-ManagedComponentLocation $item.quarantine
        if (!$restore.StartsWith((Join-Path $root '.ai-station-quarantine') + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'The recovery location is invalid.' }
        $destination = Assert-ManagedComponentLocation $item.originalPath
        $migrationPath = Join-Path $root 'migration/native-data-restore/openwebui-0.13.5'
        $defaultPath = Join-Path $root (Get-PackageLocation $item)
        if ($destination -ne [IO.Path]::GetFullPath($defaultPath) -and !($item.id -eq 'open-webui' -and $destination -eq $migrationPath)) {
            throw 'The recovery destination does not match the selected tool.'
        }
        if (Test-Path -LiteralPath $destination) { throw 'The recovery destination is already occupied.' }
        [IO.Directory]::Move($restore,$destination)
        try {
            $verified = Get-ComponentStatuses | Where-Object id -eq $Id | Select-Object -First 1
            if (!$verified.installed) { throw 'The recovered package is incomplete.' }
            $task = Get-OwnedComponentTask $item
            if ($task -and $task.State -eq 'Disabled') { $null=Enable-ScheduledTask -InputObject $task }
            Update-ComponentEntry $receipt $verified 'installed' @{quarantine=$null;originalPath=$null}
            Save-ComponentReceipt $receipt
        } catch { [IO.Directory]::Move($destination,$restore); throw }
    } else {
        Invoke-VerifiedComponentInstall $item
        $verified = Get-ComponentStatuses | Where-Object id -eq $Id | Select-Object -First 1
        if (!$verified.installed) { throw "Installation reported completion but $($item.name) did not pass its file checks." }
        Update-ComponentEntry $receipt $verified 'installed' @{quarantine=$null;originalPath=$null}
        Save-ComponentReceipt $receipt
    }
    $Resolved[$Id]=$true
}

function Remove-SelectedComponent($Item) {
    if ($Item.protected) { throw "$($Item.name) is required and cannot be removed." }
    if (!$Item.removeSupported) { throw "Cannot remove $($Item.name). $($Item.reason)" }
    $dependents = @(Get-ComponentStatuses | Where-Object { $_.installed -and $_.dependsOn -contains $Item.id })
    if ($dependents.Count) { throw "Remove the dependent tools first: $($dependents.name -join ', ')." }
    if ($Item.id -eq 'ffmpeg' -and (Get-ComponentStatuses | Where-Object { $_.id -eq 'voice' -and $_.installed })) { throw 'Piper voice uses this FFmpeg runtime.' }
    if ($Item.id -in @('comfyui-web','comfyui-desktop')) {
        Update-ComponentEntry $receipt $Item 'removed' @{}
        Save-ComponentReceipt $receipt
        return
    }
    if ($Item.uninstallKind) {
        $uninstaller=Get-KnownUninstaller $Item.id $Item.runtimePath
        if (!$uninstaller) { throw 'The verified uninstaller is no longer available.' }
        if ($uninstaller.kind -eq 'extension') {
            & $uninstaller.path --uninstall-extension continue.continue | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'VS Code could not uninstall Continue.' }
        } else {
            $parameters=@{FilePath=$uninstaller.path;Wait=$true;PassThru=$true}
            if ($uninstaller.arguments.Count) { $parameters.ArgumentList=$uninstaller.arguments }
            $process=Start-Process @parameters
            if ($process.ExitCode -ne 0) { throw 'The application uninstaller did not complete.' }
        }
        $result=Get-ComponentStatuses | Where-Object id -eq $Item.id | Select-Object -First 1
        if ($result.installed) { throw 'The tool is still installed. The removal may have been canceled.' }
        Update-ComponentEntry $receipt $Item 'removed' @{}
        Save-ComponentReceipt $receipt
        return
    }

    $location=Assert-ManagedComponentLocation (Join-Path $root (Get-PackageLocation $Item))
    $marker = switch ($Item.id) {
        'training' { '.ai-station-training' }
        'n8n' { 'node_modules/n8n/package.json' }
        'open-webui' { if ($Item.ownership -eq 'migrated') { 'Scripts/open-webui.exe' } else { '.ai-station-package' } }
        default { '.ai-station-package' }
    }
    if (!(Test-Path -LiteralPath (Join-Path $location $marker) -PathType Leaf)) { throw 'Ownership of this package could not be verified.' }
    if ($Item.ownership -eq 'migrated' -and !(Test-Path -LiteralPath (Join-Path $root 'migration/native-data-restore/native-pilot-data/migration-receipt.json') -PathType Leaf)) {
        throw 'The migration receipt is missing. This tool cannot be removed safely.'
    }
    $task = Get-OwnedComponentTask $Item
    $wasEnabled = $task -and $task.State -ne 'Disabled'
    if ($task -and $task.State -eq 'Running') {
        if (!$StopIfRunning) { throw 'Stop this tool before removing it.' }
        Stop-ScheduledTask -InputObject $task
        $deadline=[DateTime]::UtcNow.AddSeconds(12)
        do {
            Start-Sleep -Milliseconds 250
            $task=Get-OwnedComponentTask $Item
        } while ($task.State -eq 'Running' -and [DateTime]::UtcNow -lt $deadline)
        if ($task.State -eq 'Running') { throw 'The service did not stop. Its files were kept.' }
    }
    if ($Item.id -eq 'open-webui' -and $Item.ownership -ne 'migrated' -and $StopIfRunning) {
        $webLauncher = Join-Path $root 'install/windows/Start-AIStationNativeOpenWebUI.ps1'
        $null = & $webLauncher -Action Stop -InstallRoot $root
    }
    $ownedProcesses = Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        ($_.ExecutablePath -and $_.ExecutablePath.StartsWith($location + '\',[StringComparison]::OrdinalIgnoreCase)) -or
        ($Item.id -eq 'n8n' -and $_.Name -ieq 'node.exe' -and $_.CommandLine -and
            $_.CommandLine.IndexOf($location + '\',[StringComparison]::OrdinalIgnoreCase) -ge 0)
    }
    if ($ownedProcesses) { throw 'Close this tool or wait for its current work to finish before removal.' }
    $destination = Assert-ManagedComponentLocation (Join-Path $root ('.ai-station-quarantine/' + [Guid]::NewGuid().ToString('N') + '/' + $Item.id))
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
    try {
        if ($wasEnabled) { $null=Disable-ScheduledTask -InputObject $task }
        [IO.Directory]::Move($location,$destination)
        try {
            Update-ComponentEntry $receipt $Item 'removed' @{quarantine=$destination;originalPath=$location}
            Save-ComponentReceipt $receipt
        } catch { [IO.Directory]::Move($destination,$location); throw }
    } catch {
        if ($wasEnabled) { $null=Enable-ScheduledTask -InputObject $task }
        throw
    }
}

try {
    if (![IO.Path]::IsPathRooted($InstallRoot)) { throw 'Choose an absolute Windows installation folder.' }
    $root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    if ($root -notmatch '^[A-Za-z]:\\') { throw 'Choose a local Windows drive.' }
    $catalog = @(Get-AIStationNativeCatalog)
    $receiptPath = Join-Path $root 'state/windows/installed-components.json'
    if ($Action -eq 'Inventory') {
        Get-ComponentInventory | ConvertTo-Json -Depth 14 -Compress
        exit 0
    }
    $lock = [IO.File]::Open((Join-Path $root '.component-manager.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        $receipt=Read-ComponentJson $receiptPath
        if (!$receipt) { $receipt=[pscustomobject]@{schema_version=1;install_root=$root;profile='Custom';components=@()} }
        $item=Get-ComponentStatuses | Where-Object id -eq $ComponentId | Select-Object -First 1
        if (!$item) { throw 'Choose a known tool.' }
        if ($Action -eq 'Remove') { Remove-SelectedComponent $item }
        else {
            . (Join-Path $PSScriptRoot 'Packages.ps1')
            . (Join-Path $PSScriptRoot 'WorkstationAddons.ps1')
            . (Join-Path $PSScriptRoot 'OpenWebUI.ps1')
            . (Join-Path $PSScriptRoot 'Ports.ps1')
            . (Join-Path $PSScriptRoot 'SpeechPackages.ps1')
            Install-ComponentTree $item.id @{}
            if ($item.id -eq 'berd') {
                & (Join-Path $PSScriptRoot '../Configure-AIStationNativeBerd.ps1') -InstallRoot $root -DeferWithoutModel | Out-Null
            }
        }
        [pscustomobject]@{ok=$true;action=$Action;componentId=$item.id;inventory=(Get-ComponentInventory)} | ConvertTo-Json -Depth 14 -Compress
    } finally { $lock.Dispose() }
} catch {
    [pscustomobject]@{ok=$false;action=$Action;error=$_.Exception.Message} | ConvertTo-Json -Compress
    exit 2
}
