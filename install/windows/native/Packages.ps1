# Windows x64 package provisioning. Dot-source this file.
$script:AIStationPackageManifestPath = Join-Path $PSScriptRoot 'packages.json'
$script:AIStationInstallProgressPath = Join-Path $PSScriptRoot 'InstallProgress.ps1'
if (Test-Path -LiteralPath $script:AIStationInstallProgressPath -PathType Leaf) {
    . $script:AIStationInstallProgressPath
} else {
    function Write-AIStationInstallProgress { param([string]$Phase,[string]$Label,[long]$ReceivedBytes=0,[long]$TotalBytes=-1,[long]$BytesPerSecond=0) }
    function Get-AIStationPackageLabel { param($Package); [IO.Path]::GetFileName(([uri]$Package.url).AbsolutePath) }
}

function Get-AIStationSpaceEstimate {
    param([string[]]$Components)
    # Conservative Windows x64 planning allowances in MiB. Includes Python and
    # uv cache for LiteLLM. Actual usage varies with dependency resolution.
    $installed = 0
    $downloads = 0
    if ($Components -contains 'llama-cpp') { $installed += 100; $downloads += 50 }
    if ($Components -contains 'llama-cpp-vulkan') { $installed += 120; $downloads += 35 }
    if ($Components -contains 'litellm') { $installed += 2000; $downloads += 500 }
    if ($Components -contains 'berd') { $downloads += 100 }
    if ($Components -contains 'vscode-continue') { $installed += 850; $downloads += 300 }
    if ($Components -contains 'comfyui') { $installed += 5000; $downloads += 2100 }
    if ($Components -contains 'ffmpeg') { $installed += 500; $downloads += 195 }
    if ($Components -contains 'tether') { $installed += 450; $downloads += 200 }
    if ($Components -contains 'open-webui') { $installed += 3500; $downloads += 1000 }
    if ($Components -contains 'n8n') { $installed += 3200; $downloads += 600 }
    if ($Components -contains 'training') { $installed += 2600; $downloads += 1000 }
    [pscustomobject]@{ InstallBytes = [long]$installed * 1MB; DownloadBytes = [long]$downloads * 1MB }
}

function Test-AIStationSpace {
    param([string]$InstallRoot, [string]$DownloadDirectory, $Estimate)
    $required = @{}
    foreach ($entry in @(
        @{ Path = $InstallRoot; Bytes = $Estimate.InstallBytes },
        @{ Path = $DownloadDirectory; Bytes = $Estimate.DownloadBytes }
    )) {
        $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($entry.Path))
        if ($root.StartsWith('\\')) { throw 'Choose local drives for installation and downloads.' }
        if (!$required.ContainsKey($root)) { $required[$root] = [long]0 }
        $required[$root] += $entry.Bytes
    }
    foreach ($root in $required.Keys) {
        $drive = [IO.DriveInfo]::new($root)
        if (!$drive.IsReady -or $drive.AvailableFreeSpace -lt $required[$root]) {
            throw "Insufficient available space on $root. Estimated requirement $([math]::Ceiling($required[$root] / 1MB)) MiB."
        }
    }
}

function Get-AIStationVerifiedDownload {
    param($Package, [string]$Directory)
    $null = New-Item -ItemType Directory -Force -Path $Directory
    $name = [IO.Path]::GetFileName(([uri]$Package.url).AbsolutePath)
    $path = Join-Path $Directory $name
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $Package.sha256) { return $path }
        throw "Cached package hash mismatch: $name"
    }
    $partial = "$path.$([guid]::NewGuid().ToString('N')).partial"
    $label = Get-AIStationPackageLabel $Package
    try {
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                $total = if ($Package.size) { [long]$Package.size } else { -1L }
                $downloaded = Invoke-AIStationStreamingDownload -Uri $Package.url -Destination $partial -Label $label -TotalBytes $total
                Write-AIStationInstallProgress 'verifying' $label (Get-Item -LiteralPath $downloaded).Length $total 0
                if ((Get-FileHash -LiteralPath $downloaded -Algorithm SHA256).Hash -ne $Package.sha256) {
                    throw "Downloaded package hash mismatch: $name"
                }
                try { [IO.File]::Move($downloaded, $path) } catch {
                    if (!(Test-Path -LiteralPath $path -PathType Leaf) -or
                        (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $Package.sha256) { throw }
                }
                return $path
            } catch {
                if ($attempt -ge 3) { throw }
                if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
                Write-AIStationInstallProgress 'retry' $label 0 $total 0
                $partial = "$path.$([guid]::NewGuid().ToString('N')).partial"
            }
        }
    } finally {
        if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
    }
}

