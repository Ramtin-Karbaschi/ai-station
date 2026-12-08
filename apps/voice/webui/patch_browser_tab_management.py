#!/usr/bin/env python3
"""Add approved, chat-scoped selection and closing for Tether browser tabs."""

import ast
import sys
from pathlib import Path

try:
    from .patch_computer_use import BROWSER_OPEN_SPEC, PAUSE_GATE
except ImportError:
    from patch_computer_use import BROWSER_OPEN_SPEC, PAUSE_GATE

TAB_SPECS = """    if station_browser_open:
        specs.extend([
            {
                'name': 'browser_select_tab',
                'description': (
                    'Select an existing browser tab on this Tether device. Requires user approval. '
                    'Use a session_id returned by browser_tabs. Returns only the verified selected session ID.'
                ),
                'parameters': {
                    'type': 'object',
                    'properties': {'session_id': {'type': 'string'}},
                    'required': ['session_id'],
                    'additionalProperties': False,
                },
            },
            {
                'name': 'browser_close_tab',
                'description': (
                    'Close an existing browser tab on this Tether device. Requires user approval. '
                    'Use a session_id returned by browser_tabs. Returns only the verified close status and session ID.'
                ),
                'parameters': {
                    'type': 'object',
                    'properties': {'session_id': {'type': 'string'}},
                    'required': ['session_id'],
                    'additionalProperties': False,
                },
            },
        ])
"""

TAB_DISPATCH = """                if station_browser_open and fn_name in ('browser_select_tab', 'browser_close_tab'):
                    session_id = kwargs.get('session_id')
                    if (
                        set(kwargs) != {'session_id'}
                        or not isinstance(session_id, str)
                        or not re.fullmatch(r'[0-9a-f]{32}', session_id)
                    ):
                        return {'status': 'invalid_session_id'}
                    call_metadata = {**metadata, 'machine_id': machine_id}
                    try:
                        async with asyncio.timeout(30):
                            before = await get_machine_json(
                                request, user, call_metadata, '/browser/tabs'
                            )
                    except Exception:
                        return {'status': 'unavailable'}
                    if not isinstance(before, dict) or not isinstance(before.get('tabs'), list):
                        return {'status': 'unavailable'}
                    before_ids = {
                        tab.get('session_id') for tab in before['tabs']
                        if isinstance(tab, dict)
                        and isinstance(tab.get('session_id'), str)
                        and re.fullmatch(r'[0-9a-f]{32}', tab['session_id'])
                    }
                    if session_id not in before_ids:
                        return {'status': 'not_found'}
                    if machine_id.startswith('tether:') and await _station_computer_use_paused(
                        user, extra_params.get('__metadata__', {})
                    ):
                        return {'status': 'paused', 'message': 'Computer use is paused for this chat. Resume it in the chat controls.'}
                    if fn_name == 'browser_select_tab':
                        try:
                            async with asyncio.timeout(30):
                                selected = await get_machine_json(
                                    request, user, call_metadata,
                                    f'/browser/sessions/{session_id}', method='PATCH',
                                    body={'active': True},
                                )
                        except Exception:
                            return {'status': 'unavailable'}
                        if not isinstance(selected, dict) or selected.get('id') != session_id:
                            return {'status': 'unavailable'}
                        try:
                            async with asyncio.timeout(30):
                                after = await get_machine_json(
                                    request, user, call_metadata, '/browser/tabs'
                                )
                        except Exception:
                            return {'status': 'unavailable'}
                        if (
                            not isinstance(after, dict)
                            or not isinstance(after.get('tabs'), list)
                            or after.get('current_session_id') != session_id
                            or session_id not in {
                                tab.get('session_id') for tab in after['tabs']
                                if isinstance(tab, dict)
                                and isinstance(tab.get('session_id'), str)
                                and re.fullmatch(r'[0-9a-f]{32}', tab['session_id'])
                            }
                        ):
                            return {'status': 'unavailable'}
                        return {
                            'status': 'selected',
                            'session_id': session_id,
                            'current_session_id': session_id,
                        }
                    try:
                        async with asyncio.timeout(30):
                            closed = await get_machine_json(
                                request, user, call_metadata,
                                f'/browser/sessions/{session_id}', method='DELETE',
                            )
                    except Exception:
                        return {'status': 'unavailable'}
                    if not isinstance(closed, dict) or closed.get('status') != 'closed':
                        return {'status': 'unavailable'}
                    try:
                        async with asyncio.timeout(30):
                            after = await get_machine_json(
                                request, user, call_metadata, '/browser/tabs'
                            )
                    except Exception:
                        return {'status': 'unavailable'}
                    if not isinstance(after, dict) or not isinstance(after.get('tabs'), list):
                        return {'status': 'unavailable'}
                    after_ids = {
                        tab.get('session_id') for tab in after['tabs']
                        if isinstance(tab, dict)
                        and isinstance(tab.get('session_id'), str)
                        and re.fullmatch(r'[0-9a-f]{32}', tab['session_id'])
                    }
                    if session_id in after_ids:
                        return {'status': 'unavailable'}
                    return {'status': 'closed', 'session_id': session_id}
"""


def patch_tools(source: str) -> str:
    if (
        source.count(BROWSER_OPEN_SPEC) != 1
        or source.count(PAUSE_GATE) != 1
        or "browser_select_tab" in source
        or "browser_close_tab" in source
    ):
        raise ValueError('Unexpected Open WebUI machine tool source')

    source = source.replace(BROWSER_OPEN_SPEC, BROWSER_OPEN_SPEC + TAB_SPECS)
    source = source.replace(PAUSE_GATE, PAUSE_GATE + TAB_DISPATCH)
    ast.parse(source)
    return source


if __name__ == '__main__':
    target = Path(sys.argv[1])
    target.write_text(patch_tools(target.read_text(encoding='utf-8')), encoding='utf-8')
