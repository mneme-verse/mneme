#!/usr/bin/env python3
"""Parallel shard packer wrapping upstream `align_and_pack.py`.

Splits a large JSONL manifest into `K` contiguous slices, launches `K` concurrent
`align_and_pack.py` processes on the same GPU (each uses ~1.5 GB VRAM for MMS_FA +
VoiceEncoderPT, so 4-6 workers fit comfortably on a 24 GB RTX 4090 while parallelizing
FLAC decoding, 24k->16k resampling, CPU Viterbi CTC alignment, and shard writes), then
deterministically merges and renumbers `shard_00000.pt ...` into `--out-dir`.
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path


def split_manifest_lines(lines: list[str], num_chunks: int) -> list[list[str]]:
    """Split lines into `num_chunks` balanced non-empty contiguous slices."""
    if not lines:
        return []
    k = max(1, min(int(num_chunks), len(lines)))
    base, rem = divmod(len(lines), k)
    chunks: list[list[str]] = []
    start = 0
    for i in range(k):
        size = base + (1 if i < rem else 0)
        chunks.append(lines[start : start + size])
        start += size
    return chunks


def merge_worker_shards(worker_dirs: list[Path], out_dir: Path) -> int:
    """Move and deterministically renumber `shard_*.pt` from worker dirs into `out_dir`."""
    out_dir.mkdir(parents=True, exist_ok=True)
    for old in out_dir.glob("shard_*.pt"):
        old.unlink()

    merged = 0
    for w_dir in worker_dirs:
        if not w_dir.is_dir():
            continue
        for shard_path in sorted(w_dir.glob("shard_*.pt")):
            dest = out_dir / f"shard_{merged:05d}.pt"
            os.replace(shard_path, dest)
            merged += 1
    return merged


def _build_align_cmd(
    *,
    python_exe: str,
    align_script: Path,
    manifest: Path,
    out_dir: Path,
    base_dir: Path,
    lang: str,
    romanizer: str,
    custom_romanizer: str | None,
    shard_size: int,
    min_dur_s: float | None,
    max_dur_s: float | None,
    device: str | None,
) -> list[str]:
    cmd = [
        python_exe,
        str(align_script),
        "--manifest",
        str(manifest),
        "--base-dir",
        str(base_dir),
        "--out-dir",
        str(out_dir),
        "--lang",
        lang,
        "--romanizer",
        romanizer,
        "--shard-size",
        str(shard_size),
    ]
    if custom_romanizer:
        cmd.extend(["--custom-romanizer", custom_romanizer])
    if min_dur_s is not None:
        cmd.extend(["--min-dur-s", str(min_dur_s)])
    if max_dur_s is not None:
        cmd.extend(["--max-dur-s", str(max_dur_s)])
    if device:
        cmd.extend(["--device", device])
    return cmd


def run_parallel_pack(
    *,
    align_script: Path,
    manifest: Path,
    out_dir: Path,
    base_dir: Path,
    lang: str = "ru",
    romanizer: str = "uroman",
    custom_romanizer: str | None = "ru_text:romanize_ru_for_mms_fa",
    shard_size: int = 1000,
    workers: int = 4,
    min_dur_s: float | None = None,
    max_dur_s: float | None = None,
    device: str | None = None,
    python_exe: str | None = None,
) -> int:
    """Run `align_and_pack.py` sequentially (small manifests / workers<=1) or across K workers."""
    py = python_exe or sys.executable
    lines = [ln for ln in manifest.read_text(encoding="utf-8").splitlines() if ln.strip()]
    if not lines:
        raise RuntimeError(f"[pack-parallel] Empty manifest: {manifest}")

    out_dir.mkdir(parents=True, exist_ok=True)
    eff_workers = max(1, int(workers))
    # Don't spawn multiple GPU processes for small manifests (e.g. val.jsonl).
    if len(lines) < shard_size * 2:
        eff_workers = 1
    else:
        eff_workers = min(eff_workers, max(1, len(lines) // max(1, shard_size)))

    if eff_workers <= 1:
        for old in out_dir.glob("shard_*.pt"):
            old.unlink()
        cmd = _build_align_cmd(
            python_exe=py,
            align_script=align_script,
            manifest=manifest,
            out_dir=out_dir,
            base_dir=base_dir,
            lang=lang,
            romanizer=romanizer,
            custom_romanizer=custom_romanizer,
            shard_size=shard_size,
            min_dur_s=min_dur_s,
            max_dur_s=max_dur_s,
            device=device,
        )
        subprocess.run(cmd, check=True)
        return len(list(out_dir.glob("shard_*.pt")))

    work_root = out_dir / ".pack_work"
    if work_root.exists():
        shutil.rmtree(work_root)
    work_root.mkdir(parents=True, exist_ok=True)

    chunks = split_manifest_lines(lines, eff_workers)
    worker_dirs: list[Path] = []
    procs: list[tuple[int, subprocess.Popen]] = []

    worker_env = os.environ.copy()
    worker_env.setdefault("OMP_NUM_THREADS", "1")
    worker_env.setdefault("OPENBLAS_NUM_THREADS", "1")
    worker_env.setdefault("MKL_NUM_THREADS", "1")

    t0 = time.monotonic()
    print(
        f"[pack-parallel] Launching {len(chunks)} align_and_pack.py workers for {len(lines)} clips "
        f"(romanizer={custom_romanizer or romanizer}) ...",
        flush=True,
    )

    try:
        for i, chunk in enumerate(chunks):
            chunk_manifest = work_root / f"chunk_{i:02d}.jsonl"
            chunk_manifest.write_text("\n".join(chunk) + "\n", encoding="utf-8")
            w_dir = work_root / f"w{i:02d}"
            w_dir.mkdir(parents=True, exist_ok=True)
            worker_dirs.append(w_dir)
            cmd = _build_align_cmd(
                python_exe=py,
                align_script=align_script,
                manifest=chunk_manifest,
                out_dir=w_dir,
                base_dir=base_dir,
                lang=lang,
                romanizer=romanizer,
                custom_romanizer=custom_romanizer,
                shard_size=shard_size,
                min_dur_s=min_dur_s,
                max_dur_s=max_dur_s,
                device=device,
            )
            procs.append((i, subprocess.Popen(cmd, env=worker_env)))

        failed: list[tuple[int, int]] = []
        active = list(procs)
        while active:
            still_running: list[tuple[int, subprocess.Popen]] = []
            for idx, proc in active:
                rc = proc.poll()
                if rc is None:
                    still_running.append((idx, proc))
                elif rc != 0:
                    failed.append((idx, rc))
            if failed:
                for _, proc in still_running:
                    proc.terminate()
                for _, proc in still_running:
                    try:
                        proc.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait()
                raise RuntimeError(f"[pack-parallel] Worker failure(s): {failed}")
            if still_running:
                time.sleep(0.25)
            active = still_running

        n_shards = merge_worker_shards(worker_dirs, out_dir)
        shutil.rmtree(work_root, ignore_errors=True)
        elapsed = time.monotonic() - t0
        print(
            f"[pack-parallel] Merged {n_shards} shards from {len(chunks)} workers into {out_dir} "
            f"in {elapsed:.1f}s",
            flush=True,
        )
        return n_shards
    except BaseException:
        for _, proc in procs:
            if proc.poll() is None:
                proc.terminate()
        for _, proc in procs:
            if proc.poll() is None:
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
        raise


def main() -> None:
    ap = argparse.ArgumentParser(description="Parallel wrapper around align_and_pack.py.")
    ap.add_argument("--align-script", required=True, help="Path to neutts-mini-1-finetune/scripts/align_and_pack.py")
    ap.add_argument("--manifest", required=True, help="Input JSONL manifest")
    ap.add_argument("--base-dir", required=True, help="Base NeuTTS model directory")
    ap.add_argument("--out-dir", required=True, help="Output shard directory")
    ap.add_argument("--lang", default="ru")
    ap.add_argument("--romanizer", default="uroman")
    ap.add_argument("--custom-romanizer", default="ru_text:romanize_ru_for_mms_fa")
    ap.add_argument("--shard-size", type=int, default=1000)
    ap.add_argument("--workers", type=int, default=4, help="Number of parallel align_and_pack.py processes")
    ap.add_argument("--min-dur-s", type=float, default=None)
    ap.add_argument("--max-dur-s", type=float, default=None)
    ap.add_argument("--device", default=None)
    args = ap.parse_args()

    run_parallel_pack(
        align_script=Path(args.align_script).resolve(),
        manifest=Path(args.manifest).resolve(),
        out_dir=Path(args.out_dir).resolve(),
        base_dir=Path(args.base_dir).resolve(),
        lang=args.lang,
        romanizer=args.romanizer,
        custom_romanizer=args.custom_romanizer or None,
        shard_size=args.shard_size,
        workers=args.workers,
        min_dur_s=args.min_dur_s,
        max_dur_s=args.max_dur_s,
        device=args.device,
    )


if __name__ == "__main__":
    main()
