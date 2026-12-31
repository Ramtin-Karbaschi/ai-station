from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
MODULE_PATH = ROOT / "install/linux/workstation/continue_tool.py"


def load_module():
    spec = importlib.util.spec_from_file_location("continue_tool", MODULE_PATH)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class ContinueToolTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tool = load_module()

    def station(self, directory: str) -> Path:
        root = Path(directory) / "station"
        root.mkdir()
        (root / "settings.json").write_text(json.dumps({"model": "starter", "ports": {"api": 4400}}), encoding="utf-8")
        (root / "credentials.json").write_text(json.dumps({"key": "sk-test"}), encoding="utf-8")
        return root

    def test_config_uses_gateway_alias_and_scoped_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = self.station(directory)
            result = self.tool.configure(root)
            config = Path(result["config"]).read_text(encoding="utf-8")
            self.assertIn("model: ai-station-chat", config)
            self.assertIn("apiBase: http://127.0.0.1:4400/v1", config)
            self.assertIn('apiKey: "sk-test"', config)
            if sys.platform != "win32":
                self.assertEqual(stat.S_IMODE(Path(result["config"]).stat().st_mode), 0o600)
                self.assertEqual(stat.S_IMODE((root / "credentials.json").stat().st_mode), 0o600)
            self.assertTrue(str(root / "vscode-data") in str(self.tool.paths(root)["user_data"]))

    def test_plan_is_read_only_and_pins_extension(self):
        with tempfile.TemporaryDirectory() as directory:
            root = self.station(directory)
            before = set(root.iterdir())
            with patch.object(self.tool.shutil, "which", return_value="/usr/bin/code"):
                result = self.tool.main(["plan", "--prefix", str(root)])
            self.assertEqual(result, 0)
            self.assertEqual(before, set(root.iterdir()))
            self.assertEqual(self.tool.extension_spec(), "Continue.continue@2.1.0")

    def test_install_scopes_extension_and_user_data(self):
        with tempfile.TemporaryDirectory() as directory:
            root = self.station(directory)
            calls = []
            fake_code = root / "fake-code"
            fake_code.touch()
            with patch.object(self.tool.shutil, "which", return_value=str(fake_code)), patch.object(self.tool, "run", side_effect=lambda command, **_: calls.append(command)):
                result = self.tool.install(root, install_vscode=False)
            self.assertTrue(any("--extensions-dir" in call for call in calls))
            self.assertIn(str(root / "vscode-extensions"), " ".join(calls[-1]))
            self.assertEqual(result["extension"], "Continue.continue@2.1.0")


    def test_system_code_skips_portable_download(self):
        with tempfile.TemporaryDirectory() as directory:
            root = self.station(directory)
            executable = root / "system-code"
            executable.touch()
            with patch.object(self.tool, "SYSTEM_CODE", executable), \
                 patch.object(self.tool, "install_vscode_binary") as portable, \
                 patch.object(self.tool, "run") as code:
                result = self.tool.install(root, install_vscode=True)
            portable.assert_not_called()
            self.assertEqual(code.call_args.args[0][0], str(executable))
            self.assertEqual(result["extension"], self.tool.extension_spec())


if __name__ == "__main__":
    unittest.main()
