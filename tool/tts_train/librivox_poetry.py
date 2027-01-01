#!/usr/bin/env python3
"""Polite Public-Domain Russian poetry fetcher & Whisper segmenter for LibriVox / Archive.org.

All LibriVox recordings are released into the Public Domain / CC0-1.0 (verified against
`collection:librivoxaudio` and Archive.org metadata), making them compatible with Mneme's
Apache-2.0 / App Store / Google Play license policy.

Anti-ban & politeness guarantees:
  - Downloads ONE audiobook / file at a time (never parallelizing across multiple books).
  - Supports bounded per-file HTTP Range streams (`--streams`, default 4, hard-capped at 4)
    with staggered start and automatic reconnect if a storage node stalls.
  - Identifying User-Agent with repository URL (as requested by Archive.org).
  - Optional Archive.org S3 auth (`IA_ACCESS_KEY` + `IA_SECRET_KEY` -> `Authorization: LOW ...`)
    scoped strictly to `archive.org` / `*.archive.org` hosts to raise API rate-limit ceilings.
  - Mandatory configurable delay (`--delay`, default 3.0 s) + small jitter between requests.
  - Discovery uses ONE cached Archive.org JSON search call (never crawls HTML pages or
    spams librivox.org).
  - Downloads ONE pre-packed `.zip` per audiobook (`*_128kb_mp3.zip` -> `*_64kb_mp3.zip` ->
    `*_ogg.zip`) whenever available (~2 HTTP requests per book instead of dozens of tracks).
  - Local disk caching + HTTP Range `.part` / `.part.json` resume (including seamless resume of
    pre-existing single-stream `.part` files) so reruns make 0 network requests for cached data.
  - Honors HTTP `Retry-After` on 429/503 with shared exponential backoff and a circuit breaker
    that stops cleanly (preserving all progress) instead of hammering Archive.org.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import dataclasses
import http.client
import json
import os
import queue
import random
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path
from typing import Any, Iterable

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

DEFAULT_USER_AGENT = (
    "MnemeTTSDatasetPrep/1.0 (+https://github.com/mneme-verse/mneme; public-domain-librivox-poetry)"
)
ARCHIVE_SEARCH_URL = "https://archive.org/advancedsearch.php"
ARCHIVE_METADATA_URL = "https://archive.org/metadata/{identifier}"
ARCHIVE_DOWNLOAD_URL = "https://archive.org/download/{identifier}/{filename}"

DEFAULT_DELAY_S = 3.0
DEFAULT_JITTER_S = 0.5
DEFAULT_STREAMS = 4
MAX_STREAMS = 4
MIN_MULTI_STREAM_BYTES = 4 * 1024 * 1024
READ_CHUNK_BYTES = 64 * 1024
DEFAULT_MIN_SPEED_BPS = 64 * 1024
DEFAULT_STALL_WINDOW_S = 20.0
DEFAULT_MAX_STALL_RECONNECTS = 3
DEFAULT_MAX_RETRIES = 3
DEFAULT_MAX_CONSECUTIVE_RATE_LIMITS = 2
DEFAULT_ASR_BACKEND = "gigaam"
DEFAULT_GIGAAM_MODEL = "v4_rnnt"
DEFAULT_GIGAAM_BATCH_SIZE = 16
DEFAULT_WHISPER_MODEL = "large-v3-turbo"
SEGMENT_CACHE_SCHEMA_V = 2

AUDIO_EXTS = (".mp3", ".ogg", ".flac", ".wav", ".m4a", ".m4b")

# Verified Russian-language Public Domain poetry audiobooks on LibriVox / Archive.org.
# Additional Russian poetry titles are auto-discovered from Archive.org's single cached
# `collection:librivoxaudio AND language:(Russian OR rus)` search response.
CURATED_RU_POETRY_BOOKS: tuple[dict[str, str], ...] = (
    {
        "identifier": "poemi_1111_librivox",
        "title": "Поэмы (Александр Пушкин)",
        "author": "Александр Пушкин",
    },
    {
        "identifier": "eugene_onegin_1801_librivox",
        "title": "Евгений Онегин (Александр Пушкин)",
        "author": "Александр Пушкин",
    },
    {
        "identifier": "woe_from_wit_ig_librivox",
        "title": "Горе от ума (Александр Грибоедов)",
        "author": "Александр Грибоедов",
    },
    {
        "identifier": "song_of_hiawatha_2207_librivox",
        "title": "Песнь о Гайавате (Г. Лонгфелло, пер. И. Бунина)",
        "author": "Генри Лонгфелло",
    },
    {
        "identifier": "poems_2204_librivox",
        "title": "Полное собрание стихотворений (Дмитрий Веневитинов)",
        "author": "Дмитрий Веневитинов",
    },
)

CURATED_IDS: frozenset[str] = frozenset(b["identifier"] for b in CURATED_RU_POETRY_BOOKS)

# Confirmed prose / literary-criticism / mixed-prose items that mention "poetry" in metadata.
EXCLUDED_RU_POETRY_IDS: frozenset[str] = frozenset(
    {
        "russianfairytales1_2007_librivox",   # Afanasyev prose fairy tales
        "russianfairytales2_2103_librivox",   # Afanasyev prose fairy tales
        "russianfairytales3_2412_librivox",   # Afanasyev prose fairy tales
        "stepnyyeskazki_2204_librivox",       # Danilevsky prose fairy tales
        "portraitsrussianpoets_1612_librivox",  # Ehrenburg literary criticism (mostly prose)
        "poetry_and_prose_1511_librivox",     # Mixed prose/letters + poetry (14 h)
    }
)

_POETRY_POSITIVE_RE = re.compile(
    r"(?i)"
    r"(\bpoetry\b|\bpoems?\b|\bverse\b|\bverses\b|\bballads?\b|\bsonnets?\b|"
    r"\blyric(?:s|al)?\b|\bepic\b|"
    r"стих(?:и|ов|ам|ами|ах|отворен\w*)|поэм\w*|баллад\w*|сонет\w*|лирик\w*|поэзи\w*|"
    r"басн\w*\s+(?:и\.?\s*а\.?\s*)?крылов\w*|крылов\w*\s+басн\w*|"
    r"в\s+стихах|кон[её]к[- ]горбунок|кипарисовый\s+ларец|перед\s+закатом|"
    r"ананасы\s+в\s+шампанском|горе\s+от\s+ума|евгений\s+онегин|руслан\s+и\s+людмила|"
    r"медный\s+всадник|песнь\s+о\s+гайавате|камень\b)"
)

_PROSE_NEGATIVE_RE = re.compile(
    r"(?i)"
    r"(\bshort\s+stories\b|\bnovels?\b|\bessays?\b|\bbiograph\w*\b|\bmemoirs?\b|"
    r"\bliterary\s+criticism\b|\bfairy\s+tales?\b|\bfolk\s*tales?\b|"
    r"\bmultilingual\b|\btranslated\s+from\s+the\s+russian\b|\bread\s+in\s+english\b|"
    r"\bread\s+in\s+ukrainian\b|\bповесть\b|\bповести\b|\bрассказ\w*\b|\bстатьи\b|\bпроза\b|"
    r"\bсказки\b|\bочерк\w*\b|\bдневник\w*\b|\bвоспоминан\w*\b|\bистория\b|\bбиблия\b|\bевангели\w*\b)"
)

_VERSE_OVERRIDE_RE = re.compile(
    r"(?i)(роман\s+в\s+стихах|комедия\s+в\s+стихах|сказка\s+в\s+стихах|"
    r"novel\s+in\s+verse|comedy\s+in\s+verse|fairy\s+tale\s+in\s+verse|"
    r"\bpoetry\b|\bpoems\b|стихотворен\w*|сборник\s+стихов|книга\s+стихов|поэм\w*)"
)

_LIBRIVOX_BOILERPLATE_RE = re.compile(
    r"(?i)"
    r"(librivox|либри\s*вокс|общественн\w+\s+достояни|public\s+domain|"
    r"эта\s+запись|запись\s+сделана|записано\s+для|читает\s+для\s+проекта|"
    r"для\s+более\s+подробной\s+информации|посетите\s+сайт|"
    r"конец\s+(главы|части|раздела|книги|произведения|секции|поэмы|стихотворения|записи|действия))"
)

_CHAPTER_HEADER_ONLY_RE = re.compile(
    r"(?i)^\s*(глава|часть|раздел|секция|песнь|действие|явление|книга|стихотворение)"
    r"\s+([0-9ivxlcdm]+|перв\w+|втор\w+|треть\w+|четв[её]рт\w+|пят\w+|шест\w+|седьм\w+|восьм\w+|девят\w+|десят\w+)"
    r"[\s.,:;—–-]*$"
)

_WHISPER_HALLUCINATION_RE = re.compile(
    r"(?i)"
    r"(субтитры\s+(создавал|делал|подготовил|добавил)|"
    r"редактор\s+субтитров|"
    r"dima\s*torzok|дима\s*торзок|"
    r"продолжение\s+следует|"
    r"подписывайтесь\s+на\s+канал|"
    r"ставьте\s+лайк|"
    r"спасибо\s+за\s+(просмотр|внимание)|"
    r"до\s+новых\s+встреч|"
    r"корректор\s+[а-яёa-z]+\s+[а-яёa-z]+)"
)

_READER_RE_LIST = (
    re.compile(r"(?i)read\s+in\s+russian\s+by\s+([^.<\n(]+)"),
    re.compile(r"(?i)read\s+by\s+([^.<\n(]+)"),
    re.compile(r"(?i)читает[:\s]+([^.<\n(]+)"),
)

_MULTI_READER_RE = re.compile(r"(?i)(librivox\s+volunteers?|various|volunteers|несколько\s+чтец)")

_CYRILLIC_RE = re.compile(r"[а-яёА-ЯЁ]")
_ALPHA_RE = re.compile(r"[a-zA-Zа-яёА-ЯЁ]")


class RateLimitAbortError(RuntimeError):
    """Raised when Archive.org repeatedly responds with HTTP 429/503."""


@dataclasses.dataclass
class SegmentCandidate:
    start: float
    end: float
    text: str
    avg_logprob: float = -0.2
    no_speech_prob: float = 0.0
    compression_ratio: float = 1.0


def _write_text_atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.with_name(f".{path.name}.tmp")
    try:
        with tmp_path.open("w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, path)
    finally:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)


def _write_json_atomic(path: Path, obj: Any) -> None:
    _write_text_atomic(path, json.dumps(obj, ensure_ascii=False, indent=2) + "\n")


def _write_jsonl_atomic(path: Path, rows: Iterable[dict]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.with_name(f".{path.name}.tmp")
    count = 0
    try:
        with tmp_path.open("w", encoding="utf-8") as fh:
            for row in rows:
                fh.write(json.dumps(row, ensure_ascii=False) + "\n")
                count += 1
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, path)
    finally:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
    return count


def _read_jsonl(path: Path) -> list[dict]:
    rows: list[dict] = []
    with path.open("r", encoding="utf-8") as fh:
        for ln in fh:
            if ln.strip():
                rows.append(json.loads(ln))
    return rows


def _as_text(val: Any) -> str:
    if val is None:
        return ""
    if isinstance(val, list):
        return " ".join(str(x) for x in val if x is not None)
    return str(val)


def _slugify(raw: str, max_len: int = 36) -> str:
    # Transliterate basic Cyrillic so speaker_id is ASCII-safe across filesystems/tools.
    table = {
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e",
        "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m",
        "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
        "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sch",
        "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
    }
    out = []
    for ch in raw.lower():
        if ch in table:
            out.append(table[ch])
        elif ch.isascii() and ch.isalnum():
            out.append(ch)
        else:
            out.append("_")
    slug = re.sub(r"_+", "_", "".join(out)).strip("_")
    return (slug[:max_len].strip("_")) or "reader"


def _parse_runtime_seconds(raw: Any) -> float:
    text = _as_text(raw).strip()
    if not text:
        return 0.0
    if text.replace(".", "", 1).isdigit():
        return float(text)
    parts = text.split(":")
    try:
        nums = [float(p) for p in parts]
    except ValueError:
        return 0.0
    if len(nums) == 3:
        return nums[0] * 3600.0 + nums[1] * 60.0 + nums[2]
    if len(nums) == 2:
        return nums[0] * 60.0 + nums[1]
    return nums[0] if nums else 0.0


def is_russian_language(lang_field: Any) -> bool:
    """Return True only when Archive.org language metadata unambiguously indicates Russian."""
    if lang_field is None:
        return False
    vals = lang_field if isinstance(lang_field, list) else [lang_field]
    norm = [str(v).strip().lower() for v in vals if str(v).strip()]
    if not norm:
        return False
    if any("multilingual" in v or "multiple" in v for v in norm):
        return False
    has_ru = any(v in ("ru", "rus", "russian", "русский") or "russian" in v for v in norm)
    has_other = any(
        v in ("en", "eng", "english", "uk", "ukr", "ukrainian", "fr", "french", "de", "german", "es", "spanish")
        for v in norm
    )
    return has_ru and not has_other


def is_russian_poetry_doc(doc: dict[str, Any]) -> bool:
    """Classify whether an Archive.org LibriVox catalog doc is Russian poetry/verse."""
    identifier = str(doc.get("identifier") or "").strip()
    if not identifier or identifier in EXCLUDED_RU_POETRY_IDS:
        return False
    if identifier in CURATED_IDS:
        return True
    if not identifier.lower().endswith("_librivox"):
        collections = _as_text(doc.get("collection")).lower()
        if "librivoxaudio" not in collections:
            return False

    if not is_russian_language(doc.get("language")):
        return False

    title = _as_text(doc.get("title"))
    subject = _as_text(doc.get("subject"))
    description = _as_text(doc.get("description"))
    # Strip HTML tags from Archive.org description snippets.
    desc_clean = re.sub(r"<[^>]+>", " ", description)

    if re.search(r"(?i)(read\s+in\s+(english|ukrainian|french|german)|multilingual\s+short\s+works)", desc_clean + " " + title):
        return False

    # Title + subject are high-signal; description can mention unrelated facts ("sister wrote poems").
    primary = f"{title} {subject}"
    if _POETRY_POSITIVE_RE.search(primary):
        if _PROSE_NEGATIVE_RE.search(primary) and not _VERSE_OVERRIDE_RE.search(primary):
            return False
        return True

    # Secondary check on description only if explicit verse/poetry phrases appear and prose tags do not.
    if _VERSE_OVERRIDE_RE.search(desc_clean) and not _PROSE_NEGATIVE_RE.search(primary):
        return True
    return False


def extract_reader_name(metadata: dict[str, Any]) -> str | None:
    """Extract a solo reader name from Archive.org metadata; return None for multi-reader books."""
    meta = metadata.get("metadata") if isinstance(metadata.get("metadata"), dict) else metadata
    desc = re.sub(r"<[^>]+>", " ", _as_text(meta.get("description")))
    for rx in _READER_RE_LIST:
        m = rx.search(desc)
        if m:
            cand = re.sub(r"\s+", " ", m.group(1)).strip(" ,;:-")
            if not cand or _MULTI_READER_RE.search(cand):
                return None
            # Reject lists of multiple readers ("A, B and C").
            if "," in cand or re.search(r"(?i)\b(and|и)\b", cand):
                return None
            return cand
    return None


def select_archive_audio_downloads(metadata: dict[str, Any]) -> tuple[str, list[dict[str, Any]]]:
    """Choose the gentlest Archive.org download plan: 1 pre-packed zip, else individual audio files.

    Returns `(mode, files)` where `mode` is `"zip"` or `"tracks"`.
    """
    files = metadata.get("files")
    if not isinstance(files, list):
        return "tracks", []

    zip_cands: list[tuple[int, dict[str, Any]]] = []
    for entry in files:
        if not isinstance(entry, dict):
            continue
        name = str(entry.get("name") or "")
        low = name.lower()
        fmt = str(entry.get("format") or "").lower()
        if not low.endswith(".zip"):
            continue
        # Skip cover/metadata zips.
        if "cover" in low or "jp2" in low or "image" in low:
            continue
        if "128kb" in low or "128" in fmt:
            zip_cands.append((0, entry))
        elif "vbr" in low and "mp3" in low:
            zip_cands.append((1, entry))
        elif "64kb" in low or "64" in fmt:
            zip_cands.append((2, entry))
        elif "ogg" in low:
            zip_cands.append((3, entry))
        elif "mp3" in low or "zip" in fmt:
            zip_cands.append((4, entry))

    if zip_cands:
        zip_cands.sort(key=lambda x: (x[0], str(x[1].get("name") or "")))
        return "zip", [zip_cands[0][1]]

    # Fallback: pick one consistent audio quality tier of individual tracks (prefer 128kbps MP3).
    tiers: dict[int, list[dict[str, Any]]] = {0: [], 1: [], 2: [], 3: []}
    for entry in files:
        if not isinstance(entry, dict):
            continue
        name = str(entry.get("name") or "")
        low = name.lower()
        if not low.endswith(AUDIO_EXTS):
            continue
        if low.endswith("_spectrogram.png"):
            continue
        fmt = str(entry.get("format") or "").lower()
        if low.endswith("_128kb.mp3") or "128kbps mp3" in fmt:
            tiers[0].append(entry)
        elif low.endswith(".mp3") and not low.endswith("_64kb.mp3") and "vbr mp3" in fmt:
            tiers[1].append(entry)
        elif low.endswith(".ogg") or "ogg vorbis" in fmt:
            tiers[2].append(entry)
        elif low.endswith("_64kb.mp3") or "64kbps mp3" in fmt:
            tiers[3].append(entry)

    for rank in (0, 1, 2, 3):
        if tiers[rank]:
            tracks = sorted(tiers[rank], key=lambda e: str(e.get("name") or ""))
            return "tracks", tracks
    return "tracks", []


def safe_extract_zip(zip_path: Path, extract_dir: Path) -> list[Path]:
    """Safely extract audio files from a zip archive with zip-slip protection."""
    extract_dir.mkdir(parents=True, exist_ok=True)
    root = extract_dir.resolve()
    extracted: list[Path] = []
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            rel = Path(info.filename)
            if rel.is_absolute() or ".." in rel.parts:
                raise RuntimeError(f"[librivox_poetry] Unsafe path inside zip: {info.filename!r}")
            if not rel.name.lower().endswith(AUDIO_EXTS):
                continue
            dest = (root / rel.name).resolve()
            if dest.parent != root:
                raise RuntimeError(f"[librivox_poetry] Zip path escaped target dir: {info.filename!r}")
            if dest.is_file() and dest.stat().st_size == info.file_size and info.file_size > 0:
                extracted.append(dest)
                continue
            tmp = dest.with_name(f".{dest.name}.tmp")
            try:
                with zf.open(info, "r") as src, tmp.open("wb") as dst:
                    shutil.copyfileobj(src, dst, length=1024 * 1024)
                os.replace(tmp, dest)
            finally:
                if tmp.exists():
                    tmp.unlink(missing_ok=True)
            extracted.append(dest)
    return sorted(extracted)


class _RangeNotSupportedError(RuntimeError):
    """Raised when a server replies with HTTP 200 instead of 206 Partial Content."""


class _StallReconnectError(RuntimeError):
    """Internal signal to drop a stalled CDN connection and reconnect via HTTP Range."""


def _is_archive_org_host(url: str) -> bool:
    """Return True only for archive.org and its subdomains (e.g. ia*.us.archive.org)."""
    host = (urllib.parse.urlparse(url).hostname or "").lower()
    return host == "archive.org" or host.endswith(".archive.org")


class _ArchiveRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Preserve Archive.org LOW auth header across *.archive.org redirects, strip elsewhere."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new_req = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new_req is None:
            return None
        auth = req.get_header("Authorization")
        if auth and _is_archive_org_host(newurl):
            new_req.add_header("Authorization", auth)
        else:
            new_req.remove_header("Authorization")
        return new_req


def _pwrite_all(fd: int, data: bytes, offset: int) -> None:
    """Write all bytes in `data` to `fd` starting at `offset` (POSIX thread-safe)."""
    view = memoryview(data)
    written = 0
    total = len(view)
    while written < total:
        n = os.pwrite(fd, view[written:], offset + written)
        if n <= 0:
            raise OSError(f"os.pwrite returned {n} at offset {offset + written}")
        written += n


class _ProgressBar:
    """Thread-safe tqdm progress bar wrapper with clean fallback when tqdm is unavailable."""

    def __init__(self, *, total: int | None, initial: int, desc: str, enabled: bool) -> None:
        self._lock = threading.Lock()
        self._bar = None
        self._enabled = enabled
        self._total = total
        self._done = initial
        self._desc = desc
        self._last_log_ts = time.monotonic()
        if enabled:
            try:
                from tqdm import tqdm

                self._bar = tqdm(
                    total=total,
                    initial=initial,
                    unit="B",
                    unit_scale=True,
                    unit_divisor=1024,
                    desc=desc,
                    dynamic_ncols=True,
                    mininterval=0.5,
                    leave=True,
                )
            except Exception:
                self._bar = None

    def update(self, n: int) -> None:
        if n <= 0 or not self._enabled:
            return
        with self._lock:
            self._done += n
            if self._bar is not None:
                self._bar.update(n)
            else:
                now = time.monotonic()
                if now - self._last_log_ts >= 10.0:
                    self._last_log_ts = now
                    mb = self._done / (1024 * 1024)
                    if self._total and self._total > 0:
                        tot_mb = self._total / (1024 * 1024)
                        pct = min(100.0, 100.0 * self._done / self._total)
                        print(
                            f"[librivox_poetry] {self._desc}: {mb:.1f}/{tot_mb:.1f} MB ({pct:.1f}%)",
                            flush=True,
                        )
                    else:
                        print(f"[librivox_poetry] {self._desc}: {mb:.1f} MB", flush=True)

    def close(self) -> None:
        with self._lock:
            if self._bar is not None:
                self._bar.close()
                self._bar = None

    def __enter__(self) -> "_ProgressBar":
        return self

    def __exit__(self, exc_type, exc, tb) -> bool:
        self.close()
        return False


class PoliteArchiveClient:
    """Polite, rate-limited HTTP client for Archive.org public-domain APIs and files."""

    def __init__(
        self,
        *,
        delay_s: float = DEFAULT_DELAY_S,
        jitter_s: float = DEFAULT_JITTER_S,
        streams: int = DEFAULT_STREAMS,
        user_agent: str = DEFAULT_USER_AGENT,
        access_key: str | None = None,
        secret_key: str | None = None,
        timeout_s: float = 60.0,
        max_retries: int = DEFAULT_MAX_RETRIES,
        max_consecutive_rate_limits: int = DEFAULT_MAX_CONSECUTIVE_RATE_LIMITS,
        min_multi_stream_bytes: int = MIN_MULTI_STREAM_BYTES,
        min_speed_bps: float = DEFAULT_MIN_SPEED_BPS,
        stall_window_s: float = DEFAULT_STALL_WINDOW_S,
        max_stall_reconnects: int = DEFAULT_MAX_STALL_RECONNECTS,
        show_progress: bool = True,
        opener=None,
        sleep_fn=time.sleep,
        monotonic_fn=time.monotonic,
    ) -> None:
        self.delay_s = max(0.0, float(delay_s))
        self.jitter_s = max(0.0, float(jitter_s))
        self.streams = max(1, min(MAX_STREAMS, int(streams)))
        self.user_agent = user_agent
        self.timeout_s = float(timeout_s)
        self.max_retries = max(1, int(max_retries))
        self.max_consecutive_rate_limits = max(1, int(max_consecutive_rate_limits))
        self.min_multi_stream_bytes = max(1, int(min_multi_stream_bytes))
        self.min_speed_bps = max(0.0, float(min_speed_bps))
        self.stall_window_s = max(1.0, float(stall_window_s))
        self.max_stall_reconnects = max(0, int(max_stall_reconnects))
        self.show_progress = bool(show_progress)

        if access_key is None:
            access_key = (os.environ.get("IA_ACCESS_KEY") or os.environ.get("IAS3_ACCESS_KEY") or "").strip()
        else:
            access_key = access_key.strip()
        if secret_key is None:
            secret_key = (os.environ.get("IA_SECRET_KEY") or os.environ.get("IAS3_SECRET_KEY") or "").strip()
        else:
            secret_key = secret_key.strip()
        self._auth_header = f"LOW {access_key}:{secret_key}" if (access_key and secret_key) else None

        if opener is not None:
            self._opener = opener
        else:
            url_opener = urllib.request.build_opener(_ArchiveRedirectHandler())
            self._opener = url_opener.open
        self._sleep = sleep_fn
        self._monotonic = monotonic_fn
        self._lock = threading.Lock()
        self._last_request_ts: float | None = None
        self._backoff_until = 0.0
        self._consecutive_rate_limits = 0
        self.requests_made = 0

    @property
    def has_auth(self) -> bool:
        return self._auth_header is not None

    def _pace(self, *, enforce_delay: bool = True) -> None:
        wait = 0.0
        with self._lock:
            now = self._monotonic()
            if self._backoff_until > now:
                wait = max(wait, self._backoff_until - now)
            if enforce_delay and self._last_request_ts is not None and self.delay_s > 0:
                elapsed = now - self._last_request_ts
                jitter = random.uniform(0.0, self.jitter_s) if self.jitter_s > 0 else 0.0
                wait = max(wait, self.delay_s + jitter - elapsed)
            if wait <= 0 and enforce_delay:
                self._last_request_ts = now
        if wait > 0:
            self._sleep(wait)
            if enforce_delay:
                with self._lock:
                    self._last_request_ts = self._monotonic()

    def _backoff_seconds(self, attempt: int, headers: Any) -> float:
        retry_after = None
        if headers is not None and hasattr(headers, "get"):
            ra = headers.get("Retry-After")
            if ra is not None:
                try:
                    retry_after = float(str(ra).strip())
                except ValueError:
                    retry_after = None
        if retry_after is not None:
            return max(5.0, min(300.0, retry_after))
        return min(180.0, 10.0 * (3 ** attempt))

    def _open_with_retry(
        self,
        url: str,
        extra_headers: dict[str, str] | None = None,
        *,
        enforce_delay: bool = True,
    ):
        headers = {"User-Agent": self.user_agent, "Accept": "application/json,*/*"}
        if self._auth_header and _is_archive_org_host(url):
            headers["Authorization"] = self._auth_header
        if extra_headers:
            headers.update(extra_headers)

        last_err: Exception | None = None
        for attempt in range(self.max_retries):
            self._pace(enforce_delay=enforce_delay)
            req = urllib.request.Request(url, headers=headers, method="GET")
            with self._lock:
                self.requests_made += 1
            try:
                resp = self._opener(req, timeout=self.timeout_s)
                with self._lock:
                    self._consecutive_rate_limits = 0
                return resp
            except urllib.error.HTTPError as e:
                last_err = e
                code = int(getattr(e, "code", 0) or 0)
                if code in (429, 502, 503, 504):
                    if attempt + 1 < self.max_retries:
                        wait = self._backoff_seconds(attempt, getattr(e, "headers", None))
                        deadline = self._monotonic() + wait
                        with self._lock:
                            self._backoff_until = max(self._backoff_until, deadline)
                        print(
                            f"[librivox_poetry] HTTP {code} on {url}; backing off {wait:.1f}s "
                            f"(attempt {attempt + 1}/{self.max_retries}) ...",
                            flush=True,
                        )
                        self._sleep(wait)
                        with self._lock:
                            if self._backoff_until <= deadline:
                                self._backoff_until = 0.0
                        continue
                    with self._lock:
                        self._consecutive_rate_limits += 1
                        consec = self._consecutive_rate_limits
                    if consec >= self.max_consecutive_rate_limits:
                        raise RateLimitAbortError(
                            f"Archive.org returned HTTP {code} repeatedly ({consec} items). "
                            "Stopping politely to avoid rate-limit bans; all completed files are cached for resume."
                        ) from e
                    raise
                raise
            except (urllib.error.URLError, TimeoutError, OSError, http.client.HTTPException) as e:
                last_err = e
                if attempt + 1 < self.max_retries:
                    wait = min(60.0, 5.0 * (2 ** attempt))
                    print(
                        f"[librivox_poetry] Network error on {url}: {e}; retrying in {wait:.1f}s ...",
                        flush=True,
                    )
                    self._sleep(wait)
                    continue
                raise
        assert last_err is not None
        raise last_err

    def fetch_json(self, url: str) -> dict[str, Any]:
        with self._open_with_retry(url) as resp:
            raw = resp.read()
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            raise RuntimeError(f"Expected JSON object from {url}, got {type(data).__name__}")
        return data

    def _split_range(self, start: int, end: int, n_streams: int) -> list[dict[str, int]]:
        """Split inclusive byte range [start, end] into up to `n_streams` balanced chunks."""
        length = end - start + 1
        if length <= 0:
            return []
        min_chunk = max(1, min(256 * 1024, self.min_multi_stream_bytes // max(1, n_streams)))
        k = max(1, min(n_streams, length // min_chunk if length >= min_chunk else 1))
        base = length // k
        rem = length % k
        chunks: list[dict[str, int]] = []
        cur = start
        for idx in range(k):
            sz = base + (1 if idx < rem else 0)
            c_end = cur + sz - 1
            chunks.append({"start": cur, "end": c_end, "done": cur})
            cur = c_end + 1
        return chunks

    @staticmethod
    def _validate_chunk_state(state: Any, expected_size: int) -> list[dict[str, int]] | None:
        if not isinstance(state, dict) or state.get("total_size") != expected_size:
            return None
        raw_chunks = state.get("chunks")
        if not isinstance(raw_chunks, list) or not raw_chunks:
            return None
        validated: list[dict[str, int]] = []
        cursor = 0
        for item in raw_chunks:
            if not isinstance(item, dict):
                return None
            try:
                s = int(item["start"])
                e = int(item["end"])
                d = int(item["done"])
            except (KeyError, TypeError, ValueError):
                return None
            if s != cursor or e < s or not (s <= d <= e + 1):
                return None
            validated.append({"start": s, "end": e, "done": d})
            cursor = e + 1
        if cursor != expected_size:
            return None
        return validated

    def _prepare_chunk_state(
        self,
        part_path: Path,
        state_path: Path,
        expected_size: int,
    ) -> tuple[list[dict[str, int]], int]:
        """Load or initialize chunk state, seamlessly preserving any pre-existing single-stream `.part`."""
        if state_path.is_file() and part_path.is_file():
            try:
                stored = json.loads(state_path.read_text(encoding="utf-8"))
                chunks = self._validate_chunk_state(stored, expected_size)
                if chunks is not None:
                    if part_path.stat().st_size != expected_size:
                        with part_path.open("r+b") as fh:
                            fh.truncate(expected_size)
                    return chunks, 0
            except Exception:
                pass
            # Corrupt state file alongside partial file -> start clean.
            state_path.unlink(missing_ok=True)
            part_path.unlink(missing_ok=True)

        prefix_done = 0
        if part_path.is_file():
            existing_bytes = part_path.stat().st_size
            if 0 < existing_bytes < expected_size:
                # Preserve existing single-stream prefix [0, existing_bytes) and split the tail!
                prefix_done = existing_bytes
                chunks = [{"start": 0, "end": existing_bytes - 1, "done": existing_bytes}]
                chunks.extend(self._split_range(existing_bytes, expected_size - 1, self.streams))
                with part_path.open("r+b") as fh:
                    fh.truncate(expected_size)
                _write_json_atomic(state_path, {"total_size": expected_size, "chunks": chunks})
                return chunks, prefix_done
            part_path.unlink(missing_ok=True)

        chunks = self._split_range(0, expected_size - 1, self.streams)
        with part_path.open("wb") as fh:
            fh.truncate(expected_size)
        _write_json_atomic(state_path, {"total_size": expected_size, "chunks": chunks})
        return chunks, 0

    def _download_chunked(
        self,
        url: str,
        dest: Path,
        *,
        expected_size: int,
    ) -> Path:
        part_path = dest.with_name(f"{dest.name}.part")
        state_path = dest.with_name(f"{dest.name}.part.json")
        chunks, prefix_done = self._prepare_chunk_state(part_path, state_path, expected_size)

        initial_done = sum(c["done"] - c["start"] for c in chunks)
        pending_indices = [idx for idx, c in enumerate(chunks) if c["done"] <= c["end"]]
        if not pending_indices:
            os.replace(part_path, dest)
            state_path.unlink(missing_ok=True)
            return dest

        self._pace(enforce_delay=True)

        state_lock = threading.Lock()
        stop_event = threading.Event()
        last_flush_ts = [self._monotonic()]

        def _flush_state(force: bool = False) -> None:
            now = self._monotonic()
            if not force and (now - last_flush_ts[0]) < 2.0:
                return
            snapshot = {
                "total_size": expected_size,
                "chunks": [{"start": c["start"], "end": c["end"], "done": c["done"]} for c in chunks],
            }
            _write_json_atomic(state_path, snapshot)
            last_flush_ts[0] = now

        fd = os.open(str(part_path), os.O_RDWR)
        completed_ok = False
        try:
            with _ProgressBar(
                total=expected_size,
                initial=initial_done,
                desc=dest.name,
                enabled=self.show_progress,
            ) as pbar:
                def _worker(worker_rank: int, chunk_idx: int) -> None:
                    if worker_rank > 0 and self.delay_s > 0:
                        self._sleep(0.25 * worker_rank)
                    chunk = chunks[chunk_idx]
                    end = chunk["end"]
                    transient_errors = 0
                    stall_reconnects = 0
                    total_reconnects = 0
                    max_total_reconnects = 25

                    while not stop_event.is_set():
                        pos = chunk["done"]
                        if pos > end:
                            return
                        bytes_this_conn = 0
                        try:
                            with self._open_with_retry(
                                url,
                                extra_headers={"Range": f"bytes={pos}-{end}"},
                                enforce_delay=False,
                            ) as resp:
                                status = int(getattr(resp, "status", 200) or 200)
                                if status != 206:
                                    stop_event.set()
                                    raise _RangeNotSupportedError(
                                        f"Server returned HTTP {status} instead of 206 Partial Content for {url}"
                                    )
                                win_start = self._monotonic()
                                win_bytes = 0
                                while pos <= end and not stop_event.is_set():
                                    need = min(READ_CHUNK_BYTES, end - pos + 1)
                                    data = resp.read(need)
                                    if not data:
                                        break
                                    if len(data) > (end - pos + 1):
                                        data = data[: end - pos + 1]
                                    _pwrite_all(fd, data, pos)
                                    n = len(data)
                                    pos += n
                                    bytes_this_conn += n
                                    win_bytes += n
                                    with state_lock:
                                        chunk["done"] = pos
                                        _flush_state(force=False)
                                    pbar.update(n)

                                    if self.min_speed_bps > 0 and stall_reconnects < self.max_stall_reconnects:
                                        now = self._monotonic()
                                        elapsed = now - win_start
                                        if elapsed >= self.stall_window_s:
                                            speed = win_bytes / elapsed
                                            if speed < self.min_speed_bps and pos <= end:
                                                stall_reconnects += 1
                                                print(
                                                    f"[librivox_poetry] Slow stream on {dest.name} "
                                                    f"({speed / 1024:.0f} KB/s < {self.min_speed_bps / 1024:.0f} KB/s); "
                                                    f"reconnecting ({stall_reconnects}/{self.max_stall_reconnects}) ...",
                                                    flush=True,
                                                )
                                                raise _StallReconnectError("stream stalled")
                                            win_start = now
                                            win_bytes = 0

                            if stop_event.is_set():
                                return
                            if pos <= end:
                                raise http.client.IncompleteRead(b"", expected=(end - pos + 1))
                            return
                        except _StallReconnectError:
                            total_reconnects += 1
                            if total_reconnects > max_total_reconnects:
                                stall_reconnects = self.max_stall_reconnects
                            continue
                        except (_RangeNotSupportedError, RateLimitAbortError):
                            stop_event.set()
                            raise
                        except (
                            urllib.error.URLError,
                            TimeoutError,
                            OSError,
                            http.client.HTTPException,
                        ) as e:
                            if stop_event.is_set():
                                return
                            if bytes_this_conn >= 1024 * 1024:
                                transient_errors = 0
                            transient_errors += 1
                            total_reconnects += 1
                            if transient_errors >= self.max_retries or total_reconnects > max_total_reconnects:
                                stop_event.set()
                                raise
                            wait = min(30.0, 2.0 * (2 ** (transient_errors - 1)))
                            print(
                                f"[librivox_poetry] Stream error on {dest.name} at byte {chunk['done']}: {e}; "
                                f"reconnecting in {wait:.1f}s ...",
                                flush=True,
                            )
                            self._sleep(wait)

                active_workers = max(1, min(self.streams, len(pending_indices)))
                with concurrent.futures.ThreadPoolExecutor(max_workers=active_workers) as pool:
                    futures = [
                        pool.submit(_worker, rank, c_idx)
                        for rank, c_idx in enumerate(pending_indices)
                    ]
                    first_err: Exception | None = None
                    for fut in concurrent.futures.as_completed(futures):
                        try:
                            fut.result()
                        except Exception as exc:
                            stop_event.set()
                            if first_err is None:
                                first_err = exc
                    if first_err is not None:
                        raise first_err

            os.fsync(fd)
            completed_ok = True
        except _RangeNotSupportedError:
            # Server does not support 206 Range -> clean up chunk state and restore any single-stream prefix.
            try:
                os.ftruncate(fd, prefix_done)
            except OSError:
                pass
            state_path.unlink(missing_ok=True)
            if prefix_done == 0:
                part_path.unlink(missing_ok=True)
            raise
        finally:
            try:
                if not completed_ok and state_path.exists():
                    with state_lock:
                        _flush_state(force=True)
            finally:
                os.close(fd)

        final_done = sum(c["done"] - c["start"] for c in chunks)
        if final_done != expected_size or part_path.stat().st_size != expected_size:
            raise RuntimeError(
                f"Incomplete chunked download for {dest.name}: got {final_done} bytes, expected {expected_size} "
                "(partial file kept for resume)"
            )
        os.replace(part_path, dest)
        state_path.unlink(missing_ok=True)
        return dest

    def _download_single_stream(
        self,
        url: str,
        dest: Path,
        *,
        expected_size: int | None = None,
    ) -> Path:
        part_path = dest.with_name(f"{dest.name}.part")
        existing_bytes = part_path.stat().st_size if part_path.is_file() else 0
        if expected_size is not None and existing_bytes > expected_size:
            part_path.unlink(missing_ok=True)
            existing_bytes = 0

        downloaded = existing_bytes
        transient_errors = 0
        stall_reconnects = 0
        total_reconnects = 0
        max_total_reconnects = 25
        first_request = True

        with _ProgressBar(
            total=expected_size,
            initial=existing_bytes,
            desc=dest.name,
            enabled=self.show_progress,
        ) as pbar:
            while True:
                extra_headers: dict[str, str] = {}
                if downloaded > 0:
                    extra_headers["Range"] = f"bytes={downloaded}-"

                bytes_this_conn = 0
                try:
                    with self._open_with_retry(
                        url,
                        extra_headers=extra_headers,
                        enforce_delay=first_request,
                    ) as resp:
                        first_request = False
                        status = int(getattr(resp, "status", 200) or 200)
                        if status == 206 and downloaded > 0:
                            mode = "ab"
                        else:
                            mode = "wb"
                            downloaded = 0

                        win_start = self._monotonic()
                        win_bytes = 0
                        with part_path.open(mode) as out_fh:
                            while True:
                                chunk = resp.read(READ_CHUNK_BYTES)
                                if not chunk:
                                    break
                                out_fh.write(chunk)
                                n = len(chunk)
                                downloaded += n
                                bytes_this_conn += n
                                win_bytes += n
                                pbar.update(n)

                                if (
                                    self.min_speed_bps > 0
                                    and stall_reconnects < self.max_stall_reconnects
                                    and (expected_size is None or downloaded < expected_size)
                                ):
                                    now = self._monotonic()
                                    elapsed = now - win_start
                                    if elapsed >= self.stall_window_s:
                                        speed = win_bytes / elapsed
                                        if speed < self.min_speed_bps:
                                            stall_reconnects += 1
                                            print(
                                                f"[librivox_poetry] Slow download on {dest.name} "
                                                f"({speed / 1024:.0f} KB/s < {self.min_speed_bps / 1024:.0f} KB/s); "
                                                f"reconnecting ({stall_reconnects}/{self.max_stall_reconnects}) ...",
                                                flush=True,
                                            )
                                            raise _StallReconnectError("single stream stalled")
                                        win_start = now
                                        win_bytes = 0

                    if expected_size is not None and downloaded < expected_size:
                        raise http.client.IncompleteRead(b"", expected=(expected_size - downloaded))
                    break
                except _StallReconnectError:
                    total_reconnects += 1
                    if total_reconnects > max_total_reconnects:
                        stall_reconnects = self.max_stall_reconnects
                    continue
                except RateLimitAbortError:
                    raise
                except (
                    urllib.error.URLError,
                    TimeoutError,
                    OSError,
                    http.client.HTTPException,
                ) as e:
                    if bytes_this_conn >= 1024 * 1024:
                        transient_errors = 0
                    transient_errors += 1
                    total_reconnects += 1
                    if transient_errors >= self.max_retries or total_reconnects > max_total_reconnects:
                        if expected_size is not None and downloaded < expected_size:
                            raise RuntimeError(
                                f"Incomplete download for {dest.name}: got {downloaded} bytes, expected {expected_size} "
                                "(partial file kept for resume)"
                            ) from e
                        raise
                    wait = min(30.0, 2.0 * (2 ** (transient_errors - 1)))
                    print(
                        f"[librivox_poetry] Download interrupted on {dest.name} at {downloaded} bytes: {e}; "
                        f"resuming in {wait:.1f}s ...",
                        flush=True,
                    )
                    self._sleep(wait)

        if downloaded <= 0:
            raise RuntimeError(f"Downloaded 0 bytes from {url}")
        if expected_size is not None and downloaded != expected_size:
            raise RuntimeError(
                f"Incomplete download for {dest.name}: got {downloaded} bytes, expected {expected_size} "
                "(partial file kept for resume)"
            )
        os.replace(part_path, dest)
        return dest

    def download_file(
        self,
        url: str,
        dest: Path,
        *,
        expected_size: int | None = None,
    ) -> Path:
        """Download a file with bounded multi-stream HTTP Range resume, stall reconnect, and atomic rename."""
        dest.parent.mkdir(parents=True, exist_ok=True)
        if dest.is_file() and dest.stat().st_size > 0:
            if expected_size is None or dest.stat().st_size == expected_size:
                return dest

        part_path = dest.with_name(f"{dest.name}.part")
        state_path = dest.with_name(f"{dest.name}.part.json")

        # If a previous single-stream run already wrote all bytes into `.part` before dying right before rename:
        if (
            expected_size is not None
            and expected_size > 0
            and part_path.is_file()
            and not state_path.is_file()
            and part_path.stat().st_size == expected_size
        ):
            os.replace(part_path, dest)
            return dest

        use_chunked = (
            expected_size is not None
            and expected_size > 0
            and (
                state_path.is_file()
                or (self.streams > 1 and expected_size >= self.min_multi_stream_bytes)
            )
        )
        if use_chunked:
            try:
                return self._download_chunked(url, dest, expected_size=expected_size)
            except _RangeNotSupportedError:
                pass

        return self._download_single_stream(url, dest, expected_size=expected_size)


def discover_russian_poetry_catalog(
    cache_dir: Path,
    client: PoliteArchiveClient,
    *,
    discover: bool = True,
    refresh_catalog: bool = False,
    explicit_identifiers: list[str] | None = None,
) -> list[dict[str, Any]]:
    """Return Russian LibriVox poetry items using curated list + 1 cached Archive.org JSON query."""
    if explicit_identifiers:
        return [
            {"identifier": ident.strip(), "title": ident.strip(), "source_list": "explicit"}
            for ident in explicit_identifiers
            if ident.strip()
        ]

    by_id: dict[str, dict[str, Any]] = {}
    for item in CURATED_RU_POETRY_BOOKS:
        by_id[item["identifier"]] = {**item, "source_list": "curated"}

    if not discover:
        return list(by_id.values())

    catalog_path = cache_dir / "catalog_ru.json"
    docs: list[dict[str, Any]] = []
    if catalog_path.is_file() and not refresh_catalog:
        try:
            cached = json.loads(catalog_path.read_text(encoding="utf-8"))
            docs = cached.get("docs", []) if isinstance(cached, dict) else []
            print(f"[librivox_poetry] Loaded {len(docs)} Russian LibriVox catalog entries from {catalog_path}", flush=True)
        except Exception:
            docs = []

    if not docs:
        params = urllib.parse.urlencode(
            [
                ("q", "collection:librivoxaudio AND language:(Russian OR rus)"),
                ("fl[]", "identifier"),
                ("fl[]", "title"),
                ("fl[]", "creator"),
                ("fl[]", "subject"),
                ("fl[]", "description"),
                ("fl[]", "language"),
                ("fl[]", "runtime"),
                ("fl[]", "licenseurl"),
                ("rows", "500"),
                ("page", "1"),
                ("output", "json"),
            ]
        )
        url = f"{ARCHIVE_SEARCH_URL}?{params}"
        print("[librivox_poetry] Querying Archive.org Russian LibriVox catalog (1 cached request) ...", flush=True)
        payload = client.fetch_json(url)
        docs = (payload.get("response") or {}).get("docs") or []
        _write_json_atomic(catalog_path, {"fetched_at": int(time.time()), "docs": docs})
        print(f"[librivox_poetry] Cached {len(docs)} Russian LibriVox entries to {catalog_path}", flush=True)

    for doc in docs:
        if not isinstance(doc, dict) or not is_russian_poetry_doc(doc):
            continue
        ident = str(doc.get("identifier") or "").strip()
        if not ident:
            continue
        entry = by_id.get(ident, {"identifier": ident, "source_list": "discovered"})
        entry["title"] = _as_text(doc.get("title")) or entry.get("title") or ident
        entry["author"] = _as_text(doc.get("creator")) or entry.get("author") or ""
        entry["runtime_s"] = round(_parse_runtime_seconds(doc.get("runtime")), 1)
        by_id[ident] = entry

    # Keep curated books first, then discovered books sorted alphabetically for deterministic runs.
    ordered = [by_id[b["identifier"]] for b in CURATED_RU_POETRY_BOOKS if b["identifier"] in by_id]
    seen = {b["identifier"] for b in ordered}
    for ident in sorted(by_id):
        if ident not in seen:
            ordered.append(by_id[ident])
    return ordered


def fetch_book_audio_files(
    identifier: str,
    cache_dir: Path,
    client: PoliteArchiveClient,
) -> tuple[dict[str, Any], list[Path]]:
    """Fetch metadata (cached) and download+extract audio tracks for one LibriVox book."""
    meta_path = cache_dir / "metadata" / f"{identifier}.json"
    if meta_path.is_file():
        metadata = json.loads(meta_path.read_text(encoding="utf-8"))
    else:
        url = ARCHIVE_METADATA_URL.format(identifier=urllib.parse.quote(identifier))
        print(f"[librivox_poetry] Fetching metadata for {identifier} ...", flush=True)
        metadata = client.fetch_json(url)
        _write_json_atomic(meta_path, metadata)

    # Double-check collection/language from full metadata to be safe.
    meta_obj = metadata.get("metadata") if isinstance(metadata.get("metadata"), dict) else {}
    collections = _as_text(meta_obj.get("collection")).lower()
    if collections and "librivoxaudio" not in collections:
        print(f"[librivox_poetry] Skipping {identifier}: not in librivoxaudio collection.", flush=True)
        return metadata, []

    mode, selected = select_archive_audio_downloads(metadata)
    if not selected:
        print(f"[librivox_poetry] No downloadable audio files found for {identifier}.", flush=True)
        return metadata, []

    tracks_dir = cache_dir / "tracks" / identifier
    if mode == "zip":
        zip_entry = selected[0]
        zip_name = str(zip_entry["name"])
        raw_size = zip_entry.get("size")
        expected_size = int(raw_size) if (raw_size is not None and str(raw_size).isdigit()) else None
        zip_path = cache_dir / "zips" / identifier / Path(zip_name).name
        if not zip_path.is_file() or (expected_size is not None and zip_path.stat().st_size != expected_size):
            dl_url = ARCHIVE_DOWNLOAD_URL.format(
                identifier=urllib.parse.quote(identifier),
                filename=urllib.parse.quote(zip_name, safe="/"),
            )
            mb = f" ({expected_size / (1024 * 1024):.1f} MB)" if expected_size else ""
            auth_tag = "s3" if client.has_auth else "anon"
            print(
                f"[librivox_poetry] Downloading single archive {identifier}/{zip_name}{mb} "
                f"(streams={client.streams}, auth={auth_tag}) ...",
                flush=True,
            )
            client.download_file(dl_url, zip_path, expected_size=expected_size)
        extracted = safe_extract_zip(zip_path, tracks_dir)
        return metadata, extracted

    # Individual tracks fallback (sequential with polite delay).
    out_paths: list[Path] = []
    for entry in selected:
        fname = str(entry["name"])
        raw_size = entry.get("size")
        expected_size = int(raw_size) if (raw_size is not None and str(raw_size).isdigit()) else None
        dest = tracks_dir / Path(fname).name
        if not dest.is_file() or (expected_size is not None and dest.stat().st_size != expected_size):
            dl_url = ARCHIVE_DOWNLOAD_URL.format(
                identifier=urllib.parse.quote(identifier),
                filename=urllib.parse.quote(fname, safe="/"),
            )
            print(f"[librivox_poetry] Downloading track {identifier}/{fname} ...", flush=True)
            client.download_file(dl_url, dest, expected_size=expected_size)
        out_paths.append(dest)
    return metadata, sorted(out_paths)


def cyrillic_ratio(text: str) -> float:
    alphas = _ALPHA_RE.findall(text)
    if not alphas:
        return 0.0
    cyrs = _CYRILLIC_RE.findall(text)
    return len(cyrs) / len(alphas)


def is_librivox_boilerplate(text: str, start_s: float, end_s: float, track_dur_s: float) -> bool:
    """Detect LibriVox Russian/English intro/outro announcements and standalone chapter headers."""
    t = text.strip()
    if not t:
        return True
    if _LIBRIVOX_BOILERPLATE_RE.search(t):
        return True
    near_edge = start_s < 35.0 or (track_dur_s > 0 and (track_dur_s - end_s) < 30.0)
    if near_edge and _CHAPTER_HEADER_ONLY_RE.match(t):
        return True
    return False


def is_whisper_hallucination(text: str) -> bool:
    return bool(_WHISPER_HALLUCINATION_RE.search(text.strip()))


def merge_poetry_segments(
    segments: list[SegmentCandidate],
    *,
    track_dur_s: float,
    min_dur: float = 1.8,
    max_dur: float = 13.5,
    target_dur: float = 8.5,
    line_gap_s: float = 0.30,
    stanza_gap_s: float = 1.10,
    min_avg_logprob: float = -0.38,
    max_no_speech_prob: float = 0.38,
    max_compression_ratio: float = 2.2,
    min_cyrillic_ratio: float = 0.85,
) -> list[dict[str, Any]]:
    """Filter raw Whisper segments and group consecutive poetic lines into 2-4 line chunks."""
    clean: list[SegmentCandidate] = []
    for seg in segments:
        txt = re.sub(r"\s+", " ", seg.text).strip()
        if not txt:
            continue
        if seg.end <= seg.start:
            continue
        if is_librivox_boilerplate(txt, seg.start, seg.end, track_dur_s):
            continue
        if is_whisper_hallucination(txt):
            continue
        if seg.no_speech_prob > max_no_speech_prob:
            continue
        if seg.compression_ratio > max_compression_ratio:
            continue
        if seg.avg_logprob < (min_avg_logprob - 0.12):
            continue
        if cyrillic_ratio(txt) < 0.70:
            continue
        clean.append(
            SegmentCandidate(
                start=float(seg.start),
                end=float(seg.end),
                text=txt,
                avg_logprob=float(seg.avg_logprob),
                no_speech_prob=float(seg.no_speech_prob),
                compression_ratio=float(seg.compression_ratio),
            )
        )

    merged: list[dict[str, Any]] = []
    cur: list[SegmentCandidate] = []

    def _flush() -> None:
        if not cur:
            return
        start = cur[0].start
        end = cur[-1].end
        dur = end - start
        if dur < min_dur or dur > max_dur:
            cur.clear()
            return
        pieces: list[str] = [cur[0].text]
        for prev, nxt in zip(cur, cur[1:]):
            gap = nxt.start - prev.end
            sep = "\n" if gap >= line_gap_s else " "
            pieces.append(sep + nxt.text)
        text = "".join(pieces).strip()
        total_seg_dur = sum(max(0.05, s.end - s.start) for s in cur)
        weighted_lp = sum(s.avg_logprob * max(0.05, s.end - s.start) for s in cur) / total_seg_dur
        words = re.findall(r"[а-яёА-ЯЁa-zA-Z]+", text)
        chars_per_sec = len(_ALPHA_RE.findall(text)) / max(dur, 0.1)
        if (
            len(words) >= 2
            and 2.5 <= chars_per_sec <= 32.0
            and weighted_lp >= min_avg_logprob
            and cyrillic_ratio(text) >= min_cyrillic_ratio
            and not is_whisper_hallucination(text)
        ):
            merged.append(
                {
                    "start_s": round(start, 3),
                    "end_s": round(end, 3),
                    "duration_s": round(dur, 3),
                    "text": text,
                    "avg_logprob": round(weighted_lp, 4),
                }
            )
        cur.clear()

    for seg in clean:
        if not cur:
            cur.append(seg)
            continue
        gap = seg.start - cur[-1].end
        new_dur = seg.end - cur[0].start
        cur_dur = cur[-1].end - cur[0].start
        ends_sentence = cur[-1].text[-1] in ".!?…;:"
        if gap >= stanza_gap_s or new_dur > max_dur or (cur_dur >= target_dur and ends_sentence):
            _flush()
            cur.append(seg)
        else:
            cur.append(seg)
    _flush()
    return merged


def gigaam_segments_to_candidates(
    raw_result: Any,
    *,
    head: str = "e2e",
    line_gap_s: float = 0.30,
    max_seg_dur: float = 13.5,
) -> list[SegmentCandidate]:
    """Convert GigaAM-v4 `transcribe_longform` output into `SegmentCandidate` poetic lines.

    When word timestamps are present, splits segments at inter-word pauses >= `line_gap_s`
    so poetic line breaks become `\n` during `merge_poetry_segments`, and caps individual
    lines at `max_seg_dur` on word boundaries.
    """
    head_res = raw_result[head] if isinstance(raw_result, dict) and head in raw_result else raw_result
    segments = getattr(head_res, "segments", head_res)
    if not segments:
        return []

    candidates: list[SegmentCandidate] = []
    for seg in segments:
        if isinstance(seg, dict):
            seg_start = float(seg.get("start", 0.0))
            seg_end = float(seg.get("end", 0.0))
            seg_text = str(seg.get("text") or "").strip()
            words = seg.get("words")
        else:
            seg_start = float(getattr(seg, "start", 0.0))
            seg_end = float(getattr(seg, "end", 0.0))
            seg_text = str(getattr(seg, "text", "") or "").strip()
            words = getattr(seg, "words", None)

        if words:
            cur_words: list[tuple[float, float, str]] = []

            def _flush_words() -> None:
                if not cur_words:
                    return
                txt = " ".join(w[2] for w in cur_words).strip()
                st = cur_words[0][0]
                en = cur_words[-1][1]
                if txt and en > st:
                    candidates.append(
                        SegmentCandidate(
                            start=st,
                            end=en,
                            text=txt,
                            avg_logprob=0.0,
                            no_speech_prob=0.0,
                            compression_ratio=1.0,
                        )
                    )
                cur_words.clear()

            for w in words:
                if isinstance(w, dict):
                    w_txt = str(w.get("text") or "").strip()
                    w_start = float(w.get("start", 0.0))
                    w_end = float(w.get("end", 0.0))
                else:
                    w_txt = str(getattr(w, "text", "") or "").strip()
                    w_start = float(getattr(w, "start", 0.0))
                    w_end = float(getattr(w, "end", 0.0))
                if not w_txt:
                    continue
                if cur_words:
                    gap = w_start - cur_words[-1][1]
                    span = w_end - cur_words[0][0]
                    if gap >= line_gap_s or span > max_seg_dur:
                        _flush_words()
                cur_words.append((w_start, w_end, w_txt))
            _flush_words()
        elif seg_text and seg_end > seg_start:
            candidates.append(
                SegmentCandidate(
                    start=seg_start,
                    end=seg_end,
                    text=seg_text,
                    avg_logprob=0.0,
                    no_speech_prob=0.0,
                    compression_ratio=1.0,
                )
            )
    return candidates


def load_gigaam_asr(
    model_name: str = DEFAULT_GIGAAM_MODEL,
    *,
    device: str = "auto",
    download_root: Path | None = None,
) -> Any:
    """Load GigaAM-v4 (MIT) via the `gigaam` package, falling back to HF `AutoModel` if needed."""
    import torch

    dev = device
    if dev == "auto":
        dev = "cuda" if torch.cuda.is_available() else "cpu"
    fp16 = dev == "cuda"

    gigaam_err: Exception | None = None
    try:
        import gigaam

        kwargs: dict[str, Any] = {"fp16_encoder": fp16, "device": dev}
        if download_root is not None:
            download_root.mkdir(parents=True, exist_ok=True)
            kwargs["download_root"] = str(download_root)
        print(
            f"[librivox_poetry] Loading GigaAM ({model_name}, device={dev}, fp16={fp16}) ...",
            flush=True,
        )
        return gigaam.load_model(model_name, **kwargs)
    except Exception as exc:
        gigaam_err = exc

    # Fallback: Hugging Face `ai-sage/GigaAM-v4` via `transformers` (useful if Sber CDN is blocked).
    try:
        from transformers import AutoModel

        if model_name.startswith("ai-sage/"):
            repo_id, rev = model_name, "rnnt"
        elif model_name == "multilingual_v2_rnnt":
            repo_id, rev = "ai-sage/GigaAM-Multilingual-v2", "rnnt"
        elif model_name == "v4_ctc":
            repo_id, rev = "ai-sage/GigaAM-v4", "ctc"
        else:
            repo_id, rev = "ai-sage/GigaAM-v4", "rnnt"
        print(
            f"[librivox_poetry] Loading HF {repo_id} (revision={rev}, device={dev}, fp16={fp16}) ...",
            flush=True,
        )
        return AutoModel.from_pretrained(
            repo_id,
            revision=rev,
            trust_remote_code=True,
            device=dev,
            fp16_encoder=fp16,
        )
    except Exception as hf_exc:
        raise RuntimeError(
            "Failed to load GigaAM-v4. Install MIT `gigaam` without touching torch/numpy:\n"
            "  pip install hydra-core omegaconf sentencepiece && "
            "pip install --no-deps git+https://github.com/salute-developers/GigaAM.git\n"
            f"(gigaam error: {gigaam_err}; transformers fallback error: {hf_exc})"
        ) from hf_exc


def _decode_track_mono(path: Path) -> tuple[Any, int]:
    """Decode an MP3/OGG/FLAC/WAV track to float32 mono using soundfile or ffmpeg fallback."""
    import numpy as np
    import soundfile as sf

    try:
        arr, sr = sf.read(str(path), dtype="float32")
        if arr.ndim > 1:
            arr = arr.mean(axis=1)
        return np.asarray(arr, dtype=np.float32), int(sr)
    except Exception:
        cmd = [
            "ffmpeg",
            "-v",
            "error",
            "-i",
            str(path),
            "-f",
            "f32le",
            "-ac",
            "1",
            "-ar",
            "24000",
            "-",
        ]
        proc = subprocess.run(cmd, capture_output=True, check=False)
        if proc.returncode != 0 or not proc.stdout:
            err = proc.stderr.decode("utf-8", errors="ignore").strip()
            raise RuntimeError(f"ffmpeg failed decoding {path}: {err}")
        return np.frombuffer(proc.stdout, dtype=np.float32).copy(), 24000


def _segment_cache_meta(
    *,
    identifier: str,
    asr_backend: str,
    asr_model_name: str,
    audio_format: str,
    min_dur: float,
    max_dur: float,
    min_avg_logprob: float,
    n_tracks: int,
) -> dict[str, Any]:
    meta: dict[str, Any] = {
        "schema_v": SEGMENT_CACHE_SCHEMA_V,
        "identifier": identifier,
        "asr_backend": asr_backend,
        "asr_model": asr_model_name,
        "audio_format": audio_format,
        "min_dur": min_dur,
        "max_dur": max_dur,
        "n_tracks": n_tracks,
    }
    if asr_backend == "whisper":
        meta["min_avg_logprob"] = min_avg_logprob
    return meta


def segment_book_with_asr(
    *,
    identifier: str,
    title: str,
    metadata: dict[str, Any],
    track_paths: list[Path],
    cache_dir: Path,
    asr_model_obj: Any,
    asr_backend: str = DEFAULT_ASR_BACKEND,
    asr_model_name: str = DEFAULT_GIGAAM_MODEL,
    gigaam_batch_size: int = DEFAULT_GIGAAM_BATCH_SIZE,
    audio_format: str = "flac",
    min_dur: float = 1.8,
    max_dur: float = 13.5,
    min_avg_logprob: float = -0.38,
    pad_s: float = 0.06,
) -> list[dict[str, Any]]:
    """Transcribe & slice all tracks of one LibriVox book into cached 24 kHz poetry clips."""
    import math
    import numpy as np
    import soundfile as sf
    from scipy.signal import resample_poly

    seg_dir = cache_dir / "segments"
    seg_jsonl = seg_dir / f"{identifier}.jsonl"
    seg_meta_path = seg_dir / f"{identifier}.meta.json"
    expected_meta = _segment_cache_meta(
        identifier=identifier,
        asr_backend=asr_backend,
        asr_model_name=asr_model_name,
        audio_format=audio_format,
        min_dur=min_dur,
        max_dur=max_dur,
        min_avg_logprob=min_avg_logprob,
        n_tracks=len(track_paths),
    )

    if seg_meta_path.is_file() and seg_jsonl.is_file():
        try:
            stored = json.loads(seg_meta_path.read_text(encoding="utf-8"))
            if stored == expected_meta:
                rows = _read_jsonl(seg_jsonl)
                if all(Path(r["audio_path"]).is_file() for r in rows):
                    return rows
        except Exception:
            pass

    solo_reader = extract_reader_name(metadata)
    solo_speaker_id = f"lvp_{_slugify(solo_reader)}" if solo_reader else None
    clips_dir = cache_dir / "clips" / identifier
    # Clean stale clips from a previous ASR backend (e.g. Whisper -> GigaAM-v4) before writing new slices.
    if clips_dir.is_dir():
        shutil.rmtree(clips_dir, ignore_errors=True)
    clips_dir.mkdir(parents=True, exist_ok=True)
    initial_prompt = f"Классическая русская поэзия в стихах. {title}."

    book_rows: list[dict[str, Any]] = []
    for t_idx, track_path in enumerate(track_paths):
        try:
            wav, sr = _decode_track_mono(track_path)
        except Exception as e:
            print(f"[librivox_poetry] WARN: failed decoding {track_path.name}: {e}", flush=True)
            continue
        if wav.size < sr * 2:
            continue

        if sr != 24000:
            g = math.gcd(sr, 24000)
            wav24 = resample_poly(wav, 24000 // g, sr // g).astype(np.float32)
        else:
            wav24 = wav
        track_dur_s = wav24.size / 24000.0

        if asr_backend == "gigaam":
            try:
                raw_res = asr_model_obj.transcribe_longform(
                    str(track_path),
                    word_timestamps=True,
                    fr_batch_size=gigaam_batch_size,
                    merge_gap=0.28,
                    pad=0.06,
                    strict_limit_duration=max_dur,
                )
            except Exception as e:
                print(f"[librivox_poetry] WARN: GigaAM failed on {track_path.name}: {e}", flush=True)
                continue
            candidates = gigaam_segments_to_candidates(raw_res, head="e2e", line_gap_s=0.30, max_seg_dur=max_dur)
        else:
            wav16 = resample_poly(wav24, 2, 3).astype(np.float32)
            raw_segs, _ = asr_model_obj.transcribe(
                wav16,
                language="ru",
                beam_size=5,
                vad_filter=True,
                vad_parameters={"min_silence_duration_ms": 400},
                condition_on_previous_text=True,
                initial_prompt=initial_prompt,
            )
            candidates = [
                SegmentCandidate(
                    start=float(s.start),
                    end=float(s.end),
                    text=str(s.text),
                    avg_logprob=float(getattr(s, "avg_logprob", -0.2)),
                    no_speech_prob=float(getattr(s, "no_speech_prob", 0.0)),
                    compression_ratio=float(getattr(s, "compression_ratio", 1.0)),
                )
                for s in raw_segs
            ]

        chunks = merge_poetry_segments(
            candidates,
            track_dur_s=track_dur_s,
            min_dur=min_dur,
            max_dur=max_dur,
            min_avg_logprob=min_avg_logprob,
        )

        speaker_id = solo_speaker_id or f"lvp_{_slugify(identifier, 24)}_t{t_idx:02d}"
        for c_idx, ch in enumerate(chunks):
            s0 = max(0, int((ch["start_s"] - pad_s) * 24000))
            s1 = min(wav24.size, int((ch["end_s"] + pad_s) * 24000))
            clip = wav24[s0:s1]
            if clip.size < int(min_dur * 24000):
                continue
            clip = clip - float(np.mean(clip))
            peak = float(np.max(np.abs(clip)))
            if peak > 0.891:
                clip = clip * (0.891 / peak)
            clip_id = f"lvp_{_slugify(identifier, 20)}_t{t_idx:02d}_{c_idx:04d}"
            out_path = clips_dir / f"{clip_id}.{audio_format}"
            subtype = "PCM_16"
            sf.write(str(out_path), clip, 24000, subtype=subtype)
            book_rows.append(
                {
                    "id": clip_id,
                    "audio_path": str(out_path.resolve()),
                    "text": ch["text"],
                    "speaker_id": speaker_id,
                    "book_id": identifier,
                    "title": title,
                    "reader": solo_reader or f"{identifier}#t{t_idx:02d}",
                    "duration_s": round(clip.size / 24000.0, 3),
                    "avg_logprob": ch["avg_logprob"],
                    "asr_backend": asr_backend,
                }
            )

    _write_jsonl_atomic(seg_jsonl, book_rows)
    _write_json_atomic(seg_meta_path, expected_meta)
    hours = sum(r["duration_s"] for r in book_rows) / 3600.0
    print(
        f"[librivox_poetry] Segmented [{asr_backend}:{asr_model_name}] {identifier} ({title}): "
        f"{len(book_rows)} clips ({hours:.2f} h), reader={solo_reader or 'per-track'}",
        flush=True,
    )
    return book_rows


def segment_book_with_whisper(
    *,
    identifier: str,
    title: str,
    metadata: dict[str, Any],
    track_paths: list[Path],
    cache_dir: Path,
    whisper_model_obj: Any,
    whisper_model_name: str,
    audio_format: str = "flac",
    min_dur: float = 1.8,
    max_dur: float = 13.5,
    min_avg_logprob: float = -0.38,
    pad_s: float = 0.06,
) -> list[dict[str, Any]]:
    """Backward-compatible wrapper around `segment_book_with_asr(..., asr_backend='whisper')`."""
    return segment_book_with_asr(
        identifier=identifier,
        title=title,
        metadata=metadata,
        track_paths=track_paths,
        cache_dir=cache_dir,
        asr_model_obj=whisper_model_obj,
        asr_backend="whisper",
        asr_model_name=whisper_model_name,
        audio_format=audio_format,
        min_dur=min_dur,
        max_dur=max_dur,
        min_avg_logprob=min_avg_logprob,
        pad_s=pad_s,
    )


def prepare_librivox_poetry(
    cache_dir: Path,
    *,
    discover: bool = True,
    refresh_catalog: bool = False,
    explicit_identifiers: list[str] | None = None,
    delay_s: float = DEFAULT_DELAY_S,
    streams: int = DEFAULT_STREAMS,
    max_books: int = 0,
    max_hours: float = 0.0,
    asr_backend: str = DEFAULT_ASR_BACKEND,
    gigaam_model: str = DEFAULT_GIGAAM_MODEL,
    gigaam_batch_size: int = DEFAULT_GIGAAM_BATCH_SIZE,
    whisper_model: str = DEFAULT_WHISPER_MODEL,
    asr_device: str = "auto",
    whisper_device: str | None = None,
    audio_format: str = "flac",
    min_dur: float = 1.8,
    max_dur: float = 13.5,
    min_avg_logprob: float = -0.38,
    list_only: bool = False,
    download_only: bool = False,
) -> list[dict[str, Any]]:
    """Discover, politely download, and ASR-segment Public Domain Russian LibriVox poetry.

    Runs Archive.org downloading in a background producer thread while GPU ASR (default
    GigaAM-v4) transcribes and slices ready books on the main thread concurrently.
    """
    cache_dir = cache_dir.resolve()
    cache_dir.mkdir(parents=True, exist_ok=True)
    client = PoliteArchiveClient(delay_s=delay_s, streams=streams)

    effective_backend = (asr_backend or DEFAULT_ASR_BACKEND).strip().lower()
    effective_model = gigaam_model if effective_backend == "gigaam" else whisper_model
    effective_device = whisper_device if (whisper_device and asr_device == "auto") else asr_device

    catalog = discover_russian_poetry_catalog(
        cache_dir,
        client,
        discover=discover,
        refresh_catalog=refresh_catalog,
        explicit_identifiers=explicit_identifiers,
    )
    if max_books > 0:
        catalog = catalog[:max_books]

    if list_only:
        total_h = sum(float(b.get("runtime_s") or 0.0) for b in catalog) / 3600.0
        print(f"[librivox_poetry] Found {len(catalog)} Russian poetry LibriVox books (~{total_h:.1f} h reported):", flush=True)
        for idx, b in enumerate(catalog, 1):
            rt_m = float(b.get("runtime_s") or 0.0) / 60.0
            rt_str = f"{rt_m:.0f}m" if rt_m > 0 else "?"
            print(
                f"  {idx:2d}. {b['identifier']:<36s} [{b.get('source_list','?'):<10s}] ({rt_str:>4s})  {b.get('title','')}",
                flush=True,
            )
        return []

    if download_only:
        for book in catalog:
            ident = book["identifier"]
            try:
                fetch_book_audio_files(ident, cache_dir, client)
            except RateLimitAbortError as e:
                print(f"[librivox_poetry] WARN: {e}", flush=True)
                break
            except Exception as e:
                print(f"[librivox_poetry] WARN: skipping {ident} due to download error: {e}", flush=True)
        return []

    # Producer-consumer pipeline: download book N+1 politely on background thread while GPU
    # transcribes book N on main thread. Bounded queue (maxsize=2) keeps memory & disk tidy.
    work_q: queue.Queue[tuple[dict[str, Any], dict[str, Any], list[Path]] | None] = queue.Queue(maxsize=2)
    stop_event = threading.Event()

    def _put_item(item: tuple[dict[str, Any], dict[str, Any], list[Path]] | None) -> None:
        while True:
            if item is not None and stop_event.is_set():
                return
            try:
                work_q.put(item, timeout=0.5)
                return
            except queue.Full:
                if item is None:
                    try:
                        work_q.get_nowait()
                    except queue.Empty:
                        pass
                continue

    def _download_producer() -> None:
        try:
            for book in catalog:
                if stop_event.is_set():
                    break
                ident = book["identifier"]
                try:
                    metadata, tracks = fetch_book_audio_files(ident, cache_dir, client)
                except RateLimitAbortError as e:
                    print(f"[librivox_poetry] WARN: {e}", flush=True)
                    break
                except Exception as e:
                    print(f"[librivox_poetry] WARN: skipping {ident} due to download error: {e}", flush=True)
                    continue
                if not tracks:
                    continue
                _put_item((book, metadata, tracks))
        finally:
            _put_item(None)

    producer = threading.Thread(target=_download_producer, name="librivox-downloader", daemon=True)
    producer.start()

    asr_obj = None
    all_rows: list[dict[str, Any]] = []
    total_s = 0.0
    max_s = max_hours * 3600.0 if max_hours > 0 else float("inf")

    try:
        while True:
            item = work_q.get()
            if item is None:
                break
            book, metadata, tracks = item
            if total_s >= max_s:
                print(f"[librivox_poetry] Reached max_hours={max_hours:.1f} h; stopping.", flush=True)
                stop_event.set()
                break

            ident = book["identifier"]
            title = book.get("title") or ident

            # Reuse cached book segments without loading ASR model if already segmented with same backend+model.
            seg_jsonl = cache_dir / "segments" / f"{ident}.jsonl"
            seg_meta = cache_dir / "segments" / f"{ident}.meta.json"
            expected_meta = _segment_cache_meta(
                identifier=ident,
                asr_backend=effective_backend,
                asr_model_name=effective_model,
                audio_format=audio_format,
                min_dur=min_dur,
                max_dur=max_dur,
                min_avg_logprob=min_avg_logprob,
                n_tracks=len(tracks),
            )
            need_asr = True
            if seg_meta.is_file() and seg_jsonl.is_file():
                try:
                    stored = json.loads(seg_meta.read_text(encoding="utf-8"))
                    if stored == expected_meta:
                        rows = _read_jsonl(seg_jsonl)
                        if all(Path(r["audio_path"]).is_file() for r in rows):
                            need_asr = False
                            all_rows.extend(rows)
                            total_s += sum(float(r.get("duration_s", 0.0)) for r in rows)
                            print(
                                f"[librivox_poetry] Loaded {len(rows)} cached [{effective_backend}:{effective_model}] clips for {ident}",
                                flush=True,
                            )
                except Exception:
                    need_asr = True

            if not need_asr:
                continue

            if asr_obj is None:
                if effective_backend == "gigaam":
                    asr_obj = load_gigaam_asr(
                        effective_model,
                        device=effective_device,
                        download_root=cache_dir / "gigaam_models",
                    )
                else:
                    import torch
                    from faster_whisper import WhisperModel

                    dev = effective_device
                    if dev == "auto":
                        dev = "cuda" if torch.cuda.is_available() else "cpu"
                    compute_type = "float16" if dev == "cuda" else "int8"
                    print(
                        f"[librivox_poetry] Loading faster-whisper ({effective_model}, device={dev}, compute={compute_type}) ...",
                        flush=True,
                    )
                    asr_obj = WhisperModel(effective_model, device=dev, compute_type=compute_type)

            rows = segment_book_with_asr(
                identifier=ident,
                title=title,
                metadata=metadata,
                track_paths=tracks,
                cache_dir=cache_dir,
                asr_model_obj=asr_obj,
                asr_backend=effective_backend,
                asr_model_name=effective_model,
                gigaam_batch_size=gigaam_batch_size,
                audio_format=audio_format,
                min_dur=min_dur,
                max_dur=max_dur,
                min_avg_logprob=min_avg_logprob,
            )
            all_rows.extend(rows)
            total_s += sum(float(r.get("duration_s", 0.0)) for r in rows)
            if total_s >= max_s:
                print(f"[librivox_poetry] Reached max_hours={max_hours:.1f} h; stopping.", flush=True)
                stop_event.set()
                break
    finally:
        stop_event.set()
        while True:
            try:
                work_q.get_nowait()
            except queue.Empty:
                break
        producer.join(timeout=5.0)

    summary_path = cache_dir / "segments_all.jsonl"
    _write_jsonl_atomic(summary_path, all_rows)
    print(
        f"[librivox_poetry] Total ready [{effective_backend}:{effective_model}]: "
        f"{len(all_rows)} clips ({total_s / 3600.0:.2f} h), "
        f"HTTP requests made this run: {client.requests_made}",
        flush=True,
    )
    return all_rows


def main() -> None:
    ap = argparse.ArgumentParser(
        description="Politely download & GigaAM-v4 (or Whisper) segment Public Domain Russian LibriVox poetry."
    )
    ap.add_argument("--cache-dir", required=True, help="Persistent cache dir (e.g. /work/downloads/librivox_poetry)")
    ap.add_argument("--identifiers", default="", help="Optional comma-separated Archive.org identifiers override")
    ap.add_argument("--no-discover", action="store_true", help="Only use curated verified books (skip catalog query)")
    ap.add_argument("--refresh-catalog", action="store_true", help="Force refresh of cached Archive.org catalog JSON")
    ap.add_argument("--delay", type=float, default=DEFAULT_DELAY_S, help="Seconds to wait between Archive.org requests")
    ap.add_argument(
        "--streams",
        type=int,
        default=DEFAULT_STREAMS,
        help=f"Parallel HTTP Range streams per archive (1..{MAX_STREAMS}, default: {DEFAULT_STREAMS})",
    )
    ap.add_argument("--max-books", type=int, default=0, help="Cap number of books (0 = unlimited)")
    ap.add_argument("--max-hours", type=float, default=0.0, help="Cap total segmented hours (0 = unlimited)")
    ap.add_argument(
        "--asr-backend",
        default=DEFAULT_ASR_BACKEND,
        choices=["gigaam", "whisper"],
        help="ASR backend for transcription & slicing (default: gigaam)",
    )
    ap.add_argument(
        "--gigaam-model",
        default=DEFAULT_GIGAAM_MODEL,
        help="GigaAM model name when --asr-backend=gigaam (default: v4_rnnt)",
    )
    ap.add_argument(
        "--gigaam-batch-size",
        type=int,
        default=DEFAULT_GIGAAM_BATCH_SIZE,
        help="Batched GPU inference size for GigaAM transcribe_longform (default: 16)",
    )
    ap.add_argument("--whisper-model", default=DEFAULT_WHISPER_MODEL, help="faster-whisper model when --asr-backend=whisper")
    ap.add_argument("--asr-device", default="auto", choices=["auto", "cuda", "cpu"])
    ap.add_argument("--whisper-device", default=None, choices=["auto", "cuda", "cpu"], help="Deprecated alias for --asr-device")
    ap.add_argument("--audio-format", default="flac", choices=["flac", "wav"])
    ap.add_argument("--min-dur", type=float, default=1.8)
    ap.add_argument("--max-dur", type=float, default=13.5)
    ap.add_argument("--min-avg-logprob", type=float, default=-0.38)
    ap.add_argument("--list-only", action="store_true", help="Only list discovered Russian poetry books and exit")
    ap.add_argument("--download-only", action="store_true", help="Only download/extract archives without ASR slicing")
    args = ap.parse_args()

    explicit = [x.strip() for x in args.identifiers.split(",") if x.strip()] if args.identifiers.strip() else None
    prepare_librivox_poetry(
        Path(args.cache_dir),
        discover=not args.no_discover,
        refresh_catalog=args.refresh_catalog,
        explicit_identifiers=explicit,
        delay_s=args.delay,
        streams=args.streams,
        max_books=args.max_books,
        max_hours=args.max_hours,
        asr_backend=args.asr_backend,
        gigaam_model=args.gigaam_model,
        gigaam_batch_size=args.gigaam_batch_size,
        whisper_model=args.whisper_model,
        asr_device=args.asr_device,
        whisper_device=args.whisper_device,
        audio_format=args.audio_format,
        min_dur=args.min_dur,
        max_dur=args.max_dur,
        min_avg_logprob=args.min_avg_logprob,
        list_only=args.list_only,
        download_only=args.download_only,
    )


if __name__ == "__main__":
    main()
