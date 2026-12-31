#!/usr/bin/env python3
from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import os
import re
import subprocess
import tempfile
import unittest
import urllib.request
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock, patch

import httpx
import yaml
from fastapi import HTTPException

from apps.gateway.app import main as gateway_main
from apps.voice.webui.patch_model_discovery import patch_text
from apps.voice.webui import patch_computer_use
from apps.voice.webui import patch_model_picker
from apps.voice.webui.patch_tether_browser_permissions import patch_text as patch_tether_permissions


ROOT = Path(__file__).resolve().parents[1]


class ComputerUseContractTests(unittest.IsolatedAsyncioTestCase):
    async def test_browser_prefers_interactive_mode_with_safe_proxy_fallback(self) -> None:
        proxy = {"id": "a" * 32, "token": "original", "mode": "proxy", "chrome_available": True}
        chrome = {**proxy, "token": "updated", "mode": "chrome"}
        response = SimpleNamespace(status=200, json=AsyncMock(return_value=chrome))
        context = AsyncMock()
        context.__aenter__.return_value = response
        session = SimpleNamespace(patch=Mock(return_value=context))
        namespace = {
            "re": re,
            "aiohttp": SimpleNamespace(ClientError=OSError, ClientTimeout=lambda **kwargs: kwargs),
            "AIOHTTP_CLIENT_SESSION_SSL": None,
            "RelayInterrupted": ConnectionError,
        }
        exec(patch_computer_use.START_CHROME, namespace)
        open_browser = namespace["start_tether_chrome_session"]
        args = (session, "tether://device", {"X-Session-Id": "chat"}, {})
        self.assertEqual(await open_browser(proxy, *args), chrome)
        self.assertEqual(session.patch.call_args.args[0], f"tether://device/browser/sessions/{proxy['id']}")
        self.assertEqual(session.patch.call_args.kwargs["json"], {"mode": "chrome"})
        response.json.return_value = {**proxy, "notice": "internal relay data"}
        fallback = await open_browser(proxy, *args)
        self.assertEqual(fallback["mode"], "proxy")
        self.assertEqual(fallback["token"], proxy["token"])
        self.assertIs(fallback["ai_station_chrome_attempted"], True)
        self.assertIn("Browser mode menu", fallback["ai_station_browser_notice"])
        self.assertNotIn("internal relay data", str(fallback))
        for invalid in ({**chrome, "id": "b" * 32}, {**chrome, "token": True}, None):
            response.json.return_value = invalid
            self.assertEqual(await open_browser(proxy, *args), fallback)
        response.status = 503
        self.assertEqual(await open_browser(proxy, *args), fallback)
        response.status = 200
        response.json.side_effect = ValueError("internal malformed reply")
        self.assertEqual(await open_browser(proxy, *args), fallback)
        context.__aenter__.side_effect = TimeoutError("internal timeout")
        self.assertEqual(await open_browser(proxy, *args), fallback)
        self.assertNotIn("ai_station_chrome_attempted", proxy)
        session.patch.reset_mock()
        unsupported = {**proxy, "chrome_available": False}
        self.assertEqual(await open_browser(unsupported, *args), unsupported)
        session.patch.assert_not_called()

    async def test_saved_device_only_restored_for_owner_and_omitted_machine(self) -> None:
        source = """async def handle(form_data, user, request, chat_id):
    if True:
        existing_chat = await Chats.get_chat_by_id(chat_id) if is_saved_chat_id(chat_id) else None
        return form_data
"""
        chat = SimpleNamespace(user_id="owner", folder_id=None, chat={"machine_id": "tether:paired"})
        available = AsyncMock(return_value=True)
        namespace = {
            "Chats": SimpleNamespace(get_chat_by_id=AsyncMock(return_value=chat)),
            "is_saved_chat_id": bool,
            "machine_id_of": lambda data: data.get("machine_id"),
            "require_chat_folder_machine": AsyncMock(),
            "can_use_machine": available,
            "HTTPException": HTTPException,
        }
        exec(patch_computer_use.insert_after(source, patch_computer_use.CHAT, patch_computer_use.RESTORE), namespace)
        handle = namespace["handle"]
        owner = SimpleNamespace(id="owner")
        self.assertEqual((await handle({"session_id": "socket"}, owner, None, "chat"))["machine_id"], "tether:paired")
        self.assertIsNone((await handle({"session_id": "socket", "machine_id": None}, owner, None, "chat"))["machine_id"])
        self.assertEqual((await handle({"session_id": "socket", "machine_id": "tether:new"}, owner, None, "chat"))["machine_id"], "tether:new")
        self.assertNotIn("machine_id", await handle({"session_id": "socket"}, SimpleNamespace(id="other"), None, "chat"))
        self.assertNotIn("machine_id", await handle({"session_id": "socket", "automation_id": "job"}, owner, None, "chat"))
        self.assertNotIn("machine_id", await handle({}, owner, None, "chat"))
        available.return_value = False
        with self.assertRaises(HTTPException) as error:
            await handle({"session_id": "socket"}, owner, None, "chat")
        self.assertEqual(error.exception.status_code, 409)

    def test_device_guidance_depends_on_actual_tools(self) -> None:
        source = """def discover(machine_id, specs, server_data, system_prompt=None):
    if not system_prompt:
        system_prompt = server_data.get('system_prompt')
    return system_prompt
"""
        namespace: dict = {}
        exec(patch_computer_use.insert_after(source, patch_computer_use.TOOLS, patch_computer_use.GUIDANCE), namespace)
        prompt = namespace["discover"]("tether:paired", [{"name": "list_files"}], {"system_prompt": "Tool scope."})
        self.assertIn("Tool scope.\n\n", prompt)
        self.assertIn("specific directory", prompt)
        self.assertNotIn("find the relevant tab with browser_tabs", prompt)
        browser_prompt = namespace["discover"]("tether:paired", [{"name": "browser_tabs"}], {})
        self.assertIn("session_id", browser_prompt)
        self.assertIn("fresh snapshot", browser_prompt)
        self.assertIn("verify completed actions", browser_prompt)
        self.assertEqual(namespace["discover"]("server", [], {"system_prompt": "Tool scope."}), "Tool scope.")

    def test_browser_open_is_owner_and_chat_scoped_and_requires_browser_tools(self) -> None:
        import textwrap
        from urllib.parse import urlsplit

        namespace = {
            "re": re,
            "urlsplit": urlsplit,
            "is_saved_chat_id": lambda value: bool(value) and not value.startswith(
                ("temporary:", "local:", "channel:", "folder:")
            ),
            "is_temporary_chat_id": lambda value: isinstance(value, str) and value.startswith(
                ("temporary:", "local:")
            ),
            "get_temporary_chat_session_id": lambda value: value.split(":", 1)[1] if ":" in value else None,
        }
        exec(patch_computer_use.BROWSER_OPEN_HELPERS, namespace)
        allowed = namespace["_station_browser_open_allowed"]
        owner = SimpleNamespace(id="owner")
        browser_specs = [{"name": "browser_tabs"}, {"name": "browser_snapshot"}]
        self.assertTrue(allowed("tether:device", {"owner_id": "owner"}, owner, browser_specs, {"chat_id": "saved-chat"}))
        self.assertTrue(allowed("tether:device", {"owner_id": "owner"}, owner, browser_specs, {"chat_id": "temporary:session"}))
        self.assertFalse(allowed("tether:device", {"owner_id": "other"}, owner, browser_specs, {"chat_id": "saved-chat"}))
        self.assertFalse(allowed("server:device", {"owner_id": "owner"}, owner, browser_specs, {"chat_id": "saved-chat"}))
        self.assertFalse(allowed("tether:device", {"owner_id": "owner"}, owner, [{"name": "browser_tabs"}], {"chat_id": "saved-chat"}))
        self.assertFalse(allowed("tether:device", {"owner_id": "owner"}, owner, browser_specs, {}))
        self.assertFalse(allowed("tether:device", {"owner_id": "owner"}, owner, [*browser_specs, {"name": "browser_open"}], {"chat_id": "saved-chat"}))

        machine_tools_source = """import os
import re
from urllib.parse import quote, urlencode
from open_webui.utils.machines import is_machine_ref
from open_webui.utils.chat_id import is_saved_chat_id, is_temporary_chat_id
async def get_machine_tools(request, machine_id, user, extra_params):
    specs = server_data.get('specs', [])
    if not specs:
        raise RuntimeError('no tools')
    for spec in specs:
        async def make_tool_function():
            async def tool_function(**kwargs):
                params = dict(kwargs)
                if fn_name == 'display_file':
                    params.pop('page', None)
                return await execute_tool_server(params=params)
            return tool_function
"""
        patched = patch_computer_use.patch_machine_pause(
            patch_computer_use.patch_machine_browser_open(machine_tools_source)
        )
        self.assertIn("{'browser_tabs', 'browser_snapshot'} <=", patched)
        self.assertIn("extra_params.get('__metadata__', {})", patched)
        self.assertIn("await _station_computer_use_paused(", patched)
        self.assertIn("'status': 'paused'", patched)
        self.assertIn("if fn_name == 'browser_open' and station_browser_open:", patched)
        self.assertIn("browser_session = await get_machine_json(", patched)
        self.assertIn("request, user, call_metadata, '/browser/sessions'", patched)

        for target in (
            "https://example.com/path?q=1",
            "http://127.0.0.1:8080/",
        ):
            self.assertEqual(namespace["_station_browser_open_target"](target), target)
        for target in (
            "javascript:alert(1)", "file:///etc/passwd", "https://user:pass@example.com",
            "https://example.com:99999", "https://example.com/has space", "https://example.com\\\\evil",
            "https://example.com/" + "a" * 2048,
        ):
            self.assertIsNone(namespace["_station_browser_open_target"](target), target)

        branch = textwrap.indent(textwrap.dedent(patch_computer_use.BROWSER_OPEN_CALL), "    ")
        source = "async def invoke(request, user, metadata, machine_id, kwargs):\n" + branch + "\n    return await execute_tool_server()\n"
        calls = []

        async def get_machine_json(request, user, metadata, path, *, method="GET", body=None):
            calls.append((metadata, path, method, body))
            if method == "POST":
                return {"id": "a" * 32, "mode": "proxy", "chrome_available": True, "token": "secret"}
            return {"id": "a" * 32, "mode": "chrome", "token": "secret"}

        runtime = {
            **namespace,
            "asyncio": asyncio,
            "os": os,
            "station_browser_open": True,
            "fn_name": "browser_open",
            "execute_tool_server": AsyncMock(return_value={"status": "native"}),
            "get_machine_json": get_machine_json,
        }
        exec(source, runtime)
        result = asyncio.run(
            runtime["invoke"]("request", owner, {"chat_id": "saved-chat"}, "tether:device", {"url": "https://example.com"})
        )
        self.assertEqual(result, {"status": "opened", "session_id": "a" * 32, "mode": "chrome"})
        self.assertNotIn("token", result)
        self.assertEqual(calls[0][1:], ("/browser/sessions", "POST", {"url": "https://example.com"}))
        self.assertEqual(calls[1][1:], (f"/browser/sessions/{'a' * 32}", "PATCH", {"mode": "chrome"}))
        self.assertEqual(calls[0][0], {"chat_id": "saved-chat", "machine_id": "tether:device"})

        calls.clear()
        runtime["station_browser_open"] = False
        native = asyncio.run(
            runtime["invoke"]("request", owner, {"chat_id": "saved-chat"}, "tether:device", {"url": "https://example.com"})
        )
        self.assertEqual(native, {"status": "native"})
        self.assertEqual(calls, [])
        runtime["station_browser_open"] = True

        calls.clear()
        invalid = asyncio.run(
            runtime["invoke"]("request", owner, {"chat_id": "saved-chat"}, "tether:device", {"url": "https://user:pass@example.com"})
        )
        self.assertEqual(invalid, {"status": "invalid_url"})
        self.assertEqual(calls, [])

        calls.clear()
        async def proxy_fallback(request, user, metadata, path, *, method="GET", body=None):
            calls.append((path, method))
            return {"id": "b" * 32, "mode": "proxy", "chrome_available": True, "token": "secret"} if method == "POST" else None

        runtime["get_machine_json"] = proxy_fallback
        fallback = asyncio.run(
            runtime["invoke"]("request", owner, {"chat_id": "saved-chat"}, "tether:device", {"url": "https://example.com"})
        )
        self.assertEqual(fallback["mode"], "proxy")
        self.assertIn("Switch this session to Chrome", fallback["notice"])
        self.assertEqual(calls, [("/browser/sessions", "POST"), (f"/browser/sessions/{'b' * 32}", "PATCH")])

    async def test_pause_flag_is_owner_and_saved_chat_scoped(self) -> None:
        chat = SimpleNamespace(user_id="owner", chat={"ai_station_computer_use_paused": True})
        chats = SimpleNamespace(
            get_chat_by_id=AsyncMock(return_value=chat),
            has_chat_access=AsyncMock(return_value=True),
        )
        namespace = {
            "Chats": chats,
            "is_saved_chat_id": lambda value: value == "saved-chat",
            "json": json,
        }
        exec(patch_computer_use.MACHINE_PAUSE_HELPERS, namespace)
        paused = namespace["_station_computer_use_paused"]
        owner = SimpleNamespace(id="owner")
        self.assertTrue(await paused(owner, {"chat_id": "saved-chat"}))
        self.assertTrue(await paused(SimpleNamespace(id="other"), {"chat_id": "saved-chat"}))
        chat.chat = {"ai_station_computer_use_paused": False}
        self.assertFalse(await paused(SimpleNamespace(id="other"), {"chat_id": "saved-chat"}))
        chats.has_chat_access.return_value = False
        self.assertTrue(await paused(SimpleNamespace(id="stranger"), {"chat_id": "saved-chat"}))
        self.assertFalse(await paused(owner, {"chat_id": "temporary:session"}))
        self.assertFalse(await paused(owner, {"chat_id": "saved-chat"}))
        chats.get_chat_by_id.return_value = None
        self.assertTrue(await paused(owner, {"chat_id": "saved-chat"}))

    def test_computer_use_controls_write_only_chat_scoped_pause_flag(self) -> None:
        script = patch_computer_use.COMPUTER_USE_CONTROL_SCRIPT
        self.assertIn("^\\/c\\/([0-9a-f]", script)
        self.assertIn("/api/v1/chats/${encodeURIComponent(id)}", script)
        self.assertIn("method, headers, credentials: 'same-origin'", script)
        self.assertIn("{ chat: { ai_station_computer_use_paused: !paused } }", script)
        self.assertIn("In-flight actions may finish.", script)

    def test_browser_assets_skip_only_a_handled_auto_attempt_and_show_notice(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            build = Path(directory)
            api = build / patch_computer_use.BROWSER_API_CHUNK
            ui = build / patch_computer_use.BROWSER_UI_CHUNK
            index = build / "index.html"
            api.parent.mkdir(parents=True)
            api_source = patch_computer_use.BROWSER_RETRY + 'Wa(e,n.id,{mode:"chrome"})'
            api.write_text(api_source, encoding="utf-8")
            ui.write_text(patch_computer_use.BROWSER_NOTICE + 'dl(e(ee),e(K).id,{mode:ce,url:e(xe)})', encoding="utf-8")
            index.write_text(
                'import("/_app/station-0123456789abcdef/immutable/entry/start.js"),'
                'import("/_app/station-0123456789abcdef/immutable/entry/app.js")',
                encoding="utf-8",
            )
            sha = hashlib.sha256(api_source.encode()).hexdigest()
            with patch.object(patch_computer_use, "BROWSER_API_SHA256", sha):
                patch_computer_use.patch_browser_assets(build)
            self.assertIn('n.mode==="chrome"||n.ai_station_chrome_attempted===true', api.read_text(encoding="utf-8"))
            ui_source = ui.read_text(encoding="utf-8")
            self.assertIn('r(Y,ye.ai_station_browser_notice)', ui_source)
            self.assertIn('dl(e(ee),e(K).id,{mode:ce,url:e(xe)})', ui_source)

    def test_computer_use_control_assets_are_chat_scoped_and_replayable(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            build = Path(directory)
            (build / "_app" / "immutable").mkdir(parents=True)
            index = build / "index.html"
            index.write_text('import("/_app/immutable/entry/start.js")</body>', encoding="utf-8")
            patch_computer_use.patch_computer_use_controls(build)
            first = index.read_text(encoding="utf-8")
            patch_computer_use.patch_computer_use_controls(build)
            self.assertEqual(first, index.read_text(encoding="utf-8"))
            script = (build / "ai-station-computer-use.js").read_text(encoding="utf-8")
            self.assertIn("machine_id?.startsWith('tether:')", script)
            self.assertIn("panel.hidden = true;\n      document.body.appendChild(panel)", script)
            self.assertIn("^\\/c\\/([0-9a-f]", script)
            self.assertIn("panel.hidden = true", script)
            self.assertIn("if (generation !== requestGeneration || activeId !== id) return", script)
            self.assertIn("In-flight actions may finish.", script)
            self.assertIn("/api/v1/chats/${encodeURIComponent(id)}", script)
            self.assertIn("{ chat: { ai_station_computer_use_paused: !paused } }", script)
            self.assertEqual(len(list((build / "_app").glob("station-*/immutable"))), 1)
            self.assertNotIn("station-0123456789abcdef", index.read_text(encoding="utf-8"))
            self.assertIn("ai-station-computer-use.js", index.read_text(encoding="utf-8"))
            self.assertIn("Resume computer use", (build / "ai-station-computer-use.js").read_text(encoding="utf-8"))
            self.assertEqual(len(list(build.glob("_app/station-*/immutable"))), 1)


class WebUIModelPickerAssetTests(unittest.TestCase):
    def test_existing_client_caches_get_new_asset_urls(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            build = Path(directory)
            picker = build / patch_model_picker.PICKER
            picker.parent.mkdir(parents=True)
            picker.write_text("before", encoding="utf-8")
            index = build / "index.html"
            index.write_text(
                'import("/_app/immutable/entry/start.js"),import("/_app/immutable/entry/app.js")',
                encoding="utf-8",
            )
            with patch.object(patch_model_picker, "patch_text", return_value="after"):
                patch_model_picker.patch_build(build)
            html = index.read_text(encoding="utf-8")
            self.assertNotIn(patch_model_picker.ASSET_PREFIX, html)
            alias, = (build / "_app").glob("station-*")
            self.assertIn(f"/_app/{alias.name}/immutable/entry/start.js", html)
            self.assertEqual((alias / "immutable" / "chunks" / picker.name).read_text(encoding="utf-8"), "after")


class WebUIModelDiscoveryTests(unittest.IsolatedAsyncioTestCase):
    async def test_discovers_public_ids_and_labels_by_mode(self) -> None:
        upstream = """async def get_models_request(request=None, url=None, key=None, user=None, config=None):
    if is_anthropic_url(url):
        return await get_anthropic_models(url, key, user=user)
    return await send_get_request(request, f'{url}/models', key, user=user, config=config)
"""
        routes = [
            {"model_name": "custom-text", "model_info": {"mode": "chat", "display_name": "Custom Text"}},
            {"model_name": "custom-text", "model_info": {"mode": "chat"}},
            {"model_name": "other-text", "model_info": {"mode": "chat"}},
            {"model_name": "custom-embedding", "model_info": {"mode": "embedding"}},
        ]
        send = AsyncMock(return_value={"data": routes})
        namespace = {"send_get_request": send, "is_anthropic_url": lambda url: False}
        exec(patch_text(upstream), namespace)
        discover = namespace["get_models_request"]
        response = await discover(url="http://llm-gateway:4000/v1", key="test-key")
        self.assertEqual(response["data"], [
            {"id": "custom-text", "name": "Custom Text"},
            {"id": "other-text", "name": "other-text"},
        ])
        self.assertEqual(send.await_args.args[1], "http://llm-gateway:4000/model/info")
        await discover(url="http://other-provider:8080/v1", key="other-test-key")
        self.assertEqual(send.await_args.args[1], "http://other-provider:8080/v1/models")


class TetherBrowserPermissionTests(unittest.TestCase):
    def test_operator_opt_in_enables_openwebui_auto_permissions_by_default(self) -> None:
        compose = yaml.safe_load((ROOT / "compose.yml").read_text(encoding="utf-8"))
        environment = compose["services"]["open-webui"]["environment"]
        for flag in ("ENABLE_TOOL_PERMISSIONS", "ENABLE_TOOL_PERMISSIONS_AUTO"):
            self.assertEqual(environment[flag], "${" + flag + ":-${AI_STATION_WEBUI_TRUST_TETHER_BROWSER_READS:-false}}")

    def test_only_opted_in_tether_browser_reads_in_auto_mode_skip_review(self) -> None:
        upstream = """import math
def requires_tool_approval(metadata, call, tool, params):
    if metadata['mode'] != 'auto':
        return True
    config = {}
    if True:
        engine = config.get('chat.tool_permissions.auto.engine', '')
        return True
"""
        namespace: dict = {}
        exec(patch_tether_permissions(upstream), namespace)
        requires_approval = namespace["requires_tool_approval"]
        context = {"mode": "auto", "machine_id": "tether:paired"}
        tool = {"type": "terminal", "tool_id": "machine:tether:paired"}
        cases = [
            (context, "browser_tabs", tool, {}, False),
            (context, "browser_snapshot", tool, {"session_id": "test"}, False),
            (context, "browser_open", tool, {"url": "https://example.com"}, True),
            (context, "browser_tabs", tool, {"action": "close"}, True),
            (context, "browser_navigate", tool, {"url": "https://example.com"}, True),
            (context, "desktop_action", tool, {}, True),
            (context, "browser_tabs", {**tool, "tool_id": "machine:tether:other"}, {}, True),
            ({**context, "mode": "ask"}, "browser_tabs", tool, {}, True),
        ]
        with patch.dict(os.environ, {"AI_STATION_WEBUI_TRUST_TETHER_BROWSER_READS": "true"}):
            for metadata, name, resolved_tool, params, expected in cases:
                with self.subTest(name=name, context=metadata, resolved_tool=resolved_tool, params=params):
                    self.assertIs(requires_approval(metadata, {"name": name}, resolved_tool, params), expected)
        with patch.dict(os.environ, {"AI_STATION_WEBUI_TRUST_TETHER_BROWSER_READS": "false"}):
            self.assertTrue(requires_approval(context, {"name": "browser_tabs"}, tool, {}))


CANONICAL_CHAT_MODELS = [
    "Qwen3.8-27B-UD-Q4_K_M",
    "Ornith-1.5-35B-Q4_K_M",
    "Qwen3.8-27B-Reasoning-UD-Q4_K_M",
    "Qwen3.8-27B-Vision-UD-Q4_K_M",
    "LongWriter-Zero-32B-Q4_K_M",
]
CANDIDATE_CHAT_MODELS = ["Qwen4-35B-A3B-Q4_K_M"]
CANONICAL_UTILITY_MODELS = [
    "Qwen3-Embedding-8B-Q4_K_M",
    "Qwen3-Reranker-4B-Q6_K",
]
CANONICAL_AUDIO_MODELS = [
    "ai-station-asr",
    "ai-station-call-asr",
    "ai-station-speech",
]
INVALID_PUBLIC_NAMES = {
    "general-qwen3.6",
    "local-general",
    "local-coder",
    "local-reasoning",
    "local-vision",
    "local-ornith",
    "local-qwen38",
    "local-longwriter",
    "coding-qwen3-coder",
    "coding-qwen3-coder-next",
    "thinking-deepseek-r1",
    "arena-model",
    "Arena Model",
}


class CatalogContractTests(unittest.TestCase):
    def test_general_and_coder_advertise_tools(self) -> None:
        catalog = json.loads(
            (ROOT / "config/model-catalog.json").read_text(encoding="utf-8")
        )
        by_id = {m["id"]: m for m in catalog["models"]}
        self.assertTrue(by_id["general-qwen38-27b"].get("supports_tools"))
        self.assertTrue(by_id["coder-ornith-1_5-35b"].get("supports_tools"))
        self.assertTrue(by_id["general-qwen38-27b"].get("supports_json_schema"))
        self.assertTrue(by_id["coder-ornith-1_5-35b"].get("supports_json_schema"))
        self.assertEqual(by_id["coder-ornith-1_5-35b"]["port"], 8083)
        self.assertEqual(
            by_id["coder-ornith-1_5-35b"]["manifest_id"], "ornith-1.5-35b-q4"
        )
        self.assertEqual(by_id["coder-ornith-1_5-35b"]["alias"], "local-coder")
        self.assertTrue(by_id["coder-ornith-1_5-35b"].get("enabled"))
        self.assertEqual(
            by_id["coder-ornith-1_5-35b"].get("default_system_prefix"), ""
        )
        self.assertNotIn("ornith-1_0-35b", by_id)
        manifest = json.loads(
            (ROOT / "config/model-manifest.json").read_text(encoding="utf-8")
        )
        by_manifest = {m["id"]: m for m in manifest["models"]}
        self.assertEqual(
            by_manifest["ornith-1.5-35b-q4"]["revision"],
            "fbbaed45c2f0e200276ffa51701a24d45dc7f57e",
        )
        self.assertNotIn("ornith-1.0-35b-q4", by_manifest)
        self.assertEqual(by_id["vision-qwen38-27b"]["port"], 8085)
        self.assertEqual(by_id["vision-qwen38-27b"]["alias"], "local-vision")
        self.assertEqual(by_id["vision-qwen38-27b"]["manifest_id"], "qwen38-27b-q4")
        self.assertTrue(by_id["vision-qwen38-27b"].get("supports_tools"))
        self.assertTrue(by_id["vision-qwen38-27b"].get("supports_vision"))
        self.assertTrue(by_id["vision-qwen38-27b"].get("supports_json_schema"))
        self.assertEqual(by_id["vision-qwen38-27b"].get("default_system_prefix"), "")
        self.assertTrue(by_id["vision-qwen38-27b"].get("enabled"))
        self.assertEqual(
            by_manifest["qwen38-27b-q4"]["revision"],
            "4ca720788d1e01f1bff70c033e0d0028fd02e502",
        )
        self.assertEqual(
            by_manifest["qwen38-27b-q4"]["sha256"],
            "322e194ff79741c7baa497c240f677f54b201b0efab44ca8e50f122b39123482",
        )
        self.assertEqual(
            by_manifest["qwen38-27b-mmproj-f16"]["filename"],
            "mmproj-F16.gguf",
        )
        self.assertFalse(
            any(item["id"].startswith("experimental-sglang-qwen") for item in manifest["models"])
        )

    def test_rejected_sglang_overlay_is_absent(self) -> None:
        providers = yaml.safe_load(
            (ROOT / "config/providers.yaml").read_text(encoding="utf-8")
        )
        self.assertNotIn("sglang-general-experimental", providers["providers"])
        self.assertFalse((ROOT / "compose.sglang.experimental.yaml").exists())
        self.assertFalse(
            (ROOT / "scripts/uninstall-sglang-experimental.sh").exists()
        )
        self.assertFalse(
            (ROOT / "benchmarks/configs/sglang-general-experimental.yaml").exists()
        )
        common = (ROOT / "scripts/lib/ai-common.sh").read_text(encoding="utf-8")
        self.assertNotIn("compose.sglang.experimental.yaml", common)

    def test_ornith_provider_is_optional_and_coder_remains(self) -> None:
        providers = yaml.safe_load(
            (ROOT / "config/providers.yaml").read_text(encoding="utf-8")
        )
        ornith = providers["providers"]["llama-cpp-ornith"]
        coder = providers["providers"]["llama-cpp-coder"]
        self.assertEqual(ornith["classification"], "optional_profile")
        self.assertFalse(ornith["experimental"])
        self.assertTrue(ornith["heavy"])
        self.assertEqual(ornith["port"], 8086)
        self.assertEqual(ornith["fallback_provider"], "llama-cpp-general")
        self.assertEqual(ornith["lifecycle_command"], "ai models use ornith")
        self.assertEqual(coder["classification"], "production_default")

        registry = yaml.safe_load(
            (ROOT / "config/registry/models.yaml").read_text(encoding="utf-8")
        )
        self.assertIn("ornith", registry["runtime_policy"]["heavy_profiles"])
        self.assertEqual(registry["runtime_policy"]["max_active_heavy_profiles"], 1)
        self.assertEqual(registry["models"]["local-ornith"]["status"], "compatibility")
        self.assertEqual(registry["models"]["local-coder"]["status"], "production")

    def test_qwen38_provider_is_optional_and_does_not_replace_defaults(self) -> None:
        providers = yaml.safe_load(
            (ROOT / "config/providers.yaml").read_text(encoding="utf-8")
        )
        qwen38 = providers["providers"]["llama-cpp-qwen38"]
        general = providers["providers"]["llama-cpp-general"]
        vision = providers["providers"]["llama-cpp-vision"]
        self.assertEqual(qwen38["classification"], "optional_profile")
        self.assertFalse(qwen38["experimental"])
        self.assertTrue(qwen38["heavy"])
        self.assertEqual(qwen38["port"], 8087)
        self.assertEqual(qwen38["fallback_provider"], "llama-cpp-general")
        self.assertEqual(qwen38["lifecycle_command"], "ai models use qwen38")
        self.assertEqual(general["classification"], "production_default")
        self.assertEqual(vision["classification"], "production_default")

        registry = yaml.safe_load(
            (ROOT / "config/registry/models.yaml").read_text(encoding="utf-8")
        )
        self.assertIn("qwen38", registry["runtime_policy"]["heavy_profiles"])
        self.assertEqual(registry["runtime_policy"]["max_active_heavy_profiles"], 1)
        self.assertEqual(registry["models"]["local-qwen38"]["status"], "compatibility")
        self.assertEqual(registry["models"]["local-general"]["status"], "production")

    def test_qwen38_compose_keeps_vision_mmproj_and_thinking(self) -> None:
        compose = yaml.safe_load(
            (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        )
        cmd = compose["services"]["llm-qwen38"]["command"]
        self.assertIn("--mmproj", cmd)
        self.assertEqual(
            cmd[cmd.index("--mmproj") + 1],
            "/models/${LLM_QWEN38_MMPROJ_FILE:-qwen38/mmproj-f16.gguf}",
        )
        self.assertNotIn("--reasoning", cmd)
        self.assertEqual(
            compose["services"]["llm-qwen38"]["ports"],
            ["127.0.0.1:${QWEN38_LLM_PORT:-8087}:8087"],
        )
        lock = yaml.safe_load(
            (ROOT / "compose.images.lock.yaml").read_text(encoding="utf-8")
        )
        self.assertEqual(
            lock["services"]["llm-qwen38"]["image"],
            lock["services"]["llm-general"]["image"],
        )
        self.assertEqual(
            lock["services"]["asr-qwen3"]["image"],
            lock["services"]["llm-general"]["image"],
        )
        self.assertEqual(lock["services"]["ocr-vl"]["pull_policy"], "build")

    def test_longwriter_provider_is_optional_q4_with_full_offload(self) -> None:
        providers = yaml.safe_load(
            (ROOT / "config/providers.yaml").read_text(encoding="utf-8")
        )
        longwriter = providers["providers"]["llama-cpp-longwriter"]
        self.assertEqual(longwriter["classification"], "optional_profile")
        self.assertFalse(longwriter["experimental"])
        self.assertTrue(longwriter["heavy"])
        self.assertEqual(longwriter["port"], 8088)
        self.assertEqual(longwriter["lifecycle_command"], "ai models use longwriter")
        catalog = json.loads(
            (ROOT / "config/model-catalog.json").read_text(encoding="utf-8")
        )
        by_id = {m["id"]: m for m in catalog["models"]}
        self.assertEqual(by_id["longwriter-zero-32b"]["public_model_id"], "LongWriter-Zero-32B-Q4_K_M")
        self.assertTrue(by_id["longwriter-zero-32b"].get("enabled"))
        self.assertFalse(by_id["longwriter-zero-32b"].get("supports_tools"))
        manifest = json.loads(
            (ROOT / "config/model-manifest.json").read_text(encoding="utf-8")
        )
        by_manifest = {m["id"]: m for m in manifest["models"]}
        self.assertEqual(
            by_manifest["longwriter-zero-32b-q4"]["revision"],
            "4ed85f5410b2a3c16414e9e36e4b9810ee380fb1",
        )
        self.assertEqual(
            by_manifest["longwriter-zero-32b-q4"]["sha256"],
            "b4beb52b144dd8f02f274c3172c642102fe2153cdd0313cae5166ed48c51af67",
        )
        compose = yaml.safe_load(
            (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        )
        cmd = compose["services"]["llm-longwriter"]["command"]
        self.assertEqual(cmd[cmd.index("-ngl") + 1], "${LLM_LONGWRITER_GPU_LAYERS:-999}")
        registry = yaml.safe_load(
            (ROOT / "config/registry/models.yaml").read_text(encoding="utf-8")
        )
        self.assertIn("longwriter", registry["runtime_policy"]["heavy_profiles"])
        self.assertEqual(registry["models"]["local-longwriter"]["status"], "optional")

    def test_ornith_compatibility_profile_matches_coder_capacity(self) -> None:
        compose = yaml.safe_load(
            (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        )
        cmd = compose["services"]["llm-ornith"]["command"]
        self.assertIn("--reasoning", cmd)
        self.assertEqual(cmd[cmd.index("--reasoning") + 1], "auto")
        self.assertIn("--reasoning-budget", cmd)
        self.assertEqual(cmd[cmd.index("--reasoning-budget") + 1], "2048")
        self.assertEqual(cmd[cmd.index("-c") + 1], "${LLM_ORNITH_CONTEXT:-8192}")
        self.assertEqual(cmd[cmd.index("-ngl") + 1], "${LLM_ORNITH_GPU_LAYERS:-999}")
        self.assertEqual(cmd[cmd.index("--cache-type-k") + 1], "${LLM_ORNITH_CACHE_TYPE_K:-q4_0}")

    def test_vision_compose_enables_template_detected_reasoning(self) -> None:
        compose = yaml.safe_load(
            (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        )
        cmd = compose["services"]["llm-vision"]["command"]
        self.assertIn("--mmproj", cmd)
        self.assertIn("--reasoning", cmd)
        self.assertEqual(cmd[cmd.index("--reasoning") + 1], "auto")
        self.assertIn("--reasoning-budget", cmd)
        self.assertEqual(cmd[cmd.index("--reasoning-budget") + 1], "2048")
        self.assertEqual(cmd[cmd.index("-c") + 1], "${VISION_CONTEXT:-16384}")
        general = compose["services"]["llm-general"]["command"]
        self.assertEqual(general[general.index("--reasoning") + 1], "auto")
        self.assertEqual(general[general.index("--n-predict") + 1], "8192")
        self.assertIn("--mmproj", general)
        self.assertIn("--no-mmproj-offload", general)
        catalog = json.loads((ROOT / "config/model-catalog.json").read_text(encoding="utf-8"))
        general_model = next(model for model in catalog["models"] if model["id"] == "general-qwen38-27b")
        self.assertTrue(general_model["supports_vision"])

    def test_reasoning_compose_enables_jinja_for_tools(self) -> None:
        compose = yaml.safe_load(
            (ROOT / "compose.models.yml").read_text(encoding="utf-8")
        )
        cmd = compose["services"]["llm-reasoning"]["command"]
        self.assertIn("--jinja", cmd)

    def test_canonical_public_names_are_synced_across_configs(self) -> None:
        catalog = json.loads(
            (ROOT / "config/model-catalog.json").read_text(encoding="utf-8")
        )
        registry = yaml.safe_load(
            (ROOT / "config/registry/models.yaml").read_text(encoding="utf-8")
        )
        litellm = yaml.safe_load(
            (ROOT / "config/gateway/litellm.yaml").read_text(encoding="utf-8")
        )
        compose = yaml.safe_load((ROOT / "compose.yml").read_text(encoding="utf-8"))

        public_ids = [
            model["public_model_id"]
            for model in catalog["models"]
            if model.get("enabled") is True
        ]
        self.assertEqual(
            public_ids,
            CANONICAL_CHAT_MODELS + CANDIDATE_CHAT_MODELS + CANONICAL_UTILITY_MODELS,
        )

        registry_public_names = [
            registry["models"][alias]["public_name"]
            for alias in [
                "local-general",
                "local-coder",
                "local-reasoning",
                "local-vision",
                "local-longwriter",
                "local-qwen4",
                "local-embedding",
                "local-reranker",
            ]
        ]
        self.assertEqual(
            registry_public_names,
            CANONICAL_CHAT_MODELS + CANDIDATE_CHAT_MODELS + CANONICAL_UTILITY_MODELS,
        )

        litellm_model_names = [entry["model_name"] for entry in litellm["model_list"]]
        self.assertEqual(
            litellm_model_names,
            CANONICAL_CHAT_MODELS + CANDIDATE_CHAT_MODELS + CANONICAL_UTILITY_MODELS + CANONICAL_AUDIO_MODELS,
        )

        self.assertIs(litellm["general_settings"]["cancel_on_disconnect"], True)
        routes = {entry["model_name"]: entry for entry in litellm["model_list"]}
        self.assertEqual(routes["ai-station-asr"]["model_info"]["mode"], "audio_transcription")
        call_asr = routes["ai-station-call-asr"]
        self.assertEqual(call_asr["model_info"]["mode"], "audio_transcription")
        self.assertEqual(call_asr["litellm_params"]["model"], "openai/whisper-call-1")
        self.assertEqual(
            call_asr["litellm_params"]["api_base"],
            "http://host.docker.internal:8888/v1",
        )
        self.assertEqual(call_asr["litellm_params"]["timeout"], 270)
        self.assertEqual(routes["ai-station-speech"]["model_info"]["mode"], "audio_speech")
        self.assertNotIn("ports", compose["services"]["station-voice"])
        audio_env = compose["services"]["open-webui"]["environment"]
        for kind, model in (
            ("STT", "${AI_STATION_CALL_ASR_MODEL:-ai-station-asr}"),
            ("TTS", "ai-station-speech"),
        ):
            self.assertEqual(audio_env[f"AUDIO_{kind}_OPENAI_API_BASE_URL"], "http://llm-gateway:4000/v1")
            self.assertEqual(audio_env[f"AUDIO_{kind}_MODEL"], model)

        openai_configs = json.loads(
            compose["services"]["open-webui"]["environment"]["OPENAI_API_CONFIGS"]
        )
        self.assertNotIn("model_ids", openai_configs["0"])
        webui_default = "${AI_STATION_WEBUI_DEFAULT_MODEL:-" + CANDIDATE_CHAT_MODELS[0] + "}"
        self.assertEqual(
            compose["services"]["open-webui"]["environment"]["DEFAULT_MODELS"],
            webui_default,
        )
        self.assertEqual(
            compose["services"]["open-webui"]["environment"]["DEFAULT_PINNED_MODELS"],
            webui_default,
        )
        self.assertEqual(
            compose["services"]["open-webui"]["environment"][
                "ENABLE_EVALUATION_ARENA_MODELS"
            ],
            "False",
        )

    def test_invalid_and_legacy_names_are_not_exposed_publicly(self) -> None:
        litellm = yaml.safe_load(
            (ROOT / "config/gateway/litellm.yaml").read_text(encoding="utf-8")
        )
        litellm_model_names = {entry["model_name"] for entry in litellm["model_list"]}
        self.assertTrue(INVALID_PUBLIC_NAMES.isdisjoint(litellm_model_names))

    def test_gateway_service_keeps_loopback_bind_with_bridge_proxy(self) -> None:
        unit = (ROOT / "infra/systemd/ai-station-gateway.service").read_text(
            encoding="utf-8"
        )
        self.assertIn("Environment=AI_STATION_GATEWAY_HOST=127.0.0.1", unit)
        self.assertIn(
            "ExecStart=/usr/bin/python3 /opt/ai-station/apps/gateway/host_gateway_runner.py",
            unit,
        )

        verifier = (ROOT / "scripts/verify.sh").read_text(encoding="utf-8")
        self.assertIn("ip -4 -o addr show docker0", verifier)
        self.assertIn('"$allowed_bridge_host:$port"', verifier)
        self.assertNotIn("0.0.0.0:8888", verifier)
        self.assertIn("host.docker.internal", unit)

    def test_chat_models_have_explicit_output_caps(self) -> None:
        litellm = yaml.safe_load(
            (ROOT / "config/gateway/litellm.yaml").read_text(encoding="utf-8")
        )
        for entry in litellm["model_list"]:
            if entry["model_info"].get("mode") != "chat":
                continue
            if entry["model_name"] == "LongWriter-Zero-32B-Q4_K_M":
                self.assertNotIn("max_tokens", entry["litellm_params"])
                continue
            expected = 8192 if entry["model_name"] == "Ornith-1.5-35B-Q4_K_M" else 4096
            self.assertEqual(entry["litellm_params"].get("max_tokens"), expected)


class GatewayContractTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, {"AI_ACTIVE_PROFILE_FILE": str(directory / "active")}))

        class NullLifecycleLock:
            def __init__(self, *args, **kwargs):
                pass

            async def __aenter__(self):
                return self

            async def __aexit__(self, exc_type, exc, tb):
                return False

        self._lifecycle_lock_patcher = patch.object(
            gateway_main, "LifecycleLock", NullLifecycleLock
        )
        self._lifecycle_lock_patcher.start()
        gateway_main.cached_catalog.cache_clear()
        gateway_main.QUEUE.clear()
        gateway_main.ACTIVE_MODEL_ID = None

    async def asyncTearDown(self) -> None:
        self._lifecycle_lock_patcher.stop()
        gateway_main.QUEUE.clear()
        gateway_main.ACTIVE_MODEL_ID = None

    async def test_denied_admission_does_not_start_compose(self) -> None:
        model = {"id": "test-model", "service": "llm-test", "heavy": False}
        compose_calls: list[list[str]] = []

        class FakeDecision:
            def __init__(self, decision: str):
                self.decision = decision

            def to_dict(self):
                return {"decision": self.decision}

        async def fake_compose(args, timeout=180):
            compose_calls.append(args)
            return subprocess.CompletedProcess(args, 0, "", "")

        for decision_name in ("QUEUE", "START_WITH_REDUCED_CONTEXT"):
            compose_calls.clear()
            with (
                patch.object(
                    gateway_main,
                    "admit",
                    return_value=FakeDecision(decision_name),
                ),
                patch.object(
                    gateway_main,
                    "provider_for_catalog_model",
                    return_value={"id": "provider"},
                ),
                patch.object(
                    gateway_main,
                    "registry",
                    return_value={"admission": {"enforce": True}},
                ),
                patch.object(gateway_main, "compose", fake_compose),
                patch.object(gateway_main, "reconcile_active_profile", new=AsyncMock(return_value=[])),
            ):
                with self.assertRaises(HTTPException) as raised:
                    await gateway_main.start_runtime(model)

            self.assertEqual(raised.exception.status_code, 503)
            self.assertEqual(
                raised.exception.detail["decision"]["decision"], decision_name
            )
            self.assertEqual(compose_calls, [])

    async def test_admission_shadow_mode_preserves_non_start_decision(self) -> None:
        class FakeDecision:
            decision = "QUEUE"

            def to_dict(self):
                return {"decision": self.decision}

        with (
            patch.object(gateway_main, "admit", return_value=FakeDecision()),
            patch.object(
                gateway_main,
                "provider_for_catalog_model",
                return_value={"id": "provider"},
            ),
            patch.object(
                gateway_main,
                "registry",
                return_value={"admission": {"enforce": False}},
            ),
        ):
            payload = gateway_main.evaluate_admission({"id": "test-model"})

        self.assertEqual(payload["decision"], "QUEUE")
        self.assertFalse(payload["enforce"])

    async def test_failed_conflict_stop_does_not_start_target(self) -> None:
        model = {"id": "test-model", "service": "llm-target", "heavy": True}
        compose_calls: list[list[str]] = []

        async def fake_compose(args, timeout=180):
            compose_calls.append(args)
            return subprocess.CompletedProcess(
                args, 1, "secret stdout", "secret stderr"
            )

        with (
            patch.object(
                gateway_main, "evaluate_admission", return_value={"decision": "START"}
            ),
            patch.object(
                gateway_main,
                "heavy_services",
                return_value=["llm-other", "llm-target"],
            ),
            patch.object(gateway_main, "compose", fake_compose),
            patch.object(gateway_main, "reconcile_active_profile", new=AsyncMock(return_value=["other"])),
            patch.object(gateway_main, "preferred_provider_by_service", return_value={"llm-other": {"id": "other", "service": "llm-other"}}),
        ):
            with self.assertRaises(HTTPException) as raised:
                await gateway_main.start_runtime(model)

        self.assertEqual(raised.exception.status_code, 503)
        detail = raised.exception.detail
        self.assertEqual(detail["stage"], "stop_runtime")
        self.assertNotIn("secret stdout", str(detail))
        self.assertNotIn("secret stderr", str(detail))
        self.assertEqual(len(compose_calls), 1)
        self.assertIn("stop", compose_calls[0])

    async def test_successful_transition_stops_then_starts_target(self) -> None:
        model = {"id": "test-model", "service": "llm-target", "heavy": True}
        compose_calls: list[list[str]] = []

        async def fake_compose(args, timeout=180):
            compose_calls.append(args)
            return subprocess.CompletedProcess(args, 0, "", "")

        async def fake_wait_ready(_model):
            return None

        with (
            patch.object(
                gateway_main, "evaluate_admission", return_value={"decision": "START"}
            ),
            patch.object(
                gateway_main,
                "heavy_services",
                return_value=["llm-other", "llm-target"],
            ),
            patch.object(gateway_main, "compose", fake_compose),
            patch.object(gateway_main, "reconcile_active_profile", new=AsyncMock(return_value=["other"])),
            patch.object(gateway_main, "preferred_provider_by_service", return_value={"llm-other": {"id": "other", "service": "llm-other"}}),
            patch.object(gateway_main, "wait_ready", fake_wait_ready),
        ):
            admission = await gateway_main.start_runtime(model)

        self.assertEqual(admission["decision"], "START")
        self.assertEqual(len(compose_calls), 2)
        self.assertIn("stop", compose_calls[0])
        self.assertEqual(compose_calls[1][-3:], ["up", "-d", "llm-target"])

    async def test_models_endpoint_returns_only_canonical_public_names(self) -> None:
        transport = httpx.ASGITransport(app=gateway_main.app)
        async with httpx.AsyncClient(
            transport=transport, base_url="http://testserver"
        ) as client:
            response = await client.get("/v1/models")

        self.assertEqual(response.status_code, 200)
        payload = response.json()
        self.assertEqual(
            [item["id"] for item in payload["data"]],
            CANONICAL_CHAT_MODELS + CANDIDATE_CHAT_MODELS,
        )
        self.assertTrue(
            INVALID_PUBLIC_NAMES.isdisjoint({item["id"] for item in payload["data"]})
        )

    async def test_unknown_model_error_lists_valid_canonical_names(self) -> None:
        transport = httpx.ASGITransport(app=gateway_main.app)
        async with httpx.AsyncClient(
            transport=transport, base_url="http://testserver"
        ) as client:
            response = await client.post(
                "/v1/chat/completions",
                json={
                    "model": "thinking-deepseek-r1",
                    "messages": [{"role": "user", "content": "hi"}],
                },
            )

        self.assertEqual(response.status_code, 404)
        detail = response.json()["detail"]
        self.assertEqual(detail["message"], "Unknown model 'thinking-deepseek-r1'.")
        self.assertEqual(detail["valid_model_names"], CANONICAL_CHAT_MODELS + CANDIDATE_CHAT_MODELS)

    async def test_requests_to_different_heavy_models_are_serialized(self) -> None:
        first_release = asyncio.Event()
        first_started = asyncio.Event()
        start_order: list[str] = []
        real_async_client = httpx.AsyncClient

        async def fake_start_runtime(model, request_body=None):
            self.assertIsInstance(request_body, dict)
            start_order.append(gateway_main.public_model_id(model))
            return {"decision": "START"}

        class FakeResponse:
            def __init__(self, model_name: str):
                self.status_code = 200
                self._model_name = model_name

            def json(self):
                return {
                    "choices": [
                        {"message": {"content": f"ok:{self._model_name}"}}
                    ]
                }

        class FakeUpstreamClient:
            def __init__(self, *args, **kwargs):
                pass

            async def __aenter__(self):
                return self

            async def __aexit__(self, exc_type, exc, tb):
                return False

            async def post(self, _url, json):
                if json["model"] == "ai-station-general":
                    first_started.set()
                    await first_release.wait()
                return FakeResponse(json["model"])

        def async_client_factory(*args, **kwargs):
            if "transport" in kwargs:
                return real_async_client(*args, **kwargs)
            return FakeUpstreamClient(*args, **kwargs)

        async def send_request(model_name: str):
            transport = httpx.ASGITransport(app=gateway_main.app)
            async with httpx.AsyncClient(
                transport=transport, base_url="http://testserver"
            ) as client:
                return await client.post(
                    "/v1/chat/completions",
                    json={
                        "model": model_name,
                        "messages": [{"role": "user", "content": "hi"}],
                    },
                )

        with patch.object(gateway_main, "start_runtime", fake_start_runtime), patch.object(
            gateway_main.httpx, "AsyncClient", async_client_factory
        ):
            first_task = asyncio.create_task(send_request(CANONICAL_CHAT_MODELS[0]))
            await first_started.wait()
            second_task = asyncio.create_task(send_request(CANONICAL_CHAT_MODELS[1]))
            await asyncio.sleep(0.05)

            self.assertEqual(start_order, [CANONICAL_CHAT_MODELS[0]])
            self.assertEqual(len(gateway_main.QUEUE), 2)

            first_release.set()
            first_response, second_response = await asyncio.gather(
                first_task, second_task
            )

        self.assertEqual(first_response.status_code, 200)
        self.assertEqual(second_response.status_code, 200)
        self.assertEqual(
            start_order,
            [CANONICAL_CHAT_MODELS[0], CANONICAL_CHAT_MODELS[1]],
        )
        self.assertEqual(gateway_main.QUEUE, [])

    async def test_empty_content_keeps_reasoning_private(self) -> None:
        real_async_client = httpx.AsyncClient

        async def fake_start_runtime(model, request_body=None):
            self.assertIsInstance(request_body, dict)
            return {"decision": "START"}

        class FakeResponse:
            status_code = 200

            def json(self):
                return {
                    "choices": [
                        {
                            "message": {
                                "role": "assistant",
                                "content": "",
                                "reasoning_content": "pong",
                                "tool_calls": [
                                    {
                                        "id": "call_1",
                                        "type": "function",
                                        "function": {"name": "get_time"},
                                    }
                                ],
                            }
                        }
                    ]
                }

        class FakeUpstreamClient:
            def __init__(self, *args, **kwargs):
                pass

            async def __aenter__(self):
                return self

            async def __aexit__(self, exc_type, exc, tb):
                return False

            async def post(self, _url, json):
                return FakeResponse()

        def async_client_factory(*args, **kwargs):
            if "transport" in kwargs:
                return real_async_client(*args, **kwargs)
            return FakeUpstreamClient(*args, **kwargs)

        with patch.object(gateway_main, "start_runtime", fake_start_runtime), patch.object(
            gateway_main.httpx, "AsyncClient", async_client_factory
        ):
            transport = httpx.ASGITransport(app=gateway_main.app)
            async with httpx.AsyncClient(
                transport=transport, base_url="http://testserver"
            ) as client:
                response = await client.post(
                    "/v1/chat/completions",
                    json={
                        "model": CANONICAL_CHAT_MODELS[-1],
                        "messages": [{"role": "user", "content": "hi"}],
                    },
                )

        self.assertEqual(response.status_code, 200)
        message = response.json()["choices"][0]["message"]
        self.assertEqual(message["content"], "")
        self.assertEqual(message["reasoning_content"], "pong")
        self.assertEqual(message["tool_calls"][0]["function"]["name"], "get_time")

    def test_flatten_helpers_keep_reasoning_separate(self) -> None:
        payload = {
            "choices": [
                {
                    "delta": {
                        "content": None,
                        "reasoning_content": "think then answer",
                    }
                }
            ]
        }
        gateway_main.flatten_reasoning_into_content(payload)
        self.assertIsNone(payload["choices"][0]["delta"]["content"])
        self.assertEqual(payload["choices"][0]["delta"]["reasoning_content"], "think then answer")
        filled = {
            "choices": [
                {"message": {"content": "keep me", "reasoning_content": "ignore"}}
            ]
        }
        gateway_main.flatten_reasoning_into_content(filled)
        self.assertEqual(filled["choices"][0]["message"]["content"], "keep me")
        line = gateway_main.flatten_sse_line(
            b'data: {"choices":[{"delta":{"content":"","reasoning_content":"pong"}}]}\n'
        )
        parsed = json.loads(line.decode("utf-8").split("data:", 1)[-1].strip())
        self.assertEqual(parsed["choices"][0]["delta"]["content"], "")
        self.assertEqual(parsed["choices"][0]["delta"]["reasoning_content"], "pong")
        self.assertEqual(gateway_main.flatten_sse_line(b"data: [DONE]\n"), b"data: [DONE]\n")

    async def test_stream_preserves_reasoning_and_content_delta_boundaries(self) -> None:
        source = (
            'data: {"choices":[{"delta":{"reasoning_content":" \\u0641\\u06a9\\u0631  ",'
            '"content":" \\u0633\\u0644\\u0627\\u0645  "}}]}\r\n\r\n'
            'data: [DONE]\r\n\r\n'
        ).encode("utf-8")

        async def chunks():
            for offset in (0, 7, 19, 41):
                if offset < len(source):
                    next_offset = {0: 7, 7: 19, 19: 41, 41: len(source)}[offset]
                    yield source[offset:next_offset]

        output = b"".join(
            [chunk async for chunk in gateway_main.iter_flattened_sse(chunks(), flatten_reasoning=False)]
        )
        self.assertEqual(output, source)
        event = json.loads(output.split(b"data: ", 1)[1].split(b"\r\n", 1)[0])
        delta = event["choices"][0]["delta"]
        self.assertEqual(delta["reasoning_content"], " \u0641\u06a9\u0631  ")
        self.assertEqual(delta["content"], " \u0633\u0644\u0627\u0645  ")


def live_json_contract(endpoint: str, model: str) -> None:
    body = {
        "model": model,
        "messages": [
            {
                "role": "user",
                "content": "Return only JSON: {\"ok\": true}",
            }
        ],
        "max_tokens": 32,
        "temperature": 0,
    }
    req = urllib.request.Request(
        endpoint.rstrip("/") + "/chat/completions",
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=120) as response:
        payload = json.loads(response.read().decode("utf-8"))
    text = payload["choices"][0]["message"]["content"]
    start = text.find("{")
    end = text.rfind("}")
    assert start >= 0 and end > start, text
    parsed = json.loads(text[start : end + 1])
    assert parsed.get("ok") is True, parsed


def live_tools_contract(endpoint: str, model: str) -> None:
    body = {
        "model": model,
        "messages": [
            {
                "role": "user",
                "content": "Call the tool get_time with timezone=UTC.",
            }
        ],
        "tools": [
            {
                "type": "function",
                "function": {
                    "name": "get_time",
                    "description": "Get the current time",
                    "parameters": {
                        "type": "object",
                        "properties": {
                            "timezone": {"type": "string"},
                        },
                        "required": ["timezone"],
                    },
                },
            }
        ],
        "tool_choice": "auto",
        "max_tokens": 128,
        "temperature": 0,
    }
    req = urllib.request.Request(
        endpoint.rstrip("/") + "/chat/completions",
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=180) as response:
        payload = json.loads(response.read().decode("utf-8"))
    message = payload["choices"][0]["message"]
    tool_calls = message.get("tool_calls") or []
    if not tool_calls:
        raise AssertionError(f"No tool_calls in response: {message}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--live", action="store_true")
    parser.add_argument("--endpoint", default="http://127.0.0.1:8082/v1")
    parser.add_argument("--model", default="ai-station-general")
    args = parser.parse_args()

    suite = unittest.defaultTestLoader.loadTestsFromModule(__import__(__name__))
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    if not result.wasSuccessful():
        return 1

    if args.live:
        print("Running live JSON contract...")
        live_json_contract(args.endpoint, args.model)
        print("OK: JSON contract")
        print("Running live tools contract...")
        live_tools_contract(args.endpoint, args.model)
        print("OK: tools contract")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
