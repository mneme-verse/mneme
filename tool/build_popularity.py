#!/usr/bin/env python3
"""Offline Wikimedia pageview_complete dump popularity pipeline for Mneme.

Downloads monthly Wikimedia Foundation ``pageview_complete`` dumps (CC0 1.0),
streams them without loading full dumps into memory, matches human pageviews
against Mneme authors and poems, writes JSON snapshots to
``tool/popularity/<lang>.json``, and can optionally populate ``popularity``
columns directly in an existing corpus SQLite database.

Uses only the Python 3 standard library.
"""

from __future__ import annotations

import argparse
import bz2
import concurrent.futures
import gzip
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Callable, Iterable, TextIO

USER_AGENT = "mneme-corpus-builder/1.0 (https://github.com/mneme-verse/mneme)"
PROVENANCE = "Wikimedia Foundation pageview_complete monthly dumps (CC0 1.0)"
SUPPORTED_LANGUAGES = ("cs", "de", "en", "hu", "no", "pt", "ru", "sl")
VALID_ACCESS_METHODS = frozenset({"desktop", "mobile-web", "mobile-app"})
VALID_ACCESS_METHODS_BYTES = frozenset(m.encode("ascii") for m in VALID_ACCESS_METHODS)

_SKIP_NAMESPACE_PREFIXES = frozenset(
    {
        "special",
        "talk",
        "user",
        "user talk",
        "file",
        "file talk",
        "template",
        "template talk",
        "category",
        "category talk",
        "help",
        "help talk",
        "mediawiki",
        "mediawiki talk",
        "portal",
        "portal talk",
        "module",
        "module talk",
        "index",
        "index talk",
        "page",
        "page talk",
        "wikipedia",
        "wikipedia talk",
        "wikisource",
        "wikisource talk",
        "draft",
        "draft talk",
        "project",
        "project talk",
        # Russian
        "служебная",
        "обсуждение",
        "участник",
        "обсуждение участника",
        "файл",
        "обсуждение файла",
        "шаблон",
        "обсуждение шаблона",
        "категория",
        "обсуждение категории",
        "справка",
        "википедия",
        "обсуждение википедии",
        "витека",
        "викитека",
        "обсуждение викитеки",
        "страница",
        "индекс",
        "портал",
        "модуль",
        # German
        "spezial",
        "diskussion",
        "benutzer",
        "datei",
        "vorlage",
        "kategorie",
        "hilfe",
        "seite",
        # Czech / Slovak / Slovenian
        "speciální",
        "diskuse",
        "wikipedista",
        "soubor",
        "šablona",
        "kategorie",
        "nápověda",
        "stránka",
        "posebno",
        "pogovor",
        "uporabnik",
        "slika",
        "predloga",
        "kategorija",
        "stran",
        # Hungarian
        "speciális",
        "vita",
        "szerkesztő",
        "fájl",
        "sablon",
        "kategória",
        "segítség",
        "oldal",
        # Norwegian
        "spesial",
        "bruker",
        "fil",
        "mal",
        "kategori",
        "hjelp",
        "side",
        # Portuguese
        "especial",
        "discussão",
        "usuário",
        "utilizador",
        "ficheiro",
        "arquivo",
        "predefinição",
        "categoria",
        "ajuda",
        "página",
        "wikipédia",
        "wikisource",
    }
)

_AUTHOR_NAMESPACE_PREFIXES = frozenset(
    {
        "author",
        "автор",
        "autor",
        "forfatter",
        "szerző",
        "avtor",
        "verfasser",
    }
)

_LITERARY_DISAMBIGUATORS_BY_LANG: dict[str, tuple[str, ...]] = {
    "ru": ("стихотворение", "поэма", "баллада", "роман в стихах", "сонет", "ода", "элегия"),
    "en": ("poem", "sonnet", "ballad", "ode", "elegy"),
    "de": ("gedicht", "ballade", "sonett", "ode", "elegie"),
    "cs": ("báseň", "balada", "sonet", "óda"),
    "hu": ("vers", "költemény", "ballada", "szonett", "óda"),
    "no": ("dikt", "ballade", "sonett", "ode"),
    "pt": ("poema", "soneto", "balada", "ode", "elegia"),
    "sl": ("pesem", "balada", "sonet", "oda"),
}


def _has_literary_marker(qual: str, lang: str) -> bool:
    markers = _LITERARY_DISAMBIGUATORS_BY_LANG.get(lang, ())
    if not markers:
        return False
    words = set(qual.split(" "))
    padded = f" {qual} "
    for marker in markers:
        if " " in marker:
            if f" {marker} " in padded:
                return True
        elif marker in words:
            return True
    return False

AUTHOR_POEM_COUNT_HALF_SATURATION = 60

_POET_DISAMBIGUATORS_BY_LANG: dict[str, tuple[str, ...]] = {
    "ru": ("поэт", "поэтесса"),
    "en": ("poet",),
    "de": ("dichter", "dichterin", "lyriker", "lyrikerin"),
    "cs": ("básník", "básnířka"),
    "hu": ("költő",),
    "no": ("dikter", "lyriker"),
    "pt": ("poeta", "poetisa"),
    "sl": ("pesnik", "pesnica"),
}

_ROMAN_NUMERAL_TOKENS = frozenset(
    {"i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x"}
)
_QUAL_TOKEN_SPLIT_RE = re.compile(r"[\s,;:/-]+", re.UNICODE)


def _has_poet_marker(qual: str, lang: str) -> bool:
    markers = _POET_DISAMBIGUATORS_BY_LANG.get(lang, ())
    if not markers:
        return False
    tokens = {tok for tok in _QUAL_TOKEN_SPLIT_RE.split(qual) if tok}
    return any(marker in tokens for marker in markers)


def _damp_author_bio_views(raw_views: int, poem_count: int) -> int:
    if raw_views <= 0 or poem_count <= 0:
        return 0
    n2 = poem_count * poem_count
    k2 = AUTHOR_POEM_COUNT_HALF_SATURATION * AUTHOR_POEM_COUNT_HALF_SATURATION
    return max(1, round(raw_views * (n2 / (n2 + k2))))


_EDGE_PUNCT_RE = re.compile(r"^[\s\W_]+|[\s\W_]+$", re.UNICODE)
_WHITESPACE_RE = re.compile(r"\s+", re.UNICODE)


def target_wikis_for_language(lang: str) -> dict[str, set[str]]:
    """Returns mapping of project kind ('wikipedia'/'wikisource') to wiki codes."""
    if lang == "no":
        return {
            "wikipedia": {"no.wikipedia", "nb.wikipedia", "nn.wikipedia"},
            "wikisource": {"no.wikisource", "nb.wikisource", "nn.wikisource"},
        }
    return {
        "wikipedia": {f"{lang}.wikipedia"},
        "wikisource": {f"{lang}.wikisource"},
    }


def all_target_wikis(languages: Iterable[str]) -> set[str]:
    """Returns the flat set of Wikimedia wiki codes for [languages]."""
    wikis: set[str] = set()
    for lang in languages:
        for group in target_wikis_for_language(lang).values():
            wikis.update(group)
    return wikis


def dump_url_for_month(year: int, month: int) -> str:
    """Builds the canonical Wikimedia monthly pageview_complete user dump URL."""
    return (
        "https://dumps.wikimedia.org/other/pageview_complete/monthly/"
        f"{year:04d}/{year:04d}-{month:02d}/"
        f"pageviews-{year:04d}{month:02d}-user.bz2"
    )


def parse_month_spec(spec: str) -> tuple[int, int]:
    """Parses a YYYY-MM string into (year, month)."""
    match = re.fullmatch(r"(\d{4})-(\d{2})", spec.strip())
    if not match:
        raise ValueError(f"Invalid month format '{spec}' (expected YYYY-MM)")
    year, month = int(match.group(1)), int(match.group(2))
    if not 1 <= month <= 12:
        raise ValueError(f"Month out of range in '{spec}'")
    return year, month


def _format_bytes(num_bytes: int) -> str:
    value = float(num_bytes)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024.0 or unit == "TB":
            if unit in ("GB", "TB"):
                return f"{value:.2f} {unit}"
            if unit == "MB":
                return f"{value:.1f} {unit}"
            return f"{value:.0f} {unit}"
        value /= 1024.0
    return f"{num_bytes} B"


def _format_duration(seconds: float) -> str:
    secs = max(0, int(round(seconds)))
    hours, rem = divmod(secs, 3600)
    minutes, sec = divmod(rem, 60)
    if hours:
        return f"{hours}h{minutes:02d}m{sec:02d}s"
    if minutes:
        return f"{minutes}m{sec:02d}s"
    return f"{sec}s"


