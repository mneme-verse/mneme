#!/usr/bin/env python3
"""Capture high-DPI desktop and mobile screenshots of the live Mneme web app.

Captures 8 optimized WebP screenshots (EN/RU x Light/Dark x Desktop/Mobile) in
Mneme's bookish Classic theme for the official landing page under site/.
"""

from __future__ import annotations

import argparse
import io
import json
import time
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from playwright.sync_api import Browser, BrowserContext, Page

DEFAULT_URL = "https://mneme-07u.pages.dev/main/"
DEFAULT_OUT_DIR = Path(__file__).resolve().parents[1] / "site" / "assets" / "screenshots"
DEFAULT_CHROME = "/usr/bin/google-chrome"

DESKTOP_VIEWPORT = {"width": 1280, "height": 800}
DESKTOP_TARGET_SIZE = (1600, 1000)
MOBILE_VIEWPORT = {"width": 390, "height": 844}
MOBILE_TARGET_SIZE = (780, 1688)

STATUS_TOOLTIP_PREFIXES = (
    "not downloaded",
    "не скачано",
    "in study",
    "на изучении",
    "my",
    "моё",
)
NOT_DOWNLOADED_LABELS = (
    "not downloaded",
    "не скачано",
)


def extract_poem_title_line(label: str) -> str:
    """Return the poem title line, skipping leading status icon tooltips."""
    lines = [line.strip() for line in label.splitlines() if line.strip()]
    while len(lines) > 1 and lines[0].lower() in STATUS_TOOLTIP_PREFIXES:
        lines.pop(0)
    return lines[0] if lines else ""


LANG_CONFIG = {
    "en": {
        "locale": "en-US",
        "onboarding_title": "Select Language",
        "continue_prefix": "Continue",
        "preset_all": "All",
        "reset_label": "Reset",
        "search_everywhere": "Search everywhere",
        "search_queries": ["The Raven", "Edgar Allan Poe"],
        "left_pane_after_open": "Edgar Allan Poe",
        "poem_title_candidates": ["The Raven"],
        "verse_markers": ["Once upon a midnight dreary", "midnight dreary"],
        "poem_attempts": [
            ("The Raven", ["The Raven"], ["midnight dreary", "Once upon"]),
            ("midnight dreary", ["The Raven"], ["midnight dreary", "Once upon"]),
            ("Annabel Lee", ["Annabel Lee"], ["Annabel Lee", "kingdom by the sea"]),
            (
                "Edgar Allan Poe",
                ["The Raven", "Annabel Lee", "Eldorado"],
                ["midnight dreary", "Annabel Lee", "Eldorado", "shadow"],
            ),
        ],
        "add_to_study_label": "Add to study",
        "practice_label": "Practice",
        "study_mode_markers": ["Again", "Good", "Easy", "Hard", "Reveal"],
    },
    "ru": {
        "locale": "ru-RU",
        "onboarding_title": "Выберите язык",
        "continue_prefix": "Продолжить",
        "preset_all": "Все",
        "reset_label": "Сбросить",
        "search_everywhere": "Искать везде",
        "search_queries": [
            "Зимнее утро",
            "Всё бытие и сущее согласно",
            "Ночь, улица, фонарь, аптека",
            "Я помню чудное мгновенье",
        ],
        "left_pane_after_open": "Александр Блок",
        "left_pane_fallback_author": "Александр Пушкин",
        "poem_title_candidates": [
            "Зимнее утро",
            "Всё бытие и сущее согласно",
            "Все бытие и сущее согласно",
            "Ночь, улица, фонарь, аптека",
            "Я помню чудное мгновенье",
        ],
        "verse_markers": [
            "Мороз и солнце",
            "бытие и сущее",
            "непрестанной тишине",
            "улица, фонарь, аптека",
            "чудное мгновенье",
        ],
        "poem_attempts": [
            ("Зимнее утро", ["Зимнее утро"], ["Мороз и солнце"]),
            (
                "Всё бытие и сущее согласно",
                ["Всё бытие и сущее согласно", "Все бытие и сущее согласно"],
                ["бытие и сущее", "непрестанной тишине"],
            ),
            (
                "великой, непрестанной тишине",
                ["Всё бытие и сущее согласно", "Все бытие и сущее согласно"],
                ["бытие и сущее", "непрестанной тишине"],
            ),
            (
                "Ночь, улица, фонарь, аптека",
                ["Ночь, улица, фонарь, аптека"],
                ["фонарь, аптека", "бессмысленный и тусклый"],
            ),
            (
                "Я помню чудное мгновенье",
                ["Я помню чудное мгновенье"],
                ["чудное мгновенье"],
            ),
        ],
        "add_to_study_label": "Изучать",
        "practice_label": "Повторять",
        "study_mode_markers": ["Снова", "Хорошо", "Легко", "Трудно", "Показать"],
    },
}


