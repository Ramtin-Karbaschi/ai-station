function Get-StationModelProfile([string]$Root) {
    $path = Join-Path $Root 'state/windows/profile.json'
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
    }
}

function Get-StationModelEntries([string]$ModelsRoot) {
    if (!(Test-Path -LiteralPath $ModelsRoot -PathType Container)) { return }
    $start = Get-Item -LiteralPath $ModelsRoot -Force
    if ($start.Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($start.FullName)
    while ($pending.Count) {
        foreach ($entry in Get-ChildItem -LiteralPath $pending.Pop() -Force) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry.PSIsContainer) { $pending.Push($entry.FullName); continue }
            if ($entry.Extension -in @('.gguf','.safetensors','.onnx')) { $entry }
        }
    }
}

function Test-StationGguf([string]$Path) {
    $stream = [IO.File]::Open($Path,'Open','Read','ReadWrite')
    $magic = New-Object byte[] 4
    try { return $stream.Read($magic,0,4) -eq 4 -and [Text.Encoding]::ASCII.GetString($magic) -ceq 'GGUF' }
    finally { $stream.Dispose() }
}

function ConvertTo-StationModelEntry($File,[string]$ModelsRoot,$Profile) {
    $relative = $File.FullName.Substring($ModelsRoot.Length).TrimStart('\')
    $features = $relative -split '[\\/]'
    $group = if ($features.Length -gt 1) { $features[0] } else { '' }
    $category = 'Support files'
    $engine = 'Model weights'
    switch -Regex ($group) {
        '^comfyui$' { $engine='ComfyUI'; $category='Media assets'; break }
        '^asr$' { $engine='Speech recognition'; $category='Speech and retrieval'; break }
        '^voice$' { $engine='Piper'; $category='Speech and retrieval'; break }
        '^(retrieval|embedding|reranker)$' { $engine='Retrieval'; $category='Speech and retrieval'; break }
        default {
            if ($File.Extension -eq '.gguf' -and $File.Name -notmatch '(?i)(mmproj|projector|clip|tokenizer|vocab|[.-]\d{5}-of-\d{5})') {
                try { if (Test-StationGguf $File.FullName) { $engine='llama.cpp'; $category='Chat models' } } catch { }
            }
        }
    }
    $active = [bool]($Profile.Model -and [IO.Path]::GetFullPath([string]$Profile.Model) -eq $File.FullName)
    $protected = ''
    if ($active) { $protected = 'Choose a different chat model and restart the core before removing this file.' }
    elseif (@($Profile.Projector,$Profile.AsrProjector,$Profile.AsrModel) -contains $File.FullName) {
        $protected = 'The current runtime profile references this file.'
    } elseif (@($Profile.ConcurrentModels | ForEach-Object Path) -contains $File.FullName) {
        $protected = 'Clear the companion model and restart core before removing this file.'
    } elseif ($category -eq 'Speech and retrieval') {
        $protected = 'This asset belongs to a managed speech or retrieval service.'
    }
    $warning = if ($category -eq 'Media assets') { 'Workflows that use this asset will require it to be installed again.' }
    elseif ($category -eq 'Support files') { 'Models that use this support file may stop working.' } else { '' }
    [pscustomobject]@{
        path=$File.FullName; relativePath=$relative; filename=$File.Name; size=[long]$File.Length
        runtime=$engine; category=$category; active=$active; canActivate=($category -eq 'Chat models')
        compatible=($category -eq 'Chat models'); removable=!$protected; removalReason=$protected; removalWarning=$warning
    }
}

function Get-StationLocalModels([string]$Root) {
    $modelRoot = [IO.Path]::GetFullPath((Join-Path $Root 'models')).TrimEnd('\')
    $profile = Get-StationModelProfile $Root
    $splitModels = @{}
    $items = @(
        foreach ($file in Get-StationModelEntries $modelRoot) {
            $entry = ConvertTo-StationModelEntry $file $modelRoot $profile
            if ($entry.category -eq 'Support files' -and
                $file.Name -match '^(?<name>.+?)(?<separator>[.-])(?<part>\d{5})-of-(?<total>\d{5})\.gguf$') {
                $name = $Matches.name
                $part = [int]$Matches.part
                $total = [int]$Matches.total
                if ($total -gt 1 -and $part -ge 1 -and $part -le $total) {
                    $key = "$($file.DirectoryName)|$name|$($Matches.separator)|$total"
                    if (!$splitModels.ContainsKey($key)) {
                        $splitModels[$key] = @{ Name=$name; Total=$total; Files=@{}; Valid=0 }
                    }
                    $set = $splitModels[$key]
                    if (!$set.Files.ContainsKey($part)) {
                        $set.Files[$part] = $entry
                        try { if (Test-StationGguf $entry.path) { $set.Valid++ } } catch {}
                        continue
                    }
                }
            }
            $entry
        }
        foreach ($set in $splitModels.Values) {
            $parts = @($set.Files.GetEnumerator() | Sort-Object Key | ForEach-Object Value)
            $anchor = $parts[0]
            $complete = ($set.Valid -eq $set.Total)
            $note = if ($complete) { "All $($set.Total) parts are present. Capacity is checked before activation." }
                else { "$($set.Valid)/$($set.Total) valid GGUF parts found. This set is incomplete or unreadable." }
            [pscustomobject]@{
                path=$anchor.path; relativePath=(Split-Path $anchor.relativePath); filename=$set.Name
                size=[long](($parts | Measure-Object size -Sum).Sum)
                runtime='llama.cpp'; category='Chat models'; active=[bool]($parts | Where-Object active)
                canActivate=$complete; compatible=$complete; removable=$false; removalReason=$note; removalWarning=''
                inventoryNote=$note; partCount=$parts.Count; expectedParts=$set.Total; complete=$complete
            }
        }
    )
    [pscustomobject]@{
        ok=$true; action='Installed'; managedRoot=$modelRoot; activePath=$profile.Model; models=$items
        chatCount=@($items | Where-Object category -eq 'Chat models').Count
        assetCount=@($items | Where-Object category -ne 'Chat models').Count
    }
}

function Get-StationManagedModel([string]$Root,[string]$LocalPath) {
    $modelRoot = [IO.Path]::GetFullPath((Join-Path $Root 'models')).TrimEnd('\')
    if (!$LocalPath -or ![IO.Path]::IsPathRooted($LocalPath)) { throw 'Choose a local model from the installed list.' }
    $path = [IO.Path]::GetFullPath($LocalPath)
    if (!$path.StartsWith($modelRoot + '\',[StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetExtension($path) -notin @('.gguf','.safetensors','.onnx')) { throw 'This file is outside the managed model folder.' }
    $file = Get-Item -LiteralPath $path -Force
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Only regular local model files can be changed.'
    }
    $directory = $file.Directory
    while ($directory -and ($directory.FullName -eq $modelRoot -or $directory.FullName.StartsWith($modelRoot + '\',[StringComparison]::OrdinalIgnoreCase))) {
        if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'A model folder points outside this installation.' }
        $directory = $directory.Parent
    }
    $file
}

function Remove-StationLocalModel([string]$Root,[string]$LocalPath) {
    $file = Get-StationManagedModel $Root $LocalPath
    $profile = Get-StationModelProfile $Root
    $entry = ConvertTo-StationModelEntry $file (Join-Path $Root 'models') $profile
    if (!$entry.removable) { throw $entry.removalReason }
    $rootPrefix = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $running = Get-CimInstance -ClassName Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue
    foreach ($process in $running) {
        if (!$process.ExecutablePath -or !$process.ExecutablePath.StartsWith($rootPrefix,[StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($process.CommandLine -and $process.CommandLine.IndexOf($entry.path,[StringComparison]::OrdinalIgnoreCase) -ge 0) {
            throw 'The core still has this model loaded. Restart it with a different model first.'
        }
    }
    $exclusive = [IO.File]::Open($entry.path,'Open','ReadWrite','None')
    $exclusive.Dispose()
    # The operation targets only the single file selected and confirmed by the operator.
    [IO.File]::Delete($entry.path)
    if (Test-Path -LiteralPath $entry.path) { throw 'The model file could not be removed.' }
    [pscustomobject]@{ok=$true;action='RemoveLocal';filename=$entry.filename;removedBytes=$entry.size}
}
