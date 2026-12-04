# Project registry CLI commands. Sourced by scripts/ai.

cmd_projects_list() {
  AI_STATION_ROOT="$ROOT" python3 - <<'PY'
import os
from pathlib import Path
try:
    import yaml
except ImportError:
    print("PyYAML required for project registry listing.")
    raise SystemExit(1)

root = Path(os.environ["AI_STATION_ROOT"])
data = yaml.safe_load((root / "config/registry/projects.yaml").read_text(encoding="utf-8")) or {}
model_registry = yaml.safe_load((root / "config/registry/models.yaml").read_text(encoding="utf-8")) or {}
public_names = {
    alias: meta.get("public_name", alias)
    for alias, meta in (model_registry.get("models") or {}).items()
}
projects = data.get("projects") or []
if not projects:
    print("No projects registered.")
else:
    print(f"{'ID':<28} {'MODELS':<40} {'STATUS'}")
    for p in projects:
        models = ",".join(public_names.get(model, model) for model in (p.get("models") or []))
        print(f"{p.get('id',''):<28} {models:<40} {p.get('status','')}")
PY
}

cmd_projects_unlimit() {
  local alias=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --alias) alias="$2"; shift 2 ;;
      *) echo "Usage: ai projects unlimit [--alias <id>]" >&2; exit 2 ;;
    esac
  done
  if ! curl -fsS --max-time 5 "http://127.0.0.1:4000/health/liveliness" >/dev/null; then
    echo "ERROR: LiteLLM gateway is not healthy on :4000" >&2
    exit 1
  fi
  local args=(unlimit)
  if [[ -n "$alias" ]]; then
    args+=(--alias "$alias")
  fi
  python3 "$ROOT/scripts/lib/litellm_keys.py" "${args[@]}"
}

cmd_projects_create() {
  local id="${1:-}"
  shift || true
  if [[ -z "$id" || ! "$id" =~ ^[a-z0-9][a-z0-9_-]{1,62}$ ]]; then
    echo "Usage: ai projects create <id> [--models a,b] [--rpm N] [--tpm N]" >&2
    echo "ID must match: ^[a-z0-9][a-z0-9_-]{1,62}$" >&2
    echo "TPM/RPM are off by default. Pass --tpm/--rpm only to cap a key." >&2
    exit 2
  fi

  local models="Qwen3.8-27B-UD-Q4_K_M,Qwen3-Embedding-8B-Q4_K_M"
  local rpm=""
  local tpm=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --models) models="$2"; shift 2 ;;
      --rpm) rpm="$2"; shift 2 ;;
      --tpm) tpm="$2"; shift 2 ;;
      *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
  done

  local key
  key="$(ai_master_key)"
  if [[ -z "$key" ]]; then
    echo "ERROR: LITELLM_MASTER_KEY is not set in .env" >&2
    exit 1
  fi

  if ! curl -fsS --max-time 5 "http://127.0.0.1:4000/health/liveliness" >/dev/null; then
    echo "ERROR: LiteLLM gateway is not healthy on :4000" >&2
    exit 1
  fi

  local payload
  payload="$(
    python3 "$ROOT/scripts/lib/litellm_keys.py" generate-payload \
      --alias "$id" --models "$models" --rpm "$rpm" --tpm "$tpm"
  )"

  local response
  response="$(curl -fsS --max-time 30 \
    -H "Authorization: Bearer ${key}" \
    -H "Content-Type: application/json" \
    -d "$payload" \
    "http://127.0.0.1:4000/key/generate")"

  AI_STATION_ROOT="$ROOT" python3 - "$id" "$models" "$response" <<'PY'
import json
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

try:
    import yaml
except ImportError:
    print("ERROR: PyYAML is required", file=sys.stderr)
    raise SystemExit(1)

project_id, models_csv, raw = sys.argv[1], sys.argv[2], sys.argv[3]
payload = json.loads(raw)
api_key = payload.get("key") or payload.get("token")
if not api_key:
    print("ERROR: LiteLLM did not return a project key.", file=sys.stderr)
    raise SystemExit(1)

root = Path(os.environ["AI_STATION_ROOT"])
registry_path = root / "config/registry/projects.yaml"
projects_dir = root / "projects"
projects_dir.mkdir(mode=0o700, exist_ok=True)

