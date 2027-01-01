#!/usr/bin/env python3
"""1-GPU FP32 (TF32-disabled) Mimi latent encoder for Russian Pokka 1.1 fine-tuning.

Reads Mneme's existing `/work/data/{train,val}.jsonl` manifests (already 24 kHz mono FLAC with
RUAccent `\\u0301` stress marks), filters out excluded sources (by default `dialogs` when
`--exclude-sources dialogs` is passed for pure Apache-2.0/CC-BY-4.0/CC0/PD weights), encodes
full clips + deterministic 2.0–4.96 s voice prefixes in length-sorted FP32 batches using
Pokka's exact frozen Mimi encoder, and writes incremental/resumable fp16 `.safetensors` shards.

Optionally exports per-speaker `.npz` clip bundles for top `librivox_poetry` readers so
`bgub/pokka/post-training/optimize_voice.py` can optimize 8.4 KB Russian poetry voice presets
in ~5 minutes on an RTX 4090.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from pokka_ru_data import (  # noqa: E402
    DEFAULT_EXCLUDE_PERMISSIVE,
    MIMI_FRAME_SAMPLES,
    MIMI_MAX_FRAMES,
    MIMI_SAMPLE_RATE,
    MimiShardStore,
    MimiShardWriter,
    build_voice_clips_npz,
    filter_manifest_records,
    make_voice_prefix_samples,
    select_top_poetry_speakers,
)


def _add_repo_paths(pokka_repo: Path, pocket_tts_repo: Path) -> None:
    # Put pocket-tts first for `training.*`, but APPEND pokka_repo so the installed `pokka-tts`
    # wheel (with compiled `pokka._native*.so`) takes priority over the unbuilt source checkout.
    pocket_s = str(pocket_tts_repo.resolve())
    if pocket_s not in sys.path:
        sys.path.insert(0, pocket_s)
    pokka_s = str(pokka_repo.resolve())
    if pokka_s not in sys.path:
        sys.path.append(pokka_s)


def decode_audio_24k_mono(path: str) -> np.ndarray:
    """Decode WAV/FLAC to contiguous 24 kHz mono float32."""
    wav, sr = sf.read(path, dtype="float32", always_2d=False)
    x = np.asarray(wav, dtype=np.float32)
    if x.ndim == 2:
        x = x.mean(axis=1)
    if int(sr) != MIMI_SAMPLE_RATE:
        g = math.gcd(int(sr), MIMI_SAMPLE_RATE)
        x = resample_poly(x, MIMI_SAMPLE_RATE // g, int(sr) // g).astype(np.float32)
    else:
        x = np.ascontiguousarray(x, dtype=np.float32)
    if x.size == 0 or not np.isfinite(x).all():
        raise ValueError(f"Empty or non-finite audio: {path}")
    return x


def load_frozen_mimi_from_checkpoint(
    checkpoint_path: Path,
    model_config_path: Path,
    device: str = "cuda",
):
    """Load Pokka's exact frozen Mimi encoder from a Pokka `model.safetensors` checkpoint."""
    import safetensors.torch
    import torch
    from pocket_tts.models.mimi import build_mimi
    from training.modules.builders import load_model_config

    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False

    cfg = load_model_config(str(model_config_path), {})
    mimi = build_mimi(cfg.mimi)
    state = safetensors.torch.load_file(str(checkpoint_path))
    mimi_state = {k.removeprefix("mimi."): v for k, v in state.items() if k.startswith("mimi.")}
    del state
    if not mimi_state:
        raise RuntimeError(f"No `mimi.*` tensors found in {checkpoint_path}")

    missing, unexpected = mimi.load_state_dict(mimi_state, strict=False)
    bad_missing = [k for k in missing if k.startswith(("encoder.", "encoder_transformer.", "quantizer."))]
    if bad_missing:
        raise RuntimeError(f"Missing required Mimi encoder keys in {checkpoint_path}: {bad_missing[:8]}")
    if unexpected:
        print(f"[mimi] Note: ignored {len(unexpected)} unexpected keys", flush=True)

    enc_max = max(
        float(v.abs().max().item()) for k, v in mimi_state.items() if k.startswith("encoder.")
    )
    if enc_max <= 0.0:
        raise RuntimeError(f"All-zero Mimi encoder weights in {checkpoint_path}")

    mimi.eval().to(device)
    for p in mimi.parameters():
        p.requires_grad_(False)

    codec_hash = None
    try:
        from training.scripts.precompute_latents import mimi_encode_hash

        codec_hash = str(mimi_encode_hash(mimi))
    except Exception:
        codec_hash = None

    return mimi, codec_hash


