#!/usr/bin/env python3
from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CMD = ROOT / "AI Station/AI Station Manager.cmd"
MANAGER = ROOT / "AI Station/AI Station Manager.ps1"
LAUNCHER = ROOT / "AI Station/AI Station.ps1"


class WindowsManagerContractTests(unittest.TestCase):
    def test_cmd_is_only_a_compatibility_launcher(self) -> None:
        text = CMD.read_text(encoding="utf-8")
        self.assertLess(len(text.splitlines()), 10)
        self.assertIn("wsl.localhost", text)
        self.assertIn(r"\opt\ai-station\AI Station\AI Station Manager.ps1", text)
        self.assertNotIn("%~dp0", text)

    def test_manager_defines_safe_id_helper(self) -> None:
        text = MANAGER.read_text(encoding="utf-8")
        self.assertIn("function Read-SafeId", text)
        self.assertIn("function Read-SafeRepo", text)

    def test_quick_start_calls_ai_directly(self) -> None:
        text = LAUNCHER.read_text(encoding="utf-8")
        self.assertIn("$AiPath start", text)
        self.assertNotIn("bash -lc", text)
        self.assertIn("38. Reset Open WebUI password", text)

    def test_installer_writes_desktop_trampolines(self) -> None:
        installer = (
            ROOT / "install/windows/Install-AIStation.ps1"
        ).read_text(encoding="utf-8")
        self.assertIn(r"Desktop\AI Station\AI Station.cmd", installer)
        self.assertIn(
            r"opt\ai-station\AI Station\AI Station Manager.ps1", installer
        )
        self.assertIn("Remove-Item", installer)
        self.assertIn("never\n# duplicate the control panel", installer.replace("\r\n", "\n"))

    def test_desktop_manager_ps1_is_documented_as_trampoline(self) -> None:
        installer = (
            ROOT / "install/windows/Install-AIStation.ps1"
        ).read_text(encoding="utf-8")
        self.assertIn("$Canonical =", installer)
        self.assertIn("AI Station Manager.ps1", installer)
        self.assertIn("& `$Canonical @args", installer)
        self.assertNotIn("function Show-Menu", installer)

    def test_bootstrappers_preserve_existing_non_git_clone_targets(self) -> None:
        linux = (ROOT / "install/linux/install-ai-station.sh").read_text(encoding="utf-8")
        windows = (ROOT / "install/windows/Install-AIStation.ps1").read_text(encoding="utf-8")
        for text in (linux, windows):
            self.assertIn('if [[ -L "$CLONE_DIR" ]]', text)
            self.assertIn('if [[ -L "$CLONE_DIR/.git" ]]', text)
            self.assertIn('if [[ -e "$CLONE_DIR" ]]', text)
            self.assertIn("clone target exists but is not a Git repository", text)
            self.assertNotIn('rm -rf "$CLONE_DIR"', text)
            self.assertIn('remote get-url origin', text)
            self.assertIn('refs/heads/$BRANCH', text)
            self.assertIn('refs/tags/$BRANCH', text)
        self.assertIn('BRANCH="${AI_STATION_BRANCH:-main}"', windows)
        self.assertIn('git clone --branch "$BRANCH" -- "$REPO_URL" "$CLONE_DIR"', windows)

    def test_cmd_files_honor_wsl_distro_override(self) -> None:
        for path in (
            ROOT / "AI Station/AI Station.cmd",
            ROOT / "AI Station/AI Station Manager.cmd",
        ):
            text = path.read_text(encoding="utf-8")
            self.assertIn("AI_STATION_WSL_DISTRO", text)
            self.assertIn("Ubuntu", text)

    def test_manager_menu_does_not_label_comfyui_experimental(self) -> None:
        text = MANAGER.read_text(encoding="utf-8")
        self.assertIn("Media studio (ComfyUI)", text)
        self.assertNotIn("experimental ComfyUI", text)

    def test_start_banner_lists_always_on_and_on_demand_urls(self) -> None:
        start = (ROOT / "scripts/ai").read_text(encoding="utf-8")
        self.assertIn("ai_print_service_directory", start)
        for needle in (
            "http://127.0.0.1:3000",
            "http://127.0.0.1:4000/v1",
            "http://127.0.0.1:4000/ui",
            "http://127.0.0.1:8889",
            "http://127.0.0.1:9998",
            "http://127.0.0.1:8090/v1",
            "http://127.0.0.1:8091/v1",
            "http://127.0.0.1:8092/v1",
            "http://127.0.0.1:8188",
            "http://127.0.0.1:5678",
            "http://127.0.0.1:4174/",
            "http://127.0.0.1:4096",
            "Run ai models list to see registered public model IDs",
        ):
            self.assertIn(needle, start)

    def test_installer_starts_via_ai_not_raw_compose_up(self) -> None:
        installer = (ROOT / "scripts/install.sh").read_text(encoding="utf-8")
        self.assertIn("./scripts/install-systemd.sh", installer)
        self.assertIn("./scripts/ai start", installer)
        self.assertNotIn("docker compose up -d --remove-orphans", installer)

    def test_admin_alias_is_gone(self) -> None:
        self.assertFalse((ROOT / "AI Station/AI Station Admin.cmd").exists())

    def test_start_retries_compose_port_proxy_failures(self) -> None:
        common = (ROOT / "scripts/lib/ai-common.sh").read_text(encoding="utf-8")
        start = (ROOT / "scripts/ai").read_text(encoding="utf-8")
        self.assertIn("ai_retry_compose()", common)
        self.assertIn("/forwards/expose", common)
        self.assertIn('ai_retry_compose up -d postgres redis searxng tika embedder', start)
        self.assertIn("filter status=created", common)

    def test_manager_uses_direct_argument_passing_not_shell_strings(self) -> None:
        text = MANAGER.read_text(encoding="utf-8")
        self.assertIn("$AiPath @AiArgs", text)
        self.assertNotIn("bash -lc", text)
        self.assertIn("Read-SafeId", text)
        self.assertIn("^[A-Za-z0-9]", text)

    def test_manager_exposes_engineering_and_model_paths(self) -> None:
        text = MANAGER.read_text(encoding="utf-8")
        for needle in (
            '@("test")',
            '@("models", "catalog")',
            '@("models", "install", $modelId)',
            '@("models", "add", "--id", $modelId, "--repo", $repo, "--filename", $filename, "--role", $role, "--revision", $revision)',
            '@("models", "remove", $modelId)',
            '@("models", "restore", $modelId, "--confirm")',
            "http://127.0.0.1:4000/ui",
            "Read-SafeRepo",
            "http://127.0.0.1:8188",
            '@("provider", "start", "comfyui-media-experimental")',
            '@("graphify", "view")',
            '@("output", "set", "media", $folder)',
            "http://127.0.0.1:4174",
            '@("n8n", "start")',
            "http://127.0.0.1:5678",
        ):
            self.assertIn(needle, text)

    def test_manager_menu_choices_are_unique(self) -> None:
        import re

        text = MANAGER.read_text(encoding="utf-8")
        choices = re.findall(r'^\s*"(\d+)"\s*\{', text, flags=re.MULTILINE)
        self.assertEqual(len(choices), len(set(choices)))
        numeric = sorted(int(item) for item in choices)
        self.assertEqual(numeric, list(range(numeric[0], numeric[-1] + 1)))
        self.assertIn('if (Invoke-AIStation @("opencode", "doctor"))', text)

    def test_launcher_contains_no_personal_email(self) -> None:
        text = LAUNCHER.read_text(encoding="utf-8")
        self.assertNotIn("@gmail.com", text)
        self.assertIn("local Open WebUI account", text)

    def test_control_center_cancel_does_not_use_optional_defaults(self) -> None:
        manager = MANAGER.read_text(encoding="utf-8")
        control_center = (
            ROOT / "AI Station/AI Station Control Center.ps1"
        ).read_text(encoding="utf-8")
        self.assertEqual(manager.count("OperationCanceledException"), 1)
        self.assertEqual(control_center.count("OperationCanceledException"), 2)
        self.assertIn("} catch [System.OperationCanceledException] {", manager)
        self.assertIn(
            '$models = (Read-Host "Models CSV [station default]").Trim()',
            manager,
        )
        self.assertIn("return $input.Text", control_center)
        self.assertNotIn("return ''", control_center)


if __name__ == "__main__":
    unittest.main(verbosity=2)
