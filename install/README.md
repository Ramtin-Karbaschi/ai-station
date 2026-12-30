# AI Station install pack

Downloadable helpers for standing up AI Station from GitHub.

## Windows native

Run `AIStation-Setup.exe` on Windows x64. Choose the installation folder and
the desktop shortcut on the first setup page, then choose Everyday use,
AI development and programming, or Custom selection. Setup provisions
llama.cpp, LiteLLM, and ComfyUI and downloads selected optional packages.
The Windows setup uses an internet connection and stores model weights
separately from the executable.

Open **AI Station** from the Start menu after installation. Its Tools, Models,
Profiles & ports, and Guides tabs cover launching installed tools,
verifying and activating local models, and changing loopback ports. VS Code
with Continue uses the Windows LiteLLM gateway at `http://127.0.0.1:4000/v1`
unless you change the API port.

To build or inspect the setup in the native checkout, use Windows PowerShell
and Inno Setup 6.

~~~powershell
.\install\windows\Build-AIStationSetup.ps1
.\install\windows\Install-AIStationWorkstation.ps1 -InstallRoot 'D:\AI Station' -Profile Development -PlanOnly
.\install\windows\Start-AIStationWindows.ps1 -Action Status
~~~

The build writes `AIStation-Setup.exe`, its SHA-256 file, and a software bill of
materials under `dist/windows` unless you supply a different output folder.
See the [Windows workstation guides](../docs/windows/WORKSTATION_GUIDES.md).

The desktop setup targets Windows x64 build 19041 or newer. The first
acceptance host was a Windows 10 22H2 laptop with 16 GB of RAM and no usable
CUDA runtime. The Windows 11 setup is awaiting compatibility feedback.
Model fit and generation speed depend on the host. ComfyUI downloads the
weights a workflow requires only after it checks the available resources.
Open WebUI and n8n ask you to create a local account, and Tether asks you to
approve the device. Follow the first-run instructions in the Guides tab.

For **About → Check for updates**, attach `AIStation-Setup.exe` to a stable
GitHub release whose tag matches the installer's numeric product version
(for example, `v0.1.0`). The updater verifies GitHub's SHA-256 asset digest
before running Setup in update mode. This mode keeps local models, settings,
and the existing selection of workstation tools.

## Linux

Extract `AIStation-Linux.tar.gz` for Linux x86_64. This is a per-user
installation that requires Python 3.11 or newer, curl, Docker, and access
to Docker Compose through a local Docker socket. Run the following from the
extracted bundle or source checkout.

```bash
bash install/linux/install-ai-station.sh --plan --tool open-webui --tool n8n
bash install/linux/install-ai-station.sh --tool open-webui --tool n8n
~/.local/share/ai-station/ai-station verify
~/.local/share/ai-station/ai-station start --tool open-webui
```

Setup starts llama.cpp and the LiteLLM gateway. It selects a starter model
from the available memory budget. On a compatible NVIDIA device with a
working NVIDIA Container Toolkit, setup probes CUDA before using it. Other
hosts use CPU inference. Both backends use the same commands, tool choices,
models directory, and application profiles. Setup retains an existing
installation and its selected backend. To reassess hardware, stop the
workstation and rerun setup with `--backend auto`. To select a backend
explicitly, use `--backend cpu` or `--backend cuda`. The plan reports a
candidate. Installation verifies GPU access before using it.

Select optional tools with repeatable `--tool` flags. Available tools include
`open-webui`, `n8n`, `comfyui`, `berd`, `tether`, `vscode-continue`,
`asr`, and `piper`.
Use `--prefix` to choose another folder and `--model` to select a starter
model. The `models` command lists the available choices. Setup verifies
downloads and retains models, credentials, and tool data when rerun.

The service ports are bound to loopback. Defaults are 4000 (gateway),
3000 (Open WebUI), 5678 (n8n), 8188 (ComfyUI), 18095 (Piper), and
18096 (ASR). If a port is occupied, stop this installation and rerun setup
with the matching option from `ai-station --help`. The `status`, `stop`,
and `restart` commands manage the services without removing their data.
Use `--chat-slots 3` during setup for three simultaneous requests to the
selected chat model, subject to the host memory check.

### Desktop clients and first sign-in

