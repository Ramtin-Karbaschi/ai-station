#!/usr/bin/env python3
from __future__ import annotations

import json
import unittest
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]
COMPOSE = ROOT / "compose.yml"
CLI = ROOT / "scripts/ai"
VERIFY = ROOT / "scripts/verify.sh"
PROVIDERS = ROOT / "config/providers.yaml"
CATALOG = ROOT / "config/model-catalog.json"
DOCS = ROOT / "docs/clients/OPENWEBUI.md"
MANAGER = ROOT / "AI Station/AI Station Manager.ps1"
WIN_README = ROOT / "AI Station/README.md"
ADR = ROOT / "docs/adr/ADR-005-retrieval-engine.md"


class OpenWebuiRagContractTests(unittest.TestCase):
    def test_native_web_search_is_available_by_default_in_chat(self) -> None:
        env = yaml.safe_load(COMPOSE.read_text(encoding="utf-8"))["services"][
            "open-webui"
        ]["environment"]
        metadata = json.loads(env["DEFAULT_MODEL_METADATA"])
        context_default = "${AI_STATION_WEBUI_CONTEXT:-1048576}"
        self.assertIn(context_default, env["DEFAULT_MODEL_PARAMS"])
        params = json.loads(env["DEFAULT_MODEL_PARAMS"].replace(context_default, "1048576"))
        self.assertIn("web_search", metadata["defaultFeatureIds"])
        self.assertTrue(metadata["capabilities"]["web_search"])
        self.assertEqual(params["function_calling"], "default")
        self.assertEqual(env["ENABLE_WEB_SEARCH"], "True")
        self.assertEqual(env["WEB_SEARCH_ENGINE"], "searxng")

    def test_hybrid_search_uses_local_cpu_reranker(self) -> None:
        env = yaml.safe_load(COMPOSE.read_text(encoding="utf-8"))["services"][
            "open-webui"
        ]["environment"]
        self.assertEqual(env["ENABLE_RAG_HYBRID_SEARCH"], "True")
        self.assertEqual(env["RAG_RERANKING_ENGINE"], "external")
        self.assertEqual(env["RAG_RERANKING_MODEL"], "ai-station-reranker")
        self.assertEqual(
            env["RAG_EXTERNAL_RERANKER_URL"], "http://reranker:8091/v1/rerank"
        )
        self.assertEqual(env["RAG_TOP_K"], "20")
        self.assertEqual(env["RAG_TOP_K_RERANKER"], "3")
        self.assertEqual(env["RAG_FULL_CONTEXT"], "False")
        self.assertEqual(env["VECTOR_DB"], "pgvector")
        self.assertEqual(env["PGVECTOR_INDEX_METHOD"], "exact")
        self.assertEqual(env["PGVECTOR_INITIALIZE_MAX_VECTOR_LENGTH"], "4096")
        self.assertEqual(env["PGVECTOR_USE_HALFVEC"], "true")
        self.assertIn("function_calling", env["DEFAULT_MODEL_PARAMS"])
        self.assertIn("default", env["DEFAULT_MODEL_PARAMS"])
        self.assertIn('"max_tokens": 4096', env["DEFAULT_MODEL_PARAMS"])
        self.assertNotIn('"max_tokens": 1024', env["DEFAULT_MODEL_PARAMS"])
        self.assertNotIn("BAAI/", env["RAG_RERANKING_MODEL"])
        self.assertNotIn("huggingface", env["RAG_EXTERNAL_RERANKER_URL"])

    def test_start_and_verify_require_the_cpu_reranker(self) -> None:
        start = CLI.read_text(encoding="utf-8")
        verify = VERIFY.read_text(encoding="utf-8")
        self.assertIn("ai_start_cpu_dependency", start)
        self.assertIn("    reranker", start)
        self.assertIn("ai_wait_compose_service reranker healthy 180", start)
        self.assertIn("http://127.0.0.1:8091/v1/models|Reranker", start)
        self.assertIn("http://127.0.0.1:8091/v1/models", verify)
        self.assertIn("ai_start_cpu_dependency", start)
        self.assertIn("    asr-qwen3", start)
        self.assertIn("ai_wait_compose_service asr-qwen3 healthy 180", start)
        self.assertIn("http://127.0.0.1:8092/v1/models", verify)
        self.assertIn("http://127.0.0.1:8888/v1/audio/transcriptions", verify)
        self.assertIn("Host Gateway unified STT route", verify)
        reindex = (ROOT / "scripts/reindex-openwebui-embeddings.py").read_text(
            encoding="utf-8"
        )
        self.assertIn("halfvec", reindex)
        self.assertIn("subvector(vector, 1, 4000)", reindex)
        dockerfile = (ROOT / "apps/voice/webui/Dockerfile").read_text(encoding="utf-8")
        self.assertIn("patch_pgvector_index.py /app/backend/open_webui", dockerfile)

    def test_reranker_stays_cpu_and_production(self) -> None:
        providers = yaml.safe_load(PROVIDERS.read_text(encoding="utf-8"))
        reranker = providers["providers"]["llama-cpp-reranker"]
        self.assertEqual(reranker["classification"], "production_default")
        self.assertFalse(reranker["heavy"])
        self.assertEqual(reranker["resource_group"], "cpu")
        self.assertEqual(reranker["port"], 8091)
        catalog = json.loads(CATALOG.read_text(encoding="utf-8"))
        by_id = {item["id"]: item for item in catalog["models"]}
        self.assertIn("ai start", by_id["reranker-qwen3-4b"]["note"])

    def test_cpu_dependencies_have_no_inherited_nvidia_reservation(self) -> None:
        services = yaml.safe_load(
            (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        )["services"]
        for service_name in ("reranker", "asr-qwen3"):
            with self.subTest(service=service_name):
                service = services[service_name]
                self.assertEqual(service["deploy"], {})
                self.assertEqual(service["command"][service["command"].index("-ngl") + 1], "0")

    def test_embedder_is_cpu_only_like_reranker(self) -> None:
        compose = yaml.safe_load(COMPOSE.read_text(encoding="utf-8"))
        embedder = compose["services"]["embedder"]
        self.assertNotIn("gpus", embedder)
        self.assertFalse(embedder.get("deploy", {}).get("resources", {}).get("reservations", {}).get("devices"))
        self.assertEqual(embedder["environment"]["CUDA_VISIBLE_DEVICES"], "")
        cmd = embedder["command"]
        self.assertEqual(cmd[cmd.index("-ngl") + 1], "0")
        providers = yaml.safe_load(PROVIDERS.read_text(encoding="utf-8"))
        spec = providers["providers"]["llama-cpp-embedder"]
        self.assertEqual(spec["resource_group"], "cpu")
        self.assertEqual(spec["minimum_vram_mib"], 0)
        self.assertEqual(spec.get("required_features") or [], [])
        self.assertFalse(spec["heavy"])
        catalog = json.loads(CATALOG.read_text(encoding="utf-8"))
        by_id = {item["id"]: item for item in catalog["models"]}
        self.assertIn("CPU-only", by_id["embedding-qwen3-8b"]["note"])
        start = CLI.read_text(encoding="utf-8")
        self.assertNotIn("ai_compose stop embedder", start)
        adr = (ROOT / "docs/adr/ADR-022-cpu-embedder-coexistence.md").read_text(
            encoding="utf-8"
        )
        self.assertIn("Status: Accepted", adr)

    def test_operator_docs_separate_notebooks_from_api_projects(self) -> None:
        docs = DOCS.read_text(encoding="utf-8")
        self.assertIn("Workspace → Knowledge", docs)
        self.assertIn("ai projects", docs)
        self.assertIn("does not store PDFs", docs)
        self.assertIn("function_calling=default", docs)
        self.assertIn("max_tokens 4096", docs)
        self.assertIn("1,048,576-token", docs)
        manager = MANAGER.read_text(encoding="utf-8")
        self.assertIn("Workspace -> Knowledge", manager)
        win_readme = WIN_README.read_text(encoding="utf-8")
        self.assertIn("Workspace > Knowledge", win_readme)
        adr = ADR.read_text(encoding="utf-8")
        self.assertIn("hybrid BM25", adr)
        self.assertIn("llama-cpp-reranker", adr)

    def test_gitignore_keeps_retrieval_smoke_only(self) -> None:
        gitignore = (ROOT / ".gitignore").read_text(encoding="utf-8")
        self.assertIn("benchmarks/results/**/retrieval/*", gitignore)
        self.assertIn("!benchmarks/results/**/retrieval/*-smoke.json", gitignore)


if __name__ == "__main__":
    unittest.main(verbosity=2)
