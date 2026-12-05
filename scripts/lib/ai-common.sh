#!/usr/bin/env bash
# Shared helpers for AI Station platform CLI.
set -Eeuo pipefail

AI_STATION_ROOT="${AI_STATION_ROOT:-/opt/ai-station}"
AI_STATION_DATA="${AI_STATION_DATA:-/srv/ai-station}"
AI_STATE_DIR="${AI_STATE_DIR:-$AI_STATION_DATA/runtime}"
AI_ACTIVE_PROFILE_FILE="${AI_ACTIVE_PROFILE_FILE:-$AI_STATE_DIR/active-heavy-profile}"

HEAVY_PROFILES=(general coder reasoning vision ornith qwen38 qwen4 longwriter)
OPTIONAL_PROFILES=(reranker asr ocr-vl)
EXPERIMENTAL_GPU_OVERLAYS=(
  "comfyui-experimental:compose.comfyui.experimental.yaml:comfyui-experimental"
  "ocr-vl:compose.local-builds.yaml:ocr-vl"
)

ai_root() {
  cd "$AI_STATION_ROOT"
}

ai_compose() {
  ai_root
  "$AI_STATION_ROOT/scripts/compose-ai-station.sh" "$@"
}

ai_load_env_value() {
  local key="$1"
  python3 - "${AI_STATION_ROOT}/.env" "$key" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
key = sys.argv[2]
if not path.exists():
    raise SystemExit(0)
for line in path.read_text(encoding="utf-8").splitlines():
    line = line.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    k, v = line.split("=", 1)
    if k.strip() == key:
        print(v.strip().strip('"').strip("'"))
        break
PY
}

ai_master_key() {
  ai_load_env_value LITELLM_MASTER_KEY
}

ai_wait_url() {
  local url="$1"
  local label="$2"
  local attempts="${3:-180}"
  local i
  for ((i = 1; i <= attempts; i++)); do
    if curl -fsS --max-time 3 "$url" >/dev/null 2>&1; then
      echo "OK: $label"
      return 0
    fi
    sleep 2
  done
  echo "ERROR: $label not ready: $url" >&2
  return 1
}

ai_compose_container_id() {
  local service="$1"
  ai_compose ps -q "$service" 2>/dev/null | tr -d '[:space:]'
}

ai_wait_compose_service() {
  local service="$1"
  local desired="${2:-running}"
  local attempts="${3:-180}"
  local i cid state health

  for ((i = 1; i <= attempts; i++)); do
    cid="$(ai_compose_container_id "$service")"
    if [[ -n "$cid" ]]; then
      state="$(
        docker inspect -f '{{.State.Status}}' "$cid" 2>/dev/null || true
      )"
      health="$(
        docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$cid" 2>/dev/null || true
      )"
      case "$desired" in
        running)
          if [[ "$state" == "running" ]]; then
            echo "OK: compose service running ($service)"
            return 0
          fi
          ;;
        healthy)
          if [[ "$state" == "running" && "$health" == "healthy" ]]; then
            echo "OK: compose service healthy ($service)"
            return 0
          fi
          ;;
        *)
          echo "ERROR: unknown desired compose state '$desired'" >&2
          return 1
          ;;
      esac
    fi
    sleep 2
  done

  echo "ERROR: compose service not ${desired}: ${service}" >&2
  if [[ -n "$cid" ]]; then
    docker inspect -f 'state={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}n/a{{end}}' "$cid" 2>/dev/null >&2 || true
  fi
  return 1
}

ai_ensure_network() {
  if ! docker network inspect ai-platform >/dev/null 2>&1; then
    docker network create ai-platform >/dev/null
    echo "Created docker network: ai-platform"
  fi
}

ai_ensure_docker() {
  systemctl start docker >/dev/null 2>&1 || true
  if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker daemon is not reachable from WSL." >&2
    echo "Start Docker Desktop on Windows, then retry." >&2
    return 1
  fi
}

ai_dump_published_ports() {
  echo "--- loopback listeners ---" >&2
  ss -lntp 2>/dev/null | grep -E \
    ':(3000|5432|5678|6379|8082|8083|8084|8085|8086|8087|8088|8090|8091|8092|8093|8888|8889|8890|9998)\b' >&2 || true
  echo "--- ai-station containers ---" >&2
  docker ps -a --filter name=ai-station \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' >&2 || true
}

