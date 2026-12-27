import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tool"))

import update_latest_manifest as ulm  # noqa: E402


class UpdateLatestManifestTest(unittest.TestCase):
    def test_builds_fresh_latest_manifest(self) -> None:
        manifest = {
            "embedding_model": {"file": "emb.bin.gz", "version": "2.0"},
            "ru": {"file": "ru.db.gz", "version": "1.0+14", "schema_version": 5},
            "en": {"file": "en.db.gz", "version": "1.0+14", "schema_version": 6},
        }
        result = ulm.build_latest_manifest(
            tag="data-v1.0+14",
            manifest=manifest,
            updated_at="2026-12-27T00:00:00Z",
        )
        self.assertEqual(result["version"], "1.0+14")
        self.assertEqual(result["tag"], "data-v1.0+14")
        self.assertEqual(result["manifest"], "data-v1.0+14/manifest.json")
        self.assertEqual(result["schema_version"], 6)
        self.assertEqual(result["updated_at"], "2026-12-27T00:00:00Z")
        self.assertEqual(
            result["releases"],
            [
                {
                    "version": "1.0+14",
                    "tag": "data-v1.0+14",
                    "manifest": "data-v1.0+14/manifest.json",
                    "schema_version": 6,
                }
            ],
        )

    def test_preserves_older_schema_and_replaces_same_schema(self) -> None:
        existing = {
            "releases": [
                {
                    "version": "1.0+15",
                    "tag": "data-v1.0+15",
                    "manifest": "data-v1.0+15/manifest.json",
                    "schema_version": 6,
                },
                {
                    "version": "1.0+13",
                    "tag": "data-v1.0+13",
                    "manifest": "data-v1.0+13/manifest.json",
                    "schema_version": 5,
                },
                {"version": "", "tag": "bad-tag", "schema_version": 4},
                {
                    "version": "1.0+12",
                    "tag": "data-v1.0+12",
                    "manifest": "data-v1.0+12/manifest.json",
                    "schema_version": True,
                },
            ]
        }
        manifest = {
            "ru": {"file": "ru.db.gz", "version": "1.0+16", "schema_version": 6},
        }
        result = ulm.build_latest_manifest(
            tag="data-v1.0+16",
            manifest=manifest,
            existing=existing,
            updated_at="2026-12-27T01:00:00Z",
        )
        self.assertEqual(
            [r["version"] for r in result["releases"]],
            ["1.0+16", "1.0+13"],
        )
        self.assertEqual(
            [r["schema_version"] for r in result["releases"]],
            [6, 5],
        )

    def test_rejects_invalid_tag(self) -> None:
        with self.assertRaises(ValueError):
            ulm.build_latest_manifest(tag="v1.0+14", manifest={})

    def test_cli_writes_output_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            manifest_path = tmp_path / "manifest.json"
            existing_path = tmp_path / "missing.json"
            output_path = tmp_path / "out" / "latest.json"
            manifest_path.write_text(
                json.dumps({"en": {"schema_version": 6, "version": "1.0+14"}}),
                encoding="utf-8",
            )
            rc = ulm.main(
                [
                    "--tag",
                    "data-v1.0+14",
                    "--manifest",
                    str(manifest_path),
                    "--existing",
                    str(existing_path),
                    "--output",
                    str(output_path),
                    "--updated-at",
                    "2026-12-27T02:00:00Z",
                ]
            )
            self.assertEqual(rc, 0)
            written = json.loads(output_path.read_text(encoding="utf-8"))
            self.assertEqual(written["version"], "1.0+14")
            self.assertEqual(written["schema_version"], 6)


if __name__ == "__main__":
    unittest.main()
