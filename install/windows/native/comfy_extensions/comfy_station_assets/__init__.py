"""AI Station's workflow-aware, curated ComfyUI model preflight.

This custom-node package deliberately exposes no nodes.  It adds small local
HTTP endpoints which inspect Comfy API-format prompts and can prepare only
immutable assets from the AI Station manifest.
"""
from __future__ import annotations

import asyncio
import json
import os
import re
import shutil
import subprocess
from pathlib import Path
from urllib.parse import urlparse

WEB_DIRECTORY = "./js"
NODE_CLASS_MAPPINGS = {}

_MAX_BODY = 2 * 1024 * 1024
_MAX_NODES = 512
_MAX_ASSETS = 32
_ID_RE = re.compile(r"^[a-z0-9][a-z0-9._-]*$")
_HASH40 = re.compile(r"^[0-9a-f]{40}$")
_HASH64 = re.compile(r"^[0-9a-f]{64}$")

# These are the standard Comfy loaders.  Values are category-relative names;
# arbitrary paths, URLs, and custom-node inputs are intentionally not resolved.
_LOADERS = {
    "CheckpointLoaderSimple": (("ckpt_name", "checkpoints"),),
    "UNETLoader": (("unet_name", "diffusion_models"),),
    "CLIPLoader": (("clip_name", "text_encoders"),),
    "DualCLIPLoader": (("clip_name1", "text_encoders"), ("clip_name2", "text_encoders")),
    "TripleCLIPLoader": (("clip_name1", "text_encoders"), ("clip_name2", "text_encoders"), ("clip_name3", "text_encoders")),
    "VAELoader": (("vae_name", "vae"),),
    "LoraLoader": (("lora_name", "loras"),),
    "LoraLoaderModelOnly": (("lora_name", "loras"),),
    "ControlNetLoader": (("control_net_name", "controlnet"),),
    "StyleModelApply": (("style_model_name", "style_models"),),
    "GLIGENLoader": (("gligen_name", "gligen"),),
    "UpscaleModelLoader": (("model_name", "upscale_models"),),
    "UNETLoaderGGUF": (("unet_name", "diffusion_models"),),
}
_prepare_lock = None


def _root() -> Path:
    value = os.environ.get("AI_STATION_INSTALL_ROOT")
    if value:
        return Path(value).expanduser().resolve()
    here = Path(__file__).resolve()
    for parent in here.parents:
        if (parent / "config" / "model-manifest.json").is_file():
            return parent
    return here.parents[4]


def _canonical_models_root(root: Path) -> Path:
    return (root / "models" / "comfyui").resolve()


def _models_root(root: Path) -> Path:
    selected = Path(os.environ.get("AI_STATION_COMFY_MODEL_ROOT", str(_canonical_models_root(root)))).expanduser().resolve()
    canonical = _canonical_models_root(root)
    if selected != canonical:
        raise ValueError("AI Station workflow assets require the canonical ComfyUI model root: " + str(canonical))
    return selected


def _catalog(root: Path) -> dict:
    files = [root / "config" / "model-manifest.json", root / "install" / "windows" / "native" / "MediaModelDefaults.json"]
    rows = []
    for file in files:
        if not file.is_file():
            continue
        try:
            data = json.loads(file.read_text(encoding="utf-8"))
        except Exception as exc:
            raise ValueError(f"Invalid model catalog {file.name}: {exc}")
        rows.extend(data.get("models", data) if isinstance(data, dict) else data)
    result = {}
    for row in rows:
        if not isinstance(row, dict) or not str(row.get("destination", "")).startswith("models/comfyui/"):
            continue
        asset_id = str(row.get("id", ""))
        destination = str(row.get("destination", ""))
        if not _ID_RE.fullmatch(asset_id) or ".." in Path(destination).parts:
            continue
        if not (_HASH40.fullmatch(str(row.get("revision", ""))) and _HASH64.fullmatch(str(row.get("sha256", "")))):
            continue
        try:
            size = int(row.get("size_bytes", row.get("size", 0)))
        except (TypeError, ValueError):
            continue
        if size <= 0:
            continue
        rel = destination[len("models/comfyui/"):].replace("\\", "/")
        result.setdefault(rel.casefold(), {"id": asset_id, "destination": destination, "sizeBytes": size})
    return result


