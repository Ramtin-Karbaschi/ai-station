#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CANONICAL_COMPOSE_FILE = (
    "compose.yml:compose.models.yml:compose.comfyui.experimental.yaml:"
    "compose.hardening.yaml:compose.local-builds.yaml:compose.images.lock.yaml"
)
MANIFEST = ROOT / "config/model-manifest.json"
MODELS_DOC = ROOT / "docs/MODELS.md"


class ComposeUnitAndRecommendedModelsTests(unittest.TestCase):
    def test_env_example_compose_file_is_one_project_chain(self) -> None:
        text = (ROOT / ".env.example").read_text(encoding="utf-8")
        self.assertIn(f"COMPOSE_FILE={CANONICAL_COMPOSE_FILE}", text)
        self.assertIn("COMPOSE_PROJECT_NAME=ai-station", text)

    def test_env_example_sets_measured_general_and_reasoning_context(self) -> None:
        text = (ROOT / ".env.example").read_text(encoding="utf-8")
        self.assertIn("LLM_GENERAL_CONTEXT=262144", text)
        self.assertIn("REASONING_CONTEXT=262144", text)
        models = (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        self.assertIn("${REASONING_CONTEXT:-8192}", models)

    def test_installer_expected_compose_file_matches_canonical_chain(self) -> None:
        text = (ROOT / "scripts/install.sh").read_text(encoding="utf-8")
        self.assertIn("compose.yml:compose.models.yml:compose.comfyui.experimental.yaml:", text)
        self.assertIn(
            "compose.local-builds.yaml:compose.images.lock.yaml",
            text,
        )

    def test_image_lock_scripts_expect_the_same_chain(self) -> None:
        escaped = (
            r"^COMPOSE_FILE=compose\.yml:compose\.models\.yml:"
            r"compose\.comfyui\.experimental\.yaml:"
            r"compose\.hardening\.yaml:compose\.local-builds\.yaml:"
            r"compose\.images\.lock\.yaml$"
        )
        verify = (ROOT / "scripts/verify-image-lock.sh").read_text(encoding="utf-8")
        update = (ROOT / "scripts/update-image-lock.sh").read_text(encoding="utf-8")
        self.assertIn(escaped, verify)
        self.assertIn(escaped, update)

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("docker"), "requires Linux Docker Compose")
    def test_offline_image_lock_does_not_require_runtime_model_env(self) -> None:
        if subprocess.run(["docker", "compose", "version"], capture_output=True).returncode:
            self.skipTest("requires Docker Compose v2")
        result = subprocess.run(
            ["bash", "scripts/verify-image-lock.sh", "--offline-config"],
            cwd=ROOT,
            env={**os.environ, "AI_STATION_MODELS_ENV_FILE": "/missing/ai-station-models.env"},
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stderr or result.stdout)
        self.assertIn("IMAGE LOCK VERIFICATION PASSED", result.stdout)

        rendered = subprocess.run(
            ["bash", "scripts/compose-ai-station.sh", "--offline-config",
             "config", "--no-env-resolution", "--format", "json"],
            cwd=ROOT,
            env={**os.environ, "COMPOSE_PROFILES": "*"},
            capture_output=True,
            text=True,
            timeout=30,
            check=True,
        )
        services = json.loads(rendered.stdout)["services"]
        for name in ("embedder", "reranker", "asr-qwen3"):
            with self.subTest(name=name):
                service = services[name]
                reservations = service.get("deploy", {}).get("resources", {}).get("reservations", {})
                self.assertFalse(reservations.get("devices"))
                self.assertFalse(service.get("gpus"))
                self.assertEqual(service["environment"]["CUDA_VISIBLE_DEVICES"], "")

    def test_compose_yml_declares_the_single_project(self) -> None:
        text = (ROOT / "compose.yml").read_text(encoding="utf-8")
        self.assertTrue(text.startswith("# One Compose project."))
        self.assertIn("\nname: ai-station\n", text)

    def test_general_reasoning_vision_enable_flash_attn_and_kv_cache(self) -> None:
        text = (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        for service in ("llm-general:", "llm-reasoning:", "llm-vision:"):
            self.assertIn(service, text)
        self.assertGreaterEqual(text.count("--flash-attn"), 3)
        self.assertIn("LLM_GENERAL_CACHE_TYPE_K", text)
        self.assertIn("REASONING_CACHE_TYPE_K", text)
        self.assertIn("VISION_CACHE_TYPE_K", text)

    def test_gpu_compose_requests_are_one_device_by_default_and_overridable(self) -> None:
        models = (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        comfy = (ROOT / "compose.comfyui.experimental.yaml").read_text(encoding="utf-8")
        for text in (models, comfy):
            self.assertIn('${AI_STATION_GPU_DEVICE_ID:-0}', text)
            self.assertNotIn('gpus: all', text)

    def test_models_doc_lists_every_manifest_id_and_total_gib(self) -> None:
        doc = MODELS_DOC.read_text(encoding="utf-8")
        manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
        total = 0
        for model in manifest["models"]:
            self.assertIn(f"`{model['id']}`", doc, model["id"])
            total += int(model["size_bytes"])
        expected_gib = f"{total / 1024**3:.2f}"
        self.assertIn(expected_gib, doc)
        self.assertRegex(doc, r"Application size excluding model weights")
        self.assertRegex(doc, re.compile(r"one heavy GPU profile", re.I))
