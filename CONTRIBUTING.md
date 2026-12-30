# Contributing

Contributions that improve correctness, portability, documentation or
operational safety are welcome.

## Local development prerequisites

Use Ubuntu-class Linux or Ubuntu under WSL2 for repository checks. Install
Git, Python 3 with `venv` and `pip`, GNU Make, and Docker Compose v2. A working
NVIDIA GPU is needed only for live model acceptance; offline unit and
configuration checks do not require a GPU or a running station.

Prepare the test environment from the repository root:

~~~bash
python3 -m venv .venvs/gateway
.venvs/gateway/bin/python -m pip install -r apps/gateway/requirements.txt
~~~

## Development loop

1. Read the smallest relevant code and its tests before editing.
2. Run a focused test, replacing `test_example` with the relevant module:

   ~~~bash
   .venvs/gateway/bin/python -m unittest tests.test_example
   ~~~

3. Run `make check` before marking a code change complete. It runs offline
   tests, configuration and lock checks, and the documentation audit.
4. For runtime behavior changes, install or start the affected local service
   and run `ai verify`; record which live checks were exercised.
5. For a release candidate, run `scripts/release-audit.sh` and retain its
   result with the exact commit.

`make check` does not start models or prove that optional services work on
every host. See [Support and verification scope](docs/SUPPORT.md) before
describing a feature as verified.

For workstation-only CLI and installer checks and repeatable package builds,
see the [workstation release guide](docs/WORKSTATION_RELEASE.md).

## Git workflow

Maintainers promote changes through these branches:

| Branch | Purpose |
|---|---|
| `development` | All implementation |
| `stage` | Verified release candidate |
| `main` | Production |

Maintain all changes on `development`. Run `make check` and verify runtime
changes on the workstation. Promote the reviewed commit to `stage` after
the workstation owner accepts the results. Release acceptance on `stage`
precedes promotion to `main`.

External contributors should fork the repository, create a topic branch in
their fork, and open a pull request against `development`.

Do not commit editor metadata, secrets, model binaries, generated
audio/video, ComfyUI prompt/history dumps, or runtime state. Slim smoke
JSON under `benchmarks/results/` is allowed. Product configuration under
`config/clients/opencode/` belongs in Git.

Commit messages are conventional and technical (`feat:`, `fix:`, `docs:`,
`refactor:`, `test:`, `chore:`). Explain why in one or two sentences. Do not
add generator footers or co-author trailers.

## Architecture constraints

- Keep llama.cpp as the inference core and LiteLLM at
  `http://127.0.0.1:4000/v1` as the only application API.
- Keep lifecycle, OpenCode, Graphify, and model-management logic in
  `scripts/lib/` instead of growing `scripts/ai`.

## Before opening an issue

1. Search existing issues.
2. Include the operating system, WSL version (if applicable), Docker version,
   and GPU details.
3. Include the failing command and relevant redacted logs. Remove secrets,
   tokens, document text, and personal data before posting.

Security vulnerabilities must follow `SECURITY.md`.

## Pull requests

A pull request should:

- target `development`;
- address one coherent change;
- explain the reason for the change;
- preserve repository-relative Compose paths;
- avoid committing model binaries, generated media, ComfyUI dumps, or
  runtime state;
- update documentation;
- include validation commands and results;
- keep the release audit at zero errors and zero warnings.

Run:

~~~bash
./scripts/docs-audit.sh
./scripts/release-audit.sh
~~~

## Licensing of contributions

By submitting a contribution, you agree that your contribution may be
distributed under the repository MIT License.

Do not submit code, models, documentation or assets that you do not have the
right to contribute.