def _safe_name(value: object) -> str | None:
    if not isinstance(value, str) or not value or value.startswith(("/", "\\")) or "://" in value:
        return None
    p = Path(value.replace("\\", "/"))
    if any(part in ("", ".", "..") for part in p.parts) or p.is_absolute():
        return None
    return "/".join(p.parts)


def _folder_path(category: str, name: str, root: Path) -> Path | None:
    try:
        import folder_paths  # type: ignore
        found = folder_paths.get_full_path(category, name)
        if found:
            return Path(found).resolve()
    except Exception:
        pass
    candidate = (root / category / name).resolve()
    return candidate if candidate.is_file() else None


def _host_memory() -> tuple[int, int]:
    import psutil
    from comfy import model_management

    ram = int(psutil.virtual_memory().available)
    device = model_management.get_torch_device()
    vram = int(model_management.get_free_memory(device)) if device.type == "cuda" else 0
    return ram, vram


def _plan(prompt: dict) -> dict:
    if not isinstance(prompt, dict) or len(prompt) > _MAX_NODES:
        raise ValueError(f"prompt must contain at most {_MAX_NODES} nodes")
    root = _root()
    models_root = _models_root(root)
    catalog = _catalog(root)
    missing, unknown, selected = [], [], []
    from nodes import NODE_CLASS_MAPPINGS as installed_classes
    for node_id, node in prompt.items():
        if not isinstance(node_id, str) or not isinstance(node, dict):
            continue
        class_type = node.get("class_type")
        if not isinstance(class_type, str) or not class_type:
            unknown.append({"nodeId": node_id, "reason": "node class_type must be a non-empty string"})
            continue
        if class_type not in installed_classes:
            unknown.append({"nodeId": node_id, "classType": class_type, "reason": "node class is not installed in this ComfyUI instance"})
            continue
        specs = _LOADERS.get(class_type, ())
        inputs = node.get("inputs", {})
        if not isinstance(inputs, dict):
            continue
        for widget, category in specs:
            name = _safe_name(inputs.get(widget))
            if name is None:
                if widget in inputs and inputs[widget] not in (None, "") and not isinstance(inputs[widget], list):
                    unknown.append({"nodeId": node_id, "classType": class_type, "widget": widget, "reason": "loader value is not a safe local model filename"})
                continue
            rel = f"{category}/{name}" if not name.startswith(category + "/") else name
            path = _folder_path(category, name, models_root)
            asset = catalog.get(rel.casefold())
            # A locally installed custom/sentinel weight is already usable;
            # catalog lookup must not turn it into a download requirement.
            if not asset:
                if path and path.is_file():
                    selected.append({"id": str(path).casefold(), "sizeBytes": path.stat().st_size})
                    continue
                if class_type == "VAELoader" and name in installed_classes[class_type].INPUT_TYPES()["required"]["vae_name"][0]:
                    continue
                unknown.append({"nodeId": node_id, "classType": class_type, "widget": widget, "filename": name,
                                "reason": "dependency is not in the immutable AI Station catalog"})
                continue
            asset = dict(asset, nodeId=node_id, classType=class_type, widget=widget, filename=name)
            if not path or not path.is_file():
                missing.append(asset)
            selected.append(asset)
    dedup = {a["id"]: a for a in selected}
    if len(dedup) > _MAX_ASSETS:
        raise ValueError(f"workflow references more than {_MAX_ASSETS} model assets")
    missing = list({a["id"]: a for a in missing}.values())
    ram, vram = _host_memory()
    weight_bytes = sum(a["sizeBytes"] for a in dedup.values())
    capacity_reason = None
    if weight_bytes and ram + vram < weight_bytes + 4 * 1024**3:
        capacity_reason = "Available RAM and VRAM are below the estimated model budget. Free memory or select a smaller compatible workflow."
    drive = shutil.disk_usage(models_root.parent if models_root.parent.exists() else root)
    needed = sum(int(a["sizeBytes"]) for a in missing)
    disk_reason = "Insufficient disk space for the missing pinned assets (including a 4 GiB safety reserve)." if needed and drive.free < needed + 4 * 1024**3 else None
    unsuitable = [x for x in (capacity_reason, disk_reason) if x]
    return {"status": "blocked" if unknown or unsuitable else "needs_assets" if missing else "ready",
            "missing": missing, "missingSizeBytes": needed, "unknownDependencies": unknown,
            "unsuitableReason": unsuitable[0] if unsuitable else None, "assetCount": len(dedup),
            "ramAvailableBytes": ram, "vramAvailableBytes": vram, "diskFreeBytes": drive.free,
            "modelRoot": str(models_root), "preservesModelSelection": True, "quantizationChanged": False}


