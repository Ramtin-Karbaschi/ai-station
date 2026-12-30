# Installation Guide

For the Windows desktop and Linux workstation installers, see the
[workstation installation guide](../install/README.md).

AI Station installs the application into `/opt/ai-station` and stores models,
caches, and backups under `/srv/ai-station`. The remaining operator decision
is which local model fits the available GPU.

Supported hosts:

- Native Linux (Ubuntu-class + NVIDIA + Docker Engine)
- Windows 11 + WSL2 Ubuntu + Docker Desktop + NVIDIA Windows driver

Native Windows without WSL is not supported. macOS is out of scope until an
ADR and local CUDA-alternative benchmarks exist.

## Installation contract

This is a canonical-path install, not an arbitrary-path layout:

~~~text
/opt/ai-station     application, configuration, scripts
/srv/ai-station     models, caches, backups, runtime data
~~~

A clone may start in any temporary directory. The installer deploys into
those two roots, preserves `.env`, the local project registry, and
`projects/*.env`, and keeps model bytes out of Git. Operators upgrading an
installation directly with Git should save their local registry before updating,
then restore it at `config/registry/projects.yaml`.

The station is **one Docker Compose project** named `ai-station`.
Operator entry is `ai start` (or `make start`). That starts the
application unit: Open WebUI, LiteLLM, PostgreSQL, Redis, Tika, SearXNG,
embeddings, and the reranker. Heavy llama.cpp profiles are the **same**
project with `--profile`. ComfyUI is the same project plus its overlay
file. Do not `docker run` these services ad hoc, and do not collapse
llama.cpp, LiteLLM, and Open WebUI into a single container.

Compose stays repository-relative. The canonical file chain is:

~~~text
COMPOSE_FILE=compose.yml:compose.models.yml:compose.comfyui.experimental.yaml:compose.hardening.yaml:compose.local-builds.yaml:compose.images.lock.yaml
~~~

References to `/opt/ai-station` are allowed only in files listed in
`config/release-path-allowlist.txt`.

Never commit `.env`, secrets, model binaries, databases, backups, caches,
or generated logs.

## Host prerequisites

The installer does **not** install NVIDIA drivers, WSL, or Docker.

### Linux

1. NVIDIA driver with `nvidia-smi` working.
2. Docker Engine and Compose v2.
3. NVIDIA Container Toolkit.
4. Git, Python 3, OpenSSL, curl, rsync, Bash, and systemd.

~~~bash
nvidia-smi
docker version
docker compose version
~~~

### Windows 11 + WSL2

1. NVIDIA Windows driver.
2. WSL2 with an Ubuntu distribution.
3. Docker Desktop with WSL integration.
4. Enable systemd in Ubuntu WSL and confirm the GPU is visible **inside WSL**.

~~~bash
wsl.exe --status
docker version
docker compose version
nvidia-smi
systemctl show --property=Version
~~~

Set `%UserProfile%\.wslconfig` so WSL does not idle-stop the stack:

~~~ini
[wsl2]
vmIdleTimeout=-1
~~~

`scripts/ai start` and `scripts/ensure-wsl-idle-timeout.sh` apply this
idempotently. After editing `.wslconfig`, run `wsl --shutdown` once from
PowerShell, then start AI Station again.

## Verify the release install pack