data = yaml.safe_load(registry_path.read_text(encoding="utf-8")) or {}
projects = list(data.get("projects") or [])
projects = [p for p in projects if p.get("id") != project_id]
projects.append(
    {
        "id": project_id,
        "models": [m.strip() for m in models_csv.split(",") if m.strip()],
        "status": "active",
        "created_at": datetime.now(timezone.utc).isoformat(),
        "key_alias": project_id,
        "litellm_key_hash": payload.get("token_id") or payload.get("key_name") or "set",
    }
)
data["projects"] = projects
if "version" not in data:
    data["version"] = 1
if "defaults" not in data:
    data["defaults"] = {
        "base_url_host": "http://127.0.0.1:4000/v1",
        "base_url_docker": "http://llm-gateway:4000/v1",
        "docker_network": "ai-platform",
        "default_model": "Qwen3.8-27B-UD-Q4_K_M",
        "timeout_seconds": 120,
    }
registry_path.write_text(yaml.safe_dump(data, sort_keys=False), encoding="utf-8")

env_path = projects_dir / f"{project_id}.env"
env_path.write_text(
    "\n".join(
        [
            f"# AI Station project credentials for {project_id}",
            "# Do not commit this file.",
            "LLM_BASE_URL=http://127.0.0.1:4000/v1",
            "LLM_BASE_URL_DOCKER=http://llm-gateway:4000/v1",
            f"LLM_API_KEY={api_key}",
            f"LLM_MODEL={(models_csv.split(',')[0] or 'Qwen3.8-27B-UD-Q4_K_M').strip()}",
            "LLM_TIMEOUT_SECONDS=120",
            "LLM_DOCKER_NETWORK=ai-platform",
            "",
        ]
    ),
    encoding="utf-8",
)
env_path.chmod(0o600)
print(f"Created project: {project_id}")
print(f"Credentials:     {env_path}")
print(f"Host endpoint:   http://127.0.0.1:4000/v1")
print(f"Docker endpoint: http://llm-gateway:4000/v1  (network=ai-platform)")
print("Attach project compose services to external network ai-platform.")
PY
}

cmd_projects_update() {
  local id="${1:-}"
  shift || true
  local models=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --models) models="$2"; shift 2 ;;
      *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
  done
  if [[ -z "$id" || -z "$models" ]]; then
    echo "Usage: ai projects update <id> --models a,b,c" >&2
    echo "Updates the LiteLLM virtual-key allowlist in place. Does not rotate the secret." >&2
    exit 2
  fi

  local master_key
  master_key="$(ai_master_key)"
  if [[ -z "$master_key" ]]; then
    echo "ERROR: LITELLM_MASTER_KEY is not set in .env" >&2
    exit 1
  fi

  local env_path="$ROOT/projects/${id}.env"
  if [[ ! -f "$env_path" ]]; then
    echo "ERROR: missing project credentials: $env_path" >&2
    exit 1
  fi

  local project_key
  project_key="$(python3 - "$env_path" <<'PY'
import os
import sys
from pathlib import Path
for raw in Path(sys.argv[1]).read_text(encoding="utf-8").splitlines():
    line = raw.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    key, value = line.split("=", 1)
    if key.strip() == "LLM_API_KEY":
        value = value.strip().strip('"').strip("'")
        print("" if value == "REVOKED" else value)
        raise SystemExit(0)
print("")
PY
)"
  if [[ -z "$project_key" ]]; then
    echo "ERROR: LLM_API_KEY missing or REVOKED in $env_path" >&2
    exit 1
  fi

  if ! curl -fsS --max-time 5 "http://127.0.0.1:4000/health/liveliness" >/dev/null; then
    echo "ERROR: LiteLLM gateway is not healthy on :4000" >&2
    exit 1
  fi

  local models_json
  models_json="$(python3 - <<PY
import json
print(json.dumps([m.strip() for m in "$models".split(",") if m.strip()]))
PY
)"

  curl -fsS --max-time 30 \
    -H "Authorization: Bearer ${master_key}" \
    -H "Content-Type: application/json" \
    -d "{\"key\":\"${project_key}\",\"models\":${models_json}}" \
    "http://127.0.0.1:4000/key/update" >/dev/null

  AI_STATION_ROOT="$ROOT" python3 - "$id" "$models" <<'PY'
import os
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    print("ERROR: PyYAML is required", file=sys.stderr)
    raise SystemExit(1)

project_id, models_csv = sys.argv[1], sys.argv[2]
wanted = [m.strip() for m in models_csv.split(",") if m.strip()]
root = Path(os.environ["AI_STATION_ROOT"])
registry_path = root / "config/registry/projects.yaml"
data = yaml.safe_load(registry_path.read_text(encoding="utf-8")) or {}
projects = list(data.get("projects") or [])
found = False
for project in projects:
    if project.get("id") == project_id:
        project["models"] = wanted
        project["status"] = "active"
        found = True
        break
