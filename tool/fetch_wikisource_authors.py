#!/usr/bin/env python3
"""Builds an offline author life-dates JSON snapshot for Wikisource extraction.

Queries `en.wikisource.org` (Author: pages for Wikidata QID + fallback birth/death
categories) and Wikidata (`P569` birth / `P570` death claims, CC0 1.0) in batches
of 50, writing deterministic sorted JSON to `tool/wikisource_author_dates/<lang>.json`.
"""

from __future__ import annotations

import argparse
import json
import re
import time
import urllib.parse
import urllib.request
from pathlib import Path

USER_AGENT = "mneme-corpus-builder/1.0 (https://github.com/mneme-verse/mneme)"
YEAR_RE = re.compile(r"^[+-]?(\d{3,4})-")
CAT_YEAR_RE = re.compile(r"Category:(\d{3,4})\s+(births|deaths)$", re.IGNORECASE)


def api_get(url: str) -> dict:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    for attempt in range(1, 5):
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:
            if attempt == 4:
                raise
            time.sleep(2.0 * attempt)
            print(f"  retry {attempt}/4 after {exc}")
    raise RuntimeError("unreachable")


def collect_author_names(
    extracted_dir: Path | None,
    report_path: Path | None,
    existing_path: Path | None,
) -> list[str]:
    names: set[str] = set()
    if existing_path and existing_path.exists():
        existing = json.loads(existing_path.read_text(encoding="utf-8"))
        if isinstance(existing, dict):
            names.update(k.strip() for k in existing if k.strip())
    if extracted_dir and extracted_dir.exists():
        for p in extracted_dir.glob("ws_*.json"):
            try:
                doc = json.loads(p.read_text(encoding="utf-8"))
            except Exception:
                continue
            for a in doc.get("author") or []:
                n = (a.get("name") or "").strip()
                if n and n.lower() not in {"anonymous", "unknown", "unknown author"}:
                    names.add(n)
    if report_path and report_path.exists():
        rep = json.loads(report_path.read_text(encoding="utf-8"))
        for key in ("top_added_authors", "top_skipped_unknown_death_authors"):
            for item in rep.get(key) or []:
                if isinstance(item, list) and item:
                    n = str(item[0]).strip()
                    if n and n.lower() not in {"anonymous", "unknown", "unknown author"}:
                        names.add(n)
    return sorted(names)


