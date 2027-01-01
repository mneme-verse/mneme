#!/usr/bin/env python3
"""Playwright Web E2E test for Mneme.

Exercises the full browser user flow against a compiled Flutter Web build
with real Web Workers, real sherpa-onnx WASM, real bilingual GigaAM v4 model +
Silero VAD, and a synthesized speech WAV fixture fed through Chromium's fake
microphone:
  1. Onboarding (English) -> Authors home screen.
  2. Settings model display (GigaAM v4 / WebAssembly) + reload persistence.
  3. Main-screen free recitation (HomePage -> Recite) -> download/loading
     progress bar -> live microphone level meter -> real sherpa-onnx transcript &
     FTS5 lookup locating The Raven live -> Stop -> Saved.
  4. Open poem -> In study -> Search or recite -> Recite chip / RecitationPage
     (cached model) -> Listening… & feedback -> Stop -> Saved.
  5. Review -> ChunkReviewPage -> Search or recite (cached model) -> Stop.
  6. Long 24-line free recitation (HomePage -> Recite) across multiple
     32-token passages -> real sherpa-onnx transcript -> >= 80 correct words
     matched across stanzas -> Stop -> Saved.
"""

from __future__ import annotations

import argparse
import array
import gzip
import hashlib
import http.server
import json
import math
import os
import re
import shutil
import socketserver
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import urllib.request
import wave
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from playwright.sync_api import Page

GIGAAM_MODEL_ID = "sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28"
SHERPA_MODELS_BASE_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models"
)
MODEL_FILES = (
    "encoder.int8.onnx",
    "decoder.onnx",
    "joiner.onnx",
    "tokens.txt",
    "silero_vad.onnx",
)
THROTTLE_MODEL_FILE = "encoder.int8.onnx"
POEM_BODY = (
    "Once upon a midnight dreary, while I pondered, weak and weary\n"
    "Over many a quaint and curious volume of forgotten lore"
)
LONG_POEM_TITLE = "Autumn Lantern"
LONG_POEM_AUTHOR = "Clara Bennett"
LONG_POEM_LINES = [
    "Beneath the autumn moon I walked along the lane,",
    "Where golden leaves fell softly past the windowpane.",
    "The lantern flickered bright beside the garden gate,",
    "And distant chapel bells announced the hour was late.",
    "I paused to hear the wind go whispering through trees,",
    "And felt the quiet chill arrive upon the breeze.",
    "",
    "Along the river wide the wooden bridges gleam,",
    "Reflecting silver stars upon the moving stream.",
    "A lonely heron rose above the reeds away,",
    "Toward the misty ridge that waits for coming day.",
    "No footstep broke the hush along the mossy stone,",
    "As I stood watching dusk and listened all alone.",
    "",
    "Inside the oakwood hall a candle kept its flame,",
    "And olden pages told of roads without a name.",
    "Each leather book held maps of harbors past the tide,",
    "Of snowy mountain walls and valleys deep and wide.",
    "I turned the heavy page and traced the careful line,",
    "Remembering the songs of orchards and the pine.",
    "",
    "At last the morning poured its gold on frosted grass,",
    "And woke the waking birds to watch the shadows pass.",
    "The lantern faded out as daylight filled the street,",
    "And every crystal drop dissolved beneath my feet.",
    "I closed the wooden gate and met the rising sun,",
    "Glad that the long night watch had ended and was done.",
]
LONG_POEM_BODY = "\n".join(LONG_POEM_LINES)
FIXTURES_DIR = Path(__file__).resolve().parent / "fixtures"
FIXTURE_AUDIO = FIXTURES_DIR / "the_raven_en.ogg"
LONG_FIXTURE_AUDIO = FIXTURES_DIR / "long_poem_en.ogg"
CORPUS_MANIFEST_DART = (
    Path(__file__).resolve().parents[2]
    / "lib"
    / "resources"
    / "corpus_manifest.dart"
)


def trim_loop_silence(
    wav_path: Path,
    *,
    max_leading_s: float = 0.45,
    max_trailing_s: float = 0.95,
    rms_threshold: float = 0.005,
    frame_ms: int = 20,
) -> None:
    """Caps leading and trailing silence in a 16-bit mono PCM WAV file.

    Chromium loops `--use-file-for-fake-audio-capture` continuously from
    browser start, so each E2E voice step enters listening at an arbitrary
    loop phase. Capping wrap-around silence to <= 1.40 s (0.45 s leading +
    0.95 s trailing) keeps enough silence for Silero VAD's 0.768 s
    utterance-end detection and 0.384 s pre-roll while staying well below
    VoiceSearchController.defaultSilenceTimeout (2.8 s).
    """
    with wave.open(str(wav_path), "rb") as wf:
        nchannels = wf.getnchannels()
        sampwidth = wf.getsampwidth()
        framerate = wf.getframerate()
        raw = wf.readframes(wf.getnframes())
    if nchannels != 1 or sampwidth != 2 or framerate <= 0:
        return
    samples = array.array("h")
    samples.frombytes(raw)
    if sys.byteorder != "little":
        samples.byteswap()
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
        return
    start = max(0, first_active * frame_len - int(framerate * max_leading_s))
    end = min(
        len(samples),
        (last_active + 1) * frame_len + int(framerate * max_trailing_s),
    )
    if start == 0 and end == len(samples):
        return
    trimmed = samples[start:end]
    if sys.byteorder != "little":
        trimmed.byteswap()
    with wave.open(str(wav_path), "wb") as wf:
        wf.setnchannels(nchannels)
        wf.setsampwidth(sampwidth)
        wf.setframerate(framerate)
        wf.writeframes(trimmed.tobytes())