if not found:
    print(f"ERROR: project {project_id} missing from {registry_path}", file=sys.stderr)
    raise SystemExit(1)
data["projects"] = projects
registry_path.write_text(yaml.safe_dump(data, sort_keys=False), encoding="utf-8")

env_path = root / "projects" / f"{project_id}.env"
if env_path.is_file():
    lines = env_path.read_text(encoding="utf-8").splitlines()
    rewritten = []
    seen_model = False
    default = wanted[0] if wanted else "Qwen3.8-27B-UD-Q4_K_M"
    for line in lines:
        if line.startswith("LLM_MODEL="):
            rewritten.append(f"LLM_MODEL={default}")
            seen_model = True
        else:
            rewritten.append(line)
    if not seen_model:
        rewritten.append(f"LLM_MODEL={default}")
    try:
        env_path.write_text("\n".join(rewritten) + "\n", encoding="utf-8")
        env_path.chmod(0o600)
    except OSError as exc:
        print(f"WARNING: LiteLLM allowlist updated but could not rewrite {env_path}: {exc}")
print(f"Updated project allowlist: {project_id} -> {', '.join(wanted)}")
PY
}

cmd_projects_revoke() {
  local id="${1:-}"
  if [[ -z "$id" ]]; then
    echo "Usage: ai projects revoke <id>" >&2
    exit 2
  fi
  local key
  key="$(ai_master_key)"
  [[ -n "$key" ]] || { echo "ERROR: LITELLM_MASTER_KEY missing" >&2; exit 1; }

  # Best-effort: delete by key alias via LiteLLM API
  curl -fsS --max-time 30 \
    -X POST \
    -H "Authorization: Bearer ${key}" \
    -H "Content-Type: application/json" \
    -d "{\"key_aliases\":[\"${id}\"]}" \
    "http://127.0.0.1:4000/key/delete" >/dev/null 2>&1 \
    || curl -fsS --max-time 30 \
      -X POST \
      -H "Authorization: Bearer ${key}" \
      -H "Content-Type: application/json" \
      -d "{\"key_alias\":\"${id}\"}" \
      "http://127.0.0.1:4000/key/delete" >/dev/null 2>&1 \
    || echo "WARNING: LiteLLM key delete API call failed; updating local registry anyway."

  AI_STATION_ROOT="$ROOT" python3 - "$id" <<'PY'
import os
import sys
from pathlib import Path
import yaml

project_id = sys.argv[1]
root = Path(os.environ["AI_STATION_ROOT"])
registry_path = root / "config/registry/projects.yaml"
data = yaml.safe_load(registry_path.read_text(encoding="utf-8")) or {}
projects = []
for p in data.get("projects") or []:
    if p.get("id") == project_id:
        p = dict(p)
        p["status"] = "revoked"
    projects.append(p)
data["projects"] = projects
registry_path.write_text(yaml.safe_dump(data, sort_keys=False), encoding="utf-8")
env_path = root / "projects" / f"{project_id}.env"
if env_path.exists():
    env_path.chmod(0o600)
    env_path.write_text(
        env_path.read_text(encoding="utf-8") + "\n# REVOKED\nLLM_API_KEY=REVOKED\n",
        encoding="utf-8",
    )
print(f"Revoked project: {project_id}")
PY
}

cmd_projects_show() {
  local id="${1:-}"
  [[ -n "$id" ]] || { echo "Usage: ai projects show <id>" >&2; exit 2; }
  AI_STATION_ROOT="$ROOT" python3 - "$id" <<'PY'
import os
import sys
from pathlib import Path
import yaml
project_id = sys.argv[1]
root = Path(os.environ["AI_STATION_ROOT"])
data = yaml.safe_load((root / "config/registry/projects.yaml").read_text(encoding="utf-8")) or {}
model_registry = yaml.safe_load((root / "config/registry/models.yaml").read_text(encoding="utf-8")) or {}
public_names = {
    alias: meta.get("public_name", alias)
    for alias, meta in (model_registry.get("models") or {}).items()
}
for p in data.get("projects") or []:
    if p.get("id") == project_id:
        rendered = dict(p)
        rendered["models"] = [
            public_names.get(model, model) for model in (p.get("models") or [])
        ]
        print(yaml.safe_dump(rendered, sort_keys=False))
        env = root / "projects" / f"{project_id}.env"
        print(f"env_file: {env} ({'present' if env.exists() else 'missing'})")
        raise SystemExit(0)
print(f"Project not found: {project_id}")
raise SystemExit(1)
PY
}
