$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../install/windows/native/Packages.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) "ai-station-packages-test-$([guid]::NewGuid().ToString('N'))"
try {
    $estimate = Get-AIStationSpaceEstimate @('llama-cpp','litellm')
    if ($estimate.InstallBytes -lt 1GB -or $estimate.DownloadBytes -le 0) { throw 'Missing space allowance.' }
    $failed = $false
    try {
        Test-AIStationSpace $root $root ([pscustomobject]@{ InstallBytes = [long]1PB; DownloadBytes = [long]1PB })
    } catch { $failed = $true }
    if (!$failed) { throw 'Insufficient space was accepted.' }
    $null = New-Item -ItemType Directory -Path $root
    $source = Join-Path $root 'source'
    $null = New-Item -ItemType Directory -Path $source
    Set-Content -LiteralPath (Join-Path $source 'llama-server.exe') -Value 'fixture'
    $archive = Join-Path $root 'fixture.zip'
    Compress-Archive -Path (Join-Path $source '*') -DestinationPath $archive
    $hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
    $package = [pscustomobject]@{ url = 'https://example.invalid/fixture.zip'; sha256 = $hash }
    $destination = Join-Path $root 'runtime'
    Install-AIStationArchive $package $root $destination 'llama-server.exe'
    if (!(Test-Path -LiteralPath (Join-Path $destination 'llama-server.exe'))) { throw 'Archive was not published.' }
    Install-AIStationArchive $package $root $destination 'llama-server.exe'
    $bad = [pscustomobject]@{ url = 'https://example.invalid/fixture.zip'; sha256 = ('0' * 64) }
    $failed = $false
    try { $null = Get-AIStationVerifiedDownload $bad $root } catch { $failed = $true }
    if (!$failed) { throw 'Corrupt cached archive was accepted.' }
    $failed = $false
    try { Install-AIStationArchive $package $root (Join-Path $root 'missing') 'missing.exe' } catch { $failed = $true }
    if (!$failed -or (Test-Path -LiteralPath (Join-Path $root 'missing'))) { throw 'Incomplete archive was published.' }

    $mediaEstimate = Get-AIStationSpaceEstimate @('comfyui')
    if ($mediaEstimate.InstallBytes -lt 4609171909 -or $mediaEstimate.DownloadBytes -lt 2061674932) { throw 'Missing media runtime space allowance.' }
    $portable = Join-Path $source 'ComfyUI_windows_portable'
    $null = New-Item -ItemType Directory -Path (Join-Path $portable 'python_embeded'),(Join-Path $portable 'ComfyUI') -Force
    Set-Content -LiteralPath (Join-Path $portable 'python_embeded/python.exe') -Value 'python fixture'
    Set-Content -LiteralPath (Join-Path $portable 'ComfyUI/main.py') -Value 'main fixture'
    $tar = Join-Path ([Environment]::SystemDirectory) 'tar.exe'
    $portableArchive = Join-Path $root 'fixture-portable.tar'
    & $tar --create --file $portableArchive --directory $source 'ComfyUI_windows_portable'
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the portable package fixture.' }
    $extractor = Join-Path $root 'fixture-extractor.cmd'
    @'
@echo off
set "destination=%~6"
"%SystemRoot%\System32\tar.exe" --extract --file "%~7" --directory "%destination:~2%"
exit /b %errorlevel%
'@ | Set-Content -LiteralPath $extractor -Encoding ASCII
    $portablePackage = [pscustomobject]@{
        url = 'https://example.invalid/fixture-portable.tar'
        sha256 = (Get-FileHash -LiteralPath $portableArchive -Algorithm SHA256).Hash
        extractor = @{
            url = 'https://example.invalid/fixture-extractor.cmd'
            sha256 = (Get-FileHash -LiteralPath $extractor -Algorithm SHA256).Hash
        }
    }
    $mediaDestination = Join-Path $root 'comfyui'
    Install-AIStationComfyPackage $portablePackage $root $mediaDestination
    if (!(Test-Path -LiteralPath (Join-Path $mediaDestination 'ComfyUI/main.py'))) { throw 'Portable layout was not published.' }
    Install-AIStationComfyPackage $portablePackage $root $mediaDestination
    if (Get-ChildItem -LiteralPath $root -Directory -Filter 'comfyui.stage-*') { throw 'Portable extraction staging was left behind.' }

    $ffmpegBin = Join-Path $source 'ffmpeg-n9.1-test/bin'
    $null = New-Item -ItemType Directory -Path $ffmpegBin -Force
    Set-Content -LiteralPath (Join-Path $ffmpegBin 'ffmpeg.exe') -Value 'ffmpeg fixture'
    Set-Content -LiteralPath (Join-Path $ffmpegBin 'ffprobe.exe') -Value 'ffprobe fixture'
    $ffmpegArchive = Join-Path $root 'fixture-ffmpeg.zip'
    Compress-Archive -Path (Join-Path $source 'ffmpeg-n9.1-test') -DestinationPath $ffmpegArchive
    $ffmpegPackage = [pscustomobject]@{
        url = 'https://example.invalid/fixture-ffmpeg.zip'
        sha256 = (Get-FileHash -LiteralPath $ffmpegArchive -Algorithm SHA256).Hash
        executables = @('bin/ffmpeg.exe','bin/ffprobe.exe')
    }
    $ffmpegDestination = Join-Path $root 'ffmpeg'
    Install-AIStationFfmpegPackage $ffmpegPackage $root $ffmpegDestination
    if (!(Test-Path -LiteralPath (Join-Path $ffmpegDestination 'bin/ffmpeg.exe')) -or
        !(Test-Path -LiteralPath (Join-Path $ffmpegDestination 'bin/ffprobe.exe'))) { throw 'FFmpeg tools were not published.' }
    Install-AIStationFfmpegPackage $ffmpegPackage $root $ffmpegDestination
    if (Get-ChildItem -LiteralPath $root -Directory -Filter 'ffmpeg.stage-*') { throw 'FFmpeg extraction staging was left behind.' }

    $failed = $false
    try { Install-AIStationNativePackages -InstallRoot $root -Components @('invalid') } catch { $failed = $true }
    if (!$failed) { throw 'Unknown component was accepted.' }
    'Native package tests passed.'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
