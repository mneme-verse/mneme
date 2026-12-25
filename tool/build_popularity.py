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
import gzip
import json
import re
import sqlite3
import sys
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

_LITERARY_DISAMBIGUATORS = (
    "стихотворение",
    "поэма",
    "баллада",
    "роман в стихах",
    "сонет",
    "песня",
    "ода",
    "элегия",
    "poem",
    "sonnet",
    "ballad",
    "ode",
    "elegy",
    "verse",
    "gedicht",
    "ballade",
    "báseň",
    "vers",
    "költemény",
    "dikt",
    "poema",
    "pesem",
)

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
                    with part.open("wb") as out:
                        while True:
                            chunk = response.read(1024 * 1024)
                            if not chunk:
                                break
                            out.write(chunk)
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


def _open_dump_text(path: Path) -> TextIO:
    suffix = path.suffix.lower()
    if suffix == ".bz2":
        return bz2.open(path, "rt", encoding="utf-8", errors="replace")
    if suffix == ".gz":
        return gzip.open(path, "rt", encoding="utf-8", errors="replace")
    return path.open("rt", encoding="utf-8", errors="replace")


def aggregate_dump_files(
    paths: Iterable[Path],
    target_wikis: set[str],
) -> dict[str, dict[str, int]]:
    """Streams dump files and aggregates total human views by wiki and title.

    For Wikisource subpages (e.g. ``Title (Author)/Chapter 1``), views are also
    rolled up into the parent work title (``Title (Author)``).
    """
    views_by_wiki: dict[str, dict[str, int]] = {}
    for dump_path in paths:
        with _open_dump_text(dump_path) as handle:
            for line in handle:
                parsed = parse_pageview_line(line, target_wikis)
                if parsed is None:
                    continue
                wiki, title, views = parsed
                bucket = views_by_wiki.setdefault(wiki, {})
                bucket[title] = bucket.get(title, 0) + views
                if wiki.endswith(".wikisource") and "/" in title:
                    parent = title.split("/", 1)[0].strip()
                    if parent:
                        ns, rest = _split_namespace(parent)
                        # Only roll up non-namespace root or author pages with name.
                        if ns is None or (ns in _AUTHOR_NAMESPACE_PREFIXES and rest):
                            bucket[parent] = bucket.get(parent, 0) + views
    return views_by_wiki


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
        variants.add(normalize_title(f"{last}, {tokens[0]}"))
        variants.add(normalize_title(f"{tokens[0]} {last}"))
    return {v for v in variants if v}


def _author_surnames(author_names: str) -> list[str]:
    surnames: list[str] = []
    for raw_author in author_names.split(","):
        cleaned = _WHITESPACE_RE.sub(" ", raw_author).strip()
        if not cleaned:
            continue
        tokens = cleaned.split(" ")
        surname = normalize_title(tokens[-1])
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
    if alt_titles:
        for alt in re.split(r"[|;\n]+", alt_titles):
            add(alt)
    if not normalize_title(title):
        add(_extract_first_line(body))
    else:
        # Also allow matching untitled-style or subtitle variants via first line.
        first_line = _extract_first_line(body)
        if first_line and len(normalize_title(first_line)) >= 8:
            add(first_line)
    return candidates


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