# Docker Desktop on WSL2 sometimes returns HTTP 500 from /forwards/expose
# while publishing 127.0.0.1 ports (Tika :9998 is a frequent hit). Retry
# after dropping containers stuck in "Created".
ai_retry_compose() {
  local attempt
  for attempt in 1 2 3; do
    if ai_compose "$@"; then
      return 0
    fi
    echo "WARNING: docker compose failed (attempt ${attempt}/3)." >&2
    if (( attempt < 3 )); then
      echo "Retrying; Docker Desktop WSL port forwarding can return HTTP 500." >&2
      docker ps -aq --filter name=ai-station --filter status=created \
        | xargs -r docker rm -f >/dev/null 2>&1 || true
      sleep $((attempt * 3))
    fi
  done
  echo "ERROR: docker compose failed after 3 attempts: $*" >&2
  echo "If the log mentioned /forwards/expose or ports are not available:" >&2
  echo "  restart Docker Desktop on Windows, wait until it is ready, then Start again." >&2
  ai_dump_published_ports
  return 1
}

ai_stop_experimental_gpu_overlays() {
  ai_assert_comfyui_idle
  local root="${AI_STATION_ROOT:-/opt/ai-station}"
  local entry profile overlay service
  (
    cd "$root"
    for entry in "${EXPERIMENTAL_GPU_OVERLAYS[@]}"; do
      IFS=':' read -r profile overlay service <<<"$entry"
      # Full COMPOSE_FILE chain: ComfyUI is a profiled service, not an orphan.
      ai_compose --profile "$profile" stop "$service" 2>/dev/null || true
    done
    # Retired SGLang overlay: drop a leftover container if an old
    # active-profile file still names it.
    docker rm -f ai-station-sglang-experimental >/dev/null 2>&1 || true
  )
}

ai_assert_comfyui_idle() {
  if [[ "$(docker inspect -f '{{.State.Running}}' ai-station-comfyui-experimental 2>/dev/null || true)" != true ]]; then
    return 0
  fi
  python3 - <<'PY'
import json
import urllib.request
try:
    with urllib.request.urlopen("http://127.0.0.1:8188/queue", timeout=5) as response:
        queue = json.load(response)
    if not isinstance(queue, dict) or not all(isinstance(queue.get(k), list)
                                              for k in ("queue_running", "queue_pending")):
        raise ValueError("invalid media queue")
    if queue["queue_running"] or queue["queue_pending"]:
        raise ValueError("ComfyUI generation is busy; wait for the queue to complete")
except (OSError, ValueError) as exc:
    raise SystemExit(f"ERROR: GPU switch deferred: {exc}")
PY
}

ai_start_gpu_overlay() {
  local profile="$1" service="$2"
  if [[ -z "${AI_LIFECYCLE_LOCK_FD:-}" ]]; then
    ai_lifecycle_lock provider-start
  fi
  if [[ "$profile" == comfyui-experimental ]]; then
    ai_prepare_comfyui_runtime_dirs
  fi
  cmd_models_stop
  ai_retry_compose --profile "$profile" up -d "$service"
  if [[ "$profile" == comfyui-experimental ]]; then
    ai_wait_url http://127.0.0.1:8188/system_stats ComfyUI 90
  fi
  ai_set_active_heavy_profile "$profile"
}

ai_compose_env_file_args() {
  local extra="${AI_STATION_DATA:-/srv/ai-station}/runtime/compose-operator.env"
  printf '%s\n' --env-file .env
  if [[ -f "$extra" ]]; then
    printf '%s\n' --env-file "$extra"
  fi
}

ai_prepare_comfyui_runtime_dirs() {
  local data="${AI_STATION_DATA:-/srv/ai-station}"
  python3 "${AI_STATION_ROOT}/scripts/operator_output.py" ensure
  mkdir -p \
    "$data/runtime/comfyui/input" \
    "$data/runtime/comfyui/output" \
    "$data/runtime/comfyui/user/default/workflows" \
    "$data/models/comfyui/checkpoints" \
    "$data/models/comfyui/diffusion_models" \
    "$data/models/comfyui/text_encoders" \
    "$data/models/comfyui/vae" \
    "$data/models/comfyui/loras" \
    "$data/models/comfyui/controlnet"
  python3 - "$data/runtime/comfyui/user/default/comfy.settings.json" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
path.parent.mkdir(parents=True, exist_ok=True)
data = {}
if path.is_file():
    try:
        loaded = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(loaded, dict):
            data = loaded
    except json.JSONDecodeError:
        data = {}
data.setdefault("Comfy.TutorialCompleted", True)
data.setdefault("Comfy.RightSidePanel.IsOpen", True)
path.write_text(json.dumps(data, indent=4) + "\n", encoding="utf-8")
PY
}

