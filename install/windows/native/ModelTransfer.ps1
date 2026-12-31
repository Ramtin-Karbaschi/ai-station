. (Join-Path $PSScriptRoot 'InstallProgress.ps1')

function Write-StationModelTransferProgress {
    param([hashtable]$Meter,[long]$Position,[switch]$Force)
    if (!$Meter) { return }
    $elapsed = $Meter.clock.Elapsed.TotalSeconds
    $interval = $elapsed - $Meter.lastTime
    if (!$Force -and $interval -lt 0.75) { return }
    $rate = if ($interval -gt 0) { [long][Math]::Max(0, ($Position - $Meter.lastPosition) / $interval) } else { 0L }
    Write-AIStationInstallProgress download $Meter.label $Position $Meter.size $rate
    $Meter.lastTime = $elapsed
    $Meter.lastPosition = $Position
}

function Receive-StationModelRanges {
    param([Uri]$Uri,[string]$Partial,[long]$Size,[long]$Offset,[IO.DriveInfo]$Drive,[hashtable]$Meter)
    Add-Type -AssemblyName System.Net.Http
    $client = [Net.Http.HttpClient]::new()
    $client.Timeout = [TimeSpan]::FromSeconds(60)
    $file = [IO.File]::Open($Partial,'OpenOrCreate','ReadWrite','Read')
    try {
        $file.SetLength($Offset)
        $file.Position = $Offset
        $buffer = New-Object byte[] 1048576
        $failures = 0
        while ($file.Position -lt $Size) {
            if ($Drive.AvailableFreeSpace -lt 4GB) { throw 'Transfer paused to preserve free space on the model drive.' }
            $first = $file.Position
            $last = [long][Math]::Min(($Size-1),($first+64MB-1))
            $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get,$Uri)
            $request.Headers.Range = [Net.Http.Headers.RangeHeaderValue]::new($first,$last)
            $deadline = [Threading.CancellationTokenSource]::new([TimeSpan]::FromMinutes(3))
            $response = $null
            try {
                $response = $client.SendAsync($request,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$deadline.Token).GetAwaiter().GetResult()
                $range = $response.Content.Headers.ContentRange
                if ([int]$response.StatusCode -ne 206 -or !$range -or $range.From -ne $first -or $range.To -ne $last -or $range.Length -ne $Size) {
                    throw 'The provider did not return the requested range for this large model.'
                }
                $source = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                try {
                    while ($file.Position -le $last) {
                        $count = [int][Math]::Min([long]$buffer.Length,($last-$file.Position+1))
                        $received = $source.ReadAsync($buffer,0,$count,$deadline.Token).GetAwaiter().GetResult()
                        if (!$received) { throw 'The model range ended early.' }
                        $file.Write($buffer,0,$received)
                        if ($Meter) { Write-StationModelTransferProgress $Meter $file.Position }
                    }
                    $file.Flush()
                } finally { $source.Dispose() }
                $failures = 0
            } catch {
                $failures++
                if ($failures -ge 3) { throw }
                Start-Sleep -Seconds $failures
            } finally {
                if ($response) { $response.Dispose() }
                $request.Dispose()
                $deadline.Dispose()
            }
        }
    } finally { $file.Dispose(); $client.Dispose() }
}

