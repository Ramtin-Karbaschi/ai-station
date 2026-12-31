$aiStationPortContractPath = Join-Path $PSScriptRoot '../../workstation-ports.json'
$aiStationPortContract = Get-Content -LiteralPath $aiStationPortContractPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($aiStationPortContract.schemaVersion -ne 1 -or !$aiStationPortContract.windows) {
    throw 'The Windows workstation port contract is missing or unsupported.'
}

function Get-AIStationNativePortDefaults {
    $ports = [ordered]@{}
    foreach ($entry in $aiStationPortContract.windows.PSObject.Properties) {
        $ports[$entry.Name] = [int]$entry.Value
    }
    $ports
}

function Confirm-AIStationNativePorts {
    param([System.Collections.IDictionary]$Ports)
    $result = Get-AIStationNativePortDefaults
    foreach ($name in $Ports.Keys) {
        if (!$result.Contains($name)) { throw "Unknown port setting $name." }
        $port = 0
        if (![int]::TryParse([string]$Ports[$name], [ref]$port) -or $port -lt 1024 -or $port -gt 65535) {
            throw "Port $name must be a whole number between 1024 and 65535."
        }
        $result[$name] = $port
    }
    $unique = @($result.Values | Select-Object -Unique)
    if ($unique.Count -ne $result.Count) { throw 'Each service needs a distinct port.' }
    if ($result.n8n -eq 65535 -or ($result.n8n + 1) -in $result.Values) {
        throw 'n8n also needs the next port for its loopback task broker.'
    }
    return $result
}

function Get-AIStationNativePorts {
    param([Parameter(Mandatory)][string]$InstallRoot)
    $path = Join-Path $InstallRoot 'state/windows/ports.json'
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return (Get-AIStationNativePortDefaults) }
    $stored = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($stored -isnot [pscustomobject]) { throw 'The Windows port settings must contain an object.' }
    $values = @{}
    foreach ($property in $stored.PSObject.Properties) { $values[$property.Name] = $property.Value }
    Confirm-AIStationNativePorts -Ports $values
}

function Enter-AIStationConfigurationLock {
    param([Parameter(Mandatory)][string]$InstallRoot)
    $root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\').ToLowerInvariant()
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $rootHash = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::Unicode.GetBytes($root))).Replace('-','')
    } finally { $hash.Dispose() }
    $mutex = [Threading.Mutex]::new($false,"Local\AIStation-ModelMutation-$rootHash")
    try {
        try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (!$owned) { throw 'Another model or port configuration change is in progress. Try again shortly.' }
        return $mutex
    } catch {
        $mutex.Dispose()
        throw
    }
}

function Get-AIStationCompanionPortConflicts {
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Ports
    )
    $path = Join-Path $InstallRoot 'state/windows/profile.json'
    $conflicts = @{}
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return $conflicts }
    try {
        $profile = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($profile -isnot [pscustomobject]) { throw 'Expected a configuration object.' }
    } catch {
        throw "Cannot check companion model ports: $($_.Exception.Message)"
    }
    foreach ($model in $profile.ConcurrentModels) {
        $modelPort = 0
        if (![int]::TryParse([string]$model.Port,[ref]$modelPort)) { continue }
        $name = if ($model.Name) { [string]$model.Name } else { 'unnamed model' }
        foreach ($key in $Ports.Keys) {
            if ($Ports[$key] -eq $modelPort) {
                $conflicts[$key] = "Port $modelPort is reserved for companion model $name."
            }
        }
        if ($Ports.Contains('n8n') -and ([int]$Ports['n8n'] + 1) -eq $modelPort) {
            $conflicts['n8n'] = "n8n needs port $modelPort for its task broker, but it is reserved for companion model $name."
        }
    }
    return $conflicts
}

function Save-AIStationNativePorts {
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Ports
    )
    $validated = Confirm-AIStationNativePorts -Ports $Ports
    $lock = Enter-AIStationConfigurationLock -InstallRoot $InstallRoot
    try {
        $conflicts = Get-AIStationCompanionPortConflicts -InstallRoot $InstallRoot -Ports $validated
        if ($conflicts.Count) { throw ($conflicts.Values -join ' ') }
        $directory = Join-Path $InstallRoot 'state/windows'
        [void][IO.Directory]::CreateDirectory($directory)
        $path = Join-Path $directory 'ports.json'
        $temporary = "$path.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            [IO.File]::WriteAllText($temporary, ($validated | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                $backup = "$temporary.previous"
                [IO.File]::Replace($temporary, $path, $backup)
                Remove-Item -LiteralPath $backup -ErrorAction SilentlyContinue
            } else {
                [IO.File]::Move($temporary, $path)
            }
        } finally {
            if (Test-Path -LiteralPath $temporary -PathType Leaf) { Remove-Item -LiteralPath $temporary }
        }
    } finally {
        $lock.ReleaseMutex()
        $lock.Dispose()
    }
    return $validated
}
