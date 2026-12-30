[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallRoot,
    [Parameter(Mandatory)][string]$AudioFile
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
try {
    . (Join-Path $PSScriptRoot 'Ports.ps1')
    $audio = Get-Item -LiteralPath $AudioFile
    $mime = @{
        '.wav'='audio/wav'; '.mp3'='audio/mpeg'; '.m4a'='audio/mp4'
        '.flac'='audio/flac'; '.ogg'='audio/ogg'; '.webm'='audio/webm'
    }[$audio.Extension.ToLowerInvariant()]
    if ($audio.PSIsContainer -or !$mime -or $audio.Length -le 0 -or $audio.Length -gt 100MB) {
        throw 'Choose a supported audio file between 1 byte and 100 MiB.'
    }
    $ports = Get-AIStationNativePorts -InstallRoot $InstallRoot
    Add-Type -AssemblyName System.Net.Http
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $handler.UseProxy = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromMinutes(10)
    $container = [Net.Http.MultipartFormDataContent]::new()
    $response = $null
    try {
        $container.Add([Net.Http.StringContent]::new('ai-station-asr'),'model')
        $inputStream = [IO.File]::OpenRead($audio.FullName)
        $upload = [Net.Http.StreamContent]::new($inputStream)
        $upload.Headers.ContentType = [Net.Http.Headers.MediaTypeHeaderValue]::new($mime)
        $container.Add($upload,'file','recording' + $audio.Extension.ToLowerInvariant())
        $response = $client.PostAsync("http://127.0.0.1:$($ports.asr)/v1/audio/transcriptions",$container).GetAwaiter().GetResult()
        if (!$response.IsSuccessStatusCode) {
            switch ([int]$response.StatusCode) {
                404 { throw 'Speech recognition is unavailable. Check that the local core and speech models are installed.' }
                413 { throw 'The recording exceeds the local speech service upload limit.' }
                default { throw "The local speech service returned HTTP $([int]$response.StatusCode)." }
            }
        }
        $result = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
        if (!$result.PSObject.Properties['text']) { throw 'The local speech service did not return a transcript.' }
        [pscustomobject]@{ok=$true;text=(([string]$result.text -replace '^language [^<\r\n]+<asr_text>','').Trim())} | ConvertTo-Json -Compress
    } finally {
        if ($response) { $response.Dispose() }
        $container.Dispose()
        $client.Dispose()
    }
} catch {
    [pscustomobject]@{ok=$false;error=$_.Exception.Message} | ConvertTo-Json -Compress
    exit 2
}
