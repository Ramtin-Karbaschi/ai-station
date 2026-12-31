from __future__ import annotations

from argparse import Namespace
from contextlib import redirect_stdout
import hashlib
import importlib.machinery
import importlib.util
from io import StringIO
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "install/linux/workstation/ai-station"
COMPOSE = ROOT / "install/linux/workstation/compose.yaml"


def load_station_cli():
    # The target is Linux; this shim only lets the stdlib fixture suite run on
    # a Windows checkout without changing the production CLI's Linux locking.
    if sys.platform == "win32" and "fcntl" not in sys.modules:
        fcntl = types.ModuleType("fcntl")
        fcntl.LOCK_EX = 2
        fcntl.LOCK_NB = 4
        fcntl.flock = lambda handle, flags: None
        sys.modules["fcntl"] = fcntl
    sys.path.insert(0, str(CLI.parent))
    loader = importlib.machinery.SourceFileLoader("ai_station_cpu", str(CLI))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load {CLI}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class LinuxWorkstationFixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.cpu = load_station_cli()
        cls.catalog = json.loads((CLI.parent / "models.json").read_text(encoding="utf-8"))

    def run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(CLI), *args],
            cwd=ROOT,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_cli_reports_shared_product_version(self) -> None:
        if sys.platform == "win32":
            self.skipTest("CLI requires Linux fcntl")
        result = self.run_cli("--version")
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = (ROOT / "VERSION").read_text(encoding="ascii").strip()
        self.assertEqual(result.stdout.strip(), f"AI Station {expected}")

    def test_plan_is_read_only_and_reports_cpu_layout(self) -> None:
        if sys.platform == "win32":
            self.skipTest("CLI requires Linux fcntl; execute this fixture on the target Linux host")
        with tempfile.TemporaryDirectory() as directory:
            prefix = Path(directory) / "station"
            result = self.run_cli("plan", "--prefix", str(prefix), "--backend", "cpu")
            self.assertEqual(result.returncode, 0, result.stderr)
            plan = json.loads(result.stdout)
            self.assertEqual(plan["backend"], {"backend": "cpu"})
            self.assertEqual(plan["directory"], str(prefix.resolve()))
            choice = self.cpu.hardware.choose_model(self.catalog, {"backend": "cpu"}, plan["available_ram_mib"], 1)
            self.assertEqual(plan["model"], choice["id"])
            self.assertEqual(plan["ports"], {"api": 4000, "webui": 3000, "n8n": 5678, "comfy": 8188, "piper": 18095, "asr": 18096})
            self.assertFalse(prefix.exists(), "plan must not create an installation")

    def test_compose_is_cpu_only_and_loopback_bound(self) -> None:
        compose = COMPOSE.read_text(encoding="utf-8")
        self.assertRegex(compose, r"ghcr\.io/ggml-org/llama\.cpp@sha256:[0-9a-f]{64}")
        self.assertIn('"--n-gpu-layers", "${STATION_GPU_LAYERS:-0}"', compose)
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
        required = self.cpu.hardware.weights_mib(model) + 1300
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
            expected = "ai-station-" + hashlib.sha256(str(root).encode()).hexdigest()[:12]
            self.assertIn(expected, station.command)
            self.assertIn("--project-directory", station.command)
            self.assertIn(str(root), station.command)
            self.assertEqual(station.env["STATION_API_PORT"], "4400")


    def test_auto_checks_cuda_using_the_same_pinned_image_as_setup(self):
        gpu = "GPU-12345678-4321-1234-1234-000000000001"
        hardware = self.cpu.hardware
        with patch.object(hardware.shutil, "which", return_value="/usr/bin/nvidia-smi"), \
             patch.object(hardware, "query", side_effect=[
                 f"{gpu}, 8120, 8.6\n", '{"nvidia":{}}', "Available devices:\n  CUDA0: NVIDIA test\n"
             ]) as query:
            self.assertEqual(hardware.select("auto", probe=True),
                             {"backend": "cuda", "device": gpu, "free_mib": 8120})
        command = query.call_args.args[0]
        self.assertIn(f"device={gpu}", command)
        self.assertIn(hardware.CUDA_IMAGE, command)
        self.assertNotIn("--privileged", command)
        self.assertEqual(command[command.index("--network") + 1], "none")

    def test_auto_falls_back_when_the_container_cannot_access_cuda(self):
        gpu = "GPU-12345678-4321-1234-1234-000000000001"
        hardware = self.cpu.hardware
        for policy in ("auto", "cuda"):
            with patch.object(hardware.shutil, "which", return_value="/usr/bin/nvidia-smi"), \
                 patch.object(hardware, "query", side_effect=[f"{gpu}, 8120, 8.6\n", '{"nvidia":{}}', ""]):
                if policy == "auto":
                    self.assertEqual(hardware.select(policy, probe=True), {"backend": "cpu"})
                else:
                    with self.assertRaisesRegex(ValueError, "working NVIDIA Docker runtime"):
                        hardware.select(policy, probe=True)

    def test_model_choice_scales_with_available_memory(self):
        hardware = self.cpu.hardware
        weak = hardware.choose_model(self.catalog, hardware.CPU, 2500, 1)
        strong = hardware.choose_model(self.catalog, {"backend": "cuda", "free_mib": 24 * 1024}, 40 * 1024, 3)
        self.assertEqual(weak["id"], self.catalog[0]["id"])
        self.assertEqual(strong["id"], self.catalog[-1]["id"])
        self.assertLess(hardware.gpu_need(strong, 3), 24 * 1024)

    def test_legacy_install_retains_its_project_with_a_cuda_backend(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / ".ai-station-cpu").touch()
            device = "GPU-12345678-4321-1234-1234-000000000001"
            auth = {"key": "fixture-key", "webui": "fixture-webui"}
            with patch.object(self.cpu.os, "sched_getaffinity", return_value={0}, create=True):
                cpu = self.cpu.Station(root, self.catalog[0], self.cpu.PORTS, auth)
                cuda = self.cpu.Station(root, self.catalog[0], self.cpu.PORTS, auth,
                                        compute={"backend": "cuda", "device": device})
            self.assertEqual(cpu.command, cuda.command)
            self.assertTrue(cuda.command[cuda.command.index("--project-name") + 1].startswith("ai-station-cpu-"))
            with patch.object(self.cpu, "run") as compose:
                cuda.compose("config", "--quiet")
            self.assertIn(str(root / "compose.cuda.yaml"), compose.call_args.args[0])
            self.assertEqual(compose.call_args.kwargs["env"]["STATION_GPU_LAYERS"], "999")


    def test_remote_docker_is_rejected_before_provisioning(self):
        with patch.dict(self.cpu.os.environ, {"DOCKER_CONTEXT": "remote-fixture"}), \
             patch.object(self.cpu, "run", return_value="ssh://host.example"):
            with self.assertRaisesRegex(ValueError, "local Docker socket"):
                self.cpu.require_local_docker()


    def test_retry_keeps_requested_tools_and_only_marks_completed_tools_installed(self):
        cli = self.cpu
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = self.catalog[0]["id"]
            args = Namespace(action="install", prefix=root, backend=None, model=model,
                             chat_slots=None, tool=["berd", "n8n"])
            station = Mock()
            station.model_ram = 440
            station.active.return_value = set()
            station.managed_images.return_value = {}
            station.install_tool.side_effect = [False, RuntimeError("download interrupted")]
            with patch.multiple(cli, Station=Mock(return_value=station), run=Mock(),
                                guard_memory=Mock(), transfer_model=Mock(), require_local_docker=Mock()), \
                 patch.object(cli.hardware, "select", return_value=cli.hardware.CPU):
                with self.assertRaisesRegex(RuntimeError, "download interrupted"):
                    cli.execute(args)
                interrupted = cli.settings_at(root)
                self.assertEqual(interrupted["tools"], [])
                self.assertEqual(interrupted["requested_tools"], ["berd", "n8n"])
                args.tool = []
                station.install_tool.side_effect = [False, True]
                cli.execute(args)
            recovered = cli.settings_at(root)
            self.assertEqual(recovered["requested_tools"], ["berd", "n8n"])
            self.assertEqual(recovered["tools"], ["n8n"])

            # The installed command can read its guide without Docker or the source tree.
            output = StringIO()
            args.action = "guide"
            with patch.object(cli, "SOURCE", root), redirect_stdout(output):
                cli.execute(args)
            self.assertIn("## Read the guide offline", output.getvalue())
            self.assertIn("## Retry, upgrade, and troubleshoot", output.getvalue())

    def test_upgrade_restores_version_profile_files_and_running_services(self):
        cli = self.cpu
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in cli.FILES:
                shutil.copy2(cli.SOURCE / name, root / name)
            shutil.copy2(cli.port_contract_file(), root / cli.PORT_CONTRACT_NAME)
            (root / "VERSION").write_text("0.1.0\\n", encoding="ascii")
            (root / "WORKSTATION_GUIDE.md").write_text("previous help\\n", encoding="utf-8")
            saved = {"model": self.catalog[0]["id"], "tools": ["open-webui"], "ports": cli.PORTS,
                     "chat_slots": 1, "compute": cli.hardware.CPU}
            cli.record(root / "settings.json", saved)
            cli.record(root / "credentials.json", {"key": "fixture", "webui": "fixture"})
            config = root / "vscode-home/.continue/config.yaml"
            config.parent.mkdir(parents=True)
            config.write_text("previous client configuration", encoding="utf-8")
            before = {name: (root / name).read_bytes() for name in cli.managed_upgrade_files(root)
                      if (root / name).is_file()}
            station = Mock()
            station.model_ram = 440
            station.active.return_value = {"llama", "litellm", "open-webui"}
            station.env = {"STATION_COMFY_IMAGE": "fixture-comfyui:cpu", "STATION_PIPER_IMAGE": "fixture-piper:cpu"}
            station.managed_images.return_value = {"fixture-comfyui:cpu": "sha256:" + "a" * 64}
            def fail_tool_install(tool):
                config.write_text("candidate client configuration", encoding="utf-8")
                raise ValueError("Injected provisioning failure after Core starts")

            station.install_tool.side_effect = fail_tool_install
            args = Namespace(action="install", prefix=root, backend=None, model=None,
                             chat_slots=None, tool=["n8n"])
            run = Mock()
            with patch.multiple(cli, Station=Mock(return_value=station), run=run,
                                guard_memory=Mock(), transfer_model=Mock(), require_local_docker=Mock()):
                with self.assertRaisesRegex(ValueError, "Injected provisioning failure"):
                    cli.execute(args)
            station.start.assert_called_once_with(cli.CORE, reconcile=True)
            station.restore_services.assert_called_once_with(["litellm", "llama", "open-webui"])
            run.assert_any_call(["docker", "image", "tag", "sha256:" + "a" * 64, "fixture-comfyui:cpu"])
            self.assertEqual({name: (root / name).read_bytes() for name in before}, before)
            self.assertFalse((root / cli.UPGRADE_JOURNAL).exists())

    def test_upgrade_recovery_rejects_invalid_image_before_restoring_files(self):
        cli = self.cpu
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in cli.FILES:
                shutil.copy2(cli.SOURCE / name, root / name)
            shutil.copy2(cli.port_contract_file(), root / cli.PORT_CONTRACT_NAME)
            (root / "VERSION").write_text("0.1.0\n", encoding="ascii")
            (root / "WORKSTATION_GUIDE.md").write_text("previous help\n", encoding="utf-8")
            saved = {"model": self.catalog[0]["id"], "tools": [], "ports": cli.PORTS,
                     "chat_slots": 1, "compute": cli.hardware.CPU}
            cli.record(root / "settings.json", saved)
            cli.record(root / "credentials.json", {"key": "fixture", "webui": "fixture"})
            with patch.object(cli.os, "sched_getaffinity", return_value={0}, create=True):
                station = cli.Station(root, self.catalog[0], cli.PORTS,
                                      {"key": "fixture", "webui": "fixture"})
            journal = cli.save_upgrade(root, station, set())
            cli.record(journal / "rollback.json", {"services": [], "images": {"bad": "not-a-digest"}})
            candidate = root / "compose.yaml"
            candidate.write_text("candidate", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "invalid managed images"):
                cli.recover_upgrade(root, journal)
            self.assertEqual(candidate.read_text(encoding="utf-8"), "candidate")
            self.assertTrue(journal.exists())

            image = "sha256:" + "a" * 64
            cli.record(journal / "rollback.json", {
                "services": [], "images": {station.env["STATION_COMFY_IMAGE"]: image},
            })
            with patch.object(cli.os, "sched_getaffinity", return_value={0}, create=True), \
                    patch.object(cli, "run", side_effect=RuntimeError("missing image")) as docker:
                with self.assertRaisesRegex(RuntimeError, "missing image"):
                    cli.recover_upgrade(root, journal)
                docker.assert_called_once_with(["docker", "image", "inspect", "--format", "{{.Id}}", image], capture=True)
            self.assertEqual(candidate.read_text(encoding="utf-8"), "candidate")
            self.assertTrue(journal.exists())

    def test_repair_reconciles_running_core_without_requiring_new_free_memory(self):
        cli = self.cpu
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch.object(cli.os, "sched_getaffinity", return_value={0}, create=True):
                station = cli.Station(root, self.catalog[0], cli.PORTS,
                                      {"key": "fixture-key", "webui": "fixture-webui"})
            with patch.object(station, "active", return_value=set(cli.CORE)), \
                 patch.object(station, "compose") as compose, patch.object(station, "ready") as ready, \
                 patch.object(cli, "guard_memory") as guard:
                station.start(cli.CORE, reconcile=True)
                compose.assert_called_once_with("up", "-d", "--no-build", *cli.CORE)
                guard.assert_not_called()
                ready.assert_called_once_with(cli.CORE)


if __name__ == "__main__":
    unittest.main()