async def _json_request(request):
    if request.content_type != "application/json":
        raise ValueError("Expected an application/json workflow prompt.")
    data = bytearray()
    origin = request.headers.get("Origin")
    if origin:
        parsed = urlparse(origin)
        host = (parsed.hostname or "").lower()
        actual_host = request.host.rsplit(":", 1)[0].strip("[]").lower()
        actual_port = request.url.port or (443 if request.url.scheme == "https" else 80)
        origin_port = parsed.port or (443 if parsed.scheme == "https" else 80)
        if parsed.scheme != request.url.scheme or host != actual_host or origin_port != actual_port or host not in {"localhost", "127.0.0.1", "::1"}:
            raise PermissionError("Origin is not the local ComfyUI host")
    else:
        peer = (request.transport.get_extra_info("peername") if request.transport else None)
        peer_host = str(peer[0]).strip("[]").lower() if peer else ""
        if peer_host and peer_host not in {"localhost", "127.0.0.1", "::1"}:
            raise PermissionError("request peer is not loopback")
    async for chunk in request.content.iter_chunked(65536):
        if len(data) + len(chunk) > _MAX_BODY:
            raise ValueError("Request body exceeds 2 MiB.")
        data.extend(chunk)
    payload = json.loads(data)
    if not isinstance(payload, dict) or "prompt" not in payload:
        raise ValueError("A workflow prompt is required.")
    return payload["prompt"]


async def _handle_plan(request):
    try:
        return _web.json_response(_plan(await _json_request(request)))
    except PermissionError as exc:
        return _web.json_response({"status": "blocked", "error": str(exc)}, status=403)
    except Exception as exc:
        return _web.json_response({"status": "blocked", "error": str(exc)}, status=400)


async def _handle_status(request):
    return _web.json_response({"status": "ok", "service": "ai-station-workflow-assets", "maxNodes": _MAX_NODES, "maxAssets": _MAX_ASSETS})


async def _handle_prepare(request):
    global _prepare_lock
    try:
        prompt = await _json_request(request)
        plan = _plan(prompt)
        if plan["status"] == "blocked" or plan["unknownDependencies"]:
            return _web.json_response(plan, status=409)
        if not plan["missing"]:
            return _web.json_response(plan)
        if _prepare_lock is None:
            _prepare_lock = asyncio.Lock()
        async with _prepare_lock:
            root = _root()
            # Another browser tab may have prepared these assets while this
            # request waited for the lock; never download from a stale plan.
            plan = _plan(prompt)
            if plan["status"] == "blocked" or plan["unknownDependencies"]:
                return _web.json_response(plan, status=409)
            script = root / "install" / "windows" / "Manage-AIStationModels.ps1"
            powershell = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "WindowsPowerShell" / "v1.0" / "powershell.exe"
            results = []
            for asset in plan["missing"]:
                proc = await asyncio.create_subprocess_exec(str(powershell), "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "RemoteSigned", "-File", str(script), "-InstallRoot", str(root), "-Action", "MediaDownload", "-AssetId", asset["id"], "-Resume", stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
                out, err = await proc.communicate()
                if proc.returncode:
                    return _web.json_response({"status": "blocked", "error": f"download failed for {asset['id']}: {(err or out).decode(errors='replace')[-1000:]}", "plan": plan}, status=502)
                results.append(json.loads(out.decode("utf-8-sig")))
            final = _plan(prompt)
            final["downloads"] = results
            return _web.json_response(final)
    except PermissionError as exc:
        return _web.json_response({"status": "blocked", "error": str(exc)}, status=403)
    except Exception as exc:
        return _web.json_response({"status": "blocked", "error": str(exc)}, status=400)


try:
    from aiohttp import web as _web  # type: ignore
    from server import PromptServer  # type: ignore
    _routes = PromptServer.instance.routes
    _routes.get("/ai-station/workflow-assets/status")(_handle_status)
    _routes.post("/ai-station/workflow-assets/plan")(_handle_plan)
    _routes.post("/ai-station/workflow-assets/prepare")(_handle_prepare)
except Exception:
    # Importing this package for static tooling must remain harmless.
    _web = None
