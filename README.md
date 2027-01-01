<div align="center">

<img src="install/windows/AIStation.png" alt="" width="84" height="84">

<h1>AI Station</h1>

<p><strong>A local AI workstation for Windows and Linux</strong></p>

<a href="https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Setup.exe"><img src="https://img.shields.io/badge/Download_for_Windows-173F76?style=for-the-badge" alt="Download AI Station for Windows"></a> <a href="https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Linux.tar.gz"><img src="https://img.shields.io/badge/Download_for_Linux-14625D?style=for-the-badge&amp;logo=linux&amp;logoColor=white" alt="Download AI Station for Linux"></a>

[![Latest stable release](https://img.shields.io/github/v/release/Ramtin-Karbaschi/ai-station?label=Stable%20release&style=flat-square)](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest) [![MIT license](https://img.shields.io/badge/License-MIT-374151?style=flat-square)](LICENSE)

[Project website](https://ramtin-karbaschi.github.io/ai-station/) · [CLI installation](#install-from-the-command-line) · [Windows guide](install/windows/README.md) · [Linux guide](install/linux/README.md) · [Release notes](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest)

</div>

## Overview

AI Station is an open-source, self-hosted workstation for running large
language models on your own computer. Run GGUF models with llama.cpp,
connect apps through an OpenAI-compatible LiteLLM gateway, and choose the
tools you want for chat, media, coding, and automation.

| Use case | Tools |
| --- | --- |
| Local AI chat | Ask questions and work with your local models in Open WebUI. |
| Generative media | Build ComfyUI workflows for image, video, and music generation. Models and hardware requirements vary by workflow. |
| AI-assisted coding | Connect VS Code and Continue to the same local model gateway. |
| Workflow automation | Use n8n to call local models and connect the services you select. |
| Speech tools | Transcribe audio with local ASR or generate speech with Piper, including English and Persian voices. |

[![llama.cpp inference](https://img.shields.io/badge/llama.cpp-Inference-305A77?style=flat-square)](https://github.com/ggml-org/llama.cpp) [![LiteLLM gateway](https://img.shields.io/badge/LiteLLM-Gateway-5A4691?style=flat-square)](https://github.com/BerriAI/litellm) [![ComfyUI media workflows](https://img.shields.io/badge/ComfyUI-Media-396648?style=flat-square)](https://github.com/Comfy-Org/ComfyUI) [![n8n workflow automation](https://img.shields.io/badge/n8n-Automation-9E3A52?style=flat-square&logo=n8n&logoColor=white)](https://github.com/n8n-io/n8n)

## Quick start

| Platform | Download and verify | Requirements |
| --- | --- | --- |
| Windows x64 | [Setup](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Setup.exe) · [SHA-256](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Setup.exe.sha256) | Windows build 19041 or later. Setup uses native Windows runtimes. |
| Linux x86-64 | [Archive](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Linux.tar.gz) · [SHA-256](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Linux.tar.gz.sha256) | Python 3.11 or later, Bash, curl, and a local Docker Engine with Compose v2. |

Initial setup downloads the runtimes and model files. Model size,
available memory, and acceleration determine which workloads fit your
machine. Windows users start with the desktop control center. Linux users
manage the workstation with the bundled `ai-station` command.

Unsigned Windows installers may trigger Microsoft Defender SmartScreen or
be blocked on managed devices. Check the release notes and verify the
checksum before running Setup.

## Install from the command line

### Windows PowerShell

This example downloads the latest stable installer and installs the core
components with progress visible. Run it in a writable download folder.

~~~powershell
$release = 'https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download'
Invoke-WebRequest "$release/AIStation-Setup.exe" -OutFile 'AIStation-Setup.exe' -UseBasicParsing -ErrorAction Stop
Invoke-WebRequest "$release/AIStation-Setup.exe.sha256" -OutFile 'AIStation-Setup.exe.sha256' -UseBasicParsing -ErrorAction Stop

$expected = ((Get-Content 'AIStation-Setup.exe.sha256' -Raw).Trim() -split '\s+')[0]
$actual = (Get-FileHash 'AIStation-Setup.exe' -Algorithm SHA256).Hash
if ($expected -notmatch '^[a-fA-F0-9]{64}$' -or $actual -ine $expected) {
    throw 'Installer checksum does not match.'
}

$setup = Start-Process -FilePath '.\AIStation-Setup.exe' -ArgumentList @(
    '/SILENT', '/SP-', '/NORESTART', '/TYPE=custom',
    '/COMPONENTS=llama_cpp,litellm,comfyui'
) -Wait -PassThru
if ($setup.ExitCode -ne 0) { throw "Setup exited with code $($setup.ExitCode)." }
~~~

Open **AI Station** from Start. To select optional tools in the wizard, run
the verified installer without the CLI flags.

### Linux Bash

This example previews and then installs the workstation with Open WebUI.
Run it as the user who will operate AI Station and has access to the local
Docker socket.

~~~bash
release='https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download'

(
  set -e
  curl -fLO "$release/AIStation-Linux.tar.gz"
  curl -fLO "$release/AIStation-Linux.tar.gz.sha256"
  sha256sum --check AIStation-Linux.tar.gz.sha256
  tar -xzf AIStation-Linux.tar.gz
  cd ai-station-linux
  bash install/linux/install-ai-station.sh --plan --tool open-webui
  bash install/linux/install-ai-station.sh --tool open-webui

  station="${XDG_DATA_HOME:-$HOME/.local/share}/ai-station/ai-station"
  "$station" verify
)
~~~

The `verify` command checks local chat and gateway authentication. From
the installation directory, run `./ai-station guide` for offline instructions.

### Upgrade an existing installation

On Windows, use **About → Check for updates** or follow the
[manual update and recovery guide](install/windows/README.md#update-and-recover).
On Linux, run the new installer against the existing installation path.
See [Linux upgrade and recovery](install/linux/README.md).

## Architecture

<img src="docs/assets/ai-station-banner.svg" alt="AI Station architecture. Chat, editor, and workflow clients reach llama.cpp through LiteLLM. ComfyUI and speech tools run as local services." width="100%">

The default local API is `http://127.0.0.1:4000/v1`. LiteLLM handles
authenticated access and llama.cpp loads the selected GGUF model. The
Linux workstation uses Docker Compose and selects CPU inference or a
compatible NVIDIA CUDA backend. Windows uses native runtimes.

For the separate managed Compose deployment, see the
[installation guide](docs/INSTALLATION.md) and
[architecture reference](docs/ARCHITECTURE.md).

## Security

Default service ports bind to loopback. Keep your gateway key private.
Downloads, update checks, and enabled third-party integrations can use the
network. Review the [threat model](docs/security/THREAT_MODEL.md) before
opening a service to other devices.

### Code signing policy

The [project maintainer](https://github.com/Ramtin-Karbaschi) reviews changes
and approves Windows signing requests. Each release states its
Authenticode status and includes SHA-256 checksums. The
[release guide](docs/WORKSTATION_RELEASE.md#windows-code-signing) explains
how Windows installers are verified.

## Documentation

- [Documentation map](docs/README.md) and [support scope](docs/SUPPORT.md)
- [Windows installation and troubleshooting](install/windows/README.md)
- [Linux installation and troubleshooting](install/linux/README.md)
- [Run GGUF models locally](https://ramtin-karbaschi.github.io/ai-station/run-gguf-models-locally/)
- [Changes by release](CHANGELOG.md) and [contributing](CONTRIBUTING.md)

[MIT License](LICENSE) · [Copyright notice](NOTICE.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)
