"""Run managed Open WebUI and keep connected model selectors current."""

import argparse
import asyncio
from contextlib import asynccontextmanager, suppress
import os
from pathlib import Path
from urllib.parse import urlsplit

import httpx


async def watch_models(base_url, key, notify):
    previous = None
    await asyncio.sleep(5)
    async with httpx.AsyncClient(timeout=15, trust_env=False) as client:
        while True:
            try:
                response = await client.get(base_url + "/models", headers={"Authorization": f"Bearer {key}"})
                response.raise_for_status()
                names = tuple(sorted(row["id"] for row in response.json()["data"]))
                if names != previous:
                    await notify()
                    previous = names
            except (httpx.HTTPError, ValueError, TypeError, KeyError):
                # Keep the last list until local inference becomes available again.
                pass
            await asyncio.sleep(20)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--stop-file", type=Path)
    args = parser.parse_args()
    os.environ["FROM_INIT_PY"] = "true"
    base_url = os.environ["OPENAI_API_BASE_URLS"].rstrip("/")
    endpoint = urlsplit(base_url)
    if endpoint.scheme != "http" or endpoint.hostname != "127.0.0.1" or endpoint.path != "/v1":
        raise ValueError("Managed Open WebUI requires the local AI Station gateway.")
    key = os.environ["OPENAI_API_KEYS"]

    import uvicorn
    from open_webui.env import UVICORN_WS_PER_MESSAGE_DEFLATE
    from open_webui.main import app
    from open_webui.socket.main import sio

    original_lifespan = app.router.lifespan_context

    async def notify():
        # Open WebUI uses this event to refresh model contributions in open Tether tabs.
        await sio.emit("events", {"data": {"type": "machines:changed"}})

    @asynccontextmanager
    async def lifespan(application):
        async with original_lifespan(application):
            worker = asyncio.create_task(watch_models(base_url, key, notify))
            try:
                yield
            finally:
                worker.cancel()
                with suppress(asyncio.CancelledError):
                    await worker

    app.router.lifespan_context = lifespan
    class ManagedServer(uvicorn.Server):
        async def on_tick(self, counter):
            if args.stop_file is not None and args.stop_file.is_file():
                self.should_exit = True
            return await super().on_tick(counter)

    config = uvicorn.Config(app, host="127.0.0.1", port=args.port, loop="none",
                            ws_per_message_deflate=UVICORN_WS_PER_MESSAGE_DEFLATE,
                            timeout_graceful_shutdown=8)
    ManagedServer(config).run()


if __name__ == "__main__":
    main()
