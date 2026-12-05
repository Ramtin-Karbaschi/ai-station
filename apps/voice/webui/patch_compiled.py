#!/usr/bin/env python3
"""Patch the pinned Open WebUI CallOverlay bundle without rebuilding WebUI.

The tool is deliberately fail-closed: it requires the exact known chunk hash
and every replacement anchor exactly once, and never edits the input file.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path


EXPECTED_SHA256 = "29d6b2a2e76eff38c3bd7602c006459ed8d19c405eeaa06b28da52b81347e31c"

_HANGUP_PHRASES = (
    "end the call",
    "hang up",
    "please end the call",
    "please hang up",
    "\u067e\u0627\u06cc\u0627\u0646 \u0645\u06a9\u0627\u0644\u0645\u0647",
    "\u062a\u0645\u0627\u0633 \u0631\u0627 \u0642\u0637\u0639 \u06a9\u0646",
    "\u0642\u0637\u0639 \u062a\u0645\u0627\u0633",
    "\u062a\u0645\u0627\u0633 \u0631\u0627 \u0628\u0628\u0646\u062f",
    "\u062a\u0645\u0627\u0633 \u0631\u0648 \u0628\u0628\u0646\u062f",
    "\u0645\u06a9\u0627\u0644\u0645\u0647 \u0631\u0627 \u062a\u0645\u0627\u0645 \u06a9\u0646",
    "\u0645\u06a9\u0627\u0644\u0645\u0647 \u0631\u0648 \u062a\u0645\u0627\u0645 \u06a9\u0646",
    "\u0645\u06a9\u0627\u0644\u0645\u0647 \u0635\u0648\u062a\u06cc \u0631\u0627 \u062a\u0645\u0627\u0645 \u06a9\u0646",
)
_COMMANDS = f"new Set({json.dumps(_HANGUP_PHRASES, ensure_ascii=True)})"

TRANSCRIPTION = (
    'const xt=bp(vt,"recording.wav"),Qe=await '
    'im(localStorage.token,xt,c()?.audio?.stt?.language).catch(pt=>(Nt.error(`${pt}`),null));'
    'if(Qe&&(Qe.text,Qe.text!=="")){const pt=await U()(Qe.text,{_raw:!0})}'
)
TRANSCRIPTION_PATCH = (
    'const xt=bp(vt,"recording.wav"),Qe=await '
    'im(localStorage.token,xt).catch(pt=>(Nt.error(`${pt}`),null));'
    'if(!d()||e(xe)||stationCallClosing)return;'
    'if(Qe&&(Qe.text,Qe.text!=="")){'
    'if(stationHangups.has(stationNormalize(Qe.text))){await stationEndCall();return}'
    'const pt=await U()(Qe.text,{_raw:!0})}'
)
END_CALL = 'async()=>{me()?me().end():(await Ue(),await He()),Oo.set(!1),F("close")}'
ROOT = 'var xt=V4(),Qe=Ke(xt);'
ROOT_PATCH = ROOT + 'y(xt,"id","station-call-overlay");'
HANDLER = 'Ct=-55,zt=async vt=>'
HANDLER_PATCH = (
    'Ct=-55,stationHangups=' + _COMMANDS + ','
    'stationNormalize=value=>value.normalize("NFKC").toLocaleLowerCase("fa")'
    r'.replace(/[\u200c\u200d\ufeff]/gu," ")'
    r'.replace(/[.!?,;:\u060c\u061b\u061f"\x27`()[\]{}<>\u2026\-\u2013\u2014]/gu," ")'
    r'.replace(/[\u064a\u0649]/g,"\u06cc").replace(/\u0643/g,"\u06a9")'
    r'.replace(/\s+/gu," ").trim(),'
    'stationEndCall=async()=>{if(stationCallClosing)return;stationCallClosing=!0;'
    'me()?me().end():(await Ue(),await He()),Oo.set(!1),F("close")},zt=async vt=>'
)
STATE = 'let j=p(o,"eventTarget",8),U=p(o,"submitPrompt",8)'
STATE_PATCH = 'let stationCallClosing=!1,' + STATE.removeprefix('let ')


def patch_text(text: str, *, expected_sha256: str = EXPECTED_SHA256) -> str:
    digest = hashlib.sha256(text.encode()).hexdigest()
    if digest != expected_sha256:
        raise ValueError(f"unexpected Open WebUI chunk sha256: {digest}")
    if text.count("voiceInterruption??!1") != 2:
        raise ValueError("expected two disabled-by-default interruption gates")
    for anchor, replacement in (
        (STATE, STATE_PATCH),
        (HANDLER, HANDLER_PATCH),
        (TRANSCRIPTION, TRANSCRIPTION_PATCH),
        (END_CALL, 'stationEndCall'),
        (ROOT, ROOT_PATCH),
    ):
        if text.count(anchor) != 1:
            raise ValueError(f"expected exactly one compiled anchor: {anchor[:90]}")
        text = text.replace(anchor, replacement)
    return text


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    patched = patch_text(args.input.read_text(encoding="utf-8"))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(patched, encoding="utf-8", newline="")
    print(f"patched {args.output} sha256={hashlib.sha256(patched.encode()).hexdigest()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
