#Requires -Version 5.1
[CmdletBinding()]
param([switch]$LoadOnly)

$ErrorActionPreference = "Stop"
$Distro = if ($env:AI_STATION_WSL_DISTRO) { $env:AI_STATION_WSL_DISTRO } else { "Ubuntu" }
$AiPath = "/opt/ai-station/scripts/ai"
$RepoPath = "\\wsl.localhost\$Distro\opt\ai-station"

function Invoke-AIStation {
    param([Parameter(Mandatory)][string[]]$AiArgs)
    Write-Host ""
    & wsl.exe -d $Distro --user root -- $AiPath @AiArgs
    if ($LASTEXITCODE -ne 0) {
        Write-Host "AI Station command failed (exit $LASTEXITCODE)." -ForegroundColor Red
        if ($AiArgs.Count -gt 0 -and $AiArgs[0] -eq "start") {
            Write-Host "If Docker Desktop said ports are not available or /forwards/expose 500, restart Docker Desktop and try Start again." -ForegroundColor Yellow
        }
        return $false
    }
    return $true
}

function Wait-ForEnter {
    Write-Host ""
    [void](Read-Host "Press ENTER to continue")
}

function Read-SafeId {
    param([Parameter(Mandatory)][string]$Prompt)
    $value = (Read-Host $Prompt).Trim()
    if ($value -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') {
        Write-Host "Use letters, numbers, dot, underscore, and hyphen." -ForegroundColor Yellow
        return $null
    }
    return $value
}

function Read-SafeRepo {
    param([Parameter(Mandatory)][string]$Prompt)
    $value = (Read-Host $Prompt).Trim()
    if ($value -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}/[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') {
        Write-Host "Use org/name with letters, numbers, dot, underscore, and hyphen." -ForegroundColor Yellow
        return $null
    }
    return $value
}

function Read-SafeAbsPath {
    param([Parameter(Mandatory)][string]$Prompt)
    $value = (Read-Host $Prompt).Trim()
    if ($value -notmatch '^(/[A-Za-z0-9._-]+)+$') {
        Write-Host "Use an absolute path with letters, numbers, dot, underscore, and hyphen." -ForegroundColor Yellow
        return $null
    }
    return $value
}

function ConvertTo-WslUnc {
    param([Parameter(Mandatory)][string]$LinuxPath)
    $trimmed = $LinuxPath.Trim()
    if ($trimmed -match '^/mnt/([a-zA-Z])/(.*)$') {
        $drive = $Matches[1].ToUpper()
        $rest = $Matches[2] -replace '/', '\'
        return "${drive}:\${rest}"
    }
    $unc = $trimmed -replace '/', '\'
    return "\\wsl.localhost\$Distro$unc"
}

function Read-WslFolder {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = "Select an output folder"
    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
        return $null
    }
    $converted = & wsl.exe -d $Distro --user root -- wslpath -a $dialog.SelectedPath
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Could not convert that folder to a WSL path." -ForegroundColor Yellow
        return $null
    }
    $linux = ([string]$converted).Trim()
    if ($linux -notmatch '^(/[A-Za-z0-9._-]+)+$') {
        Write-Host "Use a folder path without spaces or unusual characters." -ForegroundColor Yellow
        return $null
    }
    return $linux
}

function Show-Menu {
    Clear-Host
    Write-Host "=== AI Station Control Panel ===" -ForegroundColor Cyan
    foreach ($group in (Get-AIStationActions | Group-Object Category)) {
        Write-Host ""
        Write-Host $group.Name -ForegroundColor Cyan
        foreach ($action in $group.Group) {
            Write-Host ("  {0,2}  {1}" -f $action.Id, $action.Label)
        }
    }
    Write-Host ""
    Write-Host "      Notebooks: Open WebUI -> Workspace -> Knowledge"
    Write-Host "      API keys: option 22 (not document RAG)"
    Write-Host ""
    Write-Host "   0  Exit"
}

