<div align="center">

<img src="docs/assets/ai-station-banner.svg" alt="AI Station" width="100%">

[Download](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest) ·
[Windows guide](install/windows/README.md) ·
[Linux guide](install/linux/README.md) ·
[Documentation](docs/README.md)

</div>

## Overview

AI Station runs AI models on your computer. Use it to chat with a local
model, build ComfyUI workflows, automate tasks with n8n, or connect an
editor to the same local model server.

The Windows app brings installed tools, models, ports, guides, and updates
into one place. The Linux installer provides the same core inference stack
with command-line controls and optional clients. Choose the tools you
want during setup.

## Quick start

| Platform | Download | Install |
| --- | --- | --- |
| Windows x64 | [Setup](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Setup.exe) · [SHA-256](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Setup.exe.sha256) | Verify the checksum, run Setup, and open **AI Station** from Start. Windows build 19041 or later is required. |
| Linux x64 | [Archive](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Linux.tar.gz) · [SHA-256](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest/download/AIStation-Linux.tar.gz.sha256) | Install Docker Engine and Compose v2, verify the archive, and run the bundled installer. |

Both installers need internet access for initial downloads. Model size,
free memory, and the available backend determine what each computer can run.

On Linux, run the following from the download directory:

~~~bash
sha256sum --check AIStation-Linux.tar.gz.sha256
tar -xzf AIStation-Linux.tar.gz
cd ai-station-linux
bash install/linux/install-ai-station.sh --plan --tool open-webui
bash install/linux/install-ai-station.sh --tool open-webui
~~~

To upgrade from Windows 0.1.0, use the new installer in update mode.
The [Windows guide](install/windows/README.md#update-and-recover) shows
the command. Starting with 0.1.5, the sidebar offers stable updates.
On Linux, run the installer from the new archive against the same prefix.

## Architecture

llama.cpp runs chat models and LiteLLM provides the shared, OpenAI-compatible
API at `http://127.0.0.1:4000/v1` by default. ComfyUI runs media workflows.
Optional clients and services use local endpoints. Windows runs natively.
The Linux workstation uses Docker Compose and detects whether it can use CUDA.

The repository also provides a [managed Compose deployment](docs/INSTALLATION.md)
with its own operational model. See the [architecture guide](docs/ARCHITECTURE.md)
for component boundaries and request flows.

## Security

Default service ports bind to loopback. Keep the gateway key private and
verify release checksums before running an installer. Model and package
downloads, update checks, and external integrations use the network.
See the [threat model](docs/security/THREAT_MODEL.md) for trust boundaries.

## Code signing policy

The [project maintainer](https://github.com/Ramtin-Karbaschi) manages source
changes, reviews contributions, and approves requests to sign AI Station
Windows installers. The release notes declare whether the Windows installer
has an Authenticode signature. Unsigned releases may trigger a SmartScreen
warning or be blocked by local policy. Verify the download against its SHA-256
file before running Setup.
See the [release guide](docs/WORKSTATION_RELEASE.md#windows-code-signing).

AI Station uses network connections for installer and model downloads,
release checks, and integrations you enable. The optional clients apply
their own privacy policies to features you use through them.

## Documentation

- [Installation guides](install/README.md) and [support scope](docs/SUPPORT.md)
- [Operations and recovery](docs/OPERATIONS.md) and [troubleshooting](docs/TROUBLESHOOTING.md)
- [Contributing](CONTRIBUTING.md) and [changelog](CHANGELOG.md)

[MIT License](LICENSE) · [Third-party notices](NOTICE.md)
