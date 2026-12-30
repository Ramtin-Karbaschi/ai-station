"""Probe three concurrent Continue-style OpenAI SSE requests.

This is intentionally a standalone smoke probe: it does not start services,
write configuration, or use a proxy.  It is useful after the native supervisor
has published its ``chatRoutes`` state and a gateway is ready.
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import sys
import threading
import time
from collections import Counter
import urllib.error
import urllib.parse
import urllib.request
from typing import Any


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # type: ignore[override]
        return None


OPENER = urllib.request.build_opener(
    urllib.request.ProxyHandler({}), NoRedirect()
)


def request_json(url: str, *, key: str | None, timeout: float) -> Any:
    headers = {"Accept": "application/json"}
    if key:
        headers["Authorization"] = f"Bearer {key}"
    request = urllib.request.Request(url, headers=headers)
    with OPENER.open(request, timeout=timeout) as response:
        return json.load(response)


def route_map(state_path: str | None) -> dict[str, dict[str, Any]]:
    if not state_path:
        return {}
    state = json.loads(pathlib.Path(state_path).read_text(encoding="utf-8"))
    routes = state.get("chatRoutes", {})
    if isinstance(routes, list):
        return {str(row.get("alias")): row for row in routes if isinstance(row, dict)}
    return routes if isinstance(routes, dict) else {}


def slot_snapshot(port: int, alias: str, timeout: float) -> dict[str, Any]:
    encoded = urllib.parse.quote(alias, safe="")
    url = f"http://127.0.0.1:{port}/slots?model={encoded}"
    try:
        payload = request_json(url, key=None, timeout=min(timeout, 2.0))
        rows = payload if isinstance(payload, list) else payload.get("data", payload)
        rows = rows if isinstance(rows, list) else []
        busy = sum(1 for row in rows if isinstance(row, dict) and row.get("is_processing"))
        return {"ok": True, "slots": len(rows), "busy": busy}
    except Exception as exc:  # noqa: BLE001 - evidence should retain probe failures
        return {"ok": False, "error": type(exc).__name__}


def read_sse(response: Any, result: dict[str, Any], timeout: float) -> None:
    deadline = time.monotonic() + timeout
    result["first_data"] = None
    result["done"] = None
    result["chunks"] = 0
    result["text"] = ""
    result["models"] = []
    try:
        while time.monotonic() < deadline:
            line = response.readline()
            if not line:
                break
            if not line.startswith(b"data:"):
                continue
            data = line[5:].strip()
            if data == b"[DONE]":
                result["done"] = time.monotonic()
                break
            try:
                event = json.loads(data)
            except json.JSONDecodeError:
                continue
            result["chunks"] += 1
            if isinstance(event.get("model"), str):
                result["models"].append(event["model"])
            choices = event.get("choices", [])
            if choices and isinstance(choices[0], dict):
                delta = choices[0].get("delta", {})
                if isinstance(delta, dict):
                    content = delta.get("content")
                    if content and isinstance(content, str):
                        result["text"] += content
                        if result["first_data"] is None:
                            result["first_data"] = time.monotonic()
    except Exception as exc:  # noqa: BLE001
        result["error"] = type(exc).__name__
    finally:
        if result.get("done") is None:
            result["error"] = result.get("error", "incomplete_sse")
        try:
            response.close()
        except Exception:
            pass


def probe(args: argparse.Namespace) -> tuple[dict[str, Any], int]:
    aliases = args.alias
    if len(aliases) != 3:
        raise ValueError("exactly three --alias values are required")
    key = os.environ.get("AI_STATION_API_KEY", "")
    if not re.fullmatch(r"sk-[A-Za-z0-9_-]{16,}", key):
        raise ValueError("AI_STATION_API_KEY must be an sk- key")
    endpoint = urllib.parse.urlsplit(args.gateway)
    if (endpoint.scheme != "http" or endpoint.hostname != "127.0.0.1" or not endpoint.port
            or endpoint.username or endpoint.query or endpoint.fragment or endpoint.path.rstrip("/") != "/v1"):
        raise ValueError("the test requires a 127.0.0.1 /v1 endpoint")
    routes = route_map(args.state)
    explicit_ports = {}
    for item in args.llama_port:
        if "=" not in item:
            raise ValueError("--llama-port must be ALIAS=PORT")
        alias, port = item.split("=", 1)
        explicit_ports[alias] = int(port)

    results = [{"alias": alias, "first_data": None, "done": None} for alias in aliases]
    barrier = threading.Barrier(3)
    responses: list[Any] = [None, None, None]
    errors: list[str] = []

    def worker(index: int) -> None:
        alias = aliases[index]
        body = json.dumps(
            {
                "model": alias,
                "messages": [{"role": "user", "content": f"Begin with TASK-{index}. Give a long numbered list of steps for planning a neighborhood library opening, with three full sentences for each step."}],
                "max_tokens": args.max_tokens,
                "temperature": 0,
                "stream": True,
            }
        ).encode()
        try:
            barrier.wait(timeout=args.timeout)
            request = urllib.request.Request(
                args.gateway.rstrip("/") + "/chat/completions",
                data=body,
                headers={
                    "Authorization": f"Bearer {key}",
                    "Content-Type": "application/json",
                    "Accept": "text/event-stream",
                },
                method="POST",
            )
            responses[index] = OPENER.open(request, timeout=args.timeout)
            read_sse(responses[index], results[index], args.timeout)
        except Exception as exc:  # noqa: BLE001
            errors.append(f"{alias}:{type(exc).__name__}")
            results[index]["error"] = type(exc).__name__

    threads = [threading.Thread(target=worker, args=(i,), daemon=True) for i in range(3)]
    started = time.monotonic()
    for thread in threads:
        thread.start()
    slot_samples: list[dict[str, Any]] = []
    while any(thread.is_alive() for thread in threads) and time.monotonic() - started < args.timeout:
        sample = {"t": time.monotonic() - started, "routes": {}}
        for alias in set(aliases):
            port = explicit_ports.get(alias)
            row = routes.get(alias, {}) if isinstance(routes, dict) else {}
            if port is None and isinstance(row, dict):
                port = row.get("port") or row.get("serverPort")
            if port:
                sample["routes"][alias] = slot_snapshot(int(port), alias, args.timeout)
        if sample["routes"]:
            slot_samples.append(sample)
        time.sleep(0.05)
    for thread in threads:
        thread.join(timeout=0.1)

    first = [row["first_data"] for row in results if row.get("first_data") is not None]
    done = [row["done"] for row in results if row.get("done") is not None]
    overlap = bool(len(first) == 3 and len(done) == 3 and max(first) < min(done))
    key_leaked = key in json.dumps({"results": results, "slots": slot_samples})
    required = Counter(aliases)
    busy_overlap = any(all(sample["routes"].get(alias, {}).get("busy", 0) >= count
                           for alias, count in required.items()) for sample in slot_samples)
    busy_peak = {
        alias: max((sample["routes"].get(alias, {}).get("busy", 0) for sample in slot_samples), default=0)
        for alias in required
    }
    evidence = {
        "aliases": aliases,
        "authenticated": not bool(errors),
        "streams": [
            {"alias": row["alias"], "chunks": row.get("chunks", 0), "complete": row.get("done") is not None,
             "response_nonempty": bool(row.get("text")),
             "response_models": sorted(set(row.get("models", [])))}
            for i, row in enumerate(results)
        ],
        "overlap": overlap,
        "slot_overlap": busy_overlap,
        "busy_peak": busy_peak,
        "credential_leaked": key_leaked,
        "errors": errors,
    }
    ok = (
        overlap
        and all(row.get("done") is not None and row.get("text") and row["alias"] in row["models"] for row in results)
        and (not (args.state or args.llama_port) or busy_overlap)
        and not key_leaked
    )
    return evidence, 0 if ok else 1


def continue_evidence(extension_root: str | None) -> dict[str, Any]:
    roots = [pathlib.Path(extension_root)] if extension_root else []
    home = pathlib.Path(os.environ.get("USERPROFILE", pathlib.Path.home()))
    roots += list((home / ".vscode" / "extensions").glob("continue.continue-*") )
    roots += list((home / ".vscode-insiders" / "extensions").glob("continue.continue-*") )
    found = []
    for root in roots:
        if not root.is_dir():
            continue
        version = root.name.rsplit("-", 1)[-1]
        referenced = False
        for path in root.rglob("*.js"):
            try:
                if b"CONTINUE_GLOBAL_DIR" in path.read_bytes():
                    referenced = True
                    break
            except OSError:
                continue
        found.append({"version": version, "path_name": root.name, "references_global_dir": referenced})
    return {"found": bool(found), "extensions": found}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--gateway", required=True, help="Gateway base, e.g. http://127.0.0.1:4000/v1")
    parser.add_argument("--alias", action="append", required=True)
    parser.add_argument("--llama-port", action="append", default=[], help="ALIAS=PORT; repeat as needed")
    parser.add_argument("--state", help="chat-servers.json containing chatRoutes")
    parser.add_argument("--continue-extension", help="Installed Continue extension root to inspect")
    parser.add_argument("--timeout", type=float, default=30)
    parser.add_argument("--max-tokens", type=int, default=64)
    args = parser.parse_args()
    try:
        evidence, code = probe(args)
    except Exception as exc:  # noqa: BLE001
        print(json.dumps({"ok": False, "error": str(exc), "continue": continue_evidence(args.continue_extension)}, separators=(",", ":")))
        return 2
    evidence["continue"] = continue_evidence(args.continue_extension)
    evidence["ok"] = code == 0
    print(json.dumps(evidence, separators=(",", ":")))
    return code


if __name__ == "__main__":
    sys.exit(main())
