#!/usr/bin/env bash
set -Eeuo pipefail

SOURCE_DIR="$(
    cd "$(dirname "${BASH_SOURCE[0]}")/.."
    pwd
)"

INSTALL_ROOT="/opt/ai-station"
DATA_ROOT="/srv/ai-station"
MIN_FREE_GB=80
REQUIRE_GPU=true
JSON_REPORT=false

# shellcheck source=scripts/lib/check-report.sh
source "$SOURCE_DIR/scripts/lib/check-report.sh"

usage() {
    cat <<'EOF'
Usage:
  preflight-install.sh [options]

Options:
  --source PATH
  --install-root PATH
  --data-root PATH
  --min-free-gb NUMBER
  --no-gpu
  --json
  --help
EOF
}

while (( $# > 0 )); do
    case "$1" in
        --source)
            SOURCE_DIR="$2"
            shift 2
            ;;
        --install-root)
            INSTALL_ROOT="$2"
            shift 2
            ;;
        --data-root)
            DATA_ROOT="$2"
            shift 2
            ;;
        --min-free-gb)
            if [[ ! "${2:-}" =~ ^(0|[1-9][0-9]{0,8})$ ]]; then
                echo "ERROR: --min-free-gb requires a nonnegative integer." >&2
                exit 2
            fi
            MIN_FREE_GB="$2"
            shift 2
            ;;
        --no-gpu)
            REQUIRE_GPU=false
            shift
            ;;
        --json)
            JSON_REPORT=true
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown argument: $1"
            usage
            exit 2
            ;;
    esac
done

if [[ "$JSON_REPORT" == true ]]; then
    check_report_start
fi

ERRORS=0
WARNINGS=0

pass() {
    printf 'OK: %s\n' "$2"
    check_report_record "$1" passed
}

warn() {
    printf 'WARNING: %s\n' "$2"
    check_report_record "$1" warning "$3"
    WARNINGS=$((WARNINGS + 1))
}

fail() {
    printf 'FAIL: %s\n' "$2"
    check_report_record "$1" failed "$3"
    ERRORS=$((ERRORS + 1))
}

live_gpu_model_fallback() {
    docker compose ps --status running llm-general >/dev/null 2>&1 \
        && curl -fsS --max-time 5 http://127.0.0.1:8082/v1/models >/dev/null 2>&1
}

host_nvidia_smi_works() {
    local OUTPUT=""
    if ! OUTPUT="$("$NVIDIA_SMI" 2>&1)"; then
        return 1
    fi
    [[ "$OUTPUT" != *"Failed to initialize NVML"* ]] \
        && [[ "$OUTPUT" != *"GPU access blocked"* ]]
}

echo "============================================================"
echo " AI Station - Installation preflight"
echo "============================================================"

if [[ "$(uname -s)" == "Linux" ]]; then
    pass linux "Linux environment detected"
else
    fail linux "Linux environment is required" "Run preflight inside the supported Ubuntu environment."
fi

if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
    pass systemd "systemd is running"
else
    fail systemd "systemd is required for the host gateway services" \
        "Enable systemd in Ubuntu or WSL, restart the environment, and run preflight again."
fi

if grep -Eiq \
    '(microsoft|wsl)' \
    /proc/version /proc/sys/kernel/osrelease \
    2>/dev/null; then
    pass wsl "WSL environment detected"
else
    warn wsl "Native Linux detected; Windows launcher features will not apply" \
        "Use the Linux launcher instructions in docs/INSTALLATION.md."
fi

for COMMAND in \
    bash \
    docker \
    git \
    openssl \
    python3 \
    rsync \
    curl
do
    if command -v "$COMMAND" >/dev/null 2>&1; then
        pass "command_$COMMAND" "Command available: $COMMAND"
    else
        fail "command_$COMMAND" "Required command is missing: $COMMAND" \
            "Install $COMMAND using the prerequisites in docs/INSTALLATION.md."
    fi
done

if command -v docker >/dev/null 2>&1; then
    if docker info >/dev/null 2>&1; then
        pass docker_daemon "Docker daemon is reachable"
    else
        fail docker_daemon "Docker daemon is not reachable" \
            "Start Docker and check docker info as the installation user."
    fi

    if docker compose version >/dev/null 2>&1; then
        pass docker_compose "Docker Compose v2 is available"
    else
        fail docker_compose "Docker Compose v2 is unavailable" \
            "Install the Docker Compose v2 plugin and run docker compose version."
    fi