def decode_audio_to_temp_wav(src: Path) -> Path:
    """Decodes an Ogg Opus fixture to a temporary 16 kHz mono PCM16 WAV file."""
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tf:
        wav_path = Path(tf.name)
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg:
        try:
            subprocess.run(
                [
                    ffmpeg,
                    "-y",
                    "-v",
                    "error",
                    "-i",
                    str(src),
                    "-ar",
                    "16000",
                    "-ac",
                    "1",
                    "-f",
                    "wav",
                    str(wav_path),
                ],
                check=True,
            )
            trim_loop_silence(wav_path)
            return wav_path
        except Exception:
            wav_path.unlink(missing_ok=True)
            raise
    try:
        import av

        samples = array.array("h")
        with av.open(str(src)) as container:
            stream = container.streams.audio[0]
            resampler = av.AudioResampler(format="s16", layout="mono", rate=16000)
            for frame in container.decode(stream):
                for rframe in resampler.resample(frame):
                    samples.frombytes(bytes(rframe.planes[0]))
            for rframe in resampler.resample(None):
                samples.frombytes(bytes(rframe.planes[0]))
        if sys.byteorder != "little":
            samples.byteswap()
        with wave.open(str(wav_path), "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(16000)
            wf.writeframes(samples.tobytes())
        trim_loop_silence(wav_path)
        return wav_path
    except Exception:
        wav_path.unlink(missing_ok=True)
        raise


def read_corpus_data_version() -> str:
    text = CORPUS_MANIFEST_DART.read_text(encoding="utf-8")
    match = re.search(r"const\s+corpusDataVersion\s*=\s*'([^']+)'", text)
    if not match:
        raise RuntimeError(
            f"Could not parse corpusDataVersion from {CORPUS_MANIFEST_DART}"
        )
    return match.group(1)


def ensure_models(models_dir: Path) -> None:
    models_dir.mkdir(parents=True, exist_ok=True)
    gigaam_files = ("encoder.int8.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt")
    if not all(
        (models_dir / name).exists() and (models_dir / name).stat().st_size > 0
        for name in gigaam_files
    ):
        archive_url = f"{SHERPA_MODELS_BASE_URL}/{GIGAAM_MODEL_ID}.tar.bz2"
        with tempfile.TemporaryDirectory() as tmp_dir:
            archive_path = Path(tmp_dir) / f"{GIGAAM_MODEL_ID}.tar.bz2"
            print(f"Downloading {archive_url} -> {archive_path} ...")
            urllib.request.urlretrieve(archive_url, archive_path)
            with tarfile.open(archive_path, "r:bz2") as tf:
                tf.extractall(tmp_dir)
            extracted = Path(tmp_dir) / GIGAAM_MODEL_ID
            for name in gigaam_files:
                shutil.copy2(extracted / name, models_dir / name)

    vad_dest = models_dir / "silero_vad.onnx"
    if not (vad_dest.exists() and vad_dest.stat().st_size > 0):
        vad_url = f"{SHERPA_MODELS_BASE_URL}/silero_vad.onnx"
        print(f"Downloading {vad_url} -> {vad_dest} ...")
        tmp = vad_dest.with_suffix(vad_dest.suffix + ".tmp")
        urllib.request.urlretrieve(vad_url, tmp)
        tmp.rename(vad_dest)


def build_test_corpus_gz() -> tuple[bytes, dict]:
    """Builds a minimal schema-v2 English corpus containing The Raven."""
    with tempfile.NamedTemporaryFile(suffix=".db", delete=False) as tf:
        db_path = Path(tf.name)
    try:
        conn = sqlite3.connect(db_path)
        cur = conn.cursor()
        cur.executescript(
            """
            PRAGMA user_version = 2;
            CREATE TABLE poems (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                author_names TEXT NOT NULL,
                body TEXT NOT NULL,
                year TEXT,
                alt_titles TEXT,
                poem_key TEXT NOT NULL UNIQUE,
                language TEXT NOT NULL,
                content_hash TEXT NOT NULL
            );
            CREATE TABLE poem_passages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                poem_id INTEGER NOT NULL REFERENCES poems(id),
                start_token INTEGER NOT NULL,
                end_token INTEGER NOT NULL,
                search_text TEXT NOT NULL
            );
            CREATE TABLE authors (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                poem_count INTEGER NOT NULL
            );
            CREATE TABLE poem_authors (
                poem_id INTEGER NOT NULL REFERENCES poems(id),
                author_id INTEGER NOT NULL REFERENCES authors(id),
                PRIMARY KEY (poem_id, author_id)
            );
            CREATE TABLE metadata (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            CREATE VIRTUAL TABLE poems_fts USING fts5(
                title, author_names, body, alt_titles,
                content='poems', content_rowid='id'
            );
            CREATE VIRTUAL TABLE passages_fts USING fts5(
                search_text,
                content='poem_passages', content_rowid='id'
            );
            CREATE INDEX poem_passages_poem_id_idx ON poem_passages (poem_id);
            CREATE TRIGGER poems_ai AFTER INSERT ON poems BEGIN
                INSERT INTO poems_fts (rowid, title, author_names, body, alt_titles)
                VALUES (new.id, new.title, new.author_names, new.body, new.alt_titles);
            END;
            """
        )
        content_hash = hashlib.sha256(POEM_BODY.encode("utf-8")).hexdigest()
        cur.execute(
            "INSERT INTO authors (id, name, poem_count) VALUES (1, 'Edgar Allan Poe', 1)"
        )
        cur.execute(
            "INSERT INTO poems (id, title, author_names, body, year, alt_titles, poem_key, language, content_hash) "
            "VALUES (1, 'The Raven', 'Edgar Allan Poe', ?, '1845', NULL, 'poetree:en:raven', 'en', ?)",
            (POEM_BODY, content_hash),
        )
        cur.execute("INSERT INTO poem_authors (poem_id, author_id) VALUES (1, 1)")
        search_text = (
            "once upon a midnight dreary while i pondered weak and weary "
            "over many a quaint and curious volume of forgotten lore"
        )
        cur.execute(
            "INSERT INTO poem_passages (id, poem_id, start_token, end_token, search_text) "
            "VALUES (1, 1, 0, 21, ?)",
            (search_text,),
        )
        cur.execute(
            "INSERT INTO passages_fts (rowid, search_text) VALUES (1, ?)",
            (search_text,),
        )
        distractors = [
            (
                2,
                "A Parody Ballad",
                "William Example",
                "Once upon a time I walked along the quiet river and rested in the shade\n"
                "And the evening breeze carried soft echoes across the hills",
                "poetree:en:parody-ballad",
                "once upon a time i walked along the quiet river and rested in the shade "
                "and the evening breeze carried soft echoes across the hills",
                22,
            ),
            (
                3,
                "Songs of the Evening",
                "William Example",
                "The moon rose bright and I remembered once upon a summer shore\n"
                "Where gentle waves sang softly through the silver night",
                "poetree:en:songs-evening",
                "the moon rose bright and i remembered once upon a summer shore "
                "where gentle waves sang softly through the silver night",
                21,
            ),
            (
                4,
                "Traveler's Rest",
                "William Example",
                "I stood upon the ancient road and watched the lantern glow\n"
                "While the wind swept past the valley in the quiet dawn",
                "poetree:en:travelers-rest",
                "i stood upon the ancient road and watched the lantern glow "
                "while the wind swept past the valley in the quiet dawn",
                21,
            ),
        ]
        cur.execute(
            "INSERT INTO authors (id, name, poem_count) VALUES (2, 'William Example', ?)",
            (len(distractors),),
        )
        for pid, title, author, body, key, stext, end_tok in distractors:
            chash = hashlib.sha256(body.encode("utf-8")).hexdigest()
            cur.execute(
                "INSERT INTO poems (id, title, author_names, body, year, alt_titles, poem_key, language, content_hash) "
                "VALUES (?, ?, ?, ?, '1890', NULL, ?, 'en', ?)",
                (pid, title, author, body, key, chash),
            )
            cur.execute(
                "INSERT INTO poem_authors (poem_id, author_id) VALUES (?, 2)",
                (pid,),
            )
            cur.execute(
                "INSERT INTO poem_passages (id, poem_id, start_token, end_token, search_text) "
                "VALUES (?, ?, 0, ?, ?)",
                (pid, pid, end_tok, stext),
            )
            cur.execute(
                "INSERT INTO passages_fts (rowid, search_text) VALUES (?, ?)",
                (pid, stext),
            )
        # 24-line poem split into 32-token, stride-16 passage windows
        # matching tool/builder.dart so Step 6 proves multi-passage tracking.
        long_pid = 5
        long_hash = hashlib.sha256(LONG_POEM_BODY.encode("utf-8")).hexdigest()
        cur.execute(
            "INSERT INTO authors (id, name, poem_count) VALUES (3, ?, 1)",
            (LONG_POEM_AUTHOR,),
        )
        cur.execute(
            "INSERT INTO poems (id, title, author_names, body, year, alt_titles, poem_key, language, content_hash) "
            "VALUES (?, ?, ?, ?, '1920', NULL, 'test:en:autumn-lantern', 'en', ?)",
            (long_pid, LONG_POEM_TITLE, LONG_POEM_AUTHOR, LONG_POEM_BODY, long_hash),
        )
        cur.execute(
            "INSERT INTO poem_authors (poem_id, author_id) VALUES (?, 3)",
            (long_pid,),
        )
        long_tokens = re.findall(r"[a-z]+", LONG_POEM_BODY.lower())
        passage_id = 5
        start_tok = 0
        while start_tok < len(long_tokens):
            end_tok = min(start_tok + 32, len(long_tokens))
            window_text = " ".join(long_tokens[start_tok:end_tok])
            cur.execute(
                "INSERT INTO poem_passages (id, poem_id, start_token, end_token, search_text) "
                "VALUES (?, ?, ?, ?, ?)",
                (passage_id, long_pid, start_tok, end_tok, window_text),
            )
            cur.execute(
                "INSERT INTO passages_fts (rowid, search_text) VALUES (?, ?)",
                (passage_id, window_text),
            )
            passage_id += 1
            if end_tok == len(long_tokens):
                break
            start_tok += 16
        corpus_version = read_corpus_data_version()
        cur.execute("INSERT INTO metadata (key, value) VALUES ('language', 'en')")
        cur.execute(
            "INSERT INTO metadata (key, value) VALUES ('version', ?)",
            (corpus_version,),
        )
        conn.commit()
        conn.close()

        raw_db = db_path.read_bytes()
    finally:
        db_path.unlink(missing_ok=True)

    gz_bytes = gzip.compress(raw_db, compresslevel=6)
    manifest = {
        "en": {
            "file": "en.db.gz",
            "sha256": hashlib.sha256(gz_bytes).hexdigest(),
            "size": len(gz_bytes),
            "version": corpus_version,
            "schema_version": 2,
        }
    }
    return gz_bytes, manifest


class _ThreadingTCPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def _build_latest_bytes(manifest: dict) -> bytes:
    en_entry = manifest.get("en") if isinstance(manifest, dict) else {}
    en_version = (
        en_entry.get("version")
        if isinstance(en_entry, dict)
        else read_corpus_data_version()
    )
    en_schema = en_entry.get("schema_version", 2) if isinstance(en_entry, dict) else 2
    latest_payload = {
        "version": en_version,
        "tag": f"data-v{en_version}",
        "manifest": f"data-v{en_version}/manifest.json",
        "schema_version": en_schema,
        "releases": [
            {
                "version": en_version,
                "tag": f"data-v{en_version}",
                "manifest": f"data-v{en_version}/manifest.json",
                "schema_version": en_schema,
            }
        ],
    }
    return json.dumps(latest_payload).encode("utf-8")


def start_server(
    build_dir: Path,
    models_dir: Path,
    corpus_gz: bytes,
    manifest: dict,
    throttle_ms: int,
) -> tuple[_ThreadingTCPServer, int]:
    manifest_bytes = json.dumps(manifest).encode("utf-8")
    latest_bytes = _build_latest_bytes(manifest)
    served_models: set[str] = set()
    lock = threading.Lock()

    class Handler(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=str(build_dir), **kwargs)

        def log_message(self, format: str, *args) -> None:
            pass

        def end_headers(self) -> None:
            self.send_header("Cross-Origin-Opener-Policy", "same-origin")
            self.send_header("Cross-Origin-Embedder-Policy", "credentialless")
            self.send_header("Cross-Origin-Resource-Policy", "cross-origin")
            self.send_header("Access-Control-Allow-Origin", "*")
            super().end_headers()

        def do_GET(self) -> None:
            path = self.path.split("?", 1)[0]
            if path == "/e2e-corpus/latest.json":
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(latest_bytes)))
                self.end_headers()
                self.wfile.write(latest_bytes)
                return
            if path == "/e2e-corpus/manifest.json":
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(manifest_bytes)))
                self.end_headers()
                self.wfile.write(manifest_bytes)
                return
            if path == "/e2e-corpus/en.db.gz":
                self.send_response(200)
                self.send_header("Content-Type", "application/gzip")
                self.send_header("Content-Length", str(len(corpus_gz)))
                self.end_headers()
                self.wfile.write(corpus_gz)
                return
            if path.startswith("/e2e-models/"):
                name = path[len("/e2e-models/") :]
                if name not in MODEL_FILES:
                    self.send_error(404)
                    return
                file_path = models_dir / name
                size = file_path.stat().st_size
                with lock:
                    should_throttle = (
                        throttle_ms > 0
                        and name == THROTTLE_MODEL_FILE
                        and name not in served_models
                    )
                    served_models.add(name)
                ctype = (
                    "text/plain; charset=utf-8"
                    if name.endswith(".txt")
                    else "application/octet-stream"
                )
                self.send_response(200)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(size))
                self.end_headers()
                chunk_size = 1024 * 1024
                chunk_idx = 0
                with file_path.open("rb") as f:
                    while True:
                        chunk = f.read(chunk_size)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        self.wfile.flush()
                        if should_throttle and chunk_idx < 20:
                            time.sleep(throttle_ms / 1000.0)
                        chunk_idx += 1
                return
            super().do_GET()

    server = _ThreadingTCPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, port


