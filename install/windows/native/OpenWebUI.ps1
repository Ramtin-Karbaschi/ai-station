<#
    Root-scoped native Open WebUI and per-user Tether provisioning.

    This file is dot-sourced by the workstation installer. It deliberately
    keeps Open WebUI's Python environment and data under InstallRoot; no host
    Open WebUI database, browser profile, credential store or .env file is
    copied. Tether is an official per-user application and is installed only
    when the caller explicitly selects it.
#>
$script:AIStationNativeManifestPath = Join-Path $PSScriptRoot 'packages.json'

function Get-AIStationOpenWebUIManifest {
    $manifest = Get-Content -LiteralPath $script:AIStationNativeManifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $manifest.'open-webui' -or $null -eq $manifest.tether) { throw 'Open WebUI package metadata is incomplete.' }
    return $manifest
}

function Assert-AIStationOpenWebUIInstallRoot {
    param([Parameter(Mandatory)][string]$InstallRoot)
    if ([string]::IsNullOrWhiteSpace($InstallRoot) -or -not [IO.Path]::IsPathRooted($InstallRoot)) {
        throw 'InstallRoot must be an absolute local Windows path.'
    }
    $full = [IO.Path]::GetFullPath($InstallRoot)
    if ([IO.Path]::GetPathRoot($full).StartsWith('\\')) { throw 'InstallRoot must be on a local drive, not a UNC path.' }
    return $full
}

function Find-AIStationManagedPython {
    param([Parameter(Mandatory)][string]$InstallRoot)
    foreach ($directory in @('runtime/python', 'runtime/litellm')) {
        $python = Get-ChildItem -LiteralPath (Join-Path $InstallRoot $directory) -Filter 'python.exe' -File -Recurse -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($python) { return $python.FullName }
    }
    throw 'The managed Python runtime was not found. Install the mandatory LiteLLM component first.'
}

function Get-AIStationUv {
    param([Parameter(Mandatory)][string]$InstallRoot)
    $uv = Join-Path $InstallRoot 'runtime/uv/uv.exe'
    if (!(Test-Path -LiteralPath $uv -PathType Leaf)) { throw 'The pinned uv runtime was not found. Install the mandatory LiteLLM component first.' }
    return $uv
}

function Set-AIStationOpenWebUIWindowsCompatibility {
    param([Parameter(Mandatory)][string]$Venv)
    $managed = @(Get-ChildItem -LiteralPath $Venv -Filter 'managed.py' -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '(?i)[\\/]open_webui[\\/]utils[\\/]machines[\\/]managed\.py$' })
    if ($managed.Count -ne 1) { throw "Expected one Open WebUI managed.py, found $($managed.Count)." }
    $path = $managed[0].FullName
    $source = Get-Content -LiteralPath $path -Raw -Encoding UTF8
    $old = "RUN_DIR = Path(tempfile.mkdtemp(prefix='open-webui-', dir='/tmp'))"
    $new = "RUN_DIR = Path(tempfile.mkdtemp(prefix='open-webui-', dir=tempfile.gettempdir()))"
    if ($source.Contains($old)) {
        $source = $source.Replace($old, $new)
        Set-Content -LiteralPath $path -Value $source -Encoding UTF8
    } elseif (!$source.Contains($new)) {
        throw 'Open WebUI managed.py does not match the pinned 0.13.5 Windows compatibility patch.'
    }
    return $path
}

function New-AIStationOpenWebUILauncher {
    param([Parameter(Mandatory)][string]$InstallRoot)
    $directory = Join-Path $InstallRoot 'install/windows'
    $launcher = Join-Path $directory 'Start-AIStationNativeOpenWebUI.ps1'
    $source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../Start-AIStationNativeOpenWebUI.ps1'))
    if ($source -ine [IO.Path]::GetFullPath($launcher)) {
        [void][IO.Directory]::CreateDirectory($directory)
        Copy-Item -LiteralPath $source -Destination $launcher -Force
    }
    return $launcher
}

