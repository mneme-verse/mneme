"""Unit tests for tool/build_popularity.py (fully offline)."""

from __future__ import annotations

import bz2
import io
import json
import sqlite3
import tempfile
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tool"))
import build_popularity as bp  # noqa: E402


class _FakeResponse:
    def __init__(self, data: bytes) -> None:
        self._buf = io.BytesIO(data)

    def read(self, size: int = -1) -> bytes:
        return self._buf.read(size)

    def __enter__(self) -> _FakeResponse:
        return self

    def __exit__(self, exc_type: object, exc: object, tb: object) -> None:
        return None


def _create_sample_corpus_db(db_path: Path, *, with_popularity_col: bool = False) -> None:
    conn = sqlite3.connect(str(db_path))
    try:
        pop_col = ", popularity INTEGER" if with_popularity_col else ""
        conn.execute(
            f"""
            CREATE TABLE poems (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                author_names TEXT NOT NULL,
                body TEXT NOT NULL,
                year TEXT,
                alt_titles TEXT,
                poem_key TEXT NOT NULL UNIQUE,
                language TEXT NOT NULL,
                content_hash TEXT NOT NULL
                {pop_col}
            )
            """
        )
        conn.execute(
            f"""
            CREATE TABLE authors (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                poem_count INTEGER NOT NULL DEFAULT 0
                {pop_col}
            )
            """
        )
        conn.executemany(
            "INSERT INTO authors (id, name, poem_count) VALUES (?, ?, ?)",
            [
                (1, "Александр Сергеевич Пушкин", 10),
                (2, "Edgar Allan Poe", 5),
                (3, "Unknown Poet", 1),
            ],
        )
        conn.executemany(
            """
            INSERT INTO poems (
                title, author_names, body, year, alt_titles, poem_key, language, content_hash
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                (
                    "Евгений Онегин",
                    "Александр Сергеевич Пушкин",
                    "Мой дядя самых честных правил",
                    "1833",
                    None,
                    "ru:onegin",
                    "ru",
                    "a" * 64,
                ),
                (
                    "* * *",
                    "Александр Сергеевич Пушкин",
                    "Я помню чудное мгновенье\nПередо мной явилась ты",
                    "1825",
                    None,
                    "ru:chudnoe",
                    "ru",
                    "b" * 64,
                ),
                (
                    "Сон",
                    "Александр Сергеевич Пушкин",
                    "Не знаю, где приют твоей гордыне",
                    "1816",
                    None,
                    "ru:son",
                    "ru",
                    "c" * 64,
                ),
                (
                    "Зимнее утро",
                    "Александр Сергеевич Пушкин",
                    "Мороз и солнце; день чудесный!",
                    "1829",
                    None,
                    "ru:zimnee",
                    "ru",
                    "d" * 64,
                ),
                (
                    "The Raven",
                    "Edgar Allan Poe",
                    "Once upon a midnight dreary",
                    "1845",
                    "Raven",
                    "en:raven",
                    "en",
                    "e" * 64,
                ),
                (
                    "May",
                    "Unknown Poet",
                    "Spring arrives",
                    "1850",
                    None,
                    "en:may",
                    "en",
                    "f" * 64,
                ),
            ],
        )
        conn.commit()
    finally:
        conn.close()


class BuildPopularityTest(unittest.TestCase):
    def test_parse_month_and_dump_url(self) -> None:
        self.assertEqual(bp.parse_month_spec("2026-03"), (2026, 3))
        self.assertEqual(
            bp.dump_url_for_month(2026, 3),
            "https://dumps.wikimedia.org/other/pageview_complete/monthly/"
            "2026/2026-03/pageviews-202603-user.bz2",
        )
        with self.assertRaises(ValueError):
            bp.parse_month_spec("2026-13")
        with self.assertRaises(ValueError):
            bp.parse_month_spec("2026/03")

    def test_target_wikis_includes_norwegian_variants(self) -> None:
        no_wikis = bp.target_wikis_for_language("no")
        self.assertIn("nb.wikipedia", no_wikis["wikipedia"])
        self.assertIn("nn.wikisource", no_wikis["wikisource"])
        all_w = bp.all_target_wikis(["ru", "no"])
        self.assertIn("ru.wikisource", all_w)
        self.assertIn("nb.wikisource", all_w)

    def test_parse_pageview_line_6col_5col_and_filters(self) -> None:
        targets = {"ru.wikisource", "ru.wikipedia", "en.wikisource", "en.wikipedia"}
        # 6-column row with percent-encoding
        self.assertEqual(
            bp.parse_pageview_line(
                "ru.wikisource %D0%90%D0%B2%D1%82%D0%BE%D1%80:%D0%9F%D1%83%D1%88%D0%BA%D0%B8%D0%BD 123 desktop 42 A10\n",
                targets,
            ),
            ("ru.wikisource", "Автор:Пушкин", 42),
        )
        # 5-column row (missing page_id per official readme)
        self.assertEqual(
            bp.parse_pageview_line("en.wikipedia The_Raven mobile-web 100 A50B50\n", targets),
            ("en.wikipedia", "The Raven", 100),
        )
        # Keep Author: namespace
        self.assertEqual(
            bp.parse_pageview_line("en.wikisource Author:Edgar_Allan_Poe 99 desktop 15 A15\n", targets),
            ("en.wikisource", "Author:Edgar Allan Poe", 15),
        )
        # Skip non-content namespaces, bots/unknown access, wrong wiki, bad counts
        for bad in (
            "",
            "fr.wikipedia Bonjour 1 desktop 10 A10",
            "en.wikipedia Special:Search 1 desktop 10 A10",
            "ru.wikipedia Служебная:Поиск 1 desktop 10 A10",
            "ru.wikisource Обсуждение:Пушкин 1 desktop 10 A10",
            "en.wikipedia Main_Page 1 spider 10 A10",
            "en.wikipedia Main_Page 1 desktop notanint A10",
            "en.wikipedia Main_Page 1 desktop 0 A10",
            "en.wikipedia - 1 desktop 5 A5",
            "bad columns",
        ):
            self.assertIsNone(bp.parse_pageview_line(bad, targets), f"should skip: {bad!r}")

    def test_aggregate_bz2_and_wikisource_subpage_rollup(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            dump = Path(tmp) / "pageviews-202601-user.bz2"
            lines = "\n".join(
                [
                    "ru.wikisource Евгений_Онегин_(Пушкин) 1 desktop 100 A100",
                    "ru.wikisource Евгений_Онегин_(Пушкин)/Глава_первая 2 mobile-web 250 A250",
                    "ru.wikisource Евгений_Онегин_(Пушкин)/Глава_первая 2 desktop 50 A50",
                    "ru.wikisource Автор:Александр_Сергеевич_Пушкин 3 desktop 80 A80",
                    "ru.wikisource Автор:Александр_Сергеевич_Пушкин/Стихотворения 4 desktop 20 A20",
                    "ru.wikipedia Пушкин,_Александр_Сергеевич 5 mobile-app 500 A500",
                    "ru.wikipedia Служебная:Поиск 6 desktop 9999 A9999",
                ]
            )
            dump.write_bytes(bz2.compress(lines.encode("utf-8")))

            views = bp.aggregate_dump_files([dump], {"ru.wikisource", "ru.wikipedia"})
            self.assertEqual(views["ru.wikisource"]["Евгений Онегин (Пушкин)"], 400)
            self.assertEqual(views["ru.wikisource"]["Автор:Александр Сергеевич Пушкин"], 100)
            self.assertEqual(views["ru.wikipedia"]["Пушкин, Александр Сергеевич"], 500)
            self.assertNotIn("Служебная:Поиск", views["ru.wikipedia"])

    def test_match_corpus_popularity_priorities_and_guards(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "mixed.db"
            _create_sample_corpus_db(db_path)
            conn = sqlite3.connect(str(db_path))
            try:
                conn.executemany(
                    """
                    INSERT INTO poems (
                        title, author_names, body, year, alt_titles, poem_key, language, content_hash
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [
                        (
                            "К ***",
                            "Александр Сергеевич Пушкин",
                            "Уникальная первая строка стиха",
                            "1825",
                            None,
                            "ru:k-stars",
                            "ru",
                            "1" * 64,
                        ),
                        (
                            "Евгений Онегин / Глава первая",
                            "Александр Сергеевич Пушкин",
                            "Мой дядя самых честных правил в главе",
                            "1825",
                            None,
                            "ru:onegin-ch1",
                            "ru",
                            "2" * 64,
                        ),
                        (
                            "Неустроенность | «Знаки Зодиака...»",
                            "Александр Сергеевич Пушкин",
                            "Короткая строка",
                            "1826",
                            None,
                            "ru:pipe-title",
                            "ru",
                            "3" * 64,
                        ),
                        (
                            "Blue",
                            "Edgar Allan Poe",
                            "A color poem",
                            "1840",
                            None,
                            "en:blue",
                            "en",
                            "4" * 64,
                        ),
                        (
                            "Vision",
                            "Edgar Allan Poe",
                            "A dream vision",
                            "1841",
                            None,
                            "en:vision",
                            "en",
                            "5" * 64,
                        ),
                        (
                            "United States",
                            "Unknown Poet",
                            "A country ode",
                            "1851",
                            None,
                            "en:us",
                            "en",
                            "6" * 64,
                        ),
                        (
                            "Don Quixote",
                            "Unknown Poet",
                            "Knight poem",
                            "1852",
                            None,
                            "en:quixote",
                            "en",
                            "7" * 64,
                        ),
                    ],
                )
                conn.commit()
            finally:
                conn.close()

            views = {
                "ru.wikipedia": {
                    "Пушкин, Александр Сергеевич": 5000,
                    "Евгений Онегин": 2000,  # undisambiguated WP exact -> ignored for poems!
                    "Евгений Онегин (роман в стихах)": 900,  # multi-word literary marker -> counted
                    "Сон": 999999,  # short single word -> ignored
                    "Зимнее утро (стихотворение)": 700,
                    "К (Пушкин)": 5150,  # cand length < 4 -> ignored
                    "Неустроенность (Пушкин)": 400,  # pipe-split prefix -> counted
                    "Знаки Зодиака": 50000,  # undisambiguated WP exact -> ignored
                },
                "ru.wikisource": {
                    "Автор:Александр Сергеевич Пушкин": 1000,
                    "Евгений Онегин (Пушкин)": 3500,
                    "Евгений Онегин": 120,  # WS exact -> counted for winning owner
                    "Я помню чудное мгновенье (Пушкин)": 1200,
                    "Сон": 99999,  # length 3 (< 4) -> ignored
                },
                "en.wikipedia": {
                    "Edgar Allan Poe": 8000,
                    "The Raven": 4000,  # undisambiguated WP exact -> ignored for poems!
                    "United States": 918000,  # undisambiguated WP exact -> ignored!
                    "Blue (episode)": 31000,  # 'ode' inside 'episode' -> MUST NOT match
                    "Vision (Marvel Cinematic Universe)": 32000,  # 'vers' inside 'Universe' -> MUST NOT match
                    "May": 500000,  # short single word -> ignored
                },
                "en.wikisource": {
                    "Author:Edgar Allan Poe": 500,
                    "The Raven (Poe)": 1500,
                    "The Raven": 300,  # WS exact -> counted
                },
            }

            ru_res = bp.match_corpus_popularity(db_path, views, "ru")
            # bio: round(6000 * 10^2 / (10^2 + 60^2)) = 162; dedup P1: 3500 + 1200 + 400 = 5100
            self.assertEqual(ru_res["authors"]["Александр Сергеевич Пушкин"], 5262)
            # P1 (WS author-disambig 3500) + P2 (WP multi-word literary 900) + P3 (WS exact 120);
            # undisambiguated ru.wikipedia "Евгений Онегин" (2000) is NOT counted.
            self.assertEqual(ru_res["poems"]["ru:onegin"], 4520)
            # Chapter title shares P1 author-disambiguated hits via " / " prefix.
            self.assertEqual(ru_res["poems"]["ru:onegin-ch1"], 3500)
            # Pipe-split prefix matched P1; undisambiguated "Знаки Зодиака" ignored.
            self.assertEqual(ru_res["poems"]["ru:pipe-title"], 400)
            # First-line matching for "* * *" poem.
            self.assertEqual(ru_res["poems"]["ru:chudnoe"], 1200)
            # Literary form disambiguator P2.
            self.assertEqual(ru_res["poems"]["ru:zimnee"], 700)
            # Short generic word "Сон" and "К ***" -> "к" ignored.
            self.assertNotIn("ru:son", ru_res["poems"])
            self.assertNotIn("ru:k-stars", ru_res["poems"])

            en_res = bp.match_corpus_popularity(db_path, views, "en")
            # bio: round(8500 * 5^2 / (5^2 + 60^2)) = 59; dedup P1: 1500
            self.assertEqual(en_res["authors"]["Edgar Allan Poe"], 1559)
            # P1 (WS author-disambig 1500) + P3 (WS exact 300); undisambiguated WP exact ignored.
            self.assertEqual(en_res["poems"]["en:raven"], 1800)
            self.assertNotIn("en:may", en_res["poems"])
            self.assertNotIn("en:us", en_res["poems"])
            self.assertNotIn("en:blue", en_res["poems"])
            self.assertNotIn("en:vision", en_res["poems"])
            self.assertNotIn("en:quixote", en_res["poems"])

    def test_write_snapshot_and_apply_db(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "ru.db"
            out_path = Path(tmp) / "popularity" / "ru.json"
            _create_sample_corpus_db(db_path, with_popularity_col=False)
            result = {
                "authors": {"Александр Сергеевич Пушкин": 6000},
                "poems": {"ru:onegin": 3500},
            }
            bp.write_popularity_snapshot(out_path, "ru", ["2026-01"], result)
            payload = json.loads(out_path.read_text(encoding="utf-8"))
            self.assertEqual(payload["license"], "CC0-1.0")
            self.assertEqual(payload["language"], "ru")
            self.assertEqual(payload["poems"], {"ru:onegin": 3500})

            bp.apply_popularity_to_db(db_path, result)
            conn = sqlite3.connect(str(db_path))
            try:
                poem_pop = conn.execute(
                    "SELECT popularity FROM poems WHERE poem_key = 'ru:onegin'"
                ).fetchone()[0]
                author_pop = conn.execute(
                    "SELECT popularity FROM authors WHERE name = 'Александр Сергеевич Пушкин'"
                ).fetchone()[0]
                user_version = conn.execute("PRAGMA user_version").fetchone()[0]
                self.assertEqual(poem_pop, 3500)
                self.assertEqual(author_pop, 6000)
                self.assertEqual(user_version, 5)
            finally:
                conn.close()

    def test_download_monthly_dumps_caches_and_honors_retry_after(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            dumps_dir = Path(tmp)
            sleeps: list[float] = []
            calls = 0

            def fake_opener(req: object, timeout: int = 120) -> _FakeResponse:
                nonlocal calls
                calls += 1
                self.assertIn("mneme-corpus-builder", req.get_header("User-agent"))  # type: ignore[attr-defined]
                if calls == 1:
                    raise urllib.error.HTTPError(
                        url="https://dumps.wikimedia.org/test",
                        code=429,
                        msg="Too Many Requests",
                        hdrs={"Retry-After": "7"},  # type: ignore[arg-type]
                        fp=io.BytesIO(b""),
                    )
                return _FakeResponse(bz2.compress(b"en.wikipedia Test 1 desktop 1 A1\n"))

            paths = bp.download_monthly_dumps(
                [(2026, 1)],
                dumps_dir,
                sleep_fn=sleeps.append,
                opener=fake_opener,
            )
            self.assertEqual(len(paths), 1)
            self.assertTrue(paths[0].is_file())
            self.assertEqual(sleeps, [7.0])
            self.assertEqual(calls, 2)

            # Second run hits local cache without calling opener again.
            paths2 = bp.download_monthly_dumps(
                [(2026, 1)],
                dumps_dir,
                sleep_fn=sleeps.append,
                opener=fake_opener,
            )
            self.assertEqual(paths2, paths)
            self.assertEqual(calls, 2)

    def test_main_with_local_dump_files(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_dir = root / "dbs"
            out_dir = root / "out"
            db_dir.mkdir()
            _create_sample_corpus_db(db_dir / "ru.db")
            dump = root / "sample.txt"
            dump.write_text(
                "ru.wikisource Евгений_Онегин_(Пушкин) 1 desktop 300 A300\n",
                encoding="utf-8",
            )
            code = bp.main(
                [
                    "--languages=ru",
                    f"--dump-files={dump}",
                    f"--db-dir={db_dir}",
                    f"--output-dir={out_dir}",
                    "--apply-db",
                ]
            )
            self.assertEqual(code, 0)
            data = json.loads((out_dir / "ru.json").read_text(encoding="utf-8"))
            self.assertEqual(data["poems"], {"ru:onegin": 300})

    def test_enrich_release_pack_updates_full_catalog_manifest_and_summary(self) -> None:
        import gzip
        import hashlib

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src_dir = root / "src"
            pack_dir = root / "pack"
            out_dir = root / "pop"
            summary_path = root / "summary.md"
            src_dir.mkdir()

            full_db = src_dir / "ru.db"
            cat_db = src_dir / "ru.catalog.db"
            _create_sample_corpus_db(full_db, with_popularity_col=False)
            _create_sample_corpus_db(cat_db, with_popularity_col=False)

            full_gz_bytes = gzip.compress(full_db.read_bytes(), mtime=0)
            cat_gz_bytes = gzip.compress(cat_db.read_bytes(), mtime=0)
            shard_bytes = gzip.compress(b"shard", mtime=0)

            assets = {
                "ru.db.gz": full_gz_bytes,
                "ru.catalog.db.gz": cat_gz_bytes,
                "ru.shard.b001.db.gz": shard_bytes,
            }
            manifest = {
                "ru": {
                    "file": "ru.db.gz",
                    "size": len(full_gz_bytes),
                    "uncompressed_size": full_db.stat().st_size,
                    "sha256": hashlib.sha256(full_gz_bytes).hexdigest(),
                    "version": "1.0+7",
                    "schema_version": 3,
                    "modules": {
                        "catalog": {
                            "file": "ru.catalog.db.gz",
                            "size": len(cat_gz_bytes),
                            "sha256": hashlib.sha256(cat_gz_bytes).hexdigest(),
                        },
                        "shards": {
                            "b001": {
                                "file": "ru.shard.b001.db.gz",
                                "size": len(shard_bytes),
                                "sha256": hashlib.sha256(shard_bytes).hexdigest(),
                            }
                        },
                    },
                }
            }
            assets["manifest.json"] = json.dumps(manifest).encode("utf-8")

            def fake_opener(req: object, timeout: int = 180) -> _FakeResponse:
                self.assertIn("mneme-corpus-builder", req.get_header("User-agent"))  # type: ignore[attr-defined]
                name = req.full_url.rsplit("/", 1)[-1]  # type: ignore[attr-defined]
                return _FakeResponse(assets[name])

            updated = bp.enrich_release_pack(
                source_base_url="https://example.r2.dev/data-v1.0+7",
                target_version="1.0+8",
                languages=["ru"],
                views_by_wiki={
                    "ru.wikisource": {"Евгений Онегин (Пушкин)": 500},
                    "ru.wikipedia": {"Пушкин, Александр Сергеевич": 900},
                },
                month_labels=["2026-11"],
                pack_dir=pack_dir,
                output_dir=out_dir,
                summary_file=summary_path,
                opener=fake_opener,
            )

            ru_entry = updated["ru"]
            self.assertEqual(ru_entry["version"], "1.0+8")  # type: ignore[index]
            self.assertEqual(ru_entry["schema_version"], 5)  # type: ignore[index]
            # Unmodified shard metadata stays identical.
            self.assertEqual(
                ru_entry["modules"]["shards"]["b001"]["sha256"],  # type: ignore[index]
                hashlib.sha256(shard_bytes).hexdigest(),
            )
            # Full and catalog DBs both got schema v5 + popularity score.
            for gz_name in ("ru.db.gz", "ru.catalog.db.gz"):
                raw = gzip.decompress((pack_dir / gz_name).read_bytes())
                check_db = root / f"check_{gz_name}.db"
                check_db.write_bytes(raw)
                conn = sqlite3.connect(str(check_db))
                try:
                    self.assertEqual(conn.execute("PRAGMA user_version").fetchone()[0], 5)
                    self.assertEqual(
                        conn.execute(
                            "SELECT popularity FROM poems WHERE poem_key = 'ru:onegin'"
                        ).fetchone()[0],
                        500,
                    )
                finally:
                    conn.close()
            self.assertIn("data-v1.0+8", summary_path.read_text(encoding="utf-8"))
            self.assertIn("Евгений Онегин", summary_path.read_text(encoding="utf-8"))

    def test_collect_allowed_norm_bases_and_prefiltered_aggregation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "ru.db"
            _create_sample_corpus_db(db_path)
            conn = sqlite3.connect(str(db_path))
            try:
                conn.execute(
                    """
                    INSERT INTO poems (
                        title, author_names, body, year, alt_titles, poem_key, language, content_hash
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        "Don Quixote",
                        "Unknown Poet",
                        "Knight poem",
                        "1852",
                        None,
                        "en:quixote",
                        "en",
                        "7" * 64,
                    ),
                )
                conn.commit()
            finally:
                conn.close()
            allowed = bp.collect_allowed_norm_bases([db_path])
            self.assertIn("евгений онегин", allowed)
            self.assertIn("пушкин, александр сергеевич", allowed)
            self.assertIn("the raven", allowed)

            dump = Path(tmp) / "pageviews.txt"
            dump.write_text(
                "\n".join(
                    [
                        # First row for title has invalid access; second valid row MUST count.
                        "ru.wikisource Евгений_Онегин_(Пушкин) 1 spider 999 A999",
                        "ru.wikisource Евгений_Онегин_(Пушкин) 1 desktop 100 A100",
                        # First row has 0 views; second valid row MUST count.
                        "ru.wikisource Евгений_Онегин_(Пушкин)/Глава_первая 2 desktop 0 A0",
                        "ru.wikisource Евгений_Онегин_(Пушкин)/Глава_первая 2 mobile-web 250 A250",
                        # Author namespace match.
                        "ru.wikisource Автор:Александр_Сергеевич_Пушкин 3 desktop 80 A80",
                        "ru.wikisource Автор:Александр_Сергеевич_Пушкин/Стихи 4 desktop 20 A20",
                        # Bare unqualified book subpage MUST NOT roll up into Don Quixote.
                        "en.wikisource Don_Quixote/Chapter_1 9 desktop 5000 A5000",
                        # Unrelated articles MUST be dropped before aggregation.
                        "ru.wikipedia Случайная_статья 5 desktop 50000 A50000",
                        "en.wikipedia Unrelated_Article_(2026) 6 desktop 10000 A10000",
                        # Exact + disambiguated allowed matches.
                        "en.wikipedia The_Raven 7 desktop 400 A400",
                        "en.wikipedia The_Raven_(poem) 8 mobile-app 50 A50",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )
            views = bp.aggregate_dump_files(
                [dump],
                {"ru.wikisource", "ru.wikipedia", "en.wikisource", "en.wikipedia"},
                allowed_norm_bases=allowed,
            )
            # Parent title got both direct + subpage rollup; subpage itself is not in allowed.
            self.assertEqual(views["ru.wikisource"]["Евгений Онегин (Пушкин)"], 350)
            self.assertNotIn("Евгений Онегин (Пушкин)/Глава первая", views["ru.wikisource"])
            self.assertEqual(views["ru.wikisource"]["Автор:Александр Сергеевич Пушкин"], 100)
            self.assertNotIn("en.wikisource", views)
            self.assertNotIn("ru.wikipedia", views)
            self.assertEqual(views["en.wikipedia"]["The Raven"], 400)
            self.assertEqual(views["en.wikipedia"]["The Raven (poem)"], 50)
            self.assertNotIn("Unrelated Article (2026)", views["en.wikipedia"])

    def test_main_with_dump_files_and_months_uses_month_labels(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_dir = root / "dbs"
            out_dir = root / "out"
            db_dir.mkdir()
            _create_sample_corpus_db(db_dir / "ru.db")
            dump = root / "filtered-202611-ru-en.txt"
            dump.write_text(
                "ru.wikisource Евгений_Онегин_(Пушкин) 1 desktop 300 A300\n"
                "ru.wikipedia Unrelated_Page 2 desktop 99999 A99999\n",
                encoding="utf-8",
            )
            code = bp.main(
                [
                    "--languages=ru",
                    "--months=2026-11",
                    f"--dump-files={dump}",
                    f"--db-dir={db_dir}",
                    f"--output-dir={out_dir}",
                ]
            )
            self.assertEqual(code, 0)
            data = json.loads((out_dir / "ru.json").read_text(encoding="utf-8"))
            self.assertEqual(data["months"], ["2026-11"])
            self.assertEqual(data["poems"], {"ru:onegin": 300})

    def test_rust_and_python_aggregator_parity(self) -> None:
        rust_bin = bp.find_rust_aggregator()
        if rust_bin is None:
            self.skipTest("pageview_aggregator release binary not built")
        import bz2

        lines = [
            # Invalid access + valid row on same title
            "ru.wikisource Евгений_Онегин_(Пушкин) 1 spider 999 A999",
            "ru.wikisource Евгений_Онегин_(Пушкин) 1 desktop 100 A100",
            # Percent-encoded UTF-8 + zero row + subpage rollup
            "ru.wikisource %D0%95%D0%B2%D0%B3%D0%B5%D0%BD%D0%B8%D0%B9_%D0%9E%D0%BD%D0%B5%D0%B3%D0%B8%D0%BD_(%D0%9F%D1%83%D1%88%D0%BA%D0%B8%D0%BD)/%D0%93%D0%BB%D0%B0%D0%B2%D0%B0_1 2 desktop 0 A0",
            "ru.wikisource %D0%95%D0%B2%D0%B3%D0%B5%D0%BD%D0%B8%D0%B9_%D0%9E%D0%BD%D0%B5%D0%B3%D0%B8%D0%BD_(%D0%9F%D1%83%D1%88%D0%BA%D0%B8%D0%BD)/%D0%93%D0%BB%D0%B0%D0%B2%D0%B0_1 2 mobile-web 250 A250",
            # ё -> е and NFD decomposed accent parity
            "ru.wikisource Ёлка 3 desktop 12 A12",
            "en.wikipedia Cafe\u0301_Song 4 desktop 30 A30",
            # Edge punctuation + author namespace + unqualified subpage exclusion
            "ru.wikisource «Зимнее_утро» 5 desktop 40 A40",
            "ru.wikisource Автор:Александр_Сергеевич_Пушкин 6 desktop 80 A80",
            "ru.wikisource Автор:Александр_Сергеевич_Пушкин/Стихи 7 desktop 20 A20",
            "en.wikisource Don_Quixote/Chapter_1 9 desktop 5000 A5000",
            # Skip namespaces across languages
            "ru.wikisource Обсуждение:Евгений_Онегин 10 desktop 500 A500",
            "de.wikipedia Spezial:Suche 11 desktop 100 A100",
            "cs.wikipedia Diskuse:Test 12 desktop 100 A100",
            "hu.wikipedia Szerkesztő:Valaki 13 desktop 100 A100",
            "no.wikipedia Spesial:Søk 14 desktop 100 A100",
            "pt.wikipedia Especial:Pesquisar 15 desktop 100 A100",
            "sl.wikipedia Posebno:Iskanje 16 desktop 100 A100",
            # 5-col + disambiguated + malformed % + unrelated
            "en.wikipedia The_Raven desktop 400 A400",
            "en.wikipedia The_Raven_(poem) 8 mobile-app 50 A50",
            "de.wikipedia Erlkönig 17 desktop 77 A77",
            "en.wikipedia 100%_Match 18 desktop 5 A5",
            "fr.wikipedia The_Raven 19 desktop 999 A999",
            "en.wikipedia Unrelated_(2026) 20 desktop 10000 A10000",
        ]
        payload = ("\n".join(lines) + "\n").encode("utf-8")
        wikis = {
            "ru.wikisource",
            "ru.wikipedia",
            "en.wikisource",
            "en.wikipedia",
            "de.wikipedia",
            "cs.wikipedia",
            "hu.wikipedia",
            "no.wikipedia",
            "pt.wikipedia",
            "sl.wikipedia",
        }
        allowed = {
            "евгений онегин",
            "елка",
            "café song",
            "зимнее утро",
            "александр сергеевич пушкин",
            "the raven",
            "don quixote",
            "erlkönig",
            "100% match",
        }
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            plain_path = root / "sample.txt"
            bz2_path = root / "sample.bz2"
            plain_path.write_bytes(payload)
            bz2_path.write_bytes(bz2.compress(payload))

            py_plain = bp.aggregate_dump_files(
                [plain_path], wikis, allowed_norm_bases=allowed
            )
            rs_plain = bp.aggregate_dump_files(
                [plain_path], wikis, allowed_norm_bases=allowed, rust_aggregator=rust_bin
            )
            rs_bz2 = bp.aggregate_dump_files(
                [bz2_path], wikis, allowed_norm_bases=allowed, rust_aggregator=rust_bin
            )
            self.assertEqual(rs_plain, py_plain)
            self.assertEqual(rs_bz2, py_plain)

    def test_stream_and_aggregate_monthly_dumps(self) -> None:
        import bz2
        import io

        lines = (
            "ru.wikisource Евгений_Онегин_(Пушкин) 1 desktop 120 A120\n"
            "en.wikipedia The_Raven 2 mobile-web 80 A80\n"
            "en.wikipedia Unrelated 3 desktop 500 A500\n"
        ).encode("utf-8")
        compressed = bz2.compress(lines)

        class _FakeResponse:
            def __init__(self, data: bytes) -> None:
                self._buf = io.BytesIO(data)
                self.headers = {"Content-Length": str(len(data))}

            def read(self, n: int = -1) -> bytes:
                return self._buf.read(n)

            def __enter__(self) -> _FakeResponse:
                return self

            def __exit__(self, *args: object) -> None:
                pass

        with tempfile.TemporaryDirectory() as tmp:
            dumps_dir = Path(tmp)
            rust_bin = bp.find_rust_aggregator()
            views = bp.stream_and_aggregate_monthly_dumps(
                [(2026, 11)],
                dumps_dir,
                {"ru.wikisource", "en.wikipedia"},
                allowed_norm_bases={"евгений онегин", "the raven"},
                rust_aggregator=rust_bin,
                opener=lambda req, timeout=120: _FakeResponse(compressed),
            )
            self.assertEqual(views["ru.wikisource"]["Евгений Онегин (Пушкин)"], 120)
            self.assertEqual(views["en.wikipedia"]["The Raven"], 80)
            self.assertNotIn("Unrelated", views["en.wikipedia"])
            # Streaming mode must not persist the .bz2 archive on disk.
            self.assertEqual(list(dumps_dir.iterdir()), [])

    def test_main_reuse_snapshots_applies_db_and_summary(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_dir = root / "dbs"
            out_dir = root / "pop"
            summary_path = root / "summary.md"
            db_dir.mkdir()
            out_dir.mkdir()
            db_path = db_dir / "ru.db"
            _create_sample_corpus_db(db_path)
            (out_dir / "ru.json").write_text(
                json.dumps(
                    {
                        "source": "test",
                        "license": "CC0-1.0",
                        "language": "ru",
                        "months": ["2026-11"],
                        "authors": {"Александр Сергеевич Пушкин": 999},
                        "poems": {"ru:onegin": 432},
                    }
                ),
                encoding="utf-8",
            )
            code = bp.main(
                [
                    "--languages=ru",
                    "--reuse-snapshots",
                    f"--db-dir={db_dir}",
                    f"--output-dir={out_dir}",
                    "--apply-db",
                    f"--summary-file={summary_path}",
                ]
            )
            self.assertEqual(code, 0)
            conn = sqlite3.connect(str(db_path))
            try:
                self.assertEqual(
                    conn.execute(
                        "SELECT popularity FROM poems WHERE poem_key = 'ru:onegin'"
                    ).fetchone()[0],
                    432,
                )
                self.assertEqual(
                    conn.execute(
                        "SELECT popularity FROM authors WHERE name = 'Александр Сергеевич Пушкин'"
                    ).fetchone()[0],
                    999,
                )
            finally:
                conn.close()
            self.assertIn("2026-11", summary_path.read_text(encoding="utf-8"))
            self.assertIn("Евгений Онегин", summary_path.read_text(encoding="utf-8"))

    def test_stream_early_stop_and_gz_dump_file(self) -> None:
        import gzip

        lines = (
            "aa.wikipedia Ignore 1 desktop 50 A50\n"
            "en.wikipedia John_Keats 1 desktop 90 A90\n"
            "en.wikisource Ode_on_a_Grecian_Urn 1 mobile-web 40 A40\n"
            "ru.wikipedia Пушкин 1 desktop 999 A999\n"
        ).encode("utf-8")
        compressed = bz2.compress(lines)

        class _FakeResponse:
            def __init__(self, data: bytes) -> None:
                self._buf = io.BytesIO(data)
                self.headers = {"Content-Length": str(len(data))}

            def read(self, n: int = -1) -> bytes:
                return self._buf.read(n)

            def close(self) -> None:
                self._buf.close()

            def __enter__(self) -> _FakeResponse:
                return self

            def __exit__(self, *args: object) -> None:
                self.close()

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Pure-Python early stop path.
            views_py = bp.stream_and_aggregate_monthly_dumps(
                [(2026, 11)],
                root,
                {"en.wikipedia", "en.wikisource"},
                allowed_norm_bases={"john keats", "ode on a grecian urn"},
                rust_aggregator=None,
                opener=lambda req, timeout=120: _FakeResponse(compressed),
            )
            self.assertEqual(views_py["en.wikipedia"]["John Keats"], 90)
            self.assertEqual(views_py["en.wikisource"]["Ode on a Grecian Urn"], 40)
            self.assertNotIn("ru.wikipedia", views_py)

            # Reading a filtered .txt.gz dump file via --dump-files.
            db_dir = root / "dbs"
            out_dir = root / "out"
            db_dir.mkdir()
            _create_sample_corpus_db(db_dir / "ru.db")
            gz_dump = root / "ru.txt.gz"
            gz_dump.write_bytes(
                gzip.compress(
                    "ru.wikisource Евгений_Онегин_(Пушкин) desktop 777 A1\n".encode(
                        "utf-8"
                    )
                )
            )
            code = bp.main(
                [
                    "--languages=ru",
                    "--months=2026-11",
                    f"--dump-files={gz_dump}",
                    f"--db-dir={db_dir}",
                    f"--output-dir={out_dir}",
                    "--apply-db",
                ]
            )
            self.assertEqual(code, 0)
            data = json.loads((out_dir / "ru.json").read_text(encoding="utf-8"))
            self.assertEqual(data["poems"], {"ru:onegin": 777})

    def test_author_ranking_damps_low_poem_celebrities_and_adds_dedup_p1(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "ru_rank.db"
            conn = sqlite3.connect(str(db_path))
            try:
                conn.execute(
                    "CREATE TABLE poems (id INTEGER PRIMARY KEY, title TEXT, author_names TEXT, "
                    "body TEXT, year TEXT, alt_titles TEXT, poem_key TEXT UNIQUE, language TEXT, content_hash TEXT)"
                )
                conn.execute(
                    "CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT, poem_count INTEGER)"
                )
                conn.executemany(
                    "INSERT INTO authors (id, name, poem_count) VALUES (?, ?, ?)",
                    [
                        (1, "Екатерина II", 2),
                        (2, "Александр Сергеевич Пушкин", 959),
                        (3, "Владимир Владимирович Маяковский", 687),
                    ],
                )
                conn.executemany(
                    "INSERT INTO poems (title, author_names, body, year, alt_titles, poem_key, language, content_hash) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    [
                        ("Стихотворение", "Екатерина II", "Текст один", "1780", None, "ru:cath1", "ru", "1" * 64),
                        ("Стихотворение", "Александр Сергеевич Пушкин", "Текст два", "1820", None, "ru:push1", "ru", "2" * 64),
                        ("Евгений Онегин / Глава первая", "Александр Сергеевич Пушкин", "Мой дядя", "1825", None, "ru:eo1", "ru", "3" * 64),
                        ("Евгений Онегин / Глава вторая", "Александр Сергеевич Пушкин", "Деревня", "1826", None, "ru:eo2", "ru", "4" * 64),
                        ("Послушайте!", "Владимир Владимирович Маяковский", "Послушайте!", "1914", None, "ru:may1", "ru", "5" * 64),
                    ],
                )
                conn.commit()
            finally:
                conn.close()

            views = {
                "ru.wikipedia": {
                    "Екатерина II": 128120,
                    "Пушкин, Александр Сергеевич": 107565,
                    "Маяковский, Владимир Владимирович": 118295,
                },
                "ru.wikisource": {
                    "Автор:Александр Сергеевич Пушкин": 2904,
                    "Автор:Владимир Владимирович Маяковский": 1461,
                    "Стихотворение": 500,  # winning exact owner should be Pushkin, not Catherine II
                    "Евгений Онегин (Пушкин)": 16000,
                    "Послушайте! (Маяковский)": 2000,
                    "Стихотворение (Екатерина II)": 28,
                },
            }
            res = bp.match_corpus_popularity(db_path, views, "ru")
            pushkin = res["authors"]["Александр Сергеевич Пушкин"]
            mayakovsky = res["authors"]["Владимир Владимирович Маяковский"]
            catherine = res["authors"]["Екатерина II"]
            self.assertGreater(pushkin, mayakovsky)
            self.assertGreater(mayakovsky, catherine)
            self.assertLess(catherine, 300)
            # Deduplicated P1: both Eugene Onegin chapters share "евгений онегин" (16,000 once, not 32,000).
            expected_pushkin_bio = bp._damp_author_bio_views(107565 + 2904, 959)
            self.assertEqual(pushkin, expected_pushkin_bio + 16000)
            # Winning exact owner for ambiguous "Стихотворение" is Pushkin, not Catherine II.
            self.assertEqual(res["poems"]["ru:push1"], 500)
            self.assertEqual(res["poems"]["ru:cath1"], 28)

    def test_author_name_variants_avoid_middle_name_collisions_and_support_poet_disambig(self) -> None:
        self.assertEqual(
            bp._author_name_variants("William Ross Wallace"),
            {"william ross wallace", "wallace, william ross"},
        )
        self.assertTrue(bp._has_poet_marker("poet, born 1700", "en"))
        self.assertFalse(bp._has_poet_marker("poetic license", "en"))
        self.assertFalse(bp._has_poet_marker("writer", "en"))

        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "en_variants.db"
            conn = sqlite3.connect(str(db_path))
            try:
                conn.execute(
                    "CREATE TABLE poems (id INTEGER PRIMARY KEY, title TEXT, author_names TEXT, "
                    "body TEXT, year TEXT, alt_titles TEXT, poem_key TEXT UNIQUE, language TEXT, content_hash TEXT)"
                )
                conn.execute(
                    "CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT, poem_count INTEGER)"
                )
                conn.executemany(
                    "INSERT INTO authors (id, name, poem_count) VALUES (?, ?, ?)",
                    [
                        (1, "William Ross Wallace", 1),
                        (2, "Robert Herrick", 520),
                        (3, "William Shakespeare", 184),
                        (4, "Joe Hill", 3),
                    ],
                )
                conn.commit()
            finally:
                conn.close()

            views = {
                "en.wikipedia": {
                    "William Wallace": 71325,
                    "William Ross Wallace": 295,
                    "Robert Herrick": 30,
                    "Robert Herrick (poet)": 1902,
                    "William Shakespeare": 222111,
                    "William Shakespeare (playwright)": 2,
                    "Joe Hill": 837,
                    "Joe Hill (writer)": 34645,
                }
            }
            res = bp.match_corpus_popularity(db_path, views, "en")
            self.assertEqual(
                res["authors"]["William Ross Wallace"],
                bp._damp_author_bio_views(295, 1),
            )
            self.assertEqual(
                res["authors"]["Robert Herrick"],
                bp._damp_author_bio_views(1902, 520),
            )
            self.assertEqual(
                res["authors"]["William Shakespeare"],
                bp._damp_author_bio_views(222111, 184),
            )
            self.assertEqual(
                res["authors"]["Joe Hill"],
                bp._damp_author_bio_views(837, 3),
            )

    def test_unattributed_p2_poems_do_not_inflate_author_score(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "en_p2.db"
            conn = sqlite3.connect(str(db_path))
            try:
                conn.execute(
                    "CREATE TABLE poems (id INTEGER PRIMARY KEY, title TEXT, author_names TEXT, "
                    "body TEXT, year TEXT, alt_titles TEXT, poem_key TEXT UNIQUE, language TEXT, content_hash TEXT)"
                )
                conn.execute(
                    "CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT, poem_count INTEGER)"
                )
                conn.execute(
                    "INSERT INTO authors (id, name, poem_count) VALUES (1, 'Banjo Paterson', 56)"
                )
                conn.execute(
                    "INSERT INTO poems (title, author_names, body, year, alt_titles, poem_key, language, content_hash) "
                    "VALUES ('Boots', 'Banjo Paterson', 'We are marching', '1900', NULL, 'en:boots', 'en', ?)",
                    ("a" * 64,),
                )
                conn.commit()
            finally:
                conn.close()

            views = {
                "en.wikipedia": {
                    "Banjo Paterson": 6031,
                    "Boots (poem)": 64775,
                }
            }
            res = bp.match_corpus_popularity(db_path, views, "en")
            self.assertEqual(res["poems"]["en:boots"], 64775)
            self.assertEqual(
                res["authors"]["Banjo Paterson"],
                bp._damp_author_bio_views(6031, 56),
            )

    def test_roman_numeral_suffix_not_used_as_surname_hint(self) -> None:
        self.assertIsNone(bp._author_surname_hint("Екатерина II"))
        self.assertEqual(bp._author_match_hints("Екатерина II"), ["екатерина ii"])
        self.assertEqual(bp._author_surnames("Elizabeth I, Edgar Allan Poe"), ["poe"])

        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "ru_roman.db"
            conn = sqlite3.connect(str(db_path))
            try:
                conn.execute(
                    "CREATE TABLE poems (id INTEGER PRIMARY KEY, title TEXT, author_names TEXT, "
                    "body TEXT, year TEXT, alt_titles TEXT, poem_key TEXT UNIQUE, language TEXT, content_hash TEXT)"
                )
                conn.execute(
                    "CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT, poem_count INTEGER)"
                )
                conn.execute(
                    "INSERT INTO authors (id, name, poem_count) VALUES (1, 'Екатерина II', 2)"
                )
                conn.executemany(
                    "INSERT INTO poems (title, author_names, body, year, alt_titles, poem_key, language, content_hash) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    [
                        ("Песня", "Екатерина II", "Текст", "1780", None, "ru:p1", "ru", "1" * 64),
                        ("Баллада", "Екатерина II", "Текст", "1781", None, "ru:p2", "ru", "2" * 64),
                    ],
                )
                conn.commit()
            finally:
                conn.close()

            views = {
                "ru.wikisource": {
                    "Песня (Часть II)": 9999,
                    "Баллада (Екатерина II)": 28,
                }
            }
            res = bp.match_corpus_popularity(db_path, views, "ru")
            self.assertNotIn("ru:p1", res["poems"])
            self.assertEqual(res["poems"]["ru:p2"], 28)
            self.assertEqual(res["authors"]["Екатерина II"], 28)

    def test_catalog_db_first_line_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "ru_catalog.db"
            conn = sqlite3.connect(str(db_path))
            try:
                conn.execute(
                    "CREATE TABLE poems (id INTEGER PRIMARY KEY, title TEXT, author_names TEXT, "
                    "body TEXT, first_line TEXT, year TEXT, alt_titles TEXT, poem_key TEXT UNIQUE, "
                    "language TEXT, content_hash TEXT)"
                )
                conn.execute(
                    "CREATE TABLE authors (id INTEGER PRIMARY KEY, name TEXT, poem_count INTEGER)"
                )
                conn.execute(
                    "INSERT INTO authors (id, name, poem_count) VALUES (1, 'Александр Сергеевич Пушкин', 100)"
                )
                conn.execute(
                    "INSERT INTO poems (title, author_names, body, first_line, year, alt_titles, poem_key, language, content_hash) "
                    "VALUES ('* * *', 'Александр Сергеевич Пушкин', '', 'Я помню чудное мгновенье', '1825', NULL, 'ru:kern', 'ru', ?)",
                    ("a" * 64,),
                )
                conn.commit()
            finally:
                conn.close()

            allowed = bp.collect_allowed_norm_bases([db_path])
            self.assertIn("я помню чудное мгновенье", allowed)

            views = {
                "ru.wikisource": {
                    "Я помню чудное мгновенье (Пушкин)": 1234,
                }
            }
            res = bp.match_corpus_popularity(db_path, views, "ru")
            self.assertEqual(res["poems"]["ru:kern"], 1234)
            self.assertEqual(res["authors"]["Александр Сергеевич Пушкин"], 1234)

    def test_collect_manifest_files_deduplicates_catalog_primary(self) -> None:
        manifest: dict[str, object] = {
            "embedding_model": {
                "file": "emb.bin.gz",
                "sha256": "e" * 64,
                "size": 100,
            },
            "ru": {
                "file": "ru.catalog.db.zst",
                "sha256": "a" * 64,
                "size": 200,
                "modules": {
                    "catalog": {
                        "file": "ru.catalog.db.zst",
                        "sha256": "a" * 64,
                        "size": 200,
                    },
                    "fts": {
                        "file": "ru.fts.db.zst",
                        "sha256": "b" * 64,
                        "size": 300,
                    },
                    "shards": {
                        "s0": {
                            "file": "ru.shard.s0.db.zst",
                            "sha256": "c" * 64,
                            "size": 400,
                        }
                    },
                },
            },
        }
        items = bp._collect_manifest_files(manifest)
        files = [item[0] for item in items]
        self.assertEqual(
            files,
            ["emb.bin.gz", "ru.catalog.db.zst", "ru.fts.db.zst", "ru.shard.s0.db.zst"],
        )


if __name__ == "__main__":
    unittest.main()