def encode_waves_batched(mimi, waves: list[np.ndarray], device: str = "cuda") -> list[np.ndarray]:
    """Length-sorted FP32 batched Mimi encoding matching Pokka `encode_mimi_v52.py`."""
    import torch

    if not waves:
        return []
    order = sorted(range(len(waves)), key=lambda i: len(waves[i]))
    out: list[np.ndarray | None] = [None] * len(waves)
    pos = 0
    with torch.inference_mode():
        while pos < len(order):
            first = order[pos]
            first_frames = max(1, math.ceil(len(waves[first]) / MIMI_FRAME_SAMPLES))
            max_n = min(64, max(1, 8192 // first_frames))
            ids = order[pos : pos + max_n]
            pos += len(ids)

            length = max(len(waves[i]) for i in ids)
            pad = math.ceil(length / MIMI_FRAME_SAMPLES) * MIMI_FRAME_SAMPLES
            arr = np.zeros((len(ids), 1, pad), dtype=np.float32)
            for j, i in enumerate(ids):
                arr[j, 0, : len(waves[i])] = waves[i]

            t_in = torch.from_numpy(arr).to(device=device, dtype=torch.float32)
            z = mimi.encode_to_latent(t_in).float().cpu().numpy()
            for j, i in enumerate(ids):
                nf = math.ceil(len(waves[i]) / MIMI_FRAME_SAMPLES)
                out[i] = z[j, :nf].copy()

    return [x for x in out if x is not None]


def verify_batched_equivalence(
    mimi,
    waves: list[np.ndarray],
    latents: list[np.ndarray],
    device: str = "cuda",
) -> float:
    """Verify batched Mimi outputs match single-clip Mimi within `rel_l2 < 2e-3`."""
    import torch

    if not waves:
        return 0.0
    picks = sorted(
        {
            0,
            len(waves) // 2,
            len(waves) - 1,
            min(range(len(waves)), key=lambda i: len(waves[i])),
            max(range(len(waves)), key=lambda i: len(waves[i])),
        }
    )
    max_err = 0.0
    with torch.inference_mode():
        for i in picks:
            ref = (
                mimi.encode_to_latent(
                    torch.from_numpy(waves[i][None, None]).to(device=device, dtype=torch.float32)
                )
                .float()
                .cpu()
                .numpy()[0]
            )
            nf = min(ref.shape[0], latents[i].shape[0])
            num = float(np.linalg.norm(latents[i][:nf] - ref[:nf]))
            den = float(np.linalg.norm(ref[:nf])) + 1e-8
            err = num / den
            max_err = max(max_err, err)
            if err >= 2e-3:
                raise RuntimeError(
                    f"Batched vs single Mimi mismatch ({err:.5f} >= 2e-3)! "
                    "Ensure TF32 is disabled and input is FP32."
                )
    return max_err


def encode_split(
    split_name: str,
    manifest_path: Path,
    out_dir: Path,
    mimi,
    codec_hash: str | None,
    *,
    exclude_sources: list[str],
    include_sources: list[str] | None,
    min_dur_s: float,
    max_dur_s: float,
    chunk_size: int,
    shard_size: int,
    decode_workers: int,
    device: str,
) -> dict[str, Any]:
    records, filt_stats = filter_manifest_records(
        manifest_path,
        exclude_sources=exclude_sources,
        include_sources=include_sources,
        min_dur_s=min_dur_s,
        max_dur_s=max_dur_s,
        require_audio_exists=True,
    )
    writer = MimiShardWriter(out_dir, max_clips_per_shard=shard_size)
    writer.codec_hash = codec_hash

    todo = [r for r in records if not writer.has_clip(r["clip_key"])]
    reused = len(records) - len(todo)
    print(
        f"[{split_name}] manifest={manifest_path} kept={len(records)} "
        f"(reused={reused}, todo={len(todo)}) filter={filt_stats}",
        flush=True,
    )

    if not todo:
        writer.save_index()
        return {"split": split_name, "reused": reused, "encoded": 0, "failed": 0}

    t0 = time.perf_counter()
    encoded = 0
    skipped_dur = 0
    failed = 0
    verified = False

    def _safe_decode(rec: dict[str, Any]) -> tuple[dict[str, Any], np.ndarray | None]:
        try:
            w = decode_audio_24k_mono(rec["audio_path"])
            return rec, w
        except Exception as exc:
            print(f"[{split_name}] WARN decode failed {rec['clip_key']}: {exc}", flush=True)
            return rec, None

    with ThreadPoolExecutor(max_workers=decode_workers) as pool:
        for start in range(0, len(todo), chunk_size):
            batch_recs = todo[start : start + chunk_size]
            decoded = list(pool.map(_safe_decode, batch_recs))
            valid_recs: list[dict[str, Any]] = []
            full_waves: list[np.ndarray] = []
            voice_waves: list[np.ndarray] = []

            for rec, wave in decoded:
                if wave is None:
                    failed += 1
                    continue
                dur_s = len(wave) / float(MIMI_SAMPLE_RATE)
                if dur_s < min_dur_s or dur_s > max_dur_s:
                    skipped_dur += 1
                    continue
                n_frames = math.ceil(len(wave) / MIMI_FRAME_SAMPLES)
                if n_frames < 8 or n_frames >= MIMI_MAX_FRAMES:
                    skipped_dur += 1
                    continue
                rec = dict(rec)
                rec["duration_s"] = round(dur_s, 3)
                valid_recs.append(rec)
                full_waves.append(wave)
                voice_waves.append(make_voice_prefix_samples(wave, rec["clip_key"]))

            if not valid_recs:
                continue

            full_lats = encode_waves_batched(mimi, full_waves, device=device)
            voice_lats = encode_waves_batched(mimi, voice_waves, device=device)

            if not verified:
                max_err = verify_batched_equivalence(mimi, full_waves, full_lats, device=device)
                print(f"[{split_name}] Mimi batched/single equivalence OK: max rel_l2={max_err:.6f}", flush=True)
                verified = True

            for rec, fl, vl in zip(valid_recs, full_lats, voice_lats):
                try:
                    writer.add(rec, fl, vl)
                    encoded += 1
                except Exception as exc:
                    failed += 1
                    print(f"[{split_name}] WARN skipping {rec['clip_key']}: {exc}", flush=True)

            elapsed = time.perf_counter() - t0
            processed = min(len(todo), start + len(batch_recs))
            rate = processed / max(elapsed, 1e-3)
            eta_s = (len(todo) - processed) / max(rate, 1e-3)
            print(
                f"[{split_name}] {processed}/{len(todo)} "
                f"(encoded={encoded}, skip_dur={skipped_dur}, failed={failed}, {rate:.1f} clips/s, ETA={eta_s/60:.1f}m)",
                flush=True,
            )

    writer.flush()
    writer.save_index()
    dt = time.perf_counter() - t0
    print(
        f"[{split_name}] DONE in {dt/60:.2f}m: total={len(writer.entries)} clips "
        f"(reused={reused}, new={encoded}, failed={failed}) -> {out_dir}",
        flush=True,
    )
    return {"split": split_name, "reused": reused, "encoded": encoded, "failed": failed}


def export_poetry_voice_clips(
    train_shard_dir: Path,
    out_dir: Path,
    pokka_repo: Path,
    *,
    per_gender: int = 2,
    max_clips: int = 64,
    min_clips: int = 20,
) -> list[dict[str, Any]]:
    """Build `.npz` clip bundles for top Russian poetry speakers for `optimize_voice.py`."""
    from pokka.frontend.frontend import PokkaV5Frontend

    tok_path = pokka_repo / "pokka" / "frontend" / "tokenizer-v5.json"
    assets_dir = pokka_repo / "pokka" / "frontend" / "assets"
    frontend = PokkaV5Frontend(tokenizer_path=tok_path, assets_dir=assets_dir)

    store = MimiShardStore(train_shard_dir, preload_ram=False)
    picks = select_top_poetry_speakers(
        store,
        source="librivox_poetry",
        min_clips=min_clips,
        per_gender=per_gender,
    )
    if not picks:
        print("[voices] No librivox_poetry speakers with enough clips found; skipping voice npz export", flush=True)
        return []

    out_dir.mkdir(parents=True, exist_ok=True)
    manifest: list[dict[str, Any]] = []
    for p in picks:
        preset_name = p["preset_name"]
        npz_path = out_dir / f"{preset_name}.npz"
        info = build_voice_clips_npz(
            store,
            p["speaker_id"],
            lambda txt: frontend.encode("ru", txt, allow_overrides=True),
            npz_path,
            max_clips=max_clips,
        )
        info["preset_name"] = preset_name
        info["eligible_clips"] = p["eligible_clips"]
        info["eligible_hours"] = p["eligible_hours"]
        manifest.append(info)
        print(
            f"[voices] Exported {preset_name} ({p['speaker_id']}, {p['gender']}): "
            f"{info['n_clips']} clips, init={info['voice_init_frames']}f -> {npz_path}",
            flush=True,
        )

    (out_dir / "voice_candidates.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    return manifest


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Encode Russian poetry manifests with Pokka's frozen FP32 Mimi")
    ap.add_argument("--train-manifest", type=Path, required=True)
    ap.add_argument("--val-manifest", type=Path, required=True)
    ap.add_argument("--out-dir", type=Path, required=True, help="Root output dir (creates train/ and val/)")
    ap.add_argument("--checkpoint", type=Path, required=True, help="Pokka PyTorch model.safetensors (for Mimi)")
    ap.add_argument("--model-config", type=Path, required=True, help="Pokka model YAML config")
    ap.add_argument("--pokka-repo", type=Path, required=True)
    ap.add_argument("--pocket-tts-repo", type=Path, required=True)
    ap.add_argument(
        "--exclude-sources",
        default=",".join(DEFAULT_EXCLUDE_PERMISSIVE),
        help="Comma-separated sources to exclude (default: dialogs for pure permissive weights; pass '' for all)",
    )
    ap.add_argument("--include-sources", default="", help="Optional comma-separated whitelist of sources")
    ap.add_argument("--min-dur", type=float, default=1.5)
    ap.add_argument("--max-dur", type=float, default=25.0)
    ap.add_argument("--chunk-size", type=int, default=512, help="Clips decoded & encoded per batch cycle")
    ap.add_argument("--shard-size", type=int, default=2000, help="Clips per safetensors shard")
    ap.add_argument("--decode-workers", type=int, default=8)
    ap.add_argument("--device", default="cuda")
    ap.add_argument(
        "--export-voice-clips-dir",
        type=Path,
        default=None,
        help="If set, export top librivox_poetry speaker `.npz` bundles here for optimize_voice.py",
    )
    ap.add_argument("--voices-per-gender", type=int, default=2)
    ap.add_argument("--voice-max-clips", type=int, default=64)
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> None:
    args = parse_args(argv)
    _add_repo_paths(args.pokka_repo, args.pocket_tts_repo)

    exclude_sources = [s.strip() for s in args.exclude_sources.split(",") if s.strip()]
    include_sources = [s.strip() for s in args.include_sources.split(",") if s.strip()] or None

    mimi, codec_hash = load_frozen_mimi_from_checkpoint(
        args.checkpoint, args.model_config, device=args.device
    )
    print(f"[mimi] Loaded frozen Mimi from {args.checkpoint} (codec_hash={codec_hash})", flush=True)

    train_out = args.out_dir / "train"
    val_out = args.out_dir / "val"

    encode_split(
        "train",
        args.train_manifest,
        train_out,
        mimi,
        codec_hash,
        exclude_sources=exclude_sources,
        include_sources=include_sources,
        min_dur_s=args.min_dur,
        max_dur_s=args.max_dur,
        chunk_size=args.chunk_size,
        shard_size=args.shard_size,
        decode_workers=args.decode_workers,
        device=args.device,
    )
    encode_split(
        "val",
        args.val_manifest,
        val_out,
        mimi,
        codec_hash,
        exclude_sources=exclude_sources,
        include_sources=include_sources,
        min_dur_s=args.min_dur,
        max_dur_s=args.max_dur,
        chunk_size=args.chunk_size,
        shard_size=args.shard_size,
        decode_workers=args.decode_workers,
        device=args.device,
    )

    if args.export_voice_clips_dir is not None:
        export_poetry_voice_clips(
            train_out,
            args.export_voice_clips_dir,
            args.pokka_repo,
            per_gender=args.voices_per_gender,
            max_clips=args.voice_max_clips,
        )


if __name__ == "__main__":
    main()
