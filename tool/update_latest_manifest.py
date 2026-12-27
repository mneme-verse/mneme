#!/usr/bin/env python3
"""Generates or updates the corpus `latest.json` pointer for dynamic discovery.

Keeps the newest release per distinct `schema_version` in `releases` so older
app binaries can safely stay on a compatible schema while newer clients pick up
the latest corpus release without rebuilding the app.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
from pathlib import Path
from typing import Any

TAG_PATTERN = re.compile(r"^data-v[0-9A-Za-z.+-]+$")
MAX_RELEASES = 10
SKIP_MANIFEST_KEYS = {"license", "embedding_model"}


def extract_schema_version(manifest: dict[str, Any]) -> int | None:
    """Returns the highest integer `schema_version` across language entries."""
    schemas: list[int] = []
    for key, value in manifest.items():
        if key in SKIP_MANIFEST_KEYS or not isinstance(value, dict):
            continue
        schema = value.get("schema_version")
        if isinstance(schema, int) and not isinstance(schema, bool):
            schemas.append(schema)
    return max(schemas) if schemas else None


def build_latest_manifest(
    *,
    tag: str,
    manifest: dict[str, Any],
    existing: dict[str, Any] | None = None,
    updated_at: str | None = None,
) -> dict[str, Any]:
    """Builds the updated `latest.json` document."""
    if not TAG_PATTERN.fullmatch(tag):
        raise ValueError(f"Invalid corpus release tag: {tag!r}")

    version = tag.removeprefix("data-v")
    schema_version = extract_schema_version(manifest)
    timestamp = updated_at or dt.datetime.now(dt.timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%SZ"
    )

    new_entry: dict[str, Any] = {
        "version": version,
        "tag": tag,
        "manifest": f"{tag}/manifest.json",
    }
    if schema_version is not None:
        new_entry["schema_version"] = schema_version

    releases: list[dict[str, Any]] = [new_entry]
    seen_schemas: set[int | None] = {schema_version}

    prior_releases = existing.get("releases") if isinstance(existing, dict) else None
    if isinstance(prior_releases, list):
        for entry in prior_releases:
            if not isinstance(entry, dict):
                continue
            entry_tag = entry.get("tag")
            entry_version = entry.get("version")
            if not isinstance(entry_tag, str) or not TAG_PATTERN.fullmatch(entry_tag):
                continue
            if not isinstance(entry_version, str) or not entry_version:
                continue
            entry_schema = entry.get("schema_version")
            if entry_schema is not None and (
                not isinstance(entry_schema, int) or isinstance(entry_schema, bool)
            ):
                continue
            if entry_schema in seen_schemas:
                continue
            seen_schemas.add(entry_schema)
            item: dict[str, Any] = {
                "version": entry_version,
                "tag": entry_tag,
                "manifest": f"{entry_tag}/manifest.json",
            }
            if entry_schema is not None:
                item["schema_version"] = entry_schema
            releases.append(item)
            if len(releases) >= MAX_RELEASES:
                break

    result: dict[str, Any] = {
        "version": version,
        "tag": tag,
        "manifest": f"{tag}/manifest.json",
    }
    if schema_version is not None:
        result["schema_version"] = schema_version
    result["updated_at"] = timestamp
    result["releases"] = releases
    return result


def _load_json_object(path: Path | None) -> dict[str, Any] | None:
    if path is None or not path.exists():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    return data if isinstance(data, dict) else None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Generate or update corpus latest.json pointer."
    )
    parser.add_argument("--tag", required=True, help="Release tag (e.g. data-v1.0+14)")
    parser.add_argument(
        "--manifest", required=True, type=Path, help="Path to release manifest.json"
    )
    parser.add_argument(
        "--existing",
        type=Path,
        default=None,
        help="Optional path to previously published latest.json",
    )
    parser.add_argument(
        "--output", required=True, type=Path, help="Output path for latest.json"
    )
    parser.add_argument(
        "--updated-at",
        default=None,
        help="Optional ISO-8601 UTC timestamp override",
    )
    args = parser.parse_args(argv)

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    if not isinstance(manifest, dict):
        raise SystemExit("manifest.json must contain a JSON object")

    existing = _load_json_object(args.existing)
    latest = build_latest_manifest(
        tag=args.tag,
        manifest=manifest,
        existing=existing,
        updated_at=args.updated_at,
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(latest, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
