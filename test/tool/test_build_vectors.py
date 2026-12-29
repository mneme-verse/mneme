from __future__ import annotations

import gzip
import sqlite3
import struct
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tool"))

import build_vectors as bv  # noqa: E402


def _create_sample_poems_db(
    path: Path, rows: list[tuple[str, str, str]]
) -> None:
    conn = sqlite3.connect(str(path))
    try:
        conn.execute(
            """
            CREATE TABLE poems (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                poem_key TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                body TEXT NOT NULL
            )
            """
        )
        conn.executemany(
            "INSERT INTO poems (poem_key, title, body) VALUES (?, ?, ?)",
            rows,
        )
        conn.commit()
    finally:
        conn.close()


class BuildVectorsTest(unittest.TestCase):
    def test_encode_decode_mnv1_raw_round_trip(self) -> None:
        dims = 32
        code_bytes_len = dims // 8
        poem_keys = ["k:1", "k:2", "k:1", "k:longer-unicode-ключ"]
        rows = [
            (
                bytes([i + 1]) * code_bytes_len,
                struct.pack("<f", 0.1 * (i + 1)),
                bytes((i * 13 + j) & 0xFF for j in range(dims)),
            )
            for i in range(len(poem_keys))
        ]

        # With int8 rescore section
        payload = bv.encode_mnv1_raw(
            poem_keys, dims, rows, include_int8_rescore=True
        )
        dec_keys, dec_dims, has_int8, dec_rows = bv.decode_mnv1(payload)
        self.assertEqual(dec_keys, poem_keys)
        self.assertEqual(dec_dims, dims)
        self.assertTrue(has_int8)
        self.assertEqual(dec_rows, rows)

        # Without int8 rescore section
        rows_no_q = [(c, b"", b"") for c, _s, _q in rows]
        payload_no_q = bv.encode_mnv1_raw(
            poem_keys, dims, rows_no_q, include_int8_rescore=False
        )
        dec_keys2, dec_dims2, has_int8_2, dec_rows2 = bv.decode_mnv1(payload_no_q)
        self.assertEqual(dec_keys2, poem_keys)
        self.assertEqual(dec_dims2, dims)
        self.assertFalse(has_int8_2)
        self.assertEqual(dec_rows2, rows_no_q)

    def test_extract_bert_chunks_short_long_and_empty(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "en.db"
            long_body = "a" * 1500
            _create_sample_poems_db(
                db,
                [
                    ("en:short", "Short", "Line one\nLine two"),
                    ("en:long", "Long", long_body),
                    ("en:empty", "Empty Title", "   "),
                ],
            )
            keys, texts = bv._extract_bert_chunks(
                db, doc_prefix="search_document: ", max_chunks_per_poem=2
            )
            self.assertEqual(keys, ["en:short", "en:long", "en:long", "en:empty"])
            self.assertEqual(texts[0], "search_document: Short\nLine one\nLine two")
            self.assertEqual(texts[1], f"search_document: Long\n{long_body[:1000]}")
            self.assertEqual(texts[2], f"search_document: Long\n{long_body[1000:2200]}")
            self.assertEqual(texts[3], "search_document: Empty Title")

    def test_build_bert_vector_index_100pct_cache_hit_skips_torch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            prev_db = root / "prev.db"
            curr_db = root / "curr.db"
            prev_vec = root / "prev.vec.bin.gz"
            curr_vec = root / "curr.vec.bin.gz"
            dims = 32
            code_len = dims // 8

            sample_rows = [
                ("en:1", "Sonnet 1", "From fairest creatures we desire increase"),
                ("en:2", "Sonnet 2", "When forty winters shall besiege thy brow"),
            ]
            _create_sample_poems_db(prev_db, sample_rows)
            # Reorder rows in current DB to confirm cache keys off chunk text, not row id.
            _create_sample_poems_db(curr_db, list(reversed(sample_rows)))

            row_1 = (
                b"\x01" * code_len,
                struct.pack("<f", 0.25),
                bytes(range(dims)),
            )
            row_2 = (
                b"\x02" * code_len,
                struct.pack("<f", 0.5),
                bytes((x * 2) & 0xFF for x in range(dims)),
            )
            prev_payload = bv.encode_mnv1_raw(
                ["en:1", "en:2"], dims, [row_1, row_2], include_int8_rescore=True
            )
            prev_vec.write_bytes(gzip.compress(prev_payload, mtime=0))

            # Must succeed without torch / numpy / sentence_transformers installed.
            info = bv.build_bert_vector_index(
                "nonexistent/model",
                curr_db,
                curr_vec,
                output_dims=dims,
                include_int8_rescore=True,
                prev_db=prev_db,
                prev_vectors=prev_vec,
            )
            self.assertEqual(info["count"], 2)
            self.assertEqual(info["dims"], dims)

            dec_keys, dec_dims, has_int8, dec_rows = bv.decode_mnv1(
                gzip.decompress(curr_vec.read_bytes())
            )
            self.assertEqual(dec_keys, ["en:2", "en:1"])
            self.assertEqual(dec_dims, dims)
            self.assertTrue(has_int8)
            self.assertEqual(dec_rows, [row_2, row_1])

    def test_load_prev_vector_cache_handles_mismatch_safely(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            prev_db = root / "prev.db"
            prev_vec = root / "prev.vec.bin.gz"
            dims = 32
            _create_sample_poems_db(
                prev_db,
                [
                    ("en:1", "Title 1", "Body 1"),
                    ("en:2", "Title 2", "Body 2"),
                ],
            )
            payload = bv.encode_mnv1_raw(
                ["en:wrong-key"],
                dims,
                [(b"\x01" * (dims // 8), struct.pack("<f", 0.5), b"\x00" * dims)],
                include_int8_rescore=True,
            )
            prev_vec.write_bytes(gzip.compress(payload, mtime=0))

            cache = bv._load_prev_vector_cache(
                prev_db,
                prev_vec,
                output_dims=dims,
                doc_prefix="search_document: ",
                max_chunks_per_poem=2,
                include_int8_rescore=True,
            )
            self.assertEqual(cache, {})

            # Dims mismatch also returns empty cache safely.
            cache_dims = bv._load_prev_vector_cache(
                prev_db,
                prev_vec,
                output_dims=64,
                doc_prefix="search_document: ",
                max_chunks_per_poem=2,
                include_int8_rescore=True,
            )
            self.assertEqual(cache_dims, {})

    def test_open_db_supports_zst(self) -> None:
        try:
            import zstandard
        except ImportError:
            self.skipTest("zstandard not installed")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            raw_db = root / "en.db"
            zst_db = root / "en.db.zst"
            _create_sample_poems_db(
                raw_db,
                [("en:1", "Title 1", "Body 1")],
            )
            cctx = zstandard.ZstdCompressor(level=3)
            with raw_db.open("rb") as fin, zst_db.open("wb") as fout:
                cctx.copy_stream(fin, fout)
            raw_db.unlink()

            conn, tmp_path = bv._open_db(zst_db)
            try:
                rows = conn.execute("SELECT poem_key FROM poems").fetchall()
                self.assertEqual(rows, [("en:1",)])
            finally:
                conn.close()
                if tmp_path is not None and tmp_path.exists():
                    tmp_path.unlink()


if __name__ == "__main__":
    unittest.main()
