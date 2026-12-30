# Install AI Station

Download the installer and its SHA-256 file from [GitHub Releases](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest).

| Platform | Installer | Guide |
| --- | --- | --- |
| Windows x64 | `AIStation-Setup.exe` | [Install, operate, and troubleshoot on Windows](windows/README.md) |
| Linux x64 | `AIStation-Linux.tar.gz` | [Install, operate, and troubleshoot on Linux](linux/README.md) |

## Windows native

The Windows desktop setup configures native runtimes and places AI Station in
the Start menu. The [Windows guide](windows/README.md) covers installation,
first use, updates, and recovery.

## Linux

The Linux setup installs the same tools on supported weak and powerful
hosts. It chooses the inference backend and starter model based on the host.
The [Linux guide](linux/README.md) covers Docker, desktops, and CORS, memory,
and port diagnostics.

## Managed deployment

Operators who maintain the separate NVIDIA/Compose service stack can use the
[managed deployment guide](https://github.com/Ramtin-Karbaschi/ai-station/blob/main/docs/INSTALLATION.md).
