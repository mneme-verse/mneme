#!/usr/bin/env python3
"""Unit tests for tool/verify_android_artifact.py."""

from __future__ import annotations

import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tool"))

import verify_android_artifact as verifier  # noqa: E402


def _make_elf64(p_align: int = 0x4000, *, ei_class: int = 2, ei_data: int = 1) -> bytes:
    """Build a minimal synthetic ELF64 binary with one PT_LOAD segment."""
    ehdr = bytearray(64)
    ehdr[0:4] = b"\x7fELF"
    ehdr[4] = ei_class
    ehdr[5] = ei_data
    ehdr[6] = 1  # EV_CURRENT
    endian = "<" if ei_data == 1 else ">"
    struct.pack_into(endian + "H", ehdr, 16, 3)  # ET_DYN
    struct.pack_into(endian + "H", ehdr, 18, 183)  # EM_AARCH64
    struct.pack_into(endian + "I", ehdr, 20, 1)  # EV_CURRENT
    struct.pack_into(endian + "Q", ehdr, 32, 64)  # e_phoff
    struct.pack_into(endian + "H", ehdr, 52, 64)  # e_ehsize
    struct.pack_into(endian + "H", ehdr, 54, 56)  # e_phentsize
    struct.pack_into(endian + "H", ehdr, 56, 1)  # e_phnum

    phdr = bytearray(56)
    struct.pack_into(endian + "I", phdr, 0, 1)  # PT_LOAD
    struct.pack_into(endian + "I", phdr, 4, 5)  # PF_R | PF_X
    struct.pack_into(endian + "Q", phdr, 48, p_align)
    return bytes(ehdr) + bytes(phdr)


def _write_aligned_zip_entry(
    zf: zipfile.ZipFile,
    name: str,
    data: bytes,
    *,
    align: int | None = 16384,
    compress_type: int = zipfile.ZIP_STORED,
) -> None:
    """Write a ZIP entry, optionally padding its local extra field for alignment."""
    info = zipfile.ZipInfo(name)
    info.compress_type = compress_type
    if align is not None and compress_type == zipfile.ZIP_STORED:
        cur = zf.fp.tell()
        header_len = 30 + len(name.encode("utf-8"))
        rem = (cur + header_len) % align
        if rem != 0:
            pad = align - rem
            if pad < 4:
                pad += align
            info.extra = struct.pack("<HH", 0xD935, pad - 4) + (b"\x00" * (pad - 4))
    zf.writestr(info, data)


def _build_bundle(
    path: Path,
    *,
    libs: tuple[str, ...] = verifier.DEFAULT_REQUIRED_LIBS,
    abi: str = "arm64-v8a",
    extra_entries: dict[str, bytes] | None = None,
    p_align: int = 0x4000,
    signed: bool = True,
    align_zip: int | None = 16384,
    compress_type: int = zipfile.ZIP_STORED,
) -> Path:
    is_aab = path.suffix == ".aab"
    prefix = f"base/lib/{abi}/" if is_aab else f"lib/{abi}/"
    elf_bytes = _make_elf64(p_align)
    with zipfile.ZipFile(path, "w") as zf:
        for idx, lib in enumerate(libs):
            # Mix 0x4000 and 0x10000 for valid default alignment checks.
            payload = _make_elf64(0x10000) if (p_align == 0x4000 and idx == 0) else elf_bytes
            _write_aligned_zip_entry(
                zf,
                prefix + lib,
                payload,
                align=None if is_aab else align_zip,
                compress_type=compress_type,
            )
        if signed:
            zf.writestr("META-INF/MANIFEST.MF", b"Manifest-Version: 1.0\r\n")
            zf.writestr("META-INF/KEY0.SF", b"Signature-Version: 1.0\r\n")
            zf.writestr("META-INF/KEY0.RSA", b"fake-signature")
        for name, data in (extra_entries or {}).items():
            _write_aligned_zip_entry(
                zf,
                name,
                data,
                align=None if is_aab else align_zip,
                compress_type=compress_type,
            )
    return path


class VerifyAndroidArtifactTest(unittest.TestCase):
    def test_valid_signed_aab_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            aab = _build_bundle(Path(tmp) / "app.aab", signed=True)
            summary, errors = verifier.verify_artifact(aab, require_signed=True)
            self.assertEqual(errors, [])
            self.assertTrue(any("signed" in line for line in summary))

    def test_unsigned_aab_fails_when_require_signed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            aab = _build_bundle(Path(tmp) / "app.aab", signed=False)
            _, errors = verifier.verify_artifact(aab, require_signed=True)
            self.assertTrue(any("jarsigner" in err for err in errors), errors)

    def test_valid_aligned_apk_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apk = _build_bundle(Path(tmp) / "app.apk", signed=False, align_zip=16384)
            summary, errors = verifier.verify_artifact(apk)
            self.assertEqual(errors, [])
            self.assertTrue(summary)

    def test_compressed_so_in_apk_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apk = _build_bundle(
                Path(tmp) / "app.apk",
                signed=False,
                align_zip=None,
                compress_type=zipfile.ZIP_DEFLATED,
            )
            _, errors = verifier.verify_artifact(apk)
            self.assertTrue(any("uncompressed" in err for err in errors), errors)

    def test_misaligned_so_in_apk_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apk = _build_bundle(Path(tmp) / "app.apk", signed=False, align_zip=None)
            _, errors = verifier.verify_artifact(apk)
            self.assertTrue(any("not 16 KB aligned" in err for err in errors), errors)

    def test_missing_required_library_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            libs = tuple(l for l in verifier.DEFAULT_REQUIRED_LIBS if l != "libuccharan.so")
            aab = _build_bundle(Path(tmp) / "app.aab", libs=libs, signed=True)
            _, errors = verifier.verify_artifact(aab, require_signed=True)
            self.assertTrue(any("libuccharan.so" in err for err in errors), errors)

    def test_unexpected_abi_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            aab = _build_bundle(
                Path(tmp) / "app.aab",
                signed=True,
                extra_entries={"base/lib/armeabi-v7a/libextra.so": _make_elf64(0x4000)},
            )
            _, errors = verifier.verify_artifact(aab, require_signed=True)
            self.assertTrue(any("armeabi-v7a" in err for err in errors), errors)

    def test_4k_elf_alignment_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            aab = _build_bundle(Path(tmp) / "app.aab", p_align=0x1000, signed=True)
            _, errors = verifier.verify_artifact(aab, require_signed=True)
            self.assertTrue(any("not 16 KB aligned" in err for err in errors), errors)

    def test_cli_exit_codes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            good = _build_bundle(Path(tmp) / "good.aab", signed=True)
            bad = _build_bundle(Path(tmp) / "bad.aab", signed=False)
            self.assertEqual(verifier.main([str(good), "--require-signed"]), 0)
            self.assertEqual(verifier.main([str(bad), "--require-signed"]), 1)


if __name__ == "__main__":
    unittest.main()
