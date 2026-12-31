#!/usr/bin/env python3
"""Optional, loopback-only speech runtime for the Linux CPU install.

The runtime deliberately does not start with the core station.  Qwen ASR is a
large (~2.5 GiB) CPU model and Piper is loaded only after its endpoint is used.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import urllib.parse
import wave
from typing import Any

MIB = 1024**2
PIPER_VERSION = "1.8.0"
PIPER_PACKAGE = f"piper-tts=={PIPER_VERSION}"
PIPER_VOICE_REVISION = "c6f97394e50f7b497d4c739188a49a0f1b532767"
ASR_REPO = "ggml-org/Qwen3-ASR-1.7B-GGUF"
ASR_REVISION = "36a678687ba7d07a74ca70ccb0e36902e005fb80"
ASR_ASSETS = {
    "model": {
        "filename": "Qwen3-ASR-1.7B-Q8_0.gguf",
        "relative": "models/asr/qwen3-asr-1.7b-q8_0.gguf",
        "size": 2165034944,
        "sha256": "58e22d0532d4eacaf034cfac17a6fed159f37c41390c710186783be439d1fc57",
    },
    "projector": {
        "filename": "mmproj-Qwen3-ASR-1.7B-Q8_0.gguf",
        "relative": "models/asr/mmproj-qwen3-asr-1.7b-q8_0.gguf",
        "size": 355709344,
        "sha256": "46c1d533af3f354ceb37ce855dbceff7da7fa7cf1e6a523df3b13440bd164c0d",
    },
}
PIPER_VOICES = {
    "fa": {
        "filename": "fa.onnx",
        "config": "fa.onnx.json",
        "source": "fa/fa_IR/ganji/medium/fa_IR-ganji-medium",
        "size": 63516050,
        "sha256": "6a98504bb77dc2fd3a863c977d37e67a6a525fdf661917385d569a3ff78e6cae",
        "config_sha256": "9d3e0c0cf00156d8bf38fb7f96bdfbcb21911b37e062a328da0632e3c2cbc465",
        "config_size": 4958,
    },
    "en": {
        "filename": "en.onnx",
        "config": "en.onnx.json",
        "source": "en/en_US/ljspeech/medium/en_US-ljspeech-medium",
        "size": 63531379,
        "sha256": "6f52a751e2349abe7a76735eb09dc1875298c77ea2342ffd2fef79ff81b87f22",
        "config_sha256": "141d612cc0a95ed7efc1ca936b845c2364967f2e9217c5dbfcf69fc4d6c65860",
        "config_size": 4972,
    },
}


def memory_mib() -> int:
    """Return Linux MemAvailable, not host RAM hidden by a VM/container."""
    with open("/proc/meminfo", encoding="ascii") as handle:
        return int(next(line.split()[1] for line in handle if line.startswith("MemAvailable:"))) // 1024


def guard_memory(required_mib: int, *, reserve_mib: int = 600, available: int | None = None) -> None:
    """Reject optional speech work unless Linux has a safe baseline headroom."""
    free = memory_mib() if available is None else available
    if free < required_mib + reserve_mib:
        raise ValueError(
            f"Speech action needs about {required_mib} MiB plus {reserve_mib} MiB for Linux. "
            f"There are {free} MiB available; stop the core station or an idle tool and retry."
        )


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def verified(path: Path, size: int, digest: str) -> bool:
    return path.is_file() and path.stat().st_size == size and sha256(path) == digest


def validate_assets(root: Path, *, include_asr: bool = True) -> dict[str, Path]:
    """Validate already downloaded assets; never accepts an unpinned file."""
    found: dict[str, Path] = {}
    assets: dict[str, dict[str, Any]] = dict(ASR_ASSETS) if include_asr else {}
    for key, asset in assets.items():
        path = root / asset["relative"]
        if not verified(path, asset["size"], asset["sha256"]):
            raise ValueError(f"Missing or unverified speech asset: {path}")
        found[key] = path
    for language, voice in PIPER_VOICES.items():
        base = root / "models/voice/piper"
        model, config = base / voice["filename"], base / voice["config"]
        if not verified(model, voice["size"], voice["sha256"]) or not verified(config, voice["config_size"], voice["config_sha256"]):
            raise ValueError(f"Missing or unverified Piper {language} voice assets")
        found[f"piper_{language}"] = model
    return found


def piper_install_command(python: Path) -> list[str]:
    """Return the reproducible package install command for a managed venv."""
    return [str(python), "-m", "pip", "install", "--index-url", "https://pypi.org/simple", PIPER_PACKAGE]


def prepare_assets(root: Path, tool: str) -> dict[str, Path]:
    """Download only the selected speech assets, publishing after hash checks."""
    if tool not in {"piper", "asr"}:
        raise ValueError("speech tool must be piper or asr")
    selected = (ASR_ASSETS if tool == "asr" else {})
    targets: dict[str, tuple[Path, int, str, str]] = {}
    for key, asset in selected.items():
        targets[key] = (root / asset["relative"], asset["size"], asset["sha256"], asset["filename"])
    if tool == "piper":
        for language, voice in PIPER_VOICES.items():
            base = root / "models/voice/piper"
            targets[language] = (base / voice["filename"], voice["size"], voice["sha256"], voice["source"] + ".onnx")
            targets[f"{language}-config"] = (base / voice["config"], voice["config_size"], voice["config_sha256"], voice["source"] + ".onnx.json")
    result: dict[str, Path] = {}
    for key, (destination, size, digest, source) in targets.items():
        destination.parent.mkdir(parents=True, exist_ok=True)
        if not verified(destination, size, digest):
            repo = ASR_REPO if tool == "asr" else "rhasspy/piper-voices"
            revision = ASR_REVISION if tool == "asr" else PIPER_VOICE_REVISION
            url = f"https://huggingface.co/{repo}/resolve/{revision}/{urllib.parse.quote(source, safe='/')}?download=true"
            temporary = destination.with_suffix(destination.suffix + ".part")
            if temporary.exists() and temporary.stat().st_size >= size and not verified(temporary, size, digest):
                temporary.unlink()
            if not verified(temporary, size, digest):
                downloaded = temporary.stat().st_size if temporary.exists() else 0
                if shutil.disk_usage(destination.parent).free < size - downloaded + MIB * 1024:
                    raise ValueError(f"Insufficient disk space for {destination.name}.")
                subprocess.run([
                    "curl", "--fail", "--location", "--proto", "=https", "--proto-redir", "=https",
                    "--retry", "3", "--connect-timeout", "15", "--speed-time", "90", "--speed-limit", "1024",
                    "--continue-at", "-", "--output", str(temporary), url,
                ], check=True)
            if not verified(temporary, size, digest):
                temporary.unlink(missing_ok=True)
                raise ValueError(f"Downloaded speech asset failed verification: {destination.name}")
            temporary.replace(destination)
        result[key] = destination
    return result


def run_piper_service() -> None:
    """Run the OpenAI-compatible Piper service; models remain lazy-loaded."""
    import uvicorn
    uvicorn.run(piper_app, host="0.0.0.0", port=int(os.environ.get("AI_STATION_TTS_PORT", "18095")), log_level="warning")


try:
    from fastapi import FastAPI, HTTPException, Request
    from fastapi.responses import Response
    piper_app = FastAPI(title="AI Station Piper", docs_url=None, redoc_url=None)
    _voices: dict[str, Any] = {}

    def _voice(alias: str) -> Any:
        from piper import PiperVoice
        if alias not in PIPER_VOICES:
            raise HTTPException(400, "voice must be en or fa")
        if alias not in _voices:
            _voices[alias] = PiperVoice.load(Path("/models/voice/piper") / PIPER_VOICES[alias]["filename"], use_cuda=False)
        return _voices[alias]

    @piper_app.get("/health")
    async def _health() -> dict[str, Any]:
        base = Path("/models/voice/piper")
        ready = all((base / voice["filename"]).is_file() and (base / voice["config"]).is_file() for voice in PIPER_VOICES.values())
        if not ready:
            raise HTTPException(503, "Piper voice files are missing.")
        return {"ok": ready, "ready": ready, "engine": "piper", "cpu_only": True}

    @piper_app.get("/v1/models")
    async def _models() -> dict[str, Any]:
        return {"object": "list", "data": [{"id": "piper", "object": "model", "owned_by": "ai-station", "type": "audio_speech"}]}

    @piper_app.post("/v1/audio/speech")
    async def _speech(request: Request) -> Response:
        try:
            payload = await request.json()
        except Exception as exc:
            raise HTTPException(400, "invalid JSON request") from exc
        if not isinstance(payload, dict) or payload.get("model", "piper") != "piper":
            raise HTTPException(400, "model must be piper")
        if payload.get("response_format", "wav") != "wav":
            raise HTTPException(400, "Linux Piper supports WAV output.")
        text = payload.get("input")
        alias = payload.get("voice", "en")
        if not isinstance(text, str) or not text.strip() or len(text) > 4000:
            raise HTTPException(400, "input must be 1-4000 characters")
        if alias == "auto":
            alias = "fa" if any("\u0600" <= char <= "\u06ff" for char in text) else "en"
        if not isinstance(alias, str) or alias not in PIPER_VOICES:
            raise HTTPException(400, "voice must be en or fa")
        output = io.BytesIO()
        with wave.open(output, "wb") as wav:
            _voice(alias).synthesize_wav(text.strip(), wav)
        return Response(output.getvalue(), media_type="audio/wav")
except ImportError:
    piper_app = None


def asr_command(model: Path, projector: Path, *, port: int = 18096, threads: int = 2) -> list[str]:
    """Build the narrow CPU llama-server command used by the optional ASR service."""
    return ["llama-server", "--model", str(model), "--mmproj", str(projector), "--host", "127.0.0.1",
            "--port", str(port), "--n-gpu-layers", "0", "--ctx-size", "2048", "--parallel", "1",
            "--threads", str(max(1, threads))]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path)
    parser.add_argument("--check", action="store_true", help="validate pinned assets without starting anything")
    parser.add_argument("--asr", action="store_true", help="reserve memory for the optional Qwen ASR runtime")
    parser.add_argument("--voice", choices=tuple(PIPER_VOICES), default="en")
    parser.add_argument("--serve", action="store_true")
    args = parser.parse_args()
    if args.serve:
        if piper_app is None:
            raise ValueError("Piper service dependencies are not installed")
        run_piper_service()
        return 0
    if args.prefix is None:
        parser.error("--prefix is required to check local assets")
    required = 2700 if args.asr else 160
    guard_memory(required)
    if args.check:
        validate_assets(args.prefix, include_asr=args.asr)
        print(json.dumps({"ok": True, "asr": args.asr, "voice": args.voice}))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        raise SystemExit(f"AI Station speech: {error}")
