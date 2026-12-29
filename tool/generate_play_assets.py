#!/usr/bin/env python3
"""Generate EN & RU Google Play Store graphic assets for Mneme.

Captures live Classic-theme screens from https://mneme-07u.pages.dev/main/ and
renders publication-grade RGB PNGs using self-hosted Cormorant Garamond / EB
Garamond fonts and the Mneme burgundy-and-gold lyre mark:

Per locale (`en-US`, `ru-RU`) under `docs/google-play/assets/<locale>/`:
  - feature-graphic.png  (1024x500 RGB PNG)
  - phone-01-reader.png  (1080x1920 RGB PNG)
  - phone-02-study.png   (1080x1920 RGB PNG)
  - phone-03-library.png (1080x1920 RGB PNG)
  - phone-04-dark.png    (1080x1920 RGB PNG)
  - tablet-01-light.png  (1920x1200 RGB PNG)
  - tablet-02-dark.png   (1920x1200 RGB PNG)
"""

from __future__ import annotations

import argparse
import array
import base64
import html
import io
import json
import math
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
import wave
from pathlib import Path
from typing import TYPE_CHECKING

from PIL import Image

if TYPE_CHECKING:
    from playwright.sync_api import Browser, BrowserContext, Page

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_URL = "https://mneme-07u.pages.dev/main/"
DEFAULT_OUT_DIR = ROOT / "docs" / "google-play" / "assets"
DEFAULT_CHROME = "/usr/bin/google-chrome"
FONTS_DIR = ROOT / "assets" / "fonts"
FAVICON_SVG = ROOT / "web" / "favicon.svg"
STORE_ICON_SRC = ROOT / "web" / "icons" / "Icon-512.png"
DEFAULT_EN_AUDIO = ROOT / "test" / "e2e" / "fixtures" / "the_raven_en.ogg"
DEFAULT_RU_AUDIO_URL = (
    "https://upload.wikimedia.org/wikipedia/commons/c/cd/"
    "Ru-%D0%92%D1%81%D1%91_%D0%B1%D1%8B%D1%82%D0%B8%D0%B5_%D0%B8_"
    "%D1%81%D1%83%D1%89%D0%B5%D0%B5_%D1%81%D0%BE%D0%B3%D0%BB%D0%B0%D1%81%D0%BD%D0%BE_"
    "%28%D0%91%D0%BB%D0%BE%D0%BA%29.ogg"
)

TABLET_VIEWPORT = {"width": 1280, "height": 800}
TABLET_DSF = 2.0  # 1280x800 @ 2x -> downscaled cleanly to 1920x1200; phone 390x844 @ 2x -> 780x1688
TABLET_SIZE = (1920, 1200)

PHONE_VIEWPORT = {"width": 390, "height": 844}
PHONE_DSF = 2.0

RECITATION_VIEWPORT = {"width": 390, "height": 600}
RECITATION_DSF = 2.0

FEATURE_SIZE = (1024, 500)
PHONE_FRAME_SIZE = (1080, 1920)

LOCALES = {
    "en-US": {
        "lang": "en",
        "locale": "en-US",
        "onboarding_title": "Select Language",
        "continue_prefix": "Continue",
        "preset_all": "All",
        "reset_label": "Reset",
        "search_everywhere": "Search everywhere",
        "add_to_study": "Add to study",
        "practice": "Practice",
        "study_markers": ["Again", "Good", "Easy", "Hard", "Reveal"],
        "attempts": [
            ("The Raven", ["The Raven"], ["midnight dreary", "Once upon"]),
            ("Annabel Lee", ["Annabel Lee"], ["Annabel Lee", "kingdom by the sea"]),
        ],
        "feature": {
            "headline": 'Memorize poetry<br><span class="accent">by heart</span>',
            "subtitle": "Offline voice recognition · FSRS spaced repetition",
            "chips": ["100% Offline", "Open Source", "RU & EN"],
        },
        "recitation": {
            "import_label": "Import",
            "text_mode_label": "Text",
            "title_label": "Title",
            "author_label": "Author",
            "year_label": "Year",
            "body_label": "Text",
            "save_label": "Save",
            "open_existing_label": "Open existing",
            "voice_tooltip": "Search or recite",
            "recite_chip_prefix": "Recite «",
            "reciting_markers": ["Search results", "Recite", "Listening…"],
            "listening_marker": "Listening…",
            "correct_re": r"(\d+)\s+correct",
            "poem_title": "The Raven",
            "poem_author": "Edgar Allan Poe",
            "poem_year": "1845",
            "poem_body": (
                "Once upon a midnight dreary, while I pondered, weak and weary,\n"
                "Over many a quaint and curious volume of forgotten lore—\n"
                "While I nodded, nearly napping, suddenly there came a tapping,\n"
                "As of some one gently rapping, rapping at my chamber door.\n"
                "\"'Tis some visitor,\" I muttered, \"tapping at my chamber door—\n"
                "Only this and nothing more.\""
            ),
            "poem_markers": ["midnight dreary", "forgotten lore"],
            "min_correct": 10,
            "max_duration_s": 20.0,
            "pad_trailing_s": 4.5,
        },
        "phones": {
            "phone-01-reader.png": {
                "theme": "light",
                "eyebrow": "Reader",
                "headline": "Distraction-free<br>poetry reading",
                "subline": "Crisp serif typography and warm paper themes.",
            },
            "phone-02-study.png": {
                "theme": "light",
                "eyebrow": "FSRS Study",
                "headline": "Learn stanza by<br>stanza with FSRS",
                "subline": "Progressive hints, voice checks, and smart intervals.",
            },
            "phone-03-library.png": {
                "theme": "light",
                "eyebrow": "Library",
                "headline": "Instant search across<br>classic libraries",
                "subline": "Find poems by title, author, line, or mood offline.",
            },
            "phone-04-dark.png": {
                "theme": "dark",
                "eyebrow": "Night Reading",
                "headline": "Warm Classic<br>dark mode",
                "subline": "Calm walnut palette crafted for evening study.",
            },
        },
    },
    "ru-RU": {
        "lang": "ru",
        "locale": "ru-RU",
        "onboarding_title": "Выберите язык",
        "continue_prefix": "Продолжить",
        "preset_all": "Все",
        "reset_label": "Сбросить",
        "search_everywhere": "Искать везде",
        "add_to_study": "Изучать",
        "practice": "Повторять",
        "study_markers": ["Снова", "Хорошо", "Легко", "Трудно", "Показать"],
        "attempts": [
            ("Зимнее утро", ["Зимнее утро"], ["Мороз и солнце"]),
            ("Я помню чудное мгновенье", ["Я помню чудное мгновенье"], ["чудное мгновенье"]),
        ],
        "feature": {
            "headline": 'Учите стихи<br><span class="accent">наизусть</span>',
            "subtitle": "Распознавание речи офлайн · Повторение FSRS",
            "chips": ["100% офлайн", "Open Source", "RU и EN"],
        },
        "recitation": {
            "import_label": "Импорт",
            "text_mode_label": "Текст",
            "title_label": "Название",
            "author_label": "Автор",
            "year_label": "Год",
            "body_label": "Текст",
            "save_label": "Сохранить",
            "open_existing_label": "Открыть существующее",
            "voice_tooltip": "Поиск или чтение наизусть",
            "recite_chip_prefix": "Наизусть: «",
            "reciting_markers": ["К результатам поиска", "Наизусть", "Слушаю…"],
            "listening_marker": "Слушаю…",
            "correct_re": r"(\d+)\s+верно",
            "poem_title": "Всё бытие и сущее согласно",
            "poem_author": "Александр Блок",
            "poem_year": "1901",
            "poem_body": (
                "Всё бытие и сущее согласно\n"
                "В великой, непрестанной тишине.\n"
                "Смотри туда участно, безучастно, —\n"
                "Мне всё равно — вселенная во мне.\n\n"
                "Я чувствую, и верую, и знаю,\n"
                "Сочувствием провидца не прельстишь.\n"
                "Я сам в себе с избытком заключаю\n"
                "Все те огни, какими ты горишь."
            ),
            "poem_markers": ["непрестанной тишине", "вселенная во мне"],
            "min_correct": 14,
            "max_duration_s": 28.0,
            "pad_trailing_s": 3.0,
        },
        "phones": {
            "phone-01-reader.png": {
                "theme": "light",
                "eyebrow": "Чтение",
                "headline": "Спокойное чтение<br>без лишнего",
                "subline": "Книжная антиква и тёплая палитра пергамента.",
            },
            "phone-02-study.png": {
                "theme": "light",
                "eyebrow": "Повторение FSRS",
                "headline": "Учите строфа за<br>строфой с FSRS",
                "subline": "Подсказки по тапу, проверка голосом и интервалы.",
            },
            "phone-03-library.png": {
                "theme": "light",
                "eyebrow": "Библиотека",
                "headline": "Мгновенный поиск<br>по классике",
                "subline": "По названию, автору, цитате или теме — офлайн.",
            },
            "phone-04-dark.png": {
                "theme": "dark",
                "eyebrow": "Тёмная тема",
                "headline": "Тёплая книжная<br>тёмная тема",
                "subline": "Комфортная ореховая палитра для вечернего чтения.",
            },
        },
    },
}


