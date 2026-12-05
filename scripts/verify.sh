#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/.."

ROOT="$PWD"
AI_STATION_ROOT="$ROOT"
# shellcheck source=scripts/lib/ai-common.sh
source "$ROOT/scripts/lib/ai-common.sh"
# shellcheck source=scripts/lib/chat-readiness.sh
source "$ROOT/scripts/lib/chat-readiness.sh"

fail=0
active_profile=""
finished=0
checks=()

emit_json() {
  local status="$1"
  if (( ! finished )); then
    checks+=(verifier failed "Run ai verify to diagnose the interrupted check.")
  fi
  printf '%s\0' "${checks[@]}" | python3 -c '
import json
import sys

fields = sys.stdin.buffer.read().decode().split("\0")[:-1]
checks = [
    {"id": check, "status": status, "next_step": next_step or None}
    for check, status, next_step in zip(fields[::3], fields[1::3], fields[2::3], strict=True)
]
print(json.dumps({
    "schema_version": 1,
    "ok": sys.argv[1] == "0",
    "checks": checks,
}, indent=2))
' "$status" >&3
}

if [[ "${1:-}" == "--json" && "$#" == 1 ]]; then
  exec 3>&1 1>/dev/null 2>&1
  trap 'emit_json "$?"' EXIT
elif (( $# )); then
  echo "Usage: verify.sh [--json]" >&2
  exit 2
fi

record_check() {
  local id="$1" status="$2" next_step="${3:-}"
  checks+=("$id" "$status" "$next_step")
  if [[ "$status" == failed ]]; then
    fail=1
  fi
}

check_url() {
  local url="$1" label="$2" id="$3" next_step="$4"
  if curl -fsS --max-time 15 "$url" >/dev/null 2>&1; then
    echo "OK: $label"
    record_check "$id" passed
  else
    echo "FAIL: $label ($url)"
    record_check "$id" failed "$next_step"
    return 1
  fi
}

check_post_route_not_404() {
  local url="$1"
  local label="$2"
  local status
  status="$(curl -sS -o /dev/null -w "%{http_code}" --max-time 15 -X POST "$url" 2>/dev/null || true)"
  case "$status" in
    400|415|422|2*|3*)
      echo "OK: $label"
      record_check unified_stt_route passed
      ;;
    *)
      echo "FAIL: $label ($url returned ${status:-000})"
      record_check unified_stt_route failed "Check the host gateway and ASR service in ai status."
      ;;
  esac
}

active_profile="$(ai_active_heavy_profile || true)"
# Keep enough bounded output budget for reasoning-enabled templates to emit
# visible text after their private reasoning channel.
chat_max_tokens=512
chat_reasoning_effort=low
runtime_mode=""
runtime_health_json="$(curl -fsS --max-time 5 http://127.0.0.1:8888/health 2>/dev/null || true)"
if [[ -n "$runtime_health_json" ]]; then
  runtime_mode="$(printf '%s' "$runtime_health_json" | python3 -c '
import json, sys
try:
    payload = json.load(sys.stdin)
except (json.JSONDecodeError, UnicodeDecodeError):
    payload = {}
print(payload.get("active_runtime_mode") or "")
' 2>/dev/null || true)"
fi
# Host /health is authoritative for the non-heavy CPU fallback.  A stale GPU
# marker must not send verification back to :8082 or trigger a new launch.
if [[ "$runtime_mode" == "cpu_fallback" ]]; then
  active_profile=""
fi
runtime_ready=0

case "$active_profile" in
  general) chat_model="Qwen3.8-27B-UD-Q4_K_M" ;;
  coder|ornith) chat_model="Ornith-1.5-35B-Q4_K_M" ;;
  reasoning)
    chat_model="Qwen3.8-27B-Reasoning-UD-Q4_K_M"
    ;;
  vision) chat_model="Qwen3.8-27B-Vision-UD-Q4_K_M" ;;
  qwen38) chat_model="Qwen3.8-27B-UD-Q4_K_M" ;;
  longwriter) chat_model="LongWriter-Zero-32B-Q4_K_M" ;;
  comfyui-experimental)
    echo "FAIL: no active chat model; ComfyUI is a media runtime"
    ;;
  "")
    if [[ "$runtime_mode" == "cpu_fallback" ]]; then
      chat_model="Qwen3.8-27B-UD-Q4_K_M"
      chat_max_tokens=128
      chat_reasoning_effort=none
      echo "Detected active bounded CPU chat runtime via host /health."
    else
      echo "FAIL: no active GPU or CPU chat runtime; verify will not launch one"
    fi
    ;;
  *)
    echo "FAIL: no chat canary mapping for active profile '$active_profile'"
    ;;
esac

if [[ -n "${chat_model:-}" ]]; then
  record_check chat_profile passed
else
  record_check chat_profile failed "Run ai status, then start a supported chat profile."
fi

check_url http://127.0.0.1:3000 "Open WebUI" open_webui "Run ai logs webui." || true
check_url http://127.0.0.1:4000/health/liveliness "LiteLLM Gateway" litellm "Run ai logs gateway." || true
check_url http://127.0.0.1:8888/health "Host Gateway" host_gateway "Check the host gateway service in ai status." || true
check_url http://127.0.0.1:8890/health "UI Gateway" ui_gateway "Check the UI gateway service in ai status." || true
check_url http://127.0.0.1:9998/tika "Apache Tika" tika "Run ai logs tika." || true
check_url "http://127.0.0.1:8889/search?q=test&format=json" "SearXNG" searxng "Run ai status and check the SearXNG container." || true
check_url http://127.0.0.1:8090/v1/models "Embedding Server" embedding "Check the embedding service and verify its files with ai models verify." || true
check_url http://127.0.0.1:8091/v1/models "Reranker Server" reranker "Check the reranker service and verify its files with ai models verify." || true
check_url http://127.0.0.1:8092/v1/models "Qwen3-ASR" asr "Check the ASR service and verify its files with ai models verify." || true
check_post_route_not_404 http://127.0.0.1:8888/v1/audio/transcriptions "Host Gateway unified STT route"

