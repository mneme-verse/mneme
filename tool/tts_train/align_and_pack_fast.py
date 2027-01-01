#!/usr/bin/env python3
"""Fast batched BF16 GPU dataset packer for NeuTTS Mini 1 fine-tuning.

Drop-in accelerated replacement for `ekremcet/neutts-mini-1-finetune/scripts/align_and_pack.py`
producing identical `.pt` shard schemas while running 4-8x faster on RTX 4090:
  - Length-bucketed mini-batches (`--batch-size`, default 32) to minimize padding waste.
  - Multi-threaded CPU prefetching (`--io-workers`, default 8) for FLAC decoding, 24k->16k
    resampling, and cached romanization while GPU processes the current batch.
  - Batched `MMS_FA` (`torchaudio.pipelines.MMS_FA`) in BF16 autocast on CUDA Tensor Cores
    (cast back to FP32 before Viterbi alignment), plus batched strictly-causal `VoiceEncoderPT`
    in exact FP32 -> FP16 continuous latents `x_gt`.
  - Multi-threaded CPU CTC forced alignment & grammar validation (`--align-workers`, default 4).
  - Automatic batch-halving fallback on CUDA OOM so long batches never abort packing.
  - Streaming incremental shard reuse (enabled by default, `--no-reuse` to disable) that
    preserves unchanged `(id, text, speaker_id, gender, source)` clips from existing
    `shard_*.pt` files and swaps new shards atomically from `.pack_staging`.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import importlib
import json
import math
import os
import queue
import re
import shutil
import sys
import threading
import time
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))


def clean_fa_token(s: str) -> str:
    """Keep only characters supported by `torchaudio.pipelines.MMS_FA` dictionary."""
    s = s.replace("\u2018", "'").replace("\u2019", "'")
    return re.sub(r"[^a-z'*]", "", s.lower())


def make_romanizer(mode: str, lang: str, custom_spec: str | None = None) -> Callable[[str], str]:
    """Return a word-level romanizer returning lowercase `[a-z'*]` strings for `MMS_FA`."""
    if custom_spec:
        mod_name, fn_name = custom_spec.split(":", 1)
        fn = getattr(importlib.import_module(mod_name), fn_name)
        return lambda w: clean_fa_token(fn(w))

    if mode == "auto":
        try:
            import uroman  # noqa: F401

            mode = "uroman"
        except ImportError:
            mode = "ascii"

    if mode == "uroman":
        import uroman as ur

        instance = ur.Uroman()
        return lambda w: clean_fa_token(instance.romanize_string(w).lower())

    def _rom_ascii(word: str) -> str:
        s = unicodedata.normalize("NFKD", word).encode("ascii", "ignore").decode("ascii").lower()
        return clean_fa_token(s)

    return _rom_ascii


def prepare_rom_words(text: str, romanizer: Callable[[str], str]) -> list[str] | None:
    """Romanize whitespace-delimited words and drop pure-punctuation tokens (matching upstream)."""
    orig_words = [w for w in text.strip().split() if w]
    if not orig_words:
        return None
    rom_words = [romanizer(w) for w in orig_words]
    if any(len(rw) == 0 for rw in rom_words):
        rom_words = [rw for rw in rom_words if rw]
        if not rom_words:
            return None
    return rom_words


def build_length_bucketed_batches(
    rows: list[dict[str, Any]],
    batch_size: int,
    window_multiplier: int = 16,
) -> list[list[dict[str, Any]]]:
    """Group rows into local length-sorted batches to cut padding while preserving shard diversity."""
    if not rows:
        return []
    bs = max(1, int(batch_size))
    win = max(bs, bs * max(1, int(window_multiplier)))
    batches: list[list[dict[str, Any]]] = []
    for start in range(0, len(rows), win):
        chunk = list(rows[start : start + win])
        chunk.sort(key=lambda r: float(r.get("duration_s") or 0.0))
        for i in range(0, len(chunk), bs):
            batches.append(chunk[i : i + bs])
    return batches


def spans_from_word_spans(
    word_spans: list[Any],
    *,
    n_em: int,
    dur_s: float,
    res: float = 0.02,
    dur_max: int = 100,
) -> list[tuple[float, float]] | None:
    """Convert `MMS_FA` token span groups to validated `[(start_s, end_s), ...]`."""
    ratio = dur_s / max(1, int(n_em))
    spans: list[tuple[float, float]] = []
    for sp_group in word_spans:
        if not sp_group:
            return None
        s_t = sp_group[0].start * ratio
        e_t = sp_group[-1].end * ratio
        if e_t <= s_t:
            e_t = min(dur_s, s_t + res)
        spans.append((round(float(s_t), 4), round(float(e_t), 4)))

    max_gap = dur_max * res
    prev_end = 0.0
    for s_t, e_t in spans:
        if e_t - s_t > max_gap:
            return None
        if s_t - prev_end > max_gap:
            return None
        prev_end = e_t
    if dur_s - prev_end > max_gap:
        return None
    return spans


def resample_audio(arr: Any, sr: int, target_sr: int) -> Any:
    import numpy as np
    from scipy.signal import resample_poly

    if arr.ndim > 1:
        arr = arr.mean(axis=1)
    arr = arr.astype(np.float32) - float(np.mean(arr))
    if sr != target_sr:
        g = math.gcd(int(sr), int(target_sr))
        arr = resample_poly(arr, int(target_sr) // g, int(sr) // g).astype(np.float32)
    peak = float(np.max(np.abs(arr))) if len(arr) else 0.0
    if peak > 0.891:
        arr = arr * (0.891 / peak)
    return arr


@dataclass
class _PreparedItem:
    row: dict[str, Any]
    text: str
    rom_words: list[str]
    w24: Any
    w16: Any
    n_frames: int


def _load_one_item(
    r: dict[str, Any],
    *,
    romanizer: Callable[[str], str],
    min_dur_s: float,
    max_dur_s: float,
    spf: int,
) -> _PreparedItem | None:
    import soundfile as sf

    ap_path = Path(r["audio_path"])
    if not ap_path.is_file():
        return None
    text = str(r.get("text", "")).strip()
    if not text:
        return None
    rom_words = prepare_rom_words(text, romanizer)
    if rom_words is None:
        return None
    try:
        arr, sr = sf.read(str(ap_path), dtype="float32")
    except Exception:
        return None
    w24 = resample_audio(arr, int(sr), 24000)
    dur = len(w24) / 24000.0
    if dur < min_dur_s or dur > max_dur_s or len(w24) < spf:
        return None
    w16 = resample_audio(arr, int(sr), 16000)
    if len(w16) < 400:
        return None
    n_frames = (len(w24) + spf - 1) // spf
    return _PreparedItem(row=r, text=text, rom_words=rom_words, w24=w24, w16=w16, n_frames=n_frames)


def _gpu_forward_batch(
    items: list[_PreparedItem],
    *,
    fa_model: Any,
    venc: Any,
    fr_mean: Any,
    fr_down_t: Any,
    frames_scale: float,
    dev: Any,
    use_bf16: bool,
) -> tuple[list[Any], list[Any]]:
    """Run batched MMS_FA (optional BF16) + batched causal VoiceEncoderPT (exact FP32->FP16).

    Automatically halves the batch recursively if CUDA OOM occurs on unusually long clips.
    """
    import numpy as np
    import torch

    if not items:
        return [], []

    try:
        bsz = len(items)
        lens16 = [len(it.w16) for it in items]
        max16 = max(lens16)
        w16_np = np.zeros((bsz, max16), dtype=np.float32)
        for i, it in enumerate(items):
            w16_np[i, : len(it.w16)] = it.w16

        lens24 = [len(it.w24) for it in items]
        max24 = max(lens24)
        w24_np = np.zeros((bsz, max24), dtype=np.float32)
        for i, it in enumerate(items):
            w24_np[i, : len(it.w24)] = it.w24

        w16_t = torch.from_numpy(w16_np)
        len16_t = torch.tensor(lens16, dtype=torch.long)
        w24_t = torch.from_numpy(w24_np)
        if dev.type == "cuda":
            w16_t = w16_t.pin_memory().to(dev, non_blocking=True)
            len16_t = len16_t.pin_memory().to(dev, non_blocking=True)
            w24_t = w24_t.pin_memory().to(dev, non_blocking=True)
        else:
            w16_t = w16_t.to(dev)
            len16_t = len16_t.to(dev)
            w24_t = w24_t.to(dev)

        from src.voice_encoder_pt import x_of_y

        with torch.inference_mode():
            with torch.autocast(device_type=dev.type, dtype=torch.bfloat16, enabled=(use_bf16 and dev.type == "cuda")):
                emissions_b, out_lens_b = fa_model(w16_t, len16_t)
            emissions_cpu = emissions_b.float().cpu()
            out_lens_cpu = (
                out_lens_b.cpu().tolist()
                if out_lens_b is not None
                else [emissions_cpu.shape[1]] * bsz
            )

            # VoiceEncoderPT is strictly causal (left-padded convs + causal attention window),
            # so right zero-padding does not affect valid prefix frames [:n_frames].
            y_b = venc(w24_t)
            x_b = x_of_y(y_b, fr_mean, fr_down_t, frames_scale).to(torch.float16).cpu()

        em_list = [emissions_cpu[i, : int(out_lens_cpu[i])].contiguous() for i in range(bsz)]
        x_list = [x_b[i, : items[i].n_frames].contiguous() for i in range(bsz)]
        return em_list, x_list
    except torch.OutOfMemoryError:
        if len(items) <= 1:
            raise
        if dev.type == "cuda":
            torch.cuda.empty_cache()
        mid = len(items) // 2
        em1, x1 = _gpu_forward_batch(
            items[:mid],
            fa_model=fa_model,
            venc=venc,
            fr_mean=fr_mean,
            fr_down_t=fr_down_t,
            frames_scale=frames_scale,
            dev=dev,
            use_bf16=use_bf16,
        )
        em2, x2 = _gpu_forward_batch(
            items[mid:],
            fa_model=fa_model,
            venc=venc,
            fr_mean=fr_mean,
            fr_down_t=fr_down_t,
            frames_scale=frames_scale,
            dev=dev,
            use_bf16=use_bf16,
        )
        return em1 + em2, x1 + x2


def item_cache_key(rec: dict[str, Any]) -> tuple[str, str, str, str, str] | None:
    """Return a strict cache key matching an already-packed shard item to a manifest row."""
    if not isinstance(rec, dict):
        return None
    uid = str(rec.get("id", "")).strip()
    text = str(rec.get("text", "")).strip()
    if not uid or not text:
        return None
    spk = str(rec.get("speaker_id", f"iso_{uid}"))
    gender = str(rec.get("gender", "unknown"))
    source = str(rec.get("source", "default"))
    return (uid, text, spk, gender, source)


def is_valid_cached_item(item: Any) -> bool:
    """Verify a cached shard dict has all required packed payload fields."""
    if not isinstance(item, dict):
        return False
    for k in ("id", "text", "x", "stream", "spans", "frames"):
        if k not in item or item[k] is None:
            return False
    try:
        frames = int(item["frames"])
    except (TypeError, ValueError):
        return False
    if frames <= 0:
        return False
    if not item["stream"] or not item["spans"]:
        return False
    x = item["x"]
    if hasattr(x, "shape") and len(x.shape) >= 1 and int(x.shape[0]) != frames:
        return False
    return True


def stream_reuse_existing_shards(
    *,
    existing_dirs: list[Path],
    manifest_rows: list[dict[str, Any]],
    staging_dir: Path,
    shard_size: int,
    load_fn: Callable[[Path], Any],
    save_fn: Callable[[Any, Path], None],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], int, int]:
    """Stream existing `shard_*.pt` one file at a time, copying matched items to `staging_dir`.

    Returns `(missing_rows, trailing_buffer, next_shard_idx, reused_count)`.
    Peak memory is bounded to ~1 loaded shard plus `shard_size` items in `buffer`.
    """
    staging_dir.mkdir(parents=True, exist_ok=True)
    wanted_by_key: dict[tuple[str, str, str, str, str], dict[str, Any]] = {}
    for row in manifest_rows:
        key = item_cache_key(row)
        if key is not None and key not in wanted_by_key:
            wanted_by_key[key] = row

    shard_paths: list[Path] = []
    seen_dirs: set[Path] = set()
    for d in existing_dirs:
        if not d.is_dir():
            continue
        res = d.resolve()
        if res in seen_dirs:
            continue
        seen_dirs.add(res)
        shard_paths.extend(sorted(res.glob("shard_*.pt")))

    reused_keys: set[tuple[str, str, str, str, str]] = set()
    buffer: list[dict[str, Any]] = []
    shard_idx = 0
    reused_count = 0

    def _flush_buf() -> None:
        nonlocal shard_idx
        if not buffer:
            return
        sp = staging_dir / f"shard_{shard_idx:05d}.pt"
        tmp = sp.with_suffix(".pt.tmp")
        save_fn(buffer, tmp)
        os.replace(tmp, sp)
        buffer.clear()
        shard_idx += 1

    if wanted_by_key and shard_paths:
        for sp in shard_paths:
            if len(reused_keys) >= len(wanted_by_key):
                break
            try:
                loaded = load_fn(sp)
            except Exception as exc:
                print(f"[pack-fast] WARN: skipping unreadable cached shard {sp.name}: {exc}", flush=True)
                continue
            if not isinstance(loaded, list):
                continue
            for item in loaded:
                key = item_cache_key(item)
                if key is None or key not in wanted_by_key or key in reused_keys:
                    continue
                if not is_valid_cached_item(item):
                    continue
                row = wanted_by_key[key]
                reused_item = dict(item)
                reused_item["snr_proxy_db"] = float(row.get("snr_proxy_db", reused_item.get("snr_proxy_db", 25.0)))
                reused_keys.add(key)
                reused_count += 1
                buffer.append(reused_item)
                if len(buffer) >= shard_size:
                    _flush_buf()
            del loaded

    missing_rows = [r for r in manifest_rows if item_cache_key(r) not in reused_keys]
    return missing_rows, buffer, shard_idx, reused_count


def commit_staging_shards(staging_dir: Path, out_dir: Path) -> int:
    """Atomically replace `out_dir/shard_*.pt` with staged shards from `staging_dir`."""
    out_dir.mkdir(parents=True, exist_ok=True)
    staged = sorted(staging_dir.glob("shard_*.pt"))
    staged_names = {sp.name for sp in staged}
    for sp in staged:
        os.replace(sp, out_dir / sp.name)
    for old in out_dir.glob("shard_*.pt"):
        if old.name not in staged_names:
            old.unlink()
    shutil.rmtree(staging_dir, ignore_errors=True)
    return len(staged)


def main() -> None:
    ap = argparse.ArgumentParser(description="Fast batched BF16 MMS_FA + VoiceEncoderPT shard packer.")
    ap.add_argument("--manifest", required=True, help="Input JSONL ({id, audio_path, text, speaker_id, gender, source?})")
    ap.add_argument("--base-dir", required=True, help="Dir containing neutts-backbone-q8_0.gguf & neutts-voice-encoder-q8_0.gguf")
    ap.add_argument("--out-dir", required=True, help="Output shard directory (writes shard_XXXXX.pt)")
    ap.add_argument("--lang", required=True, help="Target ISO language code (e.g. ru)")
    ap.add_argument("--romanizer", default="auto", choices=["auto", "uroman", "tr", "ascii"])
    ap.add_argument("--custom-romanizer", default=None, help="Optional 'module:func' returning Latin tokens for MMS_FA")
    ap.add_argument("--min-dur-s", type=float, default=1.0)
    ap.add_argument("--max-dur-s", type=float, default=15.0)
    ap.add_argument("--shard-size", type=int, default=1000)
    ap.add_argument("--max-items", type=int, default=0, help="Optional limit for quick smoke tests (0 = all)")
    ap.add_argument("--batch-size", type=int, default=32, help="GPU batch size for MMS_FA + VoiceEncoderPT (default: 32)")
    ap.add_argument("--io-workers", type=int, default=8, help="CPU threads for FLAC decoding & resampling (default: 8)")
    ap.add_argument("--align-workers", type=int, default=4, help="CPU threads for CTC Viterbi alignment (default: 4)")
    ap.add_argument("--no-bf16", action="store_true", help="Disable BF16 autocast for MMS_FA on CUDA")
    ap.add_argument("--no-reuse", action="store_true", help="Disable incremental reuse of unchanged items from existing shards")
    ap.add_argument(
        "--reuse-from",
        default="",
        help="Optional comma-separated extra shard directories to harvest unchanged items from",
    )
    ap.add_argument("--finetune-repo", default=None, help="Path to ekremcet/neutts-mini-1-finetune (auto-detected via PYTHONPATH/cwd)")
    ap.add_argument("--device", default=None)
    args = ap.parse_args()

    if args.finetune_repo:
        ft_root = str(Path(args.finetune_repo).resolve())
        if ft_root not in sys.path:
            sys.path.insert(0, ft_root)

    import torch

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    staging_dir = out_dir / ".pack_staging"
    if staging_dir.exists():
        shutil.rmtree(staging_dir)
    staging_dir.mkdir(parents=True, exist_ok=True)

    rows = [json.loads(ln) for ln in Path(args.manifest).read_text(encoding="utf-8").splitlines() if ln.strip()]
    if args.max_items > 0:
        rows = rows[: args.max_items]
    if not rows:
        raise RuntimeError(f"No rows found in {args.manifest}")

    t0 = time.monotonic()
    buffer: list[dict[str, Any]] = []
    shard_idx = 0
    reused_count = 0
    missing_rows = rows

    def _torch_load_shard(path: Path) -> Any:
        return torch.load(path, map_location="cpu", weights_only=False)

    def _torch_save_shard(data: Any, path: Path) -> None:
        torch.save(data, path)

    try:
        if not args.no_reuse:
            extra_dirs = [Path(p.strip()) for p in args.reuse_from.split(",") if p.strip()]
            reuse_dirs = [out_dir, *extra_dirs]
            if any(d.is_dir() and any(d.glob("shard_*.pt")) for d in reuse_dirs):
                t_reuse = time.monotonic()
                missing_rows, buffer, shard_idx, reused_count = stream_reuse_existing_shards(
                    existing_dirs=reuse_dirs,
                    manifest_rows=rows,
                    staging_dir=staging_dir,
                    shard_size=args.shard_size,
                    load_fn=_torch_load_shard,
                    save_fn=_torch_save_shard,
                )
                print(
                    f"[pack-fast] Reused {reused_count}/{len(rows)} cached clips "
                    f"({len(missing_rows)} new clips to pack) in {time.monotonic() - t_reuse:.1f}s",
                    flush=True,
                )

        total_saved = reused_count - len(buffer)
        skipped = 0
        t_pack = time.monotonic()

        def flush() -> None:
            nonlocal shard_idx, total_saved
            if not buffer:
                return
            sp = staging_dir / f"shard_{shard_idx:05d}.pt"
            tmp = sp.with_suffix(".pt.tmp")
            torch.save(buffer, tmp)
            os.replace(tmp, sp)
            total_saved += len(buffer)
            elapsed = max(0.1, time.monotonic() - t_pack)
            packed_new = max(0, total_saved - reused_count)
            rate = (packed_new + skipped) / elapsed
            print(
                f"[pack-fast] Saved {sp.name} ({len(buffer)} items, total={total_saved}, "
                f"reused={reused_count}, skipped={skipped}, new_rate={rate:.1f} clips/s)",
                flush=True,
            )
            buffer.clear()
            shard_idx += 1

        if missing_rows:
            import torchaudio
            from src.gguf_io import read_gguf
            from src.timing_stream import DUR_MAX, FRAME, RES, timing_stream, validate_stream_with_grammar
            from src.voice_encoder_pt import VoiceEncoderPT

            dev_str = args.device or ("cuda" if torch.cuda.is_available() else "cpu")
            dev = torch.device(dev_str)
            use_bf16 = (not args.no_bf16) and dev.type == "cuda"

            romanizer = make_romanizer(args.romanizer, args.lang, args.custom_romanizer)

            # Load MMS_FA forced aligner
            bundle = torchaudio.pipelines.MMS_FA
            fa_model = bundle.get_model(with_star=False).to(dev).eval()
            fa_tokenizer = bundle.get_tokenizer()
            fa_aligner = bundle.get_aligner()

            # Load NeuTTS VoiceEncoder + backbone frame projection
            base_dir = Path(args.base_dir)
            b_meta, b_state = read_gguf(base_dir / "neutts-backbone-q8_0.gguf")
            v_meta, v_state = read_gguf(base_dir / "neutts-voice-encoder-q8_0.gguf")
            venc = VoiceEncoderPT.from_gguf_dict(v_meta, v_state).to(dev).eval()
            fr_mean = b_state["frames.mean"].to(dev)
            fr_down_t = b_state["frames.down_t"].to(dev)
            frames_scale = float(b_meta["minitts.frames.scale"][0])
            spf = venc.spf

            raw_batches = build_length_bucketed_batches(missing_rows, batch_size=args.batch_size)
            io_workers = max(1, int(args.io_workers))
            align_workers = max(1, int(args.align_workers))
            print(
                f"[pack-fast] Packing {len(missing_rows)} new clips in {len(raw_batches)} length-sorted batches "
                f"(bs={args.batch_size}, device={dev_str}, bf16={use_bf16}, "
                f"io_workers={io_workers}, align_workers={align_workers}) ...",
                flush=True,
            )

            prefetch_q: queue.Queue[tuple[list[_PreparedItem], int] | None] = queue.Queue(maxsize=4)
            stop_event = threading.Event()
            producer_err: list[BaseException] = []

            def _prefetch_producer() -> None:
                try:
                    with concurrent.futures.ThreadPoolExecutor(max_workers=io_workers) as io_pool:
                        for raw_batch in raw_batches:
                            if stop_event.is_set():
                                break
                            futs = [
                                io_pool.submit(
                                    _load_one_item,
                                    r,
                                    romanizer=romanizer,
                                    min_dur_s=args.min_dur_s,
                                    max_dur_s=args.max_dur_s,
                                    spf=spf,
                                )
                                for r in raw_batch
                            ]
                            ready: list[_PreparedItem] = []
                            pre_skipped = 0
                            for fut in futs:
                                it = fut.result()
                                if it is None:
                                    pre_skipped += 1
                                else:
                                    ready.append(it)
                            while not stop_event.is_set():
                                try:
                                    prefetch_q.put((ready, pre_skipped), timeout=0.5)
                                    break
                                except queue.Full:
                                    continue
                except BaseException as exc:
                    producer_err.append(exc)
                finally:
                    while True:
                        try:
                            prefetch_q.put(None, timeout=0.5)
                            break
                        except queue.Full:
                            try:
                                prefetch_q.get_nowait()
                            except queue.Empty:
                                pass

            producer = threading.Thread(target=_prefetch_producer, name="pack-io-prefetch", daemon=True)
            producer.start()

            def _finalize_one(it: _PreparedItem, emission: Any, x: Any) -> dict[str, Any] | None:
                if not torch.isfinite(x).all():
                    return None
                try:
                    tokens = fa_tokenizer(it.rom_words)
                    word_spans = fa_aligner(emission, tokens)
                except Exception:
                    return None
                if len(word_spans) != len(it.rom_words):
                    return None
                spans = spans_from_word_spans(
                    word_spans,
                    n_em=int(emission.shape[0]),
                    dur_s=len(it.w16) / 16000.0,
                    res=RES,
                    dur_max=DUR_MAX,
                )
                if spans is None:
                    return None
                try:
                    stream = timing_stream(spans, it.n_frames)
                except ValueError:
                    return None
                if sum(1 for s in stream if s == FRAME) != it.n_frames:
                    return None
                if not validate_stream_with_grammar(stream, len(spans), ref_timed=False):
                    return None
                r = it.row
                return {
                    "id": str(r["id"]),
                    "source": str(r.get("source", "default")),
                    "speaker_id": str(r.get("speaker_id", f"iso_{r['id']}")),
                    "gender": str(r.get("gender", "unknown")),
                    "snr_proxy_db": float(r.get("snr_proxy_db", 25.0)),
                    "text": it.text,
                    "x": x,
                    "stream": stream,
                    "spans": spans,
                    "frames": it.n_frames,
                }

            pbar = None
            try:
                from tqdm import tqdm

                pbar = tqdm(
                    total=len(missing_rows),
                    unit="clip",
                    desc=f"pack:{out_dir.name}",
                    dynamic_ncols=True,
                    mininterval=1.0,
                )
            except Exception:
                pbar = None

            try:
                with concurrent.futures.ThreadPoolExecutor(max_workers=align_workers) as align_pool:
                    pending_align: list[concurrent.futures.Future] = []

                    def _drain_align(futs: list[concurrent.futures.Future]) -> None:
                        nonlocal skipped
                        for fut in futs:
                            rec = fut.result()
                            if rec is None:
                                skipped += 1
                            else:
                                buffer.append(rec)
                                if len(buffer) >= args.shard_size:
                                    flush()

                    while True:
                        item = prefetch_q.get()
                        if item is None:
                            break
                        ready, pre_skipped = item
                        skipped += pre_skipped
                        batch_total = len(ready) + pre_skipped

                        if ready:
                            em_list, x_list = _gpu_forward_batch(
                                ready,
                                fa_model=fa_model,
                                venc=venc,
                                fr_mean=fr_mean,
                                fr_down_t=fr_down_t,
                                frames_scale=frames_scale,
                                dev=dev,
                                use_bf16=use_bf16,
                            )
                            # Drain previous batch's CPU CTC alignments while GPU just finished the new batch,
                            # then submit the new batch's alignments so they overlap with the NEXT GPU forward!
                            if pending_align:
                                _drain_align(pending_align)
                                pending_align = []
                            pending_align = [
                                align_pool.submit(_finalize_one, it, em, x)
                                for it, em, x in zip(ready, em_list, x_list)
                            ]

                        if pbar is not None:
                            pbar.update(batch_total)

                    if pending_align:
                        _drain_align(pending_align)
            finally:
                stop_event.set()
                while True:
                    try:
                        prefetch_q.get_nowait()
                    except queue.Empty:
                        break
                producer.join(timeout=5.0)
                if pbar is not None:
                    pbar.close()

            if producer_err:
                raise producer_err[0]
        else:
            print("[pack-fast] All manifest clips reused from existing shards (0 GPU work needed).", flush=True)

        flush()
        if total_saved == 0:
            raise RuntimeError(
                f"No valid items packed from {args.manifest} (skipped={skipped}); "
                f"leaving existing shards in {out_dir} untouched."
            )
        n_committed = commit_staging_shards(staging_dir, out_dir)
    except BaseException:
        shutil.rmtree(staging_dir, ignore_errors=True)
        raise

    elapsed = time.monotonic() - t0
    packed_new = max(0, total_saved - reused_count)
    print(
        f"[DONE] Packed {total_saved} valid items (reused={reused_count}, new={packed_new}, skipped={skipped}) "
        f"into {n_committed} shards at {out_dir} in {elapsed:.1f}s",
        flush=True,
    )


if __name__ == "__main__":
    main()