def enable_semantics(page: Page, timeout_s: float = 45.0) -> None:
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
        page.wait_for_timeout(450 if clicked else 300)
    raise AssertionError("Flutter semantics tree did not activate in time")


def semantics_snapshot(page: Page) -> list[dict]:
    return page.evaluate(
        """() => Array.from(document.querySelectorAll('flt-semantics')).map(e => {
            const r = e.getBoundingClientRect();
            return {
                role: e.getAttribute('role') || '',
                label: (e.getAttribute('aria-label') || '').trim(),
                text: (e.textContent || '').trim(),
                disabled: e.getAttribute('aria-disabled') === 'true',
                left: r.left,
                top: r.top,
                width: r.width,
                height: r.height,
            };
        })"""
    )


def all_labels(page: Page) -> list[str]:
    out = []
    for n in semantics_snapshot(page):
        s = n["label"] or n["text"]
        if s:
            out.append(s)
    return out


def has_any_text(page: Page, substrings: list[str], *, min_x: float = 0.0) -> str | None:
    for n in semantics_snapshot(page):
        if n["width"] <= 0 or n["height"] <= 0 or n["left"] < min_x:
            continue
        s = (n["label"] or n["text"]).lower()
        if not s:
            continue
        for sub in substrings:
            if sub.lower() in s:
                return sub
    return None


def wait_for_any_text(
    page: Page,
    substrings: list[str],
    *,
    min_x: float = 0.0,
    timeout_s: float = 45.0,
) -> str:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        hit = has_any_text(page, substrings, min_x=min_x)
        if hit is not None:
            return hit
        page.wait_for_timeout(350)
    raise AssertionError(
        f"Timed out waiting for any of {substrings!r} (min_x={min_x}). "
        f"Visible sample: {all_labels(page)[:25]}"
    )


def try_click_semantic(
    page: Page,
    substring: str,
    *,
    role: str | None = None,
    exact: bool = False,
    min_x: float = 0.0,
    max_x: float = 1e9,
    min_y: float = 0.0,
    max_y: float = 1e9,
    timeout_s: float = 10.0,
) -> bool:
    deadline = time.monotonic() + timeout_s
    low = substring.lower()
    while time.monotonic() < deadline:
        hit = page.evaluate(
            """([subLow, role, exact, minX, maxX, minY, maxY]) => {
                const els = Array.from(document.querySelectorAll('flt-semantics'));
                const matches = els.filter(e => {
                    if (e.getAttribute('aria-disabled') === 'true') return false;
                    if (role && (e.getAttribute('role') || '') !== role) return false;
                    const label = (e.getAttribute('aria-label') || '').trim().toLowerCase();
                    const text = (e.textContent || '').trim().toLowerCase();
                    const r = e.getBoundingClientRect();
                    if (r.width === 0 || r.height === 0) return false;
                    if (r.left < minX || r.left >= maxX || r.top < minY || r.top >= maxY) return false;
                    if (exact) return label === subLow || text === subLow;
                    return label.includes(subLow) || text.includes(subLow);
                });
                if (!matches.length) return null;
                matches.sort((a, b) => {
                    const ra = a.getBoundingClientRect();
                    const rb = b.getBoundingClientRect();
                    return (ra.width * ra.height) - (rb.width * rb.height);
                });
                const r = matches[0].getBoundingClientRect();
                return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
            }""",
            [low, role, exact, min_x, max_x, min_y, max_y],
        )
        if hit:
            page.mouse.click(hit["x"], hit["y"])
            return True
        page.wait_for_timeout(250)
    return False


