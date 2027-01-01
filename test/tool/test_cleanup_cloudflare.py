"""Unit tests for tool/cleanup_cloudflare.py."""

from __future__ import annotations

import datetime as dt
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tool"))

import cleanup_cloudflare as cc  # noqa: E402


class CleanupCloudflareTests(unittest.TestCase):
    def test_corpus_tag_sort_key_orders_numerically(self) -> None:
        tags = ["data-v1.0+9", "data-v1.0+17", "data-v1.0+10", "data-v1.0+2"]
        ordered = sorted(tags, key=cc.corpus_tag_sort_key, reverse=True)
        self.assertEqual(
            ordered,
            ["data-v1.0+17", "data-v1.0+10", "data-v1.0+9", "data-v1.0+2"],
        )

    def test_plan_assets_fails_closed_without_latest_json(self) -> None:
        objects = [
            cc.R2Object("data-v1.0+10/manifest.json", 100),
            cc.R2Object("data-v1.0+17/manifest.json", 100),
            cc.R2Object("sherpa-models/silero_vad.onnx", 100),
        ]
        to_delete, kept, warnings = cc.plan_assets_deletes(
            objects,
            latest_json=None,
            open_pr_numbers=None,
        )
        self.assertEqual(to_delete, [])
        self.assertEqual(kept, ["data-v1.0+17", "data-v1.0+10"])
        self.assertEqual(len(warnings), 2)

    def test_plan_assets_keeps_latest_json_repo_extra_and_protects_other_prefixes(self) -> None:
        latest = {
            "version": "1.0+17",
            "tag": "data-v1.0+17",
            "releases": [
                {"tag": "data-v1.0+17", "schema_version": 8},
                {"tag": "data-v1.0+16", "schema_version": 7},
                {"tag": "data-v1.0+14", "schema_version": 6},
            ],
        }
        now = dt.datetime(2027, 1, 1, 12, 0, tzinfo=dt.timezone.utc)
        objects = [
            cc.R2Object("latest.json", 600),
            cc.R2Object("sherpa-models/silero_vad.onnx", 500),
            cc.R2Object("custom-prefix/keep.bin", 400),
            cc.R2Object("data-v1.0+17/en.catalog.db.zst", 100),
            cc.R2Object("data-v1.0+16/en.db.gz", 100),
            cc.R2Object("data-v1.0+15/en.db.gz", 100),
            cc.R2Object("data-v1.0+14/en.db.gz", 100),
            cc.R2Object("data-v1.0+13/en.db.gz", 100),
            cc.R2Object("data-v1.0+12/en.db.gz", 100),
            # Closed PR APK older than grace window -> delete
            cc.R2Object("pr-apks/mneme-pr-100-arm64.apk", 1000, "2026-12-30T00:00:00Z"),
            # Closed PR APK within grace window -> keep
            cc.R2Object("pr-apks/mneme-pr-101-arm64.apk", 1000, "2027-01-01T10:00:00Z"),
            # Open PR APK -> keep
            cc.R2Object("pr-apks/mneme-pr-212-arm64.apk", 1000, "2026-12-20T00:00:00Z"),
        ]
        to_delete, kept, warnings = cc.plan_assets_deletes(
            objects,
            latest_json=latest,
            open_pr_numbers={212},
            repo_corpus_tag="data-v1.0+13",
            extra_keep_tags={"data-v1.0+12"},
            pr_apk_min_age_hours=6.0,
            now=now,
        )
        self.assertEqual(warnings, [])
        self.assertEqual(
            [o.key for o in to_delete],
            ["data-v1.0+15/en.db.gz", "pr-apks/mneme-pr-100-arm64.apk"],
        )
        self.assertEqual(
            kept,
            [
                "data-v1.0+17",
                "data-v1.0+16",
                "data-v1.0+14",
                "data-v1.0+13",
                "data-v1.0+12",
            ],
        )

    def test_plan_cache_deletes_legacy_slices_and_old_dates(self) -> None:
        objects = [
            cc.R2Object("poetree/17414036/ru.zip", 100),
            cc.R2Object("prev-db/ru.db.zst", 100),
            cc.R2Object("wikisource/latest/ru.zip", 100),
            cc.R2Object("wikisource/2026-12-01/ru.zip", 100),
            cc.R2Object("wikisource/2026-12-01/poetry_slice.part000.ndjson.gz", 100),
            cc.R2Object("wikisource/2026-11-01/ru.zip", 100),
            cc.R2Object("pageviews/2026-12/en.txt.gz", 100),
            cc.R2Object("pageviews/2026-11/en.txt.gz", 100),
            cc.R2Object("pageviews/2026-10/en.txt.gz", 100),
        ]
        to_delete = cc.plan_cache_deletes(objects, keep_pageviews_months=2)
        self.assertEqual(
            [o.key for o in to_delete],
            [
                "wikisource/2026-12-01/poetry_slice.part000.ndjson.gz",
                "wikisource/2026-11-01/ru.zip",
                "pageviews/2026-10/en.txt.gz",
            ],
        )

    def test_plan_pages_deletes_keeps_newest_staging_and_prod(self) -> None:
        deployments = [
            cc.PagesDeployment("p1", "production", "main", "2027-01-03T00:00:00Z"),
            cc.PagesDeployment("p2", "production", "main", "2027-01-02T00:00:00Z"),
            cc.PagesDeployment("p3", "production", "main", "2027-01-01T00:00:00Z"),
            cc.PagesDeployment("s1", "preview", "staging", "2027-01-03T00:00:00Z"),
            cc.PagesDeployment("s2", "preview", "staging", "2027-01-02T00:00:00Z"),
            cc.PagesDeployment("s3", "preview", "staging", "2027-01-01T00:00:00Z"),
            cc.PagesDeployment("pr1", "preview", "pr-92", "2026-12-15T00:00:00Z"),
        ]
        to_delete = cc.plan_pages_deletes(deployments, keep_staging=2, keep_prod=2)
        self.assertEqual(
            [d.id for d in to_delete],
            ["pr1", "s3", "p3"],
        )

    def test_plan_pages_deletes_never_removes_all_prod(self) -> None:
        deployments = [
            cc.PagesDeployment("p1", "production", "main", "2027-01-01T00:00:00Z"),
        ]
        to_delete = cc.plan_pages_deletes(deployments, keep_staging=0, keep_prod=0)
        self.assertEqual(to_delete, [])


if __name__ == "__main__":
    unittest.main()
