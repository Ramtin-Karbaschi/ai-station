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