class _ProgressReporter:
    """Renders live TTY progress bars or periodic CI-friendly log lines to stderr."""

    def __init__(
        self,
        label: str,
        *,
        total: int | None = None,
        unit: str = "bytes",
        stream: TextIO | None = None,
        tty_interval: float = 0.25,
        log_interval: float = 10.0,
    ) -> None:
        self.label = label
        self.total = total if total and total > 0 else None
        self.unit = unit
        self.stream = sys.stderr if stream is None else stream
        self.is_tty = bool(getattr(self.stream, "isatty", lambda: False)())
        self.interval = tty_interval if self.is_tty else log_interval
        self.started = time.monotonic()
        self.last_emit = self.started
        self.current = 0

    def update(self, current: int, *, extra: str = "", force: bool = False) -> None:
        self.current = current
        now = time.monotonic()
        if not force and (now - self.last_emit) < self.interval:
            return
        self.last_emit = now
        self._emit(extra=extra, done=False)

    def finish(self, current: int | None = None, *, extra: str = "") -> None:
        if current is not None:
            self.current = current
        self._emit(extra=extra, done=True)

    def _fmt_val(self, val: int) -> str:
        return _format_bytes(val) if self.unit == "bytes" else f"{val:,}"

    def _emit(self, *, extra: str, done: bool) -> None:
        elapsed = max(0.001, time.monotonic() - self.started)
        rate = self.current / elapsed
        rate_str = (
            f"{_format_bytes(int(rate))}/s" if self.unit == "bytes" else f"{rate:,.0f}/s"
        )
        suffix = f" | {extra}" if extra else ""
        if self.total is not None:
            clamped = min(self.current, self.total)
            frac = min(1.0, max(0.0, clamped / self.total))
            pct = frac * 100.0
            bar_w = 20
            filled = int(round(frac * bar_w))
            bar = "█" * filled + "░" * (bar_w - filled)
            if done:
                eta = f"done in {_format_duration(elapsed)}"
            elif rate > 1.0:
                eta = f"ETA {_format_duration((self.total - clamped) / rate)}"
            else:
                eta = "ETA --"
            line = (
                f"{self.label} [{bar}] {pct:5.1f}% "
                f"{self._fmt_val(clamped)}/{self._fmt_val(self.total)} "
                f"| {rate_str} | {eta}{suffix}"
            )
        else:
            status = (
                f"done in {_format_duration(elapsed)}"
                if done
                else f"elapsed {_format_duration(elapsed)}"
            )
            line = f"{self.label} {self._fmt_val(self.current)} | {rate_str} | {status}{suffix}"
        if self.is_tty:
            end = "\n" if done else ""
            self.stream.write(f"\r{line:<110}{end}")
        else:
            self.stream.write(f"{line}\n")
        self.stream.flush()


def _response_content_length(response: object) -> int | None:
    headers = getattr(response, "headers", None)
    if headers is None:
        return None
    raw = headers.get("Content-Length")
    if raw is None:
        return None
    try:
        val = int(raw)
    except (TypeError, ValueError):
        return None
    return val if val > 0 else None


def download_monthly_dumps(
    months: list[tuple[int, int]],
    dumps_dir: Path,
    *,
    user_agent: str = USER_AGENT,
    sleep_fn: Callable[[float], None] = time.sleep,
    opener: Callable[..., object] = urllib.request.urlopen,
    max_retries: int = 5,
) -> list[Path]:
    """Sequentially downloads missing monthly pageview_complete dumps.

    Uses a single connection stream, writes atomically via ``.part``, caches
    already-downloaded files, and respects HTTP 429/503 ``Retry-After``.
    """
    dumps_dir.mkdir(parents=True, exist_ok=True)
    result_paths: list[Path] = []

    for year, month in months:
        filename = f"pageviews-{year:04d}{month:02d}-user.bz2"
        dest = dumps_dir / filename
        if dest.is_file() and dest.stat().st_size > 0:
            result_paths.append(dest)
            continue

        url = dump_url_for_month(year, month)
        part = dumps_dir / f"{filename}.part"
        attempt = 0
        while True:
            req = urllib.request.Request(url, headers={"User-Agent": user_agent})
            try:
                with opener(req, timeout=120) as response:  # type: ignore[attr-defined]
                    total = _response_content_length(response)
                    progress = _ProgressReporter(f"Downloading {filename}", total=total)
                    downloaded = 0
                    with part.open("wb") as out:
                        while True:
                            chunk = response.read(1024 * 1024)
                            if not chunk:
                                break
                            out.write(chunk)
                            downloaded += len(chunk)
                            progress.update(downloaded)
                    progress.finish(downloaded)
                part.replace(dest)
                result_paths.append(dest)
                break
            except urllib.error.HTTPError as exc:
                if part.exists():
                    part.unlink()
                if exc.code in (429, 503) and attempt < max_retries:
                    retry_after = exc.headers.get("Retry-After") if exc.headers else None
                    try:
                        delay = max(float(retry_after), 5.0) if retry_after else 5.0 * (2**attempt)
                    except ValueError:
                        delay = 5.0 * (2**attempt)
                    sleep_fn(delay)
                    attempt += 1
                    continue
                raise
            except OSError:
                if part.exists():
                    part.unlink()
                if attempt < max_retries:
                    sleep_fn(5.0 * (2**attempt))
                    attempt += 1
                    continue
                raise

    return result_paths


def _split_namespace(title: str) -> tuple[str | None, str]:
    if ":" not in title:
        return None, title
    prefix, rest = title.split(":", 1)
    if not rest:
        return None, title
    return prefix.strip().lower(), rest.strip()


def normalize_title(text: str) -> str:
    """Normalizes titles for matching: NFC, lowercase, ё→е, stripped edge punct."""
    nfc = unicodedata.normalize("NFC", text)
    folded = nfc.replace("_", " ").replace("ё", "е").replace("Ё", "е").lower()
    folded = _WHITESPACE_RE.sub(" ", folded).strip()
    stripped = _EDGE_PUNCT_RE.sub("", folded)
    return stripped or folded


def parse_pageview_line(
    line: str,
    target_wikis: set[str],
) -> tuple[str, str, int] | None:
    """Parses one 6-column or 5-column row from a pageview_complete dump.

    Returns ``(wiki_code, decoded_title, total_views)`` or ``None`` if the line
    is irrelevant, malformed, or belongs to a filtered non-content namespace.
    """
    stripped = line.strip()
    if not stripped:
        return None
    parts = stripped.split(" ")
    # 6 cols: wiki title page_id access total hourly
    # 5 cols: wiki title access total hourly
    if len(parts) == 6:
        wiki, raw_title, _page_id, access, total_str, _hourly = parts
    elif len(parts) == 5:
        wiki, raw_title, access, total_str, _hourly = parts
    else:
        return None

    wiki = wiki.lower()
    if wiki not in target_wikis:
        return None
    if access not in VALID_ACCESS_METHODS:
        return None

    try:
        views = int(total_str)
    except ValueError:
        return None
    if views <= 0:
        return None

    decoded_title = urllib.parse.unquote(raw_title).replace("_", " ").strip()
    if not decoded_title or decoded_title == "-":
        return None

    ns, _rest = _split_namespace(decoded_title)
    if ns is not None and ns in _SKIP_NAMESPACE_PREFIXES:
        return None

    return wiki, decoded_title, views


def _fast_normalize(text: str) -> str:
    if text.isascii():
        s = text.strip()
        if (
            s
            and "  " not in s
            and "_" not in s
            and "\t" not in s
            and "\n" not in s
            and "\r" not in s
            and s[0].isalnum()
            and s[-1].isalnum()
        ):
            return s.lower()
    return normalize_title(text)


def _title_matches_allowed(title: str, allowed_norm_bases: set[str]) -> bool:
    if ":" in title:
        ns, rest = _split_namespace(title)
        if ns in _AUTHOR_NAMESPACE_PREFIXES:
            return _fast_normalize(rest) in allowed_norm_bases
    if _fast_normalize(title) in allowed_norm_bases:
        return True
    if title.endswith(")"):
        paren_idx = title.rfind("(")
        if paren_idx > 0:
            qual = title[paren_idx + 1 : -1]
            if (
                "(" not in qual
                and ")" not in qual
                and _fast_normalize(title[:paren_idx]) in allowed_norm_bases
            ):
                return True
    return False


