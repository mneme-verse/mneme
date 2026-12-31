#!/usr/bin/env python3
"""Offline license compliance checker for Mneme.

Validates that all Dart/Flutter dependencies, locked ML models, license files,
web/R2 model sync mappings, and git submodules comply with the project's
Apache-2.0 and app-store distribution policy. Uses only the Python standard
library and makes zero network requests.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from urllib.parse import unquote, urlparse

ALLOWED_CODE_LICENSES = frozenset(
    {
        "MIT",
        "BSD-2-Clause",
        "BSD-3-Clause",
        "Apache-2.0",
        "ISC",
        "Zlib",
        "Unlicense",
        "CC0-1.0",
    }
)

# Explicit exceptions for weak-copyleft packages that are not linked into
# Android/iOS/Web artifacts.
ALLOWLISTED_PACKAGE_EXCEPTIONS: dict[str, str] = {
    "dbus": "MPL-2.0",  # Linux-only transitive dep of wakelock_plus.
    "nm": "MPL-2.0",  # Linux-only transitive dep of connectivity_plus.
}

ALLOWED_MODEL_LICENSES = frozenset(
    {
        "MIT",
        "Apache-2.0",
        "BSD-2-Clause",
        "BSD-3-Clause",
        "OpenMDW-1.1",
        "CC0-1.0",
        "CC-BY-4.0",
    }
)

ALLOWED_DATA_LICENSES = frozenset({"Unicode-3.0"})

ALLOWED_SUBMODULES: dict[str, str] = {
    "third_party/transcribe.cpp": "MIT",
    "third_party/uccharan": "Apache-2.0",
}

LICENSE_FILE_PREFIXES = ("LICENSE", "COPYING", "UNLICENSE")
MIN_LICENSE_BYTES = 100


def _normalize_text(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip().lower()


def classify_license(text: str) -> str:
    """Classifies a license file's text into a canonical short identifier."""
    full = _normalize_text(text)
    if not full:
        return "EMPTY"
    head = _normalize_text(text[:1200])

    if (
        "openmdw" in full
        or "open model data weights" in full
        or "open model weights license" in full
        or "model weights agreement" in full
    ):
        return "OpenMDW-1.1"

    # Check MPL before GPL/LGPL because MPL-2.0 references them in Section 1.12
    # ("Secondary Licenses").
    if "mozilla public license" in head:
        return "MPL-2.0" if "version 2.0" in head else "MPL"

    if "gnu affero general public license" in head:
        return "AGPL"
    if (
        "gnu lesser general public license" in head
        or "gnu library general public license" in head
    ):
        return "LGPL"
    if "gnu general public license" in head:
        return "GPL"

    if "creative commons" in head:
        if "noncommercial" in head or "-nc" in head:
            return "CC-NC"
        if "sharealike" in head or "by-sa" in head:
            return "CC-BY-SA"
        if "cc0" in head or "zero" in head:
            return "CC0-1.0"
        if "attribution 4.0" in head or "by 4.0" in head:
            return "CC-BY-4.0"
        return "CC-OTHER"

    if "apache license" in head and "version 2.0" in head:
        return "Apache-2.0"
    if "unicode license v3" in head or "unicode, inc. license agreement" in head:
        return "Unicode-3.0"
    if "mit license" in head or (
        "permission is hereby granted, free of charge" in full
        and 'provided "as is"' in full
    ):
        return "MIT"
    if (
        "isc license" in head
        or "permission to use, copy, modify, and/or distribute this software" in full
    ):
        return "ISC"
    if "redistribution and use in source and binary forms" in full:
        if "neither the name of" in full or "names of its contributors" in full:
            return "BSD-3-Clause"
        return "BSD-2-Clause"
    if (
        "the unlicense" in head
        or "this is free and unencumbered software released into the public domain"
        in full
    ):
        return "Unlicense"
    if (
        "zlib" in head
        or "this software is provided 'as-is', without any express or implied" in full
    ):
        return "Zlib"

    # Fallback full-body scan in case copyright headers exceed 1200 chars.
    if "gnu affero general public license" in full:
        return "AGPL"
    if "mozilla public license" not in full:
        if "gnu lesser general public license" in full:
            return "LGPL"
        if "gnu general public license" in full:
            return "GPL"
    if "creative commons" in full:
        if "sharealike" in full:
            return "CC-BY-SA"
        if "noncommercial" in full:
            return "CC-NC"

    return "UNKNOWN"


