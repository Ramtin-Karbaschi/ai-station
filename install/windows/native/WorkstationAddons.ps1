#Requires -Version 5.1
<# Optional, root-scoped workstation addons. Import this file; functions do not
   run on import and do not start services or execute external workflows. #>
$ErrorActionPreference = 'Stop'

$script:AIStationNode = [pscustomobject]@{
    version = '24.11.1'
    url = 'https://nodejs.org/dist/v24.11.1/node-v24.11.1-win-x64.zip'
    sha256 = '5355ae6d7c49eddcfde7d34ac3486820600a831bf81dc3bdca5c8db6a9bb0e76'
    folder = 'node-v24.11.1-win-x64'
}
$script:AIStationN8nVersion = '2.50.15'
$script:AIStationTorchVersion = '2.7.1'
$script:AIStationPeftVersion = '0.15.2'

function Get-AIStationWorkstationTaskSuffix([string]$Root) {
    $defaultRoot = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'AIStation')).TrimEnd('\')
    if ($Root.TrimEnd('\') -eq $defaultRoot) { return '' }
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        return ' ' + ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Root.TrimEnd('\').ToLowerInvariant()))).Replace('-','').Substring(0,12))
    } finally { $hash.Dispose() }
}

function Start-AIStationWorkstationN8n {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InstallRoot)
    $root = [IO.Path]::GetFullPath($InstallRoot)
    $scriptPath = Join-Path $root 'install/windows/Start-AIStationNativeN8n.ps1'
    $node = Join-Path $root 'runtime/node/node.exe'
    $package = Join-Path $root 'n8n/package/node_modules/n8n/package.json'
    $launcher = Join-Path $root 'install/windows/AIStationLauncher.exe'
    foreach ($path in @($scriptPath,$node,$package,$launcher)) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "n8n task prerequisite is missing: $path" }
    }
    $taskName = 'AI Station Native Workflows' + (Get-AIStationWorkstationTaskSuffix $root)
    $description = 'AI Station Windows service migration'
    $current = [Security.Principal.WindowsIdentity]::GetCurrent()
    $existing = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue
    if ($existing) {
        $principal = [string]$existing.Principal.UserId
        $owners = @($current.Name,($current.Name -split '\\')[-1],$current.User.Value)
        if ($existing.Description -cne $description -or $principal -notin $owners) {
            throw "Refusing to replace foreign scheduled task: $taskName"
        }
    }
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "{0}" -Action Start -InstallRoot "{1}"' -f $scriptPath,$root
    . (Join-Path $PSScriptRoot 'TaskHost.ps1')
    if ($existing) {
        $target = Get-AIStationTaskTarget $existing.Actions[0] $root
        if (!$target -or $target.Execute -ine $powershell -or
            [string]$target.Arguments -cne $arguments -or [string]$target.WorkingDirectory -ine $root) {
            throw "Refusing to replace foreign scheduled task: $taskName"
        }
    }
    $action = New-AIStationTaskAction $root $powershell $arguments $root
    $user = $current.Name
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskPath '\' -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Description $description -Force | Out-Null
    Start-ScheduledTask -TaskPath '\' -TaskName $taskName
    [pscustomobject]@{ ok=$true; taskName=$taskName; started=$true; installRoot=$root }
}

