import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class VerifyJsonTest(unittest.TestCase):
    def test_down_runtime_skips_chat_and_reports_remaining_checks(self):
        commands = {
            "curl": """case "$*" in
    *8082/v1/models*|*3000*) exit 7 ;;
    *audio/transcriptions*) printf '422' ;;
    *8888/health*) printf '{"active_runtime_mode":"gpu"}' ;;
    *chat/completions*) touch "$UNEXPECTED_CHAT"; exit 7 ;;
esac""",
            "docker": """case "$1" in
    ps) echo ai-station-llm-general ;;
    exec)
        case "$*" in *'-i ai-station-tika'*) touch "$UNEXPECTED_OCR_STDIN" ;; esac
        echo 'container detail must stay out of JSON'
        exit 1 ;;
    network) exit 0 ;;
    *) exit 92 ;;
esac""",
            "ss": "printf '%s\n' 'LISTEN 0 128 127.0.0.1:4000 *:*' "
            "'LISTEN 0 128 127.0.0.1:8888 *:*' 'LISTEN 0 128 127.0.0.1:88900 *:*'",
            "ip": "exit 0",
            "systemctl": 'touch "$UNEXPECTED_START"; exit 92',
        }
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            for name, body in commands.items():
                command = directory / name
                command.write_text("#!/bin/sh\n" + body + "\n", encoding="utf-8")
                command.chmod(0o755)
            chat_attempt = directory / "chat-attempt"
            start_attempt = directory / "start-attempt"
            ocr_stdin = directory / "ocr-stdin"
            result = subprocess.run(
                ["bash", str(ROOT / "scripts/ai"), "verify", "--json"],
                env={
                    **os.environ,
                    "PATH": f"{directory}{os.pathsep}{os.environ['PATH']}",
                    "AI_ACTIVE_PROFILE_FILE": str(directory / "missing-profile"),
                    "UNEXPECTED_CHAT": str(chat_attempt),
                    "UNEXPECTED_START": str(start_attempt),
                    "UNEXPECTED_OCR_STDIN": str(ocr_stdin),
                },
                capture_output=True,
                text=True,
                timeout=15,
            )
            self.assertFalse(chat_attempt.exists())
            self.assertFalse(start_attempt.exists())
            self.assertFalse(ocr_stdin.exists())
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr, "")
        report = json.loads(result.stdout)
        self.assertEqual(report["schema_version"], 1)
        self.assertFalse(report["ok"])
        self.assertNotIn("container detail", result.stdout)
        checks = {check["id"]: check for check in report["checks"]}
        self.assertEqual(len(checks), len(report["checks"]))
        for check in ("open_webui", "ui_gateway_binding", "active_runtime", "whisper"):
            self.assertEqual(checks[check]["status"], "failed")
            self.assertTrue(checks[check]["next_step"])
        self.assertEqual(checks["public_chat"]["status"], "skipped")
        self.assertEqual(checks["docker_network"]["status"], "passed")

    def test_preflight_separates_disk_and_docker_failures(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            for name, body in {
                "df": "printf '%s\n' 'Filesystem 1024-blocks Used Available' 'disk 1024 1023 1'",
                "docker": "exit 1",
            }.items():
                command = directory / name
                command.write_text("#!/bin/sh\n" + body + "\n", encoding="utf-8")
                command.chmod(0o755)
            result = subprocess.run(
                ["bash", str(ROOT / "scripts/preflight-install.sh"), "--json",
                 "--no-gpu", "--min-free-gb", "1", "--data-root", str(directory)],
                env={**os.environ, "PATH": f"{directory}{os.pathsep}{os.environ['PATH']}"},
                capture_output=True,
                text=True,
                timeout=15,
            )
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr, "")
        self.assertNotIn(tmp, result.stdout)
        report = json.loads(result.stdout)
        self.assertFalse(report["ok"])
        checks = {check["id"]: check for check in report["checks"]}
        for check in ("storage_capacity", "docker_daemon", "docker_compose"):
            self.assertEqual(checks[check]["status"], "failed")
            self.assertTrue(checks[check]["next_step"])
        self.assertEqual(checks["nvidia_gpu"]["status"], "warning")


if __name__ == "__main__":
    unittest.main()
