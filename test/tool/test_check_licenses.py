"""Unit tests for tool/check_licenses.py."""

from __future__ import annotations

import importlib.util
import json
import pathlib
import tempfile
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "tool" / "check_licenses.py"

SPEC = importlib.util.spec_from_file_location("check_licenses", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
check_licenses = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(check_licenses)

MIT_TEXT = (
    "MIT License\n\n"
    "Copyright (c) 2026 Example Author\n\n"
    "Permission is hereby granted, free of charge, to any person obtaining a copy "
    'of this software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.\n'
)

APACHE_TEXT = (
    "Apache License\nVersion 2.0, January 2004\nhttp://www.apache.org/licenses/\n"
)

BSD3_TEXT = (
    "Redistribution and use in source and binary forms, with or without modification, "
    "are permitted provided that the following conditions are met:\n"
    "Neither the name of Example Corp nor the names of its contributors may be used.\n"
)

BSD2_TEXT = (
    "Redistribution and use in source and binary forms, with or without modification, "
    "are permitted provided that the following conditions are met:\n"
    "Redistributions of source code must retain the above copyright notice.\n"
)

MPL2_WITH_SECONDARY_TEXT = (
    "Mozilla Public License Version 2.0\n"
    "==================================\n"
    "1.12. 'Secondary License' means either the GNU General Public License, "
    "Version 2.0, the GNU Lesser General Public License, Version 2.1, "
    "the GNU Affero General Public License, Version 3.0.\n"
)

GPL3_TEXT = (
    "GNU GENERAL PUBLIC LICENSE\n"
    "Version 3, 29 June 2007\n"
    "Copyright (C) 2007 Free Software Foundation, Inc.\n"
    "Everyone is permitted to copy and distribute verbatim copies.\n"
)

AGPL3_TEXT = "GNU AFFERO GENERAL PUBLIC LICENSE\nVersion 3, 19 November 2007\n"
LGPL2_TEXT = "GNU LESSER GENERAL PUBLIC LICENSE\nVersion 2.1, February 1999\n"

OPENMDW_TEXT = (
    "OpenMDW License Agreement, version 1.1 (OpenMDW-1.1)\n"
    "Subject to your compliance with this agreement, permission is hereby granted "
    "to deal in the Model Materials.\n"
)

UNICODE3_TEXT = (
    "UNICODE LICENSE V3\n\n"
    "COPYRIGHT AND PERMISSION NOTICE\n\n"
    "Copyright © 2001-2026 Unicode, Inc.\n\n"
    "Permission is hereby granted, free of charge, to any person obtaining a copy "
    'of data files. THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", '
    "WITHOUT WARRANTY OF ANY KIND.\n"
)


def _create_minimal_repo(
    root: pathlib.Path,
    *,
    pkg_entries: list[tuple[str, str]] | None = None,
    model_license_name: str = "MIT",
    model_license_text: str = MIT_TEXT,
    upstream_license: str = "MIT",
    extra_license_file: tuple[str, str] | None = None,
    sync_models: dict[str, str] | None = None,
    sync_model_licenses: dict[str, str] | None = None,
    include_silero_license: bool = True,
    web_model_id: str = "sherpa-test-model",
    gitmodules_paths: list[str] | None = None,
    submodule_files: dict[str, tuple[str, str]] | None = None,
) -> pathlib.Path:
    (root / ".dart_tool").mkdir(parents=True, exist_ok=True)
    (root / "docs" / "licenses").mkdir(parents=True, exist_ok=True)
    (root / "tool").mkdir(parents=True, exist_ok=True)
    (root / "lib" / "resources").mkdir(parents=True, exist_ok=True)

    packages = []
    for name, lic_text in pkg_entries or [("good_pkg", MIT_TEXT)]:
        pkg_dir = root / "pkgs" / name
        pkg_dir.mkdir(parents=True, exist_ok=True)
        (pkg_dir / "LICENSE").write_text(lic_text, encoding="utf-8")
        packages.append({"name": name, "rootUri": pkg_dir.as_uri()})
    (root / ".dart_tool" / "package_config.json").write_text(
        json.dumps({"packages": packages}),
        encoding="utf-8",
    )

    (root / "docs" / "licenses" / "MIT.txt").write_text(
        model_license_text,
        encoding="utf-8",
    )
    if extra_license_file is not None:
        fname, fcontent = extra_license_file
        (root / "docs" / "licenses" / fname).write_text(fcontent, encoding="utf-8")

    (root / "docs" / "model-lock.json").write_text(
        json.dumps(
            {
                "models": [
                    {
                        "id": "test-model",
                        "license": {
                            "name": model_license_name,
                            "text_file": "docs/licenses/MIT.txt",
                        },
                        "upstream_base_model": {
                            "id": "org/test-model",
                            "license": upstream_license,
                        },
                    }
                ]
            }
        ),
        encoding="utf-8",
    )

    models_map = (
        {"sherpa-test-model": "encoder.onnx"} if sync_models is None else sync_models
    )
    lic_map = (
        {"sherpa-test-model": "${ROOT_DIR}/docs/licenses/MIT.txt"}
        if sync_model_licenses is None
        else sync_model_licenses
    )
    models_lines = "\n".join(f'    ["{k}"]="{v}"' for k, v in models_map.items())
    lic_lines = "\n".join(f'    ["{k}"]="{v}"' for k, v in lic_map.items())
    silero_block = 'silero_vad.onnx\n'
    if include_silero_license:
        silero_block += (
            'silero_license="${ROOT_DIR}/docs/licenses/MIT.txt"\n'
            'r2_put "sherpa-models/silero_vad.LICENSE" "$silero_license" "text/plain"\n'
        )
    (root / "tool" / "sync_r2_assets.sh").write_text(
        "#!/usr/bin/env bash\n"
        'ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"\n'
        f"declare -A MODELS=(\n{models_lines}\n)\n"
        f"declare -A MODEL_LICENSES=(\n{lic_lines}\n)\n"
        f"{silero_block}",
        encoding="utf-8",
    )

    (root / "lib" / "resources" / "web_config.dart").write_text(
        f"const _testWebModelId =\n    '{web_model_id}';\n"
        "const webSherpaModels = {\n"
        "  'en': WebSherpaModelSpec(\n"
        "    language: 'en',\n"
        "    id: _testWebModelId,\n"
        "  ),\n"
        "};\n",
        encoding="utf-8",
    )

    sub_paths = (
        ["third_party/transcribe.cpp"] if gitmodules_paths is None else gitmodules_paths
    )
    gm_lines = "\n".join(
        f'[submodule "{p}"]\n\tpath = {p}\n\turl = https://example.test/repo\n'
        for p in sub_paths
    )
    (root / ".gitmodules").write_text(gm_lines, encoding="utf-8")

    for rel, (fname, content) in (submodule_files or {}).items():
        sub_dir = root / rel
        sub_dir.mkdir(parents=True, exist_ok=True)
        (sub_dir / fname).write_text(content, encoding="utf-8")

    return root


class ClassifyLicenseTest(unittest.TestCase):
    def test_classifies_all_supported_licenses(self) -> None:
        cases = [
            (MIT_TEXT, "MIT"),
            (BSD3_TEXT, "BSD-3-Clause"),
            (BSD2_TEXT, "BSD-2-Clause"),
            (APACHE_TEXT, "Apache-2.0"),
            (
                "ISC License\nPermission to use, copy, modify, and/or distribute "
                "this software for any purpose.\n",
                "ISC",
            ),
            (
                "zlib License\nThis software is provided 'as-is', without any express "
                "or implied warranty.\n",
                "Zlib",
            ),
            (
                "This is free and unencumbered software released into the public domain.",
                "Unlicense",
            ),
            ("Creative Commons Legal Code\nCC0 1.0 Universal\n", "CC0-1.0"),
            ("Creative Commons Attribution 4.0 International Public License", "CC-BY-4.0"),
            (OPENMDW_TEXT, "OpenMDW-1.1"),
            (UNICODE3_TEXT, "Unicode-3.0"),
            (MPL2_WITH_SECONDARY_TEXT, "MPL-2.0"),
            (GPL3_TEXT, "GPL"),
            (AGPL3_TEXT, "AGPL"),
            (LGPL2_TEXT, "LGPL"),
            ("Creative Commons Attribution-ShareAlike 4.0 International", "CC-BY-SA"),
            ("Creative Commons Attribution-NonCommercial 4.0 International", "CC-NC"),
            ("   \n\t  ", "EMPTY"),
            ("Custom proprietary terms with no standard phrasing.", "UNKNOWN"),
        ]
        for text, expected in cases:
            with self.subTest(expected=expected):
                self.assertEqual(check_licenses.classify_license(text), expected)

    def test_body_fallback_detects_copyleft_after_long_header(self) -> None:
        long_header = "Copyright notice.\n" * 100
        self.assertEqual(
            check_licenses.classify_license(long_header + GPL3_TEXT),
            "GPL",
        )


class CheckLicensesRepoTest(unittest.TestCase):
    def test_real_repository_passes(self) -> None:
        errors, counts = check_licenses.check_repo(REPO_ROOT)
        self.assertEqual(errors, [])
        self.assertGreater(counts["packages"], 100)
        self.assertGreaterEqual(counts["models"], 3)
        self.assertGreaterEqual(counts["web_models"], 1)
        self.assertGreaterEqual(counts["submodules"], 1)

    def test_minimal_valid_repo_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                pkg_entries=[("good_pkg", MIT_TEXT), ("dbus", MPL2_WITH_SECONDARY_TEXT)],
            )
            errors, _ = check_licenses.check_repo(root)
            self.assertEqual(errors, [])

    def test_flags_gpl_and_unallowlisted_mpl_packages(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                pkg_entries=[
                    ("bad_gpl", GPL3_TEXT),
                    ("bad_mpl", MPL2_WITH_SECONDARY_TEXT),
                ],
            )
            errors, _ = check_licenses.check_repo(root)
            joined = "\n".join(errors)
            self.assertIn("bad_gpl", joined)
            self.assertIn("GPL", joined)
            self.assertIn("bad_mpl", joined)
            self.assertIn("MPL-2.0", joined)

    def test_flags_disallowed_model_license(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                model_license_name="CC-BY-SA",
                upstream_license="GPL-3.0-or-later",
            )
            errors, _ = check_licenses.check_repo(root)
            joined = "\n".join(errors)
            self.assertIn("CC-BY-SA", joined)
            self.assertIn("GPL-3.0-or-later", joined)

    def test_flags_orphaned_gpl_license_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                extra_license_file=("GPL-3.0-or-later.txt", GPL3_TEXT),
            )
            errors, _ = check_licenses.check_repo(root)
            joined = "\n".join(errors)
            self.assertIn("GPL-3.0-or-later.txt", joined)
            self.assertIn("orphaned", joined)

    def test_flags_mismatched_model_license_text(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                model_license_name="MIT",
                model_license_text=APACHE_TEXT + (" " * 100),
            )
            errors, _ = check_licenses.check_repo(root)
            joined = "\n".join(errors)
            self.assertIn("does not match classified license", joined)

    def test_flags_web_model_missing_from_sync_or_model_licenses(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                sync_models={"other-model": "encoder.onnx"},
                sync_model_licenses={},
                web_model_id="sherpa-missing-model",
                include_silero_license=False,
            )
            errors, _ = check_licenses.check_repo(root)
            joined = "\n".join(errors)
            self.assertIn("other-model", joined)
            self.assertIn("MODEL_LICENSES", joined)
            self.assertIn("sherpa-missing-model", joined)
            self.assertIn("silero_vad.LICENSE", joined)

    def test_flags_unallowlisted_submodule_and_gpl_submodule_license(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                gitmodules_paths=["third_party/transcribe.cpp", "third_party/tinyasr"],
                submodule_files={"third_party/transcribe.cpp": ("LICENSE", GPL3_TEXT)},
            )
            errors, _ = check_licenses.check_repo(root)
            joined = "\n".join(errors)
            self.assertIn("third_party/tinyasr", joined)
            self.assertIn("expected license 'MIT', found 'GPL'", joined)

    def test_bundled_cldr_rbnf_license_validation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                extra_license_file=("Unicode-3.0.txt", UNICODE3_TEXT),
            )
            rbnf_dir = root / "assets" / "rbnf"
            rbnf_dir.mkdir(parents=True)
            (rbnf_dir / "index.json").write_text("{}", encoding="utf-8")
            errors, _ = check_licenses.check_repo(root)
            self.assertEqual(errors, [])

        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(pathlib.Path(tmp))
            rbnf_dir = root / "assets" / "rbnf"
            rbnf_dir.mkdir(parents=True)
            (rbnf_dir / "index.json").write_text("{}", encoding="utf-8")
            errors, _ = check_licenses.check_repo(root)
            self.assertIn("missing bundled CLDR license file", "\n".join(errors))

        with tempfile.TemporaryDirectory() as tmp:
            root = _create_minimal_repo(
                pathlib.Path(tmp),
                extra_license_file=("Unicode-3.0.txt", GPL3_TEXT + (" " * 100)),
            )
            rbnf_dir = root / "assets" / "rbnf"
            rbnf_dir.mkdir(parents=True)
            (rbnf_dir / "index.json").write_text("{}", encoding="utf-8")
            errors, _ = check_licenses.check_repo(root)
            self.assertIn("Unicode-3.0", "\n".join(errors))
            self.assertIn("GPL", "\n".join(errors))


if __name__ == "__main__":
    unittest.main()
