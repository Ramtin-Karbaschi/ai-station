# AI Station on Windows

## Before you install

Use Windows x64 build 19041 or newer and a Windows installation that receives
security updates. Setup runs under your Windows account and uses native
runtimes. It downloads the selected tools and model weights over the
internet. Choose a writable local NTFS folder with room for the runtimes,
model weights, and download cache. Setup estimates the space required for
your selection. WSL and Docker are unnecessary for this setup.

## Verify and run Setup

Check the release notes for the installer’s Authenticode status. An unsigned
installer may show **Unknown publisher** or trigger a Microsoft Defender
SmartScreen warning. Managed devices may block it. Follow your device’s
security policy. [Microsoft SmartScreen guidance](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation)

1. Download `AIStation-Setup.exe` and `AIStation-Setup.exe.sha256` from the
   same [release](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest).
2. In PowerShell, open the folder containing both downloads. Run:

   ~~~powershell
   $expected = (Get-Content -LiteralPath '.\AIStation-Setup.exe.sha256' -Raw).Trim().Split()[0]
   $actual = (Get-FileHash -LiteralPath '.\AIStation-Setup.exe' -Algorithm SHA256).Hash
   if ($expected -notmatch '^[0-9a-fA-F]{64}$' -or $actual -ine $expected) {
       throw 'Installer checksum does not match. Download both files again.'
   }
   Start-Process -FilePath '.\AIStation-Setup.exe'
   ~~~

   SHA-256 verifies that the file matches the release checksum. [Microsoft PowerShell checksum reference](https://learn.microsoft.com/powershell/module/microsoft.powershell.utility/get-filehash)

3. Choose the install folder and whether to add a desktop shortcut.
4. Choose **Everyday use**, **AI development and programming**, or **Custom
   selection**. Review optional tools before installing. Setup always
   provisions llama.cpp, LiteLLM, and ComfyUI.
5. Review progress through completion, then open **AI Station** from Start.
   The default installation is under `%LOCALAPPDATA%\AIStation`.

## First use and daily operation

1. In AI Station, check the service indicator and select **Start** if the
   core services are stopped.
2. In **Models**, install a model that fits the detected hardware and
   activate it. The gateway remains at `http://127.0.0.1:4000/v1` unless you
   change its port. Make a short test request in a chat client.
3. Open installed applications from **Tools**. Open WebUI prompts you to
   create a local account. n8n prompts you to create its local owner account.
   Keep both accounts under your control and choose a password for each.
4. For Tether, first open Open WebUI and finish account creation. Open
   Tether from AI Station, use the local Open WebUI connection, then sign
   in and approve the computer when prompted. The default Windows Open
   WebUI URL is `http://127.0.0.1:23002`.
5. Open **VS Code + Continue** from AI Station to use its managed
   configuration. Open an ordinary project folder and send a short
   request in Continue. Reload the window if VS Code was already open
   during setup. See **Guides** for other tools and first-run exercises.

| Service | Default loopback endpoint |
| --- | --- |
| Local application gateway | `http://127.0.0.1:4000/v1` |
| Open WebUI | `http://127.0.0.1:23002` |
| ComfyUI | `http://127.0.0.1:8188` |
| n8n | `http://127.0.0.1:5678` |
| Speech recognition | `http://127.0.0.1:18092` |
| Piper speech generation | `http://127.0.0.1:18095` |

Use **Profiles & ports** to change ports. Apply the profile and restart the
affected services. Relaunch managed clients so their settings reflect the
applied ports. n8n also uses the port immediately after its configured port
for its local task broker.

## Update and recover

- Click **Install vX.Y.Z** in the sidebar to update. To check immediately,
  open **About → Check for updates**, then choose **Download and update**.
  Automatic checks run only while AI Station is open and Windows reports
  internet connectivity. A successful metadata check is reused for 24 hours.
  The app downloads the installer after you choose to update, verifies its
  SHA-256 and product version, then reopens after setup. Installed models,
  selected components and user state stay in place.
- To upgrade from 0.1.0, download and verify the new Windows installer,
  close AI Station, then run Setup in update mode. The updater bundled
  with 0.1.0 can miss a new release when the GitHub catalog has more than
  one entry. Use the same steps for an older preview whose in-app
  update is unavailable. Replace the sample path if you chose another
  installation folder.

  ~~~powershell
  $root = Join-Path $env:LOCALAPPDATA 'AIStation'
  & '.\AIStation-Setup.exe' '/AISTATIONUPDATE=1' "/DIR=$root"
  ~~~

- Keep the installation folder intact if an update stops. Update mode
  keeps a recovery copy of application files, port and component settings,
  Windows registration, and the services that were running. If startup
  validation fails, setup restores the previous version and starts those
  services again. Rerun setup in update mode to retry an interrupted
  recovery. Model files and tool data stay in their existing folders.
- The installation folder and the profiles of separately installed desktop
  clients can contain local data. Keep a protected backup before moving
  the installation or removing an app with its own account, chat, or
  workflow store.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Setup stops or a download keeps retrying | Check free space on the chosen drive and whether the release and dependency hosts are reachable. Re-run Setup in the same folder. Incomplete setup details may be in the Inno Setup log under `%TEMP%`. |
| Service starts and then stops | Check `state/windows/post-setup.log` under the install folder. Confirm that the component is installed in **Tools**. Stop an idle workload, then start the service again from AI Station. |
| A port is occupied | Run `Get-NetTCPConnection -State Listen -LocalPort 4000` with the affected port in PowerShell. Change the AI Station port in **Profiles & ports** or close the other listener if it is yours. |
| Berd or Continue returns HTTP 401 | Check whether the log shows the gateway configured in **Profiles & ports**. Restart the gateway, then open the client from **Tools** to reapply local settings. Avoid sharing API keys or replacing them with an empty value. |
| Tether cannot sign in | Open the current Open WebUI URL in a browser and sign in there first. Reopen Tether from AI Station and check the saved connection and device approval. An Open WebUI account is separate from a Tether connection. |
| A downloaded model is missing | Refresh **Models**, check the download status and available disk space, then activate a model that fits. Restart or reopen the client if it still displays the previous model list. |
| A ComfyUI workflow shows missing weights | Open the workflow's issues panel and identify the exact filenames. Use the workspace's model provisioning flow to download compatible weights. Keep the workflow's model filenames and loader types in sync. |

Collect the AI Station version, Windows build, exact action, error text, and
relevant log excerpt when reporting a failure. Remove API keys, session tokens,
account details, and personal content before sharing. For vulnerabilities, use
the [project security policy](https://github.com/Ramtin-Karbaschi/ai-station/blob/main/SECURITY.md).