fi

if [[ "$REQUIRE_GPU" == "true" ]]; then
    NVIDIA_SMI="$(command -v nvidia-smi || true)"
    # sudo's secure PATH omits the WSL-provided NVIDIA tools directory.
    if [[ -z "$NVIDIA_SMI" && -x /usr/lib/wsl/lib/nvidia-smi ]]; then
        NVIDIA_SMI=/usr/lib/wsl/lib/nvidia-smi
    fi
    if [[ -n "$NVIDIA_SMI" ]]; then
        if host_nvidia_smi_works; then
            pass nvidia_gpu "NVIDIA GPU is visible in Linux/WSL"
        elif live_gpu_model_fallback; then
            pass nvidia_gpu "NVIDIA GPU is serving the live llama.cpp model"
        else
            fail nvidia_gpu "nvidia-smi exists but cannot access the GPU" \
                "Check the NVIDIA driver and GPU visibility with nvidia-smi."
        fi
    else
        fail nvidia_gpu "nvidia-smi is unavailable" \
            "Set up the NVIDIA driver for the supported host and try nvidia-smi."
    fi
else
    warn nvidia_gpu "GPU check was explicitly disabled" "Run without --no-gpu to check NVIDIA GPU access."
fi

for REQUIRED_FILE in \
    compose.yml \
    compose.hardening.yaml \
    compose.local-builds.yaml \
    compose.images.lock.yaml \
    .env.example \
    scripts/verify.sh \
    scripts/verify-image-lock.sh \
    scripts/verify-build-lock.sh \
    config/model-manifest.json \
    scripts/model_provision.py \
    scripts/provision-models.sh \
    scripts/verify-models.sh \
    scripts/verify-model-manifest.sh
do
    if [[ -f "$SOURCE_DIR/$REQUIRED_FILE" ]]; then
        pass "source_$REQUIRED_FILE" "Source file exists: $REQUIRED_FILE"
    else
        fail "source_$REQUIRED_FILE" "Source file is missing: $REQUIRED_FILE" \
            "Extract or check out the complete supported release and try again."
    fi
done

DATA_PARENT="$DATA_ROOT"

while [[ ! -e "$DATA_PARENT" && "$DATA_PARENT" != "/" ]]; do
    DATA_PARENT="$(dirname "$DATA_PARENT")"
done

if [[ -d "$DATA_PARENT" ]]; then
    AVAILABLE_KB="$(
        df -Pk "$DATA_PARENT" \
            | awk 'NR == 2 {print $4}'
    )" || AVAILABLE_KB=""

    REQUIRED_KB=$(( MIN_FREE_GB * 1024 * 1024 ))

    if [[ ! "$AVAILABLE_KB" =~ ^[0-9]+$ ]]; then
        fail storage_capacity "Unable to determine storage capacity for $DATA_ROOT" \
            "Use df to check the data filesystem and pass its location with --data-root."
    elif (( AVAILABLE_KB >= REQUIRED_KB )); then
        AVAILABLE_GB=$(( AVAILABLE_KB / 1024 / 1024 ))
        pass storage_capacity "Free storage is sufficient: ${AVAILABLE_GB} GiB"
    else
        AVAILABLE_GB=$(( AVAILABLE_KB / 1024 / 1024 ))
        fail storage_capacity "Insufficient free storage: ${AVAILABLE_GB} GiB available; ${MIN_FREE_GB} GiB required" \
            "Free space on the data filesystem or select a larger filesystem with --data-root."
    fi
else
    fail storage_capacity "Unable to determine storage capacity for $DATA_ROOT" \
        "Use an existing data directory or a path whose parent is a directory."
fi

if [[ "$INSTALL_ROOT" == "$DATA_ROOT" ]]; then
    fail isolated_roots "Application and persistent-data roots must be different" \
        "Select a separate --data-root for model and application data."
else
    pass isolated_roots "Application and data roots are separated"
fi

echo
echo "Preflight summary:"
echo "  Errors:   $ERRORS"
echo "  Warnings: $WARNINGS"

check_report_complete=1
if (( ERRORS > 0 )); then
    echo
    echo "INSTALLATION PREFLIGHT FAILED"
    exit 1
fi

echo
echo "INSTALLATION PREFLIGHT PASSED"