function Install-AIStationArchive {
    param($Package, [string]$DownloadDirectory, [string]$Destination, [string]$Executable)
    $marker = Join-Path $Destination '.ai-station-package'
    if (Test-Path -LiteralPath $Destination) {
        if ((Test-Path -LiteralPath (Join-Path $Destination $Executable) -PathType Leaf) -and
            (Test-Path -LiteralPath $marker -PathType Leaf) -and
            ((Get-Content -LiteralPath $marker -Raw).Trim() -eq $Package.sha256)) { return }
        throw "Incomplete or unmanaged package directory: $Destination"
    }
    $archive = Get-AIStationVerifiedDownload $Package $DownloadDirectory
    $stage = "$Destination.stage-$([guid]::NewGuid().ToString('N'))"
    try {
        $null = New-Item -ItemType Directory -Force -Path $stage
        Expand-Archive -LiteralPath $archive -DestinationPath $stage -ErrorAction Stop
        if (!(Test-Path -LiteralPath (Join-Path $stage $Executable) -PathType Leaf)) {
            throw "Package is missing $Executable"
        }
        Set-Content -LiteralPath (Join-Path $stage '.ai-station-package') -Value $Package.sha256 -Encoding ASCII
        [IO.Directory]::Move($stage, $Destination)
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    }
}

function Test-AIStationBerdVersion {
    param([string]$Path, [string]$Version)
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $info = (Get-Item -LiteralPath $Path).VersionInfo
    return ($info.ProductVersion -match ('^' + [regex]::Escape($Version) + '(?:$|[.+ -])') -or
            $info.FileVersion -match ('^' + [regex]::Escape($Version) + '(?:$|[.+ -])'))
}

function Install-AIStationComfyPackage {
    param($Package, [string]$DownloadDirectory, [string]$Destination)
    $marker = Join-Path $Destination '.ai-station-package'
    $python = Join-Path $Destination 'python_embeded/python.exe'
    $main = Join-Path $Destination 'ComfyUI/main.py'
    if (Test-Path -LiteralPath $Destination) {
        if ((Test-Path -LiteralPath $python -PathType Leaf) -and
            (Test-Path -LiteralPath $main -PathType Leaf) -and
            (Test-Path -LiteralPath $marker -PathType Leaf) -and
            ((Get-Content -LiteralPath $marker -Raw).Trim() -eq $Package.sha256)) { return }
        throw "Incomplete or unmanaged ComfyUI package directory: $Destination"
    }
    $archive = Get-AIStationVerifiedDownload $Package $DownloadDirectory
    $extractor = Get-AIStationVerifiedDownload $Package.extractor $DownloadDirectory
    $stage = "$Destination.stage-$([guid]::NewGuid().ToString('N'))"
    try {
        $null = New-Item -ItemType Directory -Force -Path $stage
        $details = @(& $extractor x -y -bd -bb0 -mmt1 "-o$stage" $archive)
        if ($LASTEXITCODE -ne 0) { throw "ComfyUI archive extraction failed (7-Zip exit code $LASTEXITCODE): $($details | Select-Object -Last 3)" }
        $payload = Join-Path $stage 'ComfyUI_windows_portable'
        if (!(Test-Path -LiteralPath (Join-Path $payload 'python_embeded/python.exe') -PathType Leaf) -or
            !(Test-Path -LiteralPath (Join-Path $payload 'ComfyUI/main.py') -PathType Leaf)) {
            throw 'ComfyUI archive is missing the expected portable layout.'
        }
        Set-Content -LiteralPath (Join-Path $payload '.ai-station-package') -Value $Package.sha256 -Encoding ASCII
        [IO.Directory]::Move($payload, $Destination)
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    }
}

