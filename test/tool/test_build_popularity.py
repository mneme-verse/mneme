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

            views = {
                "ru.wikipedia": {
                    "Пушкин, Александр Сергеевич": 5000,
                    "Евгений Онегин": 2000,
                    "Сон": 999999,  # short single word -> must be ignored!
                    "Зимнее утро (стихотворение)": 700,
                },
                "ru.wikisource": {
                    "Автор:Александр Сергеевич Пушкин": 1000,
                    "Евгений Онегин (Пушкин)": 3500,
                    "Я помню чудное мгновенье (Пушкин)": 1200,
                    "Сон": 99999,  # length 3 (< 4) -> must be ignored!
                },
                "en.wikipedia": {
                    "Edgar Allan Poe": 8000,
                    "The Raven": 4000,
                    "May": 500000,  # short single word -> must be ignored!
                },
                "en.wikisource": {
                    "Author:Edgar Allan Poe": 500,
                    "The Raven (Poe)": 1500,
                },
            }

            ru_res = bp.match_corpus_popularity(db_path, views, "ru")
            self.assertEqual(ru_res["authors"]["Александр Сергеевич Пушкин"], 6000)
            # Author-disambiguated P1 wins over bare title.
            self.assertEqual(ru_res["poems"]["ru:onegin"], 3500)
            # First-line matching for "* * *" poem.
            self.assertEqual(ru_res["poems"]["ru:chudnoe"], 1200)
            # Literary form disambiguator P2.
            self.assertEqual(ru_res["poems"]["ru:zimnee"], 700)
            # Short generic word "Сон" ignored.
            self.assertNotIn("ru:son", ru_res["poems"])

            en_res = bp.match_corpus_popularity(db_path, views, "en")
            self.assertEqual(en_res["authors"]["Edgar Allan Poe"], 8500)
            self.assertEqual(en_res["poems"]["en:raven"], 1500)
            self.assertNotIn("en:may", en_res["poems"])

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
                self.assertEqual(poem_pop, 3500)
                self.assertEqual(author_pop, 6000)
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


if __name__ == "__main__":
    unittest.main()