def _file_data_uri(path: Path, mime: str) -> str:
    b64 = base64.b64encode(path.read_bytes()).decode("ascii")
    return f"data:{mime};base64,{b64}"


def _build_font_css() -> str:
    faces = [
        ("Cormorant Garamond", 600, "normal", FONTS_DIR / "CormorantGaramond-SemiBold.ttf"),
        ("Cormorant Garamond", 700, "normal", FONTS_DIR / "CormorantGaramond-Bold.ttf"),
        ("EB Garamond", 400, "normal", FONTS_DIR / "EBGaramond-Regular.ttf"),
        ("EB Garamond", 400, "italic", FONTS_DIR / "EBGaramond-Italic.ttf"),
        ("EB Garamond", 600, "normal", FONTS_DIR / "EBGaramond-SemiBold.ttf"),
    ]
    out = []
    for family, weight, style, path in faces:
        uri = _file_data_uri(path, "font/ttf")
        out.append(
            f"@font-face {{ font-family: '{family}'; font-weight: {weight}; "
            f"font-style: {style}; src: url('{uri}') format('truetype'); }}"
        )
    return "\n".join(out)


def _save_rgb_png(png_bytes: bytes, out_path: Path, target_size: tuple[int, int]) -> None:
    img = Image.open(io.BytesIO(png_bytes)).convert("RGB")
    if img.size != target_size:
        img = img.resize(target_size, Image.Resampling.LANCZOS)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    img.save(out_path, format="PNG", optimize=True)
    print(f"Saved {out_path.relative_to(ROOT)} ({img.size[0]}x{img.size[1]}, {out_path.stat().st_size // 1024} KB)")


def enable_semantics(page: Page, timeout_s: float = 45.0) -> None:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if page.evaluate("() => document.querySelectorAll('flt-semantics').length > 0"):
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


def has_any_text(page: Page, substrings: list[str], *, min_x: float = 0.0) -> str | None:
    for n in semantics_snapshot(page):
        if n["width"] <= 0 or n["height"] <= 0 or n["left"] < min_x:
            continue
        s = (n["label"] or n["text"]).lower()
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
    sample = [(n["label"] or n["text"])[:60] for n in semantics_snapshot(page)[:20]]
    raise AssertionError(f"Timed out waiting for {substrings!r} (min_x={min_x}). Sample: {sample}")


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
        """() => Array.from(document.querySelectorAll('flt-semantics')).filter(e => {
            const r = e.getBoundingClientRect();
            const s = (e.getAttribute('aria-label') || e.textContent || '').trim();
            return s.length > 0 && r.left < 396 && r.top >= 205 && r.top < 730 && r.height >= 20 && r.height <= 160 && r.width >= 100;
        }).length"""
    )


def wait_for_left_pane_rows(page: Page, *, min_rows: int = 2, timeout_s: float = 90.0) -> int:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        count = count_left_pane_rows(page)
        if count >= min_rows:
            return count
        page.wait_for_timeout(500)
    raise AssertionError(f"Timed out waiting for >= {min_rows} left-pane rows")