function Install-AIStationFfmpegPackage {
    param($Package, [string]$DownloadDirectory, [string]$Destination)
    $marker = Join-Path $Destination '.ai-station-package'
    $executables = @($Package.executables)
    if (Test-Path -LiteralPath $Destination) {
        $ready = (Test-Path -LiteralPath $marker -PathType Leaf) -and
            ((Get-Content -LiteralPath $marker -Raw).Trim() -eq $Package.sha256)
        foreach ($relative in $executables) { $ready = $ready -and (Test-Path -LiteralPath (Join-Path $Destination $relative) -PathType Leaf) }
        if ($ready) { return }
        throw "Incomplete or unmanaged FFmpeg package directory: $Destination"
    }
    $archive = Get-AIStationVerifiedDownload $Package $DownloadDirectory
    $stage = "$Destination.stage-$([guid]::NewGuid().ToString('N'))"
    try {
        $null = New-Item -ItemType Directory -Force -Path $stage
        Expand-Archive -LiteralPath $archive -DestinationPath $stage -ErrorAction Stop
        $payload = Get-ChildItem -LiteralPath $stage -Directory | Select-Object -First 1
        if (!$payload) { throw 'FFmpeg archive has no payload directory.' }
        foreach ($relative in $executables) {
            if (!(Test-Path -LiteralPath (Join-Path $payload.FullName $relative) -PathType Leaf)) { throw "FFmpeg archive is missing $relative" }
        }
        Set-Content -LiteralPath (Join-Path $payload.FullName '.ai-station-package') -Value $Package.sha256 -Encoding ASCII
        [IO.Directory]::Move($payload.FullName, $Destination)
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    }
}

function Find-AIStationVSCode {
    $command = Get-Command code.cmd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    foreach ($base in @((Join-Path $env:LOCALAPPDATA 'Programs'), $env:ProgramFiles)) {
        $path = Join-Path $base 'Microsoft VS Code/bin/code.cmd'
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }
}

function Install-AIStationContinue([string]$DownloadDirectory, [string]$InstallRoot, [switch]$DeferConfiguration) {
    $code = Find-AIStationVSCode
    if (!$code) {
        $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($winget) {
            & $winget.Source install --exact --id Microsoft.VisualStudioCode --source winget --scope user --silent --disable-interactivity --accept-package-agreements --accept-source-agreements
            if ($LASTEXITCODE -ne 0) { throw "Windows VS Code installation failed (exit $LASTEXITCODE)." }
        } else {
            $release = Invoke-RestMethod -Uri 'https://update.code.visualstudio.com/api/update/win32-x64-user/stable/latest' -UseBasicParsing -TimeoutSec 30
            $uri = [uri]$release.url
            if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'vscode.download.prss.microsoft.com' -or $release.sha256hash -notmatch '^[0-9a-f]{64}$') {
                throw 'Microsoft VS Code installer metadata did not pass validation.'
            }
            $installer = Get-AIStationVerifiedDownload @{url=$uri.AbsoluteUri;sha256=$release.sha256hash} $DownloadDirectory
            $signature = Get-AuthenticodeSignature -LiteralPath $installer
            if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)CN=Microsoft Corporation(?:,|$)') {
                throw 'The VS Code user installer did not have the expected Microsoft signature.'
            }
            $process = Start-Process -FilePath $installer -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /MERGETASKS=!runcode' -WindowStyle Hidden -Wait -PassThru
            if ($process.ExitCode -ne 0) { throw "VS Code user setup failed (exit $($process.ExitCode))." }
        }
        $code = Find-AIStationVSCode
        if (!$code) { throw 'VS Code CLI could not be located after installation.' }
    }
    $installed = & $code --list-extensions --show-versions
    if ($LASTEXITCODE -ne 0) { throw 'VS Code could not list the installed extensions.' }
    if (!($installed -match '^continue\.continue@')) {
        & $code --install-extension 'Continue.continue@2.0.0'
        if ($LASTEXITCODE -ne 0) { throw "Continue installation failed (exit $LASTEXITCODE)." }
    }
    # Apply the managed local model only when the install already has the
    # prerequisites. A clean runtime without an activated model remains a
    # truthful, usable extension install and can be configured later.
    if ($InstallRoot -and !$DeferConfiguration) {
        $configure = Join-Path $PSScriptRoot '..\Configure-AIStationNativeContinue.ps1'
        $profilePath = Join-Path $InstallRoot 'state/windows/profile.json'
        $secretPath = Join-Path $InstallRoot 'state/windows/api-key.dpapi'
        if ((Test-Path -LiteralPath $configure -PathType Leaf) -and (Test-Path -LiteralPath $profilePath -PathType Leaf) -and (Test-Path -LiteralPath $secretPath -PathType Leaf)) {
            $profile = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json
            if ($profile.Model -and (Test-Path -LiteralPath $profile.Model -PathType Leaf)) {
                & (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy RemoteSigned -File $configure -InstallRoot $InstallRoot -Apply | Out-Null
                if ($LASTEXITCODE -ne 0) { throw 'Continue extension installed, but local AI Station configuration failed.' }
            }
        }
    }
}

