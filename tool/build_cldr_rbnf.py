#!/usr/bin/env python3
"""Generates compact per-language CLDR RBNF JSON assets for Mneme.

Downloads pinned Unicode CLDR `release-49-1` SpelloutRules XML files,
integer-only plural/ordinal rules, and the upstream Unicode License v3 text
into `docs/licenses/Unicode-3.0.txt`, emitting deterministic JSON under
`assets/rbnf/`. Uses only the Python standard library.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import re
import shutil
import subprocess
import sys
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

CLDR_RELEASE = "release-49-1"
CLDR_COMMIT = "1b98531561a28455c66522b7fdff24718433472a"
MAX_RULE_VALUE = 10**12
RAW_BASE = f"https://raw.githubusercontent.com/unicode-org/cldr/{CLDR_COMMIT}"
USER_AGENT = "mneme-build-cldr-rbnf"

# Regional fallback aliases for CLDR RBNF files that omit SpelloutRules.
FALLBACK_ALIASES: dict[str, str] = {
    "en_001": "en",
    "es_419": "es",
}


def _fetch_bytes(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req) as resp:
        return resp.read()


def _list_rbnf_xml_files() -> list[str]:
    if shutil.which("gh"):
        raw = subprocess.check_output(
            [
                "gh",
                "api",
                f"repos/unicode-org/cldr/contents/common/rbnf?ref={CLDR_COMMIT}",
            ],
            text=True,
        )
        entries = json.loads(raw)
    else:
        api_url = (
            f"https://api.github.com/repos/unicode-org/cldr/"
            f"contents/common/rbnf?ref={CLDR_COMMIT}"
        )
        entries = json.loads(_fetch_bytes(api_url).decode("utf-8"))
    return sorted(e["name"] for e in entries if e["name"].endswith(".xml"))


def _divisor_for(base: int, radix: int) -> int:
    if base <= 0:
        return 1
    d = 1
    while d <= base // radix:
        d *= radix
    return d


def _parse_plural_xml(data: bytes) -> dict[str, list[list[object]]]:
    """Compiles CLDR plural XML into integer-only rules.

    Substitutes v=f=w=t=c=e=0 and i=n so only integer modulo/range checks
    remain. Output shape per locale:
        [[category, [[[mod, eqFlag, lo0, hi0, lo1, hi1, ...], ...], ...]], ...]
    """
    root = ET.fromstring(data)
    by_locale: dict[str, list[list[object]]] = {}
    for pr in root.findall(".//pluralRules"):
        rules: list[list[object]] = []
        for rule_el in pr.findall("pluralRule"):
            count = rule_el.get("count")
            if not count or count == "other":
                continue
            expr = (rule_el.text or "").split("@", 1)[0].strip()
            if not expr:
                continue
            or_clauses: list[list[list[int]]] = []
            for conj in expr.split(" or "):
                and_conds: list[list[int]] = []
                impossible = False
                for atom in conj.split(" and "):
                    atom = atom.strip()
                    m = re.match(
                        r"^([nifvwtce])(?:\s*%\s*(\d+))?\s*(=|!=)\s*(.+)$",
                        atom,
                    )
                    if not m:
                        raise ValueError(f"Unrecognized CLDR plural atom: {atom!r}")
                    var, mod_s, op, rhs = m.groups()
                    mod = int(mod_s) if mod_s else 0
                    flat_ranges: list[int] = []
                    for part in rhs.split(","):
                        part = part.strip()
                        if ".." in part:
                            lo_s, hi_s = part.split("..", 1)
                            flat_ranges.extend([int(lo_s), int(hi_s)])
                        else:
                            v = int(part)
                            flat_ranges.extend([v, v])
                    if var in ("v", "f", "w", "t", "c", "e"):
                        in_range = any(
                            flat_ranges[k] <= 0 <= flat_ranges[k + 1]
                            for k in range(0, len(flat_ranges), 2)
                        )
                        ok = in_range if op == "=" else not in_range
                        if not ok:
                            impossible = True
                            break
                    else:
                        and_conds.append([mod, 1 if op == "=" else 0, *flat_ranges])
                if not impossible:
                    or_clauses.append(and_conds)
            if or_clauses:
                rules.append([count, or_clauses])
        for loc in pr.get("locales", "").split():
            by_locale[loc] = rules
    return by_locale


def _extract_referenced_rulesets(body: str, current_rs: str) -> set[str]:
    refs: set[str] = set()
    i = 0
    n = len(body)
    while i < n:
        ch = body[i]
        if ch in ("[", "]"):
            i += 1
            continue
        if ch == "$" and i + 1 < n and body[i + 1] == "(":
            end = body.find(")$", i + 2)
            if end < 0:
                break
            i = end + 2
            continue
        if ch == ">" and body[i : i + 3] == ">>>":
            i += 3
            continue
        if ch in ("<", ">", "="):
            end = body.find(ch, i + 1)
            if end < 0:
                break
            target = body[i + 1 : end]
            if target.startswith("%"):
                refs.add(target)
            elif target == "" and ch in ("<", ">"):
                refs.add(current_rs)
            i = end + 1
            continue
        i += 1
    return refs


def _extract_plural_kinds(body: str) -> set[str]:
    kinds: set[str] = set()
    for m in re.finditer(r"\$\((cardinal|ordinal),", body):
        kinds.add(m.group(1))
    return kinds


def _parse_rbnf_xml(
    data: bytes,
) -> tuple[list[str], dict[str, list[list[object]]], dict[str, str]]:
    """Returns (public_rulesets, reachable_rulesets, xml_aliases)."""
    root = ET.fromstring(data)
    aliases: dict[str, str] = {}
    alias_el = root.find(".//alias")
    if alias_el is not None:
        source = alias_el.get("source")
        if source and source != "locale":
            aliases["self"] = source

    raw_sets: dict[str, list[list[object]]] = {}
    public_sets: list[str] = []
    for grouping in root.findall(".//rulesetGrouping"):
        if grouping.get("type") != "SpelloutRules":
            continue
        rbnf_el = grouping.find("rbnfRules")
        if rbnf_el is None or not rbnf_el.text:
            continue
        cur_name: str | None = None
        for raw_line in rbnf_el.text.splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("%") and line.endswith(":"):
                cur_name = line[:-1]
                raw_sets.setdefault(cur_name, [])
                if not cur_name.startswith("%%") and cur_name not in public_sets:
                    public_sets.append(cur_name)
                continue
            if ":" not in line or cur_name is None:
                continue
            lhs, rhs = line.split(":", 1)
            lhs = lhs.strip()
            rhs = rhs.lstrip()
            radix = 10
            if "/" in lhs:
                lhs, rstr = lhs.split("/", 1)
                radix = int(rstr)
            if not lhs.isdigit():
                continue
            base = int(lhs)
            if base > MAX_RULE_VALUE:
                continue
            body = rhs[:-1] if rhs.endswith(";") else rhs
            if body.startswith("'"):
                body = body[1:]
            body = body.replace("\u00ad", "")
            raw_sets[cur_name].append([base, _divisor_for(base, radix), body])

    for rules in raw_sets.values():
        rules.sort(key=lambda r: int(r[0]))  # type: ignore[arg-type]

    if not public_sets:
        return [], {}, aliases

    # Keep only rulesets transitively reachable from public rulesets.
    reachable: set[str] = set()
    stack = list(public_sets)
    while stack:
        name = stack.pop()
        if name in reachable or name not in raw_sets:
            continue
        reachable.add(name)
        for rule in raw_sets[name]:
            body = str(rule[2])
            for ref in _extract_referenced_rulesets(body, name):
                if ref not in reachable and ref in raw_sets:
                    stack.append(ref)

    filtered = {k: v for k, v in sorted(raw_sets.items()) if k in reachable}
    return public_sets, filtered, aliases


def _write_json(path: Path, payload: object) -> int:
    encoded = json.dumps(
        payload,
        ensure_ascii=False,
        separators=(",", ":"),
        sort_keys=True,
    )
    path.write_text(encoded + "\n", encoding="utf-8")
    return len(encoded.encode("utf-8"))


def build(repo_root: Path, cldr_dir: Path | None = None) -> None:
    out_dir = repo_root / "assets" / "rbnf"
    license_out = repo_root / "docs" / "licenses" / "Unicode-3.0.txt"

    if cldr_dir is not None:
        rbnf_dir = cldr_dir / "common" / "rbnf"
        xml_files = sorted(p.name for p in rbnf_dir.glob("*.xml"))
        xml_data = {name: (rbnf_dir / name).read_bytes() for name in xml_files}
        plurals_xml = (cldr_dir / "common" / "supplemental" / "plurals.xml").read_bytes()
        ordinals_xml = (cldr_dir / "common" / "supplemental" / "ordinals.xml").read_bytes()
        license_bytes = (cldr_dir / "LICENSE").read_bytes()
    else:
        xml_files = _list_rbnf_xml_files()
        with concurrent.futures.ThreadPoolExecutor(max_workers=16) as pool:
            futs = {
                name: pool.submit(_fetch_bytes, f"{RAW_BASE}/common/rbnf/{name}")
                for name in xml_files
            }
            plurals_fut = pool.submit(
                _fetch_bytes, f"{RAW_BASE}/common/supplemental/plurals.xml"
            )
            ordinals_fut = pool.submit(
                _fetch_bytes, f"{RAW_BASE}/common/supplemental/ordinals.xml"
            )
            license_fut = pool.submit(_fetch_bytes, f"{RAW_BASE}/LICENSE")
            xml_data = {name: fut.result() for name, fut in futs.items()}
            plurals_xml = plurals_fut.result()
            ordinals_xml = ordinals_fut.result()
            license_bytes = license_fut.result()

    cardinal_plurals = _parse_plural_xml(plurals_xml)
    ordinal_plurals = _parse_plural_xml(ordinals_xml)

    if out_dir.exists():
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    license_out.parent.mkdir(parents=True, exist_ok=True)
    license_out.write_bytes(license_bytes)

    languages: list[str] = []
    aliases: dict[str, str] = {}
    total_bytes = 0

    for fname in sorted(xml_data):
        raw_lang = fname[:-4]
        if raw_lang == "root":
            continue
        lang = raw_lang.lower()
        public_sets, sets, xml_aliases = _parse_rbnf_xml(xml_data[fname])
        if not public_sets:
            if "self" in xml_aliases:
                aliases[lang] = xml_aliases["self"].lower()
            elif raw_lang in FALLBACK_ALIASES:
                aliases[lang] = FALLBACK_ALIASES[raw_lang].lower()
            continue

        # Detect any plural kinds actually used in reachable rules.
        plural_kinds: set[str] = set()
        for rules in sets.values():
            for rule in rules:
                plural_kinds.update(_extract_plural_kinds(str(rule[2])))

        base_lang = raw_lang.split("_", 1)[0]
        payload: dict[str, object] = {
            "pub": public_sets,
            "sets": sets,
        }
        p_obj: dict[str, object] = {}
        if "cardinal" in plural_kinds and base_lang in cardinal_plurals:
            p_obj["c"] = cardinal_plurals[base_lang]
        if "ordinal" in plural_kinds and base_lang in ordinal_plurals:
            p_obj["o"] = ordinal_plurals[base_lang]
        if p_obj:
            payload["p"] = p_obj

        total_bytes += _write_json(out_dir / f"{lang}.json", payload)
        languages.append(lang)

    # Check nb -> no alias explicitly if nb.xml had no <alias> element.
    if "nb" not in languages and "nb" not in aliases and "no" in languages:
        aliases["nb"] = "no"

    index_payload = {
        "aliases": dict(sorted(aliases.items())),
        "cldrCommit": CLDR_COMMIT,
        "cldrRelease": CLDR_RELEASE,
        "languages": sorted(languages),
    }
    total_bytes += _write_json(out_dir / "index.json", index_payload)
    print(
        f"Generated {len(languages)} CLDR RBNF language files "
        f"(+{len(aliases)} aliases), total {total_bytes:,} bytes "
        f"from CLDR {CLDR_RELEASE} ({CLDR_COMMIT[:10]})."
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--cldr-dir",
        type=Path,
        default=None,
        help="Optional local clone of unicode-org/cldr for offline generation.",
    )
    args = parser.parse_args()
    repo_root = Path(__file__).resolve().parents[1]
    build(repo_root, cldr_dir=args.cldr_dir)
    return 0


if __name__ == "__main__":
    sys.exit(main())
