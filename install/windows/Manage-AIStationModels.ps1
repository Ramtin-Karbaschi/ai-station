[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][ValidateSet('List','Plan','Download','Activate','Installed','Search','Files','HubPlan','HubDownload','ActivateLocal','MediaSearch','MediaPlan','MediaDownload','RemoveLocal','Capacity','Recommend','ConfigureCompanion','SetServingMode','SetModelSlots','SwitchRouter')][string]$Action,
    [string]$ModelId,
    [switch]$Resume,
    [string]$CatalogPath,
    [string]$Query,
    [string]$Task,
    [string]$Sort,
    [string]$License,
    [string]$Cursor,
    [string]$AssetId,
    [ValidateRange(1,10000)][int]$Page = 1,
    [ValidateRange(1,50)][int]$PageSize = 20,
    [string]$RepoId,
    [string]$Revision,
    [string]$Filename,
    [string]$LocalPath,
    [ValidateRange(0,9223372036854775807)][long]$FileBytes,
    [ValidateRange(1024,1048576)][int]$ContextSize = 4096,
    [ValidateSet('chat','coding','reasoning')][string]$Role = 'chat',
    [ValidateRange(1024,65535)][int]$CompanionPort = 18183,
    [switch]$ClearCompanion,
    [ValidateRange(1,3)][int]$ParallelRequests = 1,
    [ValidateSet('Parallel','OnDemand')][string]$ServingMode
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
if (!$CatalogPath) { $CatalogPath = Join-Path $PSScriptRoot 'native/models.json' }

