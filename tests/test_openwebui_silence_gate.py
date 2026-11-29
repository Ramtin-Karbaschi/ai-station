import hashlib
import sys
import types
import unittest
import asyncio
from unittest.mock import Mock, patch

from apps.voice.webui import patch_audio_router as router_patch
from apps.voice.webui import station_silence


class WebUISilenceGateTests(unittest.TestCase):
    def _fake_runtime(self, timestamps=None, *, decode_error=None, call_size=100):
        class FakeArray(list):
            def reshape(self, *_shape):
                return self

            def astype(self, _kind):
                return self

            def __truediv__(self, divisor):
                return [value / divisor for value in self]

        class FakeFrame:
            def to_ndarray(self):
                return FakeArray([1000] * 8000)

        class FakeContainer:
            streams = types.SimpleNamespace(audio=[object()])

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return None

            def decode(self, **_kwargs):
                return [FakeFrame()]

        class FakeResampler:
            def __init__(self, **_kwargs):
                pass

            def resample(self, frame):
                return [] if frame is None else [frame]

        av = types.ModuleType("av")
        av.open = Mock(side_effect=decode_error) if decode_error else Mock(return_value=FakeContainer())
        av_audio = types.ModuleType("av.audio")
        av_resampler = types.ModuleType("av.audio.resampler")
        av_resampler.AudioResampler = FakeResampler
        av.audio = av_audio
        av_audio.resampler = av_resampler
        numpy = types.ModuleType("numpy")
        numpy.float32 = "float32"
        numpy.empty = lambda *_args, **_kwargs: []
        numpy.concatenate = lambda arrays: [value for array in arrays for value in array]

        fw_vad = types.ModuleType("faster_whisper.vad")
        fw_vad.get_speech_timestamps = Mock(return_value=timestamps or [])

        return {
            "av": av,
            "av.audio": av_audio,
            "av.audio.resampler": av_resampler,
            "numpy": numpy,
            "faster_whisper.vad": fw_vad,
        }, av, fw_vad, call_size

    def test_short_silence_is_rejected_and_short_speech_is_retained(self):
        for timestamps, expected in (([], False), ([{"start": 0, "end": 5600}], True)):
            modules, av, vad, call_size = self._fake_runtime(timestamps=timestamps)
            with patch("apps.voice.webui.station_silence.os.path.getsize", return_value=call_size), patch.dict(sys.modules, modules):
                self.assertIs(station_silence.has_call_speech("recording.wav"), expected)
            vad.get_speech_timestamps.assert_called_once()
            self.assertEqual(vad.get_speech_timestamps.call_args.kwargs["threshold"], 0.4)
            self.assertEqual(vad.get_speech_timestamps.call_args.kwargs["min_speech_duration_ms"], 150)
            av.open.assert_called_once_with("recording.wav", mode="r", metadata_errors="ignore")

    def test_oversized_call_fails_closed_before_decode(self):
        modules, av, vad, _ = self._fake_runtime()
        with patch("apps.voice.webui.station_silence.os.path.getsize", return_value=station_silence.MAX_CALL_BYTES + 1), patch.dict(sys.modules, modules):
            self.assertFalse(station_silence.has_call_speech("recording.wav"))
        av.open.assert_not_called()
        vad.get_speech_timestamps.assert_not_called()

    def test_undecodable_short_call_fails_closed(self):
        modules, _, _, call_size = self._fake_runtime(decode_error=ValueError("bad media"))
        with patch("apps.voice.webui.station_silence.os.path.getsize", return_value=call_size), patch.dict(sys.modules, modules):
            self.assertFalse(station_silence.has_call_speech("recording.wav"))

    def test_router_patch_is_pinned_and_returns_empty_before_upstream(self):
        fixture = "async def endpoint():\n" + router_patch.ROUTER_ANCHOR
        digest = hashlib.sha256(fixture.encode()).hexdigest()
        patched = router_patch.patch_text(fixture, expected_sha256=digest)
        self.assertLess(patched.index("if safe_name == 'recording.wav':"), patched.index("await transcribe("))
        self.assertIn("return {'text': '', 'filename': os.path.basename(file_path)}", patched)

    def test_silent_call_returns_before_transcribe_is_called(self):
        fixture = (
            "async def endpoint(safe_name, file_path, request=None, metadata=None, user=None):\n"
            "    try:\n"
            + router_patch.ROUTER_ANCHOR
            + "            return result\n"
            + "    except Exception:\n"
            + "        return {'text': 'error'}\n"
        )
        digest = hashlib.sha256(fixture.encode()).hexdigest()
        patched = router_patch.patch_text(fixture, expected_sha256=digest)
        open_webui = types.ModuleType("open_webui")
        utils = types.ModuleType("open_webui.utils")
        silence = types.ModuleType("open_webui.utils.station_silence")
        silence.has_call_speech = Mock(return_value=False)
        open_webui.utils = utils
        utils.station_silence = silence
        os_helpers = types.SimpleNamespace(
            path=types.SimpleNamespace(basename=__import__("os").path.basename), remove=Mock()
        )
        namespace = {"asyncio": asyncio, "os": os_helpers, "transcribe": Mock(side_effect=AssertionError("upstream called"))}
        with patch.dict(sys.modules, {
            "open_webui": open_webui,
            "open_webui.utils": utils,
            "open_webui.utils.station_silence": silence,
        }):
            exec(patched, namespace)
            result = asyncio.run(namespace["endpoint"]("recording.wav", "/tmp/clip"))
        self.assertEqual(result, {"text": "", "filename": "clip"})
        os_helpers.remove.assert_called_once_with("/tmp/clip")
        namespace["transcribe"].assert_not_called()

    def test_speech_call_continues_to_transcribe(self):
        fixture = (
            "async def endpoint(safe_name, file_path, request=None, metadata=None, user=None):\n"
            "    try:\n"
            + router_patch.ROUTER_ANCHOR
            + "            return result\n"
            + "    except Exception:\n"
            + "        return {'text': 'error'}\n"
        )
        patched = router_patch.patch_text(
            fixture, expected_sha256=hashlib.sha256(fixture.encode()).hexdigest()
        )
        open_webui = types.ModuleType("open_webui")
        utils = types.ModuleType("open_webui.utils")
        silence = types.ModuleType("open_webui.utils.station_silence")
        silence.has_call_speech = Mock(return_value=True)
        open_webui.utils = utils
        utils.station_silence = silence

        async def transcribe(*args):
            return {"text": "recognized speech"}

        namespace = {"asyncio": asyncio, "os": __import__("os"), "transcribe": Mock(side_effect=transcribe)}
        with patch.dict(sys.modules, {
            "open_webui": open_webui,
            "open_webui.utils": utils,
            "open_webui.utils.station_silence": silence,
        }):
            exec(patched, namespace)
            result = asyncio.run(namespace["endpoint"]("recording.wav", "/tmp/clip"))
        self.assertEqual(result, {"text": "recognized speech"})
        namespace["transcribe"].assert_called_once()

    def test_router_patch_rejects_unexpected_source_and_duplicate_anchor(self):
        with self.assertRaisesRegex(ValueError, "unexpected Open WebUI audio router"):
            router_patch.patch_text("changed source")
        duplicate = router_patch.ROUTER_ANCHOR * 2
        digest = hashlib.sha256(duplicate.encode()).hexdigest()
        with self.assertRaisesRegex(ValueError, "one pinned transcription call"):
            router_patch.patch_text(duplicate, expected_sha256=digest)


if __name__ == "__main__":
    unittest.main()
