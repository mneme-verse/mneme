"""Stdlib-only integrity tests for generated Mneme brand icon assets."""

from __future__ import annotations

import json
import struct
import sys
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(REPO_ROOT / "tool"))

import generate_icons  # noqa: E402

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def _read_png_ihdr(path: Path) -> tuple[int, int, int]:
    """Return ``(width, height, color_type)`` from a PNG file's IHDR chunk."""
    data = path.read_bytes()
    if data[:8] != PNG_SIGNATURE:
        raise AssertionError(f"{path} is not a valid PNG")
    length, chunk_type = struct.unpack(">I4s", data[8:16])
    if chunk_type != b"IHDR" or length != 13:
        raise AssertionError(f"{path} has invalid IHDR chunk")
    width, height, _bit_depth, color_type = struct.unpack(">IIBB", data[16:26])
    return width, height, color_type


def _parse_ico_sizes(data: bytes) -> list[tuple[int, int, int, int]]:
    """Return list of ``(width, height, planes, bit_count)`` ICO entries."""
    reserved, ico_type, count = struct.unpack("<HHH", data[:6])
    if reserved != 0 or ico_type != 1:
        raise AssertionError(
            f"Invalid ICO header: reserved={reserved}, type={ico_type}"
        )
    entries: list[tuple[int, int, int, int]] = []
    for i in range(count):
        base = 6 + i * 16
        w, h, _colors, _res, planes, bit_count, size, offset = struct.unpack(
            "<BBBBHHII", data[base : base + 16]
        )
        width = 256 if w == 0 else w
        height = 256 if h == 0 else h
        payload = data[offset : offset + size]
        if payload[:8] != PNG_SIGNATURE:
            raise AssertionError(f"ICO frame {i} is not a PNG payload")
        entries.append((width, height, planes, bit_count))
    return entries


class TestGenerateIcons(unittest.TestCase):
    """Verify generator helpers and all committed icon deliverables."""

    def test_pack_ico_builds_valid_multi_res_header(self) -> None:
        fake_png = PNG_SIGNATURE + b"\x00" * 16
        blob = generate_icons.pack_ico(
            [(16, fake_png), (32, fake_png), (48, fake_png)]
        )
        entries = _parse_ico_sizes(blob)
        self.assertEqual(
            entries,
            [(16, 16, 1, 32), (32, 32, 1, 32), (48, 48, 1, 32)],
        )

    def test_pack_ico_rejects_empty_frames(self) -> None:
        with self.assertRaises(ValueError):
            generate_icons.pack_ico([])

    def test_master_and_favicon_svgs_are_valid(self) -> None:
        for rel in (
            "assets/images/icon_foreground.svg",
            "assets/images/icon.svg",
            "web/favicon.svg",
        ):
            path = REPO_ROOT / rel
            self.assertTrue(path.is_file(), f"Missing SVG: {rel}")
            root = ET.parse(path).getroot()
            self.assertEqual(root.attrib.get("viewBox"), "0 0 64 64", rel)

        favicon_svg_text = (REPO_ROOT / "web/favicon.svg").read_text(
            encoding="utf-8"
        )
        self.assertIn("prefers-color-scheme: dark", favicon_svg_text)

    def test_png_dimensions_and_color_types(self) -> None:
        expected = [
            ("assets/images/icon_fg.png", 1024, 1024, 2),
            ("android/app/src/main/res/mipmap-mdpi/launcher_icon.png", 48, 48, 2),
            ("android/app/src/main/res/mipmap-hdpi/launcher_icon.png", 72, 72, 2),
            ("android/app/src/main/res/mipmap-xhdpi/launcher_icon.png", 96, 96, 2),
            (
                "android/app/src/main/res/mipmap-xxhdpi/launcher_icon.png",
                144,
                144,
                2,
            ),
            (
                "android/app/src/main/res/mipmap-xxxhdpi/launcher_icon.png",
                192,
                192,
                2,
            ),
            ("web/favicon.png", 64, 64, 6),
            ("web/icons/apple-touch-icon.png", 180, 180, 2),
            ("web/icons/Icon-192.png", 192, 192, 6),
            ("web/icons/Icon-512.png", 512, 512, 6),
            ("web/icons/Icon-maskable-192.png", 192, 192, 2),
            ("web/icons/Icon-maskable-512.png", 512, 512, 2),
        ]
        for rel, exp_w, exp_h, exp_color_type in expected:
            path = REPO_ROOT / rel
            self.assertTrue(path.is_file(), f"Missing PNG: {rel}")
            width, height, color_type = _read_png_ihdr(path)
            self.assertEqual(
                (width, height, color_type),
                (exp_w, exp_h, exp_color_type),
                f"Unexpected IHDR for {rel}",
            )

    def test_favicon_ico_contains_expected_sizes(self) -> None:
        ico_path = REPO_ROOT / "web/favicon.ico"
        self.assertTrue(ico_path.is_file())
        entries = _parse_ico_sizes(ico_path.read_bytes())
        self.assertEqual([(e[0], e[1]) for e in entries], [(16, 16), (32, 32), (48, 48)])

    def test_web_manifest_icons_exist_with_split_purposes(self) -> None:
        manifest_path = REPO_ROOT / "web/manifest.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        icons = manifest.get("icons", [])
        self.assertTrue(icons)
        for entry in icons:
            purpose = entry.get("purpose", "")
            self.assertNotIn("any maskable", purpose)
            self.assertIn(purpose, {"any", "maskable"})
            icon_path = REPO_ROOT / "web" / entry["src"]
            self.assertTrue(icon_path.is_file(), f"Missing manifest icon: {icon_path}")

    def test_android_icon_and_splash_xmls_parse(self) -> None:
        xml_files = (
            "android/app/src/main/res/drawable/ic_launcher_foreground.xml",
            "android/app/src/main/res/drawable/ic_launcher_monochrome.xml",
            "android/app/src/main/res/drawable/ic_launch_image.xml",
            "android/app/src/main/res/mipmap-anydpi-v26/launcher_icon.xml",
            "android/app/src/main/res/drawable/launch_background.xml",
            "android/app/src/main/res/drawable-v21/launch_background.xml",
            "android/app/src/main/res/values/colors.xml",
            "android/app/src/main/res/values-v31/styles.xml",
            "android/app/src/main/res/values-night-v31/styles.xml",
        )
        for rel in xml_files:
            path = REPO_ROOT / rel
            self.assertTrue(path.is_file(), f"Missing XML: {rel}")
            ET.parse(path)


if __name__ == "__main__":
    unittest.main()