def hide_version_switcher(page: Page) -> None:
    page.evaluate(
        """() => {
            const el = document.getElementById('mneme-version-switcher');
            if (el) el.remove();
            if (!document.getElementById('__mneme_hide_switcher')) {
                const style = document.createElement('style');
                style.id = '__mneme_hide_switcher';
                style.textContent = '#mneme-version-switcher { display: none !important; }';
                document.head.appendChild(style);
            }
        }"""
    )


def count_left_pane_rows(page: Page) -> int:
    return page.evaluate(
        """() => {
            const els = Array.from(document.querySelectorAll('flt-semantics'));
            return els.filter(e => {
                const r = e.getBoundingClientRect();
                const label = (e.getAttribute('aria-label') || e.textContent || '').trim();
                return (
                    label.length > 0 &&
                    r.left < 396 &&
                    r.top >= 210 &&
                    r.top < 730 &&
                    r.height >= 40 &&
                    r.height <= 160 &&
                    r.width >= 260
                );
            }).length;
        }"""
    )


def wait_for_left_pane_rows(page: Page, *, min_rows: int = 2, timeout_s: float = 90.0) -> int:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        count = count_left_pane_rows(page)
        if count >= min_rows:
            return count
        page.wait_for_timeout(500)
    raise AssertionError(
        f"Timed out waiting for >= {min_rows} left-pane rows. "
        f"Visible sample: {all_labels(page)[:25]}"
    )


def wait_for_clean_ui(page: Page, timeout_s: float = 60.0) -> None:
    """Waits for loading spinners, download progress rings, and snackbars to clear."""
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        has_progress = page.evaluate(
            """() => Array.from(document.querySelectorAll('flt-semantics[role="progressbar"]'))
                .some(e => {
                    const r = e.getBoundingClientRect();
                    return r.width > 0 && r.height > 0;
                })"""
        )
        if not has_progress:
            break
        page.wait_for_timeout(500)

    # Wait up to 10s for transient bottom snackbars ("Ready: ...") to auto-dismiss.
    snack_deadline = time.monotonic() + 10.0
    while time.monotonic() < snack_deadline:
        has_snackbar = page.evaluate(
            """() => Array.from(document.querySelectorAll('flt-semantics'))
                .some(e => {
                    const r = e.getBoundingClientRect();
                    const s = (e.getAttribute('aria-label') || e.textContent || '').trim().toLowerCase();
                    if (!s || r.width === 0 || r.height === 0) return false;
                    if (r.top > 710 && r.height < 100 && (s.includes('ready:') || s.includes('готово:'))) return true;
                    return false;
                })"""
        )
        if not has_snackbar:
            break
        page.wait_for_timeout(400)


def type_in_search(page: Page, query: str) -> None:
    hit = page.evaluate(
        """() => {
            const els = Array.from(document.querySelectorAll('input, flt-semantics[role="textbox"]'));
            for (const el of els) {
                const role = el.getAttribute('role') || '';
                if (role === 'slider') continue;
                const r = el.getBoundingClientRect();
                if (r.left < 396 && r.width >= 100 && r.height > 0) {
                    return {
                        x: r.left + Math.min(160, r.width * 0.45),
                        y: r.top + r.height / 2,
                    };
                }
            }
            return null;
        }"""
    )
    if hit:
        page.mouse.click(hit["x"], hit["y"])
    else:
        # Fallback to left area of the desktop SearchBar, clear of Clear & Mic buttons.
        page.mouse.click(180, 93)
    page.wait_for_timeout(200)
    page.keyboard.press("Control+a")
    page.keyboard.press("Backspace")
    page.wait_for_timeout(150)
    page.keyboard.type(query)
    page.wait_for_timeout(1000)


