#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OFFLINE_CONFIG=0
if [[ "${1:-}" == "--offline-config" ]]; then
  shift
  if [[ "${1:-}" != "config" ]]; then
    echo "ERROR: --offline-config is only valid for the Compose config command." >&2
    echo "Use it as: scripts/compose-ai-station.sh --offline-config config --quiet" >&2
    exit 2
  fi
  OFFLINE_CONFIG=1
fi

BASE_ENV_FILE=".env"
if (( OFFLINE_CONFIG )); then
  BASE_ENV_FILE=".env.example"
  # Compose may still load service env files while serializing JSON.
  export AI_STATION_MODELS_ENV_FILE=/dev/null
  if [[ ! -r "$BASE_ENV_FILE" ]]; then
    echo "ERROR: offline Compose validation requires a readable $BASE_ENV_FILE." >&2
    exit 2
  fi
fi

if [[ -f "$BASE_ENV_FILE" ]]; then
  # Read Compose defaults without sourcing the whole env file (values may contain spaces).
  env_compose_file="$(
    python3 - "$BASE_ENV_FILE" <<'PY'
from pathlib import Path
import sys
for line in Path(sys.argv[1]).read_text(encoding="utf-8").splitlines():
    line = line.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    key, value = line.split("=", 1)
    if key.strip() == "COMPOSE_FILE":
        print(value.strip().strip('"').strip("'"))
        break
PY
  )"
  if (( OFFLINE_CONFIG )) && [[ -n "${env_compose_file}" ]]; then
    export COMPOSE_FILE="$env_compose_file"
  elif [[ -z "${COMPOSE_FILE:-}" && -n "${env_compose_file}" ]]; then
    export COMPOSE_FILE="$env_compose_file"
  fi

  env_project_name="$(
    python3 - "$BASE_ENV_FILE" <<'PY'
from pathlib import Path
import sys
for line in Path(sys.argv[1]).read_text(encoding="utf-8").splitlines():
    line = line.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    key, value = line.split("=", 1)
    if key.strip() == "COMPOSE_PROJECT_NAME":
        print(value.strip().strip('"').strip("'"))
        break
PY
  )"
  if (( OFFLINE_CONFIG )) && [[ -n "${env_project_name}" ]]; then
    export COMPOSE_PROJECT_NAME="$env_project_name"
  elif [[ -z "${COMPOSE_PROJECT_NAME:-}" && -n "${env_project_name}" ]]; then
    export COMPOSE_PROJECT_NAME="$env_project_name"
  fi
fi

OPERATOR_ENV="${AI_STATION_DATA:-/srv/ai-station}/runtime/compose-operator.env"
ENV_FILE_ARGS=()
if [[ -f "$BASE_ENV_FILE" ]]; then
  if [[ ! -r "$BASE_ENV_FILE" ]]; then
    echo "ERROR: Compose environment file exists but is not readable: $BASE_ENV_FILE" >&2
    exit 2
  fi
  ENV_FILE_ARGS+=(--env-file "$BASE_ENV_FILE")
fi
if (( ! OFFLINE_CONFIG )) && [[ -e "$OPERATOR_ENV" || -L "$OPERATOR_ENV" ]]; then
  if [[ ! -f "$OPERATOR_ENV" || ! -r "$OPERATOR_ENV" ]]; then
    echo "ERROR: Compose operator override exists but is not a readable regular file:" >&2
    echo "  $OPERATOR_ENV" >&2
    echo "Runtime Compose commands require this override; it was not skipped." >&2
    echo "Check its owner/group/mode with: stat -c '%U:%G %a %n' '$OPERATOR_ENV'" >&2
    echo "Grant read access to the Compose operator under the deployment's approved group policy; keep write access restricted." >&2
    exit 2
  fi
  ENV_FILE_ARGS+=(--env-file "$OPERATOR_ENV")
fi

# Docker Desktop / WSL interop: when this script runs from the Windows control
# panel, PowerShell captures stdout into its pipeline while stderr stays on the
# console. Compose then selects its TTY progress renderer from one stream and
# asks the other one for a console, which fails with
# "failed to get console: provided file is not a console".
# Force the plain renderer unless both streams really are a terminal.
UI_ARGS=()
if [[ -n "${AI_STATION_COMPOSE_PROGRESS:-}" ]]; then
  UI_ARGS=(--ansi never --progress "${AI_STATION_COMPOSE_PROGRESS}")
elif [[ ! -t 1 || ! -t 2 ]]; then
  UI_ARGS=(--ansi never --progress plain)
fi

exec docker compose \
  --project-name "${COMPOSE_PROJECT_NAME:-ai-station}" \
  "${ENV_FILE_ARGS[@]}" \
  ${UI_ARGS[@]+"${UI_ARGS[@]}"} \
  "$@"