function Get-AIStationActions {
    return @(
        [pscustomobject]@{ Id = "1"; Label = "Start"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "2"; Label = "Stop"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "3"; Label = "Restart"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "4"; Label = "Status"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "5"; Label = "Verify"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "6"; Label = "Open WebUI"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "7"; Label = "Open LiteLLM Admin"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "8"; Label = "Open API health"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "9"; Label = "Open SearXNG"; Category = "Lifecycle" }
        [pscustomobject]@{ Id = "10"; Label = "List runtime models"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "11"; Label = "Use general"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "12"; Label = "Use coder"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "13"; Label = "Use reasoning"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "14"; Label = "Use vision"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "15"; Label = "Use ornith"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "16"; Label = "Use qwen38"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "17"; Label = "Catalog"; Category = "Model storage" }
        [pscustomobject]@{ Id = "18"; Label = "Install curated id"; Category = "Model storage" }
        [pscustomobject]@{ Id = "19"; Label = "Add new Hugging Face model"; Category = "Model storage" }
        [pscustomobject]@{ Id = "20"; Label = "Remove to quarantine"; Category = "Model storage" }
        [pscustomobject]@{ Id = "21"; Label = "Restore from quarantine"; Category = "Model storage" }
        [pscustomobject]@{ Id = "22"; Label = "API info/projects"; Category = "Application API" }
        [pscustomobject]@{ Id = "23"; Label = "Create project key"; Category = "Application API" }
        [pscustomobject]@{ Id = "24"; Label = "Show project"; Category = "Application API" }
        [pscustomobject]@{ Id = "25"; Label = "Revoke project key"; Category = "Application API" }
        [pscustomobject]@{ Id = "26"; Label = "Open projects folder"; Category = "Application API" }
        [pscustomobject]@{ Id = "27"; Label = "LiteLLM UI login"; Category = "Application API" }
        [pscustomobject]@{ Id = "28"; Label = "OpenCode developer"; Category = "Clients" }
        [pscustomobject]@{ Id = "29"; Label = "Graphify status"; Category = "Clients" }
        [pscustomobject]@{ Id = "30"; Label = "Graphify extract"; Category = "Clients" }
        [pscustomobject]@{ Id = "31"; Label = "Run offline tests"; Category = "Clients" }
        [pscustomobject]@{ Id = "32"; Label = "Repair OpenCode WSL"; Category = "Clients" }
        [pscustomobject]@{ Id = "33"; Label = "Logs"; Category = "Operations" }
        [pscustomobject]@{ Id = "34"; Label = "Backup"; Category = "Operations" }
        [pscustomobject]@{ Id = "35"; Label = "Disk/Docker usage"; Category = "Operations" }
        [pscustomobject]@{ Id = "36"; Label = "Open in VS Code"; Category = "Operations" }
        [pscustomobject]@{ Id = "37"; Label = "Git status"; Category = "Operations" }
        [pscustomobject]@{ Id = "38"; Label = "Reset WebUI password"; Category = "Operations" }
        [pscustomobject]@{ Id = "39"; Label = "Start MiniMax media"; Category = "Media studio (ComfyUI)" }
        [pscustomobject]@{ Id = "40"; Label = "Stop media / restore coder"; Category = "Media studio (ComfyUI)" }
        [pscustomobject]@{ Id = "41"; Label = "Open ComfyUI"; Category = "Media studio (ComfyUI)" }
        [pscustomobject]@{ Id = "42"; Label = "Graphify map"; Category = "Clients" }
        [pscustomobject]@{ Id = "43"; Label = "Open media output"; Category = "Media studio (ComfyUI)" }
        [pscustomobject]@{ Id = "44"; Label = "Set media output"; Category = "Media studio (ComfyUI)" }
        [pscustomobject]@{ Id = "45"; Label = "Set export folder"; Category = "Media studio (ComfyUI)" }
        [pscustomobject]@{ Id = "46"; Label = "Open export folder"; Category = "Media studio (ComfyUI)" }
        [pscustomobject]@{ Id = "47"; Label = "Stop heavy model"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "48"; Label = "Use longwriter"; Category = "Runtime models" }
        [pscustomobject]@{ Id = "49"; Label = "Start n8n"; Category = "Automation" }
        [pscustomobject]@{ Id = "50"; Label = "Stop n8n"; Category = "Automation" }
        [pscustomobject]@{ Id = "51"; Label = "Open n8n"; Category = "Automation" }
    )
}

