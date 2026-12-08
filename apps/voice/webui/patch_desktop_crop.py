#!/usr/bin/env python3
"""Expose a bounded crop through the existing Tether screenshot tool."""

import ast
import sys
from pathlib import Path


ANCHOR = "    return tools_dict, system_prompt\n"
PAUSED_SCREENSHOT_ANCHOR = "            result = await screenshot['callable']()\n"
TOOL = """    if (
        machine_id.startswith('tether:')
        and connection.get('owner_id') == user.id
        and 'desktop_screenshot' in tools_dict
        and 'desktop_zoom' not in tools_dict
    ):
        screenshot = tools_dict['desktop_screenshot']

        async def desktop_zoom(x: int, y: int, width: int, height: int):
            from open_webui.utils.station_desktop_crop import crop_desktop_png

            coords = (x, y, width, height)
            if any(type(value) is not int or not 0 <= value <= 32767 for value in coords) or not width or not height:
                return {'error': 'Supply a valid nonempty rectangle in full-screen screenshot pixels.'}
            result = await screenshot['callable']()
            screen = result[0] if isinstance(result, tuple) else result
            try:
                return await asyncio.to_thread(crop_desktop_png, screen, x, y, width, height)
            except ValueError:
                return {'error': 'The desktop image is unavailable or the requested region is outside its bounds.'}

        properties = {
            key: {'type': 'integer', 'minimum': 1 if key in ('width', 'height') else 0, 'maximum': 32767}
            for key in ('x', 'y', 'width', 'height')
        }
        tools_dict['desktop_zoom'] = {
            **screenshot,
            'callable': desktop_zoom,
            'spec': {
                'name': 'desktop_zoom',
                'description': (
                    'Capture a fresh cropped region of the selected desktop. First use desktop_screenshot '
                    'to choose the rectangle in full-screen pixels. Add the crop origin (x, y) to '
                    'local positions in the returned image before using desktop_action.'
                ),
                'parameters': {
                    'type': 'object', 'properties': properties, 'required': list(properties),
                    'additionalProperties': False,
                },
            },
        }

"""


def patch_desktop_zoom(source: str) -> str:
    if source.count(ANCHOR) != 1 or TOOL in source:
        raise ValueError("Unexpected Open WebUI machine tool layout")
    patched = source.replace(ANCHOR, TOOL + ANCHOR)
    patched = patch_desktop_zoom_pause(patched)
    ast.parse(patched)
    return patched


def patch_desktop_zoom_pause(source: str) -> str:
    if source.count(PAUSED_SCREENSHOT_ANCHOR) != 1 or "if isinstance(result, dict) and result.get('status') == 'paused':" in source:
        raise ValueError("Unexpected or already gated Open WebUI desktop crop tool")
    pause_check = """            if isinstance(result, dict) and result.get('status') == 'paused':
                return result
"""
    patched = source.replace(PAUSED_SCREENSHOT_ANCHOR, PAUSED_SCREENSHOT_ANCHOR + pause_check)
    ast.parse(patched)
    return patched


if __name__ == "__main__":
    path = Path(sys.argv[1])
    path.write_text(patch_desktop_zoom(path.read_text(encoding="utf-8")), encoding="utf-8")
