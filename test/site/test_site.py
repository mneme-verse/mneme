#!/usr/bin/env python3
"""Static validation tests for the Mneme website under site/."""

from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "site"

FORBIDDEN_EXTERNAL_HOSTS = (
    "fonts.googleapis.com",
    "fonts.gstatic.com",
    "googletagmanager.com",
    "google-analytics.com",
    "cdn.jsdelivr.net",
    "unpkg.com",
)


def _extract_lang_keys(js_text: str, lang: str) -> set[str]:
    marker = f"    {lang}: {{"
    start = js_text.find(marker)
    if start == -1:
        raise AssertionError(f"Could not find {lang!r} block in site/assets/site.js")
    end_marker = "\n    },\n" if lang == "en" else "\n    },\n  };"
    end = js_text.find(end_marker, start)
    if end == -1:
        raise AssertionError(f"Could not find end of {lang!r} block in site.js")
    block = js_text[start:end]
    return set(re.findall(r"^\s{6}([a-zA-Z0-9_]+):", block, re.MULTILINE))


class SiteValidationTest(unittest.TestCase):
    def test_required_files_exist(self) -> None:
        required = (
            SITE / ".nojekyll",
            SITE / "index.html",
            SITE / "privacy" / "index.html",
            SITE / "assets" / "styles.css",
            SITE / "assets" / "site.js",
            SITE / "assets" / "favicon.svg",
            SITE / "assets" / "icon-512.png",
            SITE / "assets" / "fonts" / "CormorantGaramond-Regular.ttf",
            SITE / "assets" / "fonts" / "CormorantGaramond-SemiBold.ttf",
            SITE / "assets" / "fonts" / "CormorantGaramond-Bold.ttf",
            SITE / "assets" / "fonts" / "EBGaramond-Regular.ttf",
            SITE / "assets" / "fonts" / "EBGaramond-Italic.ttf",
            SITE / "assets" / "fonts" / "EBGaramond-SemiBold.ttf",
        )
        for path in required:
            self.assertTrue(path.exists(), f"Missing required file: {path}")

        screenshots = tuple(
            SITE / "assets" / "screenshots" / f"{device}-{lang}-{theme}.webp"
            for device in ("desktop", "mobile")
            for lang in ("en", "ru")
            for theme in ("light", "dark")
        )
        for shot in screenshots:
            self.assertTrue(shot.exists(), f"Missing screenshot: {shot}")
            size = shot.stat().st_size
            self.assertGreater(size, 30_000, f"Screenshot too small ({size} bytes): {shot}")
            self.assertLess(size, 600_000, f"Screenshot too large ({size} bytes): {shot}")

        favicon_svg = (SITE / "assets" / "favicon.svg").read_text(encoding="utf-8")
        self.assertIn("mneme-lyre", favicon_svg, "site/assets/favicon.svg must use the Mneme lyre mark")

    def test_single_h1_per_page(self) -> None:
        for html_path in (SITE / "index.html", SITE / "privacy" / "index.html"):
            html = html_path.read_text(encoding="utf-8")
            h1_matches = re.findall(r"<h1\b[^>]*>", html, re.IGNORECASE)
            self.assertEqual(
                len(h1_matches),
                1,
                f"Expected exactly 1 <h1> in {html_path}, found {len(h1_matches)}",
            )

    def test_local_links_and_assets_resolve(self) -> None:
        for html_path in (SITE / "index.html", SITE / "privacy" / "index.html"):
            html = html_path.read_text(encoding="utf-8")
            for attr, target in re.findall(r'\b(href|src)="([^"]+)"', html):
                if target.startswith(("http://", "https://", "mailto:", "#")):
                    continue
                rel = target.split("#", 1)[0].split("?", 1)[0]
                if not rel or rel == "./":
                    continue
                resolved = (html_path.parent / rel).resolve()
                self.assertTrue(
                    resolved.exists(),
                    f"Broken local {attr} in {html_path}: {target!r} -> {resolved}",
                )

        css_path = SITE / "assets" / "styles.css"
        css = css_path.read_text(encoding="utf-8")
        for font_ref in re.findall(r"url\(['\"]?([^'\")]+)['\"]?\)", css):
            if font_ref.startswith(("http://", "https://", "data:")):
                continue
            resolved = (css_path.parent / font_ref).resolve()
            self.assertTrue(
                resolved.exists(),
                f"Broken CSS url() in {css_path}: {font_ref!r} -> {resolved}",
            )

    def test_no_external_cdns_or_trackers(self) -> None:
        for path in (
            SITE / "index.html",
            SITE / "privacy" / "index.html",
            SITE / "assets" / "styles.css",
            SITE / "assets" / "site.js",
        ):
            content = path.read_text(encoding="utf-8")
            for host in FORBIDDEN_EXTERNAL_HOSTS:
                self.assertNotIn(
                    host,
                    content,
                    f"Forbidden third-party host {host!r} found in {path}",
                )

    def test_required_links_present(self) -> None:
        landing = (SITE / "index.html").read_text(encoding="utf-8")
        privacy = (SITE / "privacy" / "index.html").read_text(encoding="utf-8")

        self.assertIn("https://mneme-07u.pages.dev", landing)
        self.assertIn("https://github.com/mneme-verse/mneme", landing)
        self.assertIn('href="privacy/"', landing)
        self.assertIn("mneme-verse@proton.me", landing)

        self.assertIn("mneme-verse@proton.me", privacy)
        self.assertIn("io.github.mneme_verse.mneme", privacy)
        self.assertIn("https://github.com/mneme-verse/mneme/issues", privacy)

    def test_i18n_keys_parity(self) -> None:
        js = (SITE / "assets" / "site.js").read_text(encoding="utf-8")
        en_keys = _extract_lang_keys(js, "en")
        ru_keys = _extract_lang_keys(js, "ru")

        self.assertEqual(
            en_keys,
            ru_keys,
            f"EN/RU translation key mismatch: "
            f"only EN={sorted(en_keys - ru_keys)}, "
            f"only RU={sorted(ru_keys - en_keys)}",
        )

        used_keys: set[str] = set()
        for html_path in (SITE / "index.html", SITE / "privacy" / "index.html"):
            html = html_path.read_text(encoding="utf-8")
            used_keys.update(re.findall(r'data-i18n="([^"]+)"', html))
            used_keys.update(re.findall(r'data-i18n-aria="([^"]+)"', html))
            used_keys.update(re.findall(r'data-i18n-alt="([^"]+)"', html))

        missing_en = sorted(used_keys - en_keys)
        missing_ru = sorted(used_keys - ru_keys)
        self.assertEqual(missing_en, [], f"Missing EN i18n keys: {missing_en}")
        self.assertEqual(missing_ru, [], f"Missing RU i18n keys: {missing_ru}")

    def test_capture_script_helpers_and_primary_queries(self) -> None:
        import importlib.util

        script_path = ROOT / "tool" / "capture_site_screenshots.py"
        spec = importlib.util.spec_from_file_location("capture_site_screenshots", script_path)
        assert spec is not None and spec.loader is not None
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)

        cases = [
            ("Not downloaded\nTHE RAVEN.\nEdgar Allan Poe", "THE RAVEN."),
            ("Не скачано\nЗимнее утро\nАлександр Сергеевич Пушкин", "Зимнее утро"),
            ("In study\nThe Raven", "The Raven"),
            ("На изучении\nЗимнее утро", "Зимнее утро"),
            ("My\nCustom Poem", "Custom Poem"),
            ("Моё\nСвоё стихотворение", "Своё стихотворение"),
            ("THE RAVEN.\nEdgar Allan Poe", "THE RAVEN."),
            ("Not downloaded", "Not downloaded"),
            ("", ""),
        ]
        for raw, expected in cases:
            self.assertEqual(module.extract_poem_title_line(raw), expected, f"Failed for {raw!r}")

        self.assertEqual(module.LANG_CONFIG["en"]["poem_attempts"][0][0], "The Raven")
        self.assertEqual(module.LANG_CONFIG["ru"]["poem_attempts"][0][0], "Зимнее утро")

    def test_site_workflow_refreshes_after_web_deploy(self) -> None:
        workflow = (ROOT / ".github" / "workflows" / "site.yaml").read_text(encoding="utf-8")
        self.assertIn("workflow_run:", workflow)
        self.assertIn("- web", workflow)
        self.assertIn("- main", workflow)
        self.assertIn("actions: read", workflow)
        self.assertIn("refresh_screenshots:", workflow)
        self.assertIn("deploy-production", workflow)
        self.assertIn("tool/capture_site_screenshots.py", workflow)


if __name__ == "__main__":
    unittest.main()
