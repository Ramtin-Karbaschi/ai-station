from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(os.name == "posix", "chat canary uses Bash")
class ChatReadinessTests(unittest.TestCase):
    def test_public_canary_sends_deterministic_generation_parameters(self) -> None:
        command = r'''
source "$1"
curl() {
    while (( $# )); do
        if [[ "$1" == --data-binary ]]; then
            printf '%s\n' "$2" >&3
            break
        fi
        shift
    done
    printf '%s\n200' '{"choices":[{"message":{"content":"OK"}}]}'
}
ai_chat_generation_canary http://127.0.0.1:4000/v1/chat/completions test-model "" probe 1 1 false 128 false 3>&1
'''
        result = subprocess.run(
            ["bash", "-c", command, "bash", str(ROOT / "scripts/lib/chat-readiness.sh")],
            check=True,
            capture_output=True,
            text=True,
        )
        request, message = result.stdout.splitlines()
        payload = json.loads(request)
        self.assertEqual(payload["temperature"], 0)
        self.assertEqual(payload["max_tokens"], 128)
        self.assertIn("generated a non-empty chat completion", message)

    def test_public_canary_requires_visible_text(self) -> None:
        hidden_only = json.dumps(
            {"choices": [{"message": {"content": "", "reasoning_content": "synthetic"}}]}
        )
        command = 'source "$1"; printf "%s" "$2" | ai_chat_completion_response_valid "$3"'
        for allow_reasoning, expected in (("false", 1), ("true", 0)):
            with self.subTest(allow_reasoning=allow_reasoning):
                result = subprocess.run(
                    [
                        "bash", "-c", command, "bash",
                        str(ROOT / "scripts/lib/chat-readiness.sh"), hidden_only, allow_reasoning,
                    ],
                    capture_output=True,
                    text=True,
                )
                self.assertEqual(result.returncode, expected, result.stderr)
                self.assertEqual(result.stdout, "")