# Gateways must stay on loopback. The host gateway may additionally expose its
# TCP proxy on the exact docker0 bridge address so containers can reach the
# loopback-bound application without opening a wildcard or LAN listener.
assert_loopback_listener() {
  local port="$1"
  local label="$2"
  local id="$3" allowed_bridge_host="${4:-}"
  local listeners
  listeners="$(ss -lntp 2>/dev/null | awk -v p=":${port}$" '$4 ~ p {print $4}' || true)"
  if [[ -z "$listeners" ]]; then
    echo "FAIL: $label is not listening on port $port"
    record_check "$id" failed "Run ai status and check whether the service is running."
    return
  fi
  local line
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    if [[ "$line" == 127.0.0.1:* || "$line" == "[::1]:"* ]]; then
      continue
    fi
    if [[ -n "$allowed_bridge_host" && "$line" == "$allowed_bridge_host:$port" ]]; then
      continue
    fi
    echo "FAIL: $label listens on an unapproved address: $line"
    record_check "$id" failed "Review the listener bindings in the network configuration."
    return
  done <<<"$listeners"
  echo "OK: $label approved binding"
  record_check "$id" passed
}

docker_bridge_host="$(ip -4 -o addr show docker0 2>/dev/null | awk '{split($4, addr, "/"); print addr[1]; exit}' || true)"
assert_loopback_listener 4000 "LiteLLM Gateway" litellm_binding
assert_loopback_listener 8888 "Host Gateway" host_gateway_binding "$docker_bridge_host"
assert_loopback_listener 8890 "UI Gateway" ui_gateway_binding

check_runtime() {
  if check_url "$1" "$2" active_runtime "Run ai status and check the active model service logs."; then
    runtime_ready=1
  fi
}

case "$active_profile" in
  general)
    check_runtime http://127.0.0.1:8082/v1/models "General Model Server"
    ;;
  coder) check_runtime http://127.0.0.1:8083/v1/models "Coder Model Server" ;;
  reasoning) check_runtime http://127.0.0.1:8084/v1/models "Reasoning Model Server" ;;
  vision) check_runtime http://127.0.0.1:8085/v1/models "Vision Model Server" ;;
  ornith) check_runtime http://127.0.0.1:8086/v1/models "Ornith Model Server" ;;
  qwen38) check_runtime http://127.0.0.1:8087/v1/models "Qwen3.8 Model Server" ;;
  longwriter) check_runtime http://127.0.0.1:8088/v1/models "LongWriter Model Server" ;;
  "")
    if [[ "$runtime_mode" == "cpu_fallback" ]]; then
      check_runtime http://127.0.0.1:8089/v1/models "Bounded CPU Chat Model Server"
    else
      record_check active_runtime skipped "Start a supported chat profile."
    fi
    ;;
  comfyui-experimental)
    check_url http://127.0.0.1:8188/system_stats "ComfyUI Media Server" active_runtime \
      "Run ai status and check the ComfyUI service logs." || true
    ;;
  *)
    echo "FAIL: unknown active profile '$active_profile'"
    record_check active_runtime skipped "Start a supported chat profile."
    ;;
esac

if [[ -n "${chat_model:-}" && "$runtime_ready" == 1 ]]; then
  master_key="$(ai_master_key)"
  if ai_chat_generation_canary \
    "http://127.0.0.1:4000/v1/chat/completions" \
    "$chat_model" "$master_key" "LiteLLM public API" 2 45 true \
    "$chat_max_tokens" false "$chat_reasoning_effort"; then
    record_check public_chat passed
  else
    record_check public_chat failed "Run ai verify and check the LiteLLM key and active model logs."
    PYTHONPATH="$ROOT" python3 "$ROOT/scripts/lib/hardware_detect.py" detect --json \
      | python3 -c 'import json,sys; report=json.load(sys.stdin); print("Current WSL GPU visibility: " + report["runtime_gpu"]["message"] + " (status=" + report["runtime_gpu"]["status"] + ").")' \
      || true
  fi
  unset master_key
else
  echo "SKIP: no already-ready chat model runtime for the public generation check"
  record_check public_chat skipped "Resolve the chat profile and active runtime checks."
fi

if docker exec -i ai-station-tika sh -lc 'tesseract --list-langs | grep -qx fas'; then
  echo "OK: Persian OCR language pack"
  record_check persian_ocr passed
else
  echo "FAIL: Persian OCR language pack"
  record_check persian_ocr failed "Run ai logs tika and verify the configured image has the fas language pack."
fi

if docker exec -e HF_HUB_OFFLINE=1 -i ai-station-open-webui-1 python - <<'PY'
from faster_whisper import WhisperModel
WhisperModel(
    "/app/backend/data/cache/whisper/models/faster-whisper-large-v3",
    device="cpu",
    compute_type="int8",
    local_files_only=True,
)
PY
then
  echo "OK: local Whisper large-v3"
  record_check whisper passed
else
  echo "FAIL: local Whisper large-v3"
  record_check whisper failed "Run ai logs webui and check the local Whisper large-v3 cache."
fi

if docker network inspect ai-platform >/dev/null 2>&1; then
  echo "OK: ai-platform network"
  record_check docker_network passed
else
  echo "FAIL: ai-platform network missing"
  record_check docker_network failed "Check docker info, then run ai status."
fi

finished=1
exit "$fail"
