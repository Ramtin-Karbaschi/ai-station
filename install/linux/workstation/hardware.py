"""Select a local inference runtime and guard model capacity."""

import json
import re
import shutil
import subprocess


CUDA_IMAGE = "ghcr.io/ggml-org/llama.cpp@sha256:a59de71babca99f2f7c315d003e62ec13eb9627de139196e6837ebafe3c5fa92"
CPU = {"backend": "cpu"}
MIB = 1024**2
CONTEXT_PER_SLOT = 2048
OS_RESERVE = 600


def query(args, timeout=5, *, include_stderr=False):
    try:
        result = subprocess.run(args, timeout=timeout, capture_output=True, text=True, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    if result.returncode != 0:
        return ""
    return result.stdout + result.stderr if include_stderr else result.stdout


def nvidia_devices():
    output = query(["nvidia-smi", "--query-gpu=uuid,memory.free,compute_cap", "--format=csv,noheader,nounits"])
    devices = {}
    for line in output.splitlines():
        match = re.fullmatch(r"(GPU-[a-fA-F0-9-]{36}),\s*(\d+),\s*(\d+)\.(\d+)", line.strip())
        if match and (int(match[3]), int(match[4])) >= (7, 5):
            devices[match[1]] = int(match[2])
    return devices


def select(policy, *, probe):
    if policy == "cpu" or shutil.which("nvidia-smi") is None:
        return require_cuda(policy)
    devices = nvidia_devices()
    if not devices:
        return require_cuda(policy)
    response = query(["docker", "info", "--format", "{{json .Runtimes}}"])
    try:
        runtimes = json.loads(response or "{}") or {}
    except json.JSONDecodeError:
        runtimes = {}
    if "nvidia" not in runtimes:
        return require_cuda(policy)
    device = max(devices, key=devices.get)
    free = devices[device]
    if free < 2048:
        return require_cuda(policy)
    if probe:
        print("Checking the NVIDIA runtime for AI Station...", flush=True)
        output = query(["docker", "run", "--rm", "--network", "none", "--read-only",
                        "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
                        "--gpus", f"device={device}", CUDA_IMAGE, "--list-devices"], timeout=480, include_stderr=True)
        if not re.search(r"^\s*CUDA0:", output, re.MULTILINE):
            return require_cuda(policy)
    return {"backend": "cuda", "device": device, "free_mib": free}


def require_cuda(policy):
    if policy == "cuda":
        raise ValueError("No compatible CUDA device with 2 GiB free and a working NVIDIA Docker runtime was found.")
    return CPU.copy()


def weights_mib(model):
    return (model["size"] + MIB - 1) // MIB


def inference_memory(model, slots):
    kv = model.get("layout", {}).get("KvBytesPerToken", 32768)
    kv_mib = (kv * CONTEXT_PER_SLOT * slots + MIB - 1) // MIB
    return weights_mib(model) + max(kv_mib, 96 * (slots - 1))


def gpu_need(model, slots):
    return inference_memory(model, slots) + 1450


def choose_model(catalog, compute, ram_mib, slots):
    gpu_mib = compute.get("free_mib", 0)
    candidates = [
        model for model in catalog
        if inference_memory(model, slots) + 1300 + OS_RESERVE <= ram_mib
        and (gpu_mib >= gpu_need(model, slots) if gpu_mib else weights_mib(model) <= 4600)
    ]
    return candidates[-1] if candidates else catalog[0]