function Emit([object]$Value) { $Value | ConvertTo-Json -Depth 8 -Compress }
function Fail([string]$Message) { Emit ([pscustomobject]@{ ok=$false; error=$Message }); exit 2 }
try {
    if (![IO.Path]::IsPathRooted($InstallRoot)) { throw 'InstallRoot must be absolute' }
    $root = [IO.Path]::GetFullPath($InstallRoot)
    if ($Action -in @('Capacity','Recommend','Download','HubDownload','Activate','ActivateLocal','ConfigureCompanion','SetServingMode','SetModelSlots','SwitchRouter')) {
        . (Join-Path $PSScriptRoot 'native/ChatServingCapacity.ps1')
    }
    if ($Action -eq 'Capacity') {
        $path = $null
        if ($LocalPath) {
            . (Join-Path $PSScriptRoot 'native/LocalModelInventory.ps1')
            $path = (Get-StationManagedModel $root $LocalPath).FullName
        }
        $capacity = Get-StationChatCapacity -InstallRoot $root -ModelPath $path -ModelBytes $FileBytes -ContextSize $ContextSize
        if (!$path) {
            $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($root))
            $capacity | Add-Member -NotePropertyName diskFreeBytes -NotePropertyValue $drive.AvailableFreeSpace -Force
            if ($drive.AvailableFreeSpace -lt $FileBytes) {
                $capacity.fitsHost = $false
                $capacity.canStart = $false
                $capacity.message = 'The install drive has less free space than this model file.'
            }
        }
        Emit ([pscustomobject]@{ok=$true; action='Capacity'; capacity=$capacity}); exit 0
    }
    $catalog = Get-Content -LiteralPath $CatalogPath -Raw | ConvertFrom-Json
    $map = @{}
    foreach ($m in $catalog) {
        if ($m.id -notmatch '^[a-z0-9][a-z0-9.-]*$' -or $map.ContainsKey($m.id)) { throw 'Invalid model catalog' }
        if ($m.revision -notmatch '^[0-9a-f]{40}$' -or $m.sha256 -notmatch '^[0-9a-f]{64}$' -or $m.size -le 0) { throw "Invalid integrity metadata: $($m.id)" }
        if ($m.repo -notmatch '^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$' -or $m.filename -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]+\.gguf$') {
            throw "Invalid model asset: $($m.id)"
        }
        if ($m.layout -and ($m.layout.LayerCount -notin (1..512) -or $m.layout.KvBytesPerToken -lt 1 -or
            $m.layout.KvBytesPerToken -gt 32MB -or $m.layout.ContextLength -lt 1024 -or $m.layout.ContextLength -gt 1048576)) {
            throw "Invalid model layout: $($m.id)"
        }
        $map[$m.id] = $m
    }
    if ($Action -eq 'Recommend') {
        . (Join-Path $PSScriptRoot 'native/LocalModelInventory.ps1')
        . (Join-Path $PSScriptRoot 'native/ModelRecommendations.ps1')
        $recommendations = Get-StationModelRecommendations -InstallRoot $root -Catalog $catalog -Role $Role -ContextSize $ContextSize
        Emit ([pscustomobject]@{ok=$true; action=$Action; recommendations=$recommendations}); exit 0
    }
    if ($Action -in @('Search','Files','HubPlan','HubDownload')) {
        . (Join-Path $PSScriptRoot 'native/ModelTransfer.ps1')
        . (Join-Path $PSScriptRoot 'native/ModelHub.ps1')
        Emit (Invoke-ModelHub -Action $Action -InstallRoot $root -Query $Query -Task $Task -Sort $Sort -License $License -Cursor $Cursor -Page $Page -PageSize $PageSize -RepoId $RepoId -Revision $Revision -Filename $Filename -Resume:$Resume); exit 0
    }
    if ($Action -in @('MediaSearch','MediaPlan','MediaDownload')) {
        . (Join-Path $PSScriptRoot 'native/MediaModelCatalog.ps1')
        if ($Action -eq 'MediaSearch') {
            $mediaQuery = @{ InstallRoot=$root; Query=$Query }
            if ($Task) { $mediaQuery.Task=$Task }
            $rows = @(Get-AIStationMediaModelCatalog @mediaQuery)
            Emit ([pscustomobject]@{ok=$true; action=$Action; results=$rows}); exit 0
        }
        $plan = Get-AIStationMediaModelPlan -InstallRoot $root -AssetId $AssetId
        $verified = $false
        if ($Action -eq 'MediaDownload') {
            . (Join-Path $PSScriptRoot 'native/ModelTransfer.ps1')
            $transfer = Invoke-AIStationModelTransfer -Url $plan.sourceUrl -Destination $plan.path -Size $plan.sizeBytes -Sha256 $plan.sha256 -Resume:$Resume
            $verified = $transfer.verified
        }
        Emit ([pscustomobject]@{ok=$true; action=$Action; path=$plan.path; url=$plan.sourceUrl; size=$plan.sizeBytes; sha256=$plan.sha256; revision=$plan.revision; verified=$verified; workflowNote=$plan.workflowNote}); exit 0
    }
    if ($Action -in @('Installed','ActivateLocal','RemoveLocal','ConfigureCompanion','SetServingMode','SetModelSlots','SwitchRouter')) {
        . (Join-Path $PSScriptRoot 'native/LocalModelInventory.ps1')
        if ($Action -eq 'Installed') { Emit (Get-StationLocalModels $root); exit 0 }
    }
    if ($Action -in @('Activate','ActivateLocal','RemoveLocal','ConfigureCompanion','SetServingMode','SetModelSlots','SwitchRouter')) {
        . (Join-Path $PSScriptRoot 'native/Ports.ps1')
        $modelMutation = Enter-AIStationConfigurationLock -InstallRoot $root
        $modelMutationOwned = $true
    }
    if ($Action -eq 'SwitchRouter') {
        . (Join-Path $PSScriptRoot 'native/ChatRouter.ps1')
        $file = Get-StationManagedModel $root $LocalPath
        $name = Invoke-StationRouterSwitch $root $file.FullName
        Emit ([pscustomobject]@{ok=$true; action=$Action; modelName=$name}); exit 0
    }
    if ($Action -eq 'SetModelSlots') {
        $profile = Get-StationModelProfile $root
        $path = (Get-StationManagedModel $root $LocalPath).FullName
        if (!$profile.Model) { throw 'Configure a primary chat model first.' }
        $ports = Get-AIStationNativePorts -InstallRoot $root
        $backend = if ($profile.AutomaticCapacity) { 'Auto' } else { $profile.Backend }
        $primary = Get-StationChatCapacitySpec $profile.Model $profile.ModelName $profile.Projector $ports.llama $profile.ContextSize $backend $profile.GpuLayers $profile.PrimaryRequests
        $configured = @($primary) + @($profile.ConcurrentModels | Where-Object Path)
        $target = $configured | Where-Object Path -eq $path | Select-Object -First 1
        if (!$target) { throw 'Add the model to the serving list before setting its request slots.' }
        $changed = (Get-StationParallelRequests $target.ParallelRequests) -ne $ParallelRequests
        if ($changed) {
            $target | Add-Member -NotePropertyName ParallelRequests -NotePropertyValue $ParallelRequests -Force
            $admission = if (Test-StationOnDemandMode $profile) { @($target) } else { $configured }
            $gpu = if ($profile.GpuDevice) { $profile.GpuDevice } else { 'Auto' }
            $asrReserve = if ($profile.AsrModel -and $profile.AsrProjector) { 4GB } else { 0 }
            $null = @(Get-StationChatBatchCapacity -InstallRoot $root -Models $admission -GpuDevice $gpu -AdditionalRamBytes $asrReserve -AssumeIdle)
            $profile | Add-Member -NotePropertyName PrimaryRequests -NotePropertyValue $primary.ParallelRequests -Force
            Save-StationChatProfile (Join-Path $root 'state/windows/profile.json') $profile -KeepPrevious
        }
        Emit ([pscustomobject]@{ok=$true; action=$Action; restartRequired=$changed}); exit 0
    }
    if ($Action -eq 'SetServingMode') {
        if (!$ServingMode) { throw 'Select an inference serving mode.' }
        $profile = Get-StationModelProfile $root
        if (!$profile.Model) { throw 'Configure a primary chat model first.' }
        $enabled = $ServingMode -eq 'OnDemand'
        if (!$enabled -and $profile.ConcurrentModels) {
            $ports = Get-AIStationNativePorts -InstallRoot $root
            $backend = if ($profile.AutomaticCapacity) { 'Auto' } else { $profile.Backend }
            $primary = Get-StationChatCapacitySpec $profile.Model $profile.ModelName $profile.Projector $ports.llama $profile.ContextSize $backend $profile.GpuLayers $profile.PrimaryRequests
            $asrReserve = if ($profile.AsrModel -and $profile.AsrProjector) { 4GB } else { 0 }
            $gpu = if ($profile.GpuDevice) { $profile.GpuDevice } else { 'Auto' }
            $null = @(Get-StationChatBatchCapacity -InstallRoot $root -Models (@($primary) + @($profile.ConcurrentModels)) -GpuDevice $gpu -AdditionalRamBytes $asrReserve -AssumeIdle)
        }
        $changed = $null -eq $profile.OnDemandModels -or [bool]$profile.OnDemandModels -ne $enabled
        if ($changed) {
            $profile | Add-Member -NotePropertyName OnDemandModels -NotePropertyValue $enabled -Force
            Save-StationChatProfile (Join-Path $root 'state/windows/profile.json') $profile -KeepPrevious
        }
        Emit ([pscustomobject]@{ok=$true; action=$Action; restartRequired=$changed}); exit 0
    }
    if ($Action -eq 'RemoveLocal') { Emit (Remove-StationLocalModel $root $LocalPath); exit 0 }
    if ($Action -eq 'ConfigureCompanion') {
        $profileFile = Join-Path $root 'state/windows/profile.json'
        $profile = Get-StationModelProfile $root
        if (!$profile -or !$profile.Model) { throw 'Configure a primary chat model first.' }
        $companions = @($profile.ConcurrentModels | Where-Object { $_.Path })
        if ($ClearCompanion) {
            $companions = if ($LocalPath) {
                $target = (Get-StationManagedModel $root $LocalPath).FullName
                @($companions | Where-Object Path -ne $target)
            } else { @() }
        } else {
            $file = Get-StationManagedModel $root $LocalPath
            $entry = ConvertTo-StationModelEntry $file (Join-Path $root 'models') $profile
            $splitAnchor = $entry.category -eq 'Support files' -and $file.Name -match '[.-]00001-of-\d{5}\.gguf$'
            if ((!$entry.canActivate -and !$splitAnchor) -or $profile.Model -eq $file.FullName) {
                throw 'Choose a different chat GGUF or the first part of a complete chat GGUF set.'
            }
            $ports = Get-AIStationNativePorts -InstallRoot $root
            $existing = $companions | Where-Object Path -eq $file.FullName | Select-Object -First 1
            $companions = @($companions | Where-Object Path -ne $file.FullName)
            $occupied = @($ports.Values) + @($ports.n8n + 1) + @($companions | ForEach-Object Port)
            if (!$PSBoundParameters.ContainsKey('CompanionPort')) {
                if ($existing) { $CompanionPort = [int]$existing.Port }
                else {
                    $listening = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | ForEach-Object Port)
                    $CompanionPort = 18183..18232 | Where-Object { $_ -notin $occupied -and $_ -notin $listening } | Select-Object -First 1
                }
            }
            if (!$CompanionPort -or $CompanionPort -in $occupied) {
                throw 'Choose a companion port that is not assigned to another AI Station service.'
            }
            $name = ([IO.Path]::GetFileNameWithoutExtension($file.Name) -replace '[.-]00001-of-\d{5}$','') -replace '[^a-zA-Z0-9_.-]','-'
            $names = @($profile.ModelName,$profile.AdditionalModelName,'piper','Qwen3-ASR-1.7B') + @($companions | ForEach-Object Name)
            $baseName = $name
            for ($suffix = 2; $name -in $names; $suffix++) { $name = "$baseName-$suffix" }
            $backend = if ($profile.AutomaticCapacity) { 'Auto' } else { $profile.Backend }
            $primary = Get-StationChatCapacitySpec $profile.Model $profile.ModelName $profile.Projector $ports.llama $profile.ContextSize $backend $profile.GpuLayers $profile.PrimaryRequests
            $secondary = Get-StationChatCapacitySpec $file.FullName $name '' $CompanionPort $ContextSize 'Auto' 999 $existing.ParallelRequests
            $gpu = if ($profile.GpuDevice) { $profile.GpuDevice } else { 'Auto' }
            $asrReserve = if ($profile.AsrModel -and $profile.AsrProjector) { 4GB } else { 0 }
            $companions += $secondary
            $admission = if (Test-StationOnDemandMode $profile) { @($secondary) } else { @($primary) + $companions }
            $null = @(Get-StationChatBatchCapacity -InstallRoot $root -Models $admission -GpuDevice $gpu -AdditionalRamBytes $asrReserve -AssumeIdle)
        }
        $companions = @($companions | Where-Object { $_.Path })
        $profile | Add-Member -NotePropertyName ConcurrentModels -NotePropertyValue $companions -Force
        Save-StationChatProfile $profileFile $profile -KeepPrevious
        Emit ([pscustomobject]@{ok=$true; action='ConfigureCompanion'; models=@($companions); restartRequired=$true}); exit 0
    }
    if ($Action -eq 'ActivateLocal') {
        $file = Get-StationManagedModel $root $LocalPath
        $local = $file.FullName
        $profileFile = Join-Path $root 'state/windows/profile.json'
        if (!(Test-Path -LiteralPath $profileFile -PathType Leaf)) { throw 'The Windows runtime profile does not exist yet.' }
        $existingProfile = Get-StationModelProfile $root
        $entry = ConvertTo-StationModelEntry $file (Join-Path $root 'models') $existingProfile
        $splitAnchor = $entry.category -eq 'Support files' -and $file.Name -match '[.-]00001-of-\d{5}\.gguf$'
        if (!$entry.canActivate -and !$splitAnchor) { throw 'Choose a chat GGUF or the first part of a complete chat GGUF set.' }
        $profile = Get-Content -LiteralPath $profileFile -Raw | ConvertFrom-Json
        if ($profile.Model -eq $local) {
            Emit ([pscustomobject]@{ok=$true; action='ActivateLocal'; path=$local; modelName=$profile.ModelName; verified=$true; restartRequired=$false}); exit 0
        }
        if (@($profile.ConcurrentModels | ForEach-Object Path) -contains $local) {
            throw 'Remove this file from the companion configuration before selecting it as primary.'
        }
        $modelName = ([IO.Path]::GetFileNameWithoutExtension($local) -replace '[.-]00001-of-\d{5}$','') -replace '[^a-zA-Z0-9_.-]','-'
        $projector = $null
        $additionalModelName = $null
        $priorProfile = "$profileFile.previous"
        if (Test-Path -LiteralPath $priorProfile -PathType Leaf) {
            $previous = Get-Content -LiteralPath $priorProfile -Raw | ConvertFrom-Json
            if ($previous.Model -eq $local) {
                if ($previous.ModelName) { $modelName = $previous.ModelName }
                if ($previous.Projector -and (Test-Path -LiteralPath $previous.Projector -PathType Leaf)) {
                    $projector = $previous.Projector
                    $additionalModelName = $previous.AdditionalModelName
                }
            }
        }
        $slots = Get-StationParallelRequests $profile.PrimaryRequests
        $capacity = Get-StationChatCapacity -InstallRoot $root -ModelPath $local -Projector $projector -ContextSize $ContextSize -ParallelRequests $slots
        if (!$capacity.fitsHost) { throw $capacity.message }
        if ($profile.ConcurrentModels -and !(Test-StationOnDemandMode $profile)) {
            $primary = Get-StationChatCapacitySpec $local $modelName $projector 18083 $ContextSize 'Auto' 999 $slots
            $gpu = if ($profile.GpuDevice) { $profile.GpuDevice } else { 'Auto' }
            $asrReserve = if ($profile.AsrModel -and $profile.AsrProjector) { 4GB } else { 0 }
            $null = @(Get-StationChatBatchCapacity -InstallRoot $root -Models (@($primary) + @($profile.ConcurrentModels)) -GpuDevice $gpu -AdditionalRamBytes $asrReserve -AssumeIdle)
        }
        $profile | Add-Member -NotePropertyName Model -NotePropertyValue $local -Force
        $profile | Add-Member -NotePropertyName ModelName -NotePropertyValue $modelName -Force
        $profile | Add-Member -NotePropertyName Projector -NotePropertyValue $projector -Force
        $profile | Add-Member -NotePropertyName AdditionalModelName -NotePropertyValue $additionalModelName -Force
        $profile | Add-Member -NotePropertyName ContextSize -NotePropertyValue $ContextSize -Force
        $profile | Add-Member -NotePropertyName AutomaticCapacity -NotePropertyValue $true -Force
        Save-StationChatProfile $profileFile $profile
        Emit ([pscustomobject]@{ok=$true; action='ActivateLocal'; path=$local; modelName=$profile.ModelName; verified=$true; restartRequired=$true}); exit 0
    }
    if ($Action -eq 'List') { Emit ([pscustomobject]@{ok=$true; action='List'; models=@($catalog | ForEach-Object { $_ })}); exit 0 }
    if ([string]::IsNullOrWhiteSpace($ModelId) -or !$map.ContainsKey($ModelId)) { throw 'ModelId is required and must be in the catalog' }
    $m = $map[$ModelId]
    $dir = [IO.Path]::Combine($root, 'models')
    $path = [IO.Path]::Combine($dir, $m.filename)
    $url = "https://huggingface.co/$($m.repo)/resolve/$($m.revision)/$($m.filename)?download=true"
    if ($Action -eq 'Plan') {
        Emit ([pscustomobject]@{ok=$true; action='Plan'; modelId=$m.id; path=$path; url=$url; size=[int64]$m.size; sha256=$m.sha256; revision=$m.revision}); exit 0
    }
    if ($Action -eq 'Activate' -and !(Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Download the model before activating it.' }
    if (Test-Path -LiteralPath $path) {
        $current = Get-Item -LiteralPath $path
        if ($current.Length -ne [int64]$m.size) { throw 'Existing model has an unexpected length; refusing to overwrite' }
        $currentHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($currentHash -ne $m.sha256) { throw 'Existing model has an unexpected SHA-256; refusing to overwrite' }
        if ($Action -eq 'Activate') {
            $capacity = Get-StationChatCapacity -InstallRoot $root -ModelPath $path -ContextSize $ContextSize
            if (!$capacity.fitsHost) { throw $capacity.message }
            $launcher = Join-Path $PSScriptRoot 'Start-AIStationWindows.ps1'
            $profileFile = Join-Path $root 'state/windows/profile.json'
            if (!(Test-Path -LiteralPath $profileFile -PathType Leaf)) {
                & $launcher -Action Configure -InstallRoot $root -Model $path -ModelName $m.id -Backend Auto -ContextSize $ContextSize | Out-Null
            } else {
                $profile = Get-Content -LiteralPath $profileFile -Raw | ConvertFrom-Json
                $sameModel = $profile.Model -eq $path
                $profile | Add-Member -NotePropertyName Model -NotePropertyValue $path -Force
                $profile | Add-Member -NotePropertyName ModelName -NotePropertyValue $m.id -Force
                if (!$sameModel) {
                    if ($profile.ConcurrentModels) { throw 'Clear the current companion before selecting a different starter model.' }
                    $profile | Add-Member -NotePropertyName Projector -NotePropertyValue $null -Force
                    $profile | Add-Member -NotePropertyName AdditionalModelName -NotePropertyValue $null -Force
                    $profile | Add-Member -NotePropertyName ContextSize -NotePropertyValue $ContextSize -Force
                    $profile | Add-Member -NotePropertyName AutomaticCapacity -NotePropertyValue $true -Force
                }
                $temporaryProfile = "$profileFile.$([guid]::NewGuid().ToString('N')).tmp"
                $previousProfile = "$profileFile.previous"
                try {
                    [IO.File]::WriteAllText($temporaryProfile, ($profile | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
                    [IO.File]::Replace($temporaryProfile, $profileFile, $previousProfile)
                } finally {
                    if (Test-Path -LiteralPath $temporaryProfile) { Remove-Item -LiteralPath $temporaryProfile }
                }
            }
            Emit ([pscustomobject]@{ok=$true; action='Activate'; modelId=$m.id; path=$path; verified=$true; restartRequired=$true}); exit 0
        }
        Emit ([pscustomobject]@{ok=$true; action='Download'; modelId=$m.id; path=$path; size=$current.Length; sha256=$currentHash; verified=$true; alreadyPresent=$true}); exit 0
    }
    Assert-StationChatDownloadFits -InstallRoot $root -ModelBytes ([long]$m.size) -CatalogLayout $m.layout
    . (Join-Path $PSScriptRoot 'native/ModelTransfer.ps1')
    $transfer = Invoke-AIStationModelTransfer -Url $url -Destination $path -Size ([long]$m.size) -Sha256 $m.sha256 -Resume:$Resume
    Emit ([pscustomobject]@{
        ok=$true; action='Download'; modelId=$m.id; path=$path
        size=$transfer.size; sha256=$transfer.sha256; verified=$transfer.verified; alreadyPresent=$transfer.alreadyPresent
    }); exit 0
} catch { Fail $_.Exception.Message }
finally {
    if ($modelMutationOwned) { $modelMutation.ReleaseMutex() }
    if ($modelMutation) { $modelMutation.Dispose() }
}