ai_prepare_n8n_runtime_dirs() {
  local data="${AI_STATION_DATA:-/srv/ai-station}"
  local dir="$data/runtime/n8n"
  mkdir -p "$dir"
  chmod 700 "$dir" 2>/dev/null || true
  # Official n8n image runs as uid 1000 (node).
  chown -R 1000:1000 "$dir" 2>/dev/null || true
}

ai_ensure_n8n_encryption_key() {
  local existing
  existing="$(ai_load_env_value N8N_ENCRYPTION_KEY)"
  if [[ -n "$existing" ]]; then
    return 0
  fi
  python3 - "${AI_STATION_ROOT}/.env" <<'PY'
from __future__ import annotations

import pathlib
import secrets
import sys

path = pathlib.Path(sys.argv[1])
key = secrets.token_urlsafe(36)
if not path.is_file():
    path.write_text(f"N8N_ENCRYPTION_KEY={key}\n", encoding="utf-8")
    path.chmod(0o600)
    raise SystemExit(0)
text = path.read_text(encoding="utf-8")
lines = text.splitlines()
found = False
out = []
for line in lines:
    stripped = line.strip()
    if stripped.startswith("N8N_ENCRYPTION_KEY="):
        current = stripped.split("=", 1)[1].strip().strip('"').strip("'")
        if current:
            raise SystemExit(0)
        out.append(f"N8N_ENCRYPTION_KEY={key}")
        found = True
    else:
        out.append(line)
if not found:
    if out and out[-1] != "":
        out.append("")
    out.append("# Optional n8n workflow client (ADR-021).")
    out.append(f"N8N_ENCRYPTION_KEY={key}")
path.write_text("\n".join(out).rstrip() + "\n", encoding="utf-8")
path.chmod(0o600)
PY
}

ai_last_or_default_profile() {
  local profile
  profile="$(ai_active_heavy_profile 2>/dev/null || true)"
  profile="$(tr -d '[:space:]' <<<"$profile")"
  if ! ai_is_heavy_profile "$profile"; then
    profile="$(ai_load_env_value AI_STATION_DEFAULT_PROFILE)"
  fi
  if ! ai_is_heavy_profile "$profile"; then
    profile=general
  fi
  printf '%s\n' "$profile"
}

ai_ensure_state_dir() {
  mkdir -p "$AI_STATE_DIR"
}

# Serialize start/stop/restart so concurrent Manager/Desktop actions cannot
# tear down postgres/redis while another start is still bringing the stack up.
AI_LIFECYCLE_LOCK_FILE="${AI_LIFECYCLE_LOCK_FILE:-$AI_STATE_DIR/lifecycle.lock}"

ai_lifecycle_lock() {
  local action="${1:-lifecycle}"
  [[ -n "${AI_LIFECYCLE_LOCK_FD:-}" ]] && return 0
  ai_ensure_state_dir
  # Do not erase the holder's diagnostic before acquiring its lock.
  exec {AI_LIFECYCLE_LOCK_FD}>>"$AI_LIFECYCLE_LOCK_FILE"
  # Keep the same inode and permissions usable by the root gateway and the
  # operator group.  Never replace this file: flock ownership is inode-based.
  if ! flock -n "$AI_LIFECYCLE_LOCK_FD"; then
    local holder
    holder="$(head -n 1 "$AI_LIFECYCLE_LOCK_FILE" 2>/dev/null || true)"
    echo "ERROR: another AI Station ${action} is already in progress." >&2
    if [[ -n "$holder" ]]; then
      echo "  lock holder: $holder" >&2
    fi
    echo "Close other Manager/Desktop start-stop windows and retry." >&2
    exit 4
  fi
  chmod 660 "$AI_LIFECYCLE_LOCK_FILE" 2>/dev/null || true
  chgrp --reference="$(dirname "$AI_LIFECYCLE_LOCK_FILE")" "$AI_LIFECYCLE_LOCK_FILE" 2>/dev/null || true
  printf '%s action=%s pid=%s ppid=%s\n' \
    "$(date -Is)" \
    "$action" \
    "$$" \
    "$PPID" \
    >"$AI_LIFECYCLE_LOCK_FILE" || true
}