function Install-AIStationOpenWebUI {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [string]$DownloadDirectory = (Join-Path $InstallRoot 'downloads')
    )
    if ($env:OS -ne 'Windows_NT') { throw 'Native Open WebUI provisioning requires Windows.' }
    $root = Assert-AIStationOpenWebUIInstallRoot $InstallRoot
    $manifest = Get-AIStationOpenWebUIManifest
    $package = $manifest.'open-webui'
    $uv = Get-AIStationUv $root
    $managedPython = Find-AIStationManagedPython $root
    $runtime = Join-Path $root 'runtime/open-webui'
    $venvPython = Join-Path $runtime 'Scripts/python.exe'
    $marker = Join-Path $runtime '.ai-station-package'
    $pin = "open-webui/$($package.version)/managed-patch-v1"
    if (Test-Path -LiteralPath $runtime) {
        if (!(Test-Path -LiteralPath $venvPython -PathType Leaf) -or !(Test-Path -LiteralPath $marker -PathType Leaf) -or
            (Get-Content -LiteralPath $marker -Raw).Trim() -ne $pin) {
            throw "Incomplete or unmanaged Open WebUI environment: $runtime"
        }
    } else {
        $null = New-Item -ItemType Directory -Force -Path $runtime
        $oldUv = @{}
        foreach ($variable in Get-ChildItem Env:UV_*) { $oldUv[$variable.Name] = $variable.Value }
        try {
            $env:UV_NO_PROGRESS = '1'
            $env:UV_CACHE_DIR = Join-Path $root 'runtime/uv-cache'
            $env:UV_PYTHON_DOWNLOADS = 'never'
            & $uv --no-config venv --python $managedPython $runtime
            if ($LASTEXITCODE -ne 0) { throw 'Open WebUI virtual environment creation failed.' }
            & $uv --no-config pip install --index-url https://download.pytorch.org/whl/cpu --python $venvPython 'torch==2.16.0+cpu'
            if ($LASTEXITCODE -ne 0) { throw 'Open WebUI CPU PyTorch provisioning failed.' }
            $wheel = Get-AIStationVerifiedDownload $package $DownloadDirectory
            & $uv --no-config pip install --index-url https://pypi.org/simple --python $venvPython $wheel
            if ($LASTEXITCODE -ne 0) { throw 'Open WebUI installation failed.' }
            if (!(Test-Path -LiteralPath (Join-Path $runtime 'Scripts/open-webui.exe') -PathType Leaf)) {
                throw 'Open WebUI launcher executable is missing.'
            }
            $null = Set-AIStationOpenWebUIWindowsCompatibility $runtime
            Set-Content -LiteralPath $marker -Value $pin -Encoding ASCII
        } catch {
            if (Test-Path -LiteralPath $runtime) { Remove-Item -LiteralPath $runtime -Recurse -Force }
            throw
        } finally {
            foreach ($variable in Get-ChildItem Env:UV_*) { [Environment]::SetEnvironmentVariable($variable.Name, $null, 'Process') }
            foreach ($name in $oldUv.Keys) { [Environment]::SetEnvironmentVariable($name, $oldUv[$name], 'Process') }
        }
    }
    $launcher = New-AIStationOpenWebUILauncher $root
    [pscustomobject]@{
        id = 'open-webui'
        status = 'installed'
        version = [string]$package.version
        root = $runtime
        executable = (Join-Path $runtime 'Scripts/open-webui.exe')
        launcher = $launcher
        command = "powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File `"$launcher`" -Action Start"
        loopback_url = 'http://127.0.0.1:23002'
        data_root = (Join-Path $root 'state/windows/open-webui/data')
    }
}

function Find-AIStationTetherExecutable {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs/tether/tether.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs/Open WebUI Tether/tether.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs/Open WebUI Tether/Open WebUI Tether.exe')
    )
    return @($candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1)[0]
}

function Install-AIStationTether {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [string]$DownloadDirectory = (Join-Path $InstallRoot 'downloads')
    )
    if ($env:OS -ne 'Windows_NT') { throw 'Native Tether provisioning requires Windows.' }
    $root = Assert-AIStationOpenWebUIInstallRoot $InstallRoot
    $manifest = Get-AIStationOpenWebUIManifest
    $package = $manifest.tether
    $existing = Find-AIStationTetherExecutable
    if ($existing) {
        $version = (Get-Item -LiteralPath $existing).VersionInfo.ProductVersion
        if ($version -match [regex]::Escape([string]$package.version)) {
            return [pscustomobject]@{ id = 'tether'; status = 'installed'; version = $version; executable = $existing; per_user = $true }
        }
    }
    $installer = Get-AIStationVerifiedDownload $package $DownloadDirectory
    $signature = Get-AuthenticodeSignature -LiteralPath $installer
    # This official release ships without Authenticode. Its pinned release hash
    # was verified above. An invalid or mismatched signature still fails.
    if ($signature.Status -notin @('Valid','NotSigned')) { throw "Tether installer signature is not valid ($($signature.Status))." }
    $process = Start-Process -FilePath $installer -ArgumentList '/S' -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Tether per-user installation failed (exit $($process.ExitCode))." }
    $executable = Find-AIStationTetherExecutable
    if (!$executable) { throw 'Tether installation completed without producing the expected per-user executable.' }
    [pscustomobject]@{
        id = 'tether'
        status = 'installed'
        version = (Get-Item -LiteralPath $executable).VersionInfo.ProductVersion
        executable = $executable
        installer = $installer
        signer = $signature.SignerCertificate.Subject
        per_user = $true
        first_use = 'Sign in to the existing Open WebUI instance manually; no credentials are provisioned by AI Station.'
    }
}
