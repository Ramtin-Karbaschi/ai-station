from __future__ import annotations

import hashlib
import importlib.util
import json
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
PROVISIONER = ROOT / "scripts/provision_openwebui_whisper_cache.py"
LOCK_PATH = ROOT / "config/openwebui-whisper-cache-lock.json"


def _load_provisioner():
    spec = importlib.util.spec_from_file_location(
        "provision_openwebui_whisper_cache", PROVISIONER
    )
    if spec is None or spec.loader is None:
        raise RuntimeError("could not load Whisper cache provisioner")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


provisioner = _load_provisioner()


def _fixture_lock() -> tuple[dict, dict[str, bytes]]:
    payloads = {
        "config.json": b"fixture config",
        "model.bin": b"fixture model bytes",
        "tokenizer.json": b"fixture tokenizer",
    }
    files = [
        {
            "filename": name,
            "size_bytes": len(content),
            "sha256": hashlib.sha256(content).hexdigest(),
        }
        for name, content in payloads.items()
    ]
    return (
        {
            "schema_version": 1,
            "repo_id": "Systran/faster-whisper-large-v3",
            "revision": "a" * 40,
            "volume_target": "cache/whisper/models/faster-whisper-large-v3",
            "files": files,
        },
        payloads,
    )


class WhisperCacheVerificationTests(unittest.TestCase):
    def test_existing_offline_verified_cache_skips_download(self) -> None:
        lock, payloads = _fixture_lock()
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory) / "cache"
            cache.mkdir()
            for name, content in payloads.items():
                (cache / name).write_bytes(content)
            loaded: list[Path] = []

            def downloader(_lock, _destination):
                self.fail("verified cache must skip the downloader")

            result = provisioner.provision_cache(
                cache,
                lock,
                downloader=downloader,
                model_loader=loaded.append,
            )

            self.assertEqual(result, 0)
            self.assertEqual(loaded, [cache])
            self.assertEqual({p.name for p in cache.iterdir()}, set(payloads))

    def test_existing_older_compatible_cache_is_kept_without_hash_rewrite(self) -> None:
        lock, _payloads = _fixture_lock()
        old_snapshot = {
            "config.json": b"older config snapshot",
            "model.bin": b"older model snapshot that remains untouched",
            "tokenizer.json": b"older tokenizer snapshot",
        }
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory) / "cache"
            cache.mkdir()
            for name, content in old_snapshot.items():
                (cache / name).write_bytes(content)
            original_bytes = {name: (cache / name).read_bytes() for name in old_snapshot}

            def downloader(_lock, _destination):
                self.fail("compatible existing snapshot must not be rewritten")

            result = provisioner.provision_cache(
                cache,
                lock,
                downloader=downloader,
                model_loader=lambda _path: None,
            )

            self.assertEqual(result, 0)
            self.assertEqual(
                {name: (cache / name).read_bytes() for name in old_snapshot},
                original_bytes,
            )

    def test_missing_cache_is_downloaded_verified_and_atomically_published(self) -> None:
        lock, payloads = _fixture_lock()
        with tempfile.TemporaryDirectory() as directory:
            parent = Path(directory)
            target = parent / "faster-whisper-large-v3"
            downloaded: list[Path] = []

            def downloader(actual_lock, staging):
                self.assertEqual(actual_lock["revision"], lock["revision"])
                downloaded.append(staging)
                for name, content in payloads.items():
                    (staging / name).write_bytes(content)

            result = provisioner.provision_cache(
                target,
                lock,
                downloader=downloader,
                model_loader=lambda _path: None,
            )

            self.assertEqual(result, 0)
            self.assertEqual(downloaded, [target.with_name(target.name + ".staging-" + lock["revision"])])
            self.assertFalse(downloaded[0].exists())
            self.assertEqual(
                {path.name for path in target.iterdir()},
                set(payloads),
            )

    def test_incomplete_existing_cache_is_preserved_and_not_overwritten(self) -> None:
        lock, _payloads = _fixture_lock()
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "faster-whisper-large-v3"
            target.mkdir()
            model_bytes = b"existing invalid model bytes"
            (target / "model.bin").write_bytes(model_bytes)

            def downloader(_lock, _destination):
                self.fail("invalid existing cache must fail closed")

            result = provisioner.provision_cache(
                target,
                lock,
                downloader=downloader,
                model_loader=lambda _path: None,
            )

            self.assertEqual(result, 1)
            self.assertEqual((target / "model.bin").read_bytes(), model_bytes)
            self.assertEqual({p.name for p in target.iterdir()}, {"model.bin"})

    def test_failed_download_keeps_partial_staging_bytes_for_retry(self) -> None:
        lock, _payloads = _fixture_lock()
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "faster-whisper-large-v3"
            staging = target.with_name(target.name + ".staging-" + lock["revision"])
            partial = b"partial model bytes"

            def downloader(_lock, destination):
                (destination / "model.bin").write_bytes(partial)
                raise TimeoutError("synthetic interruption")

            result = provisioner.provision_cache(
                target,
                lock,
                downloader=downloader,
                model_loader=lambda _path: None,
            )

            self.assertEqual(result, 1)
            self.assertFalse(target.exists())
            self.assertEqual((staging / "model.bin").read_bytes(), partial)

    def test_production_lock_is_immutable_and_allowlisted(self) -> None:
        lock = provisioner.load_lock(LOCK_PATH)
        self.assertEqual(lock["revision"], "edaa852ec7e145841d8ffdb056a99866b5f0a478")
        self.assertEqual(
            {item["filename"] for item in lock["files"]},
            {
                "config.json",
                "model.bin",
                "preprocessor_config.json",
                "tokenizer.json",
                "vocabulary.json",
            },
        )
        model = next(item for item in lock["files"] if item["filename"] == "model.bin")
        self.assertEqual(model["size_bytes"], 3_087_284_237)
        self.assertEqual(
            model["sha256"],
            "69f74147e3334731bc3a76048724833325d2ec74642fb52620eda87352e3d4f1",
        )
        compose = (ROOT / "compose.yml").read_text(encoding="utf-8")
        self.assertIn("image: ai-station/open-webui:0.13.5-voice", compose)
        self.assertIn("- openwebui-data:/app/backend/data", compose)
        self.assertIn("name: ai-station-openwebui-data", compose)

    def test_downloader_uses_only_locked_files_without_auth(self) -> None:
        lock, _payloads = _fixture_lock()
        captured: dict = {}

        def fake_download(**kwargs):
            captured.update(kwargs)

        with tempfile.TemporaryDirectory() as directory:
            fake_hub = types.SimpleNamespace(snapshot_download=fake_download)
            with patch.dict(sys.modules, {"huggingface_hub": fake_hub}):
                provisioner._snapshot_download(lock, Path(directory))

        self.assertEqual(captured["revision"], lock["revision"])
        self.assertIs(captured["token"], False)
        self.assertEqual(captured["max_workers"], 1)
        self.assertEqual(
            set(captured["allow_patterns"]),
            {item["filename"] for item in lock["files"]},
        )

    def test_lock_rejects_mutable_revision_and_unsafe_target(self) -> None:
        lock, _payloads = _fixture_lock()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "lock.json"
            path.write_text(json.dumps({**lock, "revision": "main"}), encoding="utf-8")
            with self.assertRaises(provisioner.CacheLockError):
                provisioner.load_lock(path)
            path.write_text(json.dumps({**lock, "volume_target": "../outside"}), encoding="utf-8")
            with self.assertRaises(provisioner.CacheLockError):
                provisioner.load_lock(path)