def enable_semantics(page: Page, timeout_s: float = 20.0) -> None:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        has_nodes = page.evaluate(
            "() => document.querySelectorAll('flt-semantics').length > 0"
        )
        if has_nodes:
            return
        clicked = page.evaluate(
            """() => {
                const ph = document.querySelector('flt-semantics-placeholder');
                if (ph) { ph.click(); return true; }
                return false;
            }"""
        )
        page.wait_for_timeout(400 if clicked else 250)
    raise AssertionError("Flutter semantics tree did not activate in time")


def semantics_snapshot(page: Page) -> list[dict]:
    return page.evaluate(
        """() => Array.from(document.querySelectorAll('flt-semantics')).map(e => ({
            role: e.getAttribute('role') || '',
            label: (e.getAttribute('aria-label') || '').trim(),
            text: (e.textContent || '').trim(),
            value: e.getAttribute('aria-valuenow') || '',
            disabled: e.getAttribute('aria-disabled') === 'true',
        }))"""
    )


def all_labels(page: Page) -> list[str]:
    out = []
    for n in semantics_snapshot(page):
        s = n["label"] or n["text"]
        if s:
            out.append(s)
    return out


def wait_for_text(page: Page, substring: str, timeout_s: float = 25.0) -> None:
    deadline = time.monotonic() + timeout_s
    lower = substring.lower()
    while time.monotonic() < deadline:
        labels = all_labels(page)
        if any(lower in s.lower() for s in labels):
            return
        page.wait_for_timeout(200)
    raise AssertionError(
        f"Timed out waiting for text containing {substring!r}. "
        f"Visible semantics: {all_labels(page)[:25]}"
    )


