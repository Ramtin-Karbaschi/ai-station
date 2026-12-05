#!/usr/bin/env python3
"""Provision the pinned Whisper fallback into Open WebUI's named data volume.

The host process uses Docker only to inspect/create the named volume and run an
ephemeral container. The container has no Docker socket; only the named volume
and this read-only script/lock are mounted. A verified cache is checked with
network disabled before any downloader can run.
"""

from __future__ import annotations

import argparse
import ctypes
import errno
import fcntl
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_LOCK = ROOT / "config" / "openwebui-whisper-cache-lock.json"
DEFAULT_IMAGE = "ai-station/open-webui:0.13.5-voice"
DEFAULT_VOLUME = "ai-station-openwebui-data"
CONTAINER_SCRIPT = "/tmp/provision_openwebui_whisper_cache.py"
CONTAINER_LOCK = "/tmp/openwebui-whisper-cache-lock.json"
CONTAINER_DATA = Path("/app/backend/data")
VERIFY_MISSING = 2
VERIFY_INVALID = 1
DOWNLOAD_DEADLINE_SECONDS = 6 * 60 * 60


class CacheLockError(RuntimeError):
    """The checked-in cache lock is unsafe or malformed."""


def load_lock(path: Path) -> dict[str, Any]:
    lock = json.loads(path.read_text(encoding="utf-8"))
    if lock.get("schema_version") != 1:
        raise CacheLockError("unsupported Whisper cache lock schema")
    if not re.fullmatch(r"[0-9a-f]{40}", str(lock.get("revision", ""))):
        raise CacheLockError("Whisper revision must be an immutable 40-character commit")
    if lock.get("repo_id") != "Systran/faster-whisper-large-v3":
        raise CacheLockError("unexpected Whisper repository")

    target = Path(str(lock.get("volume_target", "")))
    if target.is_absolute() or not target.parts or ".." in target.parts:
        raise CacheLockError("Whisper volume target must be a safe relative path")

    files = lock.get("files")
    if not isinstance(files, list) or not files:
        raise CacheLockError("Whisper cache lock has no required files")
    names: set[str] = set()
    for spec in files:
        if not isinstance(spec, dict):
            raise CacheLockError("invalid Whisper cache file entry")
        name = spec.get("filename")
        if not isinstance(name, str) or Path(name).name != name or name in {"", ".", ".."}:
            raise CacheLockError("Whisper cache filenames must be simple basenames")
        if name in names:
            raise CacheLockError(f"duplicate Whisper cache file: {name}")
        names.add(name)
        if not isinstance(spec.get("size_bytes"), int) or spec["size_bytes"] <= 0:
            raise CacheLockError(f"invalid size for Whisper cache file: {name}")
        if not re.fullmatch(r"[0-9a-f]{64}", str(spec.get("sha256", ""))):
            raise CacheLockError(f"invalid SHA-256 for Whisper cache file: {name}")
    return lock


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(8 * 1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def _load_whisper_offline(path: Path) -> None:
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
    os.environ["HF_HUB_DISABLE_UPDATE_CHECK"] = "1"
    from faster_whisper import WhisperModel

    WhisperModel(
        str(path),
        device="cpu",
        compute_type="int8",
        local_files_only=True,
    )


def verify_cache(
    path: Path,
    lock: dict[str, Any],
    *,
    require_locked_hashes: bool = True,
    model_loader: Callable[[Path], None] | None = None,
) -> tuple[str, list[str]]:
    """Return verified, missing, or invalid without changing any cache bytes."""
    if path.is_symlink():
        return "invalid", ["cache path is a symlink"]
    if not path.exists():
        return "missing", []
    if not path.is_dir():
        return "invalid", ["cache path is not a directory"]

    problems: list[str] = []
    for spec in lock["files"]:
        item = path / spec["filename"]
        if item.is_symlink():
            problems.append(f"{spec['filename']}: symlink refused")
            continue
        if not item.is_file() or item.stat().st_size <= 0:
            problems.append(f"{spec['filename']}: required file missing or empty")
            continue
        if not require_locked_hashes:
            continue
        if item.stat().st_size != spec["size_bytes"]:
            problems.append(f"{spec['filename']}: size mismatch")
            continue
        if sha256_file(item) != spec["sha256"]:
            problems.append(f"{spec['filename']}: SHA-256 mismatch")

    if problems:
        return "invalid", problems

    try:
        (model_loader or _load_whisper_offline)(path)
    except Exception as exc:
        return "invalid", [f"offline Whisper load failed ({type(exc).__name__})"]
    return "verified", []


def verify_existing_compatible_cache(
    path: Path,
    lock: dict[str, Any],
    *,
    model_loader: Callable[[Path], None] | None = None,
) -> tuple[str, list[str]]:
    """Accept an older compatible local snapshot without rewriting its bytes."""
    state, problems = verify_cache(path, lock, require_locked_hashes=False, model_loader=model_loader)
    return ("compatible" if state == "verified" else state), problems


@contextmanager
def _provision_lock(path: Path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8") as handle:
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(handle.fileno(), fcntl.LOCK_UN)


def _snapshot_download(lock: dict[str, Any], destination: Path) -> None:
    os.environ["HF_HUB_OFFLINE"] = "0"
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
    os.environ["HF_HUB_DISABLE_UPDATE_CHECK"] = "1"
    os.environ["HF_HUB_DOWNLOAD_TIMEOUT"] = "600"
    os.environ["HF_HUB_ETAG_TIMEOUT"] = "30"
    os.environ["HF_HUB_DISABLE_XET"] = "1"
    from huggingface_hub import snapshot_download

    def deadline(_signum, _frame):
        raise TimeoutError("pinned Whisper download exceeded the six-hour limit")

    previous_handler = signal.signal(signal.SIGALRM, deadline)
    signal.alarm(DOWNLOAD_DEADLINE_SECONDS)
    try:
        snapshot_download(
            repo_id=lock["repo_id"],
            revision=lock["revision"],
            token=False,
            local_dir=str(destination),
            allow_patterns=[spec["filename"] for spec in lock["files"]],
            max_workers=1,
        )
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, previous_handler)


def _rename_noreplace(source: Path, destination: Path) -> bool:
    """Atomically publish a directory only if no competing install won."""
    libc = ctypes.CDLL(None, use_errno=True)
    renameat2 = getattr(libc, "renameat2", None)
    if renameat2 is None:
        raise RuntimeError("atomic no-clobber renameat2 is unavailable")
    renameat2.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    renameat2.restype = ctypes.c_int
    result = renameat2(
        -100,
        os.fsencode(source),
        -100,
        os.fsencode(destination),
        1,  # RENAME_NOREPLACE
    )
    if result == 0:
        return True
    error = ctypes.get_errno()
    if error == errno.EEXIST:
        return False
    raise OSError(error, os.strerror(error), str(destination))


def provision_cache(
    target: Path,
    lock: dict[str, Any],
    *,
    downloader: Callable[[dict[str, Any], Path], None] | None = None,
    model_loader: Callable[[Path], None] | None = None,
) -> int:
    """Fill a missing cache via a same-volume staging directory; never delete bytes."""
    lock_file = target.parent / ".whisper-large-v3-provision.lock"
    with _provision_lock(lock_file):
        state, problems = verify_existing_compatible_cache(
            target, lock, model_loader=model_loader
        )
        if state == "compatible":
            print("SKIP: existing Open WebUI Whisper cache is compatible and loads offline.")
            return 0
        if state == "invalid":
            print("ERROR: existing Whisper cache is incomplete or invalid; preserving it.", file=sys.stderr)
            for problem in problems:
                print(f"  {problem}", file=sys.stderr)
            return 1

        target.parent.mkdir(parents=True, exist_ok=True)
        staging = target.with_name(target.name + ".staging-" + lock["revision"])
        if staging.is_symlink() or (staging.exists() and not staging.is_dir()):
            print("ERROR: Whisper staging path is not a normal directory; preserving it.", file=sys.stderr)
            return 1
        staging.mkdir(parents=True, exist_ok=True)

        try:
            (downloader or _snapshot_download)(lock, staging)
        except Exception as exc:
            print(
                f"ERROR: pinned Whisper download failed ({type(exc).__name__}); "
                f"partial bytes remain at {staging} for a later retry.",
                file=sys.stderr,
            )
            return 1

        state, problems = verify_cache(staging, lock, model_loader=model_loader)
        if state != "verified":
            print("ERROR: downloaded Whisper cache failed verification; preserving staging bytes.", file=sys.stderr)
            for problem in problems:
                print(f"  {problem}", file=sys.stderr)
            return 1

        try:
            published = _rename_noreplace(staging, target)
        except OSError as exc:
            print(f"ERROR: could not publish verified Whisper cache ({type(exc).__name__}); preserving staging bytes.", file=sys.stderr)
            return 1
        except RuntimeError as exc:
            print(f"ERROR: {exc}; preserving staging bytes.", file=sys.stderr)
            return 1
        if not published:
            state, _problems = verify_existing_compatible_cache(
                target, lock, model_loader=model_loader
            )
            if state == "compatible":
                print("SKIP: another installer published a compatible Whisper cache first.")
                return 0
            print("ERROR: another installer created an incompatible target; preserving both paths.", file=sys.stderr)
            return 1

        state, problems = verify_cache(target, lock, model_loader=model_loader)
        if state != "verified":
            print("ERROR: published Whisper cache failed final offline verification.", file=sys.stderr)
            for problem in problems:
                print(f"  {problem}", file=sys.stderr)
            return 1
        print(f"OK: pinned Whisper cache ready at {target}.")
        return 0


def _docker_checked(args: list[str], *, capture: bool = True) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            ["docker", *args],
            check=False,
            text=True,
            stdout=subprocess.PIPE if capture else None,
            stderr=subprocess.PIPE if capture else None,
        )
    except OSError as exc:
        raise RuntimeError("Docker CLI is unavailable") from exc


