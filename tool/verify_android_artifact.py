#!/usr/bin/env python3
"""Verify Android APK/AAB native libraries, 16 KB page-size alignment, and signing.

Checks:
1. Valid ZIP archive (.apk or .aab).
2. Required native libraries present under lib/<abi>/ (APK) or base/lib/<abi>/ (AAB).
3. No unexpected ABIs packaged.
4. Every .so is little-endian ELF64 with all PT_LOAD segments aligned to 16 KB
   (p_align >= 16384 and p_align % 16384 == 0) for Android 15+ / Google Play.
5. For APKs, every .so entry is stored uncompressed and its payload offset in
   the ZIP file is aligned to 16 KB.
6. With --require-signed on AABs, verifies jarsigner metadata exists in META-INF/
   (MANIFEST.MF, *.SF, and *.RSA/*.EC/*.DSA).
"""

from __future__ import annotations

import argparse
import struct
import sys
import zipfile
from pathlib import Path

PAGE_SIZE_16K = 16384
PT_LOAD = 1
ELF_MAGIC = b"\x7fELF"
ELFCLASS64 = 2
ELFDATA2LSB = 1
ZIP_LOCAL_HEADER_MAGIC = b"PK\x03\x04"

DEFAULT_REQUIRED_LIBS = (
    "libtranscribe.so",
    "libggml.so",
    "libggml-base.so",
    "libggml-cpu.so",
    "libuccharan.so",
    "libflutter.so",
    "libapp.so",
)


def parse_elf64_load_alignments(data: bytes, label: str) -> list[int]:
    """Return PT_LOAD p_align values from a little-endian ELF64 binary."""
    if len(data) < 64 or data[:4] != ELF_MAGIC:
        raise ValueError(f"{label}: not a valid ELF binary")
    ei_class = data[4]
    ei_data = data[5]
    if ei_class != ELFCLASS64:
        raise ValueError(f"{label}: expected ELF64 (class=2), got class={ei_class}")
    if ei_data != ELFDATA2LSB:
        raise ValueError(
            f"{label}: expected little-endian ELF (data=1), got data={ei_data}"
        )

    e_phoff = struct.unpack_from("<Q", data, 32)[0]
    e_phentsize, e_phnum = struct.unpack_from("<HH", data, 54)
    if e_phnum == 0 or e_phentsize < 56:
        raise ValueError(
            f"{label}: invalid ELF64 program headers "
            f"(e_phoff={e_phoff}, e_phentsize={e_phentsize}, e_phnum={e_phnum})"
        )

    aligns: list[int] = []
    for idx in range(e_phnum):
        ph_off = e_phoff + idx * e_phentsize
        if ph_off + 56 > len(data):
            raise ValueError(
                f"{label}: truncated program header #{idx} at offset {ph_off}"
            )
        p_type = struct.unpack_from("<I", data, ph_off)[0]
        if p_type == PT_LOAD:
            p_align = struct.unpack_from("<Q", data, ph_off + 48)[0]
            aligns.append(p_align)

    if not aligns:
        raise ValueError(f"{label}: ELF64 contains no PT_LOAD segments")
    return aligns


def read_zip_data_offset(zip_path: Path, info: zipfile.ZipInfo) -> int:
    """Compute exact payload offset of a ZIP entry from its local file header."""
    with zip_path.open("rb") as f:
        f.seek(info.header_offset)
        header = f.read(30)
        if len(header) != 30 or header[:4] != ZIP_LOCAL_HEADER_MAGIC:
            raise ValueError(
                f"{info.filename}: invalid local ZIP header at offset {info.header_offset}"
            )
        fn_len, ex_len = struct.unpack_from("<HH", header, 26)
        return info.header_offset + 30 + fn_len + ex_len


