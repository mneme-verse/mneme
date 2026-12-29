#!/usr/bin/env python3
"""Validation tests for Google Play Store listings and graphic assets."""

from __future__ import annotations

import os
import struct
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PLAY_DIR = ROOT / "docs" / "google-play"
LISTINGS_DIR = PLAY_DIR / "listings"
ASSETS_DIR = PLAY_DIR / "assets"
CANONICAL_ICON = ROOT / "web" / "icons" / "Icon-512.png"

LOCALES = ("en-US", "ru-RU")
PHONE_FILES = (
    "phone-01-reader.png",
    "phone-02-study.png",
    "phone-03-library.png",
    "phone-04-dark.png",
)
TABLET_FILES = ("tablet-01-light.png", "tablet-02-dark.png")

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
PNG_COLOR_TYPE_RGB = 2


def _read_png_ihdr(path: Path) -> tuple[int, int, int]:
    """Read (width, height, color_type) from a PNG file's IHDR chunk."""
    with path.open("rb") as fh:
        header = fh.read(26)
    if len(header) < 26:
        raise AssertionError(f"{path} is truncated ({len(header)} bytes)")
    if header[:8] != PNG_SIGNATURE:
        raise AssertionError(f"{path} does not start with a valid PNG signature")
    if header[12:16] != b"IHDR":
        raise AssertionError(f"{path} is missing IHDR chunk")
    width, height = struct.unpack(">II", header[16:24])
    color_type = header[25]
    return width, height, color_type


class PlayAssetsValidationTest(unittest.TestCase):
    def test_submission_guide_contains_required_metadata(self) -> None:
        guide = (PLAY_DIR / "README.md").read_text(encoding="utf-8")
        for needle in (
            "io.github.mneme_verse.mneme",
            "https://mneme-verse.github.io/privacy/",
            "mneme-verse@proton.me",
            "FOREGROUND_SERVICE_MICROPHONE",
            "FOREGROUND_SERVICE_DATA_SYNC",
        ):
            self.assertIn(needle, guide, f"Missing {needle!r} in docs/google-play/README.md")
        self.assertNotIn("com.mnemeverse", guide)

    def test_listing_character_limits(self) -> None:
        limits = {
            "title.txt": (1, 30),
            "short_description.txt": (1, 80),
            "full_description.txt": (100, 4000),
            "release_notes.txt": (10, 500),
        }
        for locale in LOCALES:
            loc_dir = LISTINGS_DIR / locale
            for filename, (min_len, max_len) in limits.items():
                path = loc_dir / filename
                self.assertTrue(path.is_file(), f"Missing listing file: {path}")
                text = path.read_text(encoding="utf-8").strip()
                self.assertGreaterEqual(
                    len(text),
                    min_len,
                    f"{path} too short ({len(text)} < {min_len})",
                )
                self.assertLessEqual(
                    len(text),
                    max_len,
                    f"{path} exceeds Google Play limit ({len(text)} > {max_len}): {text!r}",
                )

    def test_icon_dimensions_and_size(self) -> None:
        self.assertTrue(CANONICAL_ICON.is_file(), f"Missing {CANONICAL_ICON}")
        self.assertLess(CANONICAL_ICON.stat().st_size, 1_000_000)
        width, height, _color_type = _read_png_ihdr(CANONICAL_ICON)
        self.assertEqual((width, height), (512, 512))

    def test_locale_graphic_assets(self) -> None:
        require_assets = os.environ.get("MNEME_REQUIRE_PLAY_ASSETS", "").lower() in (
            "1",
            "true",
            "yes",
        )
        if not ASSETS_DIR.is_dir() and not require_assets:
            self.skipTest(
                "docs/google-play/assets/ not generated locally "
                "(run tool/generate_play_assets.py)"
            )

        icon_path = ASSETS_DIR / "icon-512.png"
        self.assertTrue(icon_path.is_file(), f"Missing {icon_path}")
        self.assertLess(icon_path.stat().st_size, 1_000_000)
        width, height, _color_type = _read_png_ihdr(icon_path)
        self.assertEqual((width, height), (512, 512))

        for locale in LOCALES:
            loc_dir = ASSETS_DIR / locale

            fg = loc_dir / "feature-graphic.png"
            self.assertTrue(fg.is_file(), f"Missing {fg}")
            self.assertLess(fg.stat().st_size, 15_000_000)
            width, height, color_type = _read_png_ihdr(fg)
            self.assertEqual(color_type, PNG_COLOR_TYPE_RGB, f"{fg} must be RGB (no alpha)")
            self.assertEqual((width, height), (1024, 500))

            for name in PHONE_FILES:
                path = loc_dir / name
                self.assertTrue(path.is_file(), f"Missing {path}")
                self.assertLess(path.stat().st_size, 8_000_000)
                width, height, color_type = _read_png_ihdr(path)
                self.assertEqual(color_type, PNG_COLOR_TYPE_RGB, f"{path} must be RGB (no alpha)")
                self.assertEqual((width, height), (1080, 1920))

            for name in TABLET_FILES:
                path = loc_dir / name
                self.assertTrue(path.is_file(), f"Missing {path}")
                self.assertLess(path.stat().st_size, 8_000_000)
                width, height, color_type = _read_png_ihdr(path)
                self.assertEqual(color_type, PNG_COLOR_TYPE_RGB, f"{path} must be RGB (no alpha)")
                self.assertEqual((width, height), (1920, 1200))


if __name__ == "__main__":
    unittest.main()