def _find_license_files(directory: Path, *, check_parents: bool = False) -> list[Path]:
    if directory.exists():
        matches = sorted(
            entry
            for entry in directory.iterdir()
            if entry.is_file() and entry.name.upper().startswith(LICENSE_FILE_PREFIXES)
        )
        if matches:
            return matches
    if check_parents:
        for parent in (directory.parent, directory.parent.parent):
            cand = parent / "LICENSE"
            if cand.is_file():
                return [cand]
    return []


def _resolve_package_root(repo_root: Path, root_uri: str) -> Path:
    if root_uri.startswith("file://"):
        parsed = urlparse(root_uri)
        return Path(unquote(parsed.path))
    return (repo_root / ".dart_tool" / root_uri).resolve()


def check_pub_packages(repo_root: Path) -> tuple[list[str], int]:
    """Verifies every package in .dart_tool/package_config.json."""
    config_path = repo_root / ".dart_tool" / "package_config.json"
    if not config_path.is_file():
        return (
            [
                f"Missing {config_path}. Run `flutter pub get` before running "
                "tool/check_licenses.py."
            ],
            0,
        )

    data = json.loads(config_path.read_text(encoding="utf-8"))
    packages = data.get("packages", [])
    errors: list[str] = []

    for pkg in packages:
        name = pkg.get("name", "<unknown>")
        root_uri = pkg.get("rootUri", "")
        root = _resolve_package_root(repo_root, root_uri)
        lic_files = _find_license_files(root, check_parents=True)
        if not lic_files:
            errors.append(
                f"pub package '{name}': no LICENSE/COPYING/UNLICENSE file found at {root}"
            )
            continue

        lic_path = lic_files[0]
        text = lic_path.read_text(encoding="utf-8", errors="replace")
        detected = classify_license(text)
        if detected in ALLOWED_CODE_LICENSES:
            continue
        if ALLOWLISTED_PACKAGE_EXCEPTIONS.get(name) == detected:
            continue
        errors.append(
            f"pub package '{name}': disallowed or unrecognized license '{detected}' "
            f"({lic_path})"
        )

    return errors, len(packages)


def check_bundled_data_licenses(repo_root: Path) -> tuple[list[str], set[Path], int]:
    """Verifies license files for bundled Unicode CLDR RBNF data."""
    rbnf_dir = repo_root / "assets" / "rbnf"
    if not rbnf_dir.is_dir() or not any(rbnf_dir.glob("*.json")):
        return [], set(), 0

    lic_path = (repo_root / "docs" / "licenses" / "Unicode-3.0.txt").resolve()
    referenced = {lic_path}
    errors: list[str] = []
    if not lic_path.is_file():
        errors.append(
            "assets/rbnf/: missing bundled CLDR license file "
            "docs/licenses/Unicode-3.0.txt"
        )
        return errors, referenced, 1

    size = lic_path.stat().st_size
    if size < MIN_LICENSE_BYTES:
        errors.append(
            "docs/licenses/Unicode-3.0.txt: suspiciously short "
            f"({size} bytes < {MIN_LICENSE_BYTES})"
        )
        return errors, referenced, 1

    detected = classify_license(lic_path.read_text(encoding="utf-8", errors="replace"))
    if detected not in ALLOWED_DATA_LICENSES:
        errors.append(
            "docs/licenses/Unicode-3.0.txt: expected bundled data license in "
            f"{sorted(ALLOWED_DATA_LICENSES)}, found '{detected}'"
        )
    return errors, referenced, 1


