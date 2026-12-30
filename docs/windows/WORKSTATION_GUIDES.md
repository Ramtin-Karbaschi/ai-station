# Windows workstation guides

PyTorch, the PyTorch logo and any related marks are trademarks of The Linux Foundation.

## Get started

AI Station is designed for worldwide use. Use any language supported by the model you choose. Persian voice and speech workflows are available alongside the general-purpose tools.

### First steps

1. Open **AI Station** from the Start menu or the optional desktop shortcut.
2. In **Tools**, open an app or check its local endpoint. The top status opens a list of managed Windows services and shows how many endpoints answered their health checks.
3. In **Models**, choose a compatible file to download. To switch chat models, choose **Use as chat model**, then follow the prompt to restart Core.
4. In **Ports**, choose **Save profile** to keep a preset or **Apply changes** to write the new configuration. Then choose **Restart affected** and reconnect clients to the new address.

### Coordinate a Continue team

1. In **Models**, choose **Serving mode → Parallel**. Use **File details** to add the models you want as companions. For any model used in more than one window, set **Slots** to the number of simultaneous requests it should accept, then restart Core.
2. In **Tools**, open the menu on **VS Code + Continue** and choose **Launch parallel team**. Select the project folder and assign a model to Lead, Planner, and Implementer. AI Station checks the running models and their slots.
3. Give the Lead the project goal. Share decisions, plans, and implementation updates in the **Team handoff** workspace folder. Attach the relevant handoff files to Continue when sending a prompt that depends on a change. The Implementer owns source edits so the other roles can review and plan in parallel.

### Install on another PC

Run `AIStation-Setup.exe` on Windows x64. Choose an installation folder and
whether to add a desktop shortcut. Pick Everyday use, AI development and
programming, or Custom selection. Setup requires an internet connection to
download the required engines and selected tools.

## Update AI Station

1. When the sidebar shows **Install vX.Y.Z**, click it to start downloading
   and installing the stable release. If you are running a model download
   or changing an installed tool, let that operation finish first.
2. Keep AI Station open during the download and verification. The installer
   checks the release file and its version, closes AI Station for installation,
   and reopens it when setup finishes. Installed tools, settings, models and
   local accounts stay in place.
3. To check manually, open **About → Check for updates**. If a version is
   available, choose **Download and update**.

While AI Station is open, the automatic check waits for Windows to report an
internet connection. A successful check is reused for 24 hours. The check
requests release information only. The installer is downloaded when you
choose to update.

If a check fails, reconnect to the internet or try **Check again** in About.
If installation fails, AI Station shows the error after reopening and
attempts to restore its previous application files and shortcuts. Keep
your installation directory and settings intact when retrying.

## Manage tools and services

1. In **Tools**, find the card and read its status. **Install** provisions
   an optional tool; **Repair** retries an incomplete installation.
2. Use **Open app** or **Start and open** to launch the tool through AI
   Station. This gives managed clients the current gateway settings.
3. Use the card's three-dot menu to view available actions and remove an
   optional tool. Review the confirmation before removing anything.
   Export data you want to keep from that tool first.
4. Use the top bar to start, restart or stop managed services. Confirm
   that tools have finished writing files or running workflows first.
   ComfyUI starts on demand. The service status menu distinguishes
   running Windows tasks from healthy HTTP endpoints.

## Download and choose models

1. Open **Models → Find a fit** and choose the workload. Check what fits
   with the free memory available right now. If the recommendation is
   too large, close an idle workload, choose a smaller model, or use a
   smaller context. A recommendation is an estimate until the file loads.
2. In **Browse**, search or filter the catalog. Choose a model, read the
   compatible files and sizes, then select **Download file**. Reserve
   room for the complete file and any companion weights.
3. In **Installed**, select the downloaded model and open **File details**
   to check its role and path. Choose **Use as chat model** for a supported
   chat model. After Core is ready, refresh the model list in your client.
4. To free space, switch away from the model, remove it from serving if
   needed, and choose **Remove local files**. Review the file names before
   confirming. A model that is active or protected cannot be removed here.

If a chat request is refused for insufficient memory, start with one smaller
chat model and one request at a time. Raise model size, context and concurrent
slots one at a time and recheck the reported fit.