def wait_for_clean_ui(page: Page, timeout_s: float = 60.0) -> None:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        has_progress = page.evaluate(
            """() => Array.from(document.querySelectorAll('flt-semantics[role="progressbar"]'))
                .some(e => {
                    const r = e.getBoundingClientRect();
                    return r.width > 0 && r.height > 0 && r.top < 64;
                })"""
        )
        if not has_progress:
            break
        page.wait_for_timeout(500)

    snack_deadline = time.monotonic() + 10.0
    while time.monotonic() < snack_deadline:
        has_snack = page.evaluate(
            """() => Array.from(document.querySelectorAll('flt-semantics')).some(e => {
                const r = e.getBoundingClientRect();
                const s = (e.getAttribute('aria-label') || e.textContent || '').trim().toLowerCase();
                return s && r.width > 0 && r.height > 0 && r.top > 690 && r.height < 120 &&
                    (s.includes('ready:') || s.includes('готово:') ||
                     s.includes('added to spaced') || s.includes('добавлено в'));
            })"""
        )
        if not has_snack:
            break
        page.wait_for_timeout(400)


def type_in_search(page: Page, query: str) -> None:
    page.mouse.click(180, 93)
    page.wait_for_timeout(200)
    page.keyboard.press("Control+a")
    page.keyboard.press("Backspace")
    page.wait_for_timeout(150)
    page.keyboard.type(query)
    page.wait_for_timeout(1000)


def wait_and_click_left_row(page: Page, title_candidates: list[str], *, timeout_s: float = 20.0) -> str | None:
    deadline = time.monotonic() + timeout_s
    low_candidates = [c.lower() for c in title_candidates]
    while time.monotonic() < deadline:
        hit = page.evaluate(
            """(candidates) => {
                const rows = Array.from(document.querySelectorAll('flt-semantics')).filter(e => {
                    const r = e.getBoundingClientRect();
                    const s = (e.getAttribute('aria-label') || e.textContent || '').trim();
                    return s.length > 0 && r.left < 396 && r.top >= 205 && r.top < 760 && r.height >= 36 && r.height <= 160 && r.width >= 180;
                });
                for (const c of candidates) {
                    const matched = rows.filter(e => (e.getAttribute('aria-label') || e.textContent || '').trim().toLowerCase().includes(c));
                    if (!matched.length) continue;
                    matched.sort((a, b) => {
                        const sa = (a.getAttribute('aria-label') || a.textContent || '').trim().toLowerCase().split('\\n')[0];
                        const sb = (b.getAttribute('aria-label') || b.textContent || '').trim().toLowerCase().split('\\n')[0];
                        const ra = sa === c ? 0 : (sa.startsWith(c) ? 1 : 2);
                        const rb = sb === c ? 0 : (sb.startsWith(c) ? 1 : 2);
                        return ra !== rb ? ra - rb : a.getBoundingClientRect().top - b.getBoundingClientRect().top;
                    });
                    const rawLabel = (matched[0].getAttribute('aria-label') || matched[0].textContent || '').trim();
                    const lines = rawLabel.split('\\n').map(s => s.trim()).filter(Boolean);
                    const matchedLine = lines.find(l => l.toLowerCase().includes(c)) || c;
                    const r = matched[0].getBoundingClientRect();
                    return {
                        label: matchedLine,
                        x: Math.min(r.left + 150, r.right - 20),
                        y: r.top + Math.min(28, r.height / 2),
                    };
                }
                return null;
            }""",
            low_candidates,
        )
        if hit:
            print(f"  Clicking row {hit['label']!r} at ({hit['x']:.0f}, {hit['y']:.0f})")
            page.mouse.click(hit["x"], hit["y"])
            return hit["label"]
        page.wait_for_timeout(400)
    return None


def scroll_pane_to_top(page: Page, x: float, y: float) -> None:
    page.mouse.move(x, y)
    for _ in range(6):
        page.mouse.wheel(0, -1600)
        page.wait_for_timeout(120)
    page.wait_for_timeout(600)


def make_context(browser: Browser, locale_key: str, viewport: dict, dsf: float) -> BrowserContext:
    cfg = LOCALES[locale_key]
    context = browser.new_context(
        locale=cfg["locale"],
        color_scheme="light",
        viewport=viewport,
        device_scale_factor=dsf,
    )
    prefs = {
        "flutter.theme_style": json.dumps("classic"),
        "flutter.theme_mode": json.dumps("system"),
        "flutter.app_locale": json.dumps(cfg["lang"]),
        "flutter.search_index_prompt_dismissed": "true",
        "flutter.search_copyright_hint_dismissed": "true",
    }
    init_js = "\n".join(
        f"try {{ localStorage.setItem({json.dumps(k)}, {json.dumps(v)}); }} catch (_) {{}}"
        for k, v in prefs.items()
    )
    context.add_init_script(init_js)
    return context


