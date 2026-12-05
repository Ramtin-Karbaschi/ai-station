"""Install the short-call Silero admission gate into the pinned WebUI router."""

from __future__ import annotations

import argparse
import hashlib
from pathlib import Path


EXPECTED_SHA256 = "f22233f795444da1773f07043e478b77f915bde5633580a9f231b4eed864dd40"
ROUTER_ANCHOR = "            result = await transcribe(request, file_path, metadata, user)\n"
ROUTER_REPLACEMENT = """            if safe_name == 'recording.wav':
                from open_webui.utils.station_silence import has_call_speech

                has_speech = await asyncio.to_thread(has_call_speech, file_path)
                if has_speech is False:
                    try:
                        os.remove(file_path)
                    except FileNotFoundError:
                        pass
                    except OSError:
                        log.warning('Unable to remove rejected call audio upload')
                    return {'text': '', 'filename': os.path.basename(file_path)}

            result = await transcribe(request, file_path, metadata, user)
"""


def patch_text(text: str, *, expected_sha256: str = EXPECTED_SHA256) -> str:
    digest = hashlib.sha256(text.encode()).hexdigest()
    if digest != expected_sha256:
        raise ValueError(f"unexpected Open WebUI audio router sha256: {digest}")
    if text.count(ROUTER_ANCHOR) != 1:
        raise ValueError("expected one pinned transcription call anchor")
    return text.replace(ROUTER_ANCHOR, ROUTER_REPLACEMENT)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    result = patch_text(args.input.read_text(encoding="utf-8"))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(result, encoding="utf-8", newline="")
    print(f"patched {args.output} sha256={hashlib.sha256(result.encode()).hexdigest()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
