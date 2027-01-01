#!/usr/bin/env python3
"""Unit tests for pack_parallel.py (chunk splitting, parallel merge, fallback, fail-fast)."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import pack_parallel as pp


class TestPackParallel(unittest.TestCase):
    def test_split_manifest_lines_balanced_contiguous(self) -> None:
        lines = [f"line_{i}" for i in range(10)]
        chunks = pp.split_manifest_lines(lines, 3)
        self.assertEqual([len(c) for c in chunks], [4, 3, 3])
        self.assertEqual([x for c in chunks for x in c], lines)
        self.assertEqual(pp.split_manifest_lines([], 4), [])
        self.assertEqual(len(pp.split_manifest_lines(["a", "b"], 8)), 2)

    def test_run_parallel_pack_merges_and_renumbers_deterministically(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fake_align = root / "fake_align_and_pack.py"
            fake_align.write_text(
                "import argparse, json\n"
                "from pathlib import Path\n"
                "ap = argparse.ArgumentParser()\n"
                "ap.add_argument('--manifest', required=True)\n"
                "ap.add_argument('--base-dir', required=True)\n"
                "ap.add_argument('--out-dir', required=True)\n"
                "ap.add_argument('--lang', required=True)\n"
                "ap.add_argument('--romanizer', default='uroman')\n"
                "ap.add_argument('--custom-romanizer', default=None)\n"
                "ap.add_argument('--shard-size', type=int, default=2)\n"
                "args = ap.parse_args()\n"
                "rows = [json.loads(l) for l in Path(args.manifest).read_text().splitlines() if l.strip()]\n"
                "out = Path(args.out_dir)\n"
                "out.mkdir(parents=True, exist_ok=True)\n"
                "for idx in range(0, len(rows), args.shard_size):\n"
                "    batch = rows[idx:idx+args.shard_size]\n"
                "    (out / f'shard_{idx // args.shard_size:05d}.pt').write_text(\n"
                "        json.dumps([r['id'] for r in batch]) + '\\n'\n"
                "    )\n",
                encoding="utf-8",
            )
            manifest = root / "train.jsonl"
            manifest.write_text(
                "\n".join(json.dumps({"id": f"utt_{i:02d}"}) for i in range(10)) + "\n",
                encoding="utf-8",
            )
            out_dir = root / "shards"
            out_dir.mkdir()
            (out_dir / "shard_00099.pt").write_text("stale", encoding="utf-8")

            n = pp.run_parallel_pack(
                align_script=fake_align,
                manifest=manifest,
                out_dir=out_dir,
                base_dir=root / "base",
                shard_size=2,
                workers=3,
                python_exe=sys.executable,
            )
            self.assertEqual(n, 6)
            self.assertFalse((out_dir / ".pack_work").exists())
            self.assertFalse((out_dir / "shard_00099.pt").exists())
            shard_files = sorted(out_dir.glob("shard_*.pt"))
            self.assertEqual([p.name for p in shard_files], [f"shard_{i:05d}.pt" for i in range(6)])
            seen_ids = []
            for sp in shard_files:
                seen_ids.extend(json.loads(sp.read_text(encoding="utf-8")))
            self.assertEqual(seen_ids, [f"utt_{i:02d}" for i in range(10)])

    def test_run_parallel_pack_small_manifest_uses_single_worker(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fake_align = root / "fake_align.py"
            fake_align.write_text(
                "import argparse\n"
                "from pathlib import Path\n"
                "ap = argparse.ArgumentParser()\n"
                "ap.add_argument('--manifest', required=True)\n"
                "ap.add_argument('--base-dir', required=True)\n"
                "ap.add_argument('--out-dir', required=True)\n"
                "ap.add_argument('--lang', required=True)\n"
                "ap.add_argument('--romanizer', default='uroman')\n"
                "ap.add_argument('--custom-romanizer', default=None)\n"
                "ap.add_argument('--shard-size', type=int, default=1000)\n"
                "args = ap.parse_args()\n"
                "Path(args.out_dir).mkdir(parents=True, exist_ok=True)\n"
                "(Path(args.out_dir) / 'shard_00000.pt').write_text(args.custom_romanizer or '')\n",
                encoding="utf-8",
            )
            manifest = root / "val.jsonl"
            manifest.write_text('{"id": "v1"}\n{"id": "v2"}\n', encoding="utf-8")
            out_dir = root / "val_shards"

            n = pp.run_parallel_pack(
                align_script=fake_align,
                manifest=manifest,
                out_dir=out_dir,
                base_dir=root / "base",
                shard_size=1000,
                workers=4,
                python_exe=sys.executable,
            )
            self.assertEqual(n, 1)
            self.assertEqual(
                (out_dir / "shard_00000.pt").read_text(encoding="utf-8"),
                "ru_text:romanize_ru_for_mms_fa",
            )

    def test_run_parallel_pack_fails_fast_on_worker_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            failing_align = root / "fail_align.py"
            failing_align.write_text(
                "import argparse, sys\n"
                "ap = argparse.ArgumentParser()\n"
                "ap.add_argument('--manifest', required=True)\n"
                "ap.add_argument('--base-dir', required=True)\n"
                "ap.add_argument('--out-dir', required=True)\n"
                "ap.add_argument('--lang', required=True)\n"
                "ap.add_argument('--romanizer', default='uroman')\n"
                "ap.add_argument('--custom-romanizer', default=None)\n"
                "ap.add_argument('--shard-size', type=int, default=2)\n"
                "args = ap.parse_args()\n"
                "sys.exit(2)\n",
                encoding="utf-8",
            )
            manifest = root / "train.jsonl"
            manifest.write_text(
                "\n".join(json.dumps({"id": f"utt_{i}"}) for i in range(6)) + "\n",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(RuntimeError, "Worker failure"):
                pp.run_parallel_pack(
                    align_script=failing_align,
                    manifest=manifest,
                    out_dir=root / "shards",
                    base_dir=root / "base",
                    shard_size=2,
                    workers=2,
                    python_exe=sys.executable,
                )


class TestAlignAndPackFast(unittest.TestCase):
    def test_length_bucketed_batches_preserves_all_rows_and_sorts_within_window(self) -> None:
        import align_and_pack_fast as apf

        rows = [{"id": f"u{i}", "duration_s": float((i * 7) % 13 + 1)} for i in range(25)]
        batches = apf.build_length_bucketed_batches(rows, batch_size=4, window_multiplier=3)
        # Window size = 12 -> 3 windows: [0:12] -> 3 batches of 4, [12:24] -> 3 batches of 4, [24:25] -> 1 batch of 1.
        self.assertEqual([len(b) for b in batches], [4, 4, 4, 4, 4, 4, 1])
        flat_ids = {r["id"] for b in batches for r in b}
        self.assertEqual(flat_ids, {r["id"] for r in rows})
        # Within the first window (first 3 batches), durations are monotonically non-decreasing.
        win0_durs = [r["duration_s"] for b in batches[:3] for r in b]
        self.assertEqual(win0_durs, sorted(win0_durs))

    def test_prepare_rom_words_and_spans_validation(self) -> None:
        from types import SimpleNamespace
        import align_and_pack_fast as apf

        rom = lambda w: apf.clean_fa_token(w)
        self.assertEqual(apf.prepare_rom_words("hello — world!", rom), ["hello", "world"])
        self.assertIsNone(apf.prepare_rom_words("— ... !", rom))

        # Valid word spans (100 emission frames over 2.0 s => 0.02 s/frame).
        ws = [
            [SimpleNamespace(start=5, end=25)],
            [SimpleNamespace(start=30, end=80)],
        ]
        spans = apf.spans_from_word_spans(ws, n_em=100, dur_s=2.0, res=0.02, dur_max=100)
        self.assertEqual(spans, [(0.1, 0.5), (0.6, 1.6)])

        # Gap > DUR_MAX * RES (2.0 s) must be rejected.
        ws_long_gap = [
            [SimpleNamespace(start=0, end=10)],
            [SimpleNamespace(start=150, end=160)],
        ]
        self.assertIsNone(apf.spans_from_word_spans(ws_long_gap, n_em=170, dur_s=3.4, res=0.02, dur_max=100))

    def test_item_cache_key_and_validation(self) -> None:
        from types import SimpleNamespace
        import align_and_pack_fast as apf

        row = {
            "id": "ruls_1",
            "text": "  Моро́з и со́лнце  ",
            "speaker_id": "ruls_42",
            "gender": "male",
            "source": "ruls",
        }
        self.assertEqual(
            apf.item_cache_key(row),
            ("ruls_1", "Моро́з и со́лнце", "ruls_42", "male", "ruls"),
        )
        self.assertIsNone(apf.item_cache_key({"id": "", "text": "ok"}))
        self.assertIsNone(apf.item_cache_key({"id": "x", "text": "   "}))

        valid_item = {
            "id": "ruls_1",
            "text": "Моро́з и со́лнце",
            "x": SimpleNamespace(shape=(12, 32)),
            "stream": [1, 2],
            "spans": [(0.0, 0.5)],
            "frames": 12,
        }
        self.assertTrue(apf.is_valid_cached_item(valid_item))

        bad_frames = dict(valid_item, frames=0)
        self.assertFalse(apf.is_valid_cached_item(bad_frames))

        bad_shape = dict(valid_item, x=SimpleNamespace(shape=(10, 32)))
        self.assertFalse(apf.is_valid_cached_item(bad_shape))

        missing_stream = dict(valid_item, stream=[])
        self.assertFalse(apf.is_valid_cached_item(missing_stream))

    def test_stream_reuse_existing_shards_and_atomic_commit(self) -> None:
        import align_and_pack_fast as apf

        def _json_load(path: Path) -> object:
            return json.loads(path.read_text(encoding="utf-8"))

        def _json_save(data: object, path: Path) -> None:
            path.write_text(json.dumps(data), encoding="utf-8")

        def _packed(uid: str, text: str, spk: str = "spk1", source: str = "ruls", snr: float = 20.0) -> dict:
            return {
                "id": uid,
                "source": source,
                "speaker_id": spk,
                "gender": "male",
                "snr_proxy_db": snr,
                "text": text,
                "x": [1.0, 2.0],
                "stream": [1, 2, 3],
                "spans": [[0.0, 0.5]],
                "frames": 3,
            }

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "train"
            extra_dir = root / "val"
            out_dir.mkdir()
            extra_dir.mkdir()

            # Old train shards: keep_1 (unchanged), keep_2 (unchanged + duplicate in shard 1),
            # changed_3 (text changed -> must NOT reuse), dropped_4 (removed from manifest).
            _json_save([_packed("keep_1", "приве́т"), _packed("changed_3", "ста́рый текст")], out_dir / "shard_00000.pt")
            _json_save([_packed("keep_2", "мир"), _packed("dropped_4", "удалённый")], out_dir / "shard_00001.pt")
            # Duplicate of keep_2 + unreadable corrupt shard to ensure graceful handling.
            _json_save([_packed("keep_2", "мир")], out_dir / "shard_00002.pt")
            (out_dir / "shard_00003.pt").write_text("{corrupt json", encoding="utf-8")

            # Extra dir (e.g. old val) has moved_5 that migrated into train.
            _json_save([_packed("moved_5", "из валида́ции", spk="spk2")], extra_dir / "shard_00000.pt")

            manifest_rows = [
                {"id": "keep_1", "text": "приве́т", "speaker_id": "spk1", "gender": "male", "source": "ruls", "snr_proxy_db": 28.5},
                {"id": "keep_2", "text": "мир", "speaker_id": "spk1", "gender": "male", "source": "ruls", "snr_proxy_db": 25.0},
                {"id": "changed_3", "text": "но́вый текст", "speaker_id": "spk1", "gender": "male", "source": "ruls"},
                {"id": "moved_5", "text": "из валида́ции", "speaker_id": "spk2", "gender": "male", "source": "ruls"},
                {"id": "new_6", "text": "стихи́", "speaker_id": "lvp_1", "gender": "female", "source": "librivox_poetry"},
            ]

            staging_dir = out_dir / ".pack_staging"
            missing, buf, next_idx, reused = apf.stream_reuse_existing_shards(
                existing_dirs=[out_dir, extra_dir],
                manifest_rows=manifest_rows,
                staging_dir=staging_dir,
                shard_size=2,
                load_fn=_json_load,
                save_fn=_json_save,
            )

            self.assertEqual(reused, 3)
            self.assertEqual([r["id"] for r in missing], ["changed_3", "new_6"])
            # shard_size=2 -> 2 items flushed to shard_00000.pt, 1 item left in trailing buffer.
            self.assertEqual(next_idx, 1)
            self.assertEqual(len(buf), 1)
            self.assertEqual(buf[0]["id"], "moved_5")

            # Existing out_dir must still be untouched before commit!
            self.assertTrue((out_dir / "shard_00003.pt").exists())

            # Simulate flushing trailing buffer + newly packed items into shard_00001.pt, then commit.
            buf.append(_packed("changed_3", "но́вый текст"))
            _json_save(buf, staging_dir / f"shard_{next_idx:05d}.pt")
            n_committed = apf.commit_staging_shards(staging_dir, out_dir)
            self.assertEqual(n_committed, 2)
            self.assertFalse(staging_dir.exists())
            self.assertEqual([p.name for p in sorted(out_dir.glob("shard_*.pt"))], ["shard_00000.pt", "shard_00001.pt"])

            all_final = []
            for sp in sorted(out_dir.glob("shard_*.pt")):
                all_final.extend(_json_load(sp))
            by_id = {it["id"]: it for it in all_final}
            self.assertEqual(set(by_id.keys()), {"keep_1", "keep_2", "moved_5", "changed_3"})
            # snr_proxy_db refreshed from manifest row on reused item.
            self.assertAlmostEqual(by_id["keep_1"]["snr_proxy_db"], 28.5)


if __name__ == "__main__":
    unittest.main()