## Ports and profiles

1. Open **Ports** and select a saved profile. To create a preset from the
   current values, choose **New**, enter a name, and set the desired ports.
2. Choose **Save profile** to store a preset. Choose **Apply changes**
   when you want services to use those values, then **Restart affected**.
3. Open the tool from **Tools** again. If Tether points to the old address,
   edit its connection using the new Open WebUI endpoint displayed in
   **Ports**. Relaunch externally opened clients after a gateway change.
4. If a port is already in use, choose a free one rather than stopping an
   unrelated application. The n8n broker also needs the next port.

## Core path

The local path is llama.cpp → LiteLLM → Open WebUI. With the default port,
the LiteLLM address is `http://127.0.0.1:4000/v1`. Keep model
files under the selected install root. To inspect the catalog without changing
the machine:

```powershell
& .\install\windows\Manage-AIStationModels.ps1 -InstallRoot 'D:\AI Station' -Action List
& .\install\windows\Manage-AIStationModels.ps1 -InstallRoot 'D:\AI Station' -Action Plan -ModelId qwen2.5-1.5b-instruct-q4-k-m
```

In **Models**, **Installed models** shows compatible local files, their
runtime and size. Activate a standalone chat GGUF or a complete set of
chat GGUF shards. Multi-file GGUF sets appear as one entry with their part count.
Choose **ComfyUI assets** to find local media weights by filename or family.
The configured chat model appears at the top. The green indicator confirms
that the local runtime is serving that model. After activation, use
**Restart core** in Models to load your selection.

**Available models** loads a current list when you open Models. Search by
name or publisher and use the task and sort menus to refine the results.
Select a model, then a compatible file. The file detail shows its size and
provides **Download file**. A partial download can resume, and files appear in
Installed models after their size and SHA-256 are verified.

For chat GGUF files, the capacity estimate considers Windows physical RAM,
Windows commit headroom, dedicated NVIDIA graphics memory when verified,
the model weights, and the requested context. It reserves memory for Windows
and the runtime. Shared GPU memory, pagefile capacity as RAM, and NPUs are
excluded from the graphics memory budget. A file that fits the host may still
need more free memory to start. ComfyUI assets follow their own requirements.

In **Models**, choose **General chat**, **Coding**, or **Reasoning**, then
**Find a fit**. This compares installed chat models and the curated downloads
for that task at a 4,096-token context. The list distinguishes models that fit
now, models that need memory freed, and models that exceed the available
hardware budget. Downloads also check disk space. Catalog tiers order
variants within a task. They express a starting preference for that catalog
and do not compare measured answer quality across model families. A download
is verified and startup checks the installed file again.

Windows can use the CPU or select among measured NVIDIA Vulkan devices.
Each placement uses a single device's independent VRAM budget. Additional
chat models can use other available devices if their combined host budgets
allow it. NPU and other GPU detections need a compatible, verified runtime
before the capacity planner uses their acceleration.

In an installed chat model's file details, choose **Use as companion** to add
another model to the same LiteLLM gateway. You can add more than one companion
if the combined estimate allows it. Choose **Clear companion** to remove that
model from the configuration while keeping its files. Use **Restart core** to
apply either change. Core rechecks available memory at startup. Each running
model appears by name in compatible clients using the local gateway.

**Installed models** distinguishes chat models from media, speech and
retrieval assets. **Remove** permanently removes the selected file. The
active chat model, runtime dependencies and files still loaded by the core
are protected. Removing a media asset may require downloading it again
before its workflows can run.

Choose a **ComfyUI** task to browse the pinned image, image-editing, video
and audio assets stored in the compatibility catalog. Each asset goes into
its ComfyUI model directory. Choose the matching workflow from the client or
workflow tool after the asset is installed.
A workflow may need several model files.

The top bar provides **Start**, **Stop**, and **Restart** for this
installation's Windows services. ComfyUI normally starts when you open
its card.

**Tools** offers **Install** or **Repair** for supported packages that are
missing or incomplete.
Removing an independently managed tool keeps its settings and local data.
Windows apps use their registered uninstallers. Removing Continue leaves VS
Code in place. The llama.cpp, LiteLLM and ComfyUI engines are required.

