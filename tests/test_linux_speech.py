from __future__ import annotations

import importlib.util
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
PATH = ROOT / "install/linux/workstation/speech.py"
spec = importlib.util.spec_from_file_location("speech", PATH)
speech = importlib.util.module_from_spec(spec)
assert spec and spec.loader
spec.loader.exec_module(speech)


class LinuxSpeechTests(unittest.TestCase):
    def test_pins_qwen_pair_and_bilingual_piper(self):
        self.assertEqual(speech.ASR_REPO, "ggml-org/Qwen3-ASR-1.7B-GGUF")
        self.assertEqual(len(speech.ASR_REVISION), 40)
        self.assertEqual(set(speech.PIPER_VOICES), {"en", "fa"})
        self.assertEqual(speech.PIPER_VERSION, "1.8.0")

    def test_memory_guard_rejects_weak_host(self):
        with self.assertRaisesRegex(ValueError, "100 MiB available"):
            speech.guard_memory(2700, available=100)

    def test_commands_are_cpu_loopback_and_single_request(self):
        command = speech.asr_command(Path("model.gguf"), Path("mmproj.gguf"))
        self.assertIn("--n-gpu-layers", command)
        self.assertIn("0", command)
        self.assertIn("--parallel", command)
        self.assertIn("1", command)
        self.assertIn("127.0.0.1", command)

    def test_compose_keeps_optional_speech_profiles_loopback_only(self):
        compose = (PATH.parent / "speech.compose.yaml").read_text(encoding="utf-8")
        self.assertIn("  piper:", compose)
        self.assertIn("  asr:", compose)
        self.assertIn("STATION_PIPER_PORT", compose)
        self.assertIn("STATION_ASR_PORT", compose)
        self.assertIn("STATION_PIPER_IMAGE", compose)
        self.assertNotIn("- .:/opt/ai-station", compose)
        self.assertIn("127.0.0.1", compose)
        self.assertNotIn("gpus:", compose)

    def test_prepare_assets_rejects_unknown_tool(self):
        with self.assertRaisesRegex(ValueError, "piper or asr"):
            speech.prepare_assets(Path("/tmp/no-station"), "all")


if __name__ == "__main__":
    unittest.main()
