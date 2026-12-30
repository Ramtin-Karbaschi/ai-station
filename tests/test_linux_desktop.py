from pathlib import Path
import importlib.util
import json
import tempfile
import unittest
from unittest.mock import patch

PATH = Path(__file__).resolve().parents[1] / "install/linux/workstation/desktop.py"
spec = importlib.util.spec_from_file_location("linux_desktop", PATH)
desktop = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desktop)


class LinuxDesktopContractTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def test_berd_repairs_gateway_url_without_saving_secret_in_provider(self):
        (self.root / "settings.json").write_text('{"ports":{"api":4400}}')
        desktop.json_write(self.root / "credentials.json", {"key": "sk-fixture"})
        package = desktop.package_directory(self.root, "berd")
        runtime = package / "usr/lib/Berd/runtime-config.json"
        desktop.json_write(runtime, {"schemaVersion": 1})
        desktop.configure_berd(self.root, package)
        provider = self.root / ("desktop/berd-goose/config/custom_providers/"
                                + desktop.PROVIDER_ID + ".json")
        text = provider.read_text()
        configuration = json.loads(text)
        self.assertNotIn("sk-fixture", text)
        self.assertEqual(configuration["base_url"], "http://127.0.0.1:4400/v1")
        self.assertEqual(configuration["models"][0]["name"], desktop.MODEL_ALIAS)
        self.assertEqual(json.loads(runtime.read_text())["goose"]["defaultModelId"],
                         desktop.MODEL_ALIAS)

    def test_tether_keeps_other_connections_when_port_changes(self):
        settings = self.root / "settings.json"
        settings.write_text('{"ports":{"webui":3000}}')
        _, profile = desktop.configure_tether(self.root)
        path = profile / "data/config.json"
        state = json.loads(path.read_text())
        other = {"id": "09f48bdf-33f8-4423-8103-e9108abc8618",
                 "name": "Other", "url": "https://example.test"}
        state["connections"].append(other)
        state["selected"] = other["id"]
        desktop.json_write(path, state)
        settings.write_text('{"ports":{"webui":4401}}')
        desktop.configure_tether(self.root)
        result = json.loads(path.read_text())
        self.assertEqual(result["connections"][0]["url"], "http://127.0.0.1:4401")
        self.assertEqual(result["connections"][1], other)
        self.assertEqual(result["selected"], other["id"])


    def test_tether_launch_uses_system_package_without_portable_copy(self):
        (self.root / "settings.json").write_text('{"ports":{"webui":4401}}')
        executable = self.root / "system" / "tether"
        executable.parent.mkdir()
        executable.touch()
        with patch.object(desktop, "SYSTEM_TETHER", executable), \
             patch.object(desktop, "system_tether_available", return_value=True), \
             patch.object(desktop.platform, "machine", return_value="x86_64"), \
             patch.dict(desktop.os.environ, {"DISPLAY": ":0"}), \
             patch.object(desktop.subprocess, "Popen") as start:
            start.return_value.wait.return_value = 0
            desktop.launch(self.root, "tether")
        arguments = start.call_args.args[0]
        self.assertEqual(arguments[0], str(executable))
        self.assertIn("desktop", arguments[1])
        self.assertFalse(desktop.package_directory(self.root, "tether").exists())


    @unittest.skipUnless(desktop.os.name == "posix", "requires POSIX file modes")
    def test_tether_blocks_writable_system_package(self):
        executable = self.root / "tether"
        executable.touch(mode=0o755)
        content = self.root / "app.asar"
        content.touch()
        content.chmod(0o666)
        with patch.object(desktop, "SYSTEM_TETHER", executable):
            with self.assertRaisesRegex(ValueError, "writable by other users"):
                desktop.system_tether_available()
            content.chmod(0o644)
            self.assertTrue(desktop.system_tether_available())


    def test_incompatible_berd_install_never_downloads(self):
        with patch.object(desktop.platform, "machine", return_value="x86_64"), \
             patch.object(desktop, "supports_berd", return_value=False), \
             patch.object(desktop.subprocess, "run") as process:
            desktop.install(self.root, "berd")
            with self.assertRaisesRegex(ValueError, "requires AVX2"):
                desktop.launch(self.root, "berd")
        process.assert_not_called()
        self.assertEqual(list(self.root.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