def capture_raw_screens(browser: Browser, url: str, out_dir: Path, locale_key: str) -> dict[str, bytes]:
    cfg = LOCALES[locale_key]
    context = make_context(browser, locale_key, TABLET_VIEWPORT, TABLET_DSF)
    page = context.new_page()
    try:
        print(f"[{locale_key}] Opening {url}")
        page.goto(url, wait_until="load", timeout=60000)
        enable_semantics(page, timeout_s=45)

        wait_for_any_text(page, [cfg["onboarding_title"], "Select Language", "Выберите язык"], timeout_s=45)
        hide_version_switcher(page)
        page.wait_for_timeout(400)
        if not try_click_semantic(page, cfg["continue_prefix"], role="button", timeout_s=15):
            raise AssertionError(f"[{locale_key}] Could not click onboarding continue")

        print(f"[{locale_key}] Waiting for catalog rows...")
        wait_for_left_pane_rows(page, min_rows=2, timeout_s=90)
        if try_click_semantic(page, cfg["preset_all"], exact=True, max_x=520, timeout_s=5):
            page.wait_for_timeout(1000)
            wait_for_left_pane_rows(page, min_rows=2, timeout_s=45)
        wait_for_clean_ui(page, timeout_s=60)
        page.wait_for_timeout(800)

        opened_title = None
        opened_query = None
        verse_markers: list[str] = []
        for query, titles, markers in cfg["attempts"]:
            print(f"[{locale_key}] Searching {query!r}...")
            type_in_search(page, query)
            page.wait_for_timeout(2000)
            if try_click_semantic(page, cfg["search_everywhere"], role="button", max_x=520, timeout_s=2):
                page.wait_for_timeout(1500)
            clicked = wait_and_click_left_row(page, titles, timeout_s=22)
            if clicked:
                try:
                    wait_for_any_text(page, markers, min_x=400, timeout_s=35)
                    opened_title = clicked
                    opened_query = query
                    verse_markers = markers
                    break
                except AssertionError:
                    pass
        if not opened_title:
            raise AssertionError(f"[{locale_key}] Failed to open poem")

        # Scroll reader cleanly to top so title, author, year, and opening stanza are visible.
        wait_for_clean_ui(page, timeout_s=20)
        scroll_pane_to_top(page, 850, 400)
        hide_version_switcher(page)
        page.wait_for_timeout(800)
        _save_rgb_png(
            page.screenshot(type="png"),
            out_dir / locale_key / "tablet-01-light.png",
            TABLET_SIZE,
        )

        page.emulate_media(color_scheme="dark")
        wait_for_clean_ui(page, timeout_s=10)
        scroll_pane_to_top(page, 850, 400)
        hide_version_switcher(page)
        page.wait_for_timeout(800)
        _save_rgb_png(
            page.screenshot(type="png"),
            out_dir / locale_key / "tablet-02-dark.png",
            TABLET_SIZE,
        )

        # Switch to phone viewport (390x844 @ 2x -> 780x1688).
        page.emulate_media(color_scheme="light")
        page.set_viewport_size(PHONE_VIEWPORT)
        page.wait_for_timeout(1200)
        wait_for_clean_ui(page, timeout_s=10)
        hide_version_switcher(page)
        if has_any_text(page, [cfg["add_to_study"], cfg["practice"]]):
            try_click_semantic(page, "Back", role="button", max_y=80, timeout_s=3)
            page.wait_for_timeout(800)

        # Open mobile full-screen ReaderPage for the chosen poem first.
        clicked_mobile = wait_and_click_left_row(page, [opened_title, opened_query or ""], timeout_s=10)
        if not clicked_mobile:
            raise AssertionError(f"[{locale_key}] Could not open {opened_title!r} on mobile")
        wait_for_any_text(page, [cfg["add_to_study"], cfg["practice"]] + verse_markers, timeout_s=25)
        page.wait_for_timeout(900)
        scroll_pane_to_top(page, 195, 450)
        hide_version_switcher(page)
        page.wait_for_timeout(800)
        raw_reader_light = page.screenshot(type="png")

        page.emulate_media(color_scheme="dark")
        page.wait_for_timeout(900)
        hide_version_switcher(page)
        raw_reader_dark = page.screenshot(type="png")

        # Return to light mode and enter Study/ChunkReviewPage via Add to study -> Practice.
        page.emulate_media(color_scheme="light")
        page.wait_for_timeout(700)
        added = try_click_semantic(page, cfg["add_to_study"], timeout_s=6)
        print(f"[{locale_key}] Clicked add_to_study ({cfg['add_to_study']!r}): {added}")
        page.wait_for_timeout(1400)
        practiced = try_click_semantic(page, cfg["practice"], timeout_s=6)
        print(f"[{locale_key}] Clicked practice ({cfg['practice']!r}): {practiced}")
        page.wait_for_timeout(1500)
        study_hit = has_any_text(page, cfg["study_markers"])
        if not study_hit:
            study_hit = wait_for_any_text(page, cfg["study_markers"], timeout_s=15)
        print(f"[{locale_key}] Study screen ready (matched {study_hit!r}); waiting for snackbar to clear...")
        # Ensure the "Added to spaced repetition" toast finishes auto-dismissing (4s default).
        page.wait_for_timeout(4500)
        wait_for_clean_ui(page, timeout_s=12)
        hide_version_switcher(page)
        page.wait_for_timeout(500)
        raw_study_light = page.screenshot(type="png")

        # Go back to mobile Library and clear search so all rows fill the screen cleanly.
        back_label = "Назад" if cfg["lang"] == "ru" else "Back"
        clear_label = "Очистить поиск" if cfg["lang"] == "ru" else "Clear search"
        for _ in range(2):
            if has_any_text(page, [cfg["preset_all"]], min_x=0) and not has_any_text(page, cfg["study_markers"]):
                break
            try_click_semantic(page, back_label, role="button", max_y=85, timeout_s=3)
            page.wait_for_timeout(800)
        if try_click_semantic(page, clear_label, role="button", max_y=160, timeout_s=4):
            page.wait_for_timeout(1200)
        wait_for_left_pane_rows(page, min_rows=4, timeout_s=20)
        wait_for_clean_ui(page, timeout_s=10)
        hide_version_switcher(page)
        page.wait_for_timeout(600)
        raw_library_light = page.screenshot(type="png")

        return {
            "library_light": raw_library_light,
            "reader_light": raw_reader_light,
            "reader_dark": raw_reader_dark,
            "study_light": raw_study_light,
        }
    finally:
        context.close()


def _trim_loop_silence(
    wav_path: Path,
    *,
    max_leading_s: float = 0.45,
    max_trailing_s: float = 0.95,
    rms_threshold: float = 0.005,
    frame_ms: int = 20,
) -> None:
    """Cap leading/trailing silence in a 16-bit mono PCM WAV file for looping fake mic capture."""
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
    end = min(len(samples), (last_active + 1) * frame_len + int(framerate * max_trailing_s))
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


def _decode_audio_to_temp_wav(src: Path, out_wav: Path, *, max_duration_s: float | None = None) -> Path:
    """Decode an audio file into a 16 kHz mono PCM16 WAV file for Chromium fake mic capture."""
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg:
        cmd = [ffmpeg, "-y", "-v", "error", "-i", str(src)]
        if max_duration_s is not None:
            cmd.extend(["-t", f"{max_duration_s:.2f}"])
        cmd.extend(["-ar", "16000", "-ac", "1", "-f", "wav", str(out_wav)])
        subprocess.run(cmd, check=True)
        _trim_loop_silence(out_wav)
        return out_wav

    import av

    max_samples = int(max_duration_s * 16000) if max_duration_s is not None else None
    samples = array.array("h")
    with av.open(str(src)) as container:
        stream = container.streams.audio[0]
        resampler = av.AudioResampler(format="s16", layout="mono", rate=16000)
        done = False
        for frame in container.decode(stream):
            for rframe in resampler.resample(frame):
                samples.frombytes(bytes(rframe.planes[0]))
                if max_samples is not None and len(samples) >= max_samples:
                    samples = samples[:max_samples]
                    done = True
                    break
            if done:
                break
        if not done:
            for rframe in resampler.resample(None):
                samples.frombytes(bytes(rframe.planes[0]))
                if max_samples is not None and len(samples) >= max_samples:
                    samples = samples[:max_samples]
                    break
    if sys.byteorder != "little":
        samples.byteswap()
    with wave.open(str(out_wav), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(16000)
        wf.writeframes(samples.tobytes())
    _trim_loop_silence(out_wav)
    return out_wav


def _download_temp_audio(url: str, dest: Path) -> Path:
    print(f"Downloading temporary audio from {url}")
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "MnemePlayAssets/1.0 (https://mneme-verse.github.io/; mneme-verse@proton.me)"
        },
    )
    with urllib.request.urlopen(req, timeout=60) as resp, dest.open("wb") as fh:
        shutil.copyfileobj(resp, fh)
    print(f"  Downloaded {dest.stat().st_size // 1024} KB -> {dest}")
    return dest


