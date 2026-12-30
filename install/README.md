# AI Station install pack

Downloadable helpers for standing up AI Station from GitHub.
These scripts do **not** replace NVIDIA driver / WSL2 / Docker prerequisites.

## Prerequisites (once per machine)

| Platform | Required before install |
|---|---|
| Windows 11 | NVIDIA driver + WSL2 (Ubuntu) + Docker Desktop (WSL integration) |
| Linux | NVIDIA driver + Docker Engine + NVIDIA Container Toolkit |
| macOS | Not supported for the default CUDA profile |

Verify inside Linux/WSL:

~~~bash
nvidia-smi
docker version
docker compose version
~~~

## Option A — Download the install pack from Releases

1. Open the latest release: https://github.com/Ramtin-Karbaschi/ai-station/releases/latest
2. Download `ai-station-install-pack.zip`
3. Extract it and open `install/README.md`
4. Run the Windows or Linux bootstrap script for your OS

## Option B — One-line bootstrap (no zip)

Windows PowerShell:

~~~powershell
irm https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/windows/Install-AIStation.ps1 | iex
~~~

Linux:

~~~bash
curl -fsSL https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/linux/install-ai-station.sh | bash -s -- --nvidia
~~~

## Option C — Clone the full repository (recommended for operators)

~~~bash
git clone https://github.com/Ramtin-Karbaschi/ai-station.git
cd ai-station
./scripts/install.sh --validate-only
sudo ./scripts/install.sh
~~~

## Windows 11 (WSL)

From **PowerShell** (Run as your normal user; the script will ask for WSL sudo):

~~~powershell
# After extracting the install pack:
Set-ExecutionPolicy -Scope Process Bypass
.\windows\Install-AIStation.ps1
~~~

Or one-liner that downloads the pack from the latest release:

~~~powershell
irm https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/windows/Install-AIStation.ps1 | iex
~~~

What the script does:

1. checks `wsl` / Docker visibility hints;
2. clones (or updates) the repo inside WSL;
3. runs `./scripts/install.sh --validate-only` then `sudo ./scripts/install.sh`;
4. installs thin Desktop launchers under `Desktop\AI Station\` that always
   call `/opt/ai-station` (they do not keep a second Manager.ps1 copy).

Open UI: http://127.0.0.1:3000

## Linux CPU

The CPU setup is a per-user Docker Compose installation for a low-memory
Linux x86_64 workstation. It requires Python 3.11 or newer, curl, Docker, and
access to Docker Compose from your user account. Run the following from the
extracted install pack or source checkout.

```bash
bash install/linux/install-ai-station.sh --cpu --plan --tool open-webui --tool n8n
bash install/linux/install-ai-station.sh --cpu --tool open-webui --tool n8n
~/.local/share/ai-station-cpu/ai-station verify
~/.local/share/ai-station-cpu/ai-station start --tool open-webui
```

Setup starts llama.cpp and the LiteLLM gateway. Select Open WebUI, n8n, or
ComfyUI with repeatable `--tool` flags. Start optional tools individually so
you can free memory between tasks. Use `--prefix` to choose another folder
and `--model` to select a starter model. The `models` command lists the
available choices. Setup verifies downloads and keeps models and credentials
under the chosen installation. Tools keep their data in persistent Docker
volumes. Run setup again to resume an interrupted model download.

The gateway, Open WebUI, n8n, and ComfyUI listen on loopback. Their default
ports are 4000, 3000, 5678, and 8188. If a port is occupied, stop this
installation and rerun setup with `--api-port`, `--webui-port`,
`--n8n-port`, or `--comfy-port` as appropriate. The `status`, `stop`,
and `restart` commands manage the services without removing their data.
Open WebUI and n8n ask you to create an owner account the first time you open
their pages. This profile uses Open WebUI Slim for chat, with the local
gateway connected automatically. The NVIDIA deployment offers the separate
document retrieval stack.

ComfyUI runs on CPU and has its own persistent model and output volumes.
Workflows that require large weights must fit the host before use. This
installation is separate from the NVIDIA deployment described below.
These scripts do **not** replace NVIDIA driver / WSL2 / Docker prerequisites.

## Linux with NVIDIA (Ubuntu-class)

~~~bash
curl -fsSL https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/linux/install-ai-station.sh | bash -s -- --nvidia
~~~

Or from an extracted pack:

~~~bash
bash install/linux/install-ai-station.sh --nvidia
~~~

## After install

~~~bash
# inside WSL / Linux
ai status
ai verify
~~~

Windows day-to-day: use Desktop shortcuts **AI Station** / **AI Station Manager**.

Application API:

~~~text
http://127.0.0.1:4000/v1
~~~

## Pack contents

~~~text
install/
  README.md                 # this file
  windows/Install-AIStation.ps1
  linux/install-ai-station.sh
~~~

The full Compose stack, image locks, and model manifest always come from the
Git repository — the pack is a bootstrapper, not a standalone offline image.
