#!/usr/bin/env python3
"""Generate canonical Mneme app icons and favicons from the master SVG.

Reads ``<g id="mneme-lyre">`` directly from ``assets/images/icon_foreground.svg``
and produces:
- ``assets/images/icon.svg`` (full-bleed master SVG)
- ``assets/images/icon_fg.png`` (1024x1024 opaque RGB)
- Android legacy ``mipmap-*/launcher_icon.png`` (opaque RGB)
- ``web/favicon.svg`` (dark-mode contrast-lifted squircle SVG)
- ``web/favicon.png`` (64x64 RGBA squircle)
- ``web/favicon.ico`` (multi-resolution 16/32/48 PNG-in-ICO)
- ``web/icons/apple-touch-icon.png`` (180x180 opaque RGB full-bleed)
- ``web/icons/Icon-192.png`` and ``Icon-512.png`` (RGBA squircle, purpose: any)
- ``web/icons/Icon-maskable-192.png`` and ``Icon-maskable-512.png``
  (opaque RGB full-bleed, 80% safe-zone scaling)

Requires one SVG rasterizer on ``PATH``: ``rsvg-convert`` (preferred),
``resvg``, ``inkscape``, or headless ``google-chrome``/``chromium``.
Pillow is used when available to guarantee opaque RGB PNGs (color type 2)
for Apple HIG and Play Store compliance.
"""

from __future__ import annotations

import shutil
import struct
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Iterable

REPO_ROOT = Path(__file__).resolve().parent.parent
MASTER_FG_SVG = REPO_ROOT / "assets" / "images" / "icon_foreground.svg"
MASTER_ICON_SVG = REPO_ROOT / "assets" / "images" / "icon.svg"

SVG_NS = "http://www.w3.org/2000/svg"
BRAND_BG = "#253668"
BRAND_BG_RGB = (0x25, 0x36, 0x68)
FAVICON_DARK_BG = "#334A8C"
SQUIRCLE_RADIUS = 14
OPTICAL_SHIFT_Y = 0.25
OPTICAL_CENTER_Y = 31.75
MASKABLE_SCALE = 0.82
ICO_SIZES = (16, 32, 48)


def extract_mark_inner_xml(svg_path: Path, group_id: str = "mneme-lyre") -> str:
    """Extract indented inner SVG markup from ``<g id=group_id>``."""
    ET.register_namespace("", SVG_NS)
    tree = ET.parse(svg_path)
    root = tree.getroot()
    group = None
    for elem in root.iter():
        tag = elem.tag.rsplit("}", 1)[-1]
        if tag == "g" and elem.attrib.get("id") == group_id:
            group = elem
            break
    if group is None:
        raise ValueError(f'Group id="{group_id}" not found in {svg_path}')

    lines: list[str] = []
    for child in group:
        raw = ET.tostring(child, encoding="unicode")
        # Strip redundant xmlns declaration injected per child element.
        raw = raw.replace(f' xmlns="{SVG_NS}"', "")
        # Normalize self-closing spacing for clean diffs.
        raw = raw.replace(" />", "/>")
        lines.append(f"    {raw.strip()}")
    return "\n".join(lines)


def build_full_bleed_svg(mark_inner: str, bg_color: str = BRAND_BG) -> str:
    """Build a 64x64 full-bleed opaque SVG template."""
    return (
        f'<svg xmlns="{SVG_NS}" viewBox="0 0 64 64" width="64" height="64">\n'
        f'  <rect width="64" height="64" fill="{bg_color}"/>\n'
        f'  <g id="mneme-lyre" transform="translate(0 {OPTICAL_SHIFT_Y})">\n'
        f"{mark_inner}\n"
        f"  </g>\n"
        f"</svg>\n"
    )


def build_squircle_svg(mark_inner: str, bg_color: str = BRAND_BG) -> str:
    """Build a 64x64 transparent-corner squircle SVG template."""
    return (
        f'<svg xmlns="{SVG_NS}" viewBox="0 0 64 64" width="64" height="64">\n'
        f'  <rect width="64" height="64" rx="{SQUIRCLE_RADIUS}" fill="{bg_color}"/>\n'
        f'  <g id="mneme-lyre" transform="translate(0 {OPTICAL_SHIFT_Y})">\n'
        f"{mark_inner}\n"
        f"  </g>\n"
        f"</svg>\n"
    )