class WhisperCacheDockerBoundaryTests(unittest.TestCase):
    def test_verified_cache_uses_networkless_readonly_container_and_skips_download(self) -> None:
        calls: list[list[str]] = []

        def fake_docker(args, *, capture=True):
            calls.append(args)
            return subprocess.CompletedProcess(args, 0, stdout="", stderr="")

        with patch.object(provisioner, "_docker_checked", side_effect=fake_docker):
            result = provisioner.run_host_provisioner(
                volume="synthetic-openwebui",
                image="ai-station/open-webui:test",
                script=PROVISIONER,
                lock_path=LOCK_PATH,
            )

        self.assertEqual(result, 0)
        verify_args = next(args for args in calls if args[0] == "run")
        self.assertIn("--network", verify_args)
        self.assertEqual(verify_args[verify_args.index("--network") + 1], "none")
        self.assertIn("--pull", verify_args)
        self.assertEqual(verify_args[verify_args.index("--pull") + 1], "never")
        volume_mount = next(arg for arg in verify_args if arg.startswith("synthetic-openwebui:/app/backend/data"))
        self.assertTrue(volume_mount.endswith(":ro"))
        self.assertFalse(any(args[:2] == ["volume", "create"] for args in calls))
        self.assertFalse(any(args[0] == "run" and "bridge" in args for args in calls))

    def test_missing_cache_is_provisioned_with_network_after_readonly_precheck(self) -> None:
        calls: list[list[str]] = []

        def fake_docker(args, *, capture=True):
            calls.append(args)
            if args[:2] == ["image", "inspect"] or args[:2] == ["volume", "inspect"]:
                return subprocess.CompletedProcess(args, 0, stdout="", stderr="")
            if args[0] == "run":
                code = (
                    provisioner.VERIFY_MISSING
                    if args[args.index("--network") + 1] == "none"
                    else 0
                )
                return subprocess.CompletedProcess(args, code, stdout="", stderr="")
            self.fail(f"unexpected Docker command: {args}")

        with patch.object(provisioner, "_docker_checked", side_effect=fake_docker):
            result = provisioner.run_host_provisioner(
                volume="synthetic-openwebui",
                image="ai-station/open-webui:test",
                script=PROVISIONER,
                lock_path=LOCK_PATH,
            )

        self.assertEqual(result, 0)
        run_calls = [args for args in calls if args[0] == "run"]
        self.assertEqual(len(run_calls), 2)
        self.assertEqual(run_calls[0][run_calls[0].index("--network") + 1], "none")
        self.assertEqual(run_calls[1][run_calls[1].index("--network") + 1], "bridge")
        verify_mount = next(arg for arg in run_calls[0] if arg.startswith("synthetic-openwebui:/app/backend/data"))
        provision_mount = next(arg for arg in run_calls[1] if arg.startswith("synthetic-openwebui:/app/backend/data"))
        self.assertTrue(verify_mount.endswith(":ro"))
        self.assertFalse(provision_mount.endswith(":ro"))
        self.assertFalse(any(args[0] == "ps" for args in calls))
        self.assertFalse(any(".docker.sock" in arg for args in calls for arg in args))

    def test_atomic_no_clobber_publication_preserves_winning_target(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            staging = root / "model.staging"
            target = root / "model"
            staging.mkdir()
            target.mkdir()
            (staging / "staged.bin").write_bytes(b"new bytes")
            (target / "winner.bin").write_bytes(b"winner bytes")

            published = provisioner._rename_noreplace(staging, target)

            self.assertFalse(published)
            self.assertEqual((staging / "staged.bin").read_bytes(), b"new bytes")
            self.assertEqual((target / "winner.bin").read_bytes(), b"winner bytes")


if __name__ == "__main__":
    unittest.main(verbosity=2)
