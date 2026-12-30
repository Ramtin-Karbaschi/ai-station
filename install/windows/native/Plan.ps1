function Get-AIStationNativeCatalog {
    param([string]$Path = (Join-Path $PSScriptRoot 'Components.json'))
    $parsed = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $items = @($parsed)
    $map = @{}
    foreach ($item in $items) {
        if ($item.id -isnot [string] -or $item.id -cnotmatch '^[a-z][a-z0-9-]*$' -or $map.ContainsKey($item.id)) {
            throw 'Invalid or duplicate component ID'
        }
        foreach ($field in @('name','description','category')) {
            if ($item.$field -isnot [string] -or [string]::IsNullOrWhiteSpace($item.$field)) { throw "Invalid $field for $($item.id)" }
        }
        if ($item.required -isnot [bool] -or $item.available -isnot [bool] -or
            $item.dependsOn -isnot [array] -or $item.profiles -isnot [array]) { throw "Invalid metadata for $($item.id)" }
        foreach ($profile in $item.profiles) {
            if ($profile -cnotin @('Daily','Development')) { throw "Invalid profile for $($item.id)" }
        }
        if ($item.PSObject.Properties.Name -contains 'installId' -and
            ($item.installId -isnot [string] -or $item.installId -cnotmatch '^[a-z][a-z0-9-]*$')) {
            throw "Invalid installId for $($item.id)"
        }
        if (!$item.available -and ($item.PSObject.Properties.Name -notcontains 'disabledReason' -or
            $item.disabledReason -isnot [string] -or [string]::IsNullOrWhiteSpace($item.disabledReason))) {
            throw "Unavailable component $($item.id) must explain why no installer is shipped"
        }
        if ($item.PSObject.Properties.Name -contains 'deferredReason' -and
            ($item.deferredReason -isnot [string] -or [string]::IsNullOrWhiteSpace($item.deferredReason))) {
            throw "Invalid deferredReason for $($item.id)"
        }
        $map[$item.id] = $item
    }
    $visiting = @{}
    $visited = @{}
    function Test-NativeDependency([string]$Id) {
        if ($visiting.ContainsKey($Id)) { throw "Dependency cycle at $Id" }
        if ($visited.ContainsKey($Id)) { return }
        $visiting[$Id] = $true
        $seen = @{}
        foreach ($dep in $map[$Id].dependsOn) {
            if ($dep -isnot [string] -or $dep -cnotmatch '^[a-z][a-z0-9-]*$' -or !$map.ContainsKey($dep) -or $seen.ContainsKey($dep)) {
                throw "Invalid dependency for $Id"
            }
            $seen[$dep] = $true
            Test-NativeDependency $dep
        }
        $visiting.Remove($Id)
        $visited[$Id] = $true
    }
    foreach ($item in $items) { Test-NativeDependency $item.id }
    foreach ($item in $items) {
        if ($item.required -and !$item.available) { throw "Required component $($item.id) is unavailable" }
    }
    $items
}

function Get-AIStationNativePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Daily','Development','Custom')][string]$Profile,
        [AllowEmptyCollection()][string[]]$Components,
        [string]$InstallRoot
    )
    $catalog = @(Get-AIStationNativeCatalog)
    $map = @{}
    foreach ($item in $catalog) { $map[$item.id] = $item }
    $selected = @($catalog | Where-Object required | ForEach-Object id)
    if ($PSBoundParameters.ContainsKey('Components')) {
        foreach ($id in $Components) {
            if ([string]::IsNullOrWhiteSpace($id) -or !$map.ContainsKey($id)) { throw "Unknown component: $id" }
            $selected += $map[$id].id
        }
    } elseif ($Profile -ne 'Custom') {
        $selected += @($catalog | Where-Object { $_.available -and $_.profiles -contains $Profile } | ForEach-Object id)
    }
    $ordered = [System.Collections.Generic.List[object]]::new()
    $visited = @{}
    function Add-NativeDependency([string]$Id) {
        if ($visited.ContainsKey($Id)) { return }
        $visited[$Id] = $true
        foreach ($dep in $map[$Id].dependsOn) { Add-NativeDependency $dep }
        $ordered.Add($map[$Id])
    }
    foreach ($id in $selected) { Add-NativeDependency $id }
    [pscustomobject]@{
        Profile = (@{ daily = 'Daily'; development = 'Development'; custom = 'Custom' })[$Profile.ToLowerInvariant()]
        Components = @($ordered.ToArray())
        Unavailable = @($ordered | Where-Object { !$_.available })
    }
}
