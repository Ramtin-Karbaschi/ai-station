#!/usr/bin/env bash
# Bootstrap AI Station on Linux.
set -Eeuo pipefail

if [[ ${1:-} == --cpu ]]; then
  shift
  mode=cpu
elif [[ ${1:-} == --nvidia ]]; then
  shift
  mode=nvidia
elif command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L 2>/dev/null | grep -q '^GPU '; then
  mode=nvidia
else
  mode=cpu
fi

if [[ $mode == cpu ]]; then
  here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
  if [[ ! -f "$here/cpu/ai-station" ]]; then
    echo "CPU setup needs the extracted Linux install pack or a source checkout." >&2
    exit 1
  fi
  action=install
  if [[ ${1:-} == --plan ]]; then
    action=plan
    shift
  fi
  exec python3 "$here/cpu/ai-station" "$action" "$@"
fi

if (( $# )); then
  echo "Usage: $0 [--nvidia | --cpu [--plan] [CPU options]]" >&2
  exit 2
fi

REPO_URL="${AI_STATION_REPO_URL:-https://github.com/Ramtin-Karbaschi/ai-station.git}"
CLONE_DIR="${AI_STATION_CLONE_DIR:-/tmp/ai-station-src}"
BRANCH="${AI_STATION_BRANCH:-main}"

echo "AI Station Linux bootstrap"
echo "Repo:   $REPO_URL"
echo "Branch: $BRANCH"
echo

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "ERROR: missing required command: $1" >&2
    exit 1
  }
}

need git
need docker
need nvidia-smi

echo "GPU:"
nvidia-smi -L | head -1
echo "Docker Compose:"
docker compose version | head -1
echo

if [[ -d "$CLONE_DIR/.git" ]]; then
  git -C "$CLONE_DIR" fetch --prune origin
  git -C "$CLONE_DIR" checkout "$BRANCH"
  git -C "$CLONE_DIR" pull --ff-only origin "$BRANCH"
else
  git clone --branch "$BRANCH" "$REPO_URL" "$CLONE_DIR"
fi

cd "$CLONE_DIR"
chmod +x scripts/install.sh scripts/ai scripts/*.sh 2>/dev/null || true

./scripts/install.sh --validate-only
sudo ./scripts/install.sh

echo
echo "Done."
echo "Open WebUI: http://127.0.0.1:3000"
echo "App API:    http://127.0.0.1:4000/v1"
echo "Try:        ai status && ai verify"
