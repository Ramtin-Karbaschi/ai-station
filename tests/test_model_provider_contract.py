from __future__ import annotations

import copy
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import sys
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "lib"))
import model_provider_contract as contract


class ModelProviderContractTests(unittest.TestCase):
    def test_qwen4_profile_keeps_the_native_context_and_complete_pack(self) -> None:
        sources = contract.load_sources(ROOT)
        registry_model = sources["registry"]["models"]["local-qwen4"]
        provider = sources["providers"]["providers"]["llama-cpp-qwen4"]
        command = next(
            document["services"]["llm-qwen4"]["command"]
            for document in sources["compose"]
            if "llm-qwen4" in document.get("services", {})
        )
        self.assertEqual(int(command[command.index("-c") + 1]), 1_048_576)
        self.assertEqual(registry_model["context_size"], 1_048_576)
        self.assertEqual(provider["default_context"], 1_048_576)
        self.assertEqual(provider["max_context"], 1_048_576)
        pack_files = {
            entry["filename"]
            for entry in sources["manifest"]["models"]
            if "qwen4-candidate" in entry["profiles"]
        }
        self.assertEqual(pack_files, {
            "Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf",
            "Qwen4-35B-A3B-Q4_K_M-00002-of-00003.gguf",
            "Qwen4-35B-A3B-Q4_K_M-00003-of-00003.gguf",
            "mmproj-Qwen4-35B-A3B-Q8_0.gguf",
        })

    def test_core_manifest_covers_default_start_routes_without_model_downloads(self) -> None:
        sources = contract.load_sources(ROOT)
        manifest = sources["manifest"]
        registry = sources["registry"]["models"]
        expected = {
            registry[name]["manifest_id"]
            for name in ("local-general", "local-embedding", "local-reranker")
        }

        general_mmproj = registry["local-general"]["mmproj"]
        projector = next(
            item
            for item in manifest["models"]
            if item["destination"] == f"models/{general_mmproj}"
        )
        expected.add(projector["id"])
        expected.update(
            item["id"] for item in manifest["models"] if "qwen4-candidate" in item["profiles"]
        )

        asr_provider = sources["providers"]["providers"]["llama-cpp-asr"]
        self.assertIn("speech_to_text", asr_provider["capabilities"])
        expected.update(
            item["id"]
            for item in manifest["models"]
            if item["role"] in {"speech_to_text", "speech_to_text_mmproj"}
        )

        core = {item["id"] for item in manifest["models"] if "core" in item["profiles"]}
        all_models = {item["id"] for item in manifest["models"] if "all" in item["profiles"]}
        required = {
            item["id"]
            for item in manifest["models"]
            if item.get("required_for_runtime") is True
        }

        self.assertEqual(core, expected)
        self.assertTrue(core <= all_models)
        self.assertTrue(core <= required)
        self.assertEqual(
            sum(item["size_bytes"] for item in manifest["models"] if item["id"] in core),
            61_407_328_800,
        )

    def test_matrix_is_clean_and_preserves_intentional_aliases(self) -> None:
        sources = contract.load_sources(ROOT)
        self.assertEqual(contract.validate(sources), [])
        rows = {row.catalog_id: row for row in contract.build_matrix(sources)}
        self.assertIn("local-general", rows["general-qwen38-27b"].source_aliases)
        self.assertIn("ai-station-general", rows["general-qwen38-27b"].source_aliases)
        self.assertEqual(rows["vision-qwen38-27b"].physical_model, "qwen38/qwen3.8-27b-ud-q4_k_m.gguf")
        self.assertEqual(rows["vision-qwen38-27b"].mmproj, "qwen38/mmproj-f16.gguf")
        self.assertEqual(rows["vision-qwen38-27b"].logical_backend, "ai-station-vision")
        projections = contract.compatibility_projections(sources)
        self.assertIn("local-ornith", {item["alias"] for item in projections})

    def test_intentional_catalog_mutation_is_detected(self) -> None:
        sources = contract.load_sources(ROOT)
        mutated = copy.deepcopy(sources)
        mutated["catalog"]["models"][0]["public_model_id"] = "mutated-public-id"
        errors = contract.validate(mutated)
        self.assertTrue(any("missing LiteLLM route mutated-public-id" in error for error in errors))

    def test_compose_alias_mutation_is_detected(self) -> None:
        sources = contract.load_sources(ROOT)
        mutated = copy.deepcopy(sources)
        for document in mutated["compose"]:
            service = (document.get("services") or {}).get("llm-general")
            if service and service.get("command"):
                command = list(service["command"])
                command[command.index("--alias") + 1] = "mutated-backend"
                service["command"] = command
        errors = contract.validate(mutated)
        self.assertTrue(any("Compose --alias contradicts backend_model" in error for error in errors))

    def test_litellm_mode_mutation_is_detected(self) -> None:
        sources = contract.load_sources(ROOT)
        mutated = copy.deepcopy(sources)
        mutated["litellm"]["model_list"][0]["model_info"]["mode"] = "embedding"
        errors = contract.validate(mutated)
        self.assertTrue(any("LiteLLM mode 'embedding' != 'chat'" in error for error in errors))

    def test_call_route_requires_dedicated_upstream(self) -> None:
        sources = contract.load_sources(ROOT)
        routes = sources["litellm"]["model_list"]
        call = next(route for route in routes if route["model_name"] == "ai-station-call-asr")
        call["litellm_params"]["model"] = "openai/whisper-1"
        self.assertIn(
            "ai-station-call-asr: LiteLLM utility model contradicts registry",
            contract.validate(sources),
        )

    def test_missing_and_undeclared_utility_routes_are_rejected(self) -> None:
        sources = contract.load_sources(ROOT)
        routes = sources["litellm"]["model_list"]
        speech = next(route for route in routes if route["model_name"] == "ai-station-speech")
        speech["model_name"] = "unregistered-utility"
        errors = contract.validate(sources)
        self.assertIn("ai-station-speech: missing LiteLLM utility route", errors)
        self.assertIn("LiteLLM: undeclared public route unregistered-utility", errors)

    def test_root_fixture_loads_without_secret_diagnostics(self) -> None:
        helper = ROOT / "scripts" / "lib" / "ai-common.sh"
        with tempfile.TemporaryDirectory() as tmp:
            fixture = Path(tmp)
            (fixture / ".env").write_text("COMPOSE_FILE=compose.fixture.yml\nLITELLM_MASTER_KEY=fixture-secret\n", encoding="utf-8")
            command = f"source {helper}; ai_root; printf '%s\\n' \"$PWD\"; ai_load_env_value COMPOSE_FILE"
            env = os.environ.copy()
            env["AI_STATION_ROOT"] = str(fixture)
            result = subprocess.run(["bash", "-lc", command], text=True, capture_output=True, env=env, check=True)
            self.assertEqual(result.stdout.splitlines(), [str(fixture), "compose.fixture.yml"])
            self.assertNotIn("fixture-secret", result.stdout + result.stderr)

    def test_wrapper_fixture_uses_non_default_root_without_secret_output(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fixture = Path(tmp)
            (fixture / "scripts").mkdir()
            shutil.copy2(ROOT / "scripts/compose-ai-station.sh", fixture / "scripts/compose-ai-station.sh")
            (fixture / ".env").write_text("COMPOSE_FILE=compose.fixture.yml\nLITELLM_MASTER_KEY=fixture-secret\n", encoding="utf-8")
            fake_bin = fixture / "bin"
            fake_bin.mkdir()
            fake_docker = fake_bin / "docker"
            fake_docker.write_text("#!/usr/bin/env bash\nprintf '%s\\n' \"$*\"\n", encoding="utf-8")
            fake_docker.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:{env['PATH']}"
            env["AI_STATION_ROOT"] = str(fixture)
            data = fixture / "data"
            (data / "runtime").mkdir(parents=True)
            env["AI_STATION_DATA"] = str(data)
            result = subprocess.run([str(fixture / "scripts/compose-ai-station.sh"), "config", "--quiet"], cwd=fixture, text=True, capture_output=True, env=env, check=True)
            self.assertIn("compose --project-name ai-station", result.stdout)
            self.assertNotIn("fixture-secret", result.stdout + result.stderr)

    def test_wrapper_does_not_skip_an_invalid_runtime_operator_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fixture = Path(tmp)
            scripts = fixture / "scripts"
            scripts.mkdir()
            wrapper = scripts / "compose-ai-station.sh"
            shutil.copy2(ROOT / "scripts/compose-ai-station.sh", wrapper)
            (fixture / ".env").write_text("COMPOSE_FILE=compose.fixture.yml\n", encoding="utf-8")
            data = fixture / "data"
            runtime = data / "runtime"
            runtime.mkdir(parents=True)
            override = runtime / "compose-operator.env"
            override.mkdir()
            fake_bin = fixture / "bin"
            fake_bin.mkdir()
            fake_docker = fake_bin / "docker"
            fake_docker.write_text("#!/usr/bin/env bash\necho docker-called\n", encoding="utf-8")
            fake_docker.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:{env['PATH']}"
            env["AI_STATION_DATA"] = str(data)

            result = subprocess.run(
                [str(wrapper), "up", "-d"],
                cwd=fixture,
                text=True,
                capture_output=True,
                env=env,
            )

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("operator override exists", result.stderr)
            self.assertIn("was not skipped", result.stderr)
            self.assertNotIn("docker-called", result.stdout)

    @unittest.skipIf(os.geteuid() == 0, "root can read mode-000 files")
    def test_wrapper_reports_unreadable_runtime_operator_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fixture = Path(tmp)
            scripts = fixture / "scripts"
            scripts.mkdir()
            wrapper = scripts / "compose-ai-station.sh"
            shutil.copy2(ROOT / "scripts/compose-ai-station.sh", wrapper)
            (fixture / ".env").write_text("COMPOSE_FILE=compose.fixture.yml\n", encoding="utf-8")
            data = fixture / "data"
            runtime = data / "runtime"
            runtime.mkdir(parents=True)
            override = runtime / "compose-operator.env"
            override.write_text("AI_STATION_COMFYUI_OUTPUT=/srv/ai-station/runtime/comfyui/output\n", encoding="utf-8")
            override.chmod(0)
            fake_bin = fixture / "bin"
            fake_bin.mkdir()
            fake_docker = fake_bin / "docker"
            fake_docker.write_text("#!/usr/bin/env bash\necho docker-called\n", encoding="utf-8")
            fake_docker.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:{env['PATH']}"
            env["AI_STATION_DATA"] = str(data)

            result = subprocess.run(
                [str(wrapper), "config", "--quiet"],
                cwd=fixture,
                text=True,
                capture_output=True,
                env=env,
            )

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("operator override exists", result.stderr)
            self.assertIn("approved group policy", result.stderr)
            self.assertNotIn("AI_STATION_COMFYUI_OUTPUT", result.stdout + result.stderr)
            self.assertNotIn("docker-called", result.stdout)

    def test_offline_config_uses_fixture_env_and_only_bypasses_runtime_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fixture = Path(tmp)
            scripts = fixture / "scripts"
            scripts.mkdir()
            wrapper = scripts / "compose-ai-station.sh"
            shutil.copy2(ROOT / "scripts/compose-ai-station.sh", wrapper)
            (fixture / ".env").write_text("COMPOSE_FILE=runtime.yml\n", encoding="utf-8")
            (fixture / ".env.example").write_text(
                "COMPOSE_FILE=fixture.yml\nCOMPOSE_PROJECT_NAME=fixture-project\n",
                encoding="utf-8",
            )
            data = fixture / "data"
            runtime = data / "runtime"
            runtime.mkdir(parents=True)
            (runtime / "compose-operator.env").mkdir()
            fake_bin = fixture / "bin"
            fake_bin.mkdir()
            fake_docker = fake_bin / "docker"
            fake_docker.write_text(
                "#!/usr/bin/env bash\nprintf 'COMPOSE_FILE=%s\\n' \"${COMPOSE_FILE:-}\"\nprintf '%s\\n' \"$*\"\n",
                encoding="utf-8",
            )
            fake_docker.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:{env['PATH']}"
            env["AI_STATION_DATA"] = str(data)
            env["COMPOSE_FILE"] = "inherited.yml"
            env["COMPOSE_PROJECT_NAME"] = "inherited-project"

            result = subprocess.run(
                [str(wrapper), "--offline-config", "config", "--quiet"],
                cwd=fixture,
                text=True,
                capture_output=True,
                env=env,
                check=True,
            )
            self.assertIn("--project-name fixture-project", result.stdout)
            self.assertIn("--env-file .env.example", result.stdout)
            self.assertIn("COMPOSE_FILE=fixture.yml", result.stdout)
            self.assertNotIn("runtime.yml", result.stdout)
            self.assertNotIn("compose-operator.env", result.stdout)

            runtime_result = subprocess.run(
                [str(wrapper), "--offline-config", "up", "-d"],
                cwd=fixture,
                text=True,
                capture_output=True,
                env=env,
            )
            self.assertNotEqual(runtime_result.returncode, 0)
            self.assertIn("only valid for the Compose config command", runtime_result.stderr)


if __name__ == "__main__":
    unittest.main()
