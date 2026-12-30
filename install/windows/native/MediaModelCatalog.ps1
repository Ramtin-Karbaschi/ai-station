<#
    Read-only catalog/plan surface for the curated ComfyUI media assets in
    config/model-manifest.json and the current Setup catalog. The transfer
    backend owns downloading and verification.
#>

function Get-AIStationMediaManifest {
    param([Parameter(Mandatory)][string]$InstallRoot)
    if (-not [IO.Path]::IsPathRooted($InstallRoot)) { throw 'InstallRoot must be absolute.' }
    $root = [IO.Path]::GetFullPath($InstallRoot)
    $manifestPath = Join-Path $root 'config/model-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "Model manifest not found: $manifestPath" }
    try { $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json } catch { throw "Invalid model manifest: $($_.Exception.Message)" }
    if (-not $manifest.models) { throw 'Model manifest has no models.' }
    $models = @($manifest.models)
    $defaultsPath = Join-Path $root 'install/windows/native/MediaModelDefaults.json'
    if (Test-Path -LiteralPath $defaultsPath -PathType Leaf) {
        $defaults = Get-Content -LiteralPath $defaultsPath -Raw | ConvertFrom-Json
        $localIds = $models.id
        $localDestinations = $models.destination
        $models += @($defaults.models | Where-Object {
            $_.destination -like 'models/comfyui/*' -and
            $_.id -notin $localIds -and $_.destination -notin $localDestinations
        })
    }
    return @{ Root = $root; Models = $models }
}

function ConvertTo-AIStationComfyPath {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Destination)
    if ([IO.Path]::IsPathRooted($Destination) -or $Destination -match '(^|[\\/])\.\.([\\/]|$)' -or $Destination -notmatch '^models/comfyui/') { throw "Unsafe ComfyUI destination: $Destination" }
    if ([IO.Path]::GetExtension($Destination).ToLowerInvariant() -notin @('.safetensors','.gguf','.bin','.pt','.pth','.ckpt')) { throw "Unsupported ComfyUI asset format: $Destination" }
    $relative = $Destination -replace '/', [IO.Path]::DirectorySeparatorChar
    $modelsRoot = [IO.Path]::GetFullPath((Join-Path $Root 'models/comfyui')).TrimEnd('\','/')
    $path = [IO.Path]::GetFullPath((Join-Path $Root $relative))
    if (-not $path.StartsWith($modelsRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw "Destination escapes ComfyUI model root: $Destination" }
    return $path
}

function ConvertTo-AIStationMediaAsset {
    param([Parameter(Mandatory)]$Model, [Parameter(Mandatory)][string]$Root)
    $id = [string]$Model.id
    if ($id -notmatch '^[a-z0-9][a-z0-9._-]*$') { throw "Invalid media asset id: $id" }
    $repo = [string]$Model.repo_id
    $revision = [string]$Model.revision
    $sha = [string]$Model.sha256
    $filename = [string]$Model.filename
    if ($repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw "Media asset is not from Hugging Face: $id" }
    if ($revision -notmatch '^[0-9a-f]{40}$' -or $sha -notmatch '^[0-9a-f]{64}$' -or [int64]$Model.size_bytes -le 0) { throw "Missing immutable integrity metadata: $id" }
    if ([IO.Path]::IsPathRooted($filename) -or $filename -match '(^|[\\/])\.\.([\\/]|$)') { throw "Unsafe source filename: $id" }
    $destination = [string]$Model.destination
    $path = ConvertTo-AIStationComfyPath -Root $Root -Destination $destination
    $task = if ($Model.role -match '(?i)image.?edit') { 'image-editing' } elseif ($Model.role -match '(?i)video|talking|avatar|latent.?sync|h3|fl2v|ref2v') { 'video' } elseif ($Model.role -match '(?i)audio|music|ace.?step') { 'audio' } elseif ($Model.role -match '(?i)image|flux|3d') { 'image' } else { $null }
    if (-not $task) { return $null }
    $urlName = ($filename.Split('/') | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
    $source = "https://huggingface.co/$repo/resolve/$revision/$($urlName)?download=true"
    [pscustomobject]@{
        id = $id; name = ($id -replace '[-_]',' '); task = $task; role = [string]$Model.role
        repoId = $repo; revision = $revision; filename = $filename; destination = $destination
        path = $path; sizeBytes = [int64]$Model.size_bytes; sha256 = $sha; sourceUrl = $source
        profiles = @($Model.profiles); requiredForRuntime = [bool]$Model.required_for_runtime
        workflowNote = 'Model weights/assets only; a compatible ComfyUI workflow is still required.'
    }
}

function Get-AIStationMediaModelCatalog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [string]$Query,
        [ValidateSet('image','video','audio','image-editing')][string]$Task
    )
    $loaded = Get-AIStationMediaManifest $InstallRoot
    $rows = foreach ($model in $loaded.Models) {
        if ([string]$model.destination -notlike 'models/comfyui/*') { continue }
        try { $row = ConvertTo-AIStationMediaAsset $model $loaded.Root } catch { throw $_ }
        if (-not $row) { continue }
        if ($Task -and $row.task -ne $Task) { continue }
        if ($Query -and (($row.id,$row.name,$row.role,$row.repoId,$row.filename -join ' ') -notmatch [regex]::Escape($Query))) { continue }
        $row
    }
    @($rows | Sort-Object task,id)
}

function Get-AIStationMediaModelPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InstallRoot, [Parameter(Mandatory)][string]$AssetId)
    $matches = @(Get-AIStationMediaModelCatalog -InstallRoot $InstallRoot | Where-Object id -eq $AssetId)
    $row = $matches | Select-Object -First 1
    if ($matches.Count -ne 1) { throw "Unknown or ambiguous ComfyUI media asset: $AssetId" }
    [pscustomobject]@{
        id = $row.id; task = $row.task; path = $row.path; sourceUrl = $row.sourceUrl
        repoId = $row.repoId; revision = $row.revision; filename = $row.filename
        sizeBytes = $row.sizeBytes; sha256 = $row.sha256; verified = $false
        transfer = 'verified-resumable-huggingface'; workflowNote = $row.workflowNote
    }
}