ai_ensure_host_gateway() {
  local unit="$1"
  local url="$2"
  local label="$3"

  if systemctl is-active --quiet "$unit" \
    && curl -fsS --max-time 3 "$url" >/dev/null 2>&1; then
    echo "OK: $label already healthy"
    return 0
  fi

  systemctl restart "$unit" >/dev/null 2>&1 || true
  ai_wait_url "$url" "$label" 60
}

ai_active_heavy_profile() {
  local marker="" running="" p
  if [[ -f "$AI_ACTIVE_PROFILE_FILE" ]]; then
    marker="$(cat "$AI_ACTIVE_PROFILE_FILE")"
  fi
  # The API gateway also switches heavy models, so its live container can
  # differ from the CLI marker. Prefer the observed runtime when Docker works.
  if running="$(docker ps --format '{{.Names}}' 2>/dev/null)"; then
    if [[ -n "$marker" ]] && grep -qx "ai-station-llm-${marker}" <<<"$running"; then
      echo "$marker"
      return 0
    fi
    for p in "${HEAVY_PROFILES[@]}"; do
      if grep -qx "ai-station-llm-${p}" <<<"$running"; then
        echo "$p"
        return 0
      fi
    done
    if [[ "$marker" == "comfyui-experimental" || "$marker" == "ocr-vl" || "$marker" == "sglang-experimental" ]]; then
      echo "$marker"
      return 0
    fi
    echo ""
    return 0
  fi
  if [[ -n "$marker" ]]; then
    echo "$marker"
    return 0
  fi
  for p in "${HEAVY_PROFILES[@]}"; do
    if ai_compose ps --status running --services 2>/dev/null | grep -qx "llm-${p}"; then
      echo "$p"
      return 0
    fi
  done
  # legacy service name
  if ai_compose ps --status running --services 2>/dev/null | grep -qx "llm-general"; then
    echo "general"
    return 0
  fi
  echo ""
}

ai_set_active_heavy_profile() (
  ai_ensure_state_dir
  if [[ -z "${1:-}" ]]; then
    rm -f "$AI_ACTIVE_PROFILE_FILE"
  else
    # Manager runs as root; CLI operators must still be able to replace its
    # marker. Publish through the writable directory instead of truncating
    # a file owned by another account, and never expose a partial value.
    local temporary
    temporary="$(mktemp "${AI_ACTIVE_PROFILE_FILE}.XXXXXX")"
    trap 'rm -f "$temporary"' EXIT
    printf '%s\n' "$1" >"$temporary"
    chgrp --reference="$(dirname "$AI_ACTIVE_PROFILE_FILE")" "$temporary"
    chmod 660 "$temporary"
    mv -fT "$temporary" "$AI_ACTIVE_PROFILE_FILE"
  fi
)

ai_profile_service() {
  case "$1" in
    general) echo "llm-general" ;;
    coder) echo "llm-coder" ;;
    reasoning) echo "llm-reasoning" ;;
    vision) echo "llm-vision" ;;
    ornith) echo "llm-ornith" ;;
    qwen38) echo "llm-qwen38" ;;
    qwen4) echo "llm-qwen4" ;;
    longwriter) echo "llm-longwriter" ;;
    reranker) echo "reranker" ;;
    asr) echo "asr-qwen3" ;;
    ocr-vl) echo "ocr-vl" ;;
    comfyui-experimental) echo "comfyui-experimental" ;;
    *) return 1 ;;
  esac
}

ai_profile_port() {
  case "$1" in
    general) echo "8082" ;;
    coder) echo "8083" ;;
    reasoning) echo "8084" ;;
    vision) echo "8085" ;;
    ornith) echo "8086" ;;
    qwen38) echo "8087" ;;
    qwen4) echo "8094" ;;
    longwriter) echo "8088" ;;
    reranker) echo "8091" ;;
    asr) echo "8092" ;;
    ocr-vl) echo "8093" ;;
    comfyui-experimental) echo "8188" ;;
    *) return 1 ;;
  esac
}

