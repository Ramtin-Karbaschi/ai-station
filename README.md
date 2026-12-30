<div align="center">

<img src="docs/assets/ai-station-banner.svg"
     alt="AI Station — your private AI workstation"
     width="100%">

<br>

[![License: MIT](https://img.shields.io/badge/license-MIT-0ea5e9.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Windows%20x64%20%7C%20Linux-0f766e.svg)
![Runtime](https://img.shields.io/badge/runtime-Docker%20Compose-2496ed.svg)
![GPU](https://img.shields.io/badge/GPU-NVIDIA-76b900.svg)
![Privacy](https://img.shields.io/badge/inference-100%25%20local-14b8a6.svg)

### Your models. Your documents. Your machine.

**AI Station** is a polished local AI workstation for private chat, RAG,
document understanding, search, and speech — without sending prompts to a
cloud API.

[Quick start](#quick-start) ·
[Windows setup](#windows-desktop) ·
[Linux CPU setup](install/README.md#linux-cpu) ·
[Download install pack](#download--install) ·
[See the architecture](#architecture) ·
[Read the docs](#documentation) ·

</div>

---

## Overview

AI Station offers a native Windows desktop installer and a Docker Compose
deployment for Linux. The Compose deployment also supports the existing WSL2
workflow.

## Windows desktop

Download `AIStation-Setup.exe` and its SHA-256 file from the
[GitHub releases](https://github.com/Ramtin-Karbaschi/ai-station/releases).
Choose a folder and the tools you want in Setup. Open AI Station from the
Start menu to launch tools, download models, change ports, and read the
first-run guides. Windows setup uses native runtimes and runs without WSL
or Docker.

The setup was exercised on Windows 10 22H2 x64 with 16 GB of RAM using
the CPU inference path. Windows 11 compatibility is awaiting user feedback.
See the [Windows installation guide](install/README.md#windows-native).
The development packages include a [Windows installer](https://github.com/Ramtin-Karbaschi/ai-station/releases/download/development-0.1.7.1/AIStation-Setup.exe)
and a [Linux CPU installer](https://github.com/Ramtin-Karbaschi/ai-station/releases/download/development-0.1.7.1/AIStation-Linux-CPU.tar.gz).
See the [development prerelease](https://github.com/Ramtin-Karbaschi/ai-station/releases/tag/development-0.1.7.1)
for SHA-256 files and validation details.

## Compose deployment

The Compose deployment combines a browser UI, OpenAI-compatible local inference, document
extraction, Persian OCR, local web search, embeddings, vector storage, and
speech recognition in one controlled environment.

Priorities:

- local data processing;
- reproducible container and model versions;
- explicit operational scripts;
- localhost-only service exposure;
- separation of source from large models and runtime data;
- deterministic release validation.

> Not a public cloud service and not a pile of every AI tool.
> A deliberately constrained workstation you can actually operate.

## Why teams and builders choose it

| You want | AI Station delivers |
|---|---|
| Privacy by default | Loopback-only ports (`127.0.0.1`) — nothing exposed to the LAN unless you choose |
| Something you can trust in production | Digest-pinned images, SHA-256 model manifests, zero-warning release audit |
| One workstation, many projects | LiteLLM multi-project API keys on `:4000` — apps call local OpenAI-compatible endpoints |
| Room to grow without chaos | One heavy GPU model at a time, with an admission controller that explains decisions |
| Evidence over fashion | Engines and retrieval choices are ADR-backed; SGLang was trialled and **not** promoted when it did not fit 24 GiB |

> Stop renting inference for work that should stay on your desk.
> Start with `http://127.0.0.1:3000` and keep the keys, documents, and
> context where they belong.

## Compose deployment status

| Area | Status |
|---|---|
| Primary platform | Linux, or Windows 11 + WSL2 |
| GPU path | NVIDIA CUDA through Docker |
| Main UI | Open WebUI |
| Application API | LiteLLM `:4000` |
| Default LLM | Qwen4 35B A3B GGUF (llama.cpp), configurable per installation |
| Embeddings | Qwen3 Embedding 8B (CPU) |
| Document extraction | Apache Tika + Persian OCR |
| Web search | SearXNG |
| Speech recognition | Qwen3-ASR-1.7B primary; faster-whisper large-v3 fallback |
| Release maturity | Production-oriented baseline on `main` |

Verified acceptance:

~~~text
Errors:   0
Warnings: 0
RELEASE AUDIT PASSED
~~~

## Main capabilities

| Capability | Implementation |
|---|---|
| Local chat interface | Open WebUI |
| Multi-project GenAI API | LiteLLM gateway `:4000` + per-project virtual keys |
| OpenAI-compatible inference | LiteLLM + host gateway + llama.cpp |
| Model switching | User-selected canonical model names auto-switch the active heavy runtime; operators can still use `ai models use ...` manually |
| GPU inference | NVIDIA CUDA container runtime |
| Retrieval-augmented generation | Open WebUI Knowledge + hybrid search + CPU reranker |
| Vector persistence | PostgreSQL + pgvector |
| Document parsing | Apache Tika first; PaddleOCR-VL when available; Tesseract fallback |
| Persian and English OCR | Tesseract through Tika until PaddleOCR-VL-1.6 is live |
| Local search | SearXNG |
| Speech-to-text | Qwen3-ASR-1.7B primary; faster-whisper large-v3 fallback |
| Reproducible containers | SHA-256 image digests |
| Reproducible models | Immutable revisions and SHA-256 checksums |

## Architecture

~~~mermaid
flowchart LR
    U[User / Apps] --> W[Open WebUI<br/>127.0.0.1:3000]
    U --> API[LiteLLM API<br/>127.0.0.1:4000]

    W --> UI[UI Gateway<br/>127.0.0.1:8890]
    UI --> G[Host Gateway<br/>127.0.0.1:8888]
    G --> L[llama.cpp profile<br/>127.0.0.1:8082+]
    API --> G

    W --> E[Embedding<br/>127.0.0.1:8090]
    W --> RR[Reranker CPU<br/>127.0.0.1:8091]
    W --> T[Tika + OCR<br/>127.0.0.1:9998]
    W --> S[SearXNG<br/>127.0.0.1:8889]
    W --> P[(PostgreSQL + pgvector)]
    W --> R[(Redis)]

    L --> M["/srv/ai-station/models"]
    E --> M
    RR --> M
~~~

Application code and persistent data stay separated:

~~~text
/opt/ai-station          Application, configuration and scripts
/srv/ai-station          Models, caches, backups and runtime data
~~~

## Requirements

### Host

- Windows 11 with WSL2, or a compatible Ubuntu-based Linux host;
- Docker Engine / Desktop with Compose v2;
- NVIDIA GPU visible via `nvidia-smi`;
- Git, Python 3, OpenSSL, curl, rsync;
- internet access for the first image and model pull.

### Recommended baseline

| Resource | Recommendation |
|---|---|
| GPU VRAM | ~24 GB |
| System RAM | 64 GB |
| Free storage | ≥ 80 GiB |
| Storage | SSD / NVMe |
| CPU | Modern 8-core or better |

## Download & install

Start with the install pack attached to the [latest GitHub Release](https://github.com/Ramtin-Karbaschi/ai-station/releases/latest).
Use the exact release tag for both the ZIP and its adjacent `SHA256SUMS`, and
verify the checksum before extracting or running anything. The pack pins its
bootstrap to that release tag; the installation guide has copyable PowerShell
and Ubuntu/WSL verification commands and expected output.

The host requirements are Ubuntu-class Linux with NVIDIA, or Windows 11 with
Ubuntu on WSL2, Docker Desktop WSL integration, and the NVIDIA Windows driver.
Both environments need systemd and working `nvidia-smi`.

Pack contents: [`install/README.md`](install/README.md) ·
release verification, model downloads, and first chat: [Installation guide](docs/INSTALLATION.md)

## Quick start

After Docker and NVIDIA work, download and verify the release pack as described
in the [installation guide](docs/INSTALLATION.md#verify-the-release-install-pack).
Check the package's first-install status before running its bootstrap.

### Linux

~~~bash
cd /opt/ai-station
sudo ./scripts/ai status
sudo ./scripts/ai verify
~~~

The installer provisions the current core model set before its first start.
The weights total 57.19 GiB, including Qwen4 35B A3B and its vision
projector (31.21 GiB), the retained Qwen3.8 fallback, retrieval, and ASR.
Download-cache overhead is additional; preflight requires at least 80 GiB free.
The published `v2026.12.04` pack requires an already provisioned environment.
See the [first-install status](docs/INSTALLATION.md#first-install-status).

`ai verify` sends a bounded authenticated chat canary through LiteLLM. A
successful first-run check includes:

~~~text
OK: LiteLLM public API generated a non-empty chat completion
~~~

The [synthetic Persian scan benchmark](benchmarks/PERSIAN_SCAN.md) shows how
to measure OCR, local retrieval, answer accuracy, and page citations.

### Windows 11 + WSL2

Download and verify the release pack in PowerShell, then run
`install/windows/Install-AIStation.ps1` from the extracted pack. Open the
Ubuntu WSL terminal and run the model and first-chat commands above.

Use `AI Station/AI Station Manager.cmd` for start/stop, catalog, add, and
remove. Model bytes stay in WSL under `/srv/ai-station`.

### Open the console

~~~text
http://127.0.0.1:3000
~~~

The first Open WebUI user becomes the local administrator.

For application projects, create a key and point any OpenAI-compatible
client at `http://127.0.0.1:4000/v1` — see [Platform](docs/PLATFORM.md).
The station starts as **one Docker Compose project** (`ai start`).
Recommended models, sizes, measured performance, and the Git
application size excluding weights: [Models](docs/MODELS.md).

## Model profiles

| Profile | Roles | Purpose |
|---|---|---|
| `core` | General chat + projector, embedding, reranker, ASR | Default station start |
| `all` | Core + coder + ornith + qwen38 + longwriter + reasoning + vision | Full workstation pack |

~~~bash
./scripts/provision-models.sh --profile core
./scripts/verify-models.sh --profile core
~~~

Binaries never live in Git. Checksums live in
[`config/model-manifest.json`](config/model-manifest.json).

## Day-to-day

~~~bash
make help
make start
make status
make test
make check
make verify
make stop
make audit

ai models use general  # optional operator override
ai provider start llama-cpp-coder --dry-run
ai projects create my-app
~~~

## Local endpoints

All default ports bind to `127.0.0.1`. `ai start` prints this directory.

**Always-on after `ai start`**

| Service | Endpoint |
|---|---|
| Open WebUI | `http://127.0.0.1:3000` |
| LiteLLM (apps) | `http://127.0.0.1:4000/v1` |
| LiteLLM Admin | `http://127.0.0.1:4000/ui` |
| SearXNG | `http://127.0.0.1:8889` |
| Apache Tika | `http://127.0.0.1:9998` |
| Embedding (CPU) | `http://127.0.0.1:8090/v1` |
| Reranker (CPU) | `http://127.0.0.1:8091/v1` |
| Speech / ASR (CPU) | `http://127.0.0.1:8092/v1` |

**On demand**

| Service | Endpoint | Start |
|---|---|---|
| ComfyUI | `http://127.0.0.1:8188` | `ai provider start comfyui-media-experimental` |
| n8n | `http://127.0.0.1:5678` | `ai n8n start` |
| Graphify map | `http://127.0.0.1:4174/` | `ai graphify view` |
| OpenCode | `http://127.0.0.1:4096` | `ai opencode doctor` |

Host Gateway `:8888`, UI Gateway `:8890`, and llama.cpp `:8082`–`:8088` are internal, not client contracts.

## Reproducibility and security

1. Registry images pinned by digest.
2. Dockerfile bases pinned by digest.
3. Models pinned by immutable revision + SHA-256.
4. Release audit enforces hygiene and health.
5. Real `.env`, secrets, models, and backups stay out of Git.
6. Loopback binding is the default — not an afterthought.

## Security

- Runtime endpoints bind to loopback by default.
- Real `.env` files, secrets, models, databases and backups are excluded from
  Git.
- Open WebUI authentication is enabled.
- Models and images are cryptographically pinned.
- The default configuration is intended for a trusted local workstation.

Report vulnerabilities privately via [SECURITY.md](SECURITY.md). Do not report
security vulnerabilities through a public issue.

## Support matrix

| Environment | Support |
|---|---|
| Windows 11 + WSL2 + NVIDIA | Supported |
| Native Ubuntu + NVIDIA | Supported |
| Native Windows without WSL2 | Not supported |
| CPU-only | Bounded chat fallback if an installed model and host resources qualify |
| AMD GPU | Not validated |
| Public internet exposure | Unsupported |
| Multi-node | Out of scope |

## Documentation

| Document | Purpose |
|---|---|
| [Documentation map](docs/README.md) | Canonical ownership and navigation |
| [Installation](docs/INSTALLATION.md) | Linux, Windows+WSL, upgrade, clone to another PC |
| [Architecture](docs/ARCHITECTURE.md) | Flows and trust boundaries |
| [Platform](docs/PLATFORM.md) | LiteLLM, projects, CLI |
| [Support and verification scope](docs/SUPPORT.md) | Supported boundaries and what each gate proves |
| [Contributing](CONTRIBUTING.md) | Development prerequisites, checks, and contribution workflow |
| [Architecture decisions](docs/adr/README.md) | Accepted technical decisions |
| [OpenCode](docs/clients/OPENCODE.md) | Verified non-root WSL developer client |
| [Open WebUI](docs/clients/OPENWEBUI.md) | Human chat and Knowledge notebooks |
| [ComfyUI](docs/clients/COMFYUI.md) | Retained MiniMax music/video and FLUX.2 stills |
| [n8n](docs/clients/N8N.md) | Optional local workflow automation |
| [Scripts](docs/SCRIPTS.md) | Canonical script map |
| [Operations](docs/OPERATIONS.md) | Start, stop, verify |
| [Models](docs/MODELS.md) | Recommended packs, sizes, performance, add/remove |
| [Current state](docs/ops/AI_STATION_CURRENT_STATE.md) | Verified baseline |
| [ADRs](docs/adr/) | Architecture decisions |

## Scope

**In:** local inference, embeddings, RAG, OCR, search, STT, install/verify tooling.

**Out:** public SaaS, Kubernetes, cloud inference APIs, training loops,
unrestricted internet-facing access, arbitrary hardware guarantees.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening an issue or PR.

## License

AI Station source code and project documentation are licensed under the
[MIT License](LICENSE).

Copyright © 2026 **Ramtin Karbaschi**.

Third-party containers, libraries, and models keep their own licenses —
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

<div align="center">

**Private by design. Reproducible by default. Ready when you are.**

[Clone the repo](https://github.com/Ramtin-Karbaschi/ai-station) ·
[Open the docs](docs/INSTALLATION.md) ·
[Talk to your models on localhost](#quick-start)

</div>