def _pad_trailing_silence(wav_path: Path, seconds: float) -> None:
    if seconds <= 0:
        return
    with wave.open(str(wav_path), "rb") as wf:
        params = wf.getparams()
        raw = wf.readframes(wf.getnframes())
    pad_frames = int(params.framerate * seconds)
    pad_bytes = b"\x00" * (pad_frames * params.nchannels * params.sampwidth)
    with wave.open(str(wav_path), "wb") as wf:
        wf.setparams(params)
        wf.writeframes(raw + pad_bytes)


def _prepare_recitation_wav(
    locale_key: str,
    tmp_dir: Path,
    audio_override: Path | None,
) -> Path:
    rcfg = LOCALES[locale_key]["recitation"]
    max_dur = rcfg["max_duration_s"]
    pad_s = rcfg.get("pad_trailing_s", 0.0)
    if audio_override is not None:
        src = audio_override
    elif locale_key == "en-US":
        src = DEFAULT_EN_AUDIO
    else:
        src = _download_temp_audio(DEFAULT_RU_AUDIO_URL, tmp_dir / f"{locale_key}.ogg")
    wav_path = tmp_dir / f"{locale_key}.wav"
    _decode_audio_to_temp_wav(src, wav_path, max_duration_s=max_dur)
    _pad_trailing_silence(wav_path, pad_s)
    return wav_path


def _fill_semantic_field(
    page: Page,
    label_substring: str,
    value: str,
    *,
    use_insert_text: bool = False,
    timeout_s: float = 10.0,
) -> None:
    deadline = time.monotonic() + timeout_s
    low = label_substring.lower()
    while time.monotonic() < deadline:
        hit = page.evaluate(
            """(subLow) => {
                const els = Array.from(document.querySelectorAll('flt-semantics, input, textarea'));
                const matches = els.filter(e => {
                    const tag = e.tagName.toLowerCase();
                    const role = e.getAttribute('role') || '';
                    const isInput = tag === 'input' || tag === 'textarea' || role === 'textbox';
                    if (!isInput) return false;
                    const label = (
                        (e.getAttribute('aria-label') || '') + ' ' +
                        (e.getAttribute('placeholder') || '') + ' ' +
                        (e.textContent || '')
                    ).trim().toLowerCase();
                    const r = e.getBoundingClientRect();
                    return r.width > 20 && r.height > 14 && label.includes(subLow);
                });
                if (!matches.length) return null;
                matches.sort((a, b) => {
                    const ra = a.getBoundingClientRect();
                    const rb = b.getBoundingClientRect();
                    return (ra.width * ra.height) - (rb.width * rb.height);
                });
                const r = matches[0].getBoundingClientRect();
                return { x: r.left + r.width / 2, y: r.top + Math.min(28, r.height / 2) };
            }""",
            low,
        )
        if hit:
            page.mouse.click(hit["x"], hit["y"])
            page.wait_for_timeout(180)
            page.keyboard.press("Control+a")
            page.keyboard.press("Backspace")
            page.wait_for_timeout(100)
            if use_insert_text:
                page.keyboard.insert_text(value)
            else:
                page.keyboard.type(value)
            page.wait_for_timeout(200)
            return
        page.wait_for_timeout(250)
    sample = [(n["label"] or n["text"])[:60] for n in semantics_snapshot(page)[:25]]
    raise AssertionError(f"Could not find input matching {label_substring!r}. Sample: {sample}")


def _max_audio_level(page: Page) -> float:
    return page.evaluate(
        """() => {
            const bars = Array.from(document.querySelectorAll('flt-semantics[role="progressbar"]'));
            let best = 0;
            for (const b of bars) {
                const r = b.getBoundingClientRect();
                if (r.width <= 0 || r.height <= 0 || r.top < 360) continue;
                const val = parseFloat(b.getAttribute('aria-valuenow') || '0');
                if (!Number.isNaN(val) && val > best) best = val;
            }
            return best;
        }"""
    )


