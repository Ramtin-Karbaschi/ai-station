# AI Station on Linux

## Read the guide offline

From the installation directory, run `./ai-station guide | less`.
The command works with services stopped and requires no internet connection.
Use `/` to search and `q` to exit. Without `less`,
run `./ai-station guide` to print the full guide.

## Before you install

Use a Linux x86_64 desktop or server with Python 3.11 or newer, Bash,
curl, Docker Engine, and Docker Compose v2. Allow internet access for
the initial image, dependency, and model downloads. Desktop clients
also need an active desktop session. The same installer supports a
small host and a workstation with compatible NVIDIA acceleration.

Run these checks as the user who will run AI Station:

~~~bash
python3 --version
docker version
docker compose version
docker context inspect --format '{{.Endpoints.docker.Host}}'
~~~

Use a local Unix Docker socket. If Docker reports an access error,
configure your user according to the Docker installation guide. Membership
in the `docker` group carries root-level privileges. Keep ownership and
access controls on the socket instead of opening it to all users.
[Docker Engine installation](https://docs.docker.com/engine/install/) ·
[Docker user permissions](https://docs.docker.com/engine/install/linux-postinstall/)

A working NVIDIA driver and Container Toolkit enable optional CUDA. AI
Station probes local GPU access before using it. Without a usable CUDA
runtime, automatic setup selects CPU inference.

## Verify, plan, and install

1. Download `AIStation-Linux.tar.gz` and its adjacent `.sha256` file from the
   same [release](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest).
2. Verify the file and extract it. Continue only when `sha256sum` reports
   `OK`.

   ~~~bash
   sha256sum --check AIStation-Linux.tar.gz.sha256
   tar -xzf AIStation-Linux.tar.gz
   cd ai-station-linux
   ~~~

3. Preview setup and check the model, ports, and tool availability. Run
   setup as your user. The starter download and container pulls may take
   several minutes on a slow host.

   ~~~bash
   bash install/linux/install-ai-station.sh --plan --tool open-webui
   bash install/linux/install-ai-station.sh --tool open-webui
   ~~~

4. Use the installation path shown by setup. For a new install at the
   default path:

   ~~~bash
   station="${XDG_DATA_HOME:-$HOME/.local/share}/ai-station/ai-station"
   "$station" --version
   "$station" verify
   "$station" start --tool open-webui
   ~~~

   `verify` checks the authenticated local model list and chat path and
   confirms that requests without the gateway key are denied.

Use `--prefix /path/to/station` to choose an installation location and
`--model MODEL_ID` to select a catalog model. List the IDs with
`"$station" models`. An existing installation keeps its location, ports,
credentials, and selected backend. Older installations can be under
`${XDG_DATA_HOME:-$HOME/.local/share}/ai-station-cpu`.

The optional tools are `open-webui`, `n8n`, `comfyui`, `berd`, `tether`,
`vscode-continue`, `asr`, and `piper`. Pass `--tool` once for each tool
you want to add. Tether requires Open WebUI, which setup selects
automatically. Berd's Linux build requires AVX2. On a host without AVX2,
setup skips Berd and proceeds with the other selections.

## Start, stop, and change settings

~~~bash
"$station" status
"$station" start
"$station" start --tool n8n
"$station" stop --tool n8n
"$station" restart
~~~

With no tool argument, `start` starts the core, `stop` stops all AI Station
services in that installation, and `restart` restarts services that are
running. Stopping keeps models and Docker volumes.

| Service | Default loopback endpoint | Setup option |
| --- | --- | --- |
| Local application gateway | `http://127.0.0.1:4000/v1` | `--api-port` |
| Open WebUI | `http://127.0.0.1:3000` | `--webui-port` |
| n8n | `http://127.0.0.1:5678` | `--n8n-port` |
| ComfyUI | `http://127.0.0.1:8188` | `--comfy-port` |
| Speech recognition | `http://127.0.0.1:18096` | `--asr-port` |
| Piper speech generation | `http://127.0.0.1:18095` | `--piper-port` |

Ports must be unique and between 1024 and 65535. To change the backend, chat
slots, model, or a port, stop AI Station and rerun setup from the extracted
bundle with the same prefix. Use `--backend auto` to recheck hardware.
Use `--backend cpu` or `--backend cuda` when you need an explicit choice.
Use `--chat-slots 3` to allow three requests to the selected model if
the host has enough memory.

## First sign-in and desktop launch

- Start **Open WebUI**, open its configured URL in your browser, create
  the first local account, and send a short chat request.
- Start **n8n**, open its URL, and create the local owner account. Run a
  small workflow manually before activating any external trigger.
- Run `"$station" launch --tool tether` from the desktop. Select **AI
  Station Local**, sign in to the local Open WebUI account, and approve
  the device if requested.
- Run `"$station" launch --tool vscode-continue --folder "$HOME/projects/sample"`
  with a project folder that exists. In Continue, select the managed
  local model and send a short request.
- Run `"$station" launch --tool berd` on an AVX2-capable x64 host.
  AI Station supplies the local gateway configuration for Berd and Continue.

### Electron sandbox on Ubuntu

If Tether or VS Code reports a sandbox startup error, use the official
system package for that app. For Tether, use the verified Debian archive
under the AI Station folder. For VS Code, obtain its official
`.deb` and install it with APT. [Microsoft's Linux setup guide](https://code.visualstudio.com/docs/setup/linux)

~~~bash
root="$(dirname "$station")"
sudo apt install "$root/desktop/downloads/tether_amd64.deb"
sudo chmod -R go-w -- '/opt/Open WebUI Tether'
~~~

The permission command addresses writable files in the Tether 0.2.3
package and applies only to its system directory. Launch each app again
from AI Station. Its desktop launcher uses the system package and keeps
the existing AI Station profile. Keep Chromium sandboxing and AppArmor
enabled. Launch logs are under `desktop/logs/` in the install folder.

## Media and speech

Start ComfyUI with `"$station" start --tool comfyui`. Use the same model
files the workflow references. Its runtime follows the selected backend.
Models and outputs use persistent Docker volumes. A workflow requiring
more memory than the host has may fail even after the server starts.

Start Piper with `"$station" start --tool piper`. Its
`POST /v1/audio/speech` endpoint accepts JSON and returns WAV for voice
`en` or `fa`. Start speech recognition with
`"$station" start --tool asr`. Send a multipart audio file to
`POST /v1/audio/transcriptions` with model `ai-station-asr`.
Speech services can run independently of chat. On a low-memory host,
stop idle tools and run ASR by itself.

## Retry, upgrade, and troubleshoot

An upgrade keeps a local recovery copy until the core services and selected
tools finish setup. If setup fails, it restores the previous version and
configuration and checks the services that were running before the upgrade.
Cached dependencies and model downloads can be reused. After an interrupted
upgrade, rerun setup against the same prefix so it can recover first.

- For an interrupted 0.1.0 install, rerun the same setup command with
  the same prefix and tool flags. Current development builds record the
  selected tools and report pending work in `--plan`. Verified downloads
  and local volumes are reused.
- To upgrade, verify and extract the new archive and run setup against the
  existing prefix. Keep the install folder and Docker volumes. Their names
  are tied to the original absolute installation path. Stop the station
  before making a backup that includes volumes and the installed state.
  Protect backups with the same access controls as the live credentials.

| Symptom | What to check |
| --- | --- |
| Docker access denied or remote socket refused | Check the configured context and whether Docker is reachable through a local Unix socket under your account. |
| Canceled download, hash failure, or disk error | Check free space and host reachability, then rerun setup. Use a fresh archive if the published SHA-256 fails. |
| Model or ASR needs more available memory | Stop another AI Station tool or pick a smaller model. Use `--plan` to inspect the starter selection. |
| GPU present but CPU selected | Check `nvidia-smi` and the NVIDIA Container Toolkit. After stopping the station, run setup with `--plan --backend cuda` and then `--backend cuda` to get an explicit runtime result. |
| Port in use | Inspect `ss -ltn`, pick a free port, and rerun setup with the corresponding option above after stopping AI Station. |
| Model list shows HTTP 401 | Use the gateway key for the client or reopen the client from AI Station to refresh managed settings. Keep `credentials.json` private. |
| Tether cannot see the local connection | Confirm Open WebUI is ready at the configured port and you can sign in from a browser. Relaunch Tether after changing the port. |
| A service never becomes ready | Run `"$station" status`. Copy the relevant container name and run `docker logs --tail 80 CONTAINER_NAME`. Use its exact name from status. |

Before sharing diagnostics, remove credentials, chat content, and personal
paths. Report the AI Station version, distribution, Docker Compose version,
backend, and the failing command.
