function Invoke-HubApi([string]$Uri) {
    $headers = @{ Accept = 'application/json'; 'User-Agent' = 'AI-Station-Windows-ModelManager' }
    Invoke-RestMethod -Uri $Uri -Headers $headers -Method Get -TimeoutSec 45
}
function Get-HubSafeName([string]$Value) {
    $Value -replace '[^a-zA-Z0-9_.-]','-' -replace '-+','-'
}
function Get-HubOptional([object]$Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}
function Test-HubSingleGguf([string]$Name) {
    if ($Name -notmatch '(?i)\.gguf$') { return $false }
    if ($Name -match '(?i)(mmproj|projector|clip|tokenizer|vocab|\.part$|\.safetensors$|\.bin$)') { return $false }
    if ($Name -match '(?i)(-\d{5}-of-\d{5}|\.\d{5}-of-\d{5})') { return $false }
    return $true
}
function Get-HubRevision([object]$Details, [string]$Requested) {
    $sha = [string](Get-HubOptional $Details 'sha')
    if ($sha -notmatch '^[0-9a-f]{40}$') { throw 'Hugging Face did not return an immutable 40-character commit SHA.' }
    if ($Requested -and $Requested -notmatch '^[0-9a-f]{40}$') { throw 'Revision must be an immutable 40-character commit SHA.' }
    if ($Requested -and $Requested -ne $sha) { throw 'Requested revision is not the repository commit returned by Hugging Face.' }
    $sha
}
function Get-HubFiles([string]$RepoId, [string]$Revision) {
    if ($RepoId -notmatch '^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$') { throw 'RepoId must be owner/name.' }
    if ($RepoId.Split('/') | Where-Object { $_ -in @('.','..') }) { throw 'Invalid repository path.' }
    if ($Revision -and $Revision -notmatch '^[0-9a-f]{40}$') { throw 'Invalid repository revision.' }
    $uri = "https://huggingface.co/api/models/$RepoId"
    if ($Revision) { $uri += '/revision/' + $Revision }
    $uri += '?blobs=true'
    $details = Invoke-HubApi $uri
    $commit = Get-HubRevision $details $Revision
    $files = @((Get-HubOptional $details 'siblings') | ForEach-Object {
        $name = [string](Get-HubOptional $_ 'rfilename')
        $lfs = Get-HubOptional $_ 'lfs'
        $sha = [string](Get-HubOptional $lfs 'sha256'); $size = Get-HubOptional $lfs 'size'
        if ((Test-HubSingleGguf $name) -and $lfs -and ($sha -match '^[0-9a-f]{64}$') -and $size -and [int64]$size -gt 0) {
            [pscustomobject]@{ filename=$name; size=[int64]$size; sha256=$sha.ToLowerInvariant(); compatible=$true }
        }
    })
    [pscustomobject]@{ repo=$RepoId; revision=$commit; modelId=$RepoId; pipelineTag=(Get-HubOptional $details 'pipeline_tag'); tags=@((Get-HubOptional $details 'tags')); files=$files }
}
function Invoke-ModelHub([string]$Action, [string]$InstallRoot, [string]$Query, [string]$Task, [string]$Sort, [string]$License, [string]$Cursor, [int]$Page, [int]$PageSize, [string]$RepoId, [string]$Revision, [string]$Filename, [string]$LocalPath, [switch]$Resume) {
    if ($Page -lt 1) { $Page = 1 }; if ($PageSize -lt 1) { $PageSize = 20 }; if ($PageSize -gt 50) { $PageSize = 50 }
    if ($Action -eq 'Search') {
        if (!$Sort) { $Sort = 'downloads' }
        if ($Sort -notin @('downloads','likes','lastModified','trendingScore','createdAt')) { throw 'Unsupported Hugging Face sort order.' }
        if ($Task -and $Task -notmatch '^[a-z0-9-]+$') { throw 'Invalid Hugging Face task.' }
        if ($License -and $License -notmatch '^[a-z0-9.-]+$') { throw 'Invalid Hugging Face license.' }
        if ($Page -gt 1 -and !$Cursor) { throw 'Continue from the previous search page.' }
        if ($Cursor.Length -gt 4096) { throw 'Search cursor is too long.' }
        $terms = @('filter=gguf','gated=false',"sort=$Sort",'direction=-1',"limit=$PageSize",'full=true')
        if ($Query) { $terms += 'search=' + [Uri]::EscapeDataString($Query) }
        if ($Task) { $terms += "pipeline_tag=$Task" }
        if ($License) { $terms += 'filter=' + [Uri]::EscapeDataString("license:$License") }
        if ($Cursor) { $terms += 'cursor=' + [Uri]::EscapeDataString($Cursor) }
        $uri = 'https://huggingface.co/api/models?' + ($terms -join '&')
        $response = Invoke-WebRequest -UseBasicParsing -Uri $uri -Method Get -TimeoutSec 30
        $rows = $response.Content | ConvertFrom-Json
        $nextCursor = ''
        foreach ($link in @($response.Headers['Link'])) {
            if ($link -match '<([^>]+)>\s*;\s*rel="?next') {
                $next = [Uri]$matches[1]
                if ($next.Scheme -eq 'https' -and $next.Host -eq 'huggingface.co' -and $next.AbsolutePath -eq '/api/models' -and
                    $next.Query -match '(?:\?|&)cursor=([^&]+)') { $nextCursor = [Uri]::UnescapeDataString($matches[1]) }
            }
        }
        $results = foreach ($row in $rows) {
            if ((Get-HubOptional $row 'private') -or (Get-HubOptional $row 'gated')) { continue }
            [pscustomobject]@{
                repo=(Get-HubOptional $row 'id'); downloads=(Get-HubOptional $row 'downloads'); likes=(Get-HubOptional $row 'likes')
                pipelineTag=(Get-HubOptional $row 'pipeline_tag'); tags=@((Get-HubOptional $row 'tags'))
            }
        }
        return [pscustomobject]@{ok=$true; action='Search'; page=$Page; nextCursor=$nextCursor; results=@($results)}
    }
    if ($Action -eq 'Files') { return [pscustomobject]@{ok=$true; action='Files'; details=Get-HubFiles $RepoId $Revision} }
    if ($Action -in @('HubPlan','HubDownload')) {
        if (!$RepoId -or !$Filename) { throw 'RepoId and Filename are required.' }
        $details = Get-HubFiles $RepoId $Revision; $file = @($details.files | Where-Object filename -eq $Filename)
        if ($file.Count -ne 1) { throw 'Filename is not a compatible single-file GGUF in the immutable repository revision.' }
        if ($Filename -match '(^|/|\\)\.\.($|/|\\)' -or [IO.Path]::IsPathRooted($Filename)) { throw 'Filename contains an unsafe path segment.' }
        foreach ($segment in $Filename.Split('/')) {
            if ($segment -notmatch '^[A-Za-z0-9_][A-Za-z0-9_. +()-]*$' -or
                $segment -match '[. ]$|^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { throw 'The model filename cannot be used safely on Windows.' }
        }
        $f = $file[0]
        $destination = Join-Path $InstallRoot ('models/hub/' + $RepoId + '/' + $details.revision + '/' + $Filename)
        $urlName = ($Filename.Split('/') | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
        $url = "https://huggingface.co/$RepoId/resolve/$($details.revision)/$($urlName)?download=true"
        $plan = [pscustomobject]@{ok=$true; action='HubPlan'; repo=$RepoId; revision=$details.revision; filename=$Filename; path=$destination; url=$url; size=$f.size; sha256=$f.sha256}
        if ($Action -eq 'HubDownload') {
            if (!(Test-Path -LiteralPath $destination -PathType Leaf)) {
                Assert-StationChatDownloadFits -InstallRoot $InstallRoot -ModelBytes $f.size
            }
            $transfer = Invoke-AIStationModelTransfer -Url $url -Destination $destination -Size $f.size -Sha256 $f.sha256 -Resume:$Resume
            $plan.action = 'HubDownload'
            $plan | Add-Member -NotePropertyName verified -NotePropertyValue $transfer.verified
            $plan | Add-Member -NotePropertyName alreadyPresent -NotePropertyValue $transfer.alreadyPresent
        }
        return $plan
    }
    throw "Unknown model hub action: $Action"
}
