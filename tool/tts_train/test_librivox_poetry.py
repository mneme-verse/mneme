#!/usr/bin/env python3
"""Unit tests for polite LibriVox Russian poetry fetcher, segmenter, and manifest splitting."""

from __future__ import annotations

import io
import json
import sys
import tempfile
import unittest
import urllib.error
import zipfile
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import librivox_poetry as lp


class _FakeResponse:
    def __init__(self, body: bytes, status: int = 200, headers: dict[str, str] | None = None):
        self._buf = io.BytesIO(body)
        self.status = status
        self.headers = headers or {"Content-Length": str(len(body))}

    def read(self, n: int = -1) -> bytes:
        return self._buf.read(n)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False


class LibriVoxPoetryTests(unittest.TestCase):
    def test_language_and_poetry_classifier(self) -> None:
        self.assertTrue(lp.is_russian_language("Russian"))
        self.assertTrue(lp.is_russian_language(["rus"]))
        self.assertFalse(lp.is_russian_language("English"))
        self.assertFalse(lp.is_russian_language(["Russian", "English"]))
        self.assertFalse(lp.is_russian_language("Multilingual"))

        # Curated item passes unconditionally.
        self.assertTrue(lp.is_russian_poetry_doc({"identifier": "poemi_1111_librivox"}))

        # Discovered Russian poetry book passes.
        self.assertTrue(
            lp.is_russian_poetry_doc(
                {
                    "identifier": "kiparisovyi_larets_1901_librivox",
                    "language": "Russian",
                    "title": "Кипарисовый ларец (Juniper Coffret)",
                    "subject": ["russian", "poetry", "librivox"],
                    "description": "Книга стихов Иннокентия Анненского. Read in Russian by Mark Chulsky.",
                }
            )
        )

        # Novel in verse passes even if description mentions novel.
        self.assertTrue(
            lp.is_russian_poetry_doc(
                {
                    "identifier": "some_verse_novel_librivox",
                    "language": "Russian",
                    "title": "Роман в стихах",
                    "subject": ["novel", "poetry"],
                    "description": "Роман в стихах на русском.",
                }
            )
        )

        # English translation of Russian poetry is rejected.
        self.assertFalse(
            lp.is_russian_poetry_doc(
                {
                    "identifier": "modernrussianpoetryanthology_1308_librivox",
                    "language": "English",
                    "title": "Modern Russian Poetry: An Anthology",
                    "subject": ["poetry"],
                    "description": "Read in English by Kevin W. Davidson.",
                }
            )
        )

        # Russian prose short stories are rejected even if description mentions poet sister.
        self.assertFalse(
            lp.is_russian_poetry_doc(
                {
                    "identifier": "karusel_2001_librivox",
                    "language": "Russian",
                    "title": "Карусель (Carousel)",
                    "subject": ["short stories", "humor", "russian"],
                    "description": "Юмористические рассказы Тэффи. Сестра поэтессы Лохвицкой.",
                }
            )
        )

        # Prose Aesop's fables in Russian are rejected.
        self.assertFalse(
            lp.is_russian_poetry_doc(
                {
                    "identifier": "aesops_fables_russian_0905_librivox",
                    "language": "Russian",
                    "title": "Aesops Fables in Russian",
                    "subject": ["fables", "russian"],
                    "description": "Translated by Tolstoj L.N.",
                }
            )
        )

        # Krylov's verse fables pass.
        self.assertTrue(
            lp.is_russian_poetry_doc(
                {
                    "identifier": "basni_krylova_ru_librivox",
                    "language": "Russian",
                    "title": "Басни Крылова",
                    "subject": ["fables", "russian"],
                    "description": "Басни И. А. Крылова в стихах.",
                }
            )
        )

        # Confirmed prose fairy tales, criticism, and mixed works are excluded.
        for bad_id in (
            "russianfairytales1_2007_librivox",
            "stepnyyeskazki_2204_librivox",
            "portraitsrussianpoets_1612_librivox",
            "poetry_and_prose_1511_librivox",
        ):
            self.assertFalse(
                lp.is_russian_poetry_doc(
                    {
                        "identifier": bad_id,
                        "language": "Russian",
                        "title": "Народные русские сказки",
                        "subject": ["poetry", "russian"],
                        "description": "Read in Russian.",
                    }
                )
            )

    def test_extract_reader_name(self) -> None:
        self.assertEqual(
            lp.extract_reader_name(
                {"metadata": {"description": "LibriVox recording. Read in Russian by Mark Chulsky. Public domain."}}
            ),
            "Mark Chulsky",
        )
        self.assertIsNone(
            lp.extract_reader_name(
                {"metadata": {"description": "Read by LibriVox volunteers. Public domain."}}
            )
        )
        self.assertIsNone(
            lp.extract_reader_name(
                {"metadata": {"description": "Read in Russian by Mark Chulsky and Hanna Ponomarenko."}}
            )
        )

    def test_select_archive_downloads_prefers_single_128kb_zip(self) -> None:
        meta = {
            "files": [
                {"name": "book_64kb_mp3.zip", "format": "64Kbps MP3 ZIP", "size": "1000"},
                {"name": "book_128kb_mp3.zip", "format": "128Kbps MP3 ZIP", "size": "2000"},
                {"name": "track01.mp3", "format": "128Kbps MP3", "size": "500"},
                {"name": "track02.mp3", "format": "128Kbps MP3", "size": "500"},
            ]
        }
        mode, files = lp.select_archive_audio_downloads(meta)
        self.assertEqual(mode, "zip")
        self.assertEqual(len(files), 1)
        self.assertEqual(files[0]["name"], "book_128kb_mp3.zip")

        # Fallback to individual tracks when no zip exists.
        meta_no_zip = {
            "files": [
                {"name": "track01_64kb.mp3", "format": "64Kbps MP3", "size": "300"},
                {"name": "track01_128kb.mp3", "format": "128Kbps MP3", "size": "600"},
                {"name": "track02_128kb.mp3", "format": "128Kbps MP3", "size": "700"},
            ]
        }
        mode2, files2 = lp.select_archive_audio_downloads(meta_no_zip)
        self.assertEqual(mode2, "tracks")
        self.assertEqual([f["name"] for f in files2], ["track01_128kb.mp3", "track02_128kb.mp3"])

    def test_polite_client_paces_sets_ua_resumes_and_trips_circuit_breaker(self) -> None:
        now = [100.0]
        sleeps: list[float] = []
        seen_headers: list[dict[str, str]] = []

        def fake_sleep(sec: float) -> None:
            sleeps.append(sec)
            now[0] += sec

        def fake_opener(req, timeout=60.0):
            hdrs = {k.lower(): v for k, v in req.header_items()}
            seen_headers.append(hdrs)
            if "resume.bin" in req.full_url:
                rng = hdrs.get("range")
                if rng == "bytes=5-":
                    return _FakeResponse(b"WORLD", status=206, headers={"Content-Length": "5"})
                return _FakeResponse(b"HELLOWORLD", status=200, headers={"Content-Length": "10"})
            return _FakeResponse(b'{"ok": true}')

        client = lp.PoliteArchiveClient(
            delay_s=3.0,
            jitter_s=0.0,
            opener=fake_opener,
            sleep_fn=fake_sleep,
            monotonic_fn=lambda: now[0],
        )

        self.assertEqual(client.fetch_json("https://archive.org/metadata/a"), {"ok": True})
        self.assertEqual(client.fetch_json("https://archive.org/metadata/b"), {"ok": True})
        # Second request must have waited the full polite delay.
        self.assertEqual(sleeps, [3.0])
        self.assertIn("MnemeTTSDatasetPrep", seen_headers[0]["user-agent"])

        # Test HTTP Range resume with pre-existing .part file.
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "resume.bin"
            dest.with_name("resume.bin.part").write_bytes(b"HELLO")
            out = client.download_file("https://archive.org/download/id/resume.bin", dest, expected_size=10)
            self.assertEqual(out.read_bytes(), b"HELLOWORLD")
            self.assertFalse(dest.with_name("resume.bin.part").exists())

        # Test HTTP 429 Retry-After backoff + circuit breaker.
        rl_sleeps: list[float] = []

        def always_429(req, timeout=60.0):
            raise urllib.error.HTTPError(
                req.full_url,
                429,
                "Too Many Requests",
                hdrs={"Retry-After": "12"},
                fp=io.BytesIO(b""),
            )

        rl_client = lp.PoliteArchiveClient(
            delay_s=0.0,
            jitter_s=0.0,
            max_retries=2,
            max_consecutive_rate_limits=2,
            opener=always_429,
            sleep_fn=rl_sleeps.append,
            monotonic_fn=lambda: 0.0,
        )
        with self.assertRaises(urllib.error.HTTPError):
            rl_client.fetch_json("https://archive.org/metadata/one")
        with self.assertRaises(lp.RateLimitAbortError):
            rl_client.fetch_json("https://archive.org/metadata/two")
        self.assertEqual(rl_sleeps, [12.0, 12.0])

    def test_safe_extract_zip_rejects_traversal(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            good_zip = tmp_path / "good.zip"
            with zipfile.ZipFile(good_zip, "w") as zf:
                zf.writestr("sub/track_01.mp3", b"FAKE_MP3")
                zf.writestr("readme.txt", b"ignored")
            extracted = lp.safe_extract_zip(good_zip, tmp_path / "out_good")
            self.assertEqual([p.name for p in extracted], ["track_01.mp3"])

            bad_zip = tmp_path / "bad.zip"
            with zipfile.ZipFile(bad_zip, "w") as zf:
                zf.writestr("../escape.mp3", b"EVIL")
            with self.assertRaises(RuntimeError):
                lp.safe_extract_zip(bad_zip, tmp_path / "out_bad")

    def test_boilerplate_hallucination_and_poetic_merge(self) -> None:
        self.assertTrue(
            lp.is_librivox_boilerplate(
                "Это запись LibriVox. Все записи LibriVox находятся в общественном достоянии.",
                0.0,
                5.0,
                300.0,
            )
        )
        self.assertTrue(lp.is_librivox_boilerplate("Глава первая.", 6.0, 8.0, 300.0))
        self.assertFalse(lp.is_librivox_boilerplate("Мороз и солнце, день чудесный!", 10.0, 13.0, 300.0))
        self.assertTrue(lp.is_whisper_hallucination("Субтитры создавал DimaTorzok"))
        self.assertTrue(lp.is_whisper_hallucination("Продолжение следует..."))

        segs = [
            lp.SegmentCandidate(0.0, 4.0, "Это запись LibriVox в общественном достоянии.", -0.1, 0.0, 1.1),
            lp.SegmentCandidate(5.0, 7.2, "Мороз и солнце, день чудесный!", -0.12, 0.02, 1.1),
            lp.SegmentCandidate(7.7, 10.1, "Ещё ты дремлешь, друг прелестный —", -0.15, 0.01, 1.1),
            # Long stanza pause (>= 1.1s) splits into a new chunk.
            lp.SegmentCandidate(11.6, 14.0, "Пора, красавица, проснись:", -0.10, 0.01, 1.1),
            lp.SegmentCandidate(14.5, 17.2, "Открой сомкнуты негой взоры.", -0.11, 0.01, 1.1),
            # Hallucination at end must be dropped.
            lp.SegmentCandidate(18.0, 20.5, "Субтитры создавал DimaTorzok", -0.10, 0.01, 1.1),
        ]
        chunks = lp.merge_poetry_segments(segs, track_dur_s=25.0)
        self.assertEqual(len(chunks), 2)
        # 0.5s gap between lines produces a newline for poetic cadence.
        self.assertEqual(chunks[0]["text"], "Мороз и солнце, день чудесный!\nЕщё ты дремлешь, друг прелестный —")
        self.assertEqual(chunks[1]["text"], "Пора, красавица, проснись:\nОткрой сомкнуты негой взоры.")

    def test_multi_stream_download_and_legacy_part_upgrade_resume(self) -> None:
        payload = bytes((i * 37) % 251 for i in range(4096))
        requested_ranges: list[str] = []

        def range_opener(req, timeout=60.0):
            hdrs = {k.lower(): v for k, v in req.header_items()}
            rng = hdrs.get("range", "")
            requested_ranges.append(rng)
            assert rng.startswith("bytes="), f"expected Range header, got {rng!r}"
            start_s, end_s = rng[6:].split("-", 1)
            start = int(start_s)
            end = int(end_s) if end_s else (len(payload) - 1)
            chunk = payload[start : end + 1]
            return _FakeResponse(
                chunk,
                status=206,
                headers={"Content-Length": str(len(chunk))},
            )

        client = lp.PoliteArchiveClient(
            delay_s=0.0,
            jitter_s=0.0,
            streams=4,
            min_multi_stream_bytes=64,
            min_speed_bps=0.0,
            show_progress=False,
            opener=range_opener,
            sleep_fn=lambda _: None,
            monotonic_fn=lambda: 0.0,
        )

        # 1) Fresh 4-stream download assembles exact payload.
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "book_128kb_mp3.zip"
            out = client.download_file("https://archive.org/download/id/book_128kb_mp3.zip", dest, expected_size=len(payload))
            self.assertEqual(out.read_bytes(), payload)
            self.assertEqual(len(requested_ranges), 4)
            self.assertFalse(dest.with_name(f"{dest.name}.part").exists())
            self.assertFalse(dest.with_name(f"{dest.name}.part.json").exists())

        # 2) Pre-existing single-stream `.part` (no `.part.json`) resumes ONLY the tail across 4 streams!
        requested_ranges.clear()
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "resume_tail.zip"
            prefix_len = 1500
            dest.with_name(f"{dest.name}.part").write_bytes(payload[:prefix_len])
            out = client.download_file("https://archive.org/download/id/resume_tail.zip", dest, expected_size=len(payload))
            self.assertEqual(out.read_bytes(), payload)
            self.assertEqual(len(requested_ranges), 4)
            # Every range must start at or after `prefix_len` — zero re-download of already-fetched prefix!
            for rng in requested_ranges:
                s = int(rng[6:].split("-", 1)[0])
                self.assertGreaterEqual(s, prefix_len)

        # 3) Interrupted multi-stream `.part` + `.part.json` resumes only unfinished chunks.
        requested_ranges.clear()
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "interrupted.zip"
            part = dest.with_name(f"{dest.name}.part")
            state = dest.with_name(f"{dest.name}.part.json")
            buf = bytearray(len(payload))
            buf[0:2048] = payload[0:2048]
            buf[2048:2500] = payload[2048:2500]
            part.write_bytes(bytes(buf))
            state.write_text(
                json.dumps(
                    {
                        "total_size": len(payload),
                        "chunks": [
                            {"start": 0, "end": 1023, "done": 1024},
                            {"start": 1024, "end": 2047, "done": 2048},
                            {"start": 2048, "end": 3071, "done": 2500},
                            {"start": 3072, "end": 4095, "done": 3072},
                        ],
                    }
                ),
                encoding="utf-8",
            )
            out = client.download_file("https://archive.org/download/id/interrupted.zip", dest, expected_size=len(payload))
            self.assertEqual(out.read_bytes(), payload)
            self.assertEqual(sorted(requested_ranges), ["bytes=2500-3071", "bytes=3072-4095"])

    def test_multi_stream_fallback_on_http_200_and_stall_reconnect(self) -> None:
        payload = b"A" * 1024 + b"B" * 1024

        # Server ignores Range and replies 200 -> client must cleanly fall back to single-stream.
        def no_range_opener(req, timeout=60.0):
            return _FakeResponse(payload, status=200, headers={"Content-Length": str(len(payload))})

        client = lp.PoliteArchiveClient(
            delay_s=0.0,
            jitter_s=0.0,
            streams=4,
            min_multi_stream_bytes=64,
            min_speed_bps=0.0,
            show_progress=False,
            opener=no_range_opener,
            sleep_fn=lambda _: None,
            monotonic_fn=lambda: 0.0,
        )
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "no_range.zip"
            out = client.download_file("https://archive.org/download/id/no_range.zip", dest, expected_size=len(payload))
            self.assertEqual(out.read_bytes(), payload)
            self.assertFalse(dest.with_name(f"{dest.name}.part.json").exists())

        # Slow stream triggers stall reconnect and resumes from exact offset.
        clock = [0.0]
        opens = [0]

        class _SlowThenFastResp:
            def __init__(self, data: bytes, slow: bool):
                self._data = data
                self._pos = 0
                self._slow = slow
                self.status = 206
                self.headers = {"Content-Length": str(len(data))}

            def read(self, n: int = -1) -> bytes:
                if self._pos >= len(self._data):
                    return b""
                step = 256 if self._slow else len(self._data)
                chunk = self._data[self._pos : self._pos + min(step, n if n > 0 else step)]
                self._pos += len(chunk)
                if self._slow:
                    clock[0] += 25.0  # 256 B / 25 s = ~10 B/s << 64 KB/s threshold
                return chunk

            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, tb):
                return False

        def stall_opener(req, timeout=60.0):
            opens[0] += 1
            hdrs = {k.lower(): v for k, v in req.header_items()}
            rng = hdrs.get("range", "")
            start = int(rng[6:].split("-", 1)[0]) if rng.startswith("bytes=") else 0
            return _SlowThenFastResp(payload[start:], slow=(opens[0] == 1))

        stall_client = lp.PoliteArchiveClient(
            delay_s=0.0,
            jitter_s=0.0,
            streams=1,
            min_speed_bps=64 * 1024,
            stall_window_s=20.0,
            max_stall_reconnects=2,
            show_progress=False,
            opener=stall_opener,
            sleep_fn=lambda _: None,
            monotonic_fn=lambda: clock[0],
        )
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "stalled.zip"
            out = stall_client.download_file("https://archive.org/download/id/stalled.zip", dest, expected_size=len(payload))
            self.assertEqual(out.read_bytes(), payload)
            self.assertEqual(opens[0], 2)

    def test_s3_auth_header_strictly_scoped_to_archive_org(self) -> None:
        seen: list[tuple[str, dict[str, str]]] = []

        def capture_opener(req, timeout=60.0):
            hdrs = {k.lower(): v for k, v in req.header_items()}
            seen.append((req.full_url, hdrs))
            return _FakeResponse(b'{"ok": true}')

        client = lp.PoliteArchiveClient(
            delay_s=0.0,
            jitter_s=0.0,
            access_key="my_ak",
            secret_key="my_sk",
            opener=capture_opener,
            sleep_fn=lambda _: None,
            monotonic_fn=lambda: 0.0,
        )
        self.assertTrue(client.has_auth)
        client.fetch_json("https://archive.org/metadata/test")
        client.fetch_json("https://ia801503.us.archive.org/metadata/test")
        client.fetch_json("https://evil-archive.org/metadata/test")

        self.assertEqual(seen[0][1].get("authorization"), "LOW my_ak:my_sk")
        self.assertEqual(seen[1][1].get("authorization"), "LOW my_ak:my_sk")
        self.assertNotIn("authorization", seen[2][1])

        # Verify redirect handler keeps Authorization on *.archive.org and strips on foreign hosts.
        import urllib.request

        handler = lp._ArchiveRedirectHandler()
        orig = urllib.request.Request(
            "https://archive.org/download/id/a.zip",
            headers={"Authorization": "LOW my_ak:my_sk"},
        )
        redir_ia = handler.redirect_request(orig, None, 302, "Found", {}, "https://dn720001.ca.archive.org/a.zip")
        self.assertEqual(redir_ia.get_header("Authorization"), "LOW my_ak:my_sk")
        redir_ext = handler.redirect_request(orig, None, 302, "Found", {}, "https://example.com/a.zip")
        self.assertIsNone(redir_ext.get_header("Authorization"))

    def test_gigaam_segments_to_candidates_splits_lines_on_word_pauses(self) -> None:
        from types import SimpleNamespace

        # One GigaAM-v4 VAD segment spanning two poetic lines separated by a 0.45s word pause.
        words = [
            SimpleNamespace(text="Мороз", start=5.0, end=5.5),
            SimpleNamespace(text="и", start=5.55, end=5.65),
            SimpleNamespace(text="солнце,", start=5.7, end=6.2),
            SimpleNamespace(text="день", start=6.25, end=6.55),
            SimpleNamespace(text="чудесный!", start=6.6, end=7.2),
            # 0.45s poetic line pause >= 0.30s -> must split into a second candidate line.
            SimpleNamespace(text="Ещё", start=7.65, end=8.0),
            SimpleNamespace(text="ты", start=8.05, end=8.2),
            SimpleNamespace(text="дремлешь,", start=8.25, end=8.85),
            SimpleNamespace(text="друг", start=8.9, end=9.2),
            SimpleNamespace(text="прелестный.", start=9.25, end=10.0),
        ]
        raw_res = {
            "e2e": SimpleNamespace(
                segments=[
                    SimpleNamespace(
                        start=4.9,
                        end=10.1,
                        text="Мороз и солнце, день чудесный! Ещё ты дремлешь, друг прелестный.",
                        words=words,
                    )
                ]
            )
        }
        cands = lp.gigaam_segments_to_candidates(raw_res, head="e2e", line_gap_s=0.30)
        self.assertEqual(len(cands), 2)
        self.assertEqual(cands[0].text, "Мороз и солнце, день чудесный!")
        self.assertEqual(cands[1].text, "Ещё ты дремлешь, друг прелестный.")

        # Merging those candidates must preserve the poetic newline!
        chunks = lp.merge_poetry_segments(cands, track_dur_s=20.0)
        self.assertEqual(len(chunks), 1)
        self.assertEqual(
            chunks[0]["text"],
            "Мороз и солнце, день чудесный!\nЕщё ты дремлешь, друг прелестный.",
        )

        # Speech-rate guard rejects absurdly sparse/corrupt timestamps (< 2.5 chars/s).
        bad_sparse = [lp.SegmentCandidate(0.0, 10.0, "Да нет.", 0.0, 0.0, 1.0)]
        self.assertEqual(lp.merge_poetry_segments(bad_sparse, track_dur_s=15.0), [])

        # Schema v2 cache meta distinguishes GigaAM-v4 from Whisper so old Whisper caches re-run automatically.
        m_giga = lp._segment_cache_meta(
            identifier="poemi",
            asr_backend="gigaam",
            asr_model_name="v4_rnnt",
            audio_format="flac",
            min_dur=1.8,
            max_dur=13.5,
            min_avg_logprob=-0.38,
            n_tracks=5,
        )
        m_whisp = lp._segment_cache_meta(
            identifier="poemi",
            asr_backend="whisper",
            asr_model_name="large-v3-turbo",
            audio_format="flac",
            min_dur=1.8,
            max_dur=13.5,
            min_avg_logprob=-0.38,
            n_tracks=5,
        )
        self.assertEqual(m_giga["schema_v"], 2)
        self.assertNotEqual(m_giga, m_whisp)

    def test_parallel_download_and_asr_pipeline_runs_concurrently(self) -> None:
        import threading
        from unittest import mock

        events: list[str] = []
        second_dl_started = threading.Event()
        first_asr_started = threading.Event()

        def fake_discover(*args, **kwargs):
            return [
                {"identifier": "book_1", "title": "Book 1", "source_list": "curated"},
                {"identifier": "book_2", "title": "Book 2", "source_list": "curated"},
            ]

        def fake_fetch(ident, cache_dir, client):
            events.append(f"dl_start:{ident}")
            if ident == "book_2":
                second_dl_started.set()
                # Wait briefly so book_1 ASR has started before book_2 download finishes.
                first_asr_started.wait(timeout=2.0)
            track = cache_dir / "tracks" / ident / "t01.mp3"
            track.parent.mkdir(parents=True, exist_ok=True)
            track.write_bytes(b"FAKE")
            events.append(f"dl_done:{ident}")
            return {"metadata": {"description": "Read in Russian by Tester."}}, [track]

        def fake_segment(*, identifier, cache_dir, **kwargs):
            events.append(f"asr_start:{identifier}")
            if identifier == "book_1":
                first_asr_started.set()
                # Verify producer starts downloading book_2 while book_1 is still being transcribed!
                second_dl_started.wait(timeout=2.0)
            clip = cache_dir / "clips" / identifier / "c0.flac"
            clip.parent.mkdir(parents=True, exist_ok=True)
            clip.write_bytes(b"FLAC")
            events.append(f"asr_done:{identifier}")
            return [{"id": f"{identifier}_0", "audio_path": str(clip), "text": "Стих один\nСтих два", "duration_s": 4.0}]

        with tempfile.TemporaryDirectory() as tmp:
            with (
                mock.patch.object(lp, "discover_russian_poetry_catalog", side_effect=fake_discover),
                mock.patch.object(lp, "fetch_book_audio_files", side_effect=fake_fetch),
                mock.patch.object(lp, "load_gigaam_asr", return_value=object()),
                mock.patch.object(lp, "segment_book_with_asr", side_effect=fake_segment),
            ):
                rows = lp.prepare_librivox_poetry(Path(tmp), delay_s=0.0, asr_backend="gigaam")
            self.assertEqual(len(rows), 2)
            # book_2 download MUST have started before book_1 ASR finished (true overlap).
            self.assertTrue(second_dl_started.is_set())
            self.assertLess(events.index("dl_start:book_2"), events.index("asr_done:book_1"))


if __name__ == "__main__":
    unittest.main()
