#!/usr/bin/env python3
"""Use LiteLLM's catalog for the Open WebUI chat model picker."""

import ast
import sys
from pathlib import Path


ANCHOR = """    if is_anthropic_url(url):
        return await get_anthropic_models(url, key, user=user)
"""
DISCOVERY = """    if url.rstrip('/') == 'http://llm-gateway:4000/v1':
        response = await send_get_request(request, 'http://llm-gateway:4000/model/info', key, user=user, config=config)
        if not isinstance(response, dict) or not isinstance(response.get('data'), list):
            return None

        # A deployment may have more than one replica of a public model.
        models = {}
        for route in response['data']:
            name = route.get('model_name')
            info = route.get('model_info') or {}
            if name and info.get('mode') == 'chat':
                models.setdefault(name, {'id': name, 'name': info.get('display_name') or name})
        return {'object': 'list', 'data': list(models.values())}
"""


def patch_text(text: str) -> str:
    if text.count(ANCHOR) != 1 or DISCOVERY in text:
        raise ValueError("Unexpected Open WebUI model discovery source")
    text = text.replace(ANCHOR, DISCOVERY + ANCHOR)
    ast.parse(text)
    return text


if __name__ == "__main__":
    source = Path(sys.argv[1])
    source.write_text(patch_text(source.read_text(encoding="utf-8")), encoding="utf-8")
