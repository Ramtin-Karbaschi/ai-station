#!/usr/bin/env python3
"""Exercise PostgreSQL dump tooling using only synthetic data in isolation."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import secrets
import subprocess
import sys
import time
import uuid
from pathlib import Path
from typing import Any

import restore_dry_run

OWNER_LABEL = "ai-station.rehearsal.owner"
KIND_LABEL = "ai-station.rehearsal.kind"
KIND_VALUE = "postgres-synthetic"
OVERALL_TIMEOUT = 180
COMMAND_TIMEOUT = 20
START_LOOKUP_GRACE = 15
SYNTHETIC_USER = "ai_rehearsal"
SYNTHETIC_DB = "ai_station_synthetic"
RESTORED_DB = "ai_station_synthetic_restored"
SYNTHETIC_VALUE = "synthetic-only"


class RehearsalError(RuntimeError):
    """The isolated PostgreSQL rehearsal could not be completed safely."""


def project_root() -> Path:
    configured = os.environ.get("AI_STATION_PROJECT_DIR")
    return Path(configured).resolve() if configured else Path(__file__).resolve().parents[2]


def postgres_config(root: Path) -> dict[str, str]:
    try:
        lock = json.loads((root / "config" / "image-lock.json").read_text(encoding="utf-8"))
        service = lock["services"]["postgres"]
        configured = service["configured_image"]
        locked = service["locked_image"]
    except (OSError, ValueError, KeyError, TypeError) as exc:
        raise RehearsalError("PostgreSQL image lock is unavailable or invalid") from exc
    if not isinstance(configured, str) or not isinstance(locked, str):
        raise RehearsalError("PostgreSQL image lock is unavailable or invalid")
    match = re.fullmatch(r"([^@\s]+)@sha256:([0-9a-f]{64})", locked)
    if not match or configured != "pgvector/pgvector:pg17" or match.group(1) != "pgvector/pgvector":
        raise RehearsalError("PostgreSQL image lock is not the expected pinned pgvector image")
    return {"configured_image": configured, "locked_image": locked}


def postgres_image_from_compose(path: Path) -> str:
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise RehearsalError("backup Compose file is unavailable") from exc
    service = re.search(r"(?ms)^  postgres:\n(?P<body>(?:^(?: {4}.*|\s*)\n?)*)", text)
    image = re.search(r"(?m)^    image:\s*['\"]?([^\s'\"#]+)", service.group("body")) if service else None
    if image is None:
        raise RehearsalError("backup Compose file has no PostgreSQL image setting")
    return image.group(1)


def _run(args: list[str], *, timeout: float, input_bytes: bytes | None = None) -> subprocess.CompletedProcess[bytes]:
    try:
        result = subprocess.run(
            args,
            check=False,
            capture_output=True,
            input=input_bytes,
            timeout=timeout,
        )
    except (FileNotFoundError, subprocess.TimeoutExpired, OSError) as exc:
        raise RehearsalError(f"command failed or timed out: {Path(args[0]).name}") from exc
    if result.returncode:
        raise RehearsalError(f"command failed: {Path(args[0]).name}")
    return result


def _docker(args: list[str], *, timeout: float, input_bytes: bytes | None = None) -> subprocess.CompletedProcess[bytes]:
    return _run(["docker", *args], timeout=timeout, input_bytes=input_bytes)


def _verify_local_image(image: str) -> None:
    result = _docker(
        ["image", "inspect", "--format", "{{json .RepoDigests}}", image],
        timeout=COMMAND_TIMEOUT,
    )
    try:
        repo_digests = json.loads(result.stdout.decode("utf-8"))
    except (ValueError, UnicodeDecodeError) as exc:
        raise RehearsalError("local PostgreSQL image metadata is unreadable") from exc
    if not isinstance(repo_digests, list) or image not in repo_digests:
        raise RehearsalError("the pinned PostgreSQL image is not available locally; no pull was attempted")


def _backup_evidence(backup_id: str, root: Path, image_lock: dict[str, str]) -> dict[str, Any]:
    try:
        backup = restore_dry_run.resolve_backup_dir(backup_id, root=None)
    except restore_dry_run.RestoreError as exc:
        raise RehearsalError("selected backup is missing, incomplete, or has an invalid ID") from exc
    try:
        errors = restore_dry_run.verify_checksums(backup)
    except (restore_dry_run.RestoreError, OSError, UnicodeDecodeError) as exc:
        raise RehearsalError("backup checksum manifest or backup files could not be read") from exc
    if errors:
        raise RehearsalError("backup checksum verification failed")
    backup_image = postgres_image_from_compose(backup / "compose.yml")
    if backup_image != image_lock["configured_image"]:
        raise RehearsalError("backup PostgreSQL image setting differs from the current pinned image configuration")
    current_image = postgres_image_from_compose(root / "compose.yml")
    if current_image != image_lock["configured_image"]:
        raise RehearsalError("current Compose PostgreSQL image setting differs from the pinned image lock")
    config_hash = hashlib.sha256((backup / "compose.yml").read_bytes()).hexdigest()
    current_hash = hashlib.sha256((root / "compose.yml").read_bytes()).hexdigest()
    return {
        "backup_id": backup.name,
        "checksums_ok": True,
        "postgres_image_config_matches": True,
        "compose_file_matches_current": config_hash == current_hash,
        "database_dump_formats_inspected": False,
        "database_dump_sha256_checked": True,
    }


def _canonical_owned_container(container_id: str, owner: str, name: str) -> str | None:
    try:
        result = _docker(["inspect", container_id], timeout=COMMAND_TIMEOUT)
        payload = json.loads(result.stdout.decode("utf-8"))[0]
    except (RehearsalError, ValueError, IndexError, KeyError, TypeError, UnicodeDecodeError):
        return None
    labels = payload.get("Config", {}).get("Labels") or {}
    actual_id = payload.get("Id")
    matches = (
        isinstance(actual_id, str)
        and len(container_id) >= 12
        and actual_id.startswith(container_id)
        and payload.get("Name") == f"/{name}"
        and labels.get(OWNER_LABEL) == owner
        and labels.get(KIND_LABEL) == KIND_VALUE
    )
    return actual_id if matches else None


def _find_exact_owned_container(name: str, owner: str, expected_id: str | None) -> str | None:
    listed = _docker([
        "ps", "--all", "--filter", f"name=^/{name}$", "--no-trunc",
        "--format", "{{.ID}}",
    ], timeout=COMMAND_TIMEOUT)
    ids = [line.strip() for line in listed.stdout.decode("utf-8", errors="replace").splitlines() if line.strip()]
    if not ids:
        return None
    if len(ids) != 1 or not re.fullmatch(r"[0-9a-f]{64}", ids[0]):
        raise RehearsalError("exact-name container lookup was ambiguous or returned a truncated id")
    container_id = ids[0]
    try:
        result = _docker(["inspect", container_id], timeout=COMMAND_TIMEOUT)
        payload = json.loads(result.stdout.decode("utf-8"))[0]
    except (RehearsalError, ValueError, IndexError, KeyError, TypeError, UnicodeDecodeError) as exc:
        raise RehearsalError("exact-name container could not be inspected") from exc
    labels = payload.get("Config", {}).get("Labels") or {}
    if (
        payload.get("Id") != container_id
        or (expected_id is not None and not container_id.startswith(expected_id))
        or payload.get("Name") != f"/{name}"
        or labels.get(OWNER_LABEL) != owner
        or labels.get(KIND_LABEL) != KIND_VALUE
    ):
        raise RehearsalError("container identity or ownership labels did not verify")
    return container_id


def _cleanup(
    container_id: str | None,
    owner: str,
    name: str,
    *,
    wait_for_start: bool = False,
) -> bool:
    lookup_deadline = time.monotonic() + (START_LOOKUP_GRACE if wait_for_start else 0)
    owned_id: str | None = None
    while True:
        try:
            owned_id = _find_exact_owned_container(name, owner, container_id)
        except RehearsalError:
            return False
        if owned_id is not None or not wait_for_start or time.monotonic() >= lookup_deadline:
            break
        time.sleep(min(0.5, max(0, lookup_deadline - time.monotonic())))
    if owned_id is None:
        return True
    try:
        _docker(["rm", "--force", owned_id], timeout=COMMAND_TIMEOUT)
    except RehearsalError:
        # A timed-out removal may have completed on the daemon.
        pass
    try:
        return _find_exact_owned_container(name, owner, owned_id) is None
    except RehearsalError:
        return False


def rehearse(backup_id: str, *, root: Path | None = None) -> dict[str, Any]:
    root = root or project_root()
    image_lock = postgres_config(root)
    evidence = _backup_evidence(backup_id, root, image_lock)
    _verify_local_image(image_lock["locked_image"])

    owner = uuid.uuid4().hex
    name = f"ai-station-db-rehearsal-{owner[:12]}"
    password = secrets.token_urlsafe(24)
    deadline = time.monotonic() + OVERALL_TIMEOUT
    container_id: str | None = None
    creation_attempted = False
    container_identity_verified = False
    report: dict[str, Any] = {
        **evidence,
        "image": image_lock["locked_image"],
        "image_local_and_pinned": True,
        "network": "none",
        "published_ports": False,
        "host_mounts": False,
        "production_secrets_used": False,
        "synthetic_ephemeral_credential_used": True,
        "synthetic_dump_listed": False,
        "synthetic_dump_restored": False,
        "synthetic_row_verified": False,
        "container_cleanup_verified": False,
    }

    def run_container(args: list[str], *, input_bytes: bytes | None = None, limit: float = COMMAND_TIMEOUT, stage: str = "container operation") -> subprocess.CompletedProcess[bytes]:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RehearsalError("rehearsal time limit exceeded")
        try:
            return _docker(args, timeout=min(limit, remaining), input_bytes=input_bytes)
        except RehearsalError as exc:
            raise RehearsalError(f"{stage} failed") from exc

    try:
        creation_attempted = True
        created = run_container([
            "run", "--detach", "--name", name,
            "--label", f"{OWNER_LABEL}={owner}",
            "--label", f"{KIND_LABEL}={KIND_VALUE}",
            "--network", "none", "--pull=never",
            "--memory", "1g", "--cpus", "1", "--pids-limit", "128",
            "--read-only",
            "--tmpfs", "/var/lib/postgresql/data:rw,nosuid,nodev,noexec,size=768m",
            "--tmpfs", "/var/run/postgresql:rw,nosuid,nodev,noexec,size=16m",
            "--tmpfs", "/tmp:rw,nosuid,nodev,noexec,size=16m",
            "--env", f"POSTGRES_USER={SYNTHETIC_USER}",
            "--env", f"POSTGRES_DB={SYNTHETIC_DB}",
            "--env", f"POSTGRES_PASSWORD={password}",
            image_lock["locked_image"],
        ], stage="container start")
        reported_id = created.stdout.decode("utf-8", errors="replace").strip()
        if not re.fullmatch(r"[0-9a-f]{12}|[0-9a-f]{64}", reported_id):
            raise RehearsalError("Docker returned an invalid rehearsal container identity")
        container_id = reported_id
        full_id = _canonical_owned_container(reported_id, owner, name)
        if full_id is None:
            raise RehearsalError("rehearsal container ownership labels did not verify")
        container_id = full_id
        container_identity_verified = True

        ready = False
        ready_deadline = min(deadline, time.monotonic() + 50)
        while time.monotonic() < ready_deadline:
            try:
                # The image's initialization server listens on a Unix socket
                # only. Wait for the final server inside the container.
                run_container(
                    ["exec", container_id, "pg_isready", "-h", "127.0.0.1",
                     "-U", SYNTHETIC_USER, "-d", SYNTHETIC_DB],
                    limit=5, stage="PostgreSQL readiness check",
                )
                ready = True
                break
            except RehearsalError:
                time.sleep(min(1, max(0, ready_deadline - time.monotonic())))
        if not ready:
            raise RehearsalError("isolated PostgreSQL did not become ready in time")

        run_container([
            "exec", container_id, "psql", "-v", "ON_ERROR_STOP=1",
            "-U", SYNTHETIC_USER, "-d", SYNTHETIC_DB, "-c",
            "CREATE TABLE rehearsal_probe (id integer PRIMARY KEY, payload text NOT NULL); INSERT INTO rehearsal_probe VALUES (1, 'synthetic-only');",
        ], stage="synthetic fixture creation")
        dump = run_container([
            "exec", container_id, "pg_dump", "--format=custom",
            "-U", SYNTHETIC_USER, "-d", SYNTHETIC_DB,
        ], stage="synthetic dump creation").stdout
        listed = run_container(
            ["exec", "--interactive", container_id, "pg_restore", "--list"],
            input_bytes=dump, stage="synthetic dump listing",
        ).stdout.decode("utf-8", errors="replace")
        if "rehearsal_probe" not in listed:
            raise RehearsalError("synthetic custom dump did not contain the expected table")
        report["synthetic_dump_listed"] = True

        run_container(["exec", container_id, "createdb", "-U", SYNTHETIC_USER, RESTORED_DB], stage="synthetic restore database creation")
        run_container([
            "exec", "--interactive", container_id, "pg_restore", "--exit-on-error",
            "--no-owner", "--no-acl", "-U", SYNTHETIC_USER, "-d", RESTORED_DB,
        ], input_bytes=dump, stage="synthetic dump restore")
        report["synthetic_dump_restored"] = True
        query = run_container([
            "exec", container_id, "psql", "-A", "-t", "-v", "ON_ERROR_STOP=1",
            "-U", SYNTHETIC_USER, "-d", RESTORED_DB, "-c",
            "SELECT id::text || ':' || payload FROM rehearsal_probe",
        ], stage="synthetic restored row check").stdout.decode("utf-8", errors="replace").strip()
        if query != f"1:{SYNTHETIC_VALUE}":
            raise RehearsalError("restored synthetic row did not match the expected value")
        report["synthetic_row_verified"] = True
        report["success"] = True
    except (RehearsalError, KeyboardInterrupt) as exc:
        report["success"] = False
        report["error"] = "interrupted" if isinstance(exc, KeyboardInterrupt) else str(exc)
    finally:
        report["container_cleanup_verified"] = _cleanup(
            container_id, owner, name,
            wait_for_start=creation_attempted and not container_identity_verified,
        )
        if not report["container_cleanup_verified"]:
            report["success"] = False
            report["error"] = "owned rehearsal container cleanup could not be verified"
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Test PostgreSQL restore tooling with synthetic data only.")
    parser.add_argument("--id", dest="backup_id", required=True, help="Checksum-verified backup id (YYYYMMDD-HHMMSS).")
    parser.add_argument("--json", action="store_true", help="Print a JSON report.")
    args = parser.parse_args(argv)
    try:
        report = rehearse(args.backup_id)
    except (restore_dry_run.RestoreError, RehearsalError, OSError) as exc:
        report = {"success": False, "error": str(exc), "container_cleanup_verified": True}
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        state = "PASSED" if report.get("success") else "FAILED"
        print(f"{state}: PostgreSQL synthetic-only rehearsal for backup {report.get('backup_id', args.backup_id)}")
        print(f"  backup checksums: {'ok' if report.get('checksums_ok') else 'FAIL'}")
        print(f"  PostgreSQL image config: {'matches' if report.get('postgres_image_config_matches') else 'FAIL'}")
        print(f"  archived Compose file: {'matches current' if report.get('compose_file_matches_current') else 'differs from current'}")
        print(f"  local pinned image: {'verified' if report.get('image_local_and_pinned') else 'FAIL'}")
        print("  backup dumps used as restore input: no")
        print(f"  synthetic dump TOC/restore/row: {report.get('synthetic_dump_listed', False)}/{report.get('synthetic_dump_restored', False)}/{report.get('synthetic_row_verified', False)}")
        print(f"  isolated container cleanup: {'verified' if report.get('container_cleanup_verified') else 'FAIL'}")
        if report.get("error"):
            print(f"  error: {report['error']}")
    return 0 if report.get("success") else 1


if __name__ == "__main__":
    raise SystemExit(main())
