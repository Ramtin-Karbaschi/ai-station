# Workstation release guide

Use this procedure to validate Windows and Linux workstation packages from
one commit. `VERSION` supplies the product version. A release tag has the
form `v<version>`.

## Build and verify

Run focused checks on the relevant operating system. The managed Compose
stack also has the repository-wide `make check` gate.

### Windows

Run from the repository root using Windows PowerShell 5.1 and Inno Setup 6.
Run the same checks on a clean release checkout that GitHub Actions uses.

~~~powershell
$checks = 'native_entry', 'native_plan', 'native_packages', 'native_port_validation',
          'setup_service_transition', 'update_rollback', 'update_notice'
foreach ($name in $checks) {
    & powershell.exe -NoProfile -NonInteractive -File "tests/test_windows_$name.ps1"
    if ($LASTEXITCODE -ne 0) { throw "Windows check failed ($name)" }
}
python -m unittest discover -s tests -p 'test_windows_*.py'
if ($LASTEXITCODE -ne 0) { throw 'Windows Python checks failed' }
.\install\windows\Build-AIStationSetup.ps1
~~~

Verify the executable version and its SHA-256 file. The build also writes
a CycloneDX SBOM in `dist/windows`.

### Linux

Run in a Linux checkout with Python and Docker Compose installed. The
archive builder packages tracked inputs from HEAD and writes a checksum
alongside the installer.

~~~bash
python3 -m unittest discover -s tests -p 'test_linux_*.py'
python3 -m unittest discover -s tests -p test_continue_tool.py
bash scripts/docs-audit.sh
bash scripts/build-linux-workstation.sh
(cd dist/linux && sha256sum --check AIStation-Linux.tar.gz.sha256)
~~~

## Record live acceptance

Keep detailed test evidence in the private acceptance record. Record the
source commit, OS version, hardware, backend, probe, and result there. For
public reports, summarize the verified OS, architecture, backend, workload
and result at the level needed to explain support. Use example values for
addresses, paths and users when a reproducible example is needed.

| Gate | What to record |
| --- | --- |
| Fresh install and upgrade | Selected components, install path class, resumable failure, data preservation, and successful restart. |
| Core | Model list and chat with a valid local credential. A request without the credential must fail. |
| Desktop | Real launch through AI Station and Continue activation. On Linux record renderer Seccomp and no-new-privileges evidence for the sandboxed clients. |
| Optional services | Startup and one representative workflow, image graph, or speech request for the capabilities being claimed. |
| Acceleration | Actual device, driver, available memory, model, and engine backend. A rendered Compose configuration demonstrates the configuration contract. |

See [Support and verification scope](SUPPORT.md) for the distinction between
a checked contract and a live result.

## Stage and publish

1. Validate on `development`. Promote the reviewed commit to `stage` and
   then `main` after release acceptance.
2. Create a version tag on the accepted commit. The tagged workflow builds
   both installers and verifies their checksums before preparing a release
   draft. It leaves an already public release intact.
3. Review the draft's source tag, installer versions, both checksums, and
   the Windows SBOM. Record applicability and acceptance gaps in the release
   notes. Review the published-facing description, commit messages and
   attachments for private hostnames, local addresses, personal paths,
   credentials and identifying test details before sharing them.
4. Give readers the platform requirements, artifact names, checksum steps,
   first launch, and the upgrade path in the release notes. Link to the
   Windows and Linux guides from the release tag.
5. Publish the draft and download both installers through the public
   links. Compare each SHA-256 with its released checksum. Test upgrading
   from the previous public release using the public assets and check
   that local state and model files survive.

If Actions is disabled, perform both builds and checksum steps locally
from the exact tagged checkout. Upload both installers with their
checksums and the Windows SBOM to the same draft. Keep integrity evidence
with the release. This procedure follows release integrity and build
verification practices. [NIST Secure Software Development Framework](https://csrc.nist.gov/pubs/sp/800/218/final)