def wait_and_click_left_row(
    page: Page,
    title_candidates: list[str],
    *,
    timeout_s: float = 25.0,
) -> str | None:
    deadline = time.monotonic() + timeout_s
    low_candidates = [c.lower() for c in title_candidates]
    tooltip_prefixes = list(STATUS_TOOLTIP_PREFIXES)
    while time.monotonic() < deadline:
        hit = page.evaluate(
            """([candidates, statusPrefixes]) => {
                const prefixSet = new Set(statusPrefixes);
                const extractTitle = (raw) => {
                    const lines = raw.split('\\n').map(s => s.trim()).filter(Boolean);
                    while (lines.length > 1 && prefixSet.has(lines[0].toLowerCase())) {
                        lines.shift();
                    }
                    return lines[0] || '';
                };
                const els = Array.from(document.querySelectorAll('flt-semantics'));
                const rows = els.filter(e => {
                    const r = e.getBoundingClientRect();
                    const label = (e.getAttribute('aria-label') || e.textContent || '').trim();
                    return (
                        label.length > 0 &&
                        r.left < 396 &&
                        r.top >= 205 &&
                        r.top < 760 &&
                        r.height >= 36 &&
                        r.height <= 160 &&
                        r.width >= 180
                    );
                });
                let best = null;
                for (const c of candidates) {
                    const matched = rows.filter(e => {
                        const s = (e.getAttribute('aria-label') || e.textContent || '').trim().toLowerCase();
                        return s.includes(c);
                    });
                    if (!matched.length) continue;
                    // Prefer rows where the poem title line (after any status tooltip) starts with/equals candidate.
                    matched.sort((a, b) => {
                        const sa = extractTitle((a.getAttribute('aria-label') || a.textContent || '').trim()).toLowerCase();
                        const sb = extractTitle((b.getAttribute('aria-label') || b.textContent || '').trim()).toLowerCase();
                        const exactA = sa === c ? 0 : (sa.startsWith(c) ? 1 : 2);
                        const exactB = sb === c ? 0 : (sb.startsWith(c) ? 1 : 2);
                        if (exactA !== exactB) return exactA - exactB;
                        return a.getBoundingClientRect().top - b.getBoundingClientRect().top;
                    });
                    const el = matched[0];
                    const r = el.getBoundingClientRect();
                    best = {
                        candidate: c,
                        label: extractTitle((el.getAttribute('aria-label') || el.textContent || '').trim()),
                        // Upper poem-title band avoids nested author button near row bottom.
                        x: Math.min(r.left + 140, r.right - 20),
                        y: r.top + 22,
                    };
                    break;
                }
                return best;
            }""",
            [low_candidates, tooltip_prefixes],
        )
        if hit:
            print(f"  Clicking row {hit['label']!r} at ({hit['x']:.0f}, {hit['y']:.0f})")
            page.mouse.click(hit["x"], hit["y"])
            return hit["label"]
        page.wait_for_timeout(400)
    return None


def wait_for_row_downloaded(
    page: Page,
    poem_title: str,
    *,
    timeout_s: float = 15.0,
) -> bool:
    """Wait until the opened poem's left-pane row icon switches off cloud."""
    deadline = time.monotonic() + timeout_s
    title_low = poem_title.strip().lower()
    tooltip_prefixes = list(STATUS_TOOLTIP_PREFIXES)
    not_downloaded = list(NOT_DOWNLOADED_LABELS)
    while time.monotonic() < deadline:
        downloaded = page.evaluate(
            """([targetLow, statusPrefixes, notDownloadedLabels]) => {
                const prefixSet = new Set(statusPrefixes);
                const cloudSet = new Set(notDownloadedLabels);
                const extractTitle = (raw) => {
                    const lines = raw.split('\\n').map(s => s.trim()).filter(Boolean);
                    while (lines.length > 1 && prefixSet.has(lines[0].toLowerCase())) {
                        lines.shift();
                    }
                    return lines[0] || '';
                };
                const rows = Array.from(document.querySelectorAll('flt-semantics')).filter(e => {
                    const r = e.getBoundingClientRect();
                    const label = (e.getAttribute('aria-label') || e.textContent || '').trim();
                    return (
                        label.length > 0 &&
                        r.left < 396 &&
                        r.top >= 205 &&
                        r.top < 760 &&
                        r.height >= 36 &&
                        r.height <= 160 &&
                        r.width >= 180
                    );
                });
                const matched = rows.filter(e => {
                    const raw = (e.getAttribute('aria-label') || e.textContent || '').trim();
                    return extractTitle(raw).toLowerCase().includes(targetLow);
                });
                if (!matched.length) return false;
                matched.sort((a, b) => {
                    const sa = extractTitle((a.getAttribute('aria-label') || a.textContent || '').trim()).toLowerCase();
                    const sb = extractTitle((b.getAttribute('aria-label') || b.textContent || '').trim()).toLowerCase();
                    const exactA = sa === targetLow ? 0 : (sa.startsWith(targetLow) ? 1 : 2);
                    const exactB = sb === targetLow ? 0 : (sb.startsWith(targetLow) ? 1 : 2);
                    if (exactA !== exactB) return exactA - exactB;
                    return a.getBoundingClientRect().top - b.getBoundingClientRect().top;
                });
                const raw = (matched[0].getAttribute('aria-label') || matched[0].textContent || '').trim();
                const firstLine = (raw.split('\\n').map(s => s.trim()).filter(Boolean)[0] || '').toLowerCase();
                return !cloudSet.has(firstLine);
            }""",
            [title_low, tooltip_prefixes, not_downloaded],
        )
        if downloaded:
            return True
        page.wait_for_timeout(400)
    print(f"  Warning: row for {poem_title!r} still reports not downloaded after {timeout_s:.0f}s")
    return False


