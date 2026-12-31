# Progress and streaming-download helpers for the Windows installer.
# Dot-source this file from Packages.ps1; keep protocol output on stdout only.

function Write-AIStationInstallProgress {
    param(
        [Parameter(Mandatory)][string]$Phase,
        [Parameter(Mandatory)][string]$Label,
        [long]$ReceivedBytes = 0,
        [long]$TotalBytes = -1,
        [long]$BytesPerSecond = 0
    )
    if ($env:AI_STATION_SETUP_PROGRESS -ne '1') { return }
    # Labels originate from the pinned local manifest. Remove delimiters in
    # case a future manifest entry is malformed; never expose a URL or token.
    $safeLabel = ($Label -replace '[\r\n|]', '_')
    [Console]::WriteLine(('AISTATION_PROGRESS|{0}|{1}|{2}|{3}|{4}' -f
        $Phase, $safeLabel, [long]$ReceivedBytes, [long]$TotalBytes, [long]$BytesPerSecond))
}

function Get-AIStationPackageLabel {
    param($Package)
    $name = [IO.Path]::GetFileName(([uri]$Package.url).AbsolutePath)
    if ([string]::IsNullOrWhiteSpace($name)) { return 'package' }
    return $name
}

function Invoke-AIStationStreamingDownload {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string]$Label,
        [long]$TotalBytes = -1
    )
    $parent = Split-Path -Parent $Destination
    $null = New-Item -ItemType Directory -Force -Path $parent
    $ErrorActionPreference = 'Stop'
    $client = $null; $response = $null; $input = $null; $output = $null
    $lastProgress = [Diagnostics.Stopwatch]::StartNew()
    $ownsDestination = $false
    $completed = $false
    try {
        if (Test-Path -LiteralPath $Destination) { throw "Download staging file already exists: $Destination" }
        try { Add-Type -AssemblyName System.Net.Http -ErrorAction Stop } catch {}
        $client = [Net.Http.HttpClient]::new()
        $client.Timeout = [TimeSpan]::FromMinutes(30)
        $headersDeadline = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(60))
        try {
            $response = $client.GetAsync($Uri,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$headersDeadline.Token).GetAwaiter().GetResult()
        } finally { $headersDeadline.Dispose() }
        if (!$response.IsSuccessStatusCode) { throw "Package download returned HTTP status $([int]$response.StatusCode)." }
        $length = $response.Content.Headers.ContentLength
        if ($length -and $TotalBytes -gt 0 -and $length -ne $TotalBytes) { throw 'Package size does not match the pinned release.' }
        if ($length -and $TotalBytes -lt 0) { $TotalBytes = [long]$length }
        $input = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $output = [IO.File]::Open($Destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $ownsDestination = $true
        $buffer = New-Object byte[] (1024 * 1024)
        [long]$received = 0
        [long]$lastReceived = 0
        [long]$rate = 0
        $lastProgress.Restart()
        Write-AIStationInstallProgress 'download' $Label 0 $TotalBytes 0
        while (($read = $input.Read($buffer,0,$buffer.Length)) -gt 0) {
            $output.Write($buffer,0,$read)
            $received += $read
            if ($lastProgress.Elapsed.TotalSeconds -ge 0.75) {
                $rate = [long][Math]::Floor(($received - $lastReceived) / $lastProgress.Elapsed.TotalSeconds)
                Write-AIStationInstallProgress 'download' $Label $received $TotalBytes $rate
                $lastReceived = $received
                $lastProgress.Restart()
            }
        }
        $output.Flush()
        if ($TotalBytes -gt 0 -and $received -ne $TotalBytes) {
            throw "Package download length mismatch: received $received bytes, expected $TotalBytes bytes."
        }
        if ($received -gt $lastReceived) {
            $rate = [long][Math]::Floor(($received - $lastReceived) / [Math]::Max(0.001,$lastProgress.Elapsed.TotalSeconds))
        }
        Write-AIStationInstallProgress 'download' $Label $received $TotalBytes $rate
        $completed = $true
        return $Destination
    } finally {
        if ($output) { $output.Dispose() }
        if ($input) { $input.Dispose() }
        if ($response) { $response.Dispose() }
        if ($client) { $client.Dispose() }
        if ($ownsDestination -and !$completed) {
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        }
    }
}
