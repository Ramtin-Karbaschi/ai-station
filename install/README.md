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
(for example, `v0.1.7`). The updater verifies GitHub's SHA-256 asset digest
before running Setup in update mode. This mode keeps local models, settings,
and the existing selection of workstation tools.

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
curl -fsSL https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/linux/install-ai-station.sh | bash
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

## Linux (Ubuntu-class)

~~~bash
curl -fsSL https://raw.githubusercontent.com/Ramtin-Karbaschi/ai-station/main/install/linux/install-ai-station.sh | bash
~~~

Or from an extracted pack:

~~~bash
bash linux/install-ai-station.sh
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