def check_model_lock_and_licenses(
    repo_root: Path,
    *,
    extra_referenced_licenses: set[Path] | None = None,
) -> tuple[list[str], int]:
    """Verifies docs/model-lock.json and docs/licenses/*.txt consistency."""
    lock_path = repo_root / "docs" / "model-lock.json"
    licenses_dir = repo_root / "docs" / "licenses"
    errors: list[str] = []

    if not lock_path.is_file():
        return [f"Missing model lock file: {lock_path}"], 0

    lock = json.loads(lock_path.read_text(encoding="utf-8"))
    models = lock.get("models", [])
    referenced_files: set[Path] = set()
    extra_refs = extra_referenced_licenses or set()
    licenses_dir_resolved = licenses_dir.resolve()

    for model in models:
        model_id = model.get("id", "<unknown>")
        lic_obj = model.get("license") or {}
        lic_name = lic_obj.get("name", "")
        if lic_name not in ALLOWED_MODEL_LICENSES:
            errors.append(
                f"model '{model_id}': disallowed license.name '{lic_name}' in docs/model-lock.json"
            )

        upstream = model.get("upstream_base_model") or {}
        upstream_lic = upstream.get("license")
        if upstream_lic is not None and upstream_lic not in ALLOWED_MODEL_LICENSES:
            errors.append(
                f"model '{model_id}': disallowed upstream_base_model.license "
                f"'{upstream_lic}' in docs/model-lock.json"
            )

        text_file = lic_obj.get("text_file", "")
        if not text_file:
            errors.append(
                f"model '{model_id}': missing license.text_file in docs/model-lock.json"
            )
            continue

        resolved = (repo_root / text_file).resolve()
        try:
            resolved.relative_to(licenses_dir_resolved)
        except ValueError:
            errors.append(
                f"model '{model_id}': license.text_file '{text_file}' must reside "
                "under docs/licenses/"
            )
            continue

        referenced_files.add(resolved)
        if not resolved.is_file():
            errors.append(
                f"model '{model_id}': license.text_file '{text_file}' does not exist"
            )
            continue

        size = resolved.stat().st_size
        if size < MIN_LICENSE_BYTES:
            errors.append(
                f"model '{model_id}': license.text_file '{text_file}' is suspiciously "
                f"short ({size} bytes < {MIN_LICENSE_BYTES})"
            )
            continue

        detected = classify_license(resolved.read_text(encoding="utf-8", errors="replace"))
        if detected != lic_name:
            errors.append(
                f"model '{model_id}': license.name '{lic_name}' does not match "
                f"classified license '{detected}' of '{text_file}'"
            )

    if licenses_dir.is_dir():
        for txt_file in sorted(licenses_dir.glob("*.txt")):
            resolved = txt_file.resolve()
            if resolved in extra_refs:
                detected = classify_license(
                    txt_file.read_text(encoding="utf-8", errors="replace")
                )
                if (
                    detected not in ALLOWED_MODEL_LICENSES
                    and detected not in ALLOWED_DATA_LICENSES
                ):
                    errors.append(
                        f"docs/licenses/{txt_file.name}: disallowed or unrecognized "
                        f"license '{detected}'"
                    )
                continue
            if resolved not in referenced_files:
                errors.append(
                    f"docs/licenses/{txt_file.name}: orphaned license file not referenced "
                    "by any model in docs/model-lock.json"
                )
            detected = classify_license(
                txt_file.read_text(encoding="utf-8", errors="replace")
            )
            if detected not in ALLOWED_MODEL_LICENSES:
                errors.append(
                    f"docs/licenses/{txt_file.name}: disallowed or unrecognized license "
                    f"'{detected}'"
                )

    return errors, len(models)


