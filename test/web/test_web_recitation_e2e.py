import array
import math
import shutil
import subprocess
import sys
import tempfile
import unittest
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "test" / "e2e"))

import web_recitation_e2e  # noqa: E402


def _write_wav(path: Path, samples: array.array, framerate: int = 16000) -> None:
    data = array.array("h", samples)
    if sys.byteorder != "little":
        data.byteswap()
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(framerate)
        wf.writeframes(data.tobytes())


def _read_wav(path: Path) -> tuple[int, array.array]:
    with wave.open(str(path), "rb") as wf:
        framerate = wf.getframerate()
        raw = wf.readframes(wf.getnframes())
    samples = array.array("h")
    samples.frombytes(raw)
    if sys.byteorder != "little":
        samples.byteswap()
    return framerate, samples


def _tone(duration_s: float, *, framerate: int = 16000, amp: int = 8000) -> list[int]:
    count = int(framerate * duration_s)
    return [int(amp * math.sin(2.0 * math.pi * 440.0 * i / framerate)) for i in range(count)]


def _measure_edge_silence(
    path: Path,
    *,
    rms_threshold: float = 0.005,
    frame_ms: int = 20,
) -> tuple[float, float]:
    framerate, samples = _read_wav(path)
    frame_len = max(1, int(framerate * frame_ms / 1000))
    first_active: int | None = None
    last_active: int | None = None
    for idx, offset in enumerate(range(0, len(samples), frame_len)):
        chunk = samples[offset : offset + frame_len]
        if not chunk:
            break
        rms = math.sqrt(sum((s / 32768.0) ** 2 for s in chunk) / len(chunk))
        if rms >= rms_threshold:
            if first_active is None:
                first_active = idx
            last_active = idx
    if first_active is None or last_active is None:
        duration = len(samples) / framerate
        return duration, 0.0
    leading_s = (first_active * frame_len) / framerate
    trailing_s = max(0, len(samples) - (last_active + 1) * frame_len) / framerate
    return leading_s, trailing_s


class WebRecitationE2ETest(unittest.TestCase):
    def test_imports_without_playwright(self) -> None:
        script = (
            "import sys; "
            "sys.modules['playwright'] = None; "
            f"sys.path.insert(0, {str(ROOT / 'test' / 'e2e')!r}); "
            "import web_recitation_e2e; "
            "assert 'playwright' not in sys.modules or sys.modules['playwright'] is None"
        )
        proc = subprocess.run(
            [sys.executable, "-c", script],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr or proc.stdout)

    def test_trim_loop_silence_caps_excess_padding(self) -> None:
        framerate = 16000
        lead_samples = [0] * int(framerate * 1.5)
        tone_samples = _tone(1.0, framerate=framerate)
        trail_samples = [0] * int(framerate * 3.0)
        original = array.array("h", lead_samples + tone_samples + trail_samples)

        with tempfile.TemporaryDirectory() as tmpdir:
            wav_path = Path(tmpdir) / "excess.wav"
            _write_wav(wav_path, original, framerate=framerate)

            web_recitation_e2e.trim_loop_silence(wav_path)

            out_rate, trimmed = _read_wav(wav_path)
            self.assertEqual(out_rate, framerate)
            duration_s = len(trimmed) / out_rate
            self.assertGreaterEqual(duration_s, 2.35)
            self.assertLessEqual(duration_s, 2.45)

            leading_s, trailing_s = _measure_edge_silence(wav_path)
            self.assertGreaterEqual(leading_s, 0.40)
            self.assertLessEqual(leading_s, 0.50)
            self.assertGreaterEqual(trailing_s, 0.90)
            self.assertLessEqual(trailing_s, 1.00)

            tone_start = int(out_rate * 0.45)
            self.assertEqual(
                list(trimmed[tone_start : tone_start + len(tone_samples)]),
                tone_samples,
            )

    def test_trim_loop_silence_preserves_short_padding_and_silent_wav(self) -> None:
        framerate = 16000
        short_samples = array.array(
            "h",
            [0] * int(framerate * 0.1)
            + _tone(0.5, framerate=framerate)
            + [0] * int(framerate * 0.2),
        )
        silent_samples = array.array("h", [0] * int(framerate * 2.0))

        with tempfile.TemporaryDirectory() as tmpdir:
            short_path = Path(tmpdir) / "short.wav"
            _write_wav(short_path, short_samples, framerate=framerate)
            web_recitation_e2e.trim_loop_silence(short_path)
            _, short_out = _read_wav(short_path)
            self.assertEqual(short_out, short_samples)

            silent_path = Path(tmpdir) / "silent.wav"
            _write_wav(silent_path, silent_samples, framerate=framerate)
            web_recitation_e2e.trim_loop_silence(silent_path)
            _, silent_out = _read_wav(silent_path)
            self.assertEqual(silent_out, silent_samples)

    def test_fixture_audio_loop_silence_within_vad_and_timeout_bounds(self) -> None:
        has_ffmpeg = shutil.which("ffmpeg") is not None
        has_av = False
        if not has_ffmpeg:
            try:
                import av  # noqa: F401

                has_av = True
            except ImportError:
                has_av = False
        if not has_ffmpeg and not has_av:
            self.skipTest("Neither ffmpeg nor av is available to decode Ogg fixtures")

        for fixture in (
            web_recitation_e2e.FIXTURE_AUDIO,
            web_recitation_e2e.LONG_FIXTURE_AUDIO,
        ):
            with self.subTest(fixture=fixture.name):
                wav_path = web_recitation_e2e.decode_audio_to_temp_wav(fixture)
                try:
                    leading_s, trailing_s = _measure_edge_silence(wav_path)
                    self.assertGreaterEqual(leading_s, 0.35)
                    self.assertLessEqual(leading_s, 0.50)
                    self.assertGreaterEqual(trailing_s, 0.85)
                    self.assertLessEqual(trailing_s, 1.00)
                    wrap_s = leading_s + trailing_s
                    self.assertGreaterEqual(wrap_s, 0.90)
                    self.assertLessEqual(wrap_s, 1.60)
                finally:
                    wav_path.unlink(missing_ok=True)


if __name__ == "__main__":
    unittest.main()