function Invoke-AIStationAction {
    param([Parameter(Mandatory)][string]$Choice)
    try {
        switch ($Choice) {
            "0" { return }
            "1" { [void](Invoke-AIStation @("start")); Wait-ForEnter }
            "2" { [void](Invoke-AIStation @("stop")); Wait-ForEnter }
            "3" { [void](Invoke-AIStation @("restart")); Wait-ForEnter }
            "4" { [void](Invoke-AIStation @("status")); Wait-ForEnter }
            "5" { [void](Invoke-AIStation @("verify")); Wait-ForEnter }
            "6" { Start-Process "http://127.0.0.1:3000" }
            "7" { Start-Process "http://127.0.0.1:4000/ui" }
            "8" { Start-Process "http://127.0.0.1:4000/health/liveliness" }
            "9" { Start-Process "http://127.0.0.1:8889" }
            "10" { [void](Invoke-AIStation @("models-list")); Wait-ForEnter }
            "11" { [void](Invoke-AIStation @("models", "use", "general")); Wait-ForEnter }
            "12" { [void](Invoke-AIStation @("models", "use", "coder")); Wait-ForEnter }
            "13" { [void](Invoke-AIStation @("models", "use", "reasoning")); Wait-ForEnter }
            "14" { [void](Invoke-AIStation @("models", "use", "vision")); Wait-ForEnter }
            "15" { [void](Invoke-AIStation @("models", "use", "ornith")); Wait-ForEnter }
            "16" {
                [void](Invoke-AIStation @("models", "list"))
                $profile = Read-SafeId "Runtime profile"
                if ($profile) { [void](Invoke-AIStation @("models", "use", $profile)) }
                Wait-ForEnter
            }
            "17" { [void](Invoke-AIStation @("models", "catalog")); Wait-ForEnter }
            "18" {
                $modelId = Read-SafeId "Manifest model id"
                if ($modelId) { [void](Invoke-AIStation @("models", "install", $modelId)) }
                Wait-ForEnter
            }
            "19" {
                $modelId = Read-SafeId "New model id"
                $repo = Read-SafeRepo "Hugging Face repo (org/name)"
                $filename = Read-SafeId "Exact filename"
                $role = Read-SafeId "Role (for example general)"
                $revision = Read-SafeId "Immutable revision SHA"
                if ($modelId -and $repo -and $filename -and $role -and $revision) {
                    Write-Host "Dry-run first. Nothing is written until you confirm."
                    [void](Invoke-AIStation @("models", "add", "--id", $modelId, "--repo", $repo, "--filename", $filename, "--role", $role, "--revision", $revision))
                    $sha = Read-SafeId "SHA-256 (64 hex chars)"
                    $size = Read-SafeId "Size in bytes"
                    if ($sha -and $size -and ((Read-Host "Type ADD to write the manifest") -ceq "ADD")) {
                        [void](Invoke-AIStation @("models", "add", "--id", $modelId, "--repo", $repo, "--filename", $filename, "--role", $role, "--revision", $revision, "--sha256", $sha, "--size-bytes", $size, "--confirm"))
                        if ((Read-Host "Type INSTALL to download now") -ceq "INSTALL") {
                            [void](Invoke-AIStation @("models", "install", $modelId))
                        }
                    }
                }
                Wait-ForEnter
            }
            "20" {
                $modelId = Read-SafeId "Manifest model id to quarantine"
                if ($modelId) {
                    [void](Invoke-AIStation @("models", "remove", $modelId))
                    if ((Read-Host "Type REMOVE to confirm the recoverable move") -ceq "REMOVE") {
                        [void](Invoke-AIStation @("models", "remove", $modelId, "--confirm"))
                    }
                }
                Wait-ForEnter
            }
            "21" {
                $modelId = Read-SafeId "Manifest model id to restore"
                if ($modelId -and (Read-Host "Type RESTORE to confirm") -ceq "RESTORE") {
                    [void](Invoke-AIStation @("models", "restore", $modelId, "--confirm"))
                }
                Wait-ForEnter
            }
            "22" { [void](Invoke-AIStation @("api-info")); Wait-ForEnter }
            "23" {
                $projectId = Read-SafeId "Project id (for example inventory-api)"
                if ($null -eq $projectId) { Wait-ForEnter; return }
                $models = (Read-Host "Models CSV [station default]").Trim()
                if (-not $models) {
                    [void](Invoke-AIStation @("projects", "create", $projectId))
                } elseif ($models -notmatch '^[A-Za-z0-9._,-]+$') {
                    Write-Host "Invalid model list." -ForegroundColor Yellow
                } else {
                    [void](Invoke-AIStation @("projects", "create", $projectId, "--models", $models))
                }
                Wait-ForEnter
            }
            "24" {
                $projectId = Read-SafeId "Project id"
                if ($projectId) { [void](Invoke-AIStation @("projects", "show-paths", $projectId)) }
                Wait-ForEnter
            }
            "25" {
                $projectId = Read-SafeId "Project id to revoke"
                if ($projectId) { [void](Invoke-AIStation @("projects", "revoke", $projectId)) }
                Wait-ForEnter
            }
            "26" { Start-Process "$RepoPath\projects" }
            "27" {
                [void](Invoke-AIStation @("litellm-ui-credentials"))
                Start-Process "http://127.0.0.1:4000/ui"
                Wait-ForEnter
            }
            "28" {
                if (Invoke-AIStation @("opencode", "doctor")) {
                    $desktop = Join-Path $env:LOCALAPPDATA "Programs\@opencode-aidesktop\OpenCode.exe"
                    if (Test-Path -LiteralPath $desktop) {
                        Write-Host "Launching OpenCode Desktop on the canonical WSL server..."
                        Start-Process -FilePath $desktop
                    } else {
                        Write-Host "Desktop app not found; launching the canonical WSL TUI..."
                        & wsl.exe -d $Distro -u aidev --cd /opt/ai-station -- `
                            env OPENCODE_EXPERIMENTAL_LSP_TOOL=true /usr/local/bin/opencode .
                    }
                }
                Wait-ForEnter
            }
            "29" { [void](Invoke-AIStation @("graphify", "status")); Wait-ForEnter }
            "30" { [void](Invoke-AIStation @("graphify", "extract", "--code-only")); Wait-ForEnter }
            "31" { [void](Invoke-AIStation @("test")); Wait-ForEnter }
            "32" {
                [void](Invoke-AIStation @("opencode", "install", "--create-user", "--own-project"))
                [void](Invoke-AIStation @("opencode", "configure"))
                [void](Invoke-AIStation @("opencode", "desktop", "configure"))
                [void](Invoke-AIStation @("opencode", "doctor"))
                Wait-ForEnter
            }
            "33" { [void](Invoke-AIStation @("logs", "snapshot", "all")); Wait-ForEnter }
            "34" { [void](Invoke-AIStation @("backup")); Wait-ForEnter }
            "35" { [void](Invoke-AIStation @("disk")); Wait-ForEnter }
            "36" { [void](Invoke-AIStation @("vscode")); Wait-ForEnter }
            "37" { [void](Invoke-AIStation @("git")); Wait-ForEnter }
            "38" { [void](Invoke-AIStation @("reset-webui-password")); Wait-ForEnter }
            "39" {
                [void](Invoke-AIStation @("provider", "start", "comfyui-media-experimental"))
                Wait-ForEnter
            }
            "40" {
                [void](Invoke-AIStation @("provider", "stop", "comfyui-media-experimental"))
                [void](Invoke-AIStation @("models", "use", "coder"))
                Wait-ForEnter
            }
            "41" { Start-Process "http://127.0.0.1:8188" }
            "42" {
                if (Invoke-AIStation @("graphify", "view")) {
                    Start-Process "http://127.0.0.1:4174"
                }
                Wait-ForEnter
            }
            "43" {
                $media = & wsl.exe -d $Distro --user root -- $AiPath output path media
                if ($LASTEXITCODE -eq 0 -and $media) {
                    Start-Process (ConvertTo-WslUnc ([string]$media).Trim())
                } else {
                    Write-Host "Could not resolve the media output folder." -ForegroundColor Yellow
                }
                Wait-ForEnter
            }
            "44" {
                $folder = Read-WslFolder
                if (-not $folder) { $folder = Read-SafeAbsPath "Linux media path under /srv/ai-station/runtime" }
                if ($folder) { [void](Invoke-AIStation @("output", "set", "media", $folder)) }
                Wait-ForEnter
            }
            "45" {
                $folder = Read-WslFolder
                if (-not $folder) { $folder = Read-SafeAbsPath "Export path" }
                if ($folder) { [void](Invoke-AIStation @("output", "set", "export", $folder)) }
                Wait-ForEnter
            }
            "46" {
                $export = & wsl.exe -d $Distro --user root -- $AiPath output path export
                if ($LASTEXITCODE -eq 0 -and $export) {
                    Start-Process (ConvertTo-WslUnc ([string]$export).Trim())
                } else {
                    Write-Host "Could not resolve the export folder." -ForegroundColor Yellow
                }
                Wait-ForEnter
            }
            "47" { [void](Invoke-AIStation @("models", "stop")); Wait-ForEnter }
            "48" { [void](Invoke-AIStation @("models", "use", "longwriter")); Wait-ForEnter }
            "49" { [void](Invoke-AIStation @("n8n", "start")); Wait-ForEnter }
            "50" { [void](Invoke-AIStation @("n8n", "stop")); Wait-ForEnter }
            "51" { Start-Process "http://127.0.0.1:5678" }
            default { Write-Host "Unknown selection." -ForegroundColor Yellow; Start-Sleep -Seconds 1 }
        }
    } catch [System.OperationCanceledException] {
        # A cancelled desktop input must not fall through to an optional
        # default value, such as creating a project with station models.
        return
    } catch {
        if ($LoadOnly) { throw }
        Write-Host $_.Exception.Message -ForegroundColor Red
        Wait-ForEnter
    }
}

if (-not $LoadOnly) {
    while ($true) {
        Show-Menu
        $choice = (Read-Host "Select").Trim()
        if ($choice -eq "0") { return }
        Invoke-AIStationAction -Choice $choice
    }
}
