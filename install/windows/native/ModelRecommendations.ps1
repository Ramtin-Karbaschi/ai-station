function Get-StationModelRecommendations {
    param(
        [string]$InstallRoot,
        [object[]]$Catalog,
        [string]$Role,
        [int]$ContextSize,
        $Snapshot
    )

    if (!$Snapshot) { $Snapshot = Get-StationChatHostSnapshot -InstallRoot $InstallRoot }
    $diskFree = 0L
    try { $diskFree = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($InstallRoot)).AvailableFreeSpace } catch {}
    $catalogPaths = @{}
    $catalogModels = @($Catalog | Where-Object { $Role -in (@($_.role) + @($_.roles)) })
    foreach ($model in $Catalog) {
        $catalogPaths[(Join-Path $InstallRoot "models/$($model.filename)")] = $model
        $catalogPaths[(Join-Path $InstallRoot "models/hub/$($model.repo)/$($model.revision)/$($model.filename)")] = $model
    }
    $inventory = Get-StationLocalModels $InstallRoot
    $profile = Get-StationModelProfile $InstallRoot
    $configured = @(Get-StationProperty $profile 'ConcurrentModels' @() | Where-Object { $_.Path })
    $installedIds = @{}
    $installed = @(foreach ($file in $inventory.models) {
        if (!$file.canActivate -or $file.category -ne 'Chat models') { continue }
        $known = $catalogPaths[$file.path]
        if ($known -and [long]$known.size -eq $file.size) { $installedIds[$known.id] = $true }
        if (($known -and $Role -notin (@($known.role) + @($known.roles))) -or (!$known -and $Role -ne 'chat')) { continue }
        try {
            $projector = if ($file.path -eq $profile.Model) { [string]$profile.Projector } else { '' }
            $capacity = Get-StationChatCapacity -InstallRoot $InstallRoot -ModelPath $file.path -Projector $projector -ContextSize $ContextSize -Snapshot $Snapshot
        } catch {
            $capacity = [pscustomobject]@{ unknown=$true; fitsHost=$false; canStart=$false; message=$_.Exception.Message }
        }
        $status = if ($capacity.unknown) { 'unknown' }
            elseif (!$capacity.fitsHost) { 'tooLarge' }
            elseif ($file.active) { 'selected' }
            elseif ($capacity.canStart) { 'fitsNow' }
            else { 'needsFreeMemory' }
        [pscustomobject]@{
            name=$file.filename; path=$file.path; size=$file.size
            developer=[string]$known.developer
            status=$status; capacity=$capacity
        }
    })
    $catalogFits = @(foreach ($model in $catalogModels) {
        if ($installedIds.ContainsKey($model.id)) { continue }
        $capacity = Get-StationChatCapacity -InstallRoot $InstallRoot -ModelBytes $model.size -CatalogLayout $model.layout -ContextSize $ContextSize -Snapshot $Snapshot
        $destination = Join-Path $InstallRoot "models/$($model.filename)"
        $partial = Get-Item -LiteralPath "$destination.partial" -ErrorAction SilentlyContinue
        $resumeBytes = if ($partial -and !$partial.PSIsContainer -and !$partial.LinkType -and $partial.Length -le $model.size) { $partial.Length } else { 0L }
        $remaining = [long]$model.size - $resumeBytes
        $reserve = if ($remaining -gt 0 -and $model.size -ge 2GB) { 4GB } else { 0L }
        $status = if ($capacity.unknown) { 'unknown' }
            elseif (!$capacity.fitsHost) { 'tooLarge' }
            elseif ($diskFree -lt ($remaining + $reserve)) { 'needsDisk' }
            elseif ($capacity.canStart) { 'fitsNow' }
            else { 'needsFreeMemory' }
        [pscustomobject]@{
            id=$model.id; name=$model.name; size=[long]$model.size; developer=[string]$model.developer
            remainingBytes=$remaining; status=$status; capacity=$capacity
        }
    })

    $statusOrder = @{selected=0; fitsNow=1; needsFreeMemory=2; needsDisk=3; tooLarge=4; unknown=5}
    $byFit = @{Expression={ $statusOrder[$_.status] }}
    [pscustomobject]@{
        schemaVersion=1; platform='windows'; runtime='llama.cpp'
        role=$Role; contextSize=$ContextSize; diskFreeBytes=$diskFree
        totalRamBytes=$Snapshot.TotalRamBytes; availableRamBytes=$Snapshot.AvailableRamBytes
        gpuDevices=@($Snapshot.GpuDevices); companionCount=$configured.Count; onDemand=(Test-StationOnDemandMode $profile)
        installed=@($installed | Sort-Object $byFit,size,name)
        catalog=@($catalogFits | Sort-Object $byFit,remainingBytes,name)
    }
}