def verify_artifact(
    artifact_path: Path,
    *,
    abi: str = "arm64-v8a",
    require_signed: bool = False,
    required_libs: tuple[str, ...] = DEFAULT_REQUIRED_LIBS,
) -> tuple[list[str], list[str]]:
    """Verify an APK or AAB file. Returns (summary_lines, error_lines)."""
    errors: list[str] = []
    summary: list[str] = []

    if not artifact_path.is_file():
        return summary, [f"Artifact not found: {artifact_path}"]

    suffix = artifact_path.suffix.lower()
    if suffix == ".apk":
        kind = "apk"
        lib_prefix = "lib/"
    elif suffix == ".aab":
        kind = "aab"
        lib_prefix = "base/lib/"
    else:
        return summary, [
            f"Unsupported artifact extension {artifact_path.suffix!r} (expected .apk or .aab)"
        ]

    try:
        zf = zipfile.ZipFile(artifact_path, "r")
    except zipfile.BadZipFile as exc:
        return summary, [f"Invalid ZIP archive {artifact_path}: {exc}"]

    with zf:
        infos = zf.infolist()
        so_entries: list[zipfile.ZipInfo] = []
        found_abis: set[str] = set()
        found_libs: set[str] = set()

        for info in infos:
            name = info.filename
            if not name.startswith(lib_prefix) or info.is_dir():
                continue
            rel = name[len(lib_prefix) :]
            parts = rel.split("/")
            if len(parts) < 2:
                continue
            entry_abi, filename = parts[0], parts[-1]
            found_abis.add(entry_abi)
            if filename.endswith(".so"):
                so_entries.append(info)
                if entry_abi == abi:
                    found_libs.add(filename)

        unexpected_abis = sorted(found_abis - {abi})
        if unexpected_abis:
            errors.append(
                f"Unexpected ABI(s) packaged under {lib_prefix}: {', '.join(unexpected_abis)} "
                f"(allowed: {abi})"
            )

        missing_libs = sorted(set(required_libs) - found_libs)
        if missing_libs:
            errors.append(
                f"Missing required native library(ies) in {lib_prefix}{abi}/: "
                f"{', '.join(missing_libs)}"
            )

        for info in sorted(so_entries, key=lambda i: i.filename):
            if info.filename.startswith(f"{lib_prefix}{abi}/"):
                try:
                    data = zf.read(info)
                    aligns = parse_elf64_load_alignments(data, info.filename)
                except ValueError as exc:
                    errors.append(str(exc))
                    continue

                bad_aligns = [
                    a for a in aligns if a < PAGE_SIZE_16K or a % PAGE_SIZE_16K != 0
                ]
                align_str = ", ".join(hex(a) for a in sorted(set(aligns)))
                if bad_aligns:
                    errors.append(
                        f"{info.filename}: PT_LOAD p_align not 16 KB aligned ({align_str})"
                    )
                else:
                    summary.append(f"  ELF ok: {info.filename} (PT_LOAD p_align={align_str})")

            if kind == "apk":
                if info.compress_type != zipfile.ZIP_STORED:
                    errors.append(
                        f"{info.filename}: must be stored uncompressed in APK for 16 KB alignment "
                        f"(compress_type={info.compress_type})"
                    )
                    continue
                try:
                    offset = read_zip_data_offset(artifact_path, info)
                except ValueError as exc:
                    errors.append(str(exc))
                    continue
                if offset % PAGE_SIZE_16K != 0:
                    errors.append(
                        f"{info.filename}: ZIP payload offset {offset} is not 16 KB aligned "
                        f"(mod 16384 = {offset % PAGE_SIZE_16K})"
                    )

        if require_signed and kind == "aab":
            meta_names = {
                info.filename.upper()
                for info in infos
                if info.filename.upper().startswith("META-INF/") and not info.is_dir()
            }
            has_manifest = "META-INF/MANIFEST.MF" in meta_names
            sf_files = sorted(n for n in meta_names if n.endswith(".SF"))
            sig_files = sorted(
                n for n in meta_names if n.endswith((".RSA", ".EC", ".DSA"))
            )
            if not (has_manifest and sf_files and sig_files):
                errors.append(
                    "AAB is missing jarsigner signature entries under META-INF/ "
                    f"(MANIFEST.MF={has_manifest}, .SF={len(sf_files)}, "
                    f".RSA/.EC/.DSA={len(sig_files)})"
                )
            else:
                summary.append(
                    f"  Signature ok: MANIFEST.MF, {sf_files[0]}, {sig_files[0]}"
                )

    if not errors:
        summary.insert(
            0,
            f"Verified {kind.upper()} {artifact_path.name}: ABI={abi}, "
            f"{len(found_libs)} native lib(s), 16 KB aligned"
            + (", signed" if (require_signed and kind == "aab") else ""),
        )
    return summary, errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path, help="Path to .apk or .aab artifact.")
    parser.add_argument(
        "--abi",
        default="arm64-v8a",
        help="Only allowed ABI under lib/ or base/lib/ (default: arm64-v8a).",
    )
    parser.add_argument(
        "--require-signed",
        action="store_true",
        help="Require jarsigner signature metadata in META-INF/ (enforced for .aab).",
    )
    args = parser.parse_args(argv)

    summary, errors = verify_artifact(
        args.artifact,
        abi=args.abi,
        require_signed=args.require_signed,
    )
    for line in summary:
        print(line)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
