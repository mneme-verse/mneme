#!/usr/bin/env python3
"""Unit tests for prepare_ru_manifests.py helpers (CSV, HF audio, RuLS speaker, cache, atomic writes)."""

from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

try:
    import numpy as _real_np

    _HAS_REAL_NUMPY = True
except ImportError:
    _real_np = None
    _HAS_REAL_NUMPY = False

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

    def test_parse_allowed_emotions(self) -> None:
        self.assertEqual(pm.parse_allowed_emotions("neutral,poem"), {"neutral", "poem"})
        self.assertEqual(pm.parse_allowed_emotions(" Poem , Neutral "), {"neutral", "poem"})
        self.assertIsNone(pm.parse_allowed_emotions("all"))
        self.assertIsNone(pm.parse_allowed_emotions(""))
        self.assertIsNone(pm.parse_allowed_emotions("neutral,all"))

    def test_score_dialogs_ref(self) -> None:
        is_prim_decl, score_poem = pm.score_dialogs_ref("Ти́хий ве́чер.", 6.5, 30.0, "poem")
        self.assertTrue(is_prim_decl)

        is_prim_q, _ = pm.score_dialogs_ref("Как дела́?", 6.5, 30.0, "poem")
        self.assertFalse(is_prim_q)

        is_prim_exc, _ = pm.score_dialogs_ref("Приве́т!", 6.5, 30.0, "neutral")
        self.assertFalse(is_prim_exc)

        _, score_neutral = pm.score_dialogs_ref("Ти́хий ве́чер.", 6.5, 30.0, "neutral")
        self.assertGreater(score_poem, score_neutral)

        _, score_off_len = pm.score_dialogs_ref("Ти́хий ве́чер.", 5.1, 30.0, "poem")
        self.assertGreater(score_poem, score_off_len)

    def test_parse_cv_tsv_unescaped_quotes_and_filters(self) -> None:
        header = "client_id\tpath\tsentence\tup_votes\tdown_votes\n"
        lines = [
            'spk1\tclip1.mp3\tОн сказал "Цитата" тихо.\t2\t0\n',
            "spk2\tclip2.mp3\tПлохая запись.\t1\t1\n",
            "spk3\tclip3.mp3\t\t2\t0\n",
            "\tclip4.mp3\tБез диктора.\t2\t0\n",
            "spk5\tclip5.mp3\tХорошая фраза.\t0\t\n",
        ]
        with tempfile.TemporaryDirectory() as tmp:
            tsv_path = Path(tmp) / "train.tsv"
            tsv_path.write_text(header + "".join(lines), encoding="utf-8")
            rows = pm.parse_cv_tsv(tsv_path)
            self.assertEqual(len(rows), 2)
            self.assertEqual(rows[0]["client_id"], "spk1")
            self.assertEqual(rows[0]["sentence"], 'Он сказал "Цитата" тихо.')
            self.assertEqual(rows[1]["client_id"], "spk5")

    def test_decode_audio_bytes_ffmpeg_fallback(self) -> None:
        class _FakeSoundFileCtx:
            def __init__(self, bio) -> None:
                self._data = bio.getvalue()
                self.samplerate = 24000

            def __enter__(self):
                if self._data == b"raw-mp3-bytes":
                    raise RuntimeError("unsupported format")
                return self

            def __exit__(self, exc_type, exc, tb) -> None:
                return None

            def read(self, dtype: str = "float32"):
                self.assert_dtype = dtype
                return [0.1, -0.1]

        seen_cmds: list[list[str]] = []

        def _fake_run(cmd, **kwargs):
            seen_cmds.append(list(cmd))
            return types.SimpleNamespace(returncode=0, stdout=b"RIFF-fake-wav", stderr=b"")

        with (
            mock.patch.object(pm.sf, "SoundFile", create=True, side_effect=_FakeSoundFileCtx),
            mock.patch.object(pm.subprocess, "run", side_effect=_fake_run),
        ):
            arr, sr = pm.decode_audio_bytes(b"raw-mp3-bytes", filename="sample.mp3")
            self.assertEqual(arr, [0.1, -0.1])
            self.assertEqual(sr, 24000)
            self.assertEqual(len(seen_cmds), 1)
            cmd = seen_cmds[0]
            self.assertEqual(cmd[0], "ffmpeg")
            self.assertIn("-f", cmd)
            self.assertEqual(cmd[cmd.index("-f") + 1], "wav")
            self.assertEqual(cmd[cmd.index("-acodec") + 1], "pcm_s16le")
            self.assertEqual(cmd[-1], "pipe:1")

        def _fake_fail(cmd, **kwargs):
            return types.SimpleNamespace(returncode=1, stdout=b"", stderr=b"bad input")

        with (
            mock.patch.object(pm.sf, "SoundFile", create=True, side_effect=_FakeSoundFileCtx),
            mock.patch.object(pm.subprocess, "run", side_effect=_fake_fail),
            self.assertRaisesRegex(RuntimeError, "ffmpeg=bad input"),
        ):
            pm.decode_audio_bytes(b"raw-mp3-bytes", filename="broken.mp3")

    def test_estimate_median_f0_hz_pyin_fallback_warns_once(self) -> None:
        class _FakeArr:
            def __init__(self, n: int) -> None:
                self._n = n
                self.size = n

            def astype(self, _dtype):
                return self

            def __getitem__(self, sl):
                if isinstance(sl, slice):
                    start, stop, step = sl.indices(self._n)
                    return _FakeArr(len(range(start, stop, step)))
                return 0.0

        fake_librosa = types.ModuleType("librosa")

        def _boom(*args, **kwargs):
            raise RuntimeError("boom")

        fake_librosa.pyin = _boom

        old_warned = pm._PYIN_WARNED
        pm._PYIN_WARNED = False
        self.addCleanup(setattr, pm, "_PYIN_WARNED", old_warned)

        buf = io.StringIO()
        arr = _FakeArr(16000)
        with (
            mock.patch.dict(sys.modules, {"librosa": fake_librosa}),
            mock.patch.object(pm, "_estimate_median_f0_autocorr", return_value=125.0) as mock_ac,
            contextlib.redirect_stdout(buf),
        ):
            f1 = pm.estimate_median_f0_hz(arr, sr=16000)
            f2 = pm.estimate_median_f0_hz(arr, sr=16000)

        self.assertEqual(f1, 125.0)
        self.assertEqual(f2, 125.0)
        self.assertEqual(mock_ac.call_count, 2)
        self.assertEqual(buf.getvalue().count("librosa.pyin failed (boom)"), 1)

    @unittest.skipIf(not _HAS_REAL_NUMPY, "numpy not installed")
    def test_estimate_median_f0_autocorr_real_numpy(self) -> None:
        sr = 16000
        t = _real_np.arange(sr * 2, dtype=_real_np.float32) / sr
        male = (0.5 * _real_np.sin(2.0 * _real_np.pi * 120.0 * t)).astype(_real_np.float32)
        female = (0.5 * _real_np.sin(2.0 * _real_np.pi * 220.0 * t)).astype(_real_np.float32)

        with mock.patch.object(pm, "np", _real_np):
            f_male = pm._estimate_median_f0_autocorr(male, sr=sr)
            f_female = pm._estimate_median_f0_autocorr(female, sr=sr)

        self.assertIsNotNone(f_male)
        self.assertIsNotNone(f_female)
        self.assertAlmostEqual(f_male, 120.0, delta=5.0)
        self.assertAlmostEqual(f_female, 220.0, delta=5.0)

    def test_split_train_val_multisource_holdout_cap_and_shuffle(self) -> None:
        records: list[dict] = []
        # RuLS: 3 male + 3 female speakers, 90 clips each -> 1M+1F held out, capped at 80/spk.
        for g in ("male", "female"):
            for i in range(3):
                spk = f"ruls_{g}_{i}"
                for j in range(90):
                    records.append(
                        {
                            "id": f"{spk}_{j}",
                            "source": "ruls",
                            "speaker_id": spk,
                            "gender": g,
                            "text": f"Уникальный текст {spk} номер {j}.",
                        }
                    )

        # Common Voice: 3 male + 3 female speakers, 25 clips each -> 2M+2F held out, capped at 20/spk.
        for g in ("male", "female"):
            for i in range(3):
                spk = f"cv_{g}_{i}"
                for j in range(25):
                    records.append(
                        {
                            "id": f"{spk}_{j}",
                            "source": "common_voice",
                            "speaker_id": spk,
                            "gender": g,
                            "text": f"Фраза корпуса {spk} номер {j}.",
                        }
                    )

        # Dialogs: 2 speakers, 50 clips each -> 40 each in val, 10 each in train.
        for spk in ("dialogs_dima", "dialogs_masha"):
            for j in range(50):
                records.append(
                    {
                        "id": f"{spk}_{j}",
                        "source": "dialogs",
                        "speaker_id": spk,
                        "gender": "male" if "dima" in spk else "female",
                        "text": f"Диалог {spk} реплика {j}.",
                    }
                )

        train_rows, val_rows, holdout_speakers = pm.split_train_val(records, seed=42)
        holdout_set = set(holdout_speakers)

        ruls_holdout = [s for s in holdout_speakers if s.startswith("ruls_")]
        cv_holdout = [s for s in holdout_speakers if s.startswith("cv_")]
        self.assertEqual(len(ruls_holdout), 2)
        self.assertEqual(sum(1 for s in ruls_holdout if "_male_" in s), 1)
        self.assertEqual(sum(1 for s in ruls_holdout if "_female_" in s), 1)
        self.assertEqual(len(cv_holdout), 4)
        self.assertEqual(sum(1 for s in cv_holdout if "_male_" in s), 2)
        self.assertEqual(sum(1 for s in cv_holdout if "_female_" in s), 2)

        # Per-source and per-speaker caps in val.
        val_ruls = [r for r in val_rows if r["source"] == "ruls"]
        val_cv = [r for r in val_rows if r["source"] == "common_voice"]
        val_dialogs = [r for r in val_rows if r["source"] == "dialogs"]
        self.assertEqual(len(val_ruls), 160)
        self.assertEqual(len(val_cv), 80)
        self.assertEqual(len(val_dialogs), 80)
        self.assertTrue(all(r["speaker_id"] not in holdout_set for r in train_rows))

        # Stressed/unstressed text overlap with a val item must be excluded from train.
        sample_val = val_dialogs[0]
        dup_rec = {
            "id": "dup_ruls_overlap",
            "source": "ruls",
            "speaker_id": "ruls_male_extra",
            "gender": "male",
            "text": sample_val["text"].replace("и", "и\u0301", 1),
        }
        train_rows2, val_rows2, _ = pm.split_train_val(records + [dup_rec], seed=42)
        self.assertTrue(any(r["id"] == sample_val["id"] for r in val_rows2))
        self.assertFalse(any(r["id"] == "dup_ruls_overlap" for r in train_rows2))

        # val_rows is shuffled rather than grouped contiguously by source.
        val_sources = [r["source"] for r in val_rows]
        self.assertEqual(set(val_sources), {"ruls", "common_voice", "dialogs"})
        transitions = sum(1 for a, b in zip(val_sources, val_sources[1:]) if a != b)
        self.assertGreater(transitions, 10)

    def test_download_mdc_dataset_cached_fresh_and_cached(self) -> None:
        import urllib.error

        class _FakeResp:
            def __init__(self, data: bytes, status: int = 200, headers: dict | None = None) -> None:
                self._buf = io.BytesIO(data)
                self.status = status
                self.headers = headers or {}

            def read(self, n: int = -1) -> bytes:
                return self._buf.read(n)

            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, tb) -> None:
                return None

        seen_reqs: list[tuple[str, str, dict]] = []
        payload_bytes = b"0123456789"

        def _fake_urlopen(req, timeout=None):
            seen_reqs.append((req.get_method(), req.full_url, dict(req.header_items())))
            if req.get_method() == "POST":
                body = json.dumps(
                    {
                        "downloadUrl": "https://storage.example/presigned.tar.gz?sig=1",
                        "sizeBytes": len(payload_bytes),
                        "checksum": "abc123",
                        "expiresAt": "2099-01-01T00:00:00Z",
                    }
                ).encode("utf-8")
                return _FakeResp(body, status=200)
            return _FakeResp(payload_bytes, status=200, headers={"Content-Length": str(len(payload_bytes))})

        with tempfile.TemporaryDirectory() as tmp:
            dl_dir = Path(tmp) / "downloads"
            with mock.patch.object(pm.urllib.request, "urlopen", side_effect=_fake_urlopen):
                out = pm.download_mdc_dataset_cached("ds123", dl_dir, api_key="secret-token")
                self.assertEqual(out, dl_dir / "mdc_ds123.tar.gz")
                self.assertEqual(out.read_bytes(), payload_bytes)
                self.assertFalse((dl_dir / "mdc_ds123.resume.json").exists())
                self.assertEqual(len(seen_reqs), 2)
                self.assertEqual(seen_reqs[0][0], "POST")
                self.assertEqual(seen_reqs[0][2].get("Authorization"), "Bearer secret-token")
                self.assertEqual(seen_reqs[1][0], "GET")
                # Presigned URL must NOT receive the MDC Authorization header.
                self.assertNotIn("Authorization", seen_reqs[1][2])

                # Second call uses cached archive without any HTTP calls or API key.
                seen_reqs.clear()
                out2 = pm.download_mdc_dataset_cached("ds123", dl_dir, api_key="")
                self.assertEqual(out2, out)
                self.assertEqual(seen_reqs, [])

            # 403 error produces an actionable browser-terms message.
            def _raise_403(req, timeout=None):
                raise urllib.error.HTTPError(
                    req.full_url, 403, "Forbidden", {}, io.BytesIO(b'{"message":"terms required"}')
                )

            with (
                mock.patch.object(pm.urllib.request, "urlopen", side_effect=_raise_403),
                self.assertRaisesRegex(RuntimeError, "accept its terms in a browser"),
            ):
                pm.download_mdc_dataset_cached("ds403", dl_dir, api_key="secret-token")

    def test_download_mdc_dataset_cached_resumes_unexpired_part(self) -> None:
        class _FakeResp:
            def __init__(self, data: bytes, status: int = 206) -> None:
                self._buf = io.BytesIO(data)
                self.status = status
                self.headers = {}

            def read(self, n: int = -1) -> bytes:
                return self._buf.read(n)

            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, tb) -> None:
                return None

        seen_reqs: list[tuple[str, str, dict]] = []

        def _fake_urlopen(req, timeout=None):
            seen_reqs.append((req.get_method(), req.full_url, dict(req.header_items())))
            return _FakeResp(b"456789", status=206)

        with tempfile.TemporaryDirectory() as tmp:
            dl_dir = Path(tmp) / "downloads"
            dl_dir.mkdir()
            (dl_dir / "mdc_ds_res.tar.gz.part").write_bytes(b"0123")
            (dl_dir / "mdc_ds_res.resume.json").write_text(
                json.dumps(
                    {
                        "download_url": "https://storage.example/resumable.tar.gz",
                        "size_bytes": 10,
                        "checksum": "chk1",
                        "expires_at": "2099-01-01T00:00:00Z",
                    }
                ),
                encoding="utf-8",
            )
            with mock.patch.object(pm.urllib.request, "urlopen", side_effect=_fake_urlopen):
                out = pm.download_mdc_dataset_cached("ds_res", dl_dir, api_key="")
                self.assertEqual(out.read_bytes(), b"0123456789")
                self.assertEqual(len(seen_reqs), 1)
                self.assertEqual(seen_reqs[0][0], "GET")
                self.assertEqual(seen_reqs[0][2].get("Range"), "bytes=4-")

    def test_ingest_common_voice_local_archive_excludes_test_and_verifies_f0(self) -> None:
        import tarfile

        class _FakeWav:
            def __init__(self, n: int) -> None:
                self.size = n

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive = root / "common-voice-scripted-speech-28-0-russia.tar.gz"
            prefix = "cv-corpus-28.0-2026-12-04/ru"
            validated_tsv = (
                "client_id\tpath\tsentence\tdown_votes\tgender\n"
                "spk_male_000001\tc1.mp3\tПервая фраза.\t0\tmale_masculine\n"
                "spk_male_000001\tc2.mp3\tВторая фраза.\t0\tmale_masculine\n"
                "spk_male_000001\tc3.mp3\tТретья фраза.\t0\tmale_masculine\n"
                "spk_male_000001\tc_test.mp3\tТестовая фраза.\t0\tmale_masculine\n"
                "spk_small_00001\ts1.mp3\tМало клипов раз.\t0\tfemale_feminine\n"
                "spk_small_00001\ts2.mp3\tМало клипов два.\t0\tfemale_feminine\n"
            ).encode("utf-8")
            test_tsv = (
                "client_id\tpath\tsentence\tdown_votes\tgender\n"
                "spk_male_000001\tc_test.mp3\tТестовая фраза.\t0\tmale_masculine\n"
            ).encode("utf-8")

            with tarfile.open(archive, "w:gz") as tf:
                for rel, data in [
                    (f"{prefix}/validated.tsv", validated_tsv),
                    (f"{prefix}/test.tsv", test_tsv),
                    (f"{prefix}/clips/c1.mp3", b"mp3-1"),
                    (f"{prefix}/clips/c2.mp3", b"mp3-2"),
                    (f"{prefix}/clips/c3.mp3", b"mp3-3"),
                    (f"{prefix}/clips/c_test.mp3", b"mp3-test"),
                    (f"{prefix}/clips/s1.mp3", b"mp3-s1"),
                    (f"{prefix}/clips/s2.mp3", b"mp3-s2"),
                ]:
                    info = tarfile.TarInfo(rel)
                    info.size = len(data)
                    tf.addfile(info, io.BytesIO(data))

            extracted = pm.extract_cv_archive_cached(archive)
            self.assertTrue((extracted / ".extracted.ok").is_file())
            locale_dir = pm.find_local_cv_locale_dir(extracted, locale="ru")
            self.assertEqual(locale_dir.name, "ru")

            audio_dir = root / "audio"
            fake_acc = pm.TextAccentizer(enabled=False)
            with (
                mock.patch.object(pm, "decode_audio_bytes", return_value=(_FakeWav(48000), 24000)),
                mock.patch.object(pm, "resample_mono_24k", side_effect=lambda arr, sr: arr),
                mock.patch.object(pm, "is_clipped", return_value=False),
                mock.patch.object(pm, "compute_snr_proxy_db", return_value=25.0),
                mock.patch.object(pm, "estimate_median_f0_hz", return_value=120.0),
                mock.patch.object(pm, "prepare_text", side_effect=lambda text, _acc: text),
                mock.patch.object(pm, "save_audio_if_missing"),
                mock.patch.object(pm.np, "median", create=True, side_effect=lambda vals: vals[0]),
            ):
                recs = pm.ingest_common_voice(
                    cv_repo="unused",
                    audio_dir=audio_dir,
                    audio_format="flac",
                    accentizer=fake_acc,
                    min_dur=1.2,
                    max_dur=14.5,
                    min_snr_db=16.0,
                    max_hours=60.0,
                    splits=("validated",),
                    cv_dir=archive,
                )

            self.assertEqual(len(recs), 3)
            self.assertEqual({r["id"] for r in recs}, {"cv_validated_c1", "cv_validated_c2", "cv_validated_c3"})
            self.assertTrue(all(r["gender"] == "male" for r in recs))

    def test_resolve_num_workers(self) -> None:
        self.assertEqual(pm.resolve_num_workers(6), 6)
        self.assertEqual(pm.resolve_num_workers(1), 1)
        with mock.patch.object(pm.os, "cpu_count", return_value=12):
            w = pm.resolve_num_workers(0)
            self.assertGreaterEqual(w, 1)
            self.assertLessEqual(w, 10)

    def test_iter_processed_tasks_parallel_pool_order_and_early_stop(self) -> None:
        created_pools: list[object] = []

        class _FakePool:
            def __init__(self, processes, initializer, initargs) -> None:
                self.processes = processes
                self.initializer = initializer
                self.initargs = initargs
                self.closed = False
                self.terminated = False
                self.joined = False
                created_pools.append(self)

            def imap(self, func, batch, chunksize=1):
                for item in batch:
                    yield {"status": "ok", "id": item["utt_id"]}

            def close(self) -> None:
                self.closed = True

            def terminate(self) -> None:
                self.terminated = True

            def join(self) -> None:
                self.joined = True

        class _FakeCtx:
            def Pool(self, processes, initializer, initargs):
                return _FakePool(processes, initializer, initargs)

        acc = pm.TextAccentizer(enabled=False, model_size="cascade", threads=4)
        tasks = [{"utt_id": f"clip_{i}"} for i in range(10)]
        with (
            mock.patch.object(pm.multiprocessing, "get_context", return_value=_FakeCtx()) as mock_ctx,
            mock.patch.object(pm, "_probe_pyin_disabled", return_value=True),
        ):
            # Full consumption preserves order and closes pool cleanly.
            out = list(pm._iter_processed_tasks(tasks, workers=2, accentizer=acc, desc="test", total=len(tasks)))
            self.assertEqual([r["id"] for r in out], [f"clip_{i}" for i in range(10)])
            mock_ctx.assert_called_with("spawn")
            self.assertTrue(created_pools[-1].closed)
            self.assertFalse(created_pools[-1].terminated)
            self.assertTrue(created_pools[-1].joined)
            self.assertTrue(created_pools[-1].initargs[0]["disable_pyin"])

            # Early break terminates pool cleanly without hanging.
            gen = pm._iter_processed_tasks(tasks, workers=2, accentizer=acc, desc="test", total=len(tasks))
            first = next(gen)
            self.assertEqual(first["id"], "clip_0")
            gen.close()
            self.assertTrue(created_pools[-1].terminated)
            self.assertTrue(created_pools[-1].joined)


if __name__ == "__main__":
    unittest.main()
