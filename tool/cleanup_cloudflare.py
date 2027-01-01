#!/usr/bin/env python3
"""Checks Cloudflare R2 & Pages usage against Free tier limits and cleans up
obsolete artifacts safely.

Safety invariants (fail-closed):
- Corpus releases (`data-v*`) in the assets bucket are ONLY pruned after
  successfully reading `latest.json`. Every tag referenced by `latest.json`,
  the active `corpusDataVersion` in `lib/resources/corpus_manifest.dart`, any
  `--keep-corpus-tags`, and the single newest tag on R2 are always kept.
- `sherpa-models/`, `latest.json`, and any unknown prefixes in the assets
  bucket are never deleted.
- PR preview APKs (`pr-apks/mneme-pr-<N>-arm64.apk`) are ONLY pruned after
  successfully querying open PRs from GitHub. APKs modified within
  `--pr-apk-min-age-hours` are always kept to avoid racing with in-flight CI.
- Cache objects under `poetree/`, `prev-db/`, and `wikisource/latest/` are
  never deleted. Only legacy `poetry_slice.part*.ndjson.gz` chunks, older
  dated `wikisource/YYYY-MM-DD/` snapshots, and old `pageviews/YYYY-MM/`
  months beyond `--keep-pageviews-months` are pruned.
- Cloudflare Pages keeps the newest `--keep-staging` `staging` preview
  deployments and the newest `--keep-prod` (at least 1) `production`
  deployments. Legacy `pr-*` preview deployments are pruned.

Environment variables:
  CLOUDFLARE_API_TOKEN       Required for Cloudflare API access.
  CLOUDFLARE_ACCOUNT_ID      Required Cloudflare account ID.
  CLOUDFLARE_R2_BUCKET       Assets bucket name (default: mneme-assets).
  CLOUDFLARE_R2_CACHE_BUCKET Optional cache bucket name (e.g. mneme-cache).
  CLOUDFLARE_PAGES_PROJECT   Pages project name (default: mneme).
  GH_TOKEN / GITHUB_TOKEN    Optional token for GitHub API open PR lookup.
  GITHUB_REPOSITORY          Optional owner/repo slug for open PR lookup.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

CF_API_BASE = "https://api.cloudflare.com/client/v4"
FREE_TIER_R2_BYTES = 10_000_000_000  # 10 GB decimal
FREE_TIER_CLASS_A_OPS = 1_000_000
FREE_TIER_CLASS_B_OPS = 10_000_000

CORPUS_TAG_RE = re.compile(r"^(data-v[0-9A-Za-z.+-]+)/")
CORPUS_VER_RE = re.compile(r"^data-v(\d+)\.(\d+)(?:\+(\d+))?$")
PR_APK_RE = re.compile(r"^pr-apks/mneme-pr-(\d+)-[^/]+\.apk$")
WIKISOURCE_DATE_RE = re.compile(r"^wikisource/(\d{4}-\d{2}-\d{2})/(.+)$")
POETRY_SLICE_RE = re.compile(r"^poetry_slice\.part\d+\.ndjson\.gz$")
PAGEVIEWS_MONTH_RE = re.compile(r"^pageviews/(\d{4}-\d{2})/")
CORPUS_MANIFEST_VERSION_RE = re.compile(r"const corpusDataVersion = '([^']+)';")

CLASS_A_ACTIONS = {
    "ListBuckets",
    "PutBucket",
    "ListObjects",
    "PutObject",
    "CopyObject",
    "CompleteMultipartUpload",
    "CreateMultipartUpload",
    "LifecycleStorageTierTransition",
    "ListMultipartUploads",
    "UploadPart",
    "UploadPartCopy",
    "ListParts",
    "PutBucketEncryption",
    "PutBucketCors",
    "PutBucketLifecycleConfiguration",
}
CLASS_B_ACTIONS = {
    "HeadBucket",
    "HeadObject",
    "GetObject",
    "ReportUsageSummary",
    "UsageSummary",
    "GetBucketEncryption",
    "GetBucketLocation",
    "GetBucketCors",
    "GetBucketLifecycleConfiguration",
}


@dataclass(frozen=True)
class R2Object:
    key: str
    size: int
    last_modified: str = ""


@dataclass(frozen=True)
class PagesDeployment:
    id: str
    environment: str
    branch: str
    created_on: str


@dataclass
class CleanupPlan:
    bucket_deletes: dict[str, list[R2Object]] = field(default_factory=dict)
    pages_deletes: list[PagesDeployment] = field(default_factory=list)
    kept_corpus_tags: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)


def parse_iso_utc(raw: str) -> dt.datetime | None:
    if not raw:
        return None
    try:
        parsed = dt.datetime.fromisoformat(raw.replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.astimezone(dt.timezone.utc)


def corpus_tag_sort_key(tag: str) -> tuple[int, int, int, int, str]:
    match = CORPUS_VER_RE.fullmatch(tag)
    if not match:
        return (0, 0, 0, 0, tag)
    major = int(match.group(1))
    minor = int(match.group(2))
    build = int(match.group(3) or 0)
    return (1, major, minor, build, tag)


def read_repo_corpus_version(manifest_dart: Path) -> str | None:
    if not manifest_dart.exists():
        return None
    text = manifest_dart.read_text(encoding="utf-8")
    match = CORPUS_MANIFEST_VERSION_RE.search(text)
    return f"data-v{match.group(1)}" if match else None


def extract_latest_json_tags(latest: dict[str, Any]) -> set[str]:
    tags: set[str] = set()
    top_tag = latest.get("tag")
    if isinstance(top_tag, str) and top_tag.startswith("data-v"):
        tags.add(top_tag)
    releases = latest.get("releases")
    if isinstance(releases, list):
        for entry in releases:
            if not isinstance(entry, dict):
                continue
            tag = entry.get("tag")
            if isinstance(tag, str) and tag.startswith("data-v"):
                tags.add(tag)
    return tags


def plan_assets_deletes(
    objects: list[R2Object],
    *,
    latest_json: dict[str, Any] | None,
    open_pr_numbers: set[int] | None,
    repo_corpus_tag: str | None = None,
    extra_keep_tags: set[str] | None = None,
    pr_apk_min_age_hours: float = 6.0,
    now: dt.datetime | None = None,
) -> tuple[list[R2Object], list[str], list[str]]:
    """Returns (to_delete, kept_corpus_tags, warnings) for the assets bucket."""
    now_utc = now or dt.datetime.now(dt.timezone.utc)
    to_delete: list[R2Object] = []
    warnings: list[str] = []

    all_corpus_tags = sorted(
        {
            m.group(1)
            for obj in objects
            if (m := CORPUS_TAG_RE.match(obj.key))
        },
        key=corpus_tag_sort_key,
        reverse=True,
    )

    kept_tags: set[str] = set()
    if latest_json is None:
        warnings.append(
            "Skipping corpus (`data-v*`) cleanup: latest.json could not be loaded or parsed."
        )
        kept_tags.update(all_corpus_tags)
    else:
        kept_tags.update(extract_latest_json_tags(latest_json))
        if not kept_tags:
            warnings.append(
                "Skipping corpus (`data-v*`) cleanup: latest.json listed zero release tags."
            )
            kept_tags.update(all_corpus_tags)
        else:
            if repo_corpus_tag:
                kept_tags.add(repo_corpus_tag)
            if extra_keep_tags:
                kept_tags.update(extra_keep_tags)
            if all_corpus_tags:
                kept_tags.add(all_corpus_tags[0])

    min_age = dt.timedelta(hours=max(0.0, pr_apk_min_age_hours))
    if open_pr_numbers is None:
        warnings.append(
            "Skipping `pr-apks/` cleanup: open PR list could not be fetched from GitHub."
        )

    for obj in objects:
        corpus_match = CORPUS_TAG_RE.match(obj.key)
        if corpus_match:
            tag = corpus_match.group(1)
            if tag not in kept_tags:
                to_delete.append(obj)
            continue

        apk_match = PR_APK_RE.fullmatch(obj.key)
        if apk_match and open_pr_numbers is not None:
            pr_num = int(apk_match.group(1))
            if pr_num in open_pr_numbers:
                continue
            modified = parse_iso_utc(obj.last_modified)
            if modified is not None and (now_utc - modified) < min_age:
                continue
            to_delete.append(obj)

    kept_present = sorted(
        (tag for tag in all_corpus_tags if tag in kept_tags),
        key=corpus_tag_sort_key,
        reverse=True,
    )
    return to_delete, kept_present, warnings


def plan_cache_deletes(
    objects: list[R2Object],
    *,
    keep_pageviews_months: int = 2,
) -> list[R2Object]:
    """Returns obsolete cache objects safe to remove from the cache bucket."""
    to_delete: list[R2Object] = []

    dated_ws = sorted(
        {
            m.group(1)
            for obj in objects
            if (m := WIKISOURCE_DATE_RE.fullmatch(obj.key))
        },
        reverse=True,
    )
    keep_ws_dates = set(dated_ws[:1])

    pv_months = sorted(
        {
            m.group(1)
            for obj in objects
            if (m := PAGEVIEWS_MONTH_RE.match(obj.key))
        },
        reverse=True,
    )
    keep_pv_months = set(pv_months[: max(0, keep_pageviews_months)])

    for obj in objects:
        ws_match = WIKISOURCE_DATE_RE.fullmatch(obj.key)
        if ws_match:
            date_str, rel_name = ws_match.group(1), ws_match.group(2)
            if POETRY_SLICE_RE.fullmatch(rel_name):
                to_delete.append(obj)
            elif date_str not in keep_ws_dates:
                to_delete.append(obj)
            continue

        pv_match = PAGEVIEWS_MONTH_RE.match(obj.key)
        if pv_match:
            month_str = pv_match.group(1)
            if month_str not in keep_pv_months:
                to_delete.append(obj)

    return to_delete


def plan_pages_deletes(
    deployments: list[PagesDeployment],
    *,
    keep_staging: int = 5,
    keep_prod: int = 20,
) -> list[PagesDeployment]:
    """Returns obsolete Pages deployments to delete."""
    to_delete: list[PagesDeployment] = []
    staging: list[PagesDeployment] = []
    prod: list[PagesDeployment] = []

    for dep in deployments:
        if dep.environment == "production":
            prod.append(dep)
        elif dep.environment == "preview":
            if dep.branch.startswith("pr-"):
                to_delete.append(dep)
            elif dep.branch == "staging":
                staging.append(dep)

    staging.sort(key=lambda d: d.created_on, reverse=True)
    to_delete.extend(staging[max(0, keep_staging) :])

    prod.sort(key=lambda d: d.created_on, reverse=True)
    to_delete.extend(prod[max(1, keep_prod) :])

    return to_delete


def summarize_by_prefix(objects: list[R2Object]) -> list[tuple[str, int, int]]:
    totals: dict[str, list[int]] = defaultdict(lambda: [0, 0])
    for obj in objects:
        if "/" in obj.key:
            parts = obj.key.split("/")
            prefix = parts[0]
            if prefix in ("wikisource", "poetree") and len(parts) > 2:
                prefix = f"{parts[0]}/{parts[1]}"
            prefix = f"{prefix}/"
        else:
            prefix = "(root)"
        totals[prefix][0] += 1
        totals[prefix][1] += obj.size
    return sorted(
        ((p, c, s) for p, (c, s) in totals.items()),
        key=lambda row: (-row[2], row[0]),
    )


def format_gb(num_bytes: int) -> str:
    return f"{num_bytes / 1_000_000_000:.3f} GB"


def _http_request(
    url: str,
    *,
    method: str = "GET",
    headers: dict[str, str] | None = None,
    data: bytes | None = None,
    timeout: int = 30,
    retries: int = 3,
) -> bytes:
    last_err: Exception | None = None
    for attempt in range(retries):
        req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.read()
        except urllib.error.HTTPError as exc:
            body = exc.read().decode("utf-8", errors="replace")[:400]
            if exc.code in (429, 500, 502, 503, 504) and attempt < retries - 1:
                time.sleep(2 ** attempt)
                last_err = RuntimeError(f"{method} {url} -> HTTP {exc.code}: {body}")
                continue
            raise RuntimeError(f"{method} {url} -> HTTP {exc.code}: {body}") from exc
        except (urllib.error.URLError, TimeoutError) as exc:
            if attempt < retries - 1:
                time.sleep(2 ** attempt)
                last_err = exc
                continue
            raise RuntimeError(f"{method} {url} failed: {exc}") from exc
    raise RuntimeError(str(last_err))


class CloudflareClient:
    def __init__(self, account_id: str, api_token: str) -> None:
        self.account_id = account_id
        self.headers = {"Authorization": f"Bearer {api_token}"}

    def _get_json(self, path: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        url = f"{CF_API_BASE}{path}"
        if params:
            url += "?" + urllib.parse.urlencode(params)
        raw = _http_request(url, headers=self.headers)
        data = json.loads(raw.decode("utf-8"))
        if not data.get("success", False):
            raise RuntimeError(f"Cloudflare API error on {path}: {data}")
        return data

    def list_r2_objects(self, bucket: str) -> list[R2Object]:
        objs: list[R2Object] = []
        cursor: str | None = None
        while True:
            params: dict[str, Any] = {"per_page": 1000}
            if cursor:
                params["cursor"] = cursor
            res = self._get_json(
                f"/accounts/{self.account_id}/r2/buckets/{bucket}/objects", params
            )
            for item in res.get("result") or []:
                objs.append(
                    R2Object(
                        key=item["key"],
                        size=int(item.get("size", 0)),
                        last_modified=str(item.get("last_modified") or ""),
                    )
                )
            info = res.get("result_info") or {}
            if info.get("is_truncated") and info.get("cursor"):
                cursor = str(info["cursor"])
            else:
                break
        return objs

    def get_r2_object_json(self, bucket: str, key: str) -> dict[str, Any] | None:
        encoded = urllib.parse.quote(key, safe="/")
        url = f"{CF_API_BASE}/accounts/{self.account_id}/r2/buckets/{bucket}/objects/{encoded}"
        try:
            raw = _http_request(url, headers=self.headers)
            data = json.loads(raw.decode("utf-8"))
            return data if isinstance(data, dict) else None
        except Exception:
            return None

    def delete_r2_object(self, bucket: str, key: str) -> None:
        encoded = urllib.parse.quote(key, safe="/")
        url = f"{CF_API_BASE}/accounts/{self.account_id}/r2/buckets/{bucket}/objects/{encoded}"
        _http_request(url, method="DELETE", headers=self.headers)

    def list_pages_deployments(self, project: str) -> list[PagesDeployment]:
        deployments: list[PagesDeployment] = []
        page = 1
        while True:
            res = self._get_json(
                f"/accounts/{self.account_id}/pages/projects/{project}/deployments",
                {"page": page, "per_page": 25},
            )
            batch = res.get("result") or []
            for item in batch:
                meta = ((item.get("deployment_trigger") or {}).get("metadata")) or {}
                deployments.append(
                    PagesDeployment(
                        id=str(item["id"]),
                        environment=str(item.get("environment") or ""),
                        branch=str(meta.get("branch") or ""),
                        created_on=str(item.get("created_on") or ""),
                    )
                )
            info = res.get("result_info") or {}
            if page >= int(info.get("total_pages", 1)) or not batch:
                break
            page += 1
        return deployments

    def delete_pages_deployment(self, project: str, deployment_id: str) -> None:
        url = (
            f"{CF_API_BASE}/accounts/{self.account_id}/pages/projects/"
            f"{project}/deployments/{deployment_id}?force=true"
        )
        _http_request(url, method="DELETE", headers=self.headers)

    def fetch_r2_monthly_ops(self, now: dt.datetime | None = None) -> tuple[int, int] | None:
        now_utc = now or dt.datetime.now(dt.timezone.utc)
        start = now_utc.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
        end = now_utc + dt.timedelta(days=1)
        query = """
        query($acct: String!, $start: Time!, $end: Time!) {
          viewer {
            accounts(filter: {accountTag: $acct}) {
              r2OperationsAdaptiveGroups(
                limit: 100,
                filter: {datetime_geq: $start, datetime_leq: $end}
              ) {
                dimensions { actionType }
                sum { requests }
              }
            }
          }
        }
        """
        payload = json.dumps(
            {
                "query": query,
                "variables": {
                    "acct": self.account_id,
                    "start": start.strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "end": end.strftime("%Y-%m-%dT%H:%M:%SZ"),
                },
            }
        ).encode("utf-8")
        try:
            raw = _http_request(
                f"{CF_API_BASE}/graphql",
                method="POST",
                headers={**self.headers, "Content-Type": "application/json"},
                data=payload,
            )
            data = json.loads(raw.decode("utf-8"))
            if data.get("errors"):
                return None
            accounts = ((data.get("data") or {}).get("viewer") or {}).get("accounts") or []
            if not accounts:
                return None
            class_a = 0
            class_b = 0
            for group in accounts[0].get("r2OperationsAdaptiveGroups") or []:
                action = (group.get("dimensions") or {}).get("actionType", "")
                reqs = int((group.get("sum") or {}).get("requests", 0))
                if action in CLASS_A_ACTIONS:
                    class_a += reqs
                elif action in CLASS_B_ACTIONS:
                    class_b += reqs
            return class_a, class_b
        except Exception:
            return None


def fetch_open_pr_numbers(repo: str, token: str | None) -> set[int] | None:
    if not repo:
        return None
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "mneme-cloudflare-cleanup/1.0",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    open_prs: set[int] = set()
    page = 1
    try:
        while True:
            url = (
                f"https://api.github.com/repos/{repo}/pulls"
                f"?state=open&per_page=100&page={page}"
            )
            raw = _http_request(url, headers=headers)
            batch = json.loads(raw.decode("utf-8"))
            if not isinstance(batch, list):
                return None
            for item in batch:
                if isinstance(item, dict) and isinstance(item.get("number"), int):
                    open_prs.add(item["number"])
            if len(batch) < 100:
                break
            page += 1
        return open_prs
    except Exception:
        return None


def execute_deletes(
    items: list[Any],
    delete_fn: Callable[[Any], None],
    *,
    max_workers: int,
) -> tuple[int, list[tuple[Any, str]]]:
    if not items:
        return 0, []
    deleted = 0
    errors: list[tuple[Any, str]] = []
    with ThreadPoolExecutor(max_workers=max_workers) as pool:
        future_map = {pool.submit(delete_fn, item): item for item in items}
        for fut in as_completed(future_map):
            item = future_map[fut]
            try:
                fut.result()
                deleted += 1
            except Exception as exc:
                errors.append((item, str(exc)))
    return deleted, errors


def build_markdown_report(
    *,
    apply: bool,
    before_bytes: int,
    after_bytes: int,
    bucket_summaries: dict[str, tuple[list[R2Object], list[R2Object]]],
    pages_before: list[PagesDeployment],
    pages_deleted: int,
    pages_remaining: list[PagesDeployment],
    monthly_ops: tuple[int, int] | None,
    plan: CleanupPlan,
    errors: list[str],
    warn_gb: float,
    fail_gb: float,
) -> str:
    mode = "APPLY" if apply else "DRY RUN"
    freed = max(0, before_bytes - after_bytes)
    pct_before = before_bytes / FREE_TIER_R2_BYTES * 100
    pct_after = after_bytes / FREE_TIER_R2_BYTES * 100
    lines = [
        f"## Cloudflare Cleanup & Quota Report ({mode})",
        "",
        "| Metric | Before | After | Free Tier |",
        "| --- | --- | --- | --- |",
        f"| **R2 Storage** | {format_gb(before_bytes)} ({pct_before:.1f}%) | "
        f"{format_gb(after_bytes)} ({pct_after:.1f}%) | 10.000 GB-month |",
    ]
    if monthly_ops is not None:
        class_a, class_b = monthly_ops
        lines.append(
            f"| **R2 Class A ops** (month) | {class_a:,} ({class_a / FREE_TIER_CLASS_A_OPS * 100:.2f}%) | — | 1,000,000 / month |"
        )
        lines.append(
            f"| **R2 Class B ops** (month) | {class_b:,} ({class_b / FREE_TIER_CLASS_B_OPS * 100:.2f}%) | — | 10,000,000 / month |"
        )
    prod_before = sum(1 for d in pages_before if d.environment == "production")
    prev_before = sum(1 for d in pages_before if d.environment == "preview")
    prod_after = sum(1 for d in pages_remaining if d.environment == "production")
    prev_after = sum(1 for d in pages_remaining if d.environment == "preview")
    lines.append(
        f"| **Pages Deployments** | {len(pages_before)} ({prod_before} prod, {prev_before} preview) | "
        f"{len(pages_remaining)} ({prod_after} prod, {prev_after} preview) | — |"
    )
    lines.append("")
    if freed > 0:
        action_word = "Freed" if apply else "Would free"
        lines.append(f"**{action_word}:** {format_gb(freed)}")
        lines.append("")

    if plan.kept_corpus_tags:
        lines.append(f"**Protected corpus tags:** {', '.join(f'`{t}`' for t in plan.kept_corpus_tags)}")
        lines.append("")

    for bucket, (objs_before, objs_after) in bucket_summaries.items():
        dels = plan.bucket_deletes.get(bucket, [])
        del_bytes = sum(o.size for o in dels)
        lines.append(f"### Bucket `{bucket}`")
        lines.append(
            f"- Before: {len(objs_before)} objects ({format_gb(sum(o.size for o in objs_before))})"
        )
        lines.append(
            f"- Planned deletes: {len(dels)} objects ({format_gb(del_bytes)})"
        )
        lines.append(
            f"- After: {len(objs_after)} objects ({format_gb(sum(o.size for o in objs_after))})"
        )
        lines.append("")
        lines.append("| Prefix | Objects | Size |")
        lines.append("| --- | --- | --- |")
        for prefix, count, sz in summarize_by_prefix(objs_after):
            lines.append(f"| `{prefix}` | {count} | {format_gb(sz)} |")
        lines.append("")

    if pages_deleted or plan.pages_deletes:
        verb = "Deleted" if apply else "Would delete"
        lines.append(f"### Pages Cleanup")
        lines.append(f"- {verb} {pages_deleted if apply else len(plan.pages_deletes)} deployment(s).")
        lines.append("")

    if plan.warnings:
        lines.append("### Warnings")
        for w in plan.warnings:
            lines.append(f"- {w}")
        lines.append("")

    if errors:
        lines.append("### Errors")
        for e in errors:
            lines.append(f"- {e}")
        lines.append("")

    after_gb = after_bytes / 1_000_000_000
    if after_gb >= fail_gb:
        lines.append(f"> **ALERT:** R2 usage ({after_gb:.3f} GB) exceeds fail threshold ({fail_gb:.2f} GB).")
    elif after_gb >= warn_gb:
        lines.append(f"> **WARNING:** R2 usage ({after_gb:.3f} GB) exceeds warn threshold ({warn_gb:.2f} GB).")

    return "\n".join(lines).rstrip() + "\n"


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Check Cloudflare limits and clean up obsolete R2/Pages artifacts."
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--apply",
        action="store_true",
        help="Delete obsolete artifacts (default is dry-run).",
    )
    mode.add_argument(
        "--dry-run",
        action="store_true",
        help="Report what would be deleted without deleting anything.",
    )
    parser.add_argument(
        "--assets-bucket",
        default=os.environ.get("CLOUDFLARE_R2_BUCKET", "mneme-assets"),
    )
    parser.add_argument(
        "--cache-bucket",
        default=os.environ.get("CLOUDFLARE_R2_CACHE_BUCKET", ""),
    )
    parser.add_argument(
        "--pages-project",
        default=os.environ.get("CLOUDFLARE_PAGES_PROJECT", "mneme"),
    )
    parser.add_argument(
        "--github-repo",
        default=os.environ.get("GITHUB_REPOSITORY", ""),
    )
    parser.add_argument("--keep-staging", type=int, default=5)
    parser.add_argument("--keep-prod", type=int, default=20)
    parser.add_argument("--keep-pageviews-months", type=int, default=2)
    parser.add_argument("--pr-apk-min-age-hours", type=float, default=6.0)
    parser.add_argument(
        "--keep-corpus-tags",
        default="",
        help="Comma-separated extra corpus release tags to protect (e.g. data-v1.0+17).",
    )
    parser.add_argument(
        "--manifest-dart",
        type=Path,
        default=Path("lib/resources/corpus_manifest.dart"),
    )
    parser.add_argument("--warn-gb", type=float, default=8.0)
    parser.add_argument("--fail-gb", type=float, default=9.5)
    parser.add_argument("--summary-file", type=Path, default=None)
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    apply = bool(args.apply)

    token = os.environ.get("CLOUDFLARE_API_TOKEN", "").strip()
    account_id = os.environ.get("CLOUDFLARE_ACCOUNT_ID", "").strip()
    if not token or not account_id:
        print("error: CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID must be set.", file=sys.stderr)
        return 2

    gh_token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or None
    cf = CloudflareClient(account_id=account_id, api_token=token)
    plan = CleanupPlan()
    errors: list[str] = []

    extra_keep = {
        t.strip() for t in args.keep_corpus_tags.split(",") if t.strip()
    }
    repo_tag = read_repo_corpus_version(args.manifest_dart)
    open_prs = fetch_open_pr_numbers(args.github_repo, gh_token) if args.github_repo else None
    monthly_ops = cf.fetch_r2_monthly_ops()

    bucket_summaries: dict[str, tuple[list[R2Object], list[R2Object]]] = {}
    before_bytes = 0
    after_bytes = 0

    if args.assets_bucket:
        assets_objs = cf.list_r2_objects(args.assets_bucket)
        latest_json = cf.get_r2_object_json(args.assets_bucket, "latest.json")
        assets_del, kept_tags, warnings = plan_assets_deletes(
            assets_objs,
            latest_json=latest_json,
            open_pr_numbers=open_prs,
            repo_corpus_tag=repo_tag,
            extra_keep_tags=extra_keep,
            pr_apk_min_age_hours=args.pr_apk_min_age_hours,
        )
        plan.bucket_deletes[args.assets_bucket] = assets_del
        plan.kept_corpus_tags = kept_tags
        plan.warnings.extend(warnings)
        before_bytes += sum(o.size for o in assets_objs)
        del_keys = {o.key for o in assets_del}
        if apply and assets_del:
            _, del_errs = execute_deletes(
                assets_del,
                lambda o: cf.delete_r2_object(args.assets_bucket, o.key),
                max_workers=12,
            )
            failed_keys = {o.key for o, _ in del_errs}
            del_keys -= failed_keys
            for o, msg in del_errs:
                errors.append(f"R2 delete failed `{args.assets_bucket}/{o.key}`: {msg}")
        assets_after = [o for o in assets_objs if o.key not in del_keys]
        after_bytes += sum(o.size for o in assets_after)
        bucket_summaries[args.assets_bucket] = (assets_objs, assets_after)

    if args.cache_bucket:
        cache_objs = cf.list_r2_objects(args.cache_bucket)
        cache_del = plan_cache_deletes(
            cache_objs, keep_pageviews_months=args.keep_pageviews_months
        )
        plan.bucket_deletes[args.cache_bucket] = cache_del
        before_bytes += sum(o.size for o in cache_objs)
        del_keys = {o.key for o in cache_del}
        if apply and cache_del:
            _, del_errs = execute_deletes(
                cache_del,
                lambda o: cf.delete_r2_object(args.cache_bucket, o.key),
                max_workers=8,
            )
            failed_keys = {o.key for o, _ in del_errs}
            del_keys -= failed_keys
            for o, msg in del_errs:
                errors.append(f"R2 delete failed `{args.cache_bucket}/{o.key}`: {msg}")
        cache_after = [o for o in cache_objs if o.key not in del_keys]
        after_bytes += sum(o.size for o in cache_after)
        bucket_summaries[args.cache_bucket] = (cache_objs, cache_after)

    pages_before: list[PagesDeployment] = []
    pages_after: list[PagesDeployment] = []
    pages_deleted_count = 0
    if args.pages_project:
        pages_before = cf.list_pages_deployments(args.pages_project)
        pages_del = plan_pages_deletes(
            pages_before,
            keep_staging=args.keep_staging,
            keep_prod=args.keep_prod,
        )
        plan.pages_deletes = pages_del
        del_ids = {d.id for d in pages_del}
        if apply and pages_del:
            pages_deleted_count, del_errs = execute_deletes(
                pages_del,
                lambda d: cf.delete_pages_deployment(args.pages_project, d.id),
                max_workers=4,
            )
            failed_ids = {d.id for d, _ in del_errs}
            del_ids -= failed_ids
            for d, msg in del_errs:
                errors.append(f"Pages delete failed `{d.id}` ({d.branch}): {msg}")
        pages_after = [d for d in pages_before if d.id not in del_ids]

    report = build_markdown_report(
        apply=apply,
        before_bytes=before_bytes,
        after_bytes=after_bytes,
        bucket_summaries=bucket_summaries,
        pages_before=pages_before,
        pages_deleted=pages_deleted_count,
        pages_remaining=pages_after,
        monthly_ops=monthly_ops,
        plan=plan,
        errors=errors,
        warn_gb=args.warn_gb,
        fail_gb=args.fail_gb,
    )
    print(report)
    if args.summary_file:
        args.summary_file.parent.mkdir(parents=True, exist_ok=True)
        with args.summary_file.open("a", encoding="utf-8") as fh:
            fh.write(report)

    in_gha = os.environ.get("GITHUB_ACTIONS") == "true"
    for w in plan.warnings:
        if in_gha:
            print(f"::warning::{w}")

    after_gb = after_bytes / 1_000_000_000
    if errors:
        if in_gha:
            print(f"::error::Cloudflare cleanup encountered {len(errors)} error(s).")
        return 1
    if after_gb >= args.fail_gb:
        if in_gha:
            print(
                f"::error::R2 usage ({after_gb:.3f} GB) exceeds fail threshold ({args.fail_gb:.2f} GB)."
            )
        return 1
    if after_gb >= args.warn_gb and in_gha:
        print(
            f"::warning::R2 usage ({after_gb:.3f} GB) exceeds warn threshold ({args.warn_gb:.2f} GB)."
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