function Install-AIStationNativePackages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][string[]]$Components,
        [string]$DownloadDirectory = (Join-Path $InstallRoot 'downloads'),
        [switch]$DeferContinueConfiguration
    )
    $ErrorActionPreference = 'Stop'
    $manifest = Get-Content -LiteralPath $script:AIStationPackageManifestPath -Raw | ConvertFrom-Json
    foreach ($component in $Components) {
        if ($component -notin @('llama-cpp','llama-cpp-vulkan','litellm','berd','comfyui','ffmpeg','vscode-continue')) { throw "Unknown native component: $component" }
    }
    if (![Environment]::Is64BitOperatingSystem -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
        throw 'Native packages require Windows x64.'
    }
    if ([string]::IsNullOrWhiteSpace($InstallRoot) -or -not [IO.Path]::IsPathRooted($InstallRoot)) {
        throw 'Choose an absolute install folder.'
    }
    $InstallRoot = [IO.Path]::GetFullPath($InstallRoot)
    $DownloadDirectory = [IO.Path]::GetFullPath($DownloadDirectory)
    Test-AIStationSpace $InstallRoot $DownloadDirectory (Get-AIStationSpaceEstimate $Components)
    $null = New-Item -ItemType Directory -Force -Path $InstallRoot
    $lock = [IO.File]::Open((Join-Path $InstallRoot '.install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    try {
    $runtime = Join-Path $InstallRoot 'runtime'
    $null = New-Item -ItemType Directory -Force -Path $runtime
    foreach ($component in ($Components | Select-Object -Unique)) {
        switch ($component) {
            'llama-cpp' {
                Install-AIStationArchive $manifest.'llama-cpp' $DownloadDirectory (Join-Path $runtime 'llama-cpp') 'llama-server.exe'
            }
            'llama-cpp-vulkan' {
                Install-AIStationArchive $manifest.'llama-cpp-vulkan' $DownloadDirectory (Join-Path $runtime 'llama-vulkan') 'llama-server.exe'
            }
            'vscode-continue' {
                Install-AIStationContinue $DownloadDirectory $InstallRoot -DeferConfiguration:$DeferContinueConfiguration
            }
            'litellm' {
                $uvRoot = Join-Path $runtime 'uv'
                Install-AIStationArchive $manifest.uv $DownloadDirectory $uvRoot 'uv.exe'
                $uv = Join-Path $uvRoot 'uv.exe'
                $venv = Join-Path $runtime 'litellm'
                $ready = Join-Path $venv '.ai-station-package'
                $pin = "$($manifest.litellm.version)/$($manifest.litellm.python)"
                if (Test-Path -LiteralPath $venv) {
                    if ((Test-Path -LiteralPath (Join-Path $venv 'Scripts/litellm.exe')) -and
                        (Test-Path -LiteralPath $ready) -and ((Get-Content -LiteralPath $ready -Raw).Trim() -eq $pin)) { break }
                    throw "Incomplete or unmanaged LiteLLM environment: $venv"
                }
                $oldUv = @{}
                foreach ($variable in Get-ChildItem Env:UV_*) {
                    $oldUv[$variable.Name] = $variable.Value
                }
                try {
                    foreach ($name in $oldUv.Keys) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
                    $env:UV_PYTHON_INSTALL_DIR = Join-Path $runtime 'python'
                    $env:UV_CACHE_DIR = Join-Path $runtime 'uv-cache'
                    $env:UV_NO_PROGRESS = '1'
                    & $uv --no-config python install --no-bin --no-registry $manifest.litellm.python
                    if ($LASTEXITCODE -ne 0) { throw 'Managed Python installation failed.' }
                    & $uv --no-config venv --managed-python --python $manifest.litellm.python $venv
                    if ($LASTEXITCODE -ne 0) { throw 'LiteLLM environment creation failed.' }
                    & $uv --no-config pip install --index-url https://pypi.org/simple --python (Join-Path $venv 'Scripts/python.exe') "litellm[proxy]==$($manifest.litellm.version)"
                    if ($LASTEXITCODE -ne 0) { throw 'LiteLLM installation failed.' }
                    if (!(Test-Path -LiteralPath (Join-Path $venv 'Scripts/litellm.exe'))) { throw 'LiteLLM executable missing.' }
                    Set-Content -LiteralPath $ready -Value $pin -Encoding ASCII
                } catch {
                    if (Test-Path -LiteralPath $venv) { Remove-Item -LiteralPath $venv -Recurse -Force }
                    throw
                } finally {
                    foreach ($variable in Get-ChildItem Env:UV_*) {
                        [Environment]::SetEnvironmentVariable($variable.Name, $null, 'Process')
                    }
                    foreach ($name in $oldUv.Keys) {
                        [Environment]::SetEnvironmentVariable($name, $oldUv[$name], 'Process')
                    }
                }
            }
            'berd' {
                $exe = Join-Path $env:LOCALAPPDATA 'Berd/berd.exe'
                if (Test-AIStationBerdVersion $exe $manifest.berd.version) { break }
                if (Test-Path -LiteralPath $exe) { throw 'A different Berd version is already installed. Existing installation was left unchanged.' }
                $installer = Get-AIStationVerifiedDownload $manifest.berd $DownloadDirectory
                Write-Host 'Installing Berd for the current Windows user.'
                $process = Start-Process -FilePath $installer -ArgumentList '/S' -WindowStyle Hidden -Wait -PassThru
                if ($process.ExitCode -ne 0 -or !(Test-AIStationBerdVersion $exe $manifest.berd.version)) {
                    throw 'Berd installation did not produce the expected version.'
                }
            }
            'comfyui' {
                Install-AIStationComfyPackage $manifest.comfyui $DownloadDirectory (Join-Path $runtime 'comfyui')
            }
            'ffmpeg' {
                Install-AIStationFfmpegPackage $manifest.ffmpeg $DownloadDirectory (Join-Path $runtime 'ffmpeg')
            }
        }
    }
    } finally { $lock.Dispose() }
}
function Assert-AIStationComfyDesktop([string]$InstallRoot) {
    $launcher = Join-Path $InstallRoot 'install/windows/AIStationComfyHost.exe'
    if (!(Test-Path -LiteralPath $launcher -PathType Leaf)) { throw 'The packaged ComfyUI desktop launcher is missing.' }
    $info = [Diagnostics.ProcessStartInfo]::new($launcher,'--check')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($info)
    try {
        if (!$process.WaitForExit(5000) -or $process.ExitCode -ne 0) {
            throw 'The ComfyUI desktop client requires Microsoft Edge or Google Chrome.'
        }
    } finally { $process.Dispose() }
}
