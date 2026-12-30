"""Add live, capacity-checked chat discovery to the local LiteLLM app."""

import argparse
import asyncio
import hmac
import json
import os
from pathlib import Path
import subprocess
import time

import httpx
from starlette.requests import Request
from starlette.responses import JSONResponse, StreamingResponse


def error(message, status):
    return JSONResponse({"error": {"message": message, "type": "local_model_error"}}, status)


class ChatCatalog:
    def __init__(self, app, install_root, worker):
        self.app = app
        self.root = Path(install_root)
        self.receipt = self.root / "state" / "windows" / "chat-servers.json"
        self.worker = Path(worker)
        self.powershell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
        self.api_token = ("Bearer " + os.environ["AI_STATION_API_KEY"]).encode()
        self.router_token = "Bearer " + os.environ["AI_STATION_ROUTER_KEY"]
        self.lock = asyncio.Lock()
        self.next_refresh = 0
        self.busy_model = None
        self.in_flight = 0

    def state(self):
        return json.loads(self.receipt.read_text(encoding="utf-8-sig"))

    async def run_worker(self, *arguments):
        process = await asyncio.create_subprocess_exec(
            str(self.powershell), "-NoProfile", "-NonInteractive", "-File", str(self.worker),
            "-InstallRoot", str(self.root), *arguments, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL, creationflags=subprocess.CREATE_NO_WINDOW,
        )
        try:
            output, _ = await asyncio.wait_for(process.communicate(), timeout=240)
        except (asyncio.TimeoutError, asyncio.CancelledError):
            if process.returncode is None:
                process.kill()
                await process.wait()
            raise
        result = json.loads(output)
        if process.returncode or not result.get("ok"):
            raise ValueError(result.get("error", "The local model operation failed."))

    async def refresh(self):
        if time.monotonic() >= self.next_refresh:
            self.next_refresh = time.monotonic() + 15
            await self.run_worker("-Action", "Refresh")

    async def models(self):
        async with self.lock:
            try:
                await self.refresh()
            except (OSError, TimeoutError, ValueError):
                # The last committed catalog can still serve requests.
                pass
            state = self.state()
        chat = [
            {"id": row["alias"], "object": "model", "owned_by": "ai-station",
             "meta": {"n_ctx": row["contextSize"]}}
            for row in state["chatRoutes"]
        ]
        return JSONResponse({"object": "list", "data": chat + state.get("serviceModels", [])})

    async def prepare_chat(self, request):
        try:
            body = await request.json()
            alias = body["model"]
            if not isinstance(alias, str) or not 0 < len(alias) <= 240:
                raise ValueError
        except (KeyError, TypeError, ValueError):
            return error("Choose a model from the local chat catalog.", 400)
        try:
            async with self.lock:
                state = self.state()
                route = next((row for row in state["chatRoutes"] if row["alias"] == alias), None)
                if route is None:
                    await self.refresh()
                    state = self.state()
                    route = next((row for row in state["chatRoutes"] if row["alias"] == alias), None)
                if route is None:
                    return error("This model is not available in the local chat catalog.", 404)
                if self.in_flight and self.busy_model != route["server"]:
                    return error("Another model is responding. Retry when its requests finish.", 409)
                if not self.in_flight:
                    await self.run_worker("-Action", "Select", "-Alias", route["alias"])
                self.busy_model = route["server"]
                self.in_flight += 1
        except (OSError, TimeoutError, ValueError) as exc:
            return error(str(exc) or "The model could not be prepared before the timeout.", 503)

        body["model"] = route["server"]
        return body, int(state["routerPort"])

    async def chat(self, request, scope, receive, send):
        result = await self.prepare_chat(request)
        if isinstance(result, JSONResponse):
            await result(scope, receive, send)
            return
        body, port = result
        try:
            async with httpx.AsyncClient(timeout=httpx.Timeout(300, connect=5), trust_env=False) as client:
                try:
                    context = client.stream(
                        "POST", f"http://127.0.0.1:{port}/v1/chat/completions",
                        headers={"Authorization": self.router_token}, json=body,
                    )
                    upstream = await context.__aenter__()
                except httpx.HTTPError:
                    await error("The local inference service did not respond.", 502)(scope, receive, send)
                    return
                try:
                    response = StreamingResponse(upstream.aiter_bytes(), status_code=upstream.status_code,
                                                 media_type=upstream.headers.get("content-type"))
                    await response(scope, receive, send)
                finally:
                    await context.__aexit__(None, None, None)
        finally:
            self.in_flight -= 1

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http" and self.receipt.is_file():
            path = scope["path"]
            request = Request(scope, receive)
            authorized = hmac.compare_digest(request.headers.get("authorization", "").encode(), self.api_token)
            if authorized and request.method == "GET" and path in ("/models", "/v1/models"):
                await (await self.models())(scope, receive, send)
                return
            if authorized and request.method == "POST" and path in ("/chat/completions", "/v1/chat/completions"):
                await self.chat(request, scope, receive, send)
                return
        await self.app(scope, receive, send)


def main():
    import uvicorn
    from litellm.proxy.proxy_server import app

    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--install-root", required=True)
    args = parser.parse_args()
    worker = Path(__file__).resolve().parents[1] / "Sync-AIStationChatCatalog.ps1"
    app.add_middleware(ChatCatalog, install_root=args.install_root, worker=worker)
    uvicorn.run(app, host="127.0.0.1", port=args.port, access_log=False)


if __name__ == "__main__":
    main()