def capture_recitation_screen(
    playwright,
    chrome_path: str | None,
    url: str,
    locale_key: str,
    wav_path: Path,
) -> bytes:
    """Capture a real live RecitationPage mobile screenshot driven by fake mic audio."""
    cfg = LOCALES[locale_key]
    rcfg = cfg["recitation"]
    launch_kwargs: dict = {
        "headless": True,
        "args": [
            "--use-fake-ui-for-media-stream",
            "--use-fake-device-for-media-stream",
            f"--use-file-for-fake-audio-capture={wav_path}",
            "--autoplay-policy=no-user-gesture-required",
            "--no-sandbox",
            "--disable-dev-shm-usage",
            "--disable-gpu-sandbox",
        ],
    }
    if chrome_path and Path(chrome_path).exists():
        launch_kwargs["executable_path"] = chrome_path

    browser = playwright.chromium.launch(**launch_kwargs)
    context = browser.new_context(
        permissions=["microphone"],
        locale=cfg["locale"],
        color_scheme="light",
        viewport=RECITATION_VIEWPORT,
        device_scale_factor=RECITATION_DSF,
    )
    prefs = {
        "flutter.theme_style": json.dumps("classic"),
        "flutter.theme_mode": json.dumps("light"),
        "flutter.app_locale": json.dumps(cfg["lang"]),
        "flutter.search_index_prompt_dismissed": "true",
        "flutter.search_copyright_hint_dismissed": "true",
    }
    init_js = "\n".join(
        f"try {{ localStorage.setItem({json.dumps(k)}, {json.dumps(v)}); }} catch (_) {{}}"
        for k, v in prefs.items()
    )
    context.add_init_script(init_js)
    page = context.new_page()
    try:
        print(f"[{locale_key}] Opening {url} for live recitation capture...")
        page.goto(url, wait_until="load", timeout=60000)
        enable_semantics(page, timeout_s=45)

        wait_for_any_text(page, [cfg["onboarding_title"], "Select Language", "Выберите язык"], timeout_s=45)
        hide_version_switcher(page)
        page.wait_for_timeout(400)
        if not try_click_semantic(page, cfg["continue_prefix"], role="button", timeout_s=15):
            raise AssertionError(f"[{locale_key}] Could not click onboarding continue")

        wait_for_any_text(page, [rcfg["import_label"]], timeout_s=45)
        page.wait_for_timeout(800)
        hide_version_switcher(page)

        print(f"[{locale_key}] Opening Import to add {rcfg['poem_title']!r}...")
        if not try_click_semantic(page, rcfg["import_label"], role="button", timeout_s=12):
            if not try_click_semantic(page, rcfg["import_label"], timeout_s=6):
                raise AssertionError(f"[{locale_key}] Could not click Import button")
        wait_for_any_text(page, [rcfg["save_label"]], timeout_s=15)
        page.wait_for_timeout(500)

        _fill_semantic_field(page, rcfg["title_label"], rcfg["poem_title"])
        _fill_semantic_field(page, rcfg["author_label"], rcfg["poem_author"])
        _fill_semantic_field(page, rcfg["year_label"], rcfg["poem_year"])

        # Switch editor to Text mode so the multiline poem body field is rendered.
        if try_click_semantic(page, rcfg["text_mode_label"], exact=True, timeout_s=5):
            page.wait_for_timeout(400)
        page.mouse.move(195, 380)
        page.mouse.wheel(0, 320)
        page.wait_for_timeout(300)
        _fill_semantic_field(page, rcfg["body_label"], rcfg["poem_body"], use_insert_text=True, timeout_s=12)

        print(f"[{locale_key}] Saving poem...")
        if not try_click_semantic(page, rcfg["save_label"], role="button", timeout_s=10):
            raise AssertionError(f"[{locale_key}] Could not click Save button")

        # Handle either direct ReaderPage open or duplicate-work dialog.
        deadline = time.monotonic() + 20
        opened = False
        while time.monotonic() < deadline:
            if has_any_text(page, rcfg["poem_markers"]):
                opened = True
                break
            if try_click_semantic(page, rcfg["open_existing_label"], role="button", timeout_s=0.6):
                page.wait_for_timeout(600)
                continue
            page.wait_for_timeout(300)
        if not opened:
            wait_for_any_text(page, rcfg["poem_markers"], timeout_s=15)
        wait_for_clean_ui(page, timeout_s=12)
        hide_version_switcher(page)
        page.wait_for_timeout(600)

        print(f"[{locale_key}] Launching targeted recitation...")
        if not try_click_semantic(page, rcfg["voice_tooltip"], role="button", timeout_s=12):
            if not try_click_semantic(page, rcfg["voice_tooltip"], timeout_s=5):
                raise AssertionError(f"[{locale_key}] Could not click voice mic button")

        def _has_exact(targets: list[str]) -> bool:
            target_set = {t.lower() for t in targets}
            for n in semantics_snapshot(page):
                if n["width"] <= 0 or n["height"] <= 0:
                    continue
                val = (n["label"] or n["text"]).strip().lower()
                if val in target_set:
                    return True
            return False

        # ActionChip ("Recite «...»") renders with role="checkbox" on Flutter Web.
        escalate_deadline = time.monotonic() + 35
        while time.monotonic() < escalate_deadline:
            if _has_exact(rcfg["reciting_markers"]):
                break
            if try_click_semantic(page, rcfg["recite_chip_prefix"], timeout_s=0.8):
                page.wait_for_timeout(350)
                continue
            page.wait_for_timeout(200)

        print(f"[{locale_key}] Waiting for speech model download/init and Listening…...")
        listen_deadline = time.monotonic() + 180
        while time.monotonic() < listen_deadline:
            if _has_exact([rcfg["listening_marker"]]):
                break
            page.wait_for_timeout(250)
        else:
            sample = [(n["label"] or n["text"])[:60] for n in semantics_snapshot(page)[:25]]
            raise AssertionError(
                f"[{locale_key}] Timed out waiting for exact {rcfg['listening_marker']!r}. "
                f"Sample: {sample}"
            )
        print(f"[{locale_key}] Listening! Waiting for real sherpa-onnx matches...")

        correct_pattern = re.compile(rcfg["correct_re"], re.IGNORECASE)
        score_pattern = re.compile(r"\b(\d{1,3})%")
        match_deadline = time.monotonic() + 90
        best_correct = 0
        best_score = 0
        last_log = 0.0
        while time.monotonic() < match_deadline:
            snap = semantics_snapshot(page)
            labels = [(n["label"] or n["text"]) for n in snap]
            joined = " ".join(labels)
            correct_val = 0
            score_val = 0
            for lbl in labels:
                m = correct_pattern.search(lbl)
                if m:
                    correct_val = max(correct_val, int(m.group(1)))
                sm = score_pattern.search(lbl)
                if sm:
                    score_val = max(score_val, int(sm.group(1)))
            if correct_val > best_correct:
                best_correct = correct_val
                best_score = score_val
            now = time.monotonic()
            if now - last_log >= 5.0:
                print(
                    f"[{locale_key}]   live correct={best_correct} score={score_val}% "
                    f"(target>={rcfg['min_correct']})"
                )
                last_log = now
            if "%" in joined and best_correct >= rcfg["min_correct"]:
                best_score = score_val
                break
            page.wait_for_timeout(200)

        if best_correct < rcfg["min_correct"]:
            sample = [(n["label"] or n["text"])[:60] for n in semantics_snapshot(page)[:25]]
            raise AssertionError(
                f"[{locale_key}] Recitation only matched {best_correct} words "
                f"(expected >= {rcfg['min_correct']}). Sample: {sample}"
            )
        print(f"[{locale_key}] Matched {best_correct} words ({best_score}%)! Framing capture...")

        # Reset any auto-scroll from RecitationPage so the title, score chips,
        # and green matched verse lines frame cleanly in 390x600.
        page.mouse.move(195, 260)
        for _ in range(3):
            page.mouse.wheel(0, -600)
            page.wait_for_timeout(80)
        page.wait_for_timeout(350)

        # Wait up to 2.0s so the live audio level bar is visibly active.
        level_deadline = time.monotonic() + 2.0
        while time.monotonic() < level_deadline:
            if _max_audio_level(page) > 0.12:
                break
            page.wait_for_timeout(80)

        hide_version_switcher(page)
        page.wait_for_timeout(120)
        return page.screenshot(type="png")
    finally:
        context.close()
        browser.close()


