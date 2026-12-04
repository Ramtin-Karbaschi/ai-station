#Requires -Version 5.1
<#
.SYNOPSIS
  Bootstrap AI Station on Windows 11 + WSL2.

.NOTES
  Prerequisites: NVIDIA driver, WSL2 Ubuntu, Docker Desktop with WSL GPU.
  Run:
    irm https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/windows/Install-AIStation.ps1 | iex
  Or from an extracted release pack:
    .\Install-AIStation.ps1
#>

$ErrorActionPreference = "Stop"
$RepoUrl = "https://github.com/Ramtin-Karbaschi/ai-station.git"
$Branch = if ($env:AI_STATION_BRANCH) { $env:AI_STATION_BRANCH } else { "main" }
$WslDistro = if ($env:AI_STATION_WSL_DISTRO) { $env:AI_STATION_WSL_DISTRO } else { "Ubuntu" }
$CloneDir = if ($env:AI_STATION_CLONE_DIR) { $env:AI_STATION_CLONE_DIR } else { "" }

if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
  throw "wsl.exe not found. Install WSL2 first."
}

Write-Host "AI Station Windows bootstrap" -ForegroundColor Cyan
Write-Host "Distro: $WslDistro"
Write-Host "Branch or tag: $Branch"
Write-Host ""

Write-Host "0) Ensuring WSL2 stays alive (vmIdleTimeout=-1)..."
$WslConfig = Join-Path $env:USERPROFILE ".wslconfig"
$block = @"
[wsl2]
vmIdleTimeout=-1
"@
if (Test-Path $WslConfig) {
  $raw = Get-Content -Raw -Path $WslConfig
  if ($raw -notmatch '(?m)^\s*vmIdleTimeout\s*=\s*-1\s*$') {
    if ($raw -match '(?m)^\s*\[wsl2\]\s*$') {
      $raw = $raw -replace '(?m)^\s*vmIdleTimeout\s*=.*\r?\n', ''
      $raw = $raw -replace '(?m)^(\s*\[wsl2\]\s*\r?\n)', "`$1vmIdleTimeout=-1`r`n"
    } else {
      $raw = $raw.TrimEnd() + "`r`n`r`n" + $block + "`r`n"
    }
    Set-Content -Path $WslConfig -Value $raw -NoNewline
    Write-Host "Updated $WslConfig (vmIdleTimeout=-1). Run 'wsl --shutdown' once after install."
  } else {
    Write-Host "OK: vmIdleTimeout=-1 already in $WslConfig"
  }
} else {
  Set-Content -Path $WslConfig -Value ($block + "`r`n")
  Write-Host "Created $WslConfig"
}

Write-Host ""
Write-Host "1) Checking WSL prerequisites..."
wsl.exe -d $WslDistro -- bash -lc "set -e; command -v git; command -v docker; command -v nvidia-smi; nvidia-smi -L | head -1; docker compose version | head -1"

Write-Host ""
Write-Host "2) Cloning/updating repo and running install.sh inside WSL..."
# Pass paths as env vars to avoid nested-quoting bugs.
wsl.exe -d $WslDistro --env AI_STATION_REPO_URL=$RepoUrl --env AI_STATION_CLONE_DIR=$CloneDir --env AI_STATION_BRANCH=$Branch -- bash -lc @'
set -euo pipefail
CLONE_DIR="${AI_STATION_CLONE_DIR:-}"
REPO_URL="${AI_STATION_REPO_URL:-https://github.com/Ramtin-Karbaschi/ai-station.git}"
BRANCH="${AI_STATION_BRANCH:-main}"
if [[ -z "$CLONE_DIR" ]]; then
  CLONE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ai-station-bootstrap.XXXXXX")/repo"
fi
if [[ -L "$CLONE_DIR" ]]; then
  echo "ERROR: clone target must not be a symbolic link: $CLONE_DIR" >&2
  exit 1
fi
if [[ -L "$CLONE_DIR/.git" ]]; then
  echo "ERROR: clone metadata must not be a symbolic link: $CLONE_DIR/.git" >&2
  exit 1
fi
if ! git check-ref-format --branch "$BRANCH" >/dev/null 2>&1 \
  && ! git check-ref-format "refs/tags/$BRANCH" >/dev/null 2>&1; then
  echo "ERROR: invalid branch or tag name: $BRANCH" >&2
  exit 1
fi
REMOTE_REF=""
if git ls-remote --exit-code --heads "$REPO_URL" "refs/heads/$BRANCH" >/dev/null 2>&1; then
  REMOTE_REF="refs/heads/$BRANCH"