`ai-station launch --tool berd`, `--tool tether`, and
`--tool vscode-continue` launch their respective clients in a Linux desktop
session. Give VS Code an optional workspace with `--folder`. Setup
installs the Continue extension and configures it and Berd to address the
local gateway. Berd and Tether use the pinned Debian x64 packages. The pinned
Berd build requires AVX2. Both packages require `dpkg-deb` and the vendor's
desktop dependencies.

On Ubuntu hosts that restrict Electron user namespaces, install the system
packages once from your desktop or an authenticated terminal. Use the
verified `tether_amd64.deb` in your AI Station installation under
`desktop/downloads/` and the VS Code package from the
[official Linux setup page](https://code.visualstudio.com/docs/setup/linux).
Run `sudo apt install` with the full path to each package. The Tether 0.2.3
Debian payload includes group- and world-writable files. After installing it,
run `sudo chmod -R go-w -- '/opt/Open WebUI Tether'` to restrict changes to
the package owner. Then launch the apps through AI Station, which selects
the system programs while retaining
the existing AI Station profiles and Continue configuration. Launch
diagnostics are under `desktop/logs/` in the installation directory.

1. Open WebUI and n8n ask you to create an owner account the first time you
   open their pages. Start the selected service, wait for setup to report
   readiness, and create its local account.
2. Launch Tether from AI Station and select **AI Station Local**. Complete
   the Open WebUI sign-in and approve the connection if prompted.
3. If the browser cannot connect, run `ai-station status` and verify the
   saved Open WebUI port. If you changed it, close Tether and launch it again
   from AI Station. If account approval fails, sign in directly to your
   local Open WebUI first, then retry in Tether.

The workstation uses Open WebUI Slim for chat. The managed Compose
deployment offers a separate document retrieval stack.

### Local speech

Start Piper with `ai-station start --tool piper`. Its
`POST /v1/audio/speech` endpoint serves WAV using voice `en` or `fa`.
Start ASR with `ai-station start --tool asr`. Upload an audio file as
multipart data to `POST /v1/audio/transcriptions` using model
`ai-station-asr`. The ASR server permits same-origin browser access. Both
speech endpoints are local and start independently
of chat. If the memory check rejects ASR, run `ai-station stop`, then
start ASR on its own. Stop ASR before restarting chat on the same host.

ComfyUI uses the workstation's selected backend and has persistent model
and output volumes. Select workflows whose model weights fit the host.
Switching backend keeps the volumes and installs the matching runtime.

## Legacy install pack

The following bootstrap commands are for the previous Linux and Windows/WSL deployments.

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

1. Build the legacy pack from the matching tagged checkout with
   `bash scripts/build-install-pack.sh release-output v2026.12.04`.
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
curl -fsSL https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/linux/install-ai-station.sh | bash -s -- --legacy-nvidia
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

Set `AI_STATION_BRANCH` before running either bootstrapper to select a
branch or release tag. The GitHub install pack defaults to the tag in
`RELEASE_REF`. The scripts downloaded directly from the repository default
to `main`. Each run uses a fresh temporary clone by default. To reuse a clone,
set `AI_STATION_CLONE_DIR` to a clean Git clone owned by the current user with
the expected `origin` URL. Branches update by fast-forward and tags are checked
out detached. Symlinks and existing non-repository paths are refused.

Verify the archive against the adjacent `SHA256SUMS` before extracting it.
New packs include `RELEASE.json` with the source commit, release ref, and
SHA-256 hashes of the packaged inputs. Maintainers can reproduce the pack
with `./scripts/build-install-pack.sh /path/to/output vYYYY.MM.DD` from the
unchanged release checkout. This manifest covers the install pack contents.

Open UI: http://127.0.0.1:3000


## Managed Linux deployment with NVIDIA

~~~bash
curl -fsSL https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/linux/install-ai-station.sh | bash -s -- --legacy-nvidia
~~~

Or from an extracted pack:

~~~bash
bash install/linux/install-ai-station.sh --legacy-nvidia
~~~

## After install

~~~bash
# inside WSL / Linux
ai status
ai verify
~~~

For the legacy Windows deployment, use the **AI Station** and **AI Station Manager** shortcuts.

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