def render_feature_graphic(
    browser: Browser,
    locale_key: str,
    font_css: str,
    lyre_uri: str,
    recitation_png: bytes,
    out_path: Path,
) -> None:
    cfg = LOCALES[locale_key]["feature"]
    recitation_uri = "data:image/png;base64," + base64.b64encode(recitation_png).decode("ascii")
    chips_html = "".join(
        f'<span class="chip">{html.escape(c)}</span>' for c in cfg["chips"]
    )
    h1_size = "60px" if locale_key == "en-US" else "58px"
    doc = f"""<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<style>
{font_css}
* {{ box-sizing: border-box; }}
html, body {{
  margin: 0;
  padding: 0;
  width: 1024px;
  height: 500px;
  overflow: hidden;
  background: #2C0B13;
  color: #FCF7EC;
  font-family: 'EB Garamond', Georgia, serif;
}}
.canvas {{
  position: relative;
  width: 1024px;
  height: 500px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 0 58px 0 60px;
  background:
    radial-gradient(ellipse 46% 90% at 76% 52%, rgba(243, 220, 168, 0.22), transparent 68%),
    radial-gradient(ellipse 55% 70% at 14% 12%, rgba(132, 34, 54, 0.42), transparent 65%),
    linear-gradient(135deg, #5C1626 0%, #3F0E19 52%, #23090F 100%);
}}
.frame-border {{
  position: absolute;
  inset: 14px;
  border: 1px solid rgba(243, 220, 168, 0.22);
  border-radius: 6px;
  pointer-events: none;
}}
.waves {{
  position: absolute;
  right: -20px;
  top: 0;
  width: 520px;
  height: 500px;
  pointer-events: none;
}}
.copy {{
  position: relative;
  z-index: 2;
  width: 515px;
  display: flex;
  flex-direction: column;
  gap: 17px;
}}
.brand {{
  display: flex;
  align-items: center;
  gap: 14px;
}}
.brand img {{
  width: 50px;
  height: 50px;
  border-radius: 11px;
  border: 1px solid rgba(243, 220, 168, 0.32);
  box-shadow: 0 8px 22px rgba(0, 0, 0, 0.38);
}}
.wordmark {{
  font-family: 'Cormorant Garamond', Georgia, serif;
  font-size: 33px;
  font-weight: 700;
  letter-spacing: 0.02em;
  color: #FCF7EC;
}}
h1 {{
  margin: 2px 0 0;
  font-family: 'Cormorant Garamond', Georgia, serif;
  font-size: {h1_size};
  font-weight: 700;
  line-height: 1.03;
  letter-spacing: -0.012em;
  color: #FCF7EC;
  text-shadow: 0 2px 16px rgba(0, 0, 0, 0.24);
}}
h1 .accent {{
  color: #F3DCA8;
}}
.subtitle {{
  margin: 0;
  font-family: 'EB Garamond', Georgia, serif;
  font-size: 22px;
  line-height: 1.32;
  color: #E7D8C3;
}}
.chips {{
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 4px;
}}
.chip {{
  padding: 6px 14px;
  border-radius: 999px;
  border: 1px solid rgba(243, 220, 168, 0.34);
  background: rgba(252, 247, 236, 0.08);
  color: #F6E6C2;
  font-family: -apple-system, 'Segoe UI', sans-serif;
  font-size: 13px;
  font-weight: 600;
  letter-spacing: 0.02em;
}}
.phone-wrap {{
  position: relative;
  z-index: 2;
  display: flex;
  align-items: center;
  justify-content: center;
  flex-shrink: 0;
}}
.phone {{
  width: 294px;
  padding: 6px;
  border-radius: 30px;
  background: #1D1612;
  border: 1px solid rgba(243, 220, 168, 0.38);
  box-shadow:
    0 26px 56px rgba(10, 3, 5, 0.56),
    0 8px 20px rgba(10, 3, 5, 0.36),
    0 0 0 1px rgba(255, 248, 226, 0.08) inset;
}}
.phone img {{
  display: block;
  width: 100%;
  border-radius: 24px;
}}
</style>
</head>
<body>
  <div class="canvas">
    <div class="frame-border"></div>
    <svg class="waves" viewBox="0 0 520 500" fill="none" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
      <circle cx="304" cy="250" r="168" stroke="rgba(243,220,168,0.16)" stroke-width="1.2"/>
      <circle cx="304" cy="250" r="210" stroke="rgba(243,220,168,0.11)" stroke-width="1.1"/>
      <circle cx="304" cy="250" r="254" stroke="rgba(243,220,168,0.07)" stroke-width="1"/>
      <circle cx="304" cy="250" r="298" stroke="rgba(243,220,168,0.045)" stroke-width="1"/>
    </svg>
    <div class="copy">
      <div class="brand">
        <img src="{lyre_uri}" alt="Mneme">
        <span class="wordmark">Mneme</span>
      </div>
      <h1>{cfg['headline']}</h1>
      <p class="subtitle">{html.escape(cfg['subtitle'])}</p>
      <div class="chips">{chips_html}</div>
    </div>
    <div class="phone-wrap">
      <div class="phone">
        <img src="{recitation_uri}" alt="Mneme Recitation">
      </div>
    </div>
  </div>
</body>
</html>"""
    ctx = browser.new_context(viewport={"width": 1024, "height": 500}, device_scale_factor=2)
    page = ctx.new_page()
    try:
        page.set_content(doc, wait_until="load")
        page.wait_for_timeout(300)
        _save_rgb_png(page.screenshot(type="png"), out_path, FEATURE_SIZE)
    finally:
        ctx.close()