function Install-AIStationWorkstationN8n {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$InstallRoot, [string]$DownloadDirectory)
    if (![IO.Path]::IsPathRooted($InstallRoot)) { throw 'InstallRoot must be absolute.' }
    $root = [IO.Path]::GetFullPath($InstallRoot)
    $download = if ($DownloadDirectory) { [IO.Path]::GetFullPath($DownloadDirectory) } else { Join-Path $root 'downloads' }
    $runtime = Join-Path $root 'runtime/node'; $node = Join-Path $runtime 'node.exe'
    if (!(Test-Path -LiteralPath $node)) {
        $archive = Get-AIStationVerifiedDownload $script:AIStationNode $download
        $stage = Join-Path $root ('.node-stage-' + [guid]::NewGuid().ToString('N'))
        try {
            Expand-Archive -LiteralPath $archive -DestinationPath $stage -Force
            $payload = Join-Path $stage $script:AIStationNode.folder
            if (!(Test-Path -LiteralPath (Join-Path $payload 'node.exe'))) { throw 'Node archive has an unexpected layout.' }
            if ($PSCmdlet.ShouldProcess($runtime, 'Install verified Node.js LTS runtime')) { [IO.Directory]::CreateDirectory((Split-Path $runtime)) | Out-Null; [IO.Directory]::Move($payload, $runtime) }
        } finally { if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force } }
    }
    if (!(Test-Path -LiteralPath $node)) { throw 'Node.js runtime was not installed.' }
    $npm = Join-Path $runtime 'npm.cmd'; if (!(Test-Path -LiteralPath $npm)) { throw 'Node.js npm.cmd is missing.' }
    $package = Join-Path $root 'n8n/package'; $metadata = Join-Path $package 'node_modules/n8n/package.json'
    if (Test-Path -LiteralPath $metadata) {
        if ((Get-Content -LiteralPath $metadata -Raw | ConvertFrom-Json).version -ne $script:AIStationN8nVersion) { throw 'Refusing to replace an unmanaged n8n version.' }
    } elseif ($PSCmdlet.ShouldProcess($package, "Install pinned n8n $script:AIStationN8nVersion")) {
        [void][IO.Directory]::CreateDirectory($package)
        $previousPath = $env:PATH
        $env:PATH = $runtime + [IO.Path]::PathSeparator + $previousPath
        try {
            & $npm --prefix $package install --registry https://registry.npmjs.org/ --no-audit --no-fund --save-exact "n8n@$script:AIStationN8nVersion"
            if ($LASTEXITCODE -ne 0) { throw "n8n installation failed (exit $LASTEXITCODE)." }
        } finally { $env:PATH = $previousPath }
    }
    if (!(Test-Path -LiteralPath $metadata)) { throw 'n8n package metadata is missing.' }
    [pscustomobject]@{ ok=$true; addon='n8n'; node=$node; cli=(Join-Path $package 'node_modules/n8n/bin/n8n'); version=$script:AIStationN8nVersion; started=$false }
}

function Install-AIStationTraining {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$InstallRoot)
    if (![IO.Path]::IsPathRooted($InstallRoot)) { throw 'InstallRoot must be absolute.' }
    $root = [IO.Path]::GetFullPath($InstallRoot)
    $uv = Join-Path $root 'runtime/uv/uv.exe'
    $python = Join-Path $root 'runtime/litellm/Scripts/python.exe'
    if (!(Test-Path -LiteralPath $uv) -or !(Test-Path -LiteralPath $python)) { throw 'Install the managed uv/Python runtime first.' }
    $venv = Join-Path $root 'runtime/training'; $venvPython = Join-Path $venv 'Scripts/python.exe'; $marker = Join-Path $venv '.ai-station-training'
    if (!(Test-Path -LiteralPath $venvPython)) {
        if ($PSCmdlet.ShouldProcess($venv, 'Create isolated CPU training environment')) {
            & $uv --no-config venv --python $python $venv
            if ($LASTEXITCODE -ne 0) { throw 'Training virtual environment creation failed.' }
            & $uv --no-config pip install --index-url https://download.pytorch.org/whl/cpu --python $venvPython "torch==$script:AIStationTorchVersion"
            if ($LASTEXITCODE -ne 0) { throw 'Pinned CPU PyTorch installation failed.' }
            & $uv --no-config pip install --index-url https://pypi.org/simple --python $venvPython "peft==$script:AIStationPeftVersion"
            if ($LASTEXITCODE -ne 0) { throw 'Pinned PEFT installation failed.' }
            & $venvPython -c 'import torch, peft; assert not torch.cuda.is_available(); print(torch.__version__)'
            if ($LASTEXITCODE -ne 0) { throw 'CPU training environment validation failed.' }
            Set-Content -LiteralPath $marker -Value "torch=$script:AIStationTorchVersion`npeft=$script:AIStationPeftVersion`ndevice=cpu" -Encoding ASCII
        }
    }
    if (!(Test-Path -LiteralPath $marker)) { throw 'Training environment marker is missing.' }
    [pscustomobject]@{ ok=$true; addon='training'; python=$venvPython; torch=$script:AIStationTorchVersion; peft=$script:AIStationPeftVersion; device='cpu'; started=$false }
}