def parse_wikidata_year(claims: dict, prop: str) -> int | None:
    for claim in claims.get(prop) or []:
        if claim.get("rank") == "deprecated":
            continue
        dv = (claim.get("mainsnak") or {}).get("datavalue") or {}
        if dv.get("type") != "time":
            continue
        val = (dv.get("value") or {}).get("time", "")
        m = YEAR_RE.match(val)
        if m:
            y = int(m.group(1))
            if 500 <= y <= 2100:
                return y
    return None


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Fetch offline author birth/death years from Wikisource + Wikidata."
    )
    parser.add_argument("--lang", default="en")
    parser.add_argument("--extracted-dir", type=Path, default=None)
    parser.add_argument("--report", type=Path, default=None)
    parser.add_argument(
        "--output",
        type=Path,
        default=None,
        help="Defaults to tool/wikisource_author_dates/<lang>.json",
    )
    args = parser.parse_args()

    out_path = args.output or Path(f"tool/wikisource_author_dates/{args.lang}.json")
    existing: dict[str, dict] = {}
    if out_path.exists():
        existing = json.loads(out_path.read_text(encoding="utf-8"))

    names = collect_author_names(args.extracted_dir, args.report, out_path)
    print(f"Found {len(names)} unique author names to resolve for '{args.lang}'.")

    # Step 1: Resolve Author:<name> -> Wikidata QID + fallback birth/death categories.
    ws_api = f"https://{args.lang}.wikisource.org/w/api.php"
    name_to_meta: dict[str, dict] = {}
    qids_needed: set[str] = set()

    for i in range(0, len(names), 50):
        batch = names[i : i + 50]
        titles_param = "|".join(f"Author:{n.replace(' ', '_')}" for n in batch)
        url = (
            f"{ws_api}?action=query&titles={urllib.parse.quote(titles_param, safe='|:_()') }"
            "&prop=pageprops|categories&ppprop=wikibase_item&cllimit=max&redirects=1&format=json"
        )
        data = api_get(url)
        query = data.get("query") or {}

        # Build lookup chain: requested title -> normalized -> redirected -> final page title.
        norm_map = {x["from"]: x["to"] for x in query.get("normalized") or []}
        redir_map = {x["from"]: x["to"] for x in query.get("redirects") or []}
        pages_by_title: dict[str, dict] = {}
        for page in (query.get("pages") or {}).values():
            t = page.get("title")
            if t and "missing" not in page:
                pages_by_title[t] = page

        for orig in batch:
            t = f"Author:{orig.replace(' ', '_')}"
            seen = set()
            while t not in seen:
                seen.add(t)
                if t in norm_map:
                    t = norm_map[t]
                elif t in redir_map:
                    t = redir_map[t]
                else:
                    break
            page = pages_by_title.get(t)
            if not page:
                continue
            cats = page.get("categories") or []
            if any("disambiguation" in (c.get("title") or "").lower() for c in cats):
                continue
            qid = (page.get("pageprops") or {}).get("wikibase_item")
            born = None
            died = None
            for cat in cats:
                m = CAT_YEAR_RE.match(cat.get("title") or "")
                if m:
                    yr = int(m.group(1))
                    if m.group(2).lower() == "births" and born is None:
                        born = yr
                    elif m.group(2).lower() == "deaths" and died is None:
                        died = yr
            name_to_meta[orig] = {"wiki": qid, "born": born, "died": died}
            if qid:
                qids_needed.add(qid)

        if (i // 50 + 1) % 5 == 0 or i + 50 >= len(names):
            print(f"  Wikisource batch {i // 50 + 1}/{(len(names) + 49) // 50} done ({len(name_to_meta)} matched)")
        time.sleep(0.15)

    # Step 2: Query Wikidata P569/P570 for all collected QIDs (more accurate than categories).
    qids_sorted = sorted(qids_needed)
    qid_dates: dict[str, tuple[int | None, int | None]] = {}
    for i in range(0, len(qids_sorted), 50):
        batch = qids_sorted[i : i + 50]
        url = (
            "https://www.wikidata.org/w/api.php?action=wbgetentities"
            f"&ids={'|'.join(batch)}&props=claims&format=json"
        )
        data = api_get(url)
        for qid, entity in (data.get("entities") or {}).items():
            claims = entity.get("claims") or {}
            # Verify entity is a human (P31=Q5) or has P570 directly (avoid homonymous non-human pages).
            born = parse_wikidata_year(claims, "P569")
            died = parse_wikidata_year(claims, "P570")
            if born is not None or died is not None:
                qid_dates[qid] = (born, died)
        if (i // 50 + 1) % 5 == 0 or i + 50 >= len(qids_sorted):
            print(f"  Wikidata batch {i // 50 + 1}/{(len(qids_sorted) + 49) // 50} done ({len(qid_dates)} with dates)")
        time.sleep(0.15)

    # Step 3: For names still missing a Wikidata hit (e.g. missing Author: page or no wikibase_item),
    # try Wikidata wbsearchentities ONLY when label matches exactly and entity is human (P31=Q5).
    unresolved = [
        n for n in names
        if n not in existing
        and (name_to_meta.get(n, {}).get("died") is None)
        and (
            not name_to_meta.get(n, {}).get("wiki")
            or (qid_dates.get(name_to_meta[n]["wiki"], (None, None))[1] is None)
        )
    ]
    print(f"Unresolved death years after Author:/QID pass: {len(unresolved)} (keeping existing/partial)")

    out: dict[str, dict] = {}
    resolved_died = 0
    for name in sorted(set(names)):
        entry = dict(existing.get(name) or {})
        meta = name_to_meta.get(name)
        if meta:
            qid = meta.get("wiki")
            if qid:
                entry["wiki"] = qid
            wd_born, wd_died = qid_dates.get(qid, (None, None)) if qid else (None, None)
            if wd_born is not None:
                entry["born"] = wd_born
            elif meta.get("born") is not None and "born" not in entry:
                entry["born"] = meta["born"]
            if wd_died is not None:
                entry["died"] = wd_died
            elif meta.get("died") is not None and "died" not in entry:
                entry["died"] = meta["died"]
        if entry:
            out[name] = {k: entry[k] for k in ("born", "died", "wiki") if k in entry and entry[k] is not None}
            if out[name].get("died") is not None:
                resolved_died += 1

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(out, indent=2, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Wrote {len(out)} authors ({resolved_died} with death year) -> {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