def _stream_dump_lines(
    path: Path,
    target_wikis: set[str] | None = None,
) -> Iterable[bytes]:
    suffix = path.suffix.lower()
    if suffix == ".bz2":
        tool = shutil.which("lbzip2") or shutil.which("bzip2")
        if tool:
            grep_tool = shutil.which("grep")
            use_grep = (
                bool(target_wikis)
                and grep_tool is not None
                and path.stat().st_size >= 1024 * 1024
            )
            decomp_proc = subprocess.Popen(
                [tool, "-dc", str(path)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                bufsize=1024 * 1024,
            )
            assert decomp_proc.stdout is not None
            if use_grep:
                assert grep_tool is not None and target_wikis
                wiki_alt = "|".join(re.escape(w.lower()) for w in sorted(target_wikis))
                pattern = f"^({wiki_alt}) "
                grep_proc = subprocess.Popen(
                    [grep_tool, "-E", pattern],
                    stdin=decomp_proc.stdout,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    env={"LC_ALL": "C"},
                    bufsize=1024 * 1024,
                )
                decomp_proc.stdout.close()
                assert grep_proc.stdout is not None
                try:
                    yield from grep_proc.stdout
                finally:
                    grep_proc.stdout.close()
                    grep_err = grep_proc.stderr.read() if grep_proc.stderr is not None else b""
                    if grep_proc.stderr is not None:
                        grep_proc.stderr.close()
                    grep_rc = grep_proc.wait()
                    decomp_err = (
                        decomp_proc.stderr.read() if decomp_proc.stderr is not None else b""
                    )
                    if decomp_proc.stderr is not None:
                        decomp_proc.stderr.close()
                    decomp_rc = decomp_proc.wait()
                    if grep_rc >= 2:
                        raise RuntimeError(
                            f"{grep_tool} failed on {path} (exit {grep_rc}): "
                            f"{grep_err.decode('utf-8', errors='replace').strip()}"
                        )
                    if decomp_rc != 0:
                        raise RuntimeError(
                            f"{tool} failed on {path} (exit {decomp_rc}): "
                            f"{decomp_err.decode('utf-8', errors='replace').strip()}"
                        )
                return

            try:
                yield from decomp_proc.stdout
            finally:
                decomp_proc.stdout.close()
                err = decomp_proc.stderr.read() if decomp_proc.stderr is not None else b""
                if decomp_proc.stderr is not None:
                    decomp_proc.stderr.close()
                rc = decomp_proc.wait()
                if rc != 0:
                    raise RuntimeError(
                        f"{tool} failed on {path} (exit {rc}): "
                        f"{err.decode('utf-8', errors='replace').strip()}"
                    )
            return
        with bz2.open(path, "rb") as handle:
            yield from handle
        return
    if suffix == ".gz":
        with gzip.open(path, "rb") as handle:
            yield from handle
        return
    with path.open("rb") as handle:
        yield from handle


def _resolve_dump_targets(
    wiki_str: str,
    raw_title_b: bytes,
    allowed_norm_bases: set[str] | None,
) -> tuple[str, ...]:
    raw_title_str = raw_title_b.decode("utf-8", errors="replace")
    if "%" in raw_title_str:
        raw_title_str = urllib.parse.unquote(raw_title_str)
    title = raw_title_str.replace("_", " ").strip()
    if not title or title == "-":
        return ()

    ns, _rest = _split_namespace(title)
    if ns is not None and ns in _SKIP_NAMESPACE_PREFIXES:
        return ()

    targets: list[str] = []
    if allowed_norm_bases is None or _title_matches_allowed(title, allowed_norm_bases):
        targets.append(title)
    if wiki_str.endswith(".wikisource") and "/" in title:
        parent = title.split("/", 1)[0].strip()
        if parent:
            p_ns, p_rest = _split_namespace(parent)
            # Only roll up author pages or parenthesized work pages (e.g. Title (Author)).
            if (p_ns in _AUTHOR_NAMESPACE_PREFIXES and p_rest) or (
                p_ns is None and parent.endswith(")")
            ):
                if allowed_norm_bases is None or _title_matches_allowed(
                    parent, allowed_norm_bases
                ):
                    targets.append(parent)
    return tuple(targets)


def find_rust_aggregator(explicit: Path | None = None) -> Path | None:
    """Returns path to the compiled `pageview_aggregator` binary if available."""
    if explicit is not None:
        return explicit if explicit.is_file() and os.access(explicit, os.X_OK) else None
    exe_name = "pageview_aggregator.exe" if sys.platform == "win32" else "pageview_aggregator"
    candidate = (
        Path(__file__).resolve().parent
        / "wikisource_extractor"
        / "target"
        / "release"
        / exe_name
    )
    if candidate.is_file() and os.access(candidate, os.X_OK):
        return candidate
    return None


def _merge_views(
    dst: dict[str, dict[str, int]],
    src: dict[str, dict[str, int]],
) -> None:
    for wiki, titles in src.items():
        bucket = dst.setdefault(wiki, {})
        for title, count in titles.items():
            bucket[title] = bucket.get(title, 0) + count


def _aggregate_lines_python(
    lines: Iterable[bytes],
    target_wikis: set[str],
    allowed_norm_bases: set[str] | None,
    views_by_wiki: dict[str, dict[str, int]],
    *,
    label: str = "Aggregating",
    early_stop: bool = False,
) -> None:
    target_wikis_bytes = {w.lower().encode("ascii") for w in target_wikis}
    max_wiki_b = max(target_wikis_bytes) if (early_stop and target_wikis_bytes) else None
    valid_access_bytes = VALID_ACCESS_METHODS_BYTES
    prev_wiki_b: bytes | None = None
    prev_raw_title_b: bytes | None = None
    prev_wiki_str = ""
    prev_targets: tuple[str, ...] = ()
    progress = _ProgressReporter(label, unit="lines")
    lines_seen = 0
    matched_hits = 0

    for raw_line in lines:
        lines_seen += 1
        if (lines_seen & 0x3FFFF) == 0:
            progress.update(lines_seen, extra=f"{matched_hits:,} matched")
        parts = raw_line.rstrip(b"\r\n").split(b" ")
        n_parts = len(parts)
        if n_parts != 6 and n_parts != 5:
            continue
        wiki_b = parts[0].lower()
        if max_wiki_b is not None and wiki_b > max_wiki_b:
            break
        if wiki_b not in target_wikis_bytes:
            continue
        if parts[-3] not in valid_access_bytes:
            continue
        raw_title_b = parts[1]
        if wiki_b != prev_wiki_b or raw_title_b != prev_raw_title_b:
            prev_wiki_b = wiki_b
            prev_raw_title_b = raw_title_b
            prev_wiki_str = wiki_b.decode("ascii")
            prev_targets = _resolve_dump_targets(
                prev_wiki_str, raw_title_b, allowed_norm_bases
            )
        if not prev_targets:
            continue
        try:
            views = int(parts[-2])
        except ValueError:
            continue
        if views <= 0:
            continue
        matched_hits += 1
        bucket = views_by_wiki.get(prev_wiki_str)
        if bucket is None:
            bucket = {}
            views_by_wiki[prev_wiki_str] = bucket
        for target in prev_targets:
            bucket[target] = bucket.get(target, 0) + views

    progress.finish(lines_seen, extra=f"{matched_hits:,} matched")


def _write_allowed_bases_file(path: Path, allowed_norm_bases: set[str]) -> None:
    path.write_text("\n".join(sorted(allowed_norm_bases)) + "\n", encoding="utf-8")


def aggregate_dump_files_rust(
    paths: Iterable[Path],
    target_wikis: set[str],
    *,
    allowed_norm_bases: set[str] | None,
    binary_path: Path,
) -> dict[str, dict[str, int]]:
    """Delegates dump aggregation to the parallel Rust `pageview_aggregator` binary."""
    path_list = list(paths)
    if not path_list:
        return {}
    with tempfile.TemporaryDirectory(prefix="mneme-pv-") as tmp:
        tmp_dir = Path(tmp)
        output_json = tmp_dir / "views.json"
        cmd = [str(binary_path)]
        for wiki in sorted(target_wikis):
            cmd.extend(["--wiki", wiki])
        if allowed_norm_bases is not None:
            allowed_file = tmp_dir / "allowed.txt"
            _write_allowed_bases_file(allowed_file, allowed_norm_bases)
            cmd.extend(["--allowed-bases-file", str(allowed_file)])
        cmd.extend(["--output", str(output_json)])
        cmd.extend(str(p) for p in path_list)
        proc = subprocess.run(cmd, check=False)
        if proc.returncode != 0:
            raise RuntimeError(
                f"{binary_path.name} failed with exit code {proc.returncode}"
            )
        raw = json.loads(output_json.read_text(encoding="utf-8"))
        return {
            str(wiki): {str(title): int(views) for title, views in titles.items()}
            for wiki, titles in raw.items()
        }


def aggregate_dump_files(
    paths: Iterable[Path],
    target_wikis: set[str],
    *,
    allowed_norm_bases: set[str] | None = None,
    rust_aggregator: Path | None = None,
) -> dict[str, dict[str, int]]:
    """Streams dump files and aggregates total human views by wiki and title.

    When ``rust_aggregator`` points to an executable ``pageview_aggregator`` binary,
    aggregation runs in parallel Rust with a live progress bar. Otherwise, falls
    back to the pure-Python streaming implementation.
    """
    path_list = list(paths)
    if rust_aggregator is not None and rust_aggregator.is_file():
        return aggregate_dump_files_rust(
            path_list,
            target_wikis,
            allowed_norm_bases=allowed_norm_bases,
            binary_path=rust_aggregator,
        )

    views_by_wiki: dict[str, dict[str, int]] = {}
    for dump_path in path_list:
        _aggregate_lines_python(
            _stream_dump_lines(dump_path, target_wikis),
            target_wikis,
            allowed_norm_bases,
            views_by_wiki,
            label=f"Aggregating {dump_path.name}",
        )
    return views_by_wiki


def stream_and_aggregate_monthly_dumps(
    months: list[tuple[int, int]],
    dumps_dir: Path,
    target_wikis: set[str],
    *,
    allowed_norm_bases: set[str] | None = None,
    rust_aggregator: Path | None = None,
    filter_dump_dir: Path | None = None,
    user_agent: str = USER_AGENT,
    sleep_fn: Callable[[float], None] = time.sleep,
    opener: Callable[..., object] = urllib.request.urlopen,
    max_retries: int = 5,
) -> dict[str, dict[str, int]]:
    """Streams monthly `.bz2` dumps directly into decompressor + aggregator.

    Reuses already-cached `.bz2` files in ``dumps_dir`` when present, otherwise
    never saves the multi-GB compressed archive to disk.
    When ``filter_dump_dir`` is set, emits compact per-language ``<lang>.txt.gz``
    filtered dumps in a single streaming pass using the Rust aggregator.
    """
    decomp_tool = shutil.which("lbzip2") or shutil.which("bzip2")
    if not decomp_tool:
        raise RuntimeError(
            "Neither lbzip2 nor bzip2 found on PATH; required for --stream-dumps."
        )
    if filter_dump_dir is not None and (
        rust_aggregator is None or not rust_aggregator.is_file()
    ):
        raise RuntimeError(
            "--cache-filtered-dumps-dir requires compiled pageview_aggregator binary."
        )

    views_by_wiki: dict[str, dict[str, int]] = {}
    for year, month in months:
        filename = f"pageviews-{year:04d}{month:02d}-user.bz2"
        cached = dumps_dir / filename
        if filter_dump_dir is None and cached.is_file() and cached.stat().st_size > 0:
            print(f"Using cached dump {cached}...", file=sys.stderr)
            month_views = aggregate_dump_files(
                [cached],
                target_wikis,
                allowed_norm_bases=allowed_norm_bases,
                rust_aggregator=rust_aggregator,
            )
            _merge_views(views_by_wiki, month_views)
            continue

        url = dump_url_for_month(year, month)
        attempt = 0
        while True:
            req = urllib.request.Request(url, headers={"User-Agent": user_agent})
            try:
                month_views = _stream_one_bz2_url(
                    req,
                    filename=filename,
                    decomp_tool=decomp_tool,
                    target_wikis=target_wikis,
                    allowed_norm_bases=allowed_norm_bases,
                    rust_aggregator=rust_aggregator,
                    filter_dump_dir=filter_dump_dir,
                    opener=opener,
                )
                _merge_views(views_by_wiki, month_views)
                break
            except urllib.error.HTTPError as exc:
                if exc.code in (429, 503) and attempt < max_retries:
                    retry_after = exc.headers.get("Retry-After") if exc.headers else None
                    try:
                        delay = (
                            max(float(retry_after), 5.0)
                            if retry_after
                            else 5.0 * (2**attempt)
                        )
                    except ValueError:
                        delay = 5.0 * (2**attempt)
                    sleep_fn(delay)
                    attempt += 1
                    continue
                raise
            except (OSError, RuntimeError):
                if attempt < max_retries:
                    sleep_fn(5.0 * (2**attempt))
                    attempt += 1
                    continue
                raise

    return views_by_wiki


def _stream_one_bz2_url(
    req: urllib.request.Request,
    *,
    filename: str,
    decomp_tool: str,
    target_wikis: set[str],
    allowed_norm_bases: set[str] | None,
    rust_aggregator: Path | None,
    filter_dump_dir: Path | None = None,
    opener: Callable[..., object],
) -> dict[str, dict[str, int]]:
    import threading

    with opener(req, timeout=120) as response:  # type: ignore[attr-defined]
        total = _response_content_length(response)
        progress = _ProgressReporter(f"Streaming {filename}", total=total)
        decomp_proc = subprocess.Popen(
            [decomp_tool, "-dc"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=1024 * 1024,
        )
        assert decomp_proc.stdin is not None and decomp_proc.stdout is not None
        stop_feeding = threading.Event()
        feed_error: list[BaseException] = []

        def _feed_http() -> None:
            downloaded = 0
            try:
                assert decomp_proc.stdin is not None
                while not stop_feeding.is_set():
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    try:
                        decomp_proc.stdin.write(chunk)
                    except (BrokenPipeError, OSError):
                        break
                    downloaded += len(chunk)
                    progress.update(downloaded)
                progress.finish(downloaded)
            except BaseException as exc:  # noqa: BLE001
                if not stop_feeding.is_set():
                    feed_error.append(exc)
            finally:
                try:
                    if decomp_proc.stdin is not None:
                        decomp_proc.stdin.close()
                except OSError:
                    pass

        feeder = threading.Thread(target=_feed_http, daemon=True)
        feeder.start()

        month_views: dict[str, dict[str, int]] = {}
        agg_ok = False
        try:
            if rust_aggregator is not None and rust_aggregator.is_file():
                with tempfile.TemporaryDirectory(prefix="mneme-pv-stream-") as tmp:
                    tmp_dir = Path(tmp)
                    cmd = [str(rust_aggregator)]
                    for wiki in sorted(target_wikis):
                        cmd.extend(["--wiki", wiki])
                    cmd.append("--early-stop")
                    output_json = tmp_dir / "views.json"
                    if filter_dump_dir is not None:
                        filter_dump_dir.mkdir(parents=True, exist_ok=True)
                        cmd.extend(["--filter-dump-dir", str(filter_dump_dir)])
                    elif allowed_norm_bases is not None:
                        allowed_file = tmp_dir / "allowed.txt"
                        _write_allowed_bases_file(allowed_file, allowed_norm_bases)
                        cmd.extend(["--allowed-bases-file", str(allowed_file)])
                    if filter_dump_dir is None:
                        cmd.extend(["--output", str(output_json)])
                    cmd.extend(["--label", f"Parsing {filename}", "-"])
                    agg_proc = subprocess.Popen(cmd, stdin=decomp_proc.stdout)
                    decomp_proc.stdout.close()
                    agg_rc = agg_proc.wait()
                    if agg_rc != 0:
                        raise RuntimeError(
                            f"{rust_aggregator.name} failed on stream {filename} (exit {agg_rc})"
                        )
                    agg_ok = True
                    if filter_dump_dir is None:
                        raw = json.loads(output_json.read_text(encoding="utf-8"))
                        month_views = {
                            str(wiki): {str(title): int(views) for title, views in titles.items()}
                            for wiki, titles in raw.items()
                        }
            else:
                _aggregate_lines_python(
                    decomp_proc.stdout,
                    target_wikis,
                    allowed_norm_bases,
                    month_views,
                    label=f"Parsing {filename}",
                    early_stop=True,
                )
                agg_ok = True
                decomp_proc.stdout.close()
        finally:
            stop_feeding.set()
            if decomp_proc.poll() is None:
                decomp_proc.terminate()
            try:
                close_fn = getattr(response, "close", None)
                if callable(close_fn):
                    close_fn()
            except OSError:
                pass
            feeder.join(timeout=10)
            decomp_err = decomp_proc.stderr.read() if decomp_proc.stderr is not None else b""
            if decomp_proc.stderr is not None:
                decomp_proc.stderr.close()
            decomp_rc = decomp_proc.wait()

        if feed_error:
            raise feed_error[0]
        if not agg_ok and decomp_rc != 0:
            raise RuntimeError(
                f"{decomp_tool} failed on stream {filename} (exit {decomp_rc}): "
                f"{decomp_err.decode('utf-8', errors='replace').strip()}"
            )
        return month_views


def _author_name_variants(name: str) -> set[str]:
    variants: set[str] = set()
    cleaned = _WHITESPACE_RE.sub(" ", name).strip()
    if not cleaned:
        return variants
    norm_full = normalize_title(cleaned)
    if norm_full:
        variants.add(norm_full)
    tokens = cleaned.split(" ")
    if len(tokens) >= 2:
        last = tokens[-1]
        first_rest = " ".join(tokens[:-1])
        variants.add(normalize_title(f"{last}, {first_rest}"))
    return {v for v in variants if v}


def _author_surname_hint(raw_author: str) -> str | None:
    cleaned = _WHITESPACE_RE.sub(" ", raw_author).strip()
    if not cleaned:
        return None
    tokens = cleaned.split(" ")
    surname = normalize_title(tokens[-1])
    if not surname or len(surname) < 2 or surname in _ROMAN_NUMERAL_TOKENS:
        return None
    return surname


def _author_match_hints(raw_author: str) -> list[str]:
    hints: list[str] = []
    surname = _author_surname_hint(raw_author)
    if surname:
        hints.append(surname)
    full_norm = normalize_title(raw_author)
    if full_norm and full_norm not in hints:
        hints.append(full_norm)
    return hints


def _author_surnames(author_names: str) -> list[str]:
    surnames: list[str] = []
    for raw_author in author_names.split(","):
        surname = _author_surname_hint(raw_author)
        if surname and surname not in surnames:
            surnames.append(surname)
    return surnames


def _extract_first_line(body: str) -> str | None:
    for line in body.splitlines():
        stripped = line.strip()
        if stripped:
            # Skip marker lines like "* * *"
            norm = normalize_title(stripped)
            if norm and any(ch.isalpha() for ch in norm):
                return stripped
    return None


def _poem_candidates(
    title: str,
    alt_titles: str | None,
    body: str,
    first_line: str | None = None,
) -> list[str]:
    candidates: list[str] = []
    seen: set[str] = set()

    def add(raw: str | None) -> None:
        if not raw:
            return
        norm = normalize_title(raw)
        if not norm or norm in seen:
            return
        seen.add(norm)
        candidates.append(norm)

    add(title)
    if "|" in title:
        for seg in title.split("|"):
            if len(normalize_title(seg)) >= 4:
                add(seg)
    if " / " in title:
        left = title.split(" / ", 1)[0]
        if len(normalize_title(left)) >= 4:
            add(left)
    if alt_titles:
        for alt in re.split(r"[|;\n]+", alt_titles):
            add(alt)
    extracted_first = _extract_first_line(body) or (
        _extract_first_line(first_line) if first_line else None
    )
    if len(normalize_title(title)) < 4:
        add(extracted_first)
    else:
        # Also allow matching untitled-style or subtitle variants via first line.
        if extracted_first and len(normalize_title(extracted_first)) >= 8:
            add(extracted_first)
    return candidates


def collect_allowed_norm_bases(db_paths: Iterable[Path]) -> set[str]:
    """Collects normalized author variants and poem title candidates from SQLite DBs."""
    allowed: set[str] = set()
    for db_path in db_paths:
        if not db_path.is_file():
            continue
        conn = sqlite3.connect(str(db_path))
        try:
            for (name,) in conn.execute("SELECT name FROM authors"):
                allowed.update(_author_name_variants(name))
            poem_cols = {
                row[1] for row in conn.execute("PRAGMA table_info(poems)").fetchall()
            }
            if "first_line" in poem_cols:
                rows = conn.execute(
                    "SELECT title, alt_titles, body, first_line FROM poems"
                )
            else:
                rows = (
                    (title, alt_titles, body, None)
                    for title, alt_titles, body in conn.execute(
                        "SELECT title, alt_titles, body FROM poems"
                    )
                )
            for title, alt_titles, body, first_line in rows:
                allowed.update(_poem_candidates(title, alt_titles, body, first_line))
        finally:
            conn.close()
    return allowed


def _build_norm_index(
    views_by_wiki: dict[str, dict[str, int]],
    wikis: set[str],
    *,
    author_namespace_only: bool = False,
) -> dict[str, int]:
    index: dict[str, int] = {}
    for wiki in wikis:
        bucket = views_by_wiki.get(wiki)
        if not bucket:
            continue
        for title, views in bucket.items():
            ns, rest = _split_namespace(title)
            if author_namespace_only:
                if ns not in _AUTHOR_NAMESPACE_PREFIXES:
                    continue
                key = normalize_title(rest)
            else:
                if ns in _AUTHOR_NAMESPACE_PREFIXES:
                    continue
                key = normalize_title(title)
            if not key:
                continue
            index[key] = index.get(key, 0) + views
    return index


def _build_disambiguated_index(
    views_by_wiki: dict[str, dict[str, int]],
    wikis: set[str],
) -> dict[str, list[tuple[str, int]]]:
    """Indexes titles of form ``Base (Qualifier)`` by normalized base title."""
    index: dict[str, list[tuple[str, int]]] = {}
    for wiki in wikis:
        bucket = views_by_wiki.get(wiki)
        if not bucket:
            continue
        for title, views in bucket.items():
            ns, _rest = _split_namespace(title)
            if ns in _AUTHOR_NAMESPACE_PREFIXES:
                continue
            match = re.fullmatch(r"(.+?)\s*\(([^()]+)\)\s*", title)
            if not match:
                continue
            base = normalize_title(match.group(1))
            qual = normalize_title(match.group(2))
            if base and qual:
                index.setdefault(base, []).append((qual, views))
    return index


def match_corpus_popularity(
    db_path: Path,
    views_by_wiki: dict[str, dict[str, int]],
    lang: str,
) -> dict[str, dict[str, int]]:
    """Matches aggregated Wikimedia views against authors and poems in [db_path]."""
    wikis = target_wikis_for_language(lang)
    wp_wikis = wikis["wikipedia"]
    ws_wikis = wikis["wikisource"]

    wp_exact = _build_norm_index(views_by_wiki, wp_wikis)
    wp_disambig = _build_disambiguated_index(views_by_wiki, wp_wikis)
    ws_exact = _build_norm_index(views_by_wiki, ws_wikis)
    ws_authors = _build_norm_index(
        views_by_wiki,
        ws_wikis,
        author_namespace_only=True,
    )
    all_disambig = _build_disambiguated_index(views_by_wiki, wp_wikis | ws_wikis)

    conn = sqlite3.connect(str(db_path))
    try:
        author_cols = {
            row[1] for row in conn.execute("PRAGMA table_info(authors)").fetchall()
        }
        if "poem_count" in author_cols:
            authors_rows = conn.execute(
                "SELECT name, poem_count FROM authors"
            ).fetchall()
        else:
            authors_rows = [
                (name, 0) for (name,) in conn.execute("SELECT name FROM authors").fetchall()
            ]
        poem_cols = {
            row[1] for row in conn.execute("PRAGMA table_info(poems)").fetchall()
        }
        if "first_line" in poem_cols:
            poems_rows = conn.execute(
                "SELECT poem_key, title, alt_titles, author_names, body, first_line FROM poems"
            ).fetchall()
        else:
            poems_rows = [
                (poem_key, title, alt_titles, author_names, body, None)
                for poem_key, title, alt_titles, author_names, body in conn.execute(
                    "SELECT poem_key, title, alt_titles, author_names, body FROM poems"
                ).fetchall()
            ]
    finally:
        conn.close()

    counted_poems_by_author: dict[str, int] = {}
    for _poem_key, _title, _alt_titles, author_names, _body, _first_line in poems_rows:
        for raw_author in author_names.split(","):
            author_name = raw_author.strip()
            if author_name:
                counted_poems_by_author[author_name] = (
                    counted_poems_by_author.get(author_name, 0) + 1
                )

    # Pass 1: damped Wikipedia + Wikisource biography views.
    author_bio_scores: dict[str, int] = {}
    author_name_norms: set[str] = set()
    for name, poem_count in authors_rows:
        variants = _author_name_variants(name)
        author_name_norms.update(variants)
        wp_views = 0
        ws_views = 0
        for variant in variants:
            exact_v = wp_exact.get(variant, 0)
            poet_v = sum(
                views
                for qual, views in wp_disambig.get(variant, ())
                if _has_poet_marker(qual, lang)
            )
            wp_views += max(exact_v, poet_v)
            ws_views += ws_authors.get(variant, 0)
        effective_poem_count = (
            poem_count
            if (poem_count is not None and poem_count > 0)
            else counted_poems_by_author.get(name, 0)
        )
        bio_score = _damp_author_bio_views(wp_views + ws_views, effective_poem_count)
        if bio_score > 0:
            author_bio_scores[name] = bio_score

    def best_author_score(author_names: str) -> int:
        scores = [
            author_bio_scores.get(a.strip(), 0)
            for a in author_names.split(",")
            if a.strip()
        ]
        return max(scores) if scores else 0

    # Precompute normalized candidate titles to detect collisions across poems.
    poem_records: list[tuple[str, list[str], list[tuple[str, list[str]]], list[str]]] = []
    exact_owners: dict[str, list[tuple[str, int]]] = {}
    for poem_key, title, alt_titles, author_names, body, first_line in poems_rows:
        cands = _poem_candidates(title, alt_titles, body, first_line)
        per_author_hints = [
            (a.strip(), _author_match_hints(a))
            for a in author_names.split(",")
            if a.strip()
        ]
        author_hints: list[str] = []
        seen_hints: set[str] = set()
        for _a_name, hints in per_author_hints:
            for hint in hints:
                if hint not in seen_hints:
                    seen_hints.add(hint)
                    author_hints.append(hint)
        a_score = best_author_score(author_names)
        poem_records.append((poem_key, cands, per_author_hints, author_hints))
        for cand in cands:
            if len(cand) >= 4:
                exact_owners.setdefault(cand, []).append((poem_key, a_score))

    winning_exact_owner: dict[str, str] = {}
    for cand, owners in exact_owners.items():
        if len(owners) == 1:
            winning_exact_owner[cand] = owners[0][0]
        else:
            owners_sorted = sorted(owners, key=lambda item: (-item[1], item[0]))
            winning_exact_owner[cand] = owners_sorted[0][0]

    # Pass 2: poem scores + deduplicated author-attributed P1 views.
    poem_scores: dict[str, int] = {}
    author_p1_by_cand: dict[str, dict[str, int]] = {}
    for poem_key, cands, per_author_hints, author_hints in poem_records:
        total = 0
        best_p1 = 0
        best_p1_cand: str | None = None
        best_p1_per_author: dict[str, int] = {}
        for cand in cands:
            if len(cand) < 4:
                continue
            disambig_hits = all_disambig.get(cand, [])
            # Priority 1: author-disambiguated titles (Wikipedia + Wikisource).
            p1 = sum(
                views
                for qual, views in disambig_hits
                if any(hint == qual or hint in qual.split(" ") for hint in author_hints)
            )
            if p1 > best_p1:
                best_p1 = p1
                best_p1_cand = cand
                if len(per_author_hints) == 1:
                    best_p1_per_author = {per_author_hints[0][0]: p1}
                else:
                    per_author_scores: dict[str, int] = {}
                    for a_name, hints in per_author_hints:
                        a_p1 = sum(
                            views
                            for qual, views in disambig_hits
                            if any(
                                hint == qual or hint in qual.split(" ")
                                for hint in hints
                            )
                        )
                        if a_p1 > 0:
                            per_author_scores[a_name] = a_p1
                    best_p1_per_author = per_author_scores
            # Priority 2 & 3 only awarded to the winning exact owner to avoid
            # duplicate attribution across poems sharing a title.
            p2 = 0
            p3 = 0
            if winning_exact_owner.get(cand) == poem_key:
                # Priority 2: language-scoped whole-word literary disambiguator.
                p2 = sum(
                    views
                    for qual, views in disambig_hits
                    if not any(
                        hint == qual or hint in qual.split(" ") for hint in author_hints
                    )
                    and _has_literary_marker(qual, lang)
                )
                # Priority 3: Wikisource exact title only (no undisambiguated Wikipedia).
                if cand not in author_name_norms:
                    p3 = ws_exact.get(cand, 0)
            cand_total = p1 + p2 + p3
            if cand_total > 0:
                total = max(total, cand_total)
        if best_p1_cand is not None:
            for a_name, a_p1 in best_p1_per_author.items():
                bucket = author_p1_by_cand.setdefault(a_name, {})
                prev = bucket.get(best_p1_cand, 0)
                if a_p1 > prev:
                    bucket[best_p1_cand] = a_p1
        if total > 0:
            poem_scores[poem_key] = total

    # Pass 3: final author scores = damped bio views + deduplicated P1 poem views.
    author_scores: dict[str, int] = {}
    for name, _poem_count in authors_rows:
        score = author_bio_scores.get(name, 0) + sum(
            author_p1_by_cand.get(name, {}).values()
        )
        if score > 0:
            author_scores[name] = score

    return {
        "authors": dict(sorted(author_scores.items())),
        "poems": dict(sorted(poem_scores.items())),
    }


def write_popularity_snapshot(
    output_path: Path,
    lang: str,
    months: list[str],
    result: dict[str, dict[str, int]],
) -> None:
    """Writes a normalized JSON popularity snapshot for [lang]."""
    output_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "source": PROVENANCE,
        "license": "CC0-1.0",
        "language": lang,
        "months": months,
        "authors": result["authors"],
        "poems": result["poems"],
    }
    output_path.write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )


def _ensure_popularity_column(conn: sqlite3.Connection, table: str) -> None:
    cols = {row[1] for row in conn.execute(f"PRAGMA table_info({table})").fetchall()}
    if "popularity" not in cols:
        conn.execute(f"ALTER TABLE {table} ADD COLUMN popularity INTEGER")


def apply_popularity_to_db(db_path: Path, result: dict[str, dict[str, int]]) -> None:
    """Applies popularity scores directly to a corpus SQLite database."""
    conn = sqlite3.connect(str(db_path))
    try:
        with conn:
            _ensure_popularity_column(conn, "poems")
            _ensure_popularity_column(conn, "authors")
            trigger_row = conn.execute(
                "SELECT sql FROM sqlite_master WHERE type='trigger' AND name='poems_au'"
            ).fetchone()
            poems_au_sql = trigger_row[0] if trigger_row and trigger_row[0] else None
            if poems_au_sql:
                conn.execute("DROP TRIGGER poems_au")
            try:
                conn.execute(
                    "UPDATE poems SET popularity = NULL WHERE popularity IS NOT NULL"
                )
                conn.execute(
                    "UPDATE authors SET popularity = NULL WHERE popularity IS NOT NULL"
                )
                conn.executemany(
                    "UPDATE poems SET popularity = ? WHERE poem_key = ?",
                    [(score, key) for key, score in result["poems"].items()],
                )
                conn.executemany(
                    "UPDATE authors SET popularity = ? WHERE name = ?",
                    [(score, name) for name, score in result["authors"].items()],
                )
            finally:
                if poems_au_sql:
                    conn.execute(poems_au_sql)
            user_version = conn.execute("PRAGMA user_version").fetchone()[0]
            if user_version < 5:
                conn.execute("PRAGMA user_version = 5")
        conn.execute("VACUUM")
    finally:
        conn.close()