ai_profile_alias() {
  case "$1" in
    general) echo "local-general" ;;
    coder) echo "local-coder" ;;
    reasoning) echo "local-reasoning" ;;
    vision) echo "local-vision" ;;
    ornith) echo "local-ornith" ;;
    qwen38) echo "local-qwen38" ;;
    qwen4) echo "local-qwen4" ;;
    longwriter) echo "local-longwriter" ;;
    reranker) echo "local-reranker" ;;
    asr) echo "local-asr" ;;
    ocr-vl) echo "local-ocr-vl" ;;
    *) return 1 ;;
  esac
}

ai_is_heavy_profile() {
  local p
  for p in "${HEAVY_PROFILES[@]}"; do
    [[ "$p" == "$1" ]] && return 0
  done
  return 1
}

ai_vram_free_mib() {
  local executable
  executable="$(command -v nvidia-smi || true)"
  if [[ -z "$executable" && -x /usr/lib/wsl/lib/nvidia-smi ]]; then
    executable=/usr/lib/wsl/lib/nvidia-smi
  fi
  [[ -n "$executable" ]] || { echo "0"; return; }
  "$executable" --query-gpu=memory.free --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -d ' ' || echo "0"
}

# Return only the normalized live GPU visibility class used by lifecycle
# decisions.  Cached hardware-profile.json and VRAM pressure are deliberately
# not substitutes for this probe: a visible adapter always keeps the normal
# GPU path, even when admission later rejects it as busy.
ai_runtime_gpu_status() {
  PYTHONPATH="$AI_STATION_ROOT" python3 - <<'PY'
from scripts.lib.hardware_detect import probe_runtime_gpu

print(str(probe_runtime_gpu().get("status") or "unknown"))
PY
}

# CPU chat is a local, explicit opt-in.  Keep the authorization narrow: only
# the exact general/default model may use the bounded CPU provider, and only
# the loopback-only provider declared by the registry is accepted.
ai_cpu_fallback_enabled() {
  PYTHONPATH="$AI_STATION_ROOT" python3 - <<'PY'
from apps.gateway.app.admission import load_providers

policy = (load_providers().get("runtime_policy") or {}).get("cpu_chat_fallback") or {}
enabled = (
    policy.get("enabled") is True
    and policy.get("local_only") is True
    and policy.get("provider_id") == "llama-cpp-general-cpu"
    and policy.get("model_id") == "general-qwen38-27b"
)
print("true" if enabled else "false")
PY
}

ai_assert_admission_startable() {
  python3 -c 'import json,sys
decision=json.load(sys.stdin)["decision"]
if decision not in {"START", "STOP_CONFLICTING_PROVIDER_AND_START"}:
    raise SystemExit("ERROR: provider was not started; admission decision is " + decision)'
}

# Diagnostic-only cross-check: warns (does not change any decision) when the
# active-heavy marker says a heavy profile is loaded but the probed free VRAM
# is implausibly close to the full GPU total. See docs/TROUBLESHOOTING.md,
# "nvidia-smi VRAM free looks wrong after heavy container churn".
ai_vram_probe_warning() {
  local active="$1"
  # Media models are loaded lazily, so a healthy idle server can have free VRAM.
  [[ "$active" == comfyui-experimental ]] && return 0
  local free_vram_mib="$2"
  [[ -n "$active" ]] || return 0
  PYTHONPATH="$AI_STATION_ROOT" python3 - "$active" "$free_vram_mib" <<'PY' 2>/dev/null || true
import sys
from apps.gateway.app.admission import load_hardware, vram_probe_looks_stale
active = sys.argv[1]
free_vram_mib = int(sys.argv[2]) if sys.argv[2].isdigit() else 0
warning = vram_probe_looks_stale(free_vram_mib, [active], load_hardware())
if warning:
    print(warning)
PY
}

ai_yaml_get_projects() {
  python3 - <<'PY'
from pathlib import Path
try:
    import yaml
except ImportError:
    # Minimal parser fallback: list project ids under projects:
    text = Path("/opt/ai-station/config/registry/projects.yaml").read_text(encoding="utf-8")
    print(text)
    raise SystemExit(0)
data = yaml.safe_load(Path("/opt/ai-station/config/registry/projects.yaml").read_text(encoding="utf-8")) or {}
for project in data.get("projects") or []:
    print(project.get("id", ""))
PY
}
