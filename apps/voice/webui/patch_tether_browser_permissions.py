#!/usr/bin/env python3
"""Honor an operator's opt-in for read-only Tether browser tools in Auto mode."""

import ast
import sys
from pathlib import Path


ANCHOR = """        engine = config.get('chat.tool_permissions.auto.engine', '')
"""
CHECK = """        machine_id = metadata.get('machine_id') or ''
        if (
            os.getenv('AI_STATION_WEBUI_TRUST_TETHER_BROWSER_READS', '').lower() == 'true'
            and machine_id.startswith('tether:')
            and tool.get('type') == 'terminal'
            and tool.get('tool_id') == f'machine:{machine_id}'
            and (
                (call.get('name') == 'browser_tabs' and not params)
                or (
                    call.get('name') == 'browser_snapshot'
                    and params.keys() <= {'session_id'}
                )
            )
        ):
            return False
"""


def patch_text(text: str) -> str:
    if text.count(ANCHOR) != 1 or text.count("import math\n") != 1 or CHECK in text:
        raise ValueError("Unexpected Open WebUI tool permissions source")
    text = text.replace("import math\n", "import math\nimport os\n")
    text = text.replace(ANCHOR, CHECK + ANCHOR)
    ast.parse(text)
    return text


if __name__ == "__main__":
    source = Path(sys.argv[1])
    source.write_text(patch_text(source.read_text(encoding="utf-8")), encoding="utf-8")
