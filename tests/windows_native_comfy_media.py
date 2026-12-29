"""Run the existing Windows media acceptance cases using the portable Python."""

import argparse
import hashlib
import http.client
import json
from pathlib import Path, PurePosixPath
import re
import struct
import sys
import time
from uuid import UUID


REPO = Path(__file__).resolve().parents[1]
WORKFLOWS = REPO / "config/clients/comfyui/workflows"
CASES = {
    "z-image-turbo-text-to-image": (
        "png",
        {
            "width": 512, "height": 512, "steps": 8, "seed": 42,
            "text": "A blue ceramic cup on the left and a red ceramic cup on the right, exactly two cups side by side on a plain white table, no other objects, product photography, natural window light.",
        },
    ),
    "ace-step-1.5-text-to-music": (
        "flac",
        {
            "duration": 10.0, "steps": 8, "seed": 42,
            "tags": "gentle acoustic guitar arpeggios and warm piano, instrumental, quiet background music",
            "lyrics": "[Instrumental]", "bpm": 100, "keyscale": "C major",
        },
    ),
    "ltx25-text-to-video": ("mp4", {"width": 608, "height": 352, "length": 49}),
}
WEIGHT_SUFFIXES = {".gguf", ".safetensors", ".pt", ".ckpt", ".bin"}


def plan(workflow, manifest):
    raw = (WORKFLOWS / (workflow + ".json")).read_bytes()
    graph = json.loads(raw)["prompt"]
    expected, overrides = CASES[workflow]
    models = {}
    parameters = {}
    for node_id, node in graph.items():
        for key, value in node["inputs"].items():
            if not isinstance(value, (int, float, str)):
                continue
            if key in overrides:
                node["inputs"][key] = overrides[key]
                parameters[f"{node_id}.{key}"] = overrides[key]
            elif key in {"seed", "noise_seed", "text"}:
                parameters[f"{node_id}.{key}"] = value
            if isinstance(value, str) and PurePosixPath(value).suffix in WEIGHT_SUFFIXES:
                if re.fullmatch(r"[a-zA-Z0-9_.-]+", value) is None or value in {".", ".."}:
                    raise ValueError(f"Unsafe weight name in {workflow}")
                models[value] = manifest[value]
        if "filename_prefix" in node["inputs"]:
            node["inputs"]["filename_prefix"] = workflow
    if not models:
        raise ValueError(f"No pinned weights in {workflow}")
    return {
        "workflow": workflow, "source_sha256": hashlib.sha256(raw).hexdigest(),
        "expected": expected, "parameters": parameters, "model_bytes": sum(m["size_bytes"] for m in models.values()),
        "models": list(models.values()), "graph": graph,
    }


def request(port, route, payload=None):
    # A direct numeric loopback connection uses neither proxies nor redirects.
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        body = None if payload is None else json.dumps(payload).encode("utf-8")
        connection.request("GET" if body is None else "POST", route, body, {"Content-Type": "application/json"})
        response = connection.getresponse()
        data = response.read(2_000_001)
        if len(data) > 2_000_000:
            raise ValueError("ComfyUI response exceeded 2 MB")
        if response.status != 200:
            raise ValueError(f"ComfyUI {route} HTTP {response.status}: {data[:1500].decode(errors='replace')}")
        return json.loads(data)
    finally:
        connection.close()


