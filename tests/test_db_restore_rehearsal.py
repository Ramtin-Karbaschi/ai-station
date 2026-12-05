from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "scripts" / "lib"
BACKUP_ID = "20000101-000000"
sys.path.insert(0, str(LIB))

import db_restore_rehearsal as rehearsal  # noqa: E402


class PostgreSQLRehearsalTests(unittest.TestCase):
    def test_requires_digest_locked_expected_image(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "config").mkdir()
            (root / "config" / "image-lock.json").write_text(json.dumps({
                "services": {"postgres": {
                    "configured_image": "pgvector/pgvector:pg17",
                    "locked_image": "pgvector/pgvector@sha256:" + "a" * 64,
                }},
            }), encoding="utf-8")
            self.assertEqual(
                rehearsal.postgres_config(root)["locked_image"],
                "pgvector/pgvector@sha256:" + "a" * 64,
            )
            payload = json.loads((root / "config" / "image-lock.json").read_text())
            payload["services"]["postgres"]["locked_image"] = "pgvector/pgvector:pg17"
            (root / "config" / "image-lock.json").write_text(json.dumps(payload), encoding="utf-8")
            with self.assertRaises(rehearsal.RehearsalError):
                rehearsal.postgres_config(root)

    def test_reads_only_postgres_image_from_compose(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            compose = Path(temp) / "compose.yml"
            compose.write_text(
                "services:\n  postgres:\n    image: pgvector/pgvector:pg17\n"
                "    environment:\n      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}\n"
                "  web:\n    image: web:latest\n",
                encoding="utf-8",
            )
            self.assertEqual(rehearsal.postgres_image_from_compose(compose), "pgvector/pgvector:pg17")

    def test_rehearsal_has_isolation_limits_and_never_uses_backup_dump(self) -> None:
        container_id = "a" * 64
        calls: list[list[str]] = []
        removed = False
        owner = ""
        name = ""

        def fake_docker(args: list[str], *, timeout: float, input_bytes: bytes | None = None):
            nonlocal removed, owner, name
            calls.append(args)
            if args[:2] == ["rm", "--force"]:
                removed = True
                return type("Result", (), {"stdout": b"", "returncode": 0})()
            if args[0] == "run":
                name = args[args.index("--name") + 1]
                owner = next(item.split("=", 1)[1] for item in args if item.startswith(rehearsal.OWNER_LABEL + "="))
                return type("Result", (), {"stdout": (container_id[:12] + "\n").encode(), "returncode": 0})()
            if args[0] == "ps":
                output = b"" if removed else (container_id + "\n").encode()
                return type("Result", (), {"stdout": output, "returncode": 0})()
            if args[0] == "inspect":
                payload = [{
                    "Id": container_id,
                    "Name": f"/{name}",
                    "Config": {"Labels": {
                        rehearsal.OWNER_LABEL: owner,
                        rehearsal.KIND_LABEL: rehearsal.KIND_VALUE,
                    }},
                }]
                return type("Result", (), {"stdout": json.dumps(payload).encode(), "returncode": 0})()
            if "pg_dump" in args:
                return type("Result", (), {"stdout": b"synthetic-dump-bytes", "returncode": 0})()
            if "--list" in args:
                return type("Result", (), {"stdout": b"TABLE public rehearsal_probe", "returncode": 0})()
            if "psql" in args and "-c" in args and "SELECT" in args[-1]:
                return type("Result", (), {"stdout": b"1:synthetic-only\n", "returncode": 0})()
            return type("Result", (), {"stdout": b"", "returncode": 0})()

        with patch.object(rehearsal, "_backup_evidence", return_value={"backup_id": BACKUP_ID, "checksums_ok": True}), \
             patch.object(rehearsal, "_verify_local_image"), \
             patch.object(rehearsal, "_docker", side_effect=fake_docker), \
             patch.object(rehearsal, "_canonical_owned_container", return_value=container_id):
            report = rehearsal.rehearse(BACKUP_ID, root=ROOT)

        self.assertTrue(report["success"])
        self.assertTrue(report["container_cleanup_verified"])
        self.assertFalse(report["production_secrets_used"])
        self.assertFalse(report["host_mounts"])
        self.assertFalse(report["published_ports"])
        run = calls[0]
        self.assertIn("--network", run)
        self.assertEqual(run[run.index("--network") + 1], "none")
        self.assertIn("--pull=never", run)
        self.assertIn("--memory", run)
        self.assertIn("--cpus", run)
        self.assertIn("--pids-limit", run)
        self.assertNotIn("--mount", run)
        self.assertFalse(any(arg == "-v" or arg.startswith("--publish") for arg in run))
        self.assertTrue(any("pg_restore" in call for call in calls))
        self.assertFalse(any("ai_station_postgres.dump" in arg for call in calls for arg in call))

    def test_cleanup_finds_container_after_start_timeout_by_exact_name(self) -> None:
        container_id = "b" * 64
        owner = "c" * 32
        name = f"ai-station-db-rehearsal-{owner[:12]}"
        attempts = 0
        removed: list[str] = []

        def fake_docker(args: list[str], *, timeout: float, input_bytes: bytes | None = None):
            nonlocal attempts
            if args[0] == "ps":
                attempts += 1
                output = b"" if len(removed) or attempts == 1 else (container_id + "\n").encode()
                return type("Result", (), {"stdout": output, "returncode": 0})()
            if args[0] == "inspect":
                payload = [{
                    "Id": container_id,
                    "Name": f"/{name}",
                    "Config": {"Labels": {
                        rehearsal.OWNER_LABEL: owner,
                        rehearsal.KIND_LABEL: rehearsal.KIND_VALUE,
                    }},
                }]
                return type("Result", (), {"stdout": json.dumps(payload).encode(), "returncode": 0})()
            if args[:2] == ["rm", "--force"]:
                removed.append(args[2])
                return type("Result", (), {"stdout": b"", "returncode": 0})()
            raise AssertionError(args)

        with patch.object(rehearsal, "_docker", side_effect=fake_docker), patch.object(rehearsal.time, "sleep"):
            self.assertTrue(rehearsal._cleanup(None, owner, name, wait_for_start=True))
        self.assertEqual(removed, [container_id])

    def test_cleanup_does_not_treat_docker_list_error_as_absence(self) -> None:
        with patch.object(rehearsal, "_docker", side_effect=rehearsal.RehearsalError("daemon unavailable")) as docker:
            self.assertFalse(rehearsal._cleanup(None, "d" * 32, "ai-station-db-rehearsal-dddddddddddd"))
        self.assertEqual(docker.call_count, 1)

    def test_start_timeout_uses_random_name_and_verifies_cleanup(self) -> None:
        container_id = "e" * 64
        removed = False
        owner = ""
        name = ""

        def fake_docker(args: list[str], *, timeout: float, input_bytes: bytes | None = None):
            nonlocal removed, owner, name
            if args[0] == "run":
                name = args[args.index("--name") + 1]
                owner = next(item.split("=", 1)[1] for item in args if item.startswith(rehearsal.OWNER_LABEL + "="))
                raise rehearsal.RehearsalError("start timed out after daemon accepted the request")
            if args[0] == "ps":
                output = b"" if removed else (container_id + "\n").encode()
                return type("Result", (), {"stdout": output, "returncode": 0})()
            if args[0] == "inspect":
                payload = [{
                    "Id": container_id,
                    "Name": f"/{name}",
                    "Config": {"Labels": {
                        rehearsal.OWNER_LABEL: owner,
                        rehearsal.KIND_LABEL: rehearsal.KIND_VALUE,
                    }},
                }]
                return type("Result", (), {"stdout": json.dumps(payload).encode(), "returncode": 0})()
            if args[:2] == ["rm", "--force"]:
                self.assertEqual(args[2], container_id)
                removed = True
                return type("Result", (), {"stdout": b"", "returncode": 0})()
            raise AssertionError(args)

        with patch.object(rehearsal, "_backup_evidence", return_value={"backup_id": BACKUP_ID, "checksums_ok": True}), \
             patch.object(rehearsal, "_verify_local_image"), \
             patch.object(rehearsal, "_docker", side_effect=fake_docker), \
             patch.object(rehearsal.time, "sleep"):
            report = rehearsal.rehearse(BACKUP_ID, root=ROOT)
        self.assertFalse(report["success"])
        self.assertTrue(report["container_cleanup_verified"])
        self.assertIn("container start failed", report["error"])


if __name__ == "__main__":
    unittest.main()
