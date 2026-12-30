from __future__ import annotations

import hashlib
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import types
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "install/linux/cpu/ai-station"
COMPOSE = ROOT / "install/linux/cpu/compose.yaml"


def load_cpu_cli():
    # The target is Linux; this shim only lets the stdlib fixture suite run on
    # a Windows checkout without changing the production CLI's Linux locking.
    if sys.platform == "win32" and "fcntl" not in sys.modules:
        fcntl = types.ModuleType("fcntl")
        fcntl.LOCK_EX = 2
        fcntl.LOCK_NB = 4
        fcntl.flock = lambda handle, flags: None
        sys.modules["fcntl"] = fcntl
    loader = importlib.machinery.SourceFileLoader("ai_station_cpu", str(CLI))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load {CLI}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class LinuxCpuFixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.cpu = load_cpu_cli()
        cls.catalog = json.loads((CLI.parent / "models.json").read_text(encoding="utf-8"))

    def run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(CLI), *args],
            cwd=ROOT,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_plan_is_read_only_and_reports_cpu_layout(self) -> None:
        if sys.platform == "win32":
            self.skipTest("CLI requires Linux fcntl; execute this fixture on the target Linux host")
        with tempfile.TemporaryDirectory() as directory:
            prefix = Path(directory) / "station"
            result = self.run_cli("plan", "--prefix", str(prefix))
            self.assertEqual(result.returncode, 0, result.stderr)
            plan = json.loads(result.stdout)
            self.assertEqual(plan["mode"], "cpu")
            self.assertEqual(plan["directory"], str(prefix.resolve()))
            choice = self.catalog[-1] if plan["available_ram_mib"] >= 5000 else self.catalog[0]
            self.assertEqual(plan["model"], choice["id"])
            self.assertEqual(plan["ports"], {"api": 4000, "webui": 3000, "n8n": 5678, "comfy": 8188, "piper": 18095, "asr": 18096})
            self.assertFalse(prefix.exists(), "plan must not create an installation")

    def test_compose_is_cpu_only_and_loopback_bound(self) -> None:
        compose = COMPOSE.read_text(encoding="utf-8")
        self.assertRegex(compose, r"ghcr\.io/ggml-org/llama\.cpp@sha256:[0-9a-f]{64}")
        self.assertIn('"--n-gpu-layers", "0"', compose)
        self.assertNotIn("gpus:", compose)
        for port in ("API", "WEBUI", "N8N", "COMFY"):
            self.assertIn(f'127.0.0.1:${{STATION_{port}_PORT}}:', compose)
        self.assertNotIn('ports: ["${', compose)
        self.assertIn('CORS_ALLOW_ORIGIN: "http://127.0.0.1:${STATION_WEBUI_PORT};http://localhost:${STATION_WEBUI_PORT}"',
                      compose)

    def test_plan_rejects_invalid_ports_and_unknown_models(self) -> None:
        if sys.platform == "win32":
            self.skipTest("CLI requires Linux fcntl; execute this fixture on the target Linux host")
        with tempfile.TemporaryDirectory() as directory:
            prefix = str(Path(directory) / "station")
            for arguments, expected in (
                (("--api-port", "1023"), "distinct ports between 1024 and 65535"),
                (("--api-port", "0"), "distinct ports between 1024 and 65535"),
                (("--webui-port", "4000"), "distinct ports between 1024 and 65535"),
                (("--model", "not-a-real-model"), "Unknown starter model"),
            ):
                result = self.run_cli("plan", "--prefix", prefix, *arguments)
                self.assertNotEqual(result.returncode, 0, arguments)
                self.assertIn(expected, result.stderr, arguments)
            self.assertFalse(Path(prefix).exists())

    def test_capacity_guard_refuses_when_ram_is_too_low(self) -> None:
        model = self.catalog[0]
        required = self.cpu.model_storage_mib(model) + 1300
        with patch.object(self.cpu, "memory_mib", return_value=100):
            with self.assertRaisesRegex(ValueError, "100 MiB available"):
                self.cpu.guard_memory(required)

    def test_partial_download_is_verified_before_publish(self) -> None:
        contents = b"fixture-weights"
        model = {**self.catalog[0], "size": len(contents),
                 "sha256": hashlib.sha256(contents).hexdigest()}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            models = root / "models"
            models.mkdir()
            target = models / model["filename"]
            partial = target.with_suffix(".gguf.part")
            partial.write_bytes(contents[:4])

            def finish_transfer(command):
                self.assertIn("--continue-at", command)
                self.assertFalse(target.exists())
                partial.write_bytes(contents)

            with patch.object(self.cpu, "run", side_effect=finish_transfer):
                self.cpu.transfer_model(root, model)
            self.assertEqual(target.read_bytes(), contents)
            self.assertFalse(partial.exists())

    def test_settings_persist_and_compose_project_is_isolated(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "station"
            root.mkdir()
            settings = {"model": self.catalog[1]["id"], "tools": ["n8n"], "ports": {"api": 4400, "webui": 3300, "n8n": 5788, "comfy": 8288}}
            (root / "settings.json").write_text(json.dumps(settings), encoding="utf-8")
            args = type("Args", (), {"model": None, "tool": [], "api_port": None, "webui_port": None, "n8n_port": None, "comfy_port": None})()
            saved, model, tools, ports = self.cpu.config(root, args, self.catalog)
            self.assertEqual(saved, settings)
            self.assertEqual(model["id"], self.catalog[1]["id"])
            self.assertEqual(tools, ["n8n"])
            self.assertEqual(ports, {**self.cpu.PORTS, **settings["ports"]})
            auth = {"key": "test-key", "webui": "test-webui"}
            with patch.object(self.cpu.os, "sched_getaffinity", return_value={0, 1, 2, 3}, create=True):
                station = self.cpu.Station(root, model, ports, auth)
            expected = "ai-station-cpu-" + hashlib.sha256(str(root).encode()).hexdigest()[:12]
            self.assertIn(expected, station.command)
            self.assertIn("--project-directory", station.command)
            self.assertIn(str(root), station.command)
            self.assertEqual(station.env["STATION_API_PORT"], "4400")


if __name__ == "__main__":
    unittest.main()
