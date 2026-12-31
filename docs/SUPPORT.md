# Support and verification scope

Use this page to identify the supported workstation design and the
acceptance evidence for each tested configuration.

## Supported deployment boundary

| Deployment | Supported boundary | Acceptance evidence |
| --- | --- | --- |
| Native Windows workstation | Windows x64 build 19041 or newer and a serviced OS | Windows 10 22H2 installation and setup checks. Windows 11 x64 update and startup were verified. Full fresh Windows 11 provisioning remains pending. |
| Linux workstation | Linux x86_64, Python 3.11 or newer, and local Docker Compose v2 | Fresh installation, upgrade, authenticated chat, ASR, a ComfyUI image graph, and Tether and Continue launch on Ubuntu x86_64 with a CPU-only backend. |
| Linux CUDA backend | A compatible NVIDIA GPU, driver, and Container Toolkit | Pinned image and rendered Compose configuration checked. Physical Linux CUDA acceptance is pending. |
| Managed Compose deployment | Ubuntu-class Linux or Ubuntu under WSL2 with Docker Compose and NVIDIA for the full model profile | See the dated managed-deployment verification evidence. |

AI Station is a local workstation. Its service ports bind to loopback.
Desktop tools can have additional requirements. For example, the pinned
Berd Linux build requires AVX2. Regional availability, user accounts, and
hardware capacity can affect optional tools.

- [Windows installation, operation, and recovery](../install/windows/README.md)
- [Linux installation, operation, and recovery](../install/linux/README.md)
- [Managed deployment installation](INSTALLATION.md) and
  [managed operations](OPERATIONS.md)

## Read feature status precisely

- **Configured** means repository files, model metadata, or a route describe
  how a feature should run. Installation and end-to-end acceptance each
  require their own evidence.
- **Tested** or **verified** means a named test, command, or evidence artifact
  passed for its recorded setup and scope.
- **Supported** means the feature is inside the documented product boundary.
  Published quality and performance figures apply to the setups measured.
- **Pending** or **not verified** means acceptance evidence is incomplete.
  Installed weights or a Compose definition alone do not change that status.

When a document makes a runtime or quality claim, use its date and linked
evidence to identify what was exercised. The [current-state snapshot](ops/AI_STATION_CURRENT_STATE.md)
is a dated workstation snapshot, not an always-current health check.

## What the repository checks prove

`make check` runs offline unit and contract tests, resolves the tracked
Compose fixtures, verifies lock files, and checks documentation.

`ai verify` checks the active local runtime. The release audit adds
release-specific checks for the recorded checkout and runtime. In test
reports, include the exact commands and identify which services ran live.

## Public documentation scope

Public documentation covers checked-in behavior, supported host and network
boundaries, operator procedures, and reproducible evidence. Use synthetic
inputs and redacted diagnostic examples. Keep credentials, project
inventories, customer data, and station state outside the repository.