elif git ls-remote --exit-code --tags "$REPO_URL" "refs/tags/$BRANCH" >/dev/null 2>&1; then
  REMOTE_REF="refs/tags/$BRANCH"
else
  echo "ERROR: branch or tag not found in the configured repository: $BRANCH" >&2
  exit 1
fi
if [[ -d "$CLONE_DIR/.git" ]]; then
  ACTUAL_ORIGIN="$(git -C "$CLONE_DIR" remote get-url origin 2>/dev/null || true)"
  if [[ "$ACTUAL_ORIGIN" != "$REPO_URL" ]]; then
    echo "ERROR: existing clone origin does not match configured repository." >&2
    exit 1
  fi
  if [[ ! -O "$CLONE_DIR" || -n "$(git -C "$CLONE_DIR" status --porcelain)" ]]; then
    echo "ERROR: existing clone must be owned by this user and have a clean working tree." >&2
    exit 1
  fi
  if [[ "$REMOTE_REF" == refs/heads/* ]]; then
    git -C "$CLONE_DIR" fetch origin "$REMOTE_REF:refs/remotes/origin/$BRANCH"
    git -C "$CLONE_DIR" checkout "$BRANCH"
    git -C "$CLONE_DIR" pull --ff-only origin "$BRANCH"
  else
    git -C "$CLONE_DIR" fetch origin "$REMOTE_REF:refs/tags/$BRANCH"
    git -C "$CLONE_DIR" checkout --detach "refs/tags/$BRANCH"
  fi
else
  if [[ -e "$CLONE_DIR" ]]; then
    echo "ERROR: clone target exists but is not a Git repository: $CLONE_DIR" >&2
    echo "Move it aside or set AI_STATION_CLONE_DIR to an unused path." >&2
    exit 1
  fi
  git clone --branch "$BRANCH" -- "$REPO_URL" "$CLONE_DIR"
fi
cd "$CLONE_DIR"
chmod +x scripts/install.sh scripts/ai scripts/*.sh 2>/dev/null || true
./scripts/install.sh --validate-only
sudo ./scripts/install.sh
'@

Write-Host ""
Write-Host "3) Installing Desktop launchers (thin trampolines to WSL /opt/ai-station)..."
$Desktop = [Environment]::GetFolderPath("Desktop")
$LauncherDir = Join-Path $Desktop "AI Station"
New-Item -ItemType Directory -Force -Path $LauncherDir | Out-Null
$DesktopWsl = (wsl.exe -d $WslDistro -- wslpath -a "$LauncherDir").Trim()
wsl.exe -d $WslDistro -- bash -lc "mkdir -p '$DesktopWsl' && cp -a '/opt/ai-station/AI Station/AI Station.cmd' '/opt/ai-station/AI Station/AI Station Manager.cmd' '$DesktopWsl'/"

# Keep a .ps1 name on Desktop for people who pin the old file, but never
# duplicate the control panel. Always re-enter the WSL copy.
$trampoline = @"
#Requires -Version 5.1
`$ErrorActionPreference = "Stop"
`$Distro = if (`$env:AI_STATION_WSL_DISTRO) { `$env:AI_STATION_WSL_DISTRO } else { "$WslDistro" }
`$Canonical = "\\wsl.localhost\`$Distro\opt\ai-station\AI Station\AI Station Manager.ps1"
if (-not (Test-Path -LiteralPath `$Canonical)) {
    Write-Host "AI Station is not installed in WSL at `$Canonical" -ForegroundColor Red
    [void](Read-Host "Press ENTER to close")
    exit 1
}
& `$Canonical @args
"@
Set-Content -LiteralPath (Join-Path $LauncherDir "AI Station Manager.ps1") -Value $trampoline -Encoding UTF8

# Remove leftover copies that used to shadow /opt/ai-station after upgrades.
@(
  (Join-Path $LauncherDir "AI Station.ps1"),
  (Join-Path $LauncherDir "AI Station Admin.cmd"),
  (Join-Path $Desktop "AI Station.cmd"),
  (Join-Path $Desktop "AI Station Manager.cmd"),
  (Join-Path $Desktop "AI Station Admin.cmd"),
  (Join-Path $Desktop "AI Station Manager.ps1"),
  (Join-Path $Desktop "AI Station.ps1")
) | ForEach-Object { Remove-Item -LiteralPath $_ -Force -ErrorAction SilentlyContinue }

Write-Host ""
Write-Host "Done." -ForegroundColor Green
Write-Host "Open WebUI:  http://127.0.0.1:3000"
Write-Host "App API:     http://127.0.0.1:4000/v1"
Write-Host "Daily start: Desktop\AI Station\AI Station.cmd"