def save_webp(
    page: Page,
    out_path: Path,
    target_size: tuple[int, int],
    *,
    quality: int = 88,
    preview_dir: Path | None = None,
) -> int:
    from PIL import Image

    hide_version_switcher(page)
    page.wait_for_timeout(1000)
    png_bytes = page.screenshot(type="png")
    img = Image.open(io.BytesIO(png_bytes)).convert("RGB")
    if img.size != target_size:
        img = img.resize(target_size, Image.Resampling.LANCZOS)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    img.save(out_path, format="WEBP", quality=quality, method=6)
    if preview_dir is not None:
        preview_dir.mkdir(parents=True, exist_ok=True)
        img.save(preview_dir / f"{out_path.stem}.png", format="PNG")
    size = out_path.stat().st_size
    print(f"Saved {out_path} ({img.size[0]}x{img.size[1]}, {size // 1024} KB)")
    return size


def make_context(browser: Browser, lang: str) -> BrowserContext:
    cfg = LANG_CONFIG[lang]
    context = browser.new_context(
        locale=cfg["locale"],
        color_scheme="light",
        viewport=DESKTOP_VIEWPORT,
        device_scale_factor=2,
    )
    prefs = {
        "flutter.theme_style": json.dumps("classic"),
        "flutter.theme_mode": json.dumps("system"),
        "flutter.app_locale": json.dumps(lang),
        "flutter.search_index_prompt_dismissed": "true",
        "flutter.search_copyright_hint_dismissed": "true",
    }
    init_js = "\n".join(
        f"try {{ localStorage.setItem({json.dumps(k)}, {json.dumps(v)}); }} catch (_) {{}}"
        for k, v in prefs.items()
    )
    context.add_init_script(init_js)
    return context


def complete_onboarding(page: Page, lang: str) -> None:
    cfg = LANG_CONFIG[lang]
    print(f"[{lang}] Waiting for onboarding...")
    wait_for_any_text(
        page,
        [cfg["onboarding_title"], "Select Language", "Выберите язык"],
        timeout_s=45,
    )
    hide_version_switcher(page)
    page.wait_for_timeout(400)
    clicked = try_click_semantic(page, cfg["continue_prefix"], role="button", timeout_s=15)
    if not clicked:
        clicked = try_click_semantic(page, "Continue", role="button", timeout_s=5)
    if not clicked:
        raise AssertionError(
            f"[{lang}] Could not click onboarding continue button. Labels: {all_labels(page)[:25]}"
        )
    print(f"[{lang}] Clicked onboarding continue; waiting for initial catalog rows...")
    rows = wait_for_left_pane_rows(page, min_rows=2, timeout_s=90)
    print(f"[{lang}] Initial catalog loaded ({rows} rows visible)")
    # Switch from smart default "Due" preset to "All" so the full library is visible.
    if try_click_semantic(page, cfg["preset_all"], exact=True, max_x=520, timeout_s=5):
        print(f"[{lang}] Selected preset {cfg['preset_all']!r}")
        page.wait_for_timeout(1000)
        wait_for_left_pane_rows(page, min_rows=2, timeout_s=45)
    elif try_click_semantic(page, cfg["reset_label"], exact=True, max_x=520, timeout_s=3):
        print(f"[{lang}] Clicked filter reset {cfg['reset_label']!r}")
        page.wait_for_timeout(1000)
        wait_for_left_pane_rows(page, min_rows=2, timeout_s=45)


