"""Loopback ComfyUI status and opt-in generation through stdio MCP."""

import argparse
import http.client
import json
from pathlib import Path
from uuid import UUID


WORKFLOWS = {
    "z-image-turbo-text-to-image": {
        "diffusion_models": ["z_image_turbo_nvfp4.safetensors"],
        "text_encoders": ["qwen_3_4b_fp4_mixed.safetensors"],
        "vae": ["ae.safetensors"],
    },
    "ace-step-1.5-text-to-music": {"checkpoints": ["ace_step_1.5_turbo_aio.safetensors"]},
    "ltx25-text-to-video": {
        "diffusion_models": ["ltx-2.5-22b-distilled-transformer-nvfp4.safetensors"],
        "text_encoders": ["gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors"],
        "vae": ["ltx-2.5-audio-vae-bf16.safetensors", "ltx-2.5-video-vae-bf16.safetensors"],
    },
}
WORKFLOW_ROOT = Path(__file__).resolve().parents[3] / "config/clients/comfyui/workflows"
PROMPT_INPUTS = {
    "z-image-turbo-text-to-image": (("4", "text"), (("6", "seed"),)),
    "ace-step-1.5-text-to-music": (("3", "tags"), (("3", "seed"), ("6", "seed"))),
    "ltx25-text-to-video": (("5", "text"), (("12", "noise_seed"),)),
}
MAX_RESPONSE_BYTES = 1_048_576


def _request(port, path, payload=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5 if payload else 2)
    try:
        if payload is None:
            connection.request("GET", path)
        else:
            connection.request("POST", path, json.dumps(payload).encode(), {"Content-Type": "application/json"})
        response = connection.getresponse()
        if response.status != 200:
            raise ValueError(f"ComfyUI returned HTTP {response.status}")
        data = response.read(MAX_RESPONSE_BYTES + 1)
        if len(data) > MAX_RESPONSE_BYTES:
            raise ValueError("Response exceeded the probe limit")
        return json.loads(data)
    finally:
        connection.close()


def submit_media_workflow(port, workflow, prompt, seed=None):
    if workflow not in PROMPT_INPUTS:
        raise ValueError("Workflow is not allowlisted")
    if not isinstance(prompt, str) or not prompt.strip() or len(prompt) > 1000:
        raise ValueError("Prompt must contain 1 to 1000 characters")
    if seed is not None and (type(seed) is not int or not 0 <= seed <= 2**63 - 1):
        raise ValueError("Seed must be a nonnegative 63-bit integer")
    graph = json.loads((WORKFLOW_ROOT / f"{workflow}.json").read_bytes())["prompt"]
    (node_id, key), seeds = PROMPT_INPUTS[workflow]
    graph[node_id]["inputs"][key] = prompt
    if seed is not None:
        for node_id, key in seeds:
            graph[node_id]["inputs"][key] = seed
    response = _request(port, "/prompt", {"prompt": graph})
    return {"workflow": workflow, "prompt_id": str(UUID(response["prompt_id"]))}


def media_job_status(port, prompt_id):
    prompt_id = str(UUID(prompt_id))
    item = _request(port, f"/history/{prompt_id}").get(prompt_id)
    if item is None:
        return {"prompt_id": prompt_id, "state": "not_in_history"}
    status = item.get("status", {}).get("status_str")
    return {"prompt_id": prompt_id, "state": status if status in {"success", "error"} else "unknown"}


def media_status(port):
    if type(port) is not int or not 1 <= port <= 65535:
        raise ValueError("Port must be an integer between 1 and 65535")
    try:
        stats = _request(port, "/system_stats")
        if not isinstance(stats, dict) or not isinstance(stats.get("devices"), list):
            raise ValueError("Unexpected ComfyUI system statistics")
        folders = {folder for workflow in WORKFLOWS.values() for folder in workflow}
        models = {folder: _request(port, f"/models/{folder}") for folder in sorted(folders)}
        if not all(isinstance(files, list) for files in models.values()):
            raise ValueError("Unexpected ComfyUI model inventory")
    except (OSError, ValueError, http.client.HTTPException):
        return {"healthy": False, "workflows": {}}

    workflows = {}
    for workflow, requirements in WORKFLOWS.items():
        missing = [name for folder, names in requirements.items() for name in names if name not in models[folder]]
        workflows[workflow] = {"models_listed": not missing, "missing_models": missing}
    return {"healthy": True, "workflows": workflows}


def main():
    try:
        from mcp.server import MCPServer
    except ImportError:
        from mcp.server.fastmcp import FastMCP as MCPServer

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8188)
    parser.add_argument("--enable-submission", action="store_true")
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535")
    server = MCPServer("ai-station-media")

    @server.tool()
    def check_media_status() -> dict:
        """Check whether local ComfyUI is up and lists the selected media weights."""
        return media_status(args.port)

    if args.enable_submission:
        @server.tool()
        def submit_media(workflow: str, prompt: str, seed: int | None = None) -> dict:
            """Start one local media job with a workflow listed by check_media_status."""
            return submit_media_workflow(args.port, workflow, prompt, seed)

        @server.tool()
        def check_media_job(prompt_id: str) -> dict:
            """Check whether a local media job has completed."""
            return media_job_status(args.port, prompt_id)

    server.run(transport="stdio")


if __name__ == "__main__":
    main()
