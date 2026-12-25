#!/usr/bin/env python3
"""Assembles the multi-version Cloudflare Pages site directory for Mneme.

Production layout produced under --output:
  /_headers             COOP/COEP + CORP headers for sqlite3.wasm & sherpa-onnx
  /versions.json        Version registry consumed by switcher.js
  /switcher.js          Floating version switcher injected into every build
  /switcher.css         Styles for the version switcher
  /index.html           Redirect to /latest/ (or /main/ when no releases exist)
  /latest/index.html    Redirect to the newest web-enabled release (when present)
  /main/                Latest main branch build (--base-href /main/)
  /<tag>/               Each release build (--base-href /<tag>/)

Staging layout produced under --output (shared origin across open PRs):
  /_headers             COOP/COEP + CORP headers for sqlite3.wasm & sherpa-onnx
  /versions.json        Open PR registry consumed by switcher.js
  /switcher.js          Floating PR switcher injected into every PR build
  /switcher.css         Styles for the version/PR switcher
  /index.html           Redirect to /pr-<newest>/
  /pr-<number>/         Each open PR build (rewritten to --base-href /pr-<number>/)
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import shutil
import tarfile
from datetime import datetime, timezone

SEMVER_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-(.+))?$")
PR_DIR_RE = re.compile(r"^pr-(\d+)$")
BASE_HREF_RE = re.compile(r'<base\s+href="[^"]*"\s*/?>', re.IGNORECASE)
BUILD_ID_FILENAME = "build_id.json"
BUILD_ID_META_RE = re.compile(
    r'[ \t]*<meta\s+name="mneme-build-id"\s+content="[^"]*"\s*/?>\r?\n?',
    re.IGNORECASE,
)

HEADERS_CONTENT = """/*
  Cross-Origin-Opener-Policy: same-origin
  Cross-Origin-Embedder-Policy: credentialless
  Cross-Origin-Resource-Policy: cross-origin

/
  Cache-Control: no-cache

/index.html
  Cache-Control: no-cache

/build_id.json
  Cache-Control: no-store

/versions.json
  Cache-Control: no-cache

/switcher.js
  Cache-Control: no-cache

/switcher.css
  Cache-Control: no-cache

/:version/
  Cache-Control: no-cache

/:version/index.html
  Cache-Control: no-cache

/:version/build_id.json
  Cache-Control: no-store

/:version/flutter_bootstrap.js
  Cache-Control: no-cache

/:version/flutter_service_worker.js
  Cache-Control: no-cache

/:version/main.dart.js
  Cache-Control: no-cache

/:version/mneme_web_updater.js
  Cache-Control: no-cache
"""

SWITCHER_CSS = """#mneme-version-switcher {
  position: fixed;
  right: 12px;
  bottom: 12px;
  z-index: 2147483647;
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 5px 10px;
  border-radius: 999px;
  background: rgba(20, 22, 28, 0.88);
  color: #f4f5f7;
  font: 12px/1.2 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  box-shadow: 0 4px 14px rgba(0, 0, 0, 0.28);
  backdrop-filter: blur(8px);
  border: 1px solid rgba(255, 255, 255, 0.14);
}
#mneme-version-switcher label {
  opacity: 0.78;
  font-weight: 600;
}
#mneme-version-switcher select {
  background: rgba(255, 255, 255, 0.1);
  color: #ffffff;
  border: 1px solid rgba(255, 255, 255, 0.2);
  border-radius: 6px;
  padding: 2px 6px;
  font-size: 12px;
  cursor: pointer;
}
#mneme-version-switcher select option {
  color: #111;
  background: #fff;
}
#mneme-version-switcher a {
  color: #93c5fd;
  text-decoration: none;
  font-weight: 600;
}
#mneme-version-switcher a:hover {
  text-decoration: underline;
}
"""

SWITCHER_JS = """(function () {
  if (window.__mnemeSwitcherMounted) return;
  window.__mnemeSwitcherMounted = true;

  var scriptEl = document.currentScript;
  var stagingPr = scriptEl && scriptEl.getAttribute('data-staging-pr');
  var prodUrl = scriptEl && scriptEl.getAttribute('data-prod-url');

  function mount(el) {
    if (document.body) {
      document.body.appendChild(el);
    } else {
      window.addEventListener('DOMContentLoaded', function () {
        document.body.appendChild(el);
      });
    }
  }

  function buildContainer() {
    var box = document.createElement('div');
    box.id = 'mneme-version-switcher';
    box.setAttribute('aria-label', 'Mneme version switcher');
    return box;
  }

  function appendProdLink(box, url) {
    if (!url) return;
    var link = document.createElement('a');
    link.href = url;
    link.textContent = 'Prod';
    link.target = '_blank';
    link.rel = 'noopener noreferrer';
    box.appendChild(link);
  }

  function mountStagingFallback() {
    if (!stagingPr) return;
    var box = buildContainer();
    var badge = document.createElement('label');
    badge.textContent = 'PR #' + stagingPr + ' staging';
    box.appendChild(badge);
    appendProdLink(box, prodUrl);
    mount(box);
  }

  fetch('/versions.json', { cache: 'no-cache' })
    .then(function (r) { return r.ok ? r.json() : null; })
    .then(function (data) {
      if (!data || !Array.isArray(data.versions) || data.versions.length === 0) {
        mountStagingFallback();
        return;
      }
      var box = buildContainer();
      var label = document.createElement('label');
      label.setAttribute('for', 'mneme-version-select');
      label.textContent = stagingPr ? 'Staging' : 'Version';
      box.appendChild(label);

      var select = document.createElement('select');
      select.id = 'mneme-version-select';

      var pathname = window.location.pathname || '/';
      data.versions.forEach(function (entry) {
        var opt = document.createElement('option');
        opt.value = entry.path;
        opt.textContent = entry.label;
        if (pathname === entry.path || pathname.indexOf(entry.path) === 0) {
          opt.selected = true;
        }
        select.appendChild(opt);
      });

      select.addEventListener('change', function () {
        if (select.value) {
          try {
            if (window.MnemeWebUpdater && typeof window.MnemeWebUpdater.flushBeforeNavigation === 'function') {
              window.MnemeWebUpdater.flushBeforeNavigation();
            }
          } catch (_) {}
          window.location.assign(select.value);
        }
      });

      box.appendChild(select);
      appendProdLink(box, prodUrl || data.prodUrl);
      mount(box);
    })
    .catch(function () {
      // Non-fatal: fall back to static PR badge in staging or keep app usable.
      mountStagingFallback();
    });
})();
"""


def sort_key(tag: str) -> tuple[int, int, int, int, str]:
    match = SEMVER_RE.match(tag)
    if not match:
        return (0, 0, 0, 0, tag)
    major, minor, patch, pre = match.groups()
    # Stable releases sort above prereleases of the same version.
    is_stable = 1 if pre is None else 0
    return (int(major), int(minor), int(patch), is_stable, pre or "")


def write_redirect(dest: pathlib.Path, target: str, title: str) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    html = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>{title}</title>
  <meta http-equiv="refresh" content="0; url={target}">
  <link rel="canonical" href="{target}">
  <script>window.location.replace({json.dumps(target)});</script>
</head>
<body>
  <p>Redirecting to <a href="{target}">{target}</a>...</p>
</body>
</html>
"""
    dest.write_text(html, encoding="utf-8")


def set_base_href(index_html: pathlib.Path, base_href: str) -> None:
    if not index_html.is_file():
        return
    html = index_html.read_text(encoding="utf-8")
    replacement = f'<base href="{base_href}">'
    updated, count = BASE_HREF_RE.subn(replacement, html, count=1)
    if count == 0:
        head_match = re.search(r"<head[^>]*>", html, re.IGNORECASE)
        if head_match:
            pos = head_match.end()
            updated = html[:pos] + f"\n  {replacement}" + html[pos:]
        else:
            updated = f"{replacement}\n" + html
    index_html.write_text(updated, encoding="utf-8")


def compute_build_id(build_dir: pathlib.Path) -> str:
    """Computes a deterministic 16-hex content hash for an assembled build."""
    digest = hashlib.sha256()
    files = sorted(
        (p for p in build_dir.rglob("*") if p.is_file()),
        key=lambda p: p.relative_to(build_dir).as_posix(),
    )
    for path in files:
        rel_posix = path.relative_to(build_dir).as_posix()
        if rel_posix == BUILD_ID_FILENAME:
            continue
        data = path.read_bytes()
        if rel_posix == "index.html":
            text = data.decode("utf-8")
            text = BUILD_ID_META_RE.sub("", text)
            data = text.encode("utf-8")
        digest.update(rel_posix.encode("utf-8"))
        digest.update(b"\0")
        digest.update(str(len(data)).encode("ascii"))
        digest.update(b"\0")
        digest.update(data)
    return digest.hexdigest()[:16]


def write_build_id(build_dir: pathlib.Path, build_id: str) -> None:
    payload = {"buildId": build_id}
    (build_dir / BUILD_ID_FILENAME).write_text(
        json.dumps(payload, indent=2) + "\n",
        encoding="utf-8",
    )


def inject_build_id(index_html: pathlib.Path, build_id: str) -> None:
    if not index_html.is_file():
        return
    html = index_html.read_text(encoding="utf-8")
    html = BUILD_ID_META_RE.sub("", html)
    meta = f'  <meta name="mneme-build-id" content="{build_id}">\n'
    if "</head>" in html:
        html = html.replace("</head>", f"{meta}</head>", 1)
    else:
        html = meta + html
    index_html.write_text(html, encoding="utf-8")


def inject_switcher(index_html: pathlib.Path, staging_pr: str | None = None, prod_url: str | None = None) -> None:
    if not index_html.is_file():
        return
    html = index_html.read_text(encoding="utf-8")
    if "mneme-version-switcher" in html or "/switcher.js" in html:
        return
    attrs = ""
    if staging_pr:
        attrs += f' data-staging-pr="{staging_pr}"'
    if prod_url:
        attrs += f' data-prod-url="{prod_url}"'
    snippet = (
        '  <link rel="stylesheet" href="/switcher.css">\n'
        f'  <script src="/switcher.js"{attrs} defer></script>\n'
    )
    if "</head>" in html:
        html = html.replace("</head>", f"{snippet}</head>", 1)
    else:
        html += snippet
    index_html.write_text(html, encoding="utf-8")


def extract_tarball(archive: pathlib.Path, target_dir: pathlib.Path) -> None:
    target_dir.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive, "r:gz") as tf:
        tf.extractall(target_dir, filter="data")


def assemble_staging(
    build_dir: pathlib.Path,
    output_dir: pathlib.Path,
    pr_number: str,
    prod_url: str | None,
    pr_builds_dir: pathlib.Path | None = None,
) -> None:
    raw_pr = pr_number.strip()
    if not re.fullmatch(r"\d+", raw_pr):
        raise ValueError(f"pr_number must be digits, got {pr_number!r}")
    current_pr = int(raw_pr)

    if output_dir.exists():
        shutil.rmtree(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    pr_sources: dict[int, pathlib.Path] = {}
    if pr_builds_dir and pr_builds_dir.is_dir():
        for child in pr_builds_dir.iterdir():
            if not child.is_dir():
                continue
            match = PR_DIR_RE.match(child.name)
            if not match:
                continue
            if (child / "index.html").is_file():
                pr_sources[int(match.group(1))] = child

    # Current PR's fresh build always takes precedence over cached/downloaded copies.
    pr_sources[current_pr] = build_dir

    sorted_prs = sorted(pr_sources.keys(), reverse=True)
    versions = []
    for num in sorted_prs:
        dest = output_dir / f"pr-{num}"
        shutil.copytree(pr_sources[num], dest)
        set_base_href(dest / "index.html", f"/pr-{num}/")
        build_id = compute_build_id(dest)
        write_build_id(dest, build_id)
        inject_build_id(dest / "index.html", build_id)
        inject_switcher(dest / "index.html", staging_pr=str(num), prod_url=prod_url)
        versions.append({
            "id": f"pr-{num}",
            "label": f"PR #{num}",
            "path": f"/pr-{num}/",
            "kind": "pr",
        })

    default_pr = sorted_prs[0]
    write_redirect(output_dir / "index.html", f"/pr-{default_pr}/", f"Mneme PR #{default_pr} staging")

    manifest: dict[str, object] = {
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "defaultPath": f"/pr-{default_pr}/",
        "versions": versions,
    }
    if prod_url:
        manifest["prodUrl"] = prod_url

    (output_dir / "versions.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    (output_dir / "_headers").write_text(HEADERS_CONTENT, encoding="utf-8")
    (output_dir / "switcher.css").write_text(SWITCHER_CSS, encoding="utf-8")
    (output_dir / "switcher.js").write_text(SWITCHER_JS, encoding="utf-8")


def assemble_production(
    main_build: pathlib.Path,
    releases_dir: pathlib.Path | None,
    output_dir: pathlib.Path,
) -> None:
    if output_dir.exists():
        shutil.rmtree(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    # 1. Copy main build into /main/
    main_dest = output_dir / "main"
    shutil.copytree(main_build, main_dest)
    main_build_id = compute_build_id(main_dest)
    write_build_id(main_dest, main_build_id)
    inject_build_id(main_dest / "index.html", main_build_id)
    inject_switcher(main_dest / "index.html")

    # 2. Extract each release bundle (named <tag>.tar.gz or mneme-<tag>-web.tar.gz)
    release_tags: list[str] = []
    if releases_dir and releases_dir.is_dir():
        for archive in sorted(releases_dir.glob("*.tar.gz")):
            stem = archive.name[: -len(".tar.gz")]
            if stem.startswith("mneme-") and stem.endswith("-web"):
                tag = stem[len("mneme-") : -len("-web")]
            else:
                tag = stem
            if not tag or "/" in tag or tag in {"main", "latest", ".", ".."}:
                continue
            dest = output_dir / tag
            extract_tarball(archive, dest)
            tag_build_id = compute_build_id(dest)
            write_build_id(dest, tag_build_id)
            inject_build_id(dest / "index.html", tag_build_id)
            inject_switcher(dest / "index.html")
            release_tags.append(tag)

    release_tags.sort(key=sort_key, reverse=True)

    versions = []
    if release_tags:
        latest_tag = release_tags[0]
        write_redirect(output_dir / "latest" / "index.html", f"/{latest_tag}/", f"Mneme {latest_tag}")
        write_redirect(output_dir / "index.html", f"/{latest_tag}/", "Mneme")
        for idx, tag in enumerate(release_tags):
            label = f"{tag} (latest)" if idx == 0 else tag
            versions.append({"id": tag, "label": label, "path": f"/{tag}/", "kind": "release"})
    else:
        write_redirect(output_dir / "index.html", "/main/", "Mneme")

    versions.append({"id": "main", "label": "main (dev)", "path": "/main/", "kind": "branch"})

    manifest = {
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "defaultPath": f"/{release_tags[0]}/" if release_tags else "/main/",
        "versions": versions,
    }
    (output_dir / "versions.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    (output_dir / "_headers").write_text(HEADERS_CONTENT, encoding="utf-8")
    (output_dir / "switcher.css").write_text(SWITCHER_CSS, encoding="utf-8")
    (output_dir / "switcher.js").write_text(SWITCHER_JS, encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description="Assemble Mneme web deployment directory.")
    parser.add_argument("--mode", choices=["production", "staging"], required=True)
    parser.add_argument("--main-build", type=pathlib.Path, required=True)
    parser.add_argument("--releases-dir", type=pathlib.Path)
    parser.add_argument("--pr-builds-dir", type=pathlib.Path)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    parser.add_argument("--pr-number")
    parser.add_argument("--prod-url")
    args = parser.parse_args()

    if args.mode == "staging":
        if not args.pr_number:
            parser.error("--pr-number is required for --mode staging")
        assemble_staging(
            args.main_build,
            args.output,
            args.pr_number,
            args.prod_url,
            pr_builds_dir=args.pr_builds_dir,
        )
    else:
        assemble_production(args.main_build, args.releases_dir, args.output)


if __name__ == "__main__":
    main()
