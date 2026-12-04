#!/usr/bin/env sh
# Resolve the Windows CLI on every launch; VS Code updates replace its folder.
set -eu
windows_code="${AI_STATION_WINDOWS_CODE:-/mnt/c/Program Files/Microsoft VS Code/bin/code}"
vscode_root="$(dirname "$(dirname "$windows_code")")"
version_folder="$(sed -n 's/^VERSIONFOLDER="\([^"]*\)"/\1/p' "$windows_code" | head -n 1)"
case "$version_folder" in
  ''|.|..|*[!A-Za-z0-9._-]*) echo 'ERROR: invalid VS Code CLI version folder' >&2; exit 1 ;;
esac
cli_path="$vscode_root/$version_folder/resources/app/out/cli.js"
if [ ! -f "$cli_path" ]; then
  echo 'ERROR: current VS Code CLI is missing; repair the Windows installation' >&2
  exit 1
fi
export ELECTRON_RUN_AS_NODE=1
export WSLENV="ELECTRON_RUN_AS_NODE/w${WSLENV:+:$WSLENV}"
windows_cli="$(wslpath -m "$cli_path")"
exec "${AI_STATION_WSL_INIT:-/init}" "$vscode_root/Code.exe" \
  "$vscode_root/Code.exe" "$windows_cli" "$@"
