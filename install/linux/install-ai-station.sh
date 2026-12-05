#!/usr/bin/env bash
# Bootstrap AI Station on Ubuntu-class Linux with NVIDIA + Docker.
set -Eeuo pipefail

REPO_URL="${AI_STATION_REPO_URL:-https://github.com/Ramtin-Karbaschi/ai-station.git}"
CLONE_DIR="${AI_STATION_CLONE_DIR:-}"
BRANCH="${AI_STATION_BRANCH:-main}"

echo "AI Station Linux bootstrap"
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

echo "GPU:"
nvidia-smi -L | head -1
echo "Docker Compose:"
docker compose version | head -1
echo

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

echo
echo "Done."
echo "Open WebUI: http://127.0.0.1:3000"
echo "App API:    http://127.0.0.1:4000/v1"
echo "Try:        sudo /opt/ai-station/scripts/ai verify"