def build_maskable_svg(
    mark_inner: str,
    bg_color: str = BRAND_BG,
    scale: float = MASKABLE_SCALE,
) -> str:
    """Build a 64x64 opaque maskable SVG scaled inside the 80% safe circle."""
    transform = (
        f"translate(32 32) scale({scale}) translate(-32 -{OPTICAL_CENTER_Y})"
    )
    return (
        f'<svg xmlns="{SVG_NS}" viewBox="0 0 64 64" width="64" height="64">\n'
        f'  <rect width="64" height="64" fill="{bg_color}"/>\n'
        f'  <g id="mneme-lyre" transform="{transform}">\n'
        f"{mark_inner}\n"
        f"  </g>\n"
        f"</svg>\n"
    )


def build_favicon_svg(
    mark_inner: str,
    light_bg: str = BRAND_BG,
    dark_bg: str = FAVICON_DARK_BG,
) -> str:
    """Build an adaptive SVG favicon with dark-mode background contrast lift."""
    return (
        f'<svg xmlns="{SVG_NS}" viewBox="0 0 64 64" width="64" height="64">\n'
        f"  <style>\n"
        f"    .bg {{ fill: {light_bg}; }}\n"
        f"    @media (prefers-color-scheme: dark) {{\n"
        f"      .bg {{ fill: {dark_bg}; }}\n"
        f"    }}\n"
        f"  </style>\n"
        f'  <rect class="bg" width="64" height="64" rx="{SQUIRCLE_RADIUS}"/>\n'
        f'  <g id="mneme-lyre" transform="translate(0 {OPTICAL_SHIFT_Y})">\n'
        f"{mark_inner}\n"
        f"  </g>\n"
        f"</svg>\n"
    )


def pack_ico(png_frames: Iterable[tuple[int, bytes]]) -> bytes:
    """Pack PNG-encoded square icon frames into a multi-resolution ICO file."""
    frames = list(png_frames)
    if not frames:
        raise ValueError("pack_ico requires at least one PNG frame")

    header = struct.pack("<HHH", 0, 1, len(frames))
    entries: list[bytes] = []
    payloads: list[bytes] = []
    offset = 6 + 16 * len(frames)

    for size, png_bytes in frames:
        if size <= 0 or size > 256:
            raise ValueError(f"Unsupported ICO frame size: {size}")
        dim = 0 if size == 256 else size
        entries.append(
            struct.pack(
                "<BBBBHHII",
                dim,
                dim,
                0,  # color palette count
                0,  # reserved
                1,  # color planes
                32,  # bits per pixel
                len(png_bytes),
                offset,
            )
        )
        payloads.append(png_bytes)
        offset += len(png_bytes)

    return header + b"".join(entries) + b"".join(payloads)


def find_rasterizer() -> str:
    """Return the first available SVG rasterizer binary name."""
    for candidate in (
        "rsvg-convert",
        "resvg",
        "inkscape",
        "google-chrome",
        "chromium",
        "chromium-browser",
    ):
        if shutil.which(candidate):
            return candidate
    raise RuntimeError(
        "No SVG rasterizer found. Install librsvg2-bin (rsvg-convert), "
        "resvg, inkscape, or google-chrome."
    )


def rasterize_svg(
    svg_text: str,
    size: int,
    out_path: Path,
    rasterizer: str,
    *,
    opaque_rgb: bool,
) -> None:
    """Rasterize SVG markup to PNG at ``size x size`` pixels."""
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        svg_file = tmp_dir / "icon.svg"
        svg_file.write_text(svg_text, encoding="utf-8")
        raw_png = tmp_dir / "raw.png"

        if rasterizer == "rsvg-convert":
            cmd = [
                rasterizer,
                "--width",
                str(size),
                "--height",
                str(size),
                "--output",
                str(raw_png),
                str(svg_file),
            ]
        elif rasterizer == "resvg":
            cmd = [
                rasterizer,
                "-w",
                str(size),
                "-h",
                str(size),
                str(svg_file),
                str(raw_png),
            ]
        elif rasterizer == "inkscape":
            cmd = [
                rasterizer,
                str(svg_file),
                "--export-type=png",
                f"--export-width={size}",
                f"--export-height={size}",
                f"--export-filename={raw_png}",
            ]
        else:
            html_file = tmp_dir / "icon.html"
            html_file.write_text(
                f"<!DOCTYPE html><html><head><style>"
                f"html,body{{margin:0;padding:0;width:{size}px;height:{size}px;"
                f"overflow:hidden;background:transparent;}}"
                f"svg{{display:block;width:{size}px;height:{size}px;}}"
                f"</style></head><body>{svg_text}</body></html>",
                encoding="utf-8",
            )
            cmd = [
                rasterizer,
                "--headless",
                "--no-sandbox",
                "--disable-gpu",
                "--default-background-color=00000000",
                f"--window-size={size},{size}",
                f"--screenshot={raw_png}",
                html_file.as_uri(),
            ]

        subprocess.run(cmd, check=True)
        _finalize_png(raw_png, out_path, opaque_rgb=opaque_rgb)


