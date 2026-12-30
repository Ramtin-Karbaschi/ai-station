#Requires -Version 5.1
<#
.SYNOPSIS
    Install or run the isolated Windows-native n8n profile.
.DESCRIPTION
    Run Install before Start. The optional profile uses local SQLite, starts
    under a console-free supervisor and binds to the Windows loopback interface.
#>
[CmdletBinding()]
param(
    [ValidateSet('Install','Start','Check')][string]$Action = 'Check',
    [ValidateRange(1,65534)][int]$Port = 5678,
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [string]$UserFolder,
    [switch]$AllowWorkflowCode
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
if (!$PSBoundParameters.ContainsKey('Port')) { $Port = (Get-AIStationNativePorts -InstallRoot $InstallRoot).n8n }
$version = '2.50.15'
$root = Join-Path $InstallRoot 'n8n'
$package = Join-Path $root 'package'
$cli = Join-Path $package 'node_modules/n8n/bin/n8n'
$metadata = Join-Path $package 'node_modules/n8n/package.json'

if ($Action -eq 'Check') {
    $response = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/healthz" -TimeoutSec 4
    if ($response.StatusCode -ne 200) { throw 'n8n did not return a healthy local endpoint.' }
    "n8n is healthy on the Windows loopback interface at port $Port."
    return
}

$node = Join-Path $InstallRoot 'runtime/node/node.exe'
if (!(Test-Path -LiteralPath $node -PathType Leaf)) {
    $node = (Get-Command node.exe -CommandType Application | Select-Object -First 1).Source
}
function Start-N8nNode([string]$Arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $node
    $info.Arguments = $Arguments
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    [Diagnostics.Process]::Start($info)
}
$versionProcess = Start-N8nNode '--version'
try {
    $reportedVersion = $versionProcess.StandardOutput.ReadToEndAsync()
    $versionError = $versionProcess.StandardError.ReadToEndAsync()
    $versionProcess.WaitForExit()
    if ($versionProcess.ExitCode -ne 0) { throw "Could not check the Node.js runtime. $($versionError.GetAwaiter().GetResult())" }
    $nodeVersion = [version]($reportedVersion.GetAwaiter().GetResult().Trim().TrimStart('v'))
} finally { $versionProcess.Dispose() }
if ($nodeVersion -lt [version]'24.0.0' -or $nodeVersion -ge [version]'26.0.0') {
    throw "Use a supported Node.js 24 or 25 runtime for pinned n8n $version."
}
if ($Action -eq 'Install') {
    $npm = Join-Path (Split-Path -Parent $node) 'npm.cmd'
    if (!(Test-Path -LiteralPath $npm -PathType Leaf)) {
        $npm = (Get-Command npm.cmd -CommandType Application | Select-Object -First 1).Source
    }
    [void][IO.Directory]::CreateDirectory($package)
    & $npm --prefix $package install --no-audit --no-fund --save-exact "n8n@$version"
    if ($LASTEXITCODE -ne 0) { throw "Native n8n installation failed (exit $LASTEXITCODE)." }
}

if (!(Test-Path -LiteralPath $cli -PathType Leaf) -or
    (Get-Content -LiteralPath $metadata -Raw | ConvertFrom-Json).version -ne $version) {
    throw "Install the pinned Windows n8n $version package first."
}
if ($Action -eq 'Install') { return }

function Set-N8nRunnerHidden([string]$Name,[string]$SpawnLine) {
    $script = Join-Path $package "node_modules/n8n/dist/task-runners/$Name"
    $source = [IO.File]::ReadAllText($script)
    $match = [regex]::Escape($SpawnLine) + '(?<newline>\r?\n)'
    $pattern = [regex]::new($match + '(?!\s*windowsHide:)')
    if (!$pattern.IsMatch($source)) {
        if ($source -match ($match + '\s*windowsHide:\s*true')) { return }
        throw "The pinned n8n runner launch could not be identified in $Name."
    }
    $updated = $pattern.Replace($source,'$0            windowsHide: true,${newline}',1)
    $temporary = "$script.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary,$updated,[Text.UTF8Encoding]::new($false))
        [IO.File]::Replace($temporary,$script,[NullString]::Value)
    } finally { [IO.File]::Delete($temporary) }
}
Set-N8nRunnerHidden 'task-runner-process-js.js' "return (0, node_child_process_1.spawn)('node', [...flags, startScript], {"
Set-N8nRunnerHidden 'task-runner-process-py.js' "return (0, node_child_process_1.spawn)(venvPath, ['-m', 'src.main'], {"

$env:N8N_USER_FOLDER = if ($UserFolder) { [IO.Path]::GetFullPath($UserFolder) } else { Join-Path $root 'user' }
[void][IO.Directory]::CreateDirectory($env:N8N_USER_FOLDER)
$env:N8N_HOST = '127.0.0.1'
$env:N8N_LISTEN_ADDRESS = '127.0.0.1'
$env:N8N_PORT = [string]$Port
$env:N8N_PROTOCOL = 'http'
$env:N8N_SECURE_COOKIE = 'false'
$env:N8N_DIAGNOSTICS_ENABLED = 'false'
$env:N8N_VERSION_NOTIFICATIONS_ENABLED = 'false'
$env:N8N_TEMPLATES_ENABLED = 'false'
$env:N8N_COMMUNITY_PACKAGES_ENABLED = 'false'
$env:N8N_UNVERIFIED_PACKAGES_ENABLED = 'false'
$env:N8N_BLOCK_ENV_ACCESS_IN_NODE = 'true'
$env:PATH = (Split-Path -Parent $node) + [IO.Path]::PathSeparator + $env:PATH
$excludedNodes = @('n8n-nodes-base.executeCommand','n8n-nodes-base.localFileTrigger','n8n-nodes-base.readWriteFile')
if ($AllowWorkflowCode) {
    $env:N8N_RUNNERS_ENABLED = 'true'
    $env:N8N_RUNNERS_MODE = 'internal'
    $env:NODE_FUNCTION_ALLOW_BUILTIN = ''
    $env:NODE_FUNCTION_ALLOW_EXTERNAL = ''
} else {
    $env:N8N_RUNNERS_ENABLED = 'false'
    $excludedNodes += 'n8n-nodes-base.code'
}
$env:NODES_EXCLUDE = ConvertTo-Json -InputObject $excludedNodes -Compress
$env:N8N_RUNNERS_BROKER_LISTEN_ADDRESS = '127.0.0.1'
$env:N8N_RUNNERS_BROKER_PORT = [string]($Port + 1)
$env:N8N_WEBHOOK_URL = "http://127.0.0.1:$Port/"

if (!('AIStation.StationProcessJob' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'native/StationProcessJob.cs') }
$job = [AIStation.StationProcessJob]::Create()
$process = $null
try {
    $process = Start-N8nNode ('"' + $cli + '" start')
    try { [AIStation.StationProcessJob]::Attach($job,$process.Handle) }
    catch { if (!$process.HasExited) { $process.Kill() }; throw }
    $output = $process.StandardOutput.BaseStream.CopyToAsync([Console]::OpenStandardOutput())
    $errors = $process.StandardError.BaseStream.CopyToAsync([Console]::OpenStandardError())
    $process.WaitForExit()
    [void][Threading.Tasks.Task]::WaitAll(@($output,$errors),5000)
    if ($process.ExitCode -ne 0) { throw "The native n8n process exited with code $($process.ExitCode)." }
} finally {
    $job.Dispose()
    if ($process) { $process.Dispose() }
}