Use the install pack attached to the [managed deployment release](https://github.com/Ramtin-Karbaschi/ai-station/releases/tag/v2026.12.04).
At this writing, the latest tag is `v2026.12.04`. Copy the exact tag shown on
that page into the commands below, then download both the ZIP and its adjacent
`SHA256SUMS` from that same tag. Do not fetch each file through a separate
`latest/download` URL: pinning one tag ensures both files come from one release.

The checksum check is read-only. Do not extract or run the pack unless it passes.

### Windows PowerShell

~~~powershell
# Confirm the latest tag at Releases/latest, then keep this tag for both files.
$Tag = 'v2026.12.04'
$Release = "https://github.com/Ramtin-Karbaschi/ai-station/releases/download/$Tag"
$Work = Join-Path (Get-Location) "ai-station-release-$Tag"
New-Item -ItemType Directory -Force -Path $Work | Out-Null
Set-Location -LiteralPath $Work

Invoke-WebRequest -UseBasicParsing -Uri "$Release/ai-station-install-pack.zip" -OutFile .\ai-station-install-pack.zip
Invoke-WebRequest -UseBasicParsing -Uri "$Release/SHA256SUMS" -OutFile .\SHA256SUMS

$Entries = @(Get-Content -LiteralPath .\SHA256SUMS | Where-Object {
    $_ -match '^\s*[0-9a-fA-F]{64}\s+\*?ai-station-install-pack\.zip$'
})
if ($Entries.Count -ne 1) { throw 'SHA256SUMS must contain one entry for the install pack.' }
$Expected = ($Entries[0].Trim() -split '\s+')[0].ToUpperInvariant()
$Actual = (Get-FileHash -LiteralPath .\ai-station-install-pack.zip -Algorithm SHA256).Hash
if ($Actual -ne $Expected) { throw 'Checksum mismatch. Do not extract or run this pack.' }
Write-Output "ai-station-install-pack.zip: OK (SHA-256 $Actual)"
~~~

Expected for the current release:

~~~text
ai-station-install-pack.zip: OK (SHA-256 2A14BA86954FFD3FFDE489E2A249E8C3F79129B8FEEADB94BCF2F712983B03BC)
~~~

After the check passes, extract and run the Windows bootstrap from the pack:

~~~powershell
Expand-Archive -LiteralPath .\ai-station-install-pack.zip -DestinationPath .\verified
Set-Location .\verified\ai-station-install-pack\install
Set-ExecutionPolicy -Scope Process Bypass
.\windows\Install-AIStation.ps1
~~~

The execution-policy change applies only to the current PowerShell process.
The bootstrap installs the release tag embedded in the verified pack.

### Ubuntu or Ubuntu on WSL2

~~~bash
set -eu
release_tag=v2026.12.04  # Confirm the latest tag at Releases/latest.
release="https://github.com/Ramtin-Karbaschi/ai-station/releases/download/${release_tag}"
work="ai-station-release-${release_tag}"
mkdir -p "$work"
cd "$work"

curl --fail --location --show-error --silent \
  "$release/ai-station-install-pack.zip" -o ai-station-install-pack.zip
curl --fail --location --show-error --silent \
  "$release/SHA256SUMS" -o SHA256SUMS
sha256sum --check SHA256SUMS
~~~

Expected output for the current release:

~~~text
ai-station-install-pack.zip: OK
~~~

Only after that succeeds, extract the pack and run its Linux bootstrap:

~~~bash
python3 -m zipfile -e ai-station-install-pack.zip verified
cd verified/ai-station-install-pack/install
bash linux/install-ai-station.sh
~~~

The adjacent checksum verifies the ZIP itself. The published `v2026.12.04`
pack records the tag in `RELEASE_REF`. Packs built by the current pack builder
also record the source commit and per-file hashes in `RELEASE.json`.
See the [install pack guide](../install/README.md).

### First-install status

The published `v2026.12.04` pack assumes an already provisioned environment.
Its installer on an empty data root provisions embeddings and the reranker.
The default startup additionally requires chat and ASR assets, initialized
application credentials, and the local Whisper cache. Clean-machine acceptance
for the development installer is a separate release check.

## Storage

Preflight requires at least 80 GiB free. The full model profile needs more
because the Hugging Face cache and the final GGUF may exist together.

Recommended baseline: ~24 GB VRAM, 64 GB RAM, NVMe storage. Smaller GPUs
can still run the station; choose a smaller GGUF in [MODELS.md](MODELS.md).

## Quick start

### Linux

~~~bash
cd /opt/ai-station
sudo ./scripts/ai status
sudo ./scripts/ai verify
~~~

The release bootstrap provisions the `core` model profile and starts Qwen4
35B A3B. The ten files total 57.19 GiB and include the Qwen4 vision projector,
the retained Qwen3.8 fallback, embedding, reranker and speech recognition.
The download cache can need
additional storage. A new install also provisions the 2.88 GiB pinned
Whisper fallback in the Open WebUI volume. The installer first checks that
any existing compatible Whisper cache loads offline. Interrupted downloads
keep their staging files for the next install attempt. Preflight requires
80 GiB free. If you prepared the install
without starting services, provision the same profile with `make models-core`,
then rerun the installer to prepare the host gateway environment and start
the services. The installer uses the pinned Python dependencies in
`apps/gateway/requirements.txt`.

The model totals above describe the current development manifest. Check the
first-install status for the published pack before use.

`ai verify` sends a bounded authenticated chat request through LiteLLM and
checks that it returns non-empty text without printing the API key. A passing
run includes:

~~~text
OK: LiteLLM public API generated a non-empty chat completion
~~~

Then open `http://127.0.0.1:3000`; the first Open WebUI user becomes the local
administrator. Application clients use `http://127.0.0.1:4000/v1`.

To make the first request from a shell, use a LiteLLM key authorized for
`Qwen3.8-27B-UD-Q4_K_M`. The prompt accepts the key without echoing it.

~~~bash
(
  set -euo pipefail
  read -rsp 'LiteLLM key: ' station_key
  printf '\n'
  printf 'Authorization: Bearer %s\n' "$station_key" |
    curl --disable --noproxy 127.0.0.1 --fail --silent --show-error --max-time 60 --header @- \
      --header 'Content-Type: application/json' \
      --data '{"model":"Qwen3.8-27B-UD-Q4_K_M","messages":[{"role":"user","content":"Reply with exactly the word OK."}],"reasoning_effort":"low","max_tokens":512,"temperature":0}' \
      http://127.0.0.1:4000/v1/chat/completions |
    python3 -c 'import json, sys; print(json.load(sys.stdin)["choices"][0]["message"]["content"])'
)
~~~

The expected response is `OK`.

### Windows 11

From PowerShell, verify and run the release-pack bootstrap above. Then open the
Ubuntu WSL terminal and use the Linux quick-start commands to check the station.

Day-to-day management: `Desktop\AI Station\AI Station Manager.cmd`.
Open WebUI: `http://127.0.0.1:3000`. Apps: `http://127.0.0.1:4000/v1`.

The Desktop `.cmd` files always run the panel in WSL
(`/opt/ai-station/AI Station/`). The installer may leave
`Desktop\AI Station\AI Station Manager.ps1` as a **10-line trampoline**
into that WSL copy so old pinned files keep working. Do not keep a
**full** copy of the control panel on the Desktop; it goes stale after
upgrades. Override the WSL distro with `AI_STATION_WSL_DISTRO` if it is
not named `Ubuntu`.

Pack and bootstrap notes: [install/README.md](../install/README.md).

## Validate without modifying the system

~~~bash
./scripts/install.sh --validate-only
~~~

Do not continue until preflight reports:

~~~text
Errors:   0
Warnings: 0
INSTALLATION PREFLIGHT PASSED
~~~

If preflight reports an error, stop and resolve it before preparing or
starting services. Use [Troubleshooting](TROUBLESHOOTING.md) for common host
and startup failures. The preflight validates this checkout and host setup;
it does not prove that every optional model or service will pass live
acceptance. See [Support and verification scope](SUPPORT.md).

## What the installer does

1. validates the host;
2. verifies container and Dockerfile locks;
3. creates application and data directories;
4. creates local configuration;
5. preserves an existing installation backup;
6. pulls immutable registry images;
7. builds repository-controlled images;
8. provisions the Core models;
9. verifies model checksums;
10. starts the stack;
11. waits for health checks.

Prepare without starting services:

~~~bash
sudo ./scripts/install.sh --prepare-only
~~~

Skip model checks only for infrastructure troubleshooting:

~~~bash
sudo ./scripts/install.sh --skip-model-check
~~~

## Verify after installation

~~~bash
cd /opt/ai-station
./scripts/verify.sh
~~~

## Upgrade

~~~bash
cd /opt/ai-station
git checkout development   # or stage / main, matching this machine
git pull --ff-only
sudo ./scripts/install.sh
~~~

When an existing application directory is replaced, the installer creates a
timestamped backup under `/srv/ai-station/backups`. The local `.env` file is
preserved.

## Clone this workstation onto another PC

1. Complete host prerequisites on the target.
2. Install with `install.sh` or the Windows bootstrap.
3. Optionally rsync `/srv/ai-station/models` to skip re-download; then
   `ai models verify <id>` or `./scripts/verify-models.sh --profile core`.
4. Generate fresh secrets on the new host unless you deliberately migrate
   them. Never copy a real `.env` into Git.

Acceptance on every new machine:

~~~text
./scripts/install.sh --validate-only
sudo ./scripts/install.sh
./scripts/verify.sh
curl -fsS http://127.0.0.1:3000 >/dev/null
curl -fsS http://127.0.0.1:4000/health/liveliness >/dev/null
~~~

There is no supported single `.exe` that installs drivers, WSL, Docker, and
models. A future orchestrator can only check those prerequisites and then
run this installer.

## Clean-machine acceptance

1. Test installation on a disposable WSL distribution or Linux VM.
2. Verify host gateway services.
3. On Windows, confirm a full restart survives `wsl --shutdown`.
4. Test backup restoration.
5. Record the tested Git commit and model manifest checksums.
