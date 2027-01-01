#!/usr/bin/env python3
from __future__ import annotations

import os
import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]

VENDOR_EDITOR_REFERENCE = re.compile(
    r"\bcursor(?:\.(?:com|sh|exe)|-(?:agent|cli))\b"
    r"|(?<![\w$.])\bCursor\s+(?:AI|IDE|editor)\b"
    r"|^\s*(?:exec\s+|&\s+)?(?-i:cursor)(?=[ \t]*(?:$|[-./~'\"]))",
    re.IGNORECASE,
)


class QualityGateContractTests(unittest.TestCase):
    def test_canonical_runner_is_wired_everywhere(self) -> None:
        runner = (ROOT / "scripts/test.sh").read_text(encoding="utf-8")
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        cli = (ROOT / "scripts/ai").read_text(encoding="utf-8")
        release = (ROOT / "scripts/release-audit.sh").read_text(encoding="utf-8")

        self.assertIn("unittest discover", runner)
        self.assertIn(".venvs/gateway/bin/python", runner)
        self.assertIn("test:\n\t./scripts/ai test", makefile)
        self.assertIn("check:", makefile)
        self.assertIn("test) cmd_test", cli)
        self.assertIn("scripts/test.sh", release)
        lock = (ROOT / "scripts/verify-image-lock.sh").read_text(encoding="utf-8")
        self.assertIn("--require-local", lock)
        self.assertIn("AI_STATION_IMAGE_LOCK_REQUIRE_LOCAL", lock)
        installer = (ROOT / "scripts/install.sh").read_text(encoding="utf-8")
        self.assertIn("verify-image-lock.sh --require-local", installer)
        self.assertIn(
            'export AI_STATION_PROJECT_DIR="${AI_STATION_PROJECT_DIR:-$ROOT}"',
            runner,
        )

    def test_private_planning_docs_are_ignored_and_rejected_when_tracked(self) -> None:
        import subprocess

        private_paths = (
            "docs/PRODUCT.md",
            "docs/ROADMAP.md",
            "docs/PROJECT_STATE.md",
            "docs/LOCAL_CONTENT_STUDIO_GROUNDED_ACCURACY_SPEC.md",
            "docs/DEVELOPMENT_PLAN.md",
            "docs/research/AI_STATION_DEVELOPMENT_PLAN.md",
            "docs/DECISIONS.md",
            "docs/research/",
            "docs/superpowers/",
            "config/registry/projects.yaml",
        )
        release_audit = (ROOT / "scripts/release-audit.sh").read_text(
            encoding="utf-8"
        )

        for relative in private_paths:
            with self.subTest(path=relative):
                result = subprocess.run(
                    ["git", "check-ignore", "--quiet", "--no-index", relative],
                    cwd=ROOT,
                    check=False,
                )
                self.assertEqual(result.returncode, 0, relative)
                self.assertIn(f'"{relative}"', release_audit)
                result = subprocess.run(
                    ["git", "ls-files", "--error-unmatch", "--", relative],
                    cwd=ROOT,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                )
                self.assertNotEqual(result.returncode, 0, relative)

        self.assertIn("git -c safe.directory=", release_audit)
        self.assertIn("ls-files --error-unmatch", release_audit)

    def test_install_preserves_local_project_registration(self) -> None:
        import yaml

        installer = (ROOT / "scripts/install.sh").read_text(encoding="utf-8")
        template = ROOT / "config/registry/projects.example.yaml"
        registry = yaml.safe_load(template.read_text(encoding="utf-8"))
        self.assertEqual(registry["projects"], [])
        self.assertIn("--exclude='/config/registry/projects.yaml'", installer)
        self.assertIn("--exclude='/projects/*.env'", installer)
        self.assertIn('if [[ ! -e config/registry/projects.yaml ]]; then', installer)

    @unittest.skipIf(os.name == "nt", "requires POSIX shell utilities")
    def test_runner_resolves_unqualified_python_command_names(self) -> None:
        import shutil
        import subprocess
        import tempfile

        runner = ROOT / "scripts/test.sh"
        real = shutil.which("python3") or shutil.which("python")
        self.assertIsNotNone(real, "need python3 or python on PATH")
        names = [name for name in ("python3", "python") if shutil.which(name)]
        for name in names:
            result = subprocess.run(
                [str(runner), "--print-python"],
                check=True,
                capture_output=True,
                text=True,
                env={**os.environ, "AI_STATION_TEST_PYTHON": name},
            )
            printed = result.stdout.strip()
            self.assertTrue(os.access(printed, os.X_OK), printed)
            self.assertTrue(Path(printed).is_file(), printed)

        with tempfile.TemporaryDirectory() as directory:
            shim = Path(directory) / "python"
            shim.symlink_to(real)
            env = os.environ.copy()
            env["PATH"] = directory + os.pathsep + env.get("PATH", "")
            env["AI_STATION_TEST_PYTHON"] = "python"
            result = subprocess.run(
                [str(runner), "--print-python"],
                check=True,
                capture_output=True,
                text=True,
                env=env,
            )
            printed = Path(result.stdout.strip())
            self.assertTrue(printed.is_file())
            self.assertTrue(os.access(printed, os.X_OK))

    def test_operator_scripts_are_executable(self) -> None:
        for relative in (
            "scripts/test.sh",
            "scripts/model_manager.py",
            "scripts/install-opencode-wsl.sh",
            "scripts/ensure-wsl-idle-timeout.sh",
            "scripts/verify-startup-stability.sh",
            "scripts/uninstall-comfyui-experimental.sh",
            "scripts/comfyui-media-smoke.sh",
            "scripts/live-ops-smoke.sh",
            "scripts/operator_output.py",
            "scripts/graphify_view.py",
        ):
            path = ROOT / relative
            self.assertTrue(path.is_file(), relative)
            self.assertTrue(os.access(path, os.X_OK), relative)

    def test_live_default_is_llama_cpp_not_an_internal_gateway(self) -> None:
        runner = (ROOT / "scripts/test.sh").read_text(encoding="utf-8")
        self.assertIn("http://127.0.0.1:8082/v1", runner)
        self.assertNotIn("http://127.0.0.1:8083/v1", runner)

    def test_application_endpoint_remains_litellm(self) -> None:
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        cli = (ROOT / "scripts/ai").read_text(encoding="utf-8")
        for text in (readme, cli):
            self.assertIn("http://127.0.0.1:4000/v1", text)

    def test_live_adr_index_excludes_superseded_compaction_note(self) -> None:
        index = (ROOT / "docs/adr/README.md").read_text(encoding="utf-8")
        self.assertIn("ADR-009", index)
        self.assertIn("ADR-013", index)
        self.assertFalse(
            (ROOT / "docs/adr/ADR-010-opencode-compaction-task-loss-fix.md").exists()
        )

    def test_only_approved_github_workflows_are_tracked(self) -> None:
        import subprocess

        approved = {
            ".github/workflows/development-workstation.yml",
            ".github/workflows/website.yml",
            ".github/workflows/windows-release.yml",
        }
        tracked = subprocess.check_output(
            ["git", "ls-files", ".github"], cwd=ROOT, text=True
        ).splitlines()
        self.assertEqual(set(tracked), approved)
        gitignore = (ROOT / ".gitignore").read_text(encoding="utf-8")
        exceptions = {
            line[1:].lstrip("/")
            for line in gitignore.splitlines()
            if line.startswith("!") and line[1:].lstrip("/").startswith(".github/")
        }
        self.assertEqual(exceptions, approved | {".github/", ".github/workflows/"})

    def test_vendor_reference_pattern_distinguishes_normal_cursor_names(self) -> None:
        for normal in ("$button.Cursor = 'Hand'", "Cursor = Cursors.Hand;", "cursor = row[0]", "$nextCursor", "'cursor='", "Search cursor is too long."):
            self.assertIsNone(VENDOR_EDITOR_REFERENCE.search(normal), normal)
        for vendor in ("https://cursor.com/download", "Cursor editor", "exec cursor .", "cursor-agent chat"):
            self.assertIsNotNone(VENDOR_EDITOR_REFERENCE.search(vendor), vendor)

    def test_tracked_files_do_not_name_vendor_editor(self) -> None:
        import subprocess

        listed = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT)
        for raw in filter(None, listed.split(b"\0")):
            relative = raw.decode("utf-8")
            path = ROOT / relative
            if relative == ".gitignore" or path == Path(__file__).resolve() or not path.is_file():
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            for line_number, line in enumerate(text.splitlines(), start=1):
                self.assertIsNone(VENDOR_EDITOR_REFERENCE.search(line), f"{relative}:{line_number}")

    def test_python_helpers_derive_the_project_root(self) -> None:
        helpers = (
            "catalog_review.py",
            "lora.py",
            "restore_dry_run.py",
            "retention.py",
            "roi.py",
            "sso.py",
            "station_alerts.py",
            "voice.py",
            "litellm_keys.py",
        )
        install_root = "/opt" + "/ai-station"
        for name in helpers:
            text = (ROOT / "scripts" / "lib" / name).read_text(encoding="utf-8")
            self.assertNotIn(install_root, text, name)
            self.assertIn("Path(__file__).resolve().parents[2]", text, name)

    def test_backup_uses_live_postgres_identity_and_atomic_publish(self) -> None:
        backup = (ROOT / "scripts" / "backup.sh").read_text(encoding="utf-8")
        self.assertIn("compose-ai-station.sh", backup)
        self.assertIn('pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB"', backup)
        self.assertNotIn("pg_dump -U ai_station -d ai_station", backup)
        self.assertIn("mktemp -d", backup)
        self.assertIn('mv -nT -- "$WORK_DIR" "$BACKUP_DIR"', backup)


if __name__ == "__main__":
    unittest.main(verbosity=2)