def open_poem(page: Page, lang: str) -> tuple[str, list[str]]:
    cfg = LANG_CONFIG[lang]
    # Wait for catalog/FTS downloads before searching so title queries match reliably.
    wait_for_clean_ui(page, timeout_s=60)
    page.wait_for_timeout(800)

    def _search_and_open(query: str, title_candidates: list[str], verse_markers: list[str]) -> str | None:
        print(f"[{lang}] Searching for {query!r}...")
        type_in_search(page, query)
        page.wait_for_timeout(2000)
        if try_click_semantic(page, cfg["search_everywhere"], role="button", max_x=520, timeout_s=2):
            print(f"[{lang}] Clicked {cfg['search_everywhere']!r}")
            page.wait_for_timeout(1500)
        clicked = wait_and_click_left_row(page, title_candidates, timeout_s=45)
        if clicked:
            try:
                hit = wait_for_any_text(page, verse_markers, min_x=400, timeout_s=35)
                print(f"[{lang}] Poem verses loaded in reader (matched {hit!r})")
                return clicked
            except AssertionError:
                print(f"[{lang}] Clicked {clicked!r} but right-pane verses did not match {verse_markers!r}")
        return None

    for query, titles, verses in cfg["poem_attempts"]:
        opened = _search_and_open(query, titles, verses)
        if opened:
            if count_left_pane_rows(page) < 3:
                author_q = (
                    cfg["left_pane_fallback_author"]
                    if lang == "ru" and any(w in opened.lower() for w in ("зимнее", "чудное"))
                    else cfg["left_pane_after_open"]
                )
                print(f"[{lang}] Expanding left-pane results with author query {author_q!r}...")
                type_in_search(page, author_q)
                wait_for_clean_ui(page, timeout_s=20)
                page.wait_for_timeout(1500)
                if has_any_text(page, verses, min_x=400) is None:
                    print(f"[{lang}] Right pane cleared after author query; retrying {query!r}...")
                    reopened = _search_and_open(query, titles, verses)
                    if not reopened:
                        continue
                    opened = reopened
            return opened, verses

    if lang == "en":
        fallback_verses = ["midnight dreary", "Annabel Lee", "Eldorado", "Beloved"]
        type_in_search(page, "Edgar Allan Poe")
        page.wait_for_timeout(1800)
        if wait_and_click_left_row(page, ["poems"], timeout_s=5):
            page.wait_for_timeout(1500)
            opened = wait_and_click_left_row(page, ["The Raven", "Annabel Lee", "Eldorado", "TO F"], timeout_s=10)
            if opened:
                wait_for_any_text(page, fallback_verses, min_x=400, timeout_s=35)
                return opened, fallback_verses
    else:
        fallback_verses = ["фонарь, аптека", "бытие и сущее", "Незнакомка", "фонари"]
        type_in_search(page, "Александр Блок")
        page.wait_for_timeout(1800)
        if wait_and_click_left_row(page, ["стих", "poems", "Блок"], timeout_s=5):
            page.wait_for_timeout(1500)
            opened = wait_and_click_left_row(page, ["Ночь, улица", "Всё бытие", "Незнакомка"], timeout_s=10)
            if opened:
                wait_for_any_text(page, fallback_verses, min_x=400, timeout_s=35)
                return opened, fallback_verses

    sample = [
        n["label"] or n["text"]
        for n in semantics_snapshot(page)
        if n["width"] > 0 and n["left"] < 396 and n["top"] >= 205 and n["height"] < 160
    ]
    raise AssertionError(f"[{lang}] Could not open any target poem. Left rows: {sample[:15]}")


