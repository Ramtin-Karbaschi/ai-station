"""Bounded, call-only speech admission using faster-whisper's cached Silero VAD."""

from __future__ import annotations

import os
import time


MAX_SCAN_SECONDS = 300.0
MAX_CALL_BYTES = 20 * 1024 * 1024
MAX_SCAN_WALL_SECONDS = 8.0
MIN_SPEECH_DURATION_MS = 150


def has_call_speech(file_path: str) -> bool | None:
    """Return speech/no-speech for short call clips, or None when out of scope.

    The caller uses this only for the CallOverlay's exact ``recording.wav``
    filename. Container detection is content based because MediaRecorder may
    label WebM/Opus bytes as WAV. Decoding is streamed with a fixed sample,
    byte, and wall-time budget; hitting any limit fails closed for call audio.
    """
    try:
        if os.path.getsize(file_path) > MAX_CALL_BYTES:
            return False
        import av
        import numpy as np
        from av.audio.resampler import AudioResampler
        from faster_whisper.vad import get_speech_timestamps

        sample_rate = 16000
        scan_samples = int(MAX_SCAN_SECONDS * sample_rate)
        step_samples = sample_rate // 2
        window_samples = sample_rate
        rolling = np.empty(0, dtype=np.float32)
        scanned = 0
        started = time.monotonic()
        resampler = AudioResampler(format="s16", layout="mono", rate=sample_rate)

        def has_speech(window) -> bool:
            timestamps = get_speech_timestamps(
                window,
                threshold=0.4,
                min_speech_duration_ms=MIN_SPEECH_DURATION_MS,
                min_silence_duration_ms=100,
                speech_pad_ms=0,
            )
            return bool(timestamps)

        def scan_frame(frame) -> bool:
            nonlocal rolling, scanned
            samples = frame.to_ndarray().reshape(-1).astype(np.float32) / 32768.0
            for offset in range(0, len(samples), step_samples):
                if time.monotonic() - started >= MAX_SCAN_WALL_SECONDS:
                    raise TimeoutError("call speech scan budget exceeded")
                if scanned >= scan_samples:
                    raise TimeoutError("call speech sample budget exceeded")
                part = samples[offset : offset + step_samples]
                part = part[: scan_samples - scanned]
                if not len(part):
                    return False
                scanned += len(part)
                rolling = np.concatenate((rolling, part))[-window_samples:]
                if len(rolling) >= sample_rate * MIN_SPEECH_DURATION_MS // 1000 and has_speech(rolling):
                    return True
            return False

        with av.open(file_path, mode="r", metadata_errors="ignore") as container:
            if not container.streams.audio:
                return False
            for decoded_frame in container.decode(audio=0):
                for frame in resampler.resample(decoded_frame):
                    if scan_frame(frame):
                        return True
            for frame in resampler.resample(None):
                if scan_frame(frame):
                    return True
        return False
    except Exception:
        # A call clip that cannot be decoded/classified must not turn into a
        # fabricated user instruction. The ordinary upload route is untouched.
        return False
