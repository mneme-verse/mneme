#!/usr/bin/env python3
"""Unit tests for prepare_ru_manifests.py helpers (CSV, HF audio, RuLS speaker, cache, atomic writes)."""

from __future__ import annotations

import json
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))


def _load_prepare_module():
    """Import prepare_ru_manifests even when optional ML/audio deps are absent."""
    stubs: dict[str, types.ModuleType] = {}

    if "numpy" not in sys.modules:
        try:
            import numpy  # noqa: F401
        except ImportError:
            np_stub = types.ModuleType("numpy")
            np_stub.ndarray = object
            np_stub.float32 = "float32"
            np_stub.asarray = lambda x, dtype=None: x
            stubs["numpy"] = np_stub

    if "soundfile" not in sys.modules:
        try:
            import soundfile  # noqa: F401
        except ImportError:
            sf_stub = types.ModuleType("soundfile")
            stubs["soundfile"] = sf_stub

    if "scipy" not in sys.modules:
        try:
            import scipy.signal  # noqa: F401
        except ImportError:
            scipy_stub = types.ModuleType("scipy")
            signal_stub = types.ModuleType("scipy.signal")
            signal_stub.resample_poly = lambda x, up, down: x
            scipy_stub.signal = signal_stub
            stubs["scipy"] = scipy_stub
            stubs["scipy.signal"] = signal_stub

    if "tqdm" not in sys.modules:
        try:
            import tqdm  # noqa: F401
        except ImportError:
            tqdm_stub = types.ModuleType("tqdm")
            tqdm_stub.tqdm = lambda it, **kwargs: it
            stubs["tqdm"] = tqdm_stub

    with mock.patch.dict(sys.modules, stubs):
        if "prepare_ru_manifests" in sys.modules:
            del sys.modules["prepare_ru_manifests"]
        import prepare_ru_manifests

        return prepare_ru_manifests


pm = _load_prepare_module()


class _FakeSamples:
    def __init__(self, data, sample_rate: int) -> None:
        self.data = data
        self.sample_rate = sample_rate


class _FakeTensor:
    def __init__(self, arr) -> None:
        self._arr = arr

    def detach(self):
        return self

    def cpu(self):
        return self

    def numpy(self):
        return self._arr


class _FakeAudioDecoder:
    def __init__(self, arr, sample_rate: int) -> None:
        self._arr = arr
        self._sr = sample_rate

    def get_all_samples(self):
        return _FakeSamples(_FakeTensor(self._arr), self._sr)