def capture_language(
    browser: Browser,
    url: str,
    out_dir: Path,
    lang: str,
    *,
    mobile_mode: str,
    preview_dir: Path | None,
) -> str:
    context = make_context(browser, lang)
    page = context.new_page()
    try:
        print(f"[{lang}] Navigating to {url}")
        page.goto(url, wait_until="load", timeout=60000)
        enable_semantics(page, timeout_s=45)
        complete_onboarding(page, lang)
        poem_title, verse_markers = open_poem(page, lang)
        wait_for_row_downloaded(page, poem_title, timeout_s=15)
        wait_for_clean_ui(page, timeout_s=60)
        hide_version_switcher(page)
        page.wait_for_timeout(800)

        row_count = count_left_pane_rows(page)
        if row_count < 3:
            raise AssertionError(
                f"[{lang}] Expected >= 3 left-pane rows before desktop capture, found {row_count}"
            )
        if has_any_text(page, verse_markers, min_x=400) is None:
            raise AssertionError(
                f"[{lang}] Right reader pane does not show expected verses {verse_markers!r} before desktop capture"
            )

        btn_labels = [
            n["label"] or n["text"]
            for n in semantics_snapshot(page)
            if n["role"] == "button" and (n["label"] or n["text"])
        ]
        print(f"[{lang}] Visible buttons: {btn_labels[:25]}")

        save_webp(
            page,
            out_dir / f"desktop-{lang}-light.webp",
            DESKTOP_TARGET_SIZE,
            preview_dir=preview_dir,
        )
        page.emulate_media(color_scheme="dark")
        wait_for_clean_ui(page, timeout_s=10)
        save_webp(
            page,
            out_dir / f"desktop-{lang}-dark.webp",
            DESKTOP_TARGET_SIZE,
            preview_dir=preview_dir,
        )

        # Switch to mobile viewport; optionally enter study mode if requested and available.
        page.set_viewport_size(MOBILE_VIEWPORT)
        page.wait_for_timeout(900)
        mobile_screen = mobile_mode
        if mobile_mode == "study":
            mobile_screen = "reader"
            cfg = LANG_CONFIG[lang]
            if try_click_semantic(page, cfg["add_to_study_label"], role="button", timeout_s=3):
                print(f"[{lang}] Clicked {cfg['add_to_study_label']!r}")
                page.wait_for_timeout(1200)
            if try_click_semantic(page, cfg["practice_label"], role="button", timeout_s=4):
                print(f"[{lang}] Clicked {cfg['practice_label']!r}")
                page.wait_for_timeout(1500)
                if has_any_text(page, cfg["study_mode_markers"]):
                    mobile_screen = "study"
        print(f"[{lang}] Mobile screen mode: {mobile_screen} (poem: {poem_title})")

        wait_for_clean_ui(page, timeout_s=15)
        save_webp(
            page,
            out_dir / f"mobile-{lang}-dark.webp",
            MOBILE_TARGET_SIZE,
            preview_dir=preview_dir,
        )
        page.emulate_media(color_scheme="light")
        wait_for_clean_ui(page, timeout_s=10)
        save_webp(
            page,
            out_dir / f"mobile-{lang}-light.webp",
            MOBILE_TARGET_SIZE,
            preview_dir=preview_dir,
        )
        return mobile_screen
    finally:
        context.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", default=DEFAULT_URL, help="Live Mneme web app URL.")
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=DEFAULT_OUT_DIR,
        help="Output directory for .webp screenshots.",
    )
    parser.add_argument(
        "--chrome",
        default=DEFAULT_CHROME,
        help="Path to Chromium/Chrome executable.",
    )
    parser.add_argument(
        "--preview-dir",
        type=Path,
        default=None,
        help="Optional directory to also write PNG copies for visual inspection.",
    )
    parser.add_argument(
        "--mobile-mode",
        choices=("library", "reader", "study"),
        default="library",
        help="Which mobile screen to capture: library (default), reader, or study.",
    )
    parser.add_argument(
        "--langs",
        default="en,ru",
        help="Comma-separated languages to capture (default: en,ru).",
    )
    args = parser.parse_args()

    from playwright.sync_api import sync_playwright

    langs = [x.strip() for x in args.langs.split(",") if x.strip()]
    results: dict[str, str] = {}
    with sync_playwright() as p:
        launch_kwargs: dict = {
            "headless": True,
            "args": [
                "--no-sandbox",
                "--disable-dev-shm-usage",
                "--disable-gpu-sandbox",
            ],
        }
        if args.chrome and Path(args.chrome).exists():
            launch_kwargs["executable_path"] = args.chrome
        browser = p.chromium.launch(**launch_kwargs)
        try:
            for lang in langs:
                results[lang] = capture_language(
                    browser,
                    args.url,
                    args.out_dir,
                    lang,
                    mobile_mode=args.mobile_mode,
                    preview_dir=args.preview_dir,
                )
        finally:
            browser.close()
    print(f"Summary mobile modes: {results}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
