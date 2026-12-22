#!/usr/bin/env python3
"""Playwright Web E2E test for Mneme.

Exercises the full browser user flow against a compiled Flutter Web build
with real Web Workers, real tinyasr.wasm, real quantized en-ru-uk model +
Silero VAD, and a synthesized speech WAV fixture fed through Chromium's fake
microphone:
  1. Onboarding (English) -> Authors home screen.
  2. Settings model switch to tinyasr + reload persistence.
  3. Main-screen free recitation (HomePage -> Recite) -> download/loading
     progress bar -> live microphone level meter -> real tinyasr transcript &
     FTS5 lookup locating The Raven live -> Stop -> Saved.
  4. Open poem -> Add to study -> Recite (cached model) -> Listening… &
     feedback -> Stop -> Saved.
  5. Review -> ChunkReviewPage -> Check by voice (cached model) -> Stop.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import http.server
import json
import os
import re
import socketserver
import sqlite3
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

from playwright.sync_api import Page, sync_playwright

TINYASR_COMMIT = "27a9038d667b49350b529dfcadb45c210f98be75"
MODEL_BASE_URL = (
    f"https://raw.githubusercontent.com/dkaraush/tinyasr/{TINYASR_COMMIT}/models"
)
MODEL_FILES = ("en-ru-uk.tzf.gz", "silero_vad.onnx.gz")
POEM_BODY = (
    "Once upon a midnight dreary, while I pondered, weak and weary\n"
    "Over many a quaint and curious volume of forgotten lore"
)
FIXTURE_WAV = Path(__file__).resolve().parent / "fixtures" / "the_raven_en.wav"
CORPUS_MANIFEST_DART = (
    Path(__file__).resolve().parents[2]
    / "lib"
    / "resources"
    / "corpus_manifest.dart"
)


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
    for name in MODEL_FILES:
        dest = models_dir / name
        if dest.exists() and dest.stat().st_size > 0:
            continue
        url = f"{MODEL_BASE_URL}/{name}"
        print(f"Downloading {url} -> {dest} ...")
        tmp = dest.with_suffix(dest.suffix + ".tmp")
        urllib.request.urlretrieve(url, tmp)
        tmp.rename(dest)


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


def start_server(
    build_dir: Path,
    models_dir: Path,
    corpus_gz: bytes,
    manifest: dict,
    throttle_ms: int,
) -> tuple[_ThreadingTCPServer, int]:
    manifest_bytes = json.dumps(manifest).encode("utf-8")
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
                        and name == "en-ru-uk.tzf.gz"
                        and name not in served_models
                    )
                    served_models.add(name)
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(size))
                self.end_headers()
                chunk_size = 1024 * 1024
                with file_path.open("rb") as f:
                    while True:
                        chunk = f.read(chunk_size)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        self.wfile.flush()
                        if should_throttle:
                            time.sleep(throttle_ms / 1000.0)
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


def click_semantic(
    page: Page, substring: str, *, role: str | None = None, exact: bool = False,
    last: bool = False, timeout_s: float = 15.0,
) -> None:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        hit = page.evaluate(
            """([sub, role, exact, last]) => {
                const els = Array.from(document.querySelectorAll('flt-semantics'));
                const matches = els.filter(e => {
                    if (role && (e.getAttribute('role') || '') !== role) return false;
                    const label = (e.getAttribute('aria-label') || '').trim();
                    const text = (e.textContent || '').trim();
                    const r = e.getBoundingClientRect();
                    if (r.width === 0 || r.height === 0) return false;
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
            [substring, role, exact, last],
        )
        if hit:
            page.mouse.click(hit["x"], hit["y"])
            return
        page.wait_for_timeout(200)
    raise AssertionError(
        f"Timed out clicking {substring!r} (role={role}). "
        f"Visible semantics: {all_labels(page)[:25]}"
    )


def run_e2e(
    build_dir: Path,
    models_dir: Path,
    chrome_path: str | None,
    throttle_ms: int,
) -> None:
    if not FIXTURE_WAV.exists():
        raise FileNotFoundError(f"Missing audio fixture: {FIXTURE_WAV}")
    ensure_models(models_dir)
    corpus_gz, manifest = build_test_corpus_gz()
    server, port = start_server(build_dir, models_dir, corpus_gz, manifest, throttle_ms)
    base_url = f"http://127.0.0.1:{port}"
    print(f"Serving {build_dir} at {base_url}")

    page_errors: list[str] = []
    console_errors: list[str] = []

    try:
        with sync_playwright() as p:
            launch_kwargs: dict = {
                "headless": True,
                "args": [
                    "--use-fake-ui-for-media-stream",
                    "--use-fake-device-for-media-stream",
                    f"--use-file-for-fake-audio-capture={FIXTURE_WAV}",
                    "--autoplay-policy=no-user-gesture-required",
                    "--no-sandbox",
                ],
            }
            if chrome_path:
                launch_kwargs["executable_path"] = chrome_path
            browser = p.chromium.launch(**launch_kwargs)
            context = browser.new_context(
                permissions=["microphone"],
                viewport={"width": 1280, "height": 800},
            )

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

            def _fulfill_model(route, filename: str) -> None:
                model_path = models_dir / filename
                size = model_path.stat().st_size
                if throttle_ms > 0 and filename == "en-ru-uk.tzf.gz":
                    time.sleep(min(throttle_ms, 800) / 1000.0)
                route.fulfill(
                    status=200,
                    content_type="application/octet-stream",
                    headers={
                        "Access-Control-Allow-Origin": "*",
                        "Cross-Origin-Resource-Policy": "cross-origin",
                        "Content-Length": str(size),
                    },
                    path=str(model_path),
                )

            manifest_bytes = json.dumps(manifest).encode("utf-8")
            # Redirect remote corpus and model fetches to local data so E2E is
            # deterministic and offline-friendly inside CI (and avoids
            # https->http protocol mismatch in route.continue_).
            context.route(
                "**/manifest.json",
                lambda r: _fulfill_bytes(r, manifest_bytes, "application/json"),
            )
            context.route(
                "**/en.db.gz",
                lambda r: _fulfill_bytes(r, corpus_gz, "application/gzip"),
            )
            context.route(
                "**/en-ru-uk.tzf.gz",
                lambda r: _fulfill_model(r, "en-ru-uk.tzf.gz"),
            )
            context.route(
                "**/silero_vad.onnx.gz",
                lambda r: _fulfill_model(r, "silero_vad.onnx.gz"),
            )

            page = context.new_page()
            page.on("pageerror", lambda err: page_errors.append(str(err)))
            page.on(
                "console",
                lambda msg: console_errors.append(msg.text)
                if msg.type == "error"
                else None,
            )

            # 1) Onboarding
            print("Step 1: Onboarding -> English -> Authors")
            page.goto(base_url, wait_until="load", timeout=60000)
            enable_semantics(page)
            wait_for_text(page, "Select Language", timeout_s=20)
            click_semantic(page, "English", role="button", exact=True)
            wait_for_text(page, "Authors", timeout_s=30)
            wait_for_text(page, "Edgar Allan Poe", timeout_s=20)
            print("  PASS: Onboarding completed")

            # 2) Settings: switch to tinyasr and verify persistence on reload
            print("Step 2: Settings -> select tinyasr -> reload persistence")
            click_semantic(page, "Settings", role="button")
            wait_for_text(page, "Zipformer EN (sherpa-onnx)", timeout_s=10)
            wait_for_text(page, "tinyasr (Zipformer)", timeout_s=10)
            wait_for_text(page, "WebAssembly", timeout_s=10)
            click_semantic(page, "tinyasr (Zipformer)")
            page.wait_for_timeout(500)

            page.reload(wait_until="load", timeout=60000)
            enable_semantics(page)
            wait_for_text(page, "Authors", timeout_s=30)
            assert not any("Select Language" == s for s in all_labels(page)), (
                "Reloading after switching to tinyasr returned to onboarding!"
            )
            click_semantic(page, "Settings", role="button")
            wait_for_text(page, "tinyasr (Zipformer)", timeout_s=10)
            click_semantic(page, "Back", role="button")
            wait_for_text(page, "Authors", timeout_s=10)
            print("  PASS: Model switch persisted across reload")

            # 3) Main-screen free recitation (HomePage -> Recite icon -> FAB)
            print("Step 3: Main-screen free recitation with real tinyasr.wasm & FTS5 lookup")
            click_semantic(page, "Recite", role="button")
            wait_for_text(page, "Recite", timeout_s=10)
            assert not any("The Raven" in s for s in all_labels(page)), (
                "Main-screen Recite should start without a pre-selected target poem!"
            )

            # Click the Recite FAB (last button matching 'Recite').
            click_semantic(page, "Recite", role="button", last=True)

            # Observe downloading/loading progress bar before Listening… starts.
            saw_prepare_bar = False
            saw_listening = False
            saw_audio_level = False
            deadline = time.monotonic() + 60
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
                if any("Listening" in s for s in labels):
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
            deadline = time.monotonic() + 30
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
            print("  PASS: Stopped free recitation take and saved to study")

            click_semantic(page, "Back", role="button")
            wait_for_text(page, "Authors", timeout_s=10)

            # 4) Poem -> already In study from Step 3 -> Recite (cached model)
            print("Step 4: Poem-targeted RecitationPage with cached tinyasr.wasm")
            click_semantic(page, "Edgar Allan Poe")
            wait_for_text(page, "The Raven", timeout_s=10)
            click_semantic(page, "The Raven")
            wait_for_text(page, "Once upon a midnight", timeout_s=10)
            wait_for_text(page, "In study", timeout_s=10)
            print("  PASS: Free recitation saved 'The Raven' into study")
            click_semantic(page, "Recite", role="button")
            wait_for_text(page, "Recite", timeout_s=10)

            # Click the Recite FAB (last button matching 'Recite').
            click_semantic(page, "Recite", role="button", last=True)

            saw_listening = False
            saw_audio_level = False
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                snap = semantics_snapshot(page)
                labels = [n["label"] or n["text"] for n in snap]
                roles = [n["role"] for n in snap]
                if any("Listening" in s for s in labels):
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

            # Wait for real tinyasr.wasm transcription from the_raven_en.wav.
            expected_words = ("once", "upon", "midnight", "pondered", "weary")
            saw_transcript = False
            last_labels = []
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                last_labels = all_labels(page)
                joined = " ".join(last_labels).lower()
                if "%" in joined or sum(1 for w in expected_words if w in joined) >= 2:
                    saw_transcript = True
                    break
                page.wait_for_timeout(500)

            assert saw_transcript, (
                f"tinyasr.wasm did not emit expected transcript words. Labels: {last_labels[:25]}"
            )
            print("  PASS: Real tinyasr.wasm produced transcript & feedback in browser")

            click_semantic(page, "Stop", role="button")
            wait_for_text(page, "Saved", timeout_s=15)
            print("  PASS: Stopped take and saved to study")

            # 5) ChunkReviewPage voice check (reuses cached model)
            print("Step 5: ChunkReviewPage inline voice check")
            click_semantic(page, "Back", role="button")
            page.wait_for_timeout(300)
            click_semantic(page, "Back", role="button")
            page.wait_for_timeout(300)
            click_semantic(page, "Back", role="button")
            wait_for_text(page, "Authors", timeout_s=10)
            click_semantic(page, "Review", role="button")
            wait_for_text(page, "Due", timeout_s=10)
            # Chunks created by recording/Add to study live under Mistakes or
            # Unlearned (Due shows whole-poem ReaderPage review).
            opened_practice = False
            for tab in ("Mistakes", "Unlearned"):
                labels_now = all_labels(page)
                if any(tab in s and "(0)" not in s for s in labels_now):
                    click_semantic(page, tab)
                    wait_for_text(page, "Practice all", timeout_s=10)
                    click_semantic(page, "Practice all", role="button")
                    opened_practice = True
                    break
            if not opened_practice:
                click_semantic(page, "Practice all", role="button")
            wait_for_text(page, "Check by voice", timeout_s=10)
            click_semantic(page, "Check by voice", role="button")
            wait_for_text(page, "Stop", timeout_s=20)
            page.wait_for_timeout(2500)
            click_semantic(page, "Stop", role="button")
            page.wait_for_timeout(1000)
            labels_after_chunk = all_labels(page)
            assert not any("error" in s.lower() or "failed" in s.lower() for s in labels_after_chunk), (
                f"Unexpected error on ChunkReviewPage: {labels_after_chunk[:25]}"
            )
            print("  PASS: ChunkReviewPage voice check succeeded with cached model")

            browser.close()
    finally:
        server.shutdown()
        server.server_close()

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