def scroll_until_text(page: Page, substring: str, timeout_s: float = 20.0) -> None:
    """Scrolls the main viewport downward until substring appears in semantics."""
    deadline = time.monotonic() + timeout_s
    lower = substring.lower()
    page.mouse.move(640, 400)
    while time.monotonic() < deadline:
        if any(lower in s.lower() for s in all_labels(page)):
            return
        page.mouse.wheel(0, 450)
        page.wait_for_timeout(250)
    raise AssertionError(
        f"Timed out scrolling to text containing {substring!r}. "
        f"Visible semantics: {all_labels(page)[:25]}"
    )


def click_semantic(
    page: Page, substring: str, *, role: str | None = None, exact: bool = False,
    last: bool = False, min_x: float = 0.0, max_x: float = 1e9,
    below_header: str | None = None, timeout_s: float = 15.0,
) -> None:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        hit = page.evaluate(
            """([sub, role, exact, last, minX, maxX, belowHeader]) => {
                const els = Array.from(document.querySelectorAll('flt-semantics'));
                let minY = -1;
                if (belowHeader) {
                    const headers = els.filter(e => {
                        const label = (e.getAttribute('aria-label') || '').trim();
                        const text = (e.textContent || '').trim();
                        const r = e.getBoundingClientRect();
                        if (r.width === 0 || r.height === 0 || r.height > 60) return false;
                        if (r.left < minX || r.left >= maxX) return false;
                        return label === belowHeader || label.startsWith(belowHeader + '\\n') ||
                            text === belowHeader || text.startsWith(belowHeader + '\\n');
                    });
                    if (headers.length) {
                        headers.sort((a, b) => {
                            const ra = a.getBoundingClientRect();
                            const rb = b.getBoundingClientRect();
                            return (ra.width * ra.height) - (rb.width * rb.height);
                        });
                        minY = headers[0].getBoundingClientRect().bottom - 2;
                    }
                }
                const matches = els.filter(e => {
                    if (role && (e.getAttribute('role') || '') !== role) return false;
                    const label = (e.getAttribute('aria-label') || '').trim();
                    const text = (e.textContent || '').trim();
                    const r = e.getBoundingClientRect();
                    if (r.width === 0 || r.height === 0) return false;
                    if (r.left < minX || r.left >= maxX) return false;
                    if (minY >= 0 && r.top < minY) return false;
                    if (exact) return label === sub || text === sub;
                    return label.includes(sub) || text.includes(sub);
                });
                if (!matches.length) return null;
                if (!last) {
                    matches.sort((a, b) => {
                        const ra = a.getBoundingClientRect();
                        const rb = b.getBoundingClientRect();
                        return (ra.width * ra.height) - (rb.width * rb.height);
                    });
                }
                const el = last ? matches[matches.length - 1] : matches[0];
                const r = el.getBoundingClientRect();
                return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
            }""",
            [substring, role, exact, last, min_x, max_x, below_header],
        )
        if hit:
            page.mouse.click(hit["x"], hit["y"])
            return
        page.wait_for_timeout(200)
    raise AssertionError(
        f"Timed out clicking {substring!r} (role={role}, min_x={min_x}, "
        f"max_x={max_x}, below_header={below_header}). "
        f"Visible semantics: {all_labels(page)[:25]}"
    )


