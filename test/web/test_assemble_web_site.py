"""Unit tests for tool/assemble_web_site.py."""

from __future__ import annotations

import importlib.util
import json
import pathlib
import tarfile
import tempfile
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "tool" / "assemble_web_site.py"

SPEC = importlib.util.spec_from_file_location("assemble_web_site", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
assemble_web_site = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(assemble_web_site)


def make_web_build(directory: pathlib.Path, marker: str, base_href: str = "/") -> None:
    directory.mkdir(parents=True, exist_ok=True)
    index_html = (
        "<!DOCTYPE html>\n"
        '<html lang="en">\n'
        "<head>\n"
        f'  <base href="{base_href}">\n'
        f"  <title>{marker}</title>\n"
        "</head>\n"
        f"<body>{marker}</body>\n"
        "</html>\n"
    )
    (directory / "index.html").write_text(index_html, encoding="utf-8")
    (directory / "main.dart.js").write_text(f"// {marker}\n", encoding="utf-8")


class AssembleWebSiteTest(unittest.TestCase):
    def test_single_pr_staging_assembly(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            build_dir = root / "build"
            output_dir = root / "out"
            make_web_build(build_dir, "PR 42")

            assemble_web_site.assemble_staging(
                build_dir=build_dir,
                output_dir=output_dir,
                pr_number="42",
                prod_url="https://mneme.pages.dev",
            )

            pr_index = (output_dir / "pr-42" / "index.html").read_text(encoding="utf-8")
            self.assertIn('<base href="/pr-42/">', pr_index)
            self.assertIn('href="/switcher.css"', pr_index)
            self.assertIn('src="/switcher.js"', pr_index)
            self.assertIn('data-staging-pr="42"', pr_index)
            self.assertIn('data-prod-url="https://mneme.pages.dev"', pr_index)

            root_index = (output_dir / "index.html").read_text(encoding="utf-8")
            self.assertIn('url=/pr-42/', root_index)

            manifest = json.loads((output_dir / "versions.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["defaultPath"], "/pr-42/")
            self.assertEqual(manifest["prodUrl"], "https://mneme.pages.dev")
            self.assertEqual(
                manifest["versions"],
                [{"id": "pr-42", "label": "PR #42", "path": "/pr-42/", "kind": "pr"}],
            )

            self.assertTrue((output_dir / "_headers").is_file())
            self.assertTrue((output_dir / "switcher.css").is_file())
            switcher_js = (output_dir / "switcher.js").read_text(encoding="utf-8")
            self.assertIn("fetch('/versions.json'", switcher_js)
            self.assertIn("mountStagingFallback", switcher_js)

    def test_multi_pr_staging_assembly_override_and_filtering(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            current_build = root / "current"
            pr_builds_dir = root / "pr-builds"
            output_dir = root / "out"

            make_web_build(current_build, "PR 11 fresh")
            make_web_build(pr_builds_dir / "pr-10", "PR 10")
            make_web_build(pr_builds_dir / "pr-11", "PR 11 stale")
            make_web_build(pr_builds_dir / "pr-12", "PR 12")
            make_web_build(pr_builds_dir / "foo", "Invalid dir name")
            (pr_builds_dir / "pr-99").mkdir(parents=True)
            (pr_builds_dir / "pr-99" / "notes.txt").write_text("missing index", encoding="utf-8")

            assemble_web_site.assemble_staging(
                build_dir=current_build,
                output_dir=output_dir,
                pr_number="11",
                prod_url=None,
                pr_builds_dir=pr_builds_dir,
            )

            manifest = json.loads((output_dir / "versions.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["defaultPath"], "/pr-12/")
            self.assertNotIn("prodUrl", manifest)
            self.assertEqual(
                [entry["id"] for entry in manifest["versions"]],
                ["pr-12", "pr-11", "pr-10"],
            )
            self.assertEqual(
                [entry["label"] for entry in manifest["versions"]],
                ["PR #12", "PR #11", "PR #10"],
            )

            self.assertFalse((output_dir / "foo").exists())
            self.assertFalse((output_dir / "pr-99").exists())

            for pr_num in (10, 11, 12):
                html = (output_dir / f"pr-{pr_num}" / "index.html").read_text(encoding="utf-8")
                self.assertIn(f'<base href="/pr-{pr_num}/">', html)
                self.assertIn(f'data-staging-pr="{pr_num}"', html)

            pr11_js = (output_dir / "pr-11" / "main.dart.js").read_text(encoding="utf-8")
            self.assertIn("PR 11 fresh", pr11_js)
            self.assertNotIn("stale", pr11_js)

    def test_invalid_pr_number_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            build_dir = root / "build"
            make_web_build(build_dir, "Bad")
            with self.assertRaises(ValueError):
                assemble_web_site.assemble_staging(
                    build_dir=build_dir,
                    output_dir=root / "out",
                    pr_number="../12",
                    prod_url=None,
                )

    def test_set_base_href_variants(self) -> None:
        cases = [
            ('<head>\n  <base href="/">\n</head>', '<head>\n  <base href="/pr-7/">\n</head>'),
            ('<head>\n  <base href="/" />\n</head>', '<head>\n  <base href="/pr-7/">\n</head>'),
            ('<head>\n  <base href="/old/">\n</head>', '<head>\n  <base href="/pr-7/">\n</head>'),
            ('<head>\n  <title>No base</title>\n</head>', '<head>\n  <base href="/pr-7/">\n  <title>No base</title>\n</head>'),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            index_file = pathlib.Path(tmp) / "index.html"
            for raw, expected in cases:
                with self.subTest(raw=raw):
                    index_file.write_text(raw, encoding="utf-8")
                    assemble_web_site.set_base_href(index_file, "/pr-7/")
                    self.assertEqual(index_file.read_text(encoding="utf-8"), expected)

    def test_assemble_production_layout(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            main_build = root / "main-build"
            rel_src = root / "rel-v1.0.0"
            releases_dir = root / "releases"
            output_dir = root / "out"

            make_web_build(main_build, "main", base_href="/main/")
            make_web_build(rel_src, "v1.0.0", base_href="/v1.0.0/")
            releases_dir.mkdir(parents=True)
            with tarfile.open(releases_dir / "mneme-v1.0.0-web.tar.gz", "w:gz") as tf:
                for path in rel_src.rglob("*"):
                    tf.add(path, arcname=path.relative_to(rel_src))

            assemble_web_site.assemble_production(
                main_build=main_build,
                releases_dir=releases_dir,
                output_dir=output_dir,
            )

            self.assertTrue((output_dir / "main" / "index.html").is_file())
            self.assertTrue((output_dir / "v1.0.0" / "index.html").is_file())
            self.assertTrue((output_dir / "latest" / "index.html").is_file())
            self.assertTrue((output_dir / "_headers").is_file())
            self.assertIn("url=/v1.0.0/", (output_dir / "index.html").read_text(encoding="utf-8"))
            self.assertIn("url=/v1.0.0/", (output_dir / "latest" / "index.html").read_text(encoding="utf-8"))

            manifest = json.loads((output_dir / "versions.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["defaultPath"], "/v1.0.0/")
            self.assertEqual(
                [entry["id"] for entry in manifest["versions"]],
                ["v1.0.0", "main"],
            )

            for version in ("main", "v1.0.0"):
                build_meta = json.loads(
                    (output_dir / version / "build_id.json").read_text(encoding="utf-8")
                )
                build_id = build_meta["buildId"]
                self.assertEqual(len(build_id), 16)
                html = (output_dir / version / "index.html").read_text(encoding="utf-8")
                self.assertIn(f'<meta name="mneme-build-id" content="{build_id}">', html)

            headers = (output_dir / "_headers").read_text(encoding="utf-8")
            self.assertIn("/:version/build_id.json\n  Cache-Control: no-store", headers)
            self.assertIn("/:version/index.html\n  Cache-Control: no-cache", headers)
            self.assertIn("/:version/flutter_bootstrap.js\n  Cache-Control: no-cache", headers)
            self.assertIn("/:version/main.dart.js\n  Cache-Control: no-cache", headers)
            self.assertIn("/:version/mneme_web_updater.js\n  Cache-Control: no-cache", headers)
            self.assertIn("/build_id.json\n  Cache-Control: no-store", headers)

            switcher_js = (output_dir / "switcher.js").read_text(encoding="utf-8")
            self.assertIn("flushBeforeNavigation", switcher_js)

    def test_build_id_is_deterministic_and_sensitive_to_content(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pr_a = root / "pr-a"
            pr_b = root / "pr-b"
            out1 = root / "out1"
            out2 = root / "out2"
            make_web_build(pr_a, "same content")
            make_web_build(pr_b, "changed content")

            assemble_web_site.assemble_staging(
                build_dir=pr_a,
                output_dir=out1,
                pr_number="10",
                prod_url=None,
            )
            assemble_web_site.assemble_staging(
                build_dir=pr_a,
                output_dir=out2,
                pr_number="10",
                prod_url=None,
            )

            id1 = json.loads((out1 / "pr-10" / "build_id.json").read_text(encoding="utf-8"))["buildId"]
            id2 = json.loads((out2 / "pr-10" / "build_id.json").read_text(encoding="utf-8"))["buildId"]
            self.assertEqual(id1, id2)

            assemble_web_site.assemble_staging(
                build_dir=pr_b,
                output_dir=out2,
                pr_number="10",
                prod_url=None,
            )
            id3 = json.loads((out2 / "pr-10" / "build_id.json").read_text(encoding="utf-8"))["buildId"]
            self.assertNotEqual(id1, id3)

            # Unrelated PR directory keeps its exact build ID across reassembly.
            pr_other_dir = root / "pr-builds"
            make_web_build(pr_other_dir / "pr-7", "untouched pr")
            assemble_web_site.assemble_staging(
                build_dir=pr_a,
                output_dir=out1,
                pr_number="10",
                prod_url=None,
                pr_builds_dir=pr_other_dir,
            )
            assemble_web_site.assemble_staging(
                build_dir=pr_b,
                output_dir=out2,
                pr_number="10",
                prod_url=None,
                pr_builds_dir=pr_other_dir,
            )
            pr7_1 = json.loads((out1 / "pr-7" / "build_id.json").read_text(encoding="utf-8"))["buildId"]
            pr7_2 = json.loads((out2 / "pr-7" / "build_id.json").read_text(encoding="utf-8"))["buildId"]
            self.assertEqual(pr7_1, pr7_2)

    def test_inject_build_id_is_idempotent(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            index_file = pathlib.Path(tmp) / "index.html"
            index_file.write_text("<head>\n  <title>Test</title>\n</head>\n", encoding="utf-8")
            assemble_web_site.inject_build_id(index_file, "aaaa1111bbbb2222")
            assemble_web_site.inject_build_id(index_file, "cccc3333dddd4444")
            html = index_file.read_text(encoding="utf-8")
            self.assertEqual(html.count("mneme-build-id"), 1)
            self.assertIn('content="cccc3333dddd4444"', html)
            self.assertNotIn("aaaa1111bbbb2222", html)

            # Hashing ignores an existing mneme-build-id meta tag.
            first_hash = assemble_web_site.compute_build_id(pathlib.Path(tmp))
            assemble_web_site.inject_build_id(index_file, "eeee5555ffff6666")
            second_hash = assemble_web_site.compute_build_id(pathlib.Path(tmp))
            self.assertEqual(first_hash, second_hash)


if __name__ == "__main__":
    unittest.main()
