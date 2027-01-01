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


if __name__ == "__main__":
    unittest.main()