class TestPrepareRuManifests(unittest.TestCase):
    def test_detect_csv_delimiter(self) -> None:
        self.assertEqual(
            pm.detect_csv_delimiter("audio_path|speaker_id|text|emotion|duration\r\n"),
            "|",
        )
        self.assertEqual(pm.detect_csv_delimiter("a,b,c\n"), ",")
        self.assertEqual(pm.detect_csv_delimiter("a\tb\tc\n"), "\t")
        self.assertEqual(pm.detect_csv_delimiter("a;b;c\n"), ";")
        self.assertEqual(pm.detect_csv_delimiter("single_col\n"), ",")

    def test_parse_ruls_speaker_id(self) -> None:
        self.assertEqual(
            pm.parse_ruls_speaker_id(
                {"audio_filepath": "audio/295/162/Leo-Tolstoy-Detstvo-RUSSIAN-01_0001.wav"}
            ),
            "ruls_295",
        )
        self.assertEqual(
            pm.parse_ruls_speaker_id(
                {"audio_filepath": "audio/8086/9515/icemarch_01_gul_0056.wav"}
            ),
            "ruls_8086",
        )
        self.assertEqual(pm.parse_ruls_speaker_id({"speaker_id": "42"}), "ruls_42")
        self.assertEqual(pm.parse_ruls_speaker_id({"id": "77-100-01"}), "ruls_77")

    def test_extract_hf_audio_dict_and_decoder(self) -> None:
        self.assertIsNone(pm.extract_hf_audio(None))
        arr, sr = pm.extract_hf_audio({"array": [0.1, -0.1], "sampling_rate": 16000})
        self.assertEqual(arr, [0.1, -0.1])
        self.assertEqual(sr, 16000)

        dec = _FakeAudioDecoder([0.2, 0.3], 24000)
        arr2, sr2 = pm.extract_hf_audio(dec)
        self.assertEqual(arr2, [0.2, 0.3])
        self.assertEqual(sr2, 24000)

    def test_atomic_write_jsonl_and_json(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp)
            jsonl_path = out_dir / "train.jsonl"
            n = pm.write_jsonl(jsonl_path, [{"id": "1", "text": "приве́т"}, {"id": "2", "text": "мир"}])
            self.assertEqual(n, 2)
            self.assertFalse((out_dir / ".train.jsonl.tmp").exists())
            rows = pm.read_jsonl(jsonl_path)
            self.assertEqual(rows[0]["text"], "приве́т")

            json_path = out_dir / "summary.json"
            pm.write_json_atomic(json_path, {"ok": True, "lang": "ru"})
            self.assertFalse((out_dir / ".summary.json.tmp").exists())
            self.assertEqual(json.loads(json_path.read_text(encoding="utf-8")), {"ok": True, "lang": "ru"})

    def test_source_cache_roundtrip_and_invalidation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_dir = root / "cache"
            wav_path = root / "clip.flac"
            wav_path.write_bytes(b"fake-audio")

            meta = {"audio_format": "flac", "runorm_model": "base", "schema_v": 2}
            recs = [{"id": "d1", "audio_path": str(wav_path), "text": "приве́т", "duration_s": 2.0}]
            refs = [{"ref_id": "masha_ref", "audio_path": str(wav_path), "text": "приве́т"}]

            pm.save_source_cache(cache_dir, "dialogs", meta, recs, refs=refs)

            hit = pm.load_source_cache(cache_dir, "dialogs", meta, has_refs=True)
            self.assertIsNotNone(hit)
            self.assertEqual(hit[0], recs)
            self.assertEqual(hit[1], refs)

            # Changed parameter invalidates cache.
            self.assertIsNone(
                pm.load_source_cache(cache_dir, "dialogs", {**meta, "runorm_model": "lite"}, has_refs=True)
            )

            # Missing audio file invalidates cache.
            wav_path.unlink()
            self.assertIsNone(pm.load_source_cache(cache_dir, "dialogs", meta, has_refs=True))

    def test_empty_records_not_cached(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cache_dir = Path(tmp) / "cache"
            pm.save_source_cache(cache_dir, "ruls", {"schema_v": 2}, [])
            self.assertFalse((cache_dir / "ruls.jsonl").exists())
            self.assertFalse((cache_dir / "ruls.meta.json").exists())

    def test_text_accentizer_v2_uses_process_all_only(self) -> None:
        calls: list[tuple[str, object]] = []

        class _FakeRUAccent:
            def load(self, **kwargs):
                calls.append(("load", kwargs))

            def process_yo(self, text: str) -> str:
                calls.append(("yo", text))
                return text

            def process_all(self, text: str) -> str:
                calls.append(("all", text))
                return f"+{text}"

        fake_mod = types.ModuleType("ruaccent")
        fake_mod.RUAccent = _FakeRUAccent
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(sys.modules, {"ruaccent": fake_mod}):
            wd = Path(tmp) / "ruaccent_cache"
            acc = pm.TextAccentizer(enabled=True, model_size="cascade", threads=3, workdir=wd)
            out = acc.accentize("елка")
            self.assertEqual(out, "+елка")
            self.assertEqual(
                calls,
                [
                    ("load", {"model": "cascade", "use_dictionary": True, "threads": 3, "workdir": str(wd)}),
                    ("all", "елка"),
                ],
            )

    def test_text_accentizer_legacy_uses_yo_and_all(self) -> None:
        calls: list[tuple[str, object]] = []

        class _FakeRUAccent:
            def load(self, **kwargs):
                calls.append(("load", kwargs))

            def process_yo(self, text: str) -> str:
                calls.append(("yo", text))
                return text.replace("е", "ё")

            def process_all(self, text: str) -> str:
                calls.append(("all", text))
                return f"+{text}"

        fake_mod = types.ModuleType("ruaccent")
        fake_mod.RUAccent = _FakeRUAccent
        with mock.patch.dict(sys.modules, {"ruaccent": fake_mod}):
            acc = pm.TextAccentizer(enabled=True, model_size="big_poetry", device="cpu")
            out = acc.accentize("елка")
            self.assertEqual(out, "+ёлка")
            self.assertEqual(
                calls,
                [
                    ("load", {"omograph_model_size": "big_poetry", "use_dictionary": True, "device": "cpu", "workdir": None}),
                    ("yo", "елка"),
                    ("all", "ёлка"),
                ],
            )

    def test_download_hf_snapshot_cached_local_first_and_fallbacks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            snap_dir = Path(tmp) / "snap"
            snap_dir.mkdir()
            calls: list[dict] = []

            def _fake_snapshot_download(**kwargs):
                calls.append(kwargs)
                return str(snap_dir)

            fake_hf = types.ModuleType("huggingface_hub")
            fake_hf.snapshot_download = _fake_snapshot_download

            with mock.patch.dict(sys.modules, {"huggingface_hub": fake_hf}):
                # Valid local cache: single call with local_files_only=True.
                res = pm.download_hf_snapshot_cached(
                    "org/repo",
                    allow_patterns=["data/*"],
                    validator=lambda d: d == snap_dir,
                    tag="test",
                )
                self.assertEqual(res, snap_dir)
                self.assertEqual(len(calls), 1)
                self.assertTrue(calls[0].get("local_files_only"))

                # Partial/invalid cache: falls back to online call without local_files_only.
                calls.clear()
                res = pm.download_hf_snapshot_cached(
                    "org/repo",
                    allow_patterns=["data/*"],
                    validator=lambda _d: False,
                    tag="test",
                )
                self.assertEqual(res, snap_dir)
                self.assertEqual(len(calls), 2)
                self.assertTrue(calls[0].get("local_files_only"))
                self.assertNotIn("local_files_only", calls[1])

                # force_refresh=True skips local_files_only probe entirely.
                calls.clear()
                res = pm.download_hf_snapshot_cached(
                    "org/repo",
                    allow_patterns=["data/*"],
                    force_refresh=True,
                    tag="test",
                )
                self.assertEqual(res, snap_dir)
                self.assertEqual(len(calls), 1)
                self.assertNotIn("local_files_only", calls[0])


if __name__ == "__main__":
    unittest.main()
