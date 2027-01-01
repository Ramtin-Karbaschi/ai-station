# Workstation release guide

Use this procedure to validate Windows and Linux workstation packages from
one commit. `VERSION` supplies the product version. A release tag has the
form `v<version>`.

The installer workflow verifies a GitHub build attestation for each platform
against the selected source commit and workflow. Windows Authenticode is a
separate check that Windows uses to identify the publisher. A development run
can attest an unsigned installer for testing.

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

For public distribution, use a code-signing certificate approved for the
project. Pass its thumbprint and an HTTPS timestamp server to the Windows
builder with `-SigningThumbprint` and `-TimestampServer`. The builder verifies
the Authenticode signature and timestamp before writing hashes. Development
builds can run without a signing certificate.

Verify the executable version and its SHA-256 file. The build also writes
a CycloneDX SBOM in `dist/windows`.

#### Windows code signing

Enable `sign_windows` for a release that will use Authenticode. When SignPath
signing is available, connect this repository as a trusted
GitHub build system. Configure a ZIP artifact with a single signing target,
`AIStation-Setup.exe`, and enforce the `AI Station` product name and build
version. Scope its signing policy to this release workflow on `stage`.
Require maintainer approval for each signing request and
enable MFA for the GitHub and SignPath accounts that approve requests.

Configure the `windows-code-signing` GitHub environment for the `stage`
branch. Unsigned builds use `windows-validation`
without signing credentials. Store the submitter token in the signing environment secret
`SIGNPATH_API_TOKEN`. Set `SIGNPATH_ORGANIZATION_ID`, `SIGNPATH_PROJECT_SLUG`,
`SIGNPATH_SIGNING_POLICY_SLUG`, `SIGNPATH_ARTIFACT_CONFIGURATION_SLUG`, and
`SIGNPATH_CERTIFICATE_THUMBPRINT` as environment variables. Allow the exact
SignPath action commit used by the workflow in the repository's selected
Actions policy.

Run the release workflow on `stage` with `sign_windows` enabled. Approve
the request in SignPath after reviewing its source commit and artifact.
The workflow verifies the returned signature and timestamp and recalculates
the checksum and SBOM digest before attestation. Download the resulting
Windows and Linux artifacts from that run for acceptance. Add a link to the
[Code signing policy](../README.md#code-signing-policy) in release notes.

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

Run failure recovery checks in a disposable test installation with a
previous release and at least one running service. Induce a failure after
the new files are installed. Compare the version and configuration bytes
with the previous install, then check the same service set and a real
request. On Windows also check the installed-app registration. Keep failure
fixtures and machine-specific results in the private acceptance record.

The [workstation port contract](../install/workstation-ports.json) supplies
installer defaults. Keep established platform keys compatible with existing
profiles, and document changes to endpoint defaults in the platform guides.

See [Support and verification scope](SUPPORT.md) for the distinction between
a checked contract and a live result.

## Stage and publish

Use Python 3.11 or later, Git, and an authenticated GitHub CLI with repository
write access. Run the release command from the repository root.

1. Validate the changes on `development` and set `VERSION` there. Stage that
   exact commit with `python scripts/publish-workstation-release.py stage`.
   The command only advances branches that can fast-forward.
2. Dispatch **Workstation installer release** from `stage` with the value from
   `VERSION` and the intended Windows signature status. Download both
   artifacts from the successful run and complete live acceptance on them.
   Record the run ID and the source commit in the private acceptance record.
3. Write public release notes with the requirements, checksum instructions,
   first launch, and upgrade path. State the Authenticode status and include
   both platform guides. For unsigned installers, explain the possible
   SmartScreen warning and managed device restrictions.
4. Publish the accepted run with the command below. Use the same run ID
   recorded during acceptance. The command validates the workflow and commit,
   verifies the artifact checksums, advances `main` and creates the tag in one
   Git transaction. It checks the uploaded draft digests and all three branch
   tips before publishing.

   ~~~text
   python scripts/publish-workstation-release.py publish --run-id RUN_ID --notes-file RELEASE_NOTES.md
   ~~~

5. Use `python scripts/publish-workstation-release.py status` to verify that
   `development`, `stage`, and `main` show the same commit. Download the public
   installers and compare their digests with the files used for acceptance.

Keep `development` and `stage` on the accepted commit until publication is
confirmed. If either branch advances, stage the new candidate and repeat
validation. A retry of the same run can resume a draft with matching assets.
Use fast-forward promotions to carry the tested commit through all three
branches. Keep merge and squash operations within development before staging.

Keep the original assets of previous releases available at their existing
URLs. [NIST Secure Software Development Framework](https://csrc.nist.gov/pubs/sp/800/218/final)
