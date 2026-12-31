<#
.SYNOPSIS
    Connect the installed VS Code Continue extension to the native AI Station API.
.DESCRIPTION
    With -Apply, synchronize AI Station chat aliases while preserving
    unrelated models and backing up the previous files. The
    credential is read from the Windows task profile and written outside Git.
#>
[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'AIStation'),
    [switch]$Apply,
    [Alias('ConfigRoot')][string]$ContinueRoot = (Join-Path $env:USERPROFILE '.continue'),
    [string]$ModelAlias,
    [string]$RoleBrief
)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath($ContinueRoot)
. (Join-Path $PSScriptRoot 'native/Packages.ps1')
. (Join-Path $PSScriptRoot 'native/Ports.ps1')
$code = Find-AIStationVSCode
if (!$code) { throw 'Windows VS Code must be installed before configuring Continue.' }
$extensions = & $code --list-extensions --show-versions
if ($LASTEXITCODE -ne 0 -or !($extensions -match '^continue\.continue@')) {
    throw 'The Continue extension must be installed in Windows VS Code.'
}
$extensions -match '^continue\.continue@'
if (!$Apply) { return }

$profileFile = Join-Path $InstallRoot 'state/windows/profile.json'
$profile = if (Test-Path -LiteralPath $profileFile) { Get-Content -LiteralPath $profileFile -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
$routeFile = Join-Path $InstallRoot 'state/windows/chat-servers.json'
$routeState = if (Test-Path -LiteralPath $routeFile) { Get-Content -LiteralPath $routeFile -Raw | ConvertFrom-Json } else { $null }
$apiPort = 0
if ($routeState.gatewayPort -as [int] -and [int]$routeState.gatewayPort -ge 1024 -and [int]$routeState.gatewayPort -le 65535) { $apiPort = [int]$routeState.gatewayPort }
if (!$apiPort) { $apiPort = (Get-AIStationNativePorts -InstallRoot $InstallRoot).api }
$apiBase = "http://127.0.0.1:$apiPort/v1"
$protected = (Get-Content -LiteralPath (Join-Path $InstallRoot 'state/windows/api-key.dpapi') -Raw).Trim() | ConvertTo-SecureString
$key = ([pscredential]::new('ai-station',$protected)).GetNetworkCredential().Password
$modelResponse = Invoke-RestMethod -Uri "$apiBase/models" -Headers @{Authorization = "Bearer $key"} -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 10
$liveModels = @($modelResponse.data | ForEach-Object { [string]$_.id } | Where-Object { $_ })
if (!$liveModels) { throw 'The native AI Station API returned no live models.' }
$routes = @()
if ($routeState) { $routes = @($routeState.chatRoutes) }
if (!$routes) {
    if (!$profile.Model) { throw 'No chat route receipt exists and no local model is activated.' }
    $routes = @([pscustomobject]@{ alias = $profile.ModelName; kind = 'chat'; contextSize = $profile.ContextSize })
    if ($profile.AdditionalModelName) { $routes += [pscustomobject]@{ alias = $profile.AdditionalModelName; kind = 'vision'; contextSize = $profile.ContextSize } }
    $routes += @($profile.ConcurrentModels | ForEach-Object { [pscustomobject]@{ alias = $_.Name; kind = 'chat'; contextSize = $_.ContextSize } })
}
$routes = @($routes | Where-Object {
    $alias = [string]$_.alias
    $kind = [string]$_.kind
    $alias -and $liveModels -contains $alias -and (!$kind -or $kind -in @('chat','vision'))
})
if ($ModelAlias) {
    if ($routes.alias -notcontains $ModelAlias) { throw "Requested Continue model alias is not a verified live chat alias: $ModelAlias" }
    $routes = @($routes | Where-Object { $_.alias -eq $ModelAlias })
}
if (!$routes) { throw 'No verified live chat aliases were found for Continue.' }
$python = Join-Path $InstallRoot 'runtime/litellm/Scripts/python.exe'
$env:AI_STATION_CONTINUE_IMPORT_KEY = $key
$env:AI_STATION_CONTINUE_MODELS_JSON = (@($routes | ForEach-Object {
    [pscustomobject]@{ alias = [string]$_.alias; kind = [string]$_.kind; contextSize = [int]$_.contextSize }
}) | ConvertTo-Json -Compress)
$env:AI_STATION_CONTINUE_ROLE_BRIEF = $RoleBrief
$env:AI_STATION_CONTINUE_PRUNE = if ($ModelAlias) { '0' } else { '1' }
try {
    @'
import os
import json
import re
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

import yaml


def publish(path, contents):
    temp = path.with_name(path.name + ".ai-station.tmp")
    with temp.open("x", encoding="utf-8", newline="") as out:
        out.write(contents)
    temp.replace(path)


root, backup_root, api_base = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
config = root / "config.yaml"
dotenv = root / ".env"
source = config.read_text(encoding="utf-8-sig") if config.exists() else "name: AI Station\nversion: 1.0.0\nschema: v1\nmodels:\n"
data = yaml.safe_load(source)
if not isinstance(data, dict) or ("models" in data and data["models"] is not None and not isinstance(data["models"], list)):
    raise SystemExit("Continue config.yaml has an unsupported model list")

token = os.environ["AI_STATION_CONTINUE_IMPORT_KEY"]
routes = json.loads(os.environ["AI_STATION_CONTINUE_MODELS_JSON"])
if isinstance(routes, dict):
    routes = [routes]
role_brief = os.environ.get("AI_STATION_CONTINUE_ROLE_BRIEF") or ""
secret = "AI_STATION_LOCAL_KEY"
replacements = []
for route in routes:
    alias = str(route["alias"])
    replacement = {"name": alias, "provider": "openai", "model": alias,
                   "apiBase": api_base, "apiKey": "$" + "{{ secrets.AI_STATION_LOCAL_KEY }}",
                   "roles": ["chat", "edit", "apply", "summarize"]}
    context_size = int(route.get("contextSize") or 0)
    if context_size > 0:
        replacement["defaultCompletionOptions"] = {"contextLength": context_size}
    if role_brief:
        replacement["chatOptions"] = {"baseSystemMessage": role_brief}
    replacements.append(replacement)
entries = data.get("models") or []
if not isinstance(entries, list):
    raise SystemExit("Continue config.yaml has an unsupported model list")
seen = set()
for entry in entries:
    if isinstance(entry, dict) and entry.get("apiKey") == "$" + "{{ secrets.AI_STATION_LOCAL_KEY }}" and urlsplit(str(entry.get("apiBase", ""))).hostname in {"localhost", "127.0.0.1"}:
        for replacement in replacements:
            if entry.get("model") == replacement["model"]:
                name = entry.get("name", replacement["name"])
                for field in ("defaultCompletionOptions", "chatOptions"):
                    if field in replacement and isinstance(entry.get(field), dict):
                        entry[field] = {**entry[field], **replacement[field]}
                entry.update({field: value for field, value in replacement.items()
                              if field not in ("defaultCompletionOptions", "chatOptions") or field not in entry})
                entry["name"] = name
                seen.add(replacement["model"])
# A normal sync owns only rows carrying the managed secret reference. Remove
# stale managed aliases, but never touch unrelated providers or local rows.
if os.environ.get("AI_STATION_CONTINUE_PRUNE") == "1":
    desired = {replacement["model"] for replacement in replacements}
    entries[:] = [entry for entry in entries if not (
        isinstance(entry, dict) and entry.get("apiKey") == "$" + "{{ secrets.AI_STATION_LOCAL_KEY }}"
        and urlsplit(str(entry.get("apiBase", ""))).hostname in {"localhost", "127.0.0.1"}
        and entry.get("model") not in desired
    )]
for replacement in replacements:
    if replacement["model"] not in seen:
        entries.append(replacement)
data["models"] = entries
new_text = yaml.safe_dump(data, sort_keys=False, allow_unicode=True)

verified = yaml.safe_load(new_text)
if not all(any(entry.get("model") == replacement["model"] and
               entry.get("apiBase") == replacement["apiBase"] and
               entry.get("apiKey") == replacement["apiKey"]
               for entry in verified["models"])
           for replacement in replacements):
    raise SystemExit("The Windows Continue model did not pass configuration validation")

previous_env = dotenv.read_text(encoding="utf-8-sig") if dotenv.exists() else ""
line = f"{secret}={token}"
env_lines = [number for number, current in enumerate(previous_env.splitlines()) if re.match(rf"^\s*{secret}\s*=", current)]
if len(env_lines) > 1:
    raise SystemExit("Multiple Continue secret definitions must be resolved")
if env_lines:
    lines = previous_env.splitlines()
    lines[env_lines[0]] = line
    new_env = "\n".join(lines) + "\n"
else:
    new_env = (previous_env.rstrip("\r\n") + "\n" if previous_env else "") + line + "\n"

if new_text != source or new_env != previous_env:
    root.mkdir(parents=True, exist_ok=True)
    backup = backup_root / datetime.now(timezone.utc).strftime("continue-%Y%m%dT%H%M%S%fZ")
    backup.mkdir(parents=True)
    for path in (config, dotenv):
        if path.exists():
            shutil.copy2(path, backup / path.name)
    if new_env != previous_env:
        publish(dotenv, new_env)
    if new_text != source or not config.exists():
        publish(config, new_text)
print("Continue's verified local chat aliases use Windows AI Station.")
'@ | & $python -B - $root (Join-Path $InstallRoot 'migration') $apiBase
    if ($LASTEXITCODE -ne 0) { throw 'Native Continue configuration failed.' }
} finally {
    Remove-Item Env:AI_STATION_CONTINUE_IMPORT_KEY -ErrorAction SilentlyContinue
    Remove-Item Env:AI_STATION_CONTINUE_MODELS_JSON -ErrorAction SilentlyContinue
    Remove-Item Env:AI_STATION_CONTINUE_ROLE_BRIEF -ErrorAction SilentlyContinue
    Remove-Item Env:AI_STATION_CONTINUE_PRUNE -ErrorAction SilentlyContinue
    Remove-Variable key -ErrorAction SilentlyContinue
}