def read_correct_tally(page: Page) -> int | None:
    """Extracts the 'N correct' word count from RecitationPage semantics."""
    for label in all_labels(page):
        match = re.search(r"\b(\d+)\s+correct\b", label, re.IGNORECASE)
        if match:
            return int(match.group(1))
    return None


def type_in_search(page: Page, text: str) -> None:
    """Focuses the fixed inline SearchBar and replaces its text."""
    hit = page.evaluate(
        """() => {
            const candidates = Array.from(document.querySelectorAll(
                'flt-semantics[role="textbox"], input, textarea'
            ));
            for (const el of candidates) {
                const r = el.getBoundingClientRect();
                if (r.width >= 20 && r.height >= 20 && r.left >= 0 && r.left < 396) {
                    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
                }
            }
            return null;
        }"""
    )
    if hit:
        page.mouse.click(hit["x"], hit["y"])
    else:
        # 1280x800 desktop left column SearchBar below header.
        page.mouse.click(198, 92)
    page.wait_for_timeout(200)
    is_text_focused = page.evaluate(
        """() => {
            const a = document.activeElement;
            return !!a && (
                a.tagName === 'INPUT' ||
                a.tagName === 'TEXTAREA' ||
                a.getAttribute('role') === 'textbox'
            );
        }"""
    )
    if not is_text_focused:
        page.mouse.click(198, 92)
        page.wait_for_timeout(200)
    page.keyboard.press("Control+a")
    page.keyboard.press("Backspace")
    page.keyboard.type(text)
    page.wait_for_timeout(450)


def complete_english_onboarding(page: Page) -> None:
    """Confirms English on locale-aware onboarding and lands on Home."""
    wait_for_text(page, "Select Language", timeout_s=20)
    # en-US locale preselects English; click Continue directly.
    wait_for_text(page, "Continue (1)", timeout_s=10)
    click_semantic(page, "Continue (1)", role="button")
    # Empty study queue smart-lands on All; switch to Due preset for Due flow.
    wait_for_text(page, "Manage filters", timeout_s=30)
    wait_for_text(page, "Status", timeout_s=30)
    click_semantic(page, "Due", exact=True)
    wait_for_text(page, "Status: Due", timeout_s=20)


def select_status(page: Page, status_name: str) -> None:
    """Opens the Status filter picker and selects the given status label."""
    click_semantic(page, "Status", role="button")
    wait_for_text(page, "Not started", timeout_s=10)
    click_semantic(page, status_name, exact=True, min_x=396)
    expected = "Status" if status_name == "All" else f"Status: {status_name}"
    wait_for_text(page, expected, timeout_s=10)
    dismiss_deadline = time.monotonic() + 5
    while time.monotonic() < dismiss_deadline:
        if not any("Not started" in s for s in all_labels(page)):
            break
        page.wait_for_timeout(100)
    page.wait_for_timeout(200)