function Invoke-AIStationModelTransfer {
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][long]$Size,
        [Parameter(Mandatory)][string]$Sha256,
        [switch]$Resume
    )
    $uri = [Uri]$Url
    if (!$uri.IsAbsoluteUri -or $uri.Scheme -ne 'https' -or $uri.Host -ne 'huggingface.co' -or
        $Sha256 -notmatch '^[a-f0-9]{64}$' -or $Size -le 0) { throw 'Expected an HTTPS Hugging Face asset with pinned size and SHA-256.' }

    $destination = [IO.Path]::GetFullPath($Destination)
    $label = [IO.Path]::GetFileName($destination)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $identity = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($destination.ToUpperInvariant()))).Replace('-','') }
    finally { $sha.Dispose() }
    $mutex = [Threading.Mutex]::new($false,"Local\AIStationModelDownload-$identity")
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (!$acquired) { throw 'This model is already being downloaded.' }
        $folder = [IO.Path]::GetDirectoryName($destination)
        [void][IO.Directory]::CreateDirectory($folder)
        $part = "$destination.partial"
        foreach ($candidate in @($destination,$part)) {
            if (Test-Path -LiteralPath $candidate) {
                $item = Get-Item -LiteralPath $candidate -Force
                if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'The model destination or partial file is not a regular file.'
                }
            }
        }
        if (Test-Path -LiteralPath $destination -PathType Leaf) {
            Write-AIStationInstallProgress stage "Verifying existing $label"
            $current = Get-Item -LiteralPath $destination
            if ($current.Length -ne $Size -or (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash -ine $Sha256) {
                throw 'An existing file has different contents. It was kept.'
            }
            return [pscustomobject]@{ path=$destination; size=$Size; sha256=$Sha256; verified=$true; alreadyPresent=$true }
        }

        $offset = if ($Resume -and (Test-Path -LiteralPath $part -PathType Leaf)) { (Get-Item -LiteralPath $part).Length } else { 0L }
        if ($offset -gt $Size) { throw 'Partial model is larger than expected.' }
        $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($destination))
        if (!$drive.IsReady -or $drive.AvailableFreeSpace -lt ($Size - $offset)) { throw 'Insufficient space for this model.' }
        $meter = if ($env:AI_STATION_SETUP_PROGRESS -eq '1' -and $offset -lt $Size) {
            @{clock=[Diagnostics.Stopwatch]::StartNew(); label=$label; size=$Size; lastTime=0.0; lastPosition=$offset}
        }
        if ($meter) { Write-AIStationInstallProgress download $label $offset $Size 0 }
        if ($offset -lt $Size -and $Size -ge 2GB) {
            if ($drive.AvailableFreeSpace -lt ($Size - $offset + 4GB)) { throw 'Insufficient space to keep a 4 GiB disk reserve after downloading.' }
            Receive-StationModelRanges $uri $part $Size $offset $drive $meter
        } elseif ($offset -lt $Size) {
            Add-Type -AssemblyName System.Net.Http
            $client = [Net.Http.HttpClient]::new()
            $client.Timeout = [TimeSpan]::FromSeconds(60)
            $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get,$uri)
            $response = $null
            try {
                if ($offset) { $request.Headers.Range = [Net.Http.Headers.RangeHeaderValue]::new($offset,$null) }
                $response = $client.SendAsync($request,[Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
                $null = $response.EnsureSuccessStatusCode()
                if ($offset -and $response.StatusCode -eq [Net.HttpStatusCode]::OK) {
                    if ($drive.AvailableFreeSpace + $offset -lt $Size) { throw 'Insufficient space to restart this download.' }
                    $offset = 0L
                } elseif ($response.StatusCode -eq [Net.HttpStatusCode]::PartialContent) {
                    $range = $response.Content.Headers.ContentRange
                    if (!$range -or $range.From -ne $offset -or $range.Length -ne $Size) {
                        throw 'Hugging Face returned a different byte range than requested.'
                    }
                }
                $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                try {
                    $mode = if ($offset) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }
                    $output = [IO.File]::Open($part,$mode,[IO.FileAccess]::Write,[IO.FileShare]::Read)
                    try {
                        if ($meter) {
                            $meter.lastPosition = $offset
                            $buffer = New-Object byte[] 1048576
                            while (($read = $stream.Read($buffer,0,$buffer.Length)) -gt 0) {
                                $output.Write($buffer,0,$read)
                                Write-StationModelTransferProgress $meter $output.Position
                            }
                        } else { $stream.CopyTo($output) }
                    } finally { $output.Dispose() }
                } finally { $stream.Dispose() }
            } finally {
                if ($response) { $response.Dispose() }
                $request.Dispose()
                $client.Dispose()
            }
        }
        if ((Get-Item -LiteralPath $part).Length -ne $Size) { throw 'Transfer incomplete. Download again to resume it.' }
        if ($meter) { Write-StationModelTransferProgress $meter $Size -Force }
        Write-AIStationInstallProgress stage "Verifying $label"
        if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ine $Sha256) {
            Move-Item -LiteralPath $part -Destination "$part.invalid-$([Guid]::NewGuid().ToString('N'))"
            throw 'SHA-256 verification failed. The incomplete copy was isolated.'
        }
        [IO.File]::Move($part,$destination)
        [pscustomobject]@{ path=$destination; size=$Size; sha256=$Sha256; verified=$true; alreadyPresent=$false }
    } finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