def render_phone_card(
    browser: Browser,
    font_css: str,
    meta: dict,
    screen_png: bytes,
    out_path: Path,
) -> None:
    is_dark = meta["theme"] == "dark"
    bg = "#1A1511" if is_dark else "#F7F1E3"
    fg = "#EFE6D6" if is_dark else "#241C15"
    muted = "#C4B5A0" if is_dark else "#574A3D"
    eyebrow_color = "#E49AA6" if is_dark else "#661B2A"
    bezel = "#332A22" if is_dark else "#241C15"
    bezel_border = "#5A4A3B" if is_dark else "#463A2F"
    glow = (
        "radial-gradient(ellipse 75% 45% at 50% 0%, rgba(122, 36, 52, 0.22), transparent 70%)"
        if is_dark
        else "radial-gradient(ellipse 75% 45% at 50% 0%, rgba(255, 253, 248, 0.9), transparent 70%)"
    )
    screen_uri = "data:image/png;base64," + base64.b64encode(screen_png).decode("ascii")
    doc = f"""<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<style>
{font_css}
* {{ box-sizing: border-box; }}
html, body {{
  margin: 0;
  padding: 0;
  width: 1080px;
  height: 1920px;
  overflow: hidden;
  background: {bg};
  color: {fg};
  font-family: 'EB Garamond', Georgia, serif;
}}
.canvas {{
  width: 1080px;
  height: 1920px;
  display: flex;
  flex-direction: column;
  align-items: center;
  padding: 96px 76px 0;
  background: {glow}, {bg};
}}
.header {{
  text-align: center;
  max-width: 900px;
  margin-bottom: 64px;
}}
.eyebrow {{
  margin: 0 0 18px;
  font-family: -apple-system, 'Segoe UI', sans-serif;
  font-size: 22px;
  font-weight: 700;
  letter-spacing: 0.14em;
  text-transform: uppercase;
  color: {eyebrow_color};
}}
h1 {{
  margin: 0 0 20px;
  font-family: 'Cormorant Garamond', Georgia, serif;
  font-size: 86px;
  font-weight: 700;
  line-height: 1.04;
  letter-spacing: -0.015em;
  color: {fg};
}}
.subline {{
  margin: 0;
  font-family: 'EB Garamond', Georgia, serif;
  font-size: 34px;
  line-height: 1.35;
  color: {muted};
}}
.phone {{
  width: 688px;
  padding: 16px;
  border-radius: 62px;
  background: {bezel};
  border: 2px solid {bezel_border};
  box-shadow: 0 36px 84px rgba(0, 0, 0, {'0.52' if is_dark else '0.24'}), 0 6px 18px rgba(0, 0, 0, {'0.35' if is_dark else '0.10'});
}}
.phone img {{
  display: block;
  width: 100%;
  border-radius: 48px;
}}
</style>
</head>
<body>
  <div class="canvas">
    <div class="header">
      <p class="eyebrow">{html.escape(meta['eyebrow'])}</p>
      <h1>{meta['headline']}</h1>
      <p class="subline">{html.escape(meta['subline'])}</p>
    </div>
    <div class="phone">
      <img src="{screen_uri}" alt="Mneme Screenshot">
    </div>
  </div>
</body>
</html>"""
    ctx = browser.new_context(viewport={"width": 1080, "height": 1920}, device_scale_factor=1)
    page = ctx.new_page()
    try:
        page.set_content(doc, wait_until="load")
        page.wait_for_timeout(300)
        _save_rgb_png(page.screenshot(type="png"), out_path, PHONE_FRAME_SIZE)
    finally:
        ctx.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", default=DEFAULT_URL, help="Live Mneme web app URL.")
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR, help="Output assets directory.")
    parser.add_argument("--chrome", default=DEFAULT_CHROME, help="Path to Chromium/Chrome executable.")
    parser.add_argument("--locales", default="en-US,ru-RU", help="Comma-separated locales.")
    parser.add_argument(
        "--only-feature",
        action="store_true",
        help="Regenerate only feature-graphic.png using live RecitationPage captures.",
    )
    parser.add_argument(
        "--en-audio",
        type=Path,
        default=None,
        help="Optional override path for EN recitation audio fixture.",
    )
    parser.add_argument(
        "--ru-audio",
        type=Path,
        default=None,
        help="Optional override path for RU recitation audio fixture.",
    )
    args = parser.parse_args()

    font_css = _build_font_css()
    lyre_uri = _file_data_uri(FAVICON_SVG, "image/svg+xml")
    locales = [x.strip() for x in args.locales.split(",") if x.strip()]
    audio_overrides = {"en-US": args.en_audio, "ru-RU": args.ru_audio}

    from playwright.sync_api import sync_playwright

    if not args.only_feature:
        args.out_dir.mkdir(parents=True, exist_ok=True)
        icon_dest = args.out_dir / "icon-512.png"
        shutil.copy2(STORE_ICON_SRC, icon_dest)
        print(f"Copied {icon_dest.relative_to(ROOT)} (512x512, {icon_dest.stat().st_size // 1024} KB)")

    with tempfile.TemporaryDirectory(prefix="mneme_play_audio_") as tmp:
        tmp_dir = Path(tmp)
        wav_by_locale = {
            locale_key: _prepare_recitation_wav(
                locale_key,
                tmp_dir,
                audio_overrides.get(locale_key),
            )
            for locale_key in locales
        }

        with sync_playwright() as p:
            launch_kwargs: dict = {
                "headless": True,
                "args": ["--no-sandbox", "--disable-dev-shm-usage", "--disable-gpu-sandbox"],
            }
            if args.chrome and Path(args.chrome).exists():
                launch_kwargs["executable_path"] = args.chrome
            browser = p.chromium.launch(**launch_kwargs)
            try:
                for locale_key in locales:
                    loc_dir = args.out_dir / locale_key
                    recitation_png = capture_recitation_screen(
                        p,
                        args.chrome,
                        args.url,
                        locale_key,
                        wav_by_locale[locale_key],
                    )
                    render_feature_graphic(
                        browser,
                        locale_key,
                        font_css,
                        lyre_uri,
                        recitation_png,
                        loc_dir / "feature-graphic.png",
                    )
                    if args.only_feature:
                        continue
                    raw = capture_raw_screens(browser, args.url, args.out_dir, locale_key)
                    mapping = {
                        "phone-01-reader.png": raw["reader_light"],
                        "phone-02-study.png": raw["study_light"],
                        "phone-03-library.png": raw["library_light"],
                        "phone-04-dark.png": raw["reader_dark"],
                    }
                    for filename, img_bytes in mapping.items():
                        render_phone_card(
                            browser,
                            font_css,
                            LOCALES[locale_key]["phones"][filename],
                            img_bytes,
                            loc_dir / filename,
                        )
            finally:
                browser.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