def output_file(root, reference, expected):
    filename = reference["filename"]
    subfolder = reference.get("subfolder", "").replace("\\", "/")
    if not re.fullmatch(r"[a-zA-Z0-9_.-]+", filename) or not filename.endswith("." + expected):
        raise ValueError("Invalid ComfyUI output filename")
    if any(part in {".", ".."} or not re.fullmatch(r"[a-zA-Z0-9_.-]+", part)
           for part in subfolder.split("/") if subfolder):
        raise ValueError("Invalid ComfyUI output subfolder")
    path = (root / subfolder / filename).resolve(strict=True)
    if not path.is_relative_to(root) or not path.is_file() or path.stat().st_size < 24:
        raise ValueError("Missing or invalid local ComfyUI output")
    with path.open("rb") as source:
        header = source.read(24)
    if expected == "png":
        if not header.startswith(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR") or struct.unpack(">II", header[16:24]) != (512, 512):
            raise ValueError("Expected a 512x512 PNG")
    elif expected == "flac" and not header.startswith(b"fLaC"):
        raise ValueError("Expected a FLAC stream")
    elif expected == "mp4" and header[4:8] != b"ftyp":
        raise ValueError("Expected an MP4 container")
    result = {"path": str(path), "bytes": path.stat().st_size}
    if expected in {"flac", "mp4"}:
        # The pinned portable distribution supplies PyAV for the media workflows.
        import av

        with av.open(str(path)) as media:
            if expected == "mp4":
                if len(media.streams.video) != 1:
                    raise ValueError("Expected one video stream")
                video = media.streams.video[0]
                if (video.width, video.height, video.frames) != (608, 352, 49):
                    raise ValueError("Expected a 608x352 video with 49 frames")
                result["video"] = {"codec": video.name, "width": video.width, "height": video.height, "frames": video.frames}
            if len(media.streams.audio) != 1:
                raise ValueError("Expected one audio stream")
            audio = media.streams.audio[0]
            samples = 0
            has_signal = False
            for frame in media.decode(audio):
                samples += frame.samples
                has_signal = has_signal or bool(frame.to_ndarray().any())
            if (audio.channels, audio.rate) != (2, 48000) or not has_signal:
                raise ValueError("Expected a non-silent 48 kHz stereo audio stream")
            duration = samples / audio.rate
            if expected == "flac" and duration != 10:
                raise ValueError("Expected a 10-second music sample")
            if expected == "mp4" and not 1.9 < duration < 2.2:
                raise ValueError("Expected the video to contain roughly two seconds of audio")
            result["audio"] = {"codec": audio.name, "channels": audio.channels, "sample_rate": audio.rate, "seconds": round(duration, 3)}
    return result


def run_case(case, args):
    result = {key: value for key, value in case.items() if key != "graph"}
    if args.fixture_only:
        return result
    for model in case["models"]:
        file = args.model_root / model["relative_path"]
        if not file.is_file() or file.stat().st_size != model["size_bytes"]:
            raise ValueError(f"Missing or wrong-sized weight: {json.dumps(model)}")
    start = time.monotonic()
    queued = request(args.port, "/prompt", {"prompt": case["graph"]})
    prompt_id = str(UUID(queued["prompt_id"]))
    print(f"Queued {case['workflow']} ({prompt_id})", file=sys.stderr, flush=True)
    deadline = time.monotonic() + args.timeout
    while time.monotonic() < deadline:
        item = request(args.port, "/history/" + prompt_id).get(prompt_id)
        if item is not None:
            break
        time.sleep(2)
    else:
        raise ValueError(f"Timed out waiting for ComfyUI prompt {prompt_id}")
    if item["status"]["status_str"] != "success":
        raise ValueError(str(item["status"]["messages"])[-4000:])
    root = (args.install_root / "state/comfyui/output").resolve(strict=True)
    outputs = [
        output_file(root, ref, case["expected"])
        for node in item["outputs"].values()
        for group in ("images", "audio", "videos", "gifs")
        for ref in node.get(group, [])
        if ref.get("type") == "output"
    ]
    if not outputs:
        raise ValueError("The prompt completed without a final output")
    result.update(prompt_id=prompt_id, seconds=round(time.monotonic() - start, 2), outputs=outputs)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workflow", action="append", choices=CASES)
    parser.add_argument("--port", type=int, default=8188)
    parser.add_argument("--install-root", type=Path)
    parser.add_argument("--model-root", type=Path)
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--fixture-only", action="store_true")
    args = parser.parse_args()
    if not 1 <= args.port <= 65535 or args.timeout <= 0:
        parser.error("Use a port between 1 and 65535 and a positive timeout")
    if not args.fixture_only and (args.model_root is None or args.install_root is None):
        parser.error("--model-root and --install-root are required for live checks")
    if not args.fixture_only:
        devices = request(args.port, "/system_stats")["devices"]
        if not any(device["type"] == "cuda" for device in devices):
            raise ValueError("This acceptance case requires the CUDA runtime")
    prefix = "models/comfyui/"
    entries = json.loads((REPO / "install/windows/native/MediaModelDefaults.json").read_bytes())["models"]
    manifest = {
        PurePosixPath(model["destination"]).name: {
            "relative_path": model["destination"].removeprefix(prefix),
            **{key: model[key] for key in ("repo_id", "filename", "revision", "size_bytes", "sha256")},
        }
        for model in entries if model["destination"].startswith(prefix)
    }
    success = True
    for workflow in args.workflow or CASES:
        try:
            row = run_case(plan(workflow, manifest), args)
            print(json.dumps({"ok": True, **row}), flush=True)
        except (OSError, ValueError, KeyError, ImportError, http.client.HTTPException) as exc:
            print(json.dumps({"ok": False, "workflow": workflow, "error": str(exc)}), flush=True)
            success = False
    return 0 if success else 1


if __name__ == "__main__":
    raise SystemExit(main())