def _container_args(
    *,
    image: str,
    volume: str,
    script: Path,
    lock_path: Path,
    network: str,
    mode: str,
) -> list[str]:
    access = ":ro" if mode == "verify" else ""
    return [
        "run",
        "--rm",
        "--pull",
        "never",
        "--network",
        network,
        "--entrypoint",
        "python3",
        "--volume",
        f"{script}:{CONTAINER_SCRIPT}:ro",
        "--volume",
        f"{lock_path}:{CONTAINER_LOCK}:ro",
        "--volume",
        f"{volume}:{CONTAINER_DATA}{access}",
        "--env",
        f"HF_HUB_OFFLINE={'1' if mode == 'verify' else '0'}",
        "--env",
        "HF_HUB_DISABLE_TELEMETRY=1",
        "--env",
        "HF_HUB_DISABLE_UPDATE_CHECK=1",
        image,
        CONTAINER_SCRIPT,
        "--inside-container",
        "--mode",
        mode,
        "--cache-root",
        str(CONTAINER_DATA),
        "--lock",
        CONTAINER_LOCK,
    ]


def _validate_docker_name(value: str, label: str) -> None:
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,127}", value):
        raise ValueError(f"invalid Docker {label}")


def run_host_provisioner(
    *,
    volume: str,
    image: str,
    script: Path,
    lock_path: Path,
) -> int:
    _validate_docker_name(volume, "volume name")
    if not image or image.startswith("-") or any(ch.isspace() for ch in image):
        raise ValueError("invalid Docker image reference")

    image_result = _docker_checked(["image", "inspect", image])
    if image_result.returncode != 0:
        print(f"ERROR: required local image is missing; build it before Whisper provisioning: {image}", file=sys.stderr)
        return 1

    volume_result = _docker_checked(["volume", "inspect", volume])
    if volume_result.returncode != 0:
        created = _docker_checked(["volume", "create", "--name", volume], capture=False)
        if created.returncode != 0:
            return created.returncode or 1

    verify = _docker_checked(
        _container_args(
            image=image,
            volume=volume,
            script=script,
            lock_path=lock_path,
            network="none",
            mode="verify",
        ),
        capture=False,
    )
    if verify.returncode == 0:
        print("SKIP: Open WebUI Whisper cache is already verified with network disabled.")
        return 0
    if verify.returncode != VERIFY_MISSING:
        print("ERROR: existing Open WebUI Whisper cache could not be verified; no bytes changed.", file=sys.stderr)
        return verify.returncode or VERIFY_INVALID

    provision = _docker_checked(
        _container_args(
            image=image,
            volume=volume,
            script=script,
            lock_path=lock_path,
            network="bridge",
            mode="provision",
        ),
        capture=False,
    )
    return provision.returncode


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--volume", default=DEFAULT_VOLUME)
    parser.add_argument("--image", default=DEFAULT_IMAGE)
    parser.add_argument("--lock", type=Path, default=DEFAULT_LOCK)
    parser.add_argument("--inside-container", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--mode", choices=("verify", "provision"), help=argparse.SUPPRESS)
    parser.add_argument("--cache-root", type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()

    lock = load_lock(args.lock)
    if args.inside_container:
        if args.mode is None or args.cache_root is None:
            parser.error("container mode requires --mode and --cache-root")
        target = args.cache_root / lock["volume_target"]
        if args.mode == "verify":
            state, problems = verify_existing_compatible_cache(target, lock)
            if state == "compatible":
                print("OK: offline Whisper cache is compatible.")
                return 0
            if state == "missing":
                print("MISSING: Whisper cache directory is absent.")
                return VERIFY_MISSING
            print("INVALID: existing Whisper cache is not safe to replace.", file=sys.stderr)
            for problem in problems:
                print(f"  {problem}", file=sys.stderr)
            return VERIFY_INVALID
        return provision_cache(target, lock)

    return run_host_provisioner(
        volume=args.volume,
        image=args.image,
        script=Path(__file__).resolve(),
        lock_path=args.lock.resolve(),
    )


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (CacheLockError, OSError, ValueError, RuntimeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1)
