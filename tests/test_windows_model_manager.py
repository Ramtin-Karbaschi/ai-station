import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "install/windows/Manage-AIStationModels.ps1"
CATALOG = ROOT / "install/windows/native/models.json"


class WindowsModelManagerTests(unittest.TestCase):
    def test_catalog_has_pinned_integrity_metadata(self):
        models = json.loads(CATALOG.read_text(encoding="utf-8"))
        self.assertGreaterEqual(len(models), 3)
        for model in models:
            self.assertRegex(model["revision"], r"^[0-9a-f]{40}$")
            self.assertRegex(model["sha256"], r"^[0-9a-f]{64}$")
            self.assertGreater(model["size"], 0)
            self.assertIn("/", model["source"])

    @unittest.skipUnless(sys.platform == "win32", "requires the native Windows model manager")
    def test_list_and_plan_are_json_and_do_not_download(self):
        with tempfile.TemporaryDirectory(prefix="AI Station Model Plan ") as directory:
            root = Path(directory)
            command = ["pwsh", "-NoProfile", "-File", str(SCRIPT), "-InstallRoot", str(root)]
            listed = subprocess.run(
                [*command, "-Action", "List"], check=True, capture_output=True, text=True,
            )
            payload = json.loads(listed.stdout)
            self.assertTrue(payload["ok"])
            model_id = payload["models"][0]["id"]
            planned = subprocess.run(
                [*command, "-Action", "Plan", "-ModelId", model_id],
                check=True, capture_output=True, text=True,
            )
            plan = json.loads(planned.stdout)
            self.assertTrue(plan["ok"])
            self.assertIn(f"/resolve/{plan['revision']}/", plan["url"])
            self.assertFalse(Path(plan["path"]).exists())


if __name__ == "__main__":
    unittest.main()