def _extract_bash_assoc_array(script: str, array_name: str) -> dict[str, str]:
    pattern = re.compile(
        rf"declare\s+-A\s+{re.escape(array_name)}\s*=\s*\((.*?)\)",
        re.DOTALL,
    )
    match = pattern.search(script)
    if not match:
        return {}
    body = match.group(1)
    entries: dict[str, str] = {}
    for line in body.splitlines():
        stripped = line.split("#", 1)[0].strip()
        if not stripped:
            continue
        item = re.match(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', stripped)
        if item:
            entries[item.group(1)] = item.group(2)
    return entries


def _extract_web_model_ids(dart_source: str) -> list[str]:
    constants: dict[str, str] = {}
    for match in re.finditer(
        r"const\s+(?:String\s+)?(_\w+)\s*=\s*'([^']+)';",
        dart_source,
        re.DOTALL,
    ):
        constants[match.group(1)] = match.group(2)

    map_match = re.search(
        r"webSherpaModels\s*=\s*\{(.*?)\};",
        dart_source,
        re.DOTALL,
    )
    if not map_match:
        return []

    model_ids: list[str] = []
    for id_match in re.finditer(
        r"\bid\s*:\s*(?:'([^']+)'|(\w+))",
        map_match.group(1),
    ):
        literal, ident = id_match.group(1), id_match.group(2)
        if literal is not None:
            model_ids.append(literal)
        elif ident in constants:
            model_ids.append(constants[ident])
        else:
            model_ids.append(ident)
    return model_ids


def check_r2_and_web_models(repo_root: Path) -> tuple[list[str], int]:
    """Verifies web_config.dart and tool/sync_r2_assets.sh license mappings."""
    sync_script_path = repo_root / "tool" / "sync_r2_assets.sh"
    web_config_path = repo_root / "lib" / "resources" / "web_config.dart"
    errors: list[str] = []

    if not sync_script_path.is_file():
        return [f"Missing R2 sync script: {sync_script_path}"], 0
    if not web_config_path.is_file():
        return [f"Missing web config: {web_config_path}"], 0

    sync_script = sync_script_path.read_text(encoding="utf-8")
    models = _extract_bash_assoc_array(sync_script, "MODELS")
    model_licenses = _extract_bash_assoc_array(sync_script, "MODEL_LICENSES")

    for model_id in sorted(models):
        lic_expr = model_licenses.get(model_id)
        if not lic_expr:
            errors.append(
                f"tool/sync_r2_assets.sh: model '{model_id}' in MODELS is missing an "
                "entry in MODEL_LICENSES"
            )
            continue
        lic_path = Path(lic_expr.replace("${ROOT_DIR}/", f"{repo_root}/"))
        if not lic_path.is_file():
            errors.append(
                f"tool/sync_r2_assets.sh: license file for '{model_id}' does not exist: "
                f"{lic_path}"
            )
            continue
        detected = classify_license(lic_path.read_text(encoding="utf-8", errors="replace"))
        if detected not in ALLOWED_MODEL_LICENSES:
            errors.append(
                f"tool/sync_r2_assets.sh: license file for '{model_id}' has disallowed "
                f"or unrecognized license '{detected}' ({lic_path})"
            )

    if "silero_vad.onnx" in sync_script:
        if "silero_vad.LICENSE" not in sync_script:
            errors.append(
                "tool/sync_r2_assets.sh: uploads silero_vad.onnx without uploading "
                "silero_vad.LICENSE"
            )
        else:
            silero_match = re.search(
                r'silero_license="\$\{ROOT_DIR\}/([^"]+)"',
                sync_script,
            )
            if not silero_match:
                errors.append(
                    "tool/sync_r2_assets.sh: could not determine silero_license path "
                    "for silero_vad.LICENSE"
                )
            else:
                silero_rel = silero_match.group(1)
                silero_path = (repo_root / silero_rel).resolve()
                licenses_dir = (repo_root / "docs" / "licenses").resolve()
                try:
                    silero_path.relative_to(licenses_dir)
                except ValueError:
                    errors.append(
                        f"tool/sync_r2_assets.sh: silero_license '{silero_rel}' must "
                        "reside under docs/licenses/"
                    )
                else:
                    if not silero_path.is_file():
                        errors.append(
                            f"tool/sync_r2_assets.sh: silero_license '{silero_rel}' "
                            "does not exist"
                        )
                    else:
                        detected = classify_license(
                            silero_path.read_text(encoding="utf-8", errors="replace")
                        )
                        if detected not in ALLOWED_MODEL_LICENSES:
                            errors.append(
                                f"tool/sync_r2_assets.sh: silero_license '{silero_rel}' "
                                f"has disallowed or unrecognized license '{detected}'"
                            )

    web_source = web_config_path.read_text(encoding="utf-8")
    web_model_ids = sorted(set(_extract_web_model_ids(web_source)))
    for model_id in web_model_ids:
        if model_id not in models:
            errors.append(
                f"lib/resources/web_config.dart: web model '{model_id}' is not listed "
                "in tool/sync_r2_assets.sh MODELS"
            )

    return errors, len(web_model_ids)


def check_submodules(repo_root: Path) -> tuple[list[str], int]:
    """Verifies git submodules and third_party/ directories against allowlist."""
    errors: list[str] = []
    seen_paths: set[str] = set()

    gitmodules_path = repo_root / ".gitmodules"
    if gitmodules_path.is_file():
        content = gitmodules_path.read_text(encoding="utf-8")
        for match in re.finditer(r"^\s*path\s*=\s*(\S+)\s*$", content, re.MULTILINE):
            sub_path = match.group(1)
            seen_paths.add(sub_path)
            if sub_path not in ALLOWED_SUBMODULES:
                errors.append(
                    f".gitmodules: submodule '{sub_path}' is not in ALLOWED_SUBMODULES"
                )

    third_party_dir = repo_root / "third_party"
    if third_party_dir.is_dir():
        for entry in sorted(third_party_dir.iterdir()):
            if not entry.is_dir():
                continue
            rel = f"third_party/{entry.name}"
            seen_paths.add(rel)
            if rel not in ALLOWED_SUBMODULES:
                errors.append(
                    f"third_party/: directory '{rel}' is not in ALLOWED_SUBMODULES"
                )

    for sub_path, expected_license in sorted(ALLOWED_SUBMODULES.items()):
        full_dir = repo_root / sub_path
        if not full_dir.is_dir():
            continue
        has_files = any(full_dir.iterdir())
        if not has_files:
            # Uninitialized submodule checkout; allowlist check already passed.
            continue
        lic_files = _find_license_files(full_dir)
        if not lic_files:
            errors.append(
                f"submodule '{sub_path}': initialized checkout has no LICENSE file"
            )
            continue
        detected = classify_license(
            lic_files[0].read_text(encoding="utf-8", errors="replace")
        )
        if detected != expected_license or detected not in ALLOWED_CODE_LICENSES:
            errors.append(
                f"submodule '{sub_path}': expected license '{expected_license}', "
                f"found '{detected}' ({lic_files[0]})"
            )

    return errors, len(seen_paths)


def check_repo(
    repo_root: Path,
    *,
    skip_pub: bool = False,
) -> tuple[list[str], dict[str, int]]:
    """Runs all offline license compliance checks against repo_root."""
    errors: list[str] = []
    counts: dict[str, int] = {
        "packages": 0,
        "models": 0,
        "web_models": 0,
        "submodules": 0,
    }

    if not skip_pub:
        pub_errors, counts["packages"] = check_pub_packages(repo_root)
        errors.extend(pub_errors)

    data_errors, extra_refs, _ = check_bundled_data_licenses(repo_root)
    errors.extend(data_errors)

    model_errors, counts["models"] = check_model_lock_and_licenses(
        repo_root,
        extra_referenced_licenses=extra_refs,
    )
    errors.extend(model_errors)

    r2_errors, counts["web_models"] = check_r2_and_web_models(repo_root)
    errors.extend(r2_errors)

    sub_errors, counts["submodules"] = check_submodules(repo_root)
    errors.extend(sub_errors)

    return errors, counts


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Check offline license compliance for Mneme.",
    )
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="Path to the repository root.",
    )
    parser.add_argument(
        "--skip-pub",
        action="store_true",
        help="Skip checking .dart_tool/package_config.json packages.",
    )
    args = parser.parse_args(argv)

    errors, counts = check_repo(args.repo_root.resolve(), skip_pub=args.skip_pub)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        print(
            f"\nLicense check FAILED with {len(errors)} error(s).",
            file=sys.stderr,
        )
        return 1

    print(
        f"License check passed: {counts['packages']} Dart/Flutter packages, "
        f"{counts['models']} locked models, {counts['web_models']} web R2 model(s), "
        f"{counts['submodules']} submodule(s)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