def _finalize_png(src_png: Path, dst_png: Path, *, opaque_rgb: bool) -> None:
    """Enforce opaque RGB (color type 2) or transparent RGBA (color type 6)."""
    try:
        from PIL import Image
    except ImportError:
        shutil.copyfile(src_png, dst_png)
        return

    with Image.open(src_png) as img:
        if opaque_rgb:
            rgba = img.convert("RGBA")
            base = Image.new("RGB", rgba.size, BRAND_BG_RGB)
            base.paste(rgba, mask=rgba.getchannel("A"))
            base.save(dst_png, format="PNG", optimize=True)
        else:
            rgba = img.convert("RGBA")
            rgba.save(dst_png, format="PNG", optimize=True)


def generate_all(repo_root: Path = REPO_ROOT) -> None:
    """Regenerate all canonical SVG, PNG, and ICO brand icon assets."""
    master_fg = repo_root / "assets" / "images" / "icon_foreground.svg"
    mark_inner = extract_mark_inner_xml(master_fg)

    full_bleed_svg = build_full_bleed_svg(mark_inner)
    squircle_svg = build_squircle_svg(mark_inner)
    maskable_svg = build_maskable_svg(mark_inner)
    favicon_svg = build_favicon_svg(mark_inner)

    (repo_root / "assets" / "images" / "icon.svg").write_text(
        full_bleed_svg, encoding="utf-8"
    )
    (repo_root / "web" / "favicon.svg").write_text(
        favicon_svg, encoding="utf-8"
    )

    rasterizer = find_rasterizer()
    print(f"Using SVG rasterizer: {rasterizer}")

    targets: list[tuple[Path, str, int, bool]] = [
        (repo_root / "assets" / "images" / "icon_fg.png", full_bleed_svg, 1024, True),
        (
            repo_root / "android/app/src/main/res/mipmap-mdpi/launcher_icon.png",
            full_bleed_svg,
            48,
            True,
        ),
        (
            repo_root / "android/app/src/main/res/mipmap-hdpi/launcher_icon.png",
            full_bleed_svg,
            72,
            True,
        ),
        (
            repo_root / "android/app/src/main/res/mipmap-xhdpi/launcher_icon.png",
            full_bleed_svg,
            96,
            True,
        ),
        (
            repo_root / "android/app/src/main/res/mipmap-xxhdpi/launcher_icon.png",
            full_bleed_svg,
            144,
            True,
        ),
        (
            repo_root / "android/app/src/main/res/mipmap-xxxhdpi/launcher_icon.png",
            full_bleed_svg,
            192,
            True,
        ),
        (repo_root / "web" / "favicon.png", squircle_svg, 64, False),
        (repo_root / "web" / "icons" / "apple-touch-icon.png", full_bleed_svg, 180, True),
        (repo_root / "web" / "icons" / "Icon-192.png", squircle_svg, 192, False),
        (repo_root / "web" / "icons" / "Icon-512.png", squircle_svg, 512, False),
        (
            repo_root / "web" / "icons" / "Icon-maskable-192.png",
            maskable_svg,
            192,
            True,
        ),
        (
            repo_root / "web" / "icons" / "Icon-maskable-512.png",
            maskable_svg,
            512,
            True,
        ),
    ]

    for out_path, svg_text, size, opaque_rgb in targets:
        rasterize_svg(svg_text, size, out_path, rasterizer, opaque_rgb=opaque_rgb)
        mode = "RGB" if opaque_rgb else "RGBA"
        print(f"  wrote {out_path.relative_to(repo_root)} ({size}x{size} {mode})")

    ico_frames: list[tuple[int, bytes]] = []
    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        for size in ICO_SIZES:
            frame_path = tmp_dir / f"favicon-{size}.png"
            rasterize_svg(squircle_svg, size, frame_path, rasterizer, opaque_rgb=False)
            ico_frames.append((size, frame_path.read_bytes()))

    ico_path = repo_root / "web" / "favicon.ico"
    ico_path.write_bytes(pack_ico(ico_frames))
    sizes_label = "/".join(str(s) for s in ICO_SIZES)
    print(f"  wrote {ico_path.relative_to(repo_root)} ({sizes_label} ICO)")


if __name__ == "__main__":
    generate_all()
