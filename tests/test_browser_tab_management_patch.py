#!/usr/bin/env python3
from __future__ import annotations

import asyncio
import os
import re
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from apps.voice.webui import patch_browser_tab_management as patch_tabs
from apps.voice.webui import patch_computer_use
from apps.voice.webui.patch_tether_browser_permissions import patch_text as patch_permissions


TOOLS_SOURCE = """import os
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

SESSION_A = 'a' * 32
SESSION_B = 'b' * 32


def patched_source() -> str:
    source = patch_computer_use.patch_machine_browser_open(TOOLS_SOURCE)
    source = patch_computer_use.patch_machine_pause(source)
    return patch_tabs.patch_tools(source)


def dispatch_branch(source: str) -> str:
    start = source.index(patch_tabs.TAB_DISPATCH)
    end = source.index("                if fn_name == 'browser_open' and station_browser_open:", start)
    return source[start:end]


def permission_source() -> str:
    upstream = """import math
def requires_tool_approval(metadata, call, tool, params):
    if metadata['mode'] != 'auto':
        return True
    config = {}
    if True:
        engine = config.get('chat.tool_permissions.auto.engine', '')
        return True
"""
    return patch_permissions(upstream)


class BrowserTabManagementPatchTests(unittest.TestCase):
    def test_patch_adds_scoped_specs_after_browser_open_and_dispatch_after_pause_gate(self) -> None:
        patched = patched_source()
        self.assertIn("'name': 'browser_select_tab'", patched)
        self.assertIn("'name': 'browser_close_tab'", patched)
        self.assertIn("if station_browser_open and fn_name in", patched)
        self.assertLess(patched.index(patch_computer_use.PAUSE_GATE), patched.index(patch_tabs.TAB_DISPATCH))
        self.assertIn("get_machine_json(\n                                request, user, call_metadata, '/browser/tabs'", patched)
        self.assertIn("body={'active': True}", patched)
        self.assertIn("method='DELETE'", patched)
        with self.assertRaises(ValueError):
            patch_tabs.patch_tools(patched)

    def test_select_verifies_owner_scoped_tab_list_and_active_selection_without_leaking_token(self) -> None:
        source = patched_source()
        namespace = {
            'asyncio': asyncio,
            're': re,
            'get_machine_json': None,
            'station_browser_open': True,
            'fn_name': 'browser_select_tab',
            'execute_tool_server': AsyncMock(return_value={'status': 'native'}),
            '_station_computer_use_paused': AsyncMock(return_value=False),
        }
        branch = dispatch_branch(source)
        exec(
            "async def select_dispatch(request, user, metadata, machine_id, kwargs, extra_params):\n"
            "    " + branch.replace("\n", "\n    "),
            namespace,
        )
        owner = SimpleNamespace(id='owner')
        calls = []
        state = {'current_session_id': SESSION_A, 'tabs': [
            {'session_id': SESSION_A, 'url': 'https://example.test', 'title': 'A'},
            {'session_id': SESSION_B, 'url': 'https://example.test/b', 'title': 'B'},
        ]}

        async def get_machine_json(request, user, metadata, path, *, method='GET', body=None):
            calls.append((request, user, metadata, path, method, body))
            if path == '/browser/tabs':
                return dict(state)
            if method == 'PATCH':
                self.assertEqual(body, {'active': True})
                state['current_session_id'] = SESSION_B
                return {'id': SESSION_B, 'mode': 'chrome', 'token': 'do-not-return'}
            raise AssertionError((path, method))

        namespace['get_machine_json'] = get_machine_json
        result = asyncio.run(namespace['select_dispatch'](
            'request', owner, {'chat_id': 'saved-chat'}, 'tether:device', {'session_id': SESSION_B},
            {'__metadata__': {'chat_id': 'saved-chat'}},
        ))
        self.assertEqual(result, {
            'status': 'selected', 'session_id': SESSION_B, 'current_session_id': SESSION_B
        })
        self.assertNotIn('do-not-return', repr(result))
        self.assertEqual([call[3:5] for call in calls], [('/browser/tabs', 'GET'),
            (f'/browser/sessions/{SESSION_B}', 'PATCH'), ('/browser/tabs', 'GET')])
        self.assertTrue(all(call[1] is owner for call in calls))
        self.assertTrue(all(call[2] == {'chat_id': 'saved-chat', 'machine_id': 'tether:device'} for call in calls))

    def test_close_requires_verified_delete_and_tab_absence(self) -> None:
        source = patched_source()
        branch = dispatch_branch(source)
        namespace = {'asyncio': asyncio, 're': re, 'station_browser_open': True,
                     'fn_name': 'browser_close_tab', 'get_machine_json': None,
                     '_station_computer_use_paused': AsyncMock(return_value=False)}
        exec("async def close_dispatch(request, user, metadata, machine_id, kwargs, extra_params):\n"
             "    " + branch.replace("\n", "\n    "), namespace)
        owner = SimpleNamespace(id='owner')
        calls = []
        tabs = [{'session_id': SESSION_A}]

        async def get_machine_json(request, user, metadata, path, *, method='GET', body=None):
            calls.append((metadata, path, method, body))
            if path == '/browser/tabs':
                return {'current_session_id': SESSION_A if tabs else None, 'tabs': list(tabs)}
            if method == 'DELETE':
                tabs.clear()
                return {'status': 'closed', 'token': 'do-not-return'}
            raise AssertionError((path, method))

        namespace['get_machine_json'] = get_machine_json
        result = asyncio.run(namespace['close_dispatch'](
            'request', owner, {'chat_id': 'saved-chat'}, 'tether:device', {'session_id': SESSION_A},
            {'__metadata__': {'chat_id': 'saved-chat'}},
        ))
        self.assertEqual(result, {'status': 'closed', 'session_id': SESSION_A})
        self.assertNotIn('do-not-return', repr(result))
        self.assertEqual([call[1:3] for call in calls], [('/browser/tabs', 'GET'),
            (f'/browser/sessions/{SESSION_A}', 'DELETE'), ('/browser/tabs', 'GET')])
        self.assertTrue(all(call[0] == {'chat_id': 'saved-chat', 'machine_id': 'tether:device'} for call in calls))

    def test_invalid_or_unlisted_session_never_reaches_mutation_route(self) -> None:
        source = patched_source()
        branch = dispatch_branch(source)
        namespace = {'asyncio': asyncio, 're': re, 'station_browser_open': True,
                     'fn_name': 'browser_select_tab', 'get_machine_json': None,
                     '_station_computer_use_paused': AsyncMock(return_value=False)}
        exec("async def dispatch(request, user, metadata, machine_id, kwargs, extra_params):\n"
             "    " + branch.replace("\n", "\n    "), namespace)
        calls = []

        async def get_machine_json(request, user, metadata, path, *, method='GET', body=None):
            calls.append((path, method))
            return {'current_session_id': None, 'tabs': []}

        namespace['get_machine_json'] = get_machine_json
        owner = SimpleNamespace(id='owner')
        invalid = asyncio.run(namespace['dispatch'](
            'r', owner, {'chat_id': 'saved'}, 'tether:d', {'session_id': '../etc/passwd'},
            {'__metadata__': {'chat_id': 'saved'}},
        ))
        missing = asyncio.run(namespace['dispatch'](
            'r', owner, {'chat_id': 'saved'}, 'tether:d', {'session_id': SESSION_A},
            {'__metadata__': {'chat_id': 'saved'}},
        ))
        self.assertEqual(invalid, {'status': 'invalid_session_id'})
        self.assertEqual(missing, {'status': 'not_found'})
        self.assertEqual(calls, [('/browser/tabs', 'GET')])

    def test_pause_is_rechecked_after_tab_listing_before_mutation(self) -> None:
        source = patched_source()
        branch = dispatch_branch(source)
        pause = AsyncMock(return_value=True)
        calls = []
        namespace = {
            'asyncio': asyncio,
            're': re,
            'station_browser_open': True,
            'fn_name': 'browser_select_tab',
            '_station_computer_use_paused': pause,
            'get_machine_json': None,
        }
        exec("async def dispatch(request, user, metadata, machine_id, kwargs, extra_params):\n"
             "    " + branch.replace("\n", "\n    "), namespace)

        async def get_machine_json(request, user, metadata, path, *, method='GET', body=None):
            calls.append((path, method))
            return {'current_session_id': SESSION_A, 'tabs': [{'session_id': SESSION_A}]}

        namespace['get_machine_json'] = get_machine_json
        result = asyncio.run(namespace['dispatch'](
            'r', SimpleNamespace(id='owner'), {'chat_id': 'saved'}, 'tether:d',
            {'session_id': SESSION_A}, {'__metadata__': {'chat_id': 'saved'}},
        ))
        self.assertEqual(result['status'], 'paused')
        self.assertEqual(calls, [('/browser/tabs', 'GET')])
        self.assertEqual(pause.await_count, 1)

    def test_actions_still_require_approval_even_when_read_only_browser_auto_mode_is_enabled(self) -> None:
        namespace = {}
        exec(permission_source(), namespace)
        requires_approval = namespace['requires_tool_approval']
        context = {'mode': 'auto', 'machine_id': 'tether:paired'}
        tool = {'type': 'terminal', 'tool_id': 'machine:tether:paired'}
        with patch.dict(os.environ, {'AI_STATION_WEBUI_TRUST_TETHER_BROWSER_READS': 'true'}):
            self.assertFalse(requires_approval(context, {'name': 'browser_tabs'}, tool, {}))
            self.assertFalse(requires_approval(context, {'name': 'browser_snapshot'}, tool, {'session_id': SESSION_A}))
            for name in ('browser_select_tab', 'browser_close_tab'):
                with self.subTest(name=name):
                    self.assertTrue(requires_approval(context, {'name': name}, tool, {'session_id': SESSION_A}))


if __name__ == '__main__':
    unittest.main(verbosity=2)