def _sha256_file(file_path: Path) -> str:
    digest = hashlib.sha256()
    with file_path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def _gzip_deterministic(src: Path, dst: Path) -> tuple[int, int, str]:
    """Compresses [src] to [dst] with mtime=0, level=9; returns (gz_size, raw_size, gz_sha256)."""
    raw_size = src.stat().st_size
    tmp = dst.with_suffix(dst.suffix + ".part")
    with src.open("rb") as fin, tmp.open("wb") as raw_out:
        with gzip.GzipFile(
            filename="",
            mode="wb",
            fileobj=raw_out,
            compresslevel=9,
            mtime=0,
        ) as gz_out:
            shutil.copyfileobj(fin, gz_out, length=1024 * 1024)
    tmp.replace(dst)
    return dst.stat().st_size, raw_size, _sha256_file(dst)


def _download_bytes_with_ua(
    url: str,
    *,
    user_agent: str = USER_AGENT,
    opener: Callable[..., object] = urllib.request.urlopen,
    timeout: int = 180,
    retries: int = 4,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> bytes:
    last_err: Exception | None = None
    for attempt in range(retries):
        req = urllib.request.Request(url, headers={"User-Agent": user_agent})
        try:
            with opener(req, timeout=timeout) as resp:  # type: ignore[attr-defined]
                return resp.read()
        except Exception as exc:  # noqa: BLE001
            last_err = exc
            if attempt + 1 < retries:
                sleep_fn(2.0**attempt)
    raise RuntimeError(f"Failed to download {url}: {last_err}")


def _collect_manifest_files(
    manifest: dict[str, object],
) -> list[tuple[str, str, int]]:
    items: list[tuple[str, str, int]] = []
    seen: set[str] = set()

    def add(entry: object) -> None:
        if not isinstance(entry, dict):
            return
        fname = entry["file"]
        if fname in seen:
            return
        seen.add(fname)
        items.append((fname, entry["sha256"], entry["size"]))

    add(manifest.get("embedding_model"))
    for key, entry in manifest.items():
        if key in ("license", "embedding_model") or not isinstance(entry, dict):
            continue
        add(entry)
        modules = entry.get("modules")
        if isinstance(modules, dict):
            for mod_key in ("catalog", "fts", "vectors"):
                add(modules.get(mod_key))
            shards = modules.get("shards")
            if isinstance(shards, dict):
                for shard in shards.values():
                    add(shard)
    return items


def _build_markdown_summary(
    lang: str,
    db_path: Path,
    result: dict[str, dict[str, int]],
    *,
    month_labels: list[str],
    target_version: str | None = None,
) -> str:
    conn = sqlite3.connect(str(db_path))
    try:
        total_authors = conn.execute("SELECT COUNT(*) FROM authors").fetchone()[0]
        total_poems = conn.execute("SELECT COUNT(*) FROM poems").fetchone()[0]
        top_authors = conn.execute(
            "SELECT name, poem_count, popularity FROM authors "
            "WHERE popularity IS NOT NULL ORDER BY popularity DESC LIMIT 15"
        ).fetchall()
        top_poems = conn.execute(
            "SELECT title, author_names, popularity FROM poems "
            "WHERE popularity IS NOT NULL ORDER BY popularity DESC LIMIT 20"
        ).fetchall()
    finally:
        conn.close()

    author_pct = (len(result["authors"]) / total_authors * 100.0) if total_authors else 0.0
    poem_pct = (len(result["poems"]) / total_poems * 100.0) if total_poems else 0.0
    version_note = f" (`data-v{target_version}`)" if target_version else ""
    lines = [
        f"### Popularity `{lang}`{version_note}",
        f"- Months: `{', '.join(month_labels)}`",
        f"- Matched authors: **{len(result['authors'])} / {total_authors}** ({author_pct:.1f}%)",
        f"- Matched poems: **{len(result['poems'])} / {total_poems}** ({poem_pct:.1f}%)",
        "",
        "| # | Author | Poems | Score |",
        "|---:|---|---:|---:|",
    ]
    for idx, (name, cnt, pop) in enumerate(top_authors, 1):
        lines.append(f"| {idx} | {name} | {cnt} | {pop:,} |")
    lines.extend(["", "| # | Poem | Author | Views |", "|---:|---|---|---:|"])
    for idx, (title, author_names, pop) in enumerate(top_poems, 1):
        safe_title = title.replace("|", "\\|")
        safe_author = author_names.replace("|", "\\|")
        lines.append(f"| {idx} | {safe_title} | {safe_author} | {pop:,} |")
    lines.append("")
    return "\n".join(lines)


def _decompress_db_archive(src: Path, dst: Path) -> None:
    if src.suffix == ".zst":
        try:
            import zstandard

            dctx = zstandard.ZstdDecompressor()
            with src.open("rb") as fin, dst.open("wb") as fout:
                dctx.copy_stream(fin, fout)
            return
        except ImportError:
            subprocess.run(
                ["zstd", "-dc", "-f", str(src), "-o", str(dst)],
                check=True,
            )
            return
    with gzip.open(src, "rb") as fin, dst.open("wb") as fout:
        shutil.copyfileobj(fin, fout, length=1024 * 1024)


def _compress_db_archive(src: Path, dst: Path) -> tuple[int, int, str]:
    if dst.suffix == ".zst":
        raw_size = src.stat().st_size
        try:
            import zstandard

            cctx = zstandard.ZstdCompressor(level=15, threads=-1)
            with src.open("rb") as fin, dst.open("wb") as fout:
                cctx.copy_stream(fin, fout)
        except ImportError:
            subprocess.run(
                ["zstd", "-k", "-f", "-15", "-T0", "-q", str(src), "-o", str(dst)],
                check=True,
            )
        return dst.stat().st_size, raw_size, _sha256_file(dst)
    return _gzip_deterministic(src, dst)


def _prepare_release_pack(
    *,
    source_base_url: str,
    languages: list[str],
    pack_dir: Path,
    user_agent: str = USER_AGENT,
    opener: Callable[..., object] = urllib.request.urlopen,
    max_workers: int = 8,
) -> tuple[dict[str, object], Path, dict[str, Path]]:
    base = source_base_url.rstrip("/")
    pack_dir.mkdir(parents=True, exist_ok=True)
    work_dir = pack_dir.parent / f"{pack_dir.name}_work"
    work_dir.mkdir(parents=True, exist_ok=True)

    manifest_bytes = _download_bytes_with_ua(
        f"{base}/manifest.json",
        user_agent=user_agent,
        opener=opener,
    )
    manifest = json.loads(manifest_bytes.decode("utf-8"))
    items = _collect_manifest_files(manifest)

    def fetch_item(item: tuple[str, str, int]) -> str:
        fname, expected_sha, expected_size = item
        dest = pack_dir / fname
        if dest.is_file() and dest.stat().st_size == expected_size:
            if _sha256_file(dest) == expected_sha:
                return fname
        data = _download_bytes_with_ua(
            f"{base}/{fname}",
            user_agent=user_agent,
            opener=opener,
        )
        if len(data) != expected_size:
            raise RuntimeError(f"{fname}: size {len(data)} != expected {expected_size}")
        got_sha = hashlib.sha256(data).hexdigest()
        if got_sha != expected_sha:
            raise RuntimeError(f"{fname}: sha256 {got_sha} != expected {expected_sha}")
        dest.write_bytes(data)
        return fname

    print(f"Downloading/verifying {len(items)} asset(s) from {base}...")
    with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as pool:
        list(pool.map(fetch_item, items))

    full_dbs: dict[str, Path] = {}
    for lang in languages:
        entry = manifest.get(lang)
        if not isinstance(entry, dict):
            print(f"  ! Skipping {lang}: missing from source manifest", file=sys.stderr)
            continue
        primary_file = str(entry.get("file") or f"{lang}.db.gz")
        full_archive = pack_dir / primary_file
        full_db = work_dir / f"{lang}.db"
        _decompress_db_archive(full_archive, full_db)
        full_dbs[lang] = full_db

    return manifest, work_dir, full_dbs


def enrich_release_pack(
    *,
    source_base_url: str,
    target_version: str,
    languages: list[str],
    views_by_wiki: dict[str, dict[str, int]],
    month_labels: list[str],
    pack_dir: Path,
    output_dir: Path,
    summary_file: Path | None = None,
    user_agent: str = USER_AGENT,
    opener: Callable[..., object] = urllib.request.urlopen,
    max_workers: int = 8,
    _prepared: tuple[dict[str, object], Path, dict[str, Path]] | None = None,
) -> dict[str, object]:
    """Downloads a release pack, enriches selected languages, and writes v4 manifest."""
    if _prepared is None:
        manifest, work_dir, full_dbs = _prepare_release_pack(
            source_base_url=source_base_url,
            languages=languages,
            pack_dir=pack_dir,
            user_agent=user_agent,
            opener=opener,
            max_workers=max_workers,
        )
    else:
        manifest, work_dir, full_dbs = _prepared

    summaries: list[str] = []
    for lang in languages:
        entry = manifest.get(lang)
        full_db = full_dbs.get(lang)
        if not isinstance(entry, dict) or full_db is None:
            continue

        primary_file = str(entry.get("file") or f"{lang}.db.gz")
        full_archive = pack_dir / primary_file
        result = match_corpus_popularity(full_db, views_by_wiki, lang)
        out_path = output_dir / f"{lang}.json"
        write_popularity_snapshot(out_path, lang, month_labels, result)
        apply_popularity_to_db(full_db, result)

        gz_size, raw_size, gz_sha = _compress_db_archive(full_db, full_archive)
        entry["version"] = target_version
        entry["schema_version"] = max(int(entry.get("schema_version") or 5), 5)
        entry["size"] = gz_size
        entry["uncompressed_size"] = raw_size
        entry["sha256"] = gz_sha

        modules = entry.get("modules")
        if isinstance(modules, dict) and isinstance(modules.get("catalog"), dict):
            cat_info = modules["catalog"]
            cat_file = str(cat_info["file"])
            if cat_file == primary_file:
                cat_info["size"] = gz_size
                cat_info["sha256"] = gz_sha
            else:
                cat_archive = pack_dir / cat_file
                cat_db = work_dir / f"{lang}.catalog.db"
                _decompress_db_archive(cat_archive, cat_db)
                apply_popularity_to_db(cat_db, result)
                cat_gz_size, _cat_raw_size, cat_gz_sha = _compress_db_archive(
                    cat_db, cat_archive
                )
                cat_info["size"] = cat_gz_size
                cat_info["sha256"] = cat_gz_sha

        print(
            f"  ✓ {lang}: {len(result['authors'])} authors, "
            f"{len(result['poems'])} poems -> {out_path} "
            f"(full={gz_size:,}B)"
        )
        summaries.append(
            _build_markdown_summary(
                lang,
                full_db,
                result,
                month_labels=month_labels,
                target_version=target_version,
            )
        )

    manifest_path = pack_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    if summaries:
        summary_text = "\n".join(summaries)
        print(summary_text)
        if summary_file is not None:
            summary_file.parent.mkdir(parents=True, exist_ok=True)
            with summary_file.open("a", encoding="utf-8") as handle:
                handle.write(summary_text + "\n")

    return manifest


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Compute offline author/poem popularity from Wikimedia "
            "pageview_complete monthly dumps (CC0 1.0)."
        )
    )
    parser.add_argument(
        "--languages",
        default=",".join(SUPPORTED_LANGUAGES),
        help="Comma-separated corpus language codes (default: all 8).",
    )
    parser.add_argument(
        "--months",
        default="",
        help="Comma-separated YYYY-MM months to download from dumps.wikimedia.org.",
    )
    parser.add_argument(
        "--dumps-dir",
        type=Path,
        default=Path(".wikimedia_dumps"),
        help="Cache directory for downloaded monthly .bz2 dump files.",
    )
    parser.add_argument(
        "--dump-files",
        default="",
        help="Comma-separated local dump paths (skips downloading).",
    )
    parser.add_argument(
        "--db-dir",
        type=Path,
        default=Path("assets/database"),
        help="Directory containing <lang>.db corpus databases.",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("tool/popularity"),
        help="Directory where <lang>.json popularity snapshots are written.",
    )
    parser.add_argument(
        "--apply-db",
        action="store_true",
        help="Also write popularity columns directly into <db-dir>/<lang>.db.",
    )
    parser.add_argument(
        "--source-base-url",
        default="",
        help="Optional release base URL (e.g. R2 data-v1.0+7 URL) to enrich in place.",
    )
    parser.add_argument(
        "--target-version",
        default="",
        help="New corpus data version for --source-base-url manifest (e.g. 1.0+8).",
    )
    parser.add_argument(
        "--pack-dir",
        type=Path,
        default=Path("/tmp/mneme-popularity-pack"),
        help="Output directory for enriched release pack when using --source-base-url.",
    )
    parser.add_argument(
        "--summary-file",
        type=Path,
        default=None,
        help="Optional Markdown file path to append popularity summary (e.g. $GITHUB_STEP_SUMMARY).",
    )
    parser.add_argument(
        "--stream-dumps",
        action="store_true",
        help=(
            "Stream monthly .bz2 dumps directly through decompressor and aggregator "
            "without saving multi-GB archives to disk (reuses cached local files if present)."
        ),
    )
    parser.add_argument(
        "--rust-aggregator",
        type=Path,
        default=None,
        help="Explicit path to compiled pageview_aggregator binary (auto-detected if present).",
    )
    parser.add_argument(
        "--no-rust",
        action="store_true",
        help="Force pure-Python dump aggregation even when pageview_aggregator is available.",
    )
    parser.add_argument(
        "--reuse-snapshots",
        action="store_true",
        help=(
            "Skip downloading/streaming Wikimedia dumps and apply existing "
            "<output-dir>/<lang>.json snapshots to --db-dir."
        ),
    )
    parser.add_argument(
        "--cache-filtered-dumps-dir",
        type=Path,
        default=None,
        help=(
            "Stream monthly dumps once via Rust pageview_aggregator and emit compact "
            "per-language <lang>.txt.gz filtered dumps into this directory."
        ),
    )
    parser.add_argument(
        "--user-agent",
        default=USER_AGENT,
        help="HTTP User-Agent complying with Wikimedia User-Agent Policy.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    languages = [item.strip() for item in args.languages.split(",") if item.strip()]
    for lang in languages:
        if lang not in SUPPORTED_LANGUAGES:
            parser.error(f"Unsupported language: {lang}")

    if args.reuse_snapshots:
        month_override = (
            [m.strip() for m in args.months.split(",") if m.strip()]
            if args.months.strip()
            else None
        )
        summaries: list[str] = []
        for lang in languages:
            snap_path = args.output_dir / f"{lang}.json"
            if not snap_path.is_file():
                parser.error(f"--reuse-snapshots requested but missing {snap_path}")
            snap = json.loads(snap_path.read_text(encoding="utf-8"))
            result = {
                "authors": dict(snap.get("authors") or {}),
                "poems": dict(snap.get("poems") or {}),
            }
            snap_months = month_override or list(snap.get("months") or [])
            db_path = args.db_dir / f"{lang}.db"
            if not db_path.is_file():
                print(f"  ! Skipping {lang}: {db_path} not found", file=sys.stderr)
                continue
            if args.apply_db:
                apply_popularity_to_db(db_path, result)
            print(
                f"  ✓ {lang}: reused snapshot ({len(result['authors'])} authors, "
                f"{len(result['poems'])} poems) from {snap_path}"
            )
            if args.summary_file is not None:
                summaries.append(
                    _build_markdown_summary(
                        lang,
                        db_path,
                        result,
                        month_labels=snap_months,
                        target_version=args.target_version.strip() or None,
                    )
                )
        if summaries and args.summary_file is not None:
            args.summary_file.parent.mkdir(parents=True, exist_ok=True)
            with args.summary_file.open("a", encoding="utf-8") as handle:
                handle.write("\n".join(summaries) + "\n")
        return 0

    rust_bin = None if args.no_rust else find_rust_aggregator(args.rust_aggregator)
    if rust_bin is not None:
        print(f"Using Rust aggregator: {rust_bin}", file=sys.stderr)

    dump_paths: list[Path] | None = None
    months: list[tuple[int, int]] = []
    if args.dump_files.strip():
        dump_paths = [Path(p.strip()) for p in args.dump_files.split(",") if p.strip()]
        if args.months.strip():
            month_specs = [m.strip() for m in args.months.split(",") if m.strip()]
            for spec in month_specs:
                parse_month_spec(spec)
            month_labels = month_specs
        else:
            month_labels = [p.name for p in dump_paths]
    elif args.months.strip():
        month_specs = [m.strip() for m in args.months.split(",") if m.strip()]
        months = [parse_month_spec(m) for m in month_specs]
        month_labels = month_specs
    else:
        parser.error("Provide either --months, --dump-files, or --reuse-snapshots.")

    target_wikis = all_target_wikis(languages)

    if args.cache_filtered_dumps_dir is not None:
        if not months:
            parser.error("--cache-filtered-dumps-dir requires --months.")
        stream_and_aggregate_monthly_dumps(
            months,
            args.dumps_dir,
            target_wikis,
            allowed_norm_bases=None,
            rust_aggregator=rust_bin,
            filter_dump_dir=args.cache_filtered_dumps_dir,
            user_agent=args.user_agent,
        )
        print(
            f"  ✓ Cached filtered pageview dumps for {languages} in "
            f"{args.cache_filtered_dumps_dir}"
        )
        return 0

    if args.source_base_url.strip():
        if not args.target_version.strip():
            parser.error("--target-version is required when using --source-base-url.")
        prepared = _prepare_release_pack(
            source_base_url=args.source_base_url.strip(),
            languages=languages,
            pack_dir=args.pack_dir,
            user_agent=args.user_agent,
        )
        allowed_norm_bases = collect_allowed_norm_bases(prepared[2].values())
        if dump_paths is None and args.stream_dumps:
            print(
                f"Loaded {len(allowed_norm_bases):,} candidate keys; "
                f"streaming {len(months)} monthly dump(s) for {sorted(target_wikis)}..."
            )
            views_by_wiki = stream_and_aggregate_monthly_dumps(
                months,
                args.dumps_dir,
                target_wikis,
                allowed_norm_bases=allowed_norm_bases,
                rust_aggregator=rust_bin,
                user_agent=args.user_agent,
            )
        else:
            if dump_paths is None:
                dump_paths = download_monthly_dumps(
                    months,
                    args.dumps_dir,
                    user_agent=args.user_agent,
                )
            print(
                f"Loaded {len(allowed_norm_bases):,} candidate keys; "
                f"aggregating {len(dump_paths)} dump file(s) for {sorted(target_wikis)}..."
            )
            views_by_wiki = aggregate_dump_files(
                dump_paths,
                target_wikis,
                allowed_norm_bases=allowed_norm_bases,
                rust_aggregator=rust_bin,
            )
        enrich_release_pack(
            source_base_url=args.source_base_url.strip(),
            target_version=args.target_version.strip(),
            languages=languages,
            views_by_wiki=views_by_wiki,
            month_labels=month_labels,
            pack_dir=args.pack_dir,
            output_dir=args.output_dir,
            summary_file=args.summary_file,
            user_agent=args.user_agent,
            _prepared=prepared,
        )
        return 0

    local_dbs = [args.db_dir / f"{lang}.db" for lang in languages]
    allowed_norm_bases = collect_allowed_norm_bases(local_dbs)
    if dump_paths is None and args.stream_dumps:
        print(
            f"Loaded {len(allowed_norm_bases):,} candidate keys; "
            f"streaming {len(months)} monthly dump(s) for {sorted(target_wikis)}..."
        )
        views_by_wiki = stream_and_aggregate_monthly_dumps(
            months,
            args.dumps_dir,
            target_wikis,
            allowed_norm_bases=allowed_norm_bases,
            rust_aggregator=rust_bin,
            user_agent=args.user_agent,
        )
    else:
        if dump_paths is None:
            dump_paths = download_monthly_dumps(
                months,
                args.dumps_dir,
                user_agent=args.user_agent,
            )
        print(
            f"Loaded {len(allowed_norm_bases):,} candidate keys; "
            f"aggregating {len(dump_paths)} dump file(s) for {sorted(target_wikis)}..."
        )
        views_by_wiki = aggregate_dump_files(
            dump_paths,
            target_wikis,
            allowed_norm_bases=allowed_norm_bases,
            rust_aggregator=rust_bin,
        )

    for lang in languages:
        db_path = args.db_dir / f"{lang}.db"
        if not db_path.is_file():
            print(f"  ! Skipping {lang}: {db_path} not found", file=sys.stderr)
            continue
        result = match_corpus_popularity(db_path, views_by_wiki, lang)
        out_path = args.output_dir / f"{lang}.json"
        write_popularity_snapshot(out_path, lang, month_labels, result)
        if args.apply_db:
            apply_popularity_to_db(db_path, result)
        print(
            f"  ✓ {lang}: {len(result['authors'])} authors, "
            f"{len(result['poems'])} poems -> {out_path}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
