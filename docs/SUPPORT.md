# Support and verification scope

Use this page to identify the supported workstation design and the
acceptance evidence for each tested configuration.

## Supported deployment boundary

The documented target is Ubuntu-class Linux or Windows 11 with Ubuntu on
WSL2, Docker Compose v2, and an NVIDIA GPU for the full model experience.
Native Windows without WSL2, public internet exposure, and multi-node
deployment are outside the supported scope. CPU-only use is limited to the
fallbacks described in [MODELS.md](MODELS.md).

Install and host prerequisites: [INSTALLATION.md](INSTALLATION.md).
Application integration: [PLATFORM.md](PLATFORM.md).
Operational recovery: [TROUBLESHOOTING.md](TROUBLESHOOTING.md) and
[the disaster-recovery procedure](ops/DISASTER_RECOVERY.md).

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