In **Ports**, choose a saved profile from the dropdown. Use **New**
to create a draft, **Save profile** to save changes or a new name, or
**Use factory port values** to restore the built-in preset. **Apply changes**
writes the new ports. The current address stays visible until the affected
service restarts.

## Choosing the local surfaces

- **Open WebUI and Tether.** Start the core, then launch Open WebUI from
  Tools. Create the first local account in the browser and confirm the
  chat models appear. Launch Tether, select **Add connection**, and paste
  the Open WebUI address shown on the **Ports** page. Sign in with the same
  local account. This is a one-time Tether connection. The open model picker refreshes when the local catalog changes.
- **Berd.** Open Berd from Tools. AI Station selects **AI Station Local**
  during setup and refreshes its chat model list on launch. It keeps your selected local
  model while it remains available. The local gateway credential is
  read from Windows when needed. [Goose provider authentication](https://goose-docs.ai/docs/getting-started/providers/#command-based-authentication)
- **VS Code + Continue.** Activate a model and start core. Run the following
  command from the installation folder, then select the model in Continue.
  The command keeps unrelated Continue model entries and backs up changed files.

  ```powershell
  & .\install\windows\Configure-AIStationNativeContinue.ps1 -InstallRoot (Get-Location).Path -Apply
  ```

- **ComfyUI.** Setup can enable the web client, the AI Station desktop client, or both. The desktop client uses a dedicated Edge or Chrome app window. Both clients use the same local engine, port, models, and workflows.
  When you open a workflow, AI Station checks model references it recognizes against the local ComfyUI folders, available memory and disk space. Use **Workflow assets** to review and prepare any listed files. The downloads use the exact variants selected in the workflow and can resume after an interruption. If a dependency requires review, the panel identifies the model or node so you can choose a compatible variant or provide the required dependency.
- **n8n.** Launch n8n (Web) from Tools, create the local owner account, and
  start with a Manual Trigger workflow. Add credentials for external services
  in the Credentials screen when you need them. Review a workflow's inputs and
  actions before activating a scheduled trigger.

## First-run local clients

These steps are for the Windows-native clients and stay on the loopback
interface. The factory Open WebUI address uses the **Pilot** port (`23002`),
not the Linux/Docker example port `3000`. n8n uses `5678` and reserves the next
port (`5679`) for its task broker. If you saved a different profile, use the
exact addresses shown in **Ports**; do not guess a port or replace `127.0.0.1`
with a remote machine name.

### Open WebUI: create the local account

1. Start **Core** from the top bar, wait until its health indicator is green,
   then choose **Tools → Open WebUI (Web) → Launch**.
2. Open the address shown by the tool card or **Ports** (factory example:
   `http://127.0.0.1:23002`). A blank page or connection error means the
   service is not ready; wait briefly and refresh once before troubleshooting.
3. On the first visit, choose **Sign up** and create the first local account.
   This account is stored in the local Open WebUI data directory. Use a
   password you can keep safely; AI Station does not print, recover, or bypass
   it. If the page shows **Sign in**, the local account already exists—sign in
   instead of creating a second one.
4. Confirm that the chat model picker contains the active model, then send a
   short local test message. A missing model usually means Core is stopped or
   the selected model still needs **Models → Restart core**.

### n8n: create the owner and run a safe smoke workflow

1. Choose **Tools → n8n (Web) → Install** if the package is not installed,
   then **Launch**. n8n is optional and does not start with Core. Open the
   address shown in **Ports** (factory example:
   `http://127.0.0.1:5678`).
2. On the first visit, complete n8n's local **owner account** form. This is
   n8n's account, separate from the Open WebUI account. Keep the password in
   your password manager; do not put it in a workflow, `.env` file, or support
   message.
3. Create a new workflow with only **Manual Trigger** followed by a simple
   **Set/Edit Fields** node containing a non-sensitive value such as `smoke-test`.
   Click **Execute Workflow** once and confirm the run succeeds. This verifies
   the local editor and execution path without contacting an external service.
4. Add credentials only when a real integration needs them. Inspect every node,
   input, URL, and side effect before executing or activating it. Keep the
   workflow inactive until you have tested it manually; do not begin with a
   schedule, webhook exposed to the network, shell command, or real email.

### Tether: connect, sign in, and approve this computer

1. Start Open WebUI first and verify the browser can open its address. Launch
   **Open WebUI Tether (Desktop)** from Tools.
2. In Tether choose **Add connection** (or **Settings → Open WebUI → Add**),
   enter the exact Open WebUI address shown in **Ports**, and save it. For the
   factory Windows profile this is `http://127.0.0.1:23002`; include the port
   and use `http`, not the LiteLLM API address ending in `/v1`.
3. Choose **Sign in** and complete the sign-in in the browser window using the
   same local Open WebUI account. If Open WebUI asks to approve this computer,
   review the computer name and approve it from that signed-in account. Tether
   may open a confirmation window for this approval; it is not a request to
   paste a password or token into a workflow.
4. Return to Tether and confirm it says connected. In Open WebUI, the computer
   should appear under **Your devices** / the terminal menu. Enable a workspace
   folder only after connection works, and choose the narrowest folder needed.
   See the [official Tether guide](https://docs.openwebui.com/ecosystem/tether/)
   for current Tether and approval wording.

## Local client troubleshooting

Work through the matching symptom, then retry the smallest step that failed.
Keep the services loopback-only and never disable authentication or paste a
secret into a URL to force a connection.

### Wrong URL, `localhost`, or HTTP `401`

- Re-open **Ports** and copy the current Open WebUI or n8n address. A saved
  nondefault profile, such as Open WebUI `http://127.0.0.1:23102` or n8n
  `http://127.0.0.1:15678`, is valid only after the affected service has been
  restarted. The displayed current endpoint wins over examples in this guide.
- Use `http://127.0.0.1:<port>` exactly. `localhost` normally resolves to the
  same machine, but a proxy, hosts-file entry, or browser extension can make it
  misleading. Do not use LiteLLM `http://127.0.0.1:4000/v1` as the Open WebUI
  or Tether browser address.
- A `401` means the client is not authenticated for that Open WebUI instance.
  Sign in through the Open WebUI page and, in Tether, use **Sign in** again.
  If Tether retained an old connection, edit it to the current address and
  sign in again. Do not remove authentication, reuse an API key as a password,
  or ask AI Station to reveal a stored credential.

### Service will not start or the page never loads

- In **Tools**, use the card's status/details and **Start** or **Repair** as
  appropriate. For Open WebUI, an incomplete environment means the workstation
  installer must be run again. For n8n, install the optional package before
  launching it and use its local health check at
  `http://127.0.0.1:<n8n-port>/healthz`.
- If Core is stopped, start Core before Open WebUI or Tether. For n8n, start
  n8n separately; it is intentionally not part of the default Core startup.
- If a browser tab is stale after a restart, close that tab, open the current
  address from the tool card, and sign in again. Check the service's status and
  logs in the card before changing settings.

### Port conflict

- Read the conflict reported by the launcher and inspect **Ports**. Stop the
  unrelated local process that owns the port, or create a new profile with
  unused ports. Do not kill a process unless you have identified it.
- When changing ports, choose **Save profile → Apply changes → Restart
  affected**, then copy the new Open WebUI address into Tether. n8n also needs
  the immediately following broker port, so both the chosen n8n port and
  `<n8n-port> + 1` must be free (factory `5678`/`5679`).
- If the port is free but startup still fails, use **Repair** or inspect the
  component log and keep the profile unchanged until the underlying error is
  understood. Never work around a conflict by binding the service to all
  network interfaces.

### Tether is not connected or the computer is missing

Confirm Open WebUI is reachable in a browser, Tether points to the same exact
address, and both are signed in to the same local account. Complete the pending
computer approval in Open WebUI, then return to Tether and reconnect. If the
address changed, edit the saved connection rather than adding a second guessed
URL. If Open WebUI was reset or upgraded, sign in again; a stale session is not
evidence that a password or API key should be bypassed.

### First task for each surface

- **ComfyUI**: run one small image workflow, then try music/video after checking VRAM and licenses.
- **n8n**: run a workflow with **Manual Trigger** once before credentials or schedules.
- **Tether / Berd**: connect Tether to the local Open WebUI, or select **AI Station Local** in Berd and ask it a short question.
- **VS Code + Continue**: configure the displayed local endpoint and ask for a read-only explanation of one file.
- **PyTorch + PEFT**: run `import torch, peft`; save adapters outside base models.
- **ASR/Piper/retrieval**: transcribe short audio, synthesize one sentence, and retrieve one known document.
- **FFmpeg**: perform one local WAV-to-MP3 conversion and inspect the output.

## Optional workstation capabilities

### Switch between installed chat models

In on-demand serving, AI Station automatically lists complete installed chat models that fit the host. Choose a model in your chat client to load it on the first request. AI Station checks free memory before loading it. If another model is responding, wait for that response to finish and retry. Use **Models → Serving mode → Parallel** to keep configured models available simultaneously when their combined memory requirements fit.

- **PyTorch and PEFT.** The Development preset installs an isolated CPU
  Python. Launch it from Tools and use `import torch, peft` to verify the
  environment. Keep adapter outputs separate from base model files.
- FFmpeg: needed by local media and audio pipelines. Verify its executable and
  license source before adding it to PATH.
- Media models: provision by task (image, video, music, or vision), then check
  VRAM, system RAM, disk, and model license. Large media checkpoints should be
  downloaded separately and never bundled into the core installer.
- **Speech to text and Piper.** Select these during Setup to download the
  local Qwen speech-recognition model and the Persian and English Piper voices.
  In Tools, use **Speech to text** to transcribe a file. The Piper service
  supplies local speech synthesis to clients through the gateway.
OCR, integrated RAG and SearXNG are not bundled by this installer.
Reference ComfyUI media testing uses NVIDIA RTX.
CPU mode starts ComfyUI on hosts without supported NVIDIA acceleration, with
model-specific memory and runtime requirements.

## Media workflows

1. Open **ComfyUI (Web)** or the AI Station ComfyUI desktop client from
   **Tools**. Both launch the same local engine.
2. Load a workflow and review its required files in **Workflow Overview**.
   If a model is missing, download the exact file for the workflow and
   refresh the model list. An alternative must match the expected model
   role and data type. Put diffusion models, text encoders, and VAEs in
   their matching model folders.
3. Test one small image first. Use a low resolution on limited hardware
   and increase it after a successful run. Check memory, disk space, and
   model requirements before running a video or audio workflow.
4. If a workflow stops at a loader, read the failing node and requested
   file name. Compare it with the file selected in the node before retrying.

## Speech and voice

1. Install **Speech to text** and **Piper voice** from **Tools** if you did
   not select them in Setup. Wait until the downloads finish and the cards
   report ready.
2. Open **Speech to text**, select a short audio file and transcribe it.
   If it fails, try a locally playable file with clear speech and check
   the speech-recognition service status.
3. In a client configured for Piper, select an installed English or Persian
   voice and listen to one short sentence. If there is silence, check the
   client output device and confirm Piper and its supporting files are ready.

## Developer and media tools

- **Berd.** Launch it from Tools to refresh the AI Station provider and its
  credentials. Start a new local chat. If an older chat returns HTTP 401,
  reopen Berd from Tools and try a new chat with the managed local provider.
- **VS Code + Continue.** Launch through Tools, open Continue, and choose
  a local model. Ask it to explain a small open file. If no model appears,
  start Core, then use **Repair Continue connection** on the tool card.
- **PyTorch + PEFT.** Open its isolated Python environment from Tools. Run
  `import torch, peft` to verify both packages. Keep training outputs separate
  from model weights and start with a small sample.
- **FFmpeg.** Check the installed tool from Tools. Use its executable for
  conversions in media workflows. If the workflow reports FFmpeg missing,
  install it in Tools, then relaunch ComfyUI.

## Recover and report an issue

1. Reproduce the issue with the smallest useful input. Record the AI Station
   version from **About**, the tool, and the first error.
2. From the service status menu, use **Copy service status**. If setup or
   service startup failed, review `state/windows/post-setup.log` under the
   installation directory for the first relevant error.
3. Keep a protected backup of local settings, model files, chats and workflows
   before repairing or moving an installation. Avoid deleting the install
   directory while diagnosing a failed update.
4. Remove credentials, tokens, private paths and personal content from log
   excerpts before filing an issue in the [AI Station issue tracker](https://github.com/Ramtin-Karbaschi/ai-station/issues).