def _is_safe_wikipedia_exact(cand: str) -> bool:
    words = cand.split(" ")
    return len(words) >= 2 or len(cand) >= 8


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
    ws_exact = _build_norm_index(views_by_wiki, ws_wikis)
    ws_authors = _build_norm_index(
        views_by_wiki,
        ws_wikis,
        author_namespace_only=True,
    )
    all_disambig = _build_disambiguated_index(views_by_wiki, wp_wikis | ws_wikis)

    conn = sqlite3.connect(str(db_path))
    try:
        authors_rows = conn.execute("SELECT name FROM authors").fetchall()
        poems_rows = conn.execute(
            "SELECT poem_key, title, alt_titles, author_names, body FROM poems"
        ).fetchall()
    finally:
        conn.close()

    author_scores: dict[str, int] = {}
    author_name_norms: set[str] = set()
    for (name,) in authors_rows:
        variants = _author_name_variants(name)
        author_name_norms.update(variants)
        score = 0
        for variant in variants:
            score += wp_exact.get(variant, 0)
            score += ws_authors.get(variant, 0)
        if score > 0:
            author_scores[name] = score

    def best_author_score(author_names: str) -> int:
        scores = [
            author_scores.get(a.strip(), 0)
            for a in author_names.split(",")
            if a.strip()
        ]
        return max(scores) if scores else 0

    # Precompute normalized candidate titles to detect collisions across poems.
    poem_records: list[tuple[str, str, list[str], list[str], int]] = []
    exact_owners: dict[str, list[tuple[str, int]]] = {}
    for poem_key, title, alt_titles, author_names, body in poems_rows:
        cands = _poem_candidates(title, alt_titles, body)
        surnames = _author_surnames(author_names)
        full_authors = [
            normalize_title(a)
            for a in author_names.split(",")
            if normalize_title(a)
        ]
        a_score = best_author_score(author_names)
        poem_records.append((poem_key, author_names, cands, surnames + full_authors, a_score))
        for cand in cands:
            exact_owners.setdefault(cand, []).append((poem_key, a_score))

    winning_exact_owner: dict[str, str] = {}
    for cand, owners in exact_owners.items():
        if len(owners) == 1:
            winning_exact_owner[cand] = owners[0][0]
        else:
            owners_sorted = sorted(owners, key=lambda item: (-item[1], item[0]))
            winning_exact_owner[cand] = owners_sorted[0][0]

    poem_scores: dict[str, int] = {}
    for poem_key, _author_names, cands, author_hints, _a_score in poem_records:
        total = 0
        for cand in cands:
            disambig_hits = all_disambig.get(cand, [])
            # Priority 1: author-disambiguated titles.
            p1 = sum(
                views
                for qual, views in disambig_hits
                if any(hint == qual or hint in qual.split(" ") for hint in author_hints)
            )
            if p1 > 0:
                total = max(total, p1)
                continue

            # Priority 2: literary form disambiguator.
            p2 = sum(
                views
                for qual, views in disambig_hits
                if any(marker in qual for marker in _LITERARY_DISAMBIGUATORS)
            )
            if p2 > 0:
                total = max(total, p2)
                continue

            # Priority 3: exact title (guarded against short/author Wikipedia hits).
            if winning_exact_owner.get(cand) != poem_key:
                continue
            ws_hit = ws_exact.get(cand, 0) if len(cand) >= 4 else 0
            wp_hit = (
                wp_exact.get(cand, 0)
                if (
                    cand not in author_name_norms
                    and _is_safe_wikipedia_exact(cand)
                )
                else 0
            )
            p3 = ws_hit + wp_hit
            if p3 > 0:
                total = max(total, p3)
        if total > 0:
            poem_scores[poem_key] = total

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
            conn.executemany(
                "UPDATE poems SET popularity = ? WHERE poem_key = ?",
                [(score, key) for key, score in result["poems"].items()],
            )
            conn.executemany(
                "UPDATE authors SET popularity = ? WHERE name = ?",
                [(score, name) for name, score in result["authors"].items()],
            )
    finally:
        conn.close()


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

    if args.dump_files.strip():
        dump_paths = [Path(p.strip()) for p in args.dump_files.split(",") if p.strip()]
        month_labels = [p.name for p in dump_paths]
    elif args.months.strip():
        month_specs = [m.strip() for m in args.months.split(",") if m.strip()]
        months = [parse_month_spec(m) for m in month_specs]
        dump_paths = download_monthly_dumps(
            months,
            args.dumps_dir,
            user_agent=args.user_agent,
        )
        month_labels = month_specs
    else:
        parser.error("Provide either --months or --dump-files.")

    target_wikis = all_target_wikis(languages)
    print(f"Streaming {len(dump_paths)} dump file(s) for {sorted(target_wikis)}...")
    views_by_wiki = aggregate_dump_files(dump_paths, target_wikis)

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