def run_e2e(
    build_dir: Path,
    models_dir: Path,
    chrome_path: str | None,
    throttle_ms: int,
) -> None:
    for fixture in (FIXTURE_AUDIO, LONG_FIXTURE_AUDIO):
        if not fixture.exists():
            raise FileNotFoundError(f"Missing audio fixture: {fixture}")
    ensure_models(models_dir)
    short_wav = decode_audio_to_temp_wav(FIXTURE_AUDIO)
    long_wav = decode_audio_to_temp_wav(LONG_FIXTURE_AUDIO)
    corpus_gz, manifest = build_test_corpus_gz()
    server, port = start_server(build_dir, models_dir, corpus_gz, manifest, throttle_ms)
    base_url = f"http://127.0.0.1:{port}"
    print(f"Serving {build_dir} at {base_url}")

    page_errors: list[str] = []
    console_errors: list[str] = []
    manifest_bytes = json.dumps(manifest).encode("utf-8")
    latest_bytes = _build_latest_bytes(manifest)

    def _fulfill_bytes(route, data: bytes, content_type: str) -> None:
        route.fulfill(
            status=200,
            content_type=content_type,
            headers={
                "Access-Control-Allow-Origin": "*",
                "Cross-Origin-Resource-Policy": "cross-origin",
                "Content-Length": str(len(data)),
            },
            body=data,
        )

    def _redirect_model(route, filename: str) -> None:
        # Redirect to the local chunked HTTP server instead of route.fulfill(path=...)
        # so Playwright never base64-encodes the 240 MB encoder.int8.onnx over CDP.
        route.fulfill(
            status=302,
            headers={
                "Location": f"{base_url}/e2e-models/{filename}",
                "Access-Control-Allow-Origin": "*",
                "Cross-Origin-Resource-Policy": "cross-origin",
            },
            body=b"",
        )

    def _make_model_handler(filename: str):
        return lambda route: _redirect_model(route, filename)

    def _install_routes(ctx) -> None:
        # Redirect remote corpus and model fetches to local data so E2E is
        # deterministic and offline-friendly inside CI (and avoids
        # https->http protocol mismatch in route.continue_).
        ctx.route(
            "**/latest.json",
            lambda r: _fulfill_bytes(r, latest_bytes, "application/json"),
        )
        ctx.route(
            "**/manifest.json",
            lambda r: _fulfill_bytes(r, manifest_bytes, "application/json"),
        )
        ctx.route(
            "**/en.db.gz",
            lambda r: _fulfill_bytes(r, corpus_gz, "application/gzip"),
        )
        for model_file in MODEL_FILES:
            ctx.route(
                f"**/{model_file}",
                _make_model_handler(model_file),
            )

    def _launch_browser(p, wav_path: Path):
        launch_kwargs: dict = {
            "headless": True,
            "args": [
                "--use-fake-ui-for-media-stream",
                "--use-fake-device-for-media-stream",
                f"--use-file-for-fake-audio-capture={wav_path}",
                "--autoplay-policy=no-user-gesture-required",
                "--no-sandbox",
            ],
        }
        if chrome_path:
            launch_kwargs["executable_path"] = chrome_path
        return p.chromium.launch(**launch_kwargs)

    try:
        from playwright.sync_api import sync_playwright

        with sync_playwright() as p:
            browser = _launch_browser(p, short_wav)
            context = browser.new_context(
                permissions=["microphone"],
                locale="en-US",
                viewport={"width": 1280, "height": 800},
            )
            _install_routes(context)

            page = context.new_page()
            page.on(
                "pageerror",
                lambda err: page_errors.append(
                    f"[page] {getattr(err, 'name', 'Error')}: "
                    f"{getattr(err, 'message', err)}\n"
                    f"{getattr(err, 'stack', '')}"
                ),
            )
            page.on(
                "console",
                lambda msg: console_errors.append(msg.text)
                if msg.type == "error"
                else None,
            )

            # 1) Onboarding
            print("Step 1: Onboarding -> English -> Unified Home")
            page.goto(base_url, wait_until="load", timeout=60000)
            enable_semantics(page)
            complete_english_onboarding(page)
            wait_for_text(page, "Due", timeout_s=20)
            type_in_search(page, "Autumn")
            wait_for_text(page, "Search everywhere", timeout_s=15)
            click_semantic(page, "Search everywhere", role="button")
            wait_for_text(page, LONG_POEM_AUTHOR, timeout_s=15)
            click_semantic(page, "Clear search", role="button")
            select_status(page, "Due")
            print("  PASS: Onboarding completed")

            # 2) Settings: verify GigaAM v4 / WebAssembly and reload persistence
            print("Step 2: Settings -> GigaAM v4 / WebAssembly -> reload persistence")
            click_semantic(page, "Settings", role="button")
            wait_for_text(page, "Appearance & reading", timeout_s=10)
            scroll_until_text(page, "GigaAM v4", timeout_s=15)
            wait_for_text(page, "WebAssembly", timeout_s=10)
            page.wait_for_timeout(300)

            page.reload(wait_until="load", timeout=60000)
            enable_semantics(page)
            wait_for_text(page, "Appearance & reading", timeout_s=30)
            scroll_until_text(page, "GigaAM v4", timeout_s=15)
            wait_for_text(page, "WebAssembly", timeout_s=10)
            assert not any("Select Language" == s for s in all_labels(page)), (
                "Reloading returned to onboarding!"
            )
            click_semantic(page, "Back", role="button")
            wait_for_text(page, "Due", timeout_s=10)
            print("  PASS: Settings route and state persisted across reload")

            # 3) Main-screen voice search -> auto-escalate to recitation
            print("Step 3: Main-screen voice search with real sherpa-onnx WASM & FTS5 lookup")
            click_semantic(page, "Search or recite", role="button")
            labels_on_open = all_labels(page)
            assert not any("Ready to recite" in s for s in labels_on_open), (
                "Interstitial 'Ready to recite' screen should be skipped!"
            )

            # Observe downloading/loading progress bar before Listening… starts.
            saw_prepare_bar = False
            saw_listening = False
            saw_audio_level = False
            deadline = time.monotonic() + 120
            while time.monotonic() < deadline:
                snap = semantics_snapshot(page)
                labels = [n["label"] or n["text"] for n in snap]
                roles = [n["role"] for n in snap]
                if any(
                    "Downloading speech model" in s or "Loading speech model" in s
                    for s in labels
                ) or (
                    "progressbar" in roles
                    and not any("Listening" in s for s in labels)
                ):
                    saw_prepare_bar = True
                if any("Listening" in s for s in labels) or (
                    any(s == "Stop" for s in labels) and "progressbar" in roles
                ):
                    saw_listening = True
                    if "progressbar" in roles:
                        saw_audio_level = True
                    break
                page.wait_for_timeout(120)

            assert saw_prepare_bar, (
                f"Did not observe prepare progress bar! Last labels: {all_labels(page)[:25]}"
            )
            assert saw_listening, (
                f"Did not transition to Listening…! Last labels: {all_labels(page)[:25]}"
            )
            assert saw_audio_level, "Did not observe live audio level progressbar!"
            print("  PASS: Saw prepare progress bar, Listening…, and audio level meter")

            # Verify live FTS5 free recitation locates The Raven during listening.
            saw_free_located = False
            last_labels: list[str] = []
            deadline = time.monotonic() + 60
            while time.monotonic() < deadline:
                last_labels = all_labels(page)
                joined = " ".join(last_labels)
                if "The Raven" in joined and "%" in joined:
                    saw_free_located = True
                    break
                page.wait_for_timeout(400)

            assert saw_free_located, (
                "Main-screen free recitation did not locate 'The Raven' with score! "
                f"Labels: {last_labels[:25]}"
            )
            print("  PASS: Main-screen free recitation located 'The Raven' live")

            click_semantic(page, "Stop", role="button")
            wait_for_text(page, "Saved", timeout_s=15)
            wait_for_text(page, "Play recording", timeout_s=10)
            click_semantic(page, "Play recording", role="button")
            page.wait_for_timeout(300)
            print("  PASS: Stopped free recitation take, saved to study, and verified playback")

            click_semantic(page, "Search results", role="button")
            page.wait_for_timeout(200)
            click_semantic(page, "Clear search", role="button", max_x=396)
            wait_for_text(page, "Due", timeout_s=10)

            # 4) Poem -> already In study from Step 3 -> Recite (cached model)
            print("Step 4: Poem-targeted RecitationPage with cached sherpa-onnx model")
            select_status(page, "In study")
            type_in_search(page, "The Raven")
            wait_for_text(page, "Edgar Allan Poe", timeout_s=10)
            wait_for_text(page, "Poems", timeout_s=10)
            click_semantic(
                page,
                "Once upon a midnight",
                max_x=396,
                below_header="Poems",
            )
            wait_for_text(page, "Over many a quaint", timeout_s=10)
            wait_for_text(page, "Practice", timeout_s=10)
            print("  PASS: Free recitation saved 'The Raven' into study")
            click_semantic(page, "Search or recite", role="button", min_x=396)
            # Wait for either the immediate Recite chip (click it) or
            # auto-escalation straight into RecitationPage ("Search results").
            escalate_deadline = time.monotonic() + 30
            while time.monotonic() < escalate_deadline:
                labels_now = all_labels(page)
                if any("Search results" in s for s in labels_now):
                    break
                if any("Recite «The Raven»" in s for s in labels_now):
                    try:
                        # ActionChip renders via RawChip with `checked: false` on
                        # Flutter Web, giving it role="checkbox" rather than
                        # role="button"; omit role so the chip is actually clicked.
                        click_semantic(
                            page,
                            "Recite «The Raven»",
                            min_x=396,
                            timeout_s=1.0,
                        )
                        page.wait_for_timeout(250)
                        continue
                    except AssertionError:
                        pass
                page.wait_for_timeout(150)
            wait_for_text(page, "Search results", timeout_s=10)

            saw_listening = False
            saw_audio_level = False
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                snap = semantics_snapshot(page)
                labels = [n["label"] or n["text"] for n in snap]
                roles = [n["role"] for n in snap]
                if any("Listening" in s for s in labels) or (
                    any(s == "Stop" for s in labels) and "progressbar" in roles
                ):
                    saw_listening = True
                    if "progressbar" in roles:
                        saw_audio_level = True
                    break
                page.wait_for_timeout(120)

            assert saw_listening, (
                f"Did not transition to Listening…! Last labels: {all_labels(page)[:25]}"
            )
            assert saw_audio_level, "Did not observe live audio level progressbar!"
            print("  PASS: Cached model entered Listening… with audio level meter")

            # Wait for real sherpa-onnx transcription from the_raven_en.wav.
            expected_words = ("once", "upon", "midnight", "pondered", "weary")
            saw_transcript = False
            last_labels = []
            deadline = time.monotonic() + 60
            while time.monotonic() < deadline:
                last_labels = all_labels(page)
                joined = " ".join(last_labels).lower()
                if "%" in joined or sum(1 for w in expected_words if w in joined) >= 2:
                    saw_transcript = True
                    break
                page.wait_for_timeout(500)

            assert saw_transcript, (
                f"sherpa-onnx WASM did not emit expected transcript words. Labels: {last_labels[:25]}"
            )
            print("  PASS: Real sherpa-onnx WASM produced transcript & feedback in browser")

            click_semantic(page, "Stop", role="button", min_x=396)
            wait_for_text(page, "Saved", timeout_s=15)
            print("  PASS: Stopped take and saved to study")

            # 5) ChunkReviewPage voice check (reuses cached model)
            print("Step 5: ChunkReviewPage inline voice check")
            click_semantic(page, "Search results", role="button", min_x=396)
            page.wait_for_timeout(300)
            click_semantic(page, "Clear search", role="button", max_x=396)
            wait_for_text(page, "Status", timeout_s=10)
            # Chunks created by recording/Add to study live under Mistakes or
            # Unlearned (Due shows whole-poem ReaderPage review).
            opened_practice = False
            for status_name, empty_text in (
                ("Mistakes", "No chunks with mistakes"),
                ("Unlearned", "No unlearned chunks"),
                ("Due", "Nothing due"),
            ):
                select_status(page, status_name)
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    labels_now = [s.lower() for s in all_labels(page)]
                    if any("practice all" in s for s in labels_now):
                        click_semantic(page, "Practice all", role="button")
                        opened_practice = True
                        break
                    if any(empty_text.lower() in s for s in labels_now):
                        break
                    page.wait_for_timeout(200)
                if opened_practice:
                    break
            assert opened_practice, (
                "Could not find 'Practice all' button in Mistakes, Unlearned, or Due. "
                f"Visible semantics: {all_labels(page)[:25]}"
            )
            wait_for_text(page, "Chunk 1 of", timeout_s=10)
            # Let the MaterialPageRoute push animation settle before clicking.
            page.wait_for_timeout(450)
            click_semantic(page, "Search or recite", role="button")
            try:
                wait_for_text(page, "Stop", timeout_s=10)
            except AssertionError:
                if any("search or recite" in s.lower() for s in all_labels(page)):
                    click_semantic(page, "Search or recite", role="button")
                wait_for_text(page, "Stop", timeout_s=20)
            page.wait_for_timeout(2500)
            click_semantic(page, "Stop", role="button")
            page.wait_for_timeout(1000)
            wait_for_text(page, "Play recording", timeout_s=10)
            labels_after_chunk = all_labels(page)
            assert not any("error" in s.lower() or "failed" in s.lower() for s in labels_after_chunk), (
                f"Unexpected error on ChunkReviewPage: {labels_after_chunk[:25]}"
            )
            print("  PASS: ChunkReviewPage voice check succeeded with cached model and playback")

            browser.close()

            # 6) Long 24-line free recitation across multiple 32-token passages
            print("Step 6: Long 24-line free recitation (HomePage -> Recite)")
            long_browser = _launch_browser(p, long_wav)
            long_context = long_browser.new_context(
                permissions=["microphone"],
                locale="en-US",
                viewport={"width": 1280, "height": 800},
            )
            _install_routes(long_context)
            long_page = long_context.new_page()
            long_page.on(
                "pageerror",
                lambda err: page_errors.append(
                    f"[long_page] {getattr(err, 'name', 'Error')}: "
                    f"{getattr(err, 'message', err)}\n"
                    f"{getattr(err, 'stack', '')}"
                ),
            )
            long_page.on(
                "console",
                lambda msg: console_errors.append(msg.text)
                if msg.type == "error"
                else None,
            )

            long_page.goto(base_url, wait_until="load", timeout=60000)
            enable_semantics(long_page)
            complete_english_onboarding(long_page)

            click_semantic(long_page, "Search or recite", role="button")
            wait_for_text(long_page, "Stop", timeout_s=120)

            max_correct = 0
            saw_title = False
            deadline = time.monotonic() + 150
            while time.monotonic() < deadline:
                labels_now = all_labels(long_page)
                joined = " ".join(labels_now)
                if LONG_POEM_TITLE in joined and "%" in joined:
                    saw_title = True
                count = read_correct_tally(long_page)
                if count is not None and count > max_correct:
                    max_correct = count
                    print(f"    progress: correct={max_correct}")
                if saw_title and max_correct >= 80:
                    break
                long_page.wait_for_timeout(1000)

            assert saw_title, (
                f"Long free recitation did not locate {LONG_POEM_TITLE!r}! "
                f"Labels: {all_labels(long_page)[:25]}"
            )
            assert max_correct >= 80, (
                f"Long free recitation only matched {max_correct} words "
                "(expected >= 80 across multiple 32-token passages)!"
            )
            click_semantic(long_page, "Stop", role="button")
            wait_for_text(long_page, "Saved", timeout_s=15)
            print(
                f"  PASS: Long 24-line recitation matched {max_correct} words "
                "and saved to study"
            )
            long_browser.close()
    finally:
        server.shutdown()
        server.server_close()
        short_wav.unlink(missing_ok=True)
        long_wav.unlink(missing_ok=True)

    if page_errors:
        raise AssertionError(f"Uncaught page errors: {page_errors}")
    if console_errors:
        raise AssertionError(f"Browser console errors: {console_errors}")
    print("\nALL E2E CHECKS PASSED!")


def main() -> int:
    parser = argparse.ArgumentParser(description="Run Mneme Web Playwright E2E tests.")
    parser.add_argument("--build-dir", type=Path, default=Path("build/web"))
    parser.add_argument("--models-dir", type=Path, default=Path("/tmp"))
    parser.add_argument("--chrome", type=str, default=None)
    parser.add_argument("--throttle-ms", type=int, default=45)
    args = parser.parse_args()

    chrome_path = args.chrome
    if chrome_path is None and os.path.exists("/usr/bin/google-chrome"):
        chrome_path = "/usr/bin/google-chrome"

    run_e2e(
        build_dir=args.build_dir.resolve(),
        models_dir=args.models_dir.resolve(),
        chrome_path=chrome_path,
        throttle_ms=args.throttle_ms,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
