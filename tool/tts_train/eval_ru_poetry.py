#!/usr/bin/env python3
"""Evaluate a fine-tuned Russian NeuTTS Mini 1 model on poetry, short hints, and homographs.

Reports per-category metrics and Go/No-Go gate status:
  - WER / CER via `faster-whisper` (default `large-v3-turbo`), stripping `\\u0301` before comparison
  - Silent / truncated generation count (gate: 0)
  - F0 gender-flip count via `librosa.pyin` (gate: 0)
  - Speaker cosine similarity via `VoiceEncoderPT` (optional if encoder GGUF present)
  - Median CPU RTF (gate: < 0.15)

Saves generated WAVs under `--wav-dir/<category>/<speaker>_<prompt>.wav` for blind listening
(especially homograph stressed vs unstressed pairs and poetic enjambments).
"""

from __future__ import annotations

import argparse
import collections
import json
import math
import os
import re
import statistics
import sys
import time
from pathlib import Path

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from ru_text import chunk_poem_for_tts, normalize_ru_eval, strip_stress_marks


def fold_for_wer(text: str) -> str:
    """Lowercase, strip combining acute stress marks, fold ё->е, and strip punctuation."""
    t = strip_stress_marks(text).lower().replace("ё", "е")
    t = re.sub(r"[^а-яa-z0-9]+", " ", t)
    return " ".join(t.split())


def edit_distance(a: list | str, b: list | str) -> int:
    if not a:
        return len(b)
    if not b:
        return len(a)
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i] + [0] * len(b)
        for j, cb in enumerate(b, 1):
            cost = 0 if ca == cb else 1
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        prev = cur
    return prev[-1]


_EVAL_PYIN_FAILED = False


def _median_f0_autocorr(w16: np.ndarray, sr: int = 16000, fmin: float = 60.0, fmax: float = 400.0) -> float | None:
    frame_len = 640
    hop = 160
    if w16.size < frame_len:
        return None
    n_frames = 1 + (w16.size - frame_len) // hop
    frames = np.stack([w16[i * hop : i * hop + frame_len] for i in range(n_frames)], axis=0)
    rms = np.sqrt(np.mean(frames * frames, axis=1) + 1e-12)
    voiced_gate = max(1e-3, 0.2 * float(np.percentile(rms, 90)))
    min_lag = max(1, int(sr / fmax))
    max_lag = min(frame_len - 2, int(sr / fmin))
    if max_lag <= min_lag:
        return None
    nfft = 2048
    vals: list[float] = []
    for i in range(n_frames):
        if rms[i] < voiced_gate:
            continue
        seg = frames[i] - float(np.mean(frames[i]))
        spec = np.fft.rfft(seg, n=nfft)
        ac = np.fft.irfft(spec * np.conjugate(spec), n=nfft)[:frame_len]
        if ac[0] <= 1e-12:
            continue
        nac = ac / ac[0]
        region = nac[min_lag : max_lag + 1]
        max_val = float(np.max(region))
        if max_val < 0.45:
            continue
        thresh = 0.85 * max_val
        best_lag = None
        for lag in range(min_lag, max_lag + 1):
            v = float(nac[lag])
            if v >= thresh and v >= float(nac[lag - 1]) and v >= float(nac[lag + 1]):
                best_lag = lag
                break
        if best_lag is None:
            best_lag = min_lag + int(np.argmax(region))
        lag_f = float(best_lag)
        if 1 <= best_lag < nac.size - 1:
            y0, y1, y2 = float(nac[best_lag - 1]), float(nac[best_lag]), float(nac[best_lag + 1])
            denom = 2.0 * (y0 - 2.0 * y1 + y2)
            if abs(denom) > 1e-9:
                lag_f = best_lag + max(-0.5, min(0.5, (y0 - y2) / denom))
        if lag_f > 0.0:
            vals.append(float(sr) / lag_f)
    return float(np.median(vals)) if len(vals) >= 4 else None


def median_f0_hz(wav_24k: np.ndarray) -> float | None:
    global _EVAL_PYIN_FAILED
    if wav_24k.size < 4096:
        return None
    w16 = resample_poly(wav_24k, 2, 3).astype(np.float32)
    if not _EVAL_PYIN_FAILED:
        try:
            import librosa

            f0, voiced, _ = librosa.pyin(w16, fmin=60.0, fmax=400.0, sr=16000, frame_length=1024)
            vals = f0[voiced & np.isfinite(f0)]
            return float(np.median(vals)) if vals.size >= 3 else None
        except Exception:
            _EVAL_PYIN_FAILED = True
    return _median_f0_autocorr(w16, sr=16000)


def load_voice_encoder(model_dir: Path, finetune_repo: Path | None):
    enc_path = model_dir / "neutts-voice-encoder-q8_0.gguf"
    if not enc_path.is_file() or finetune_repo is None or not finetune_repo.is_dir():
        return None
    import torch

    if str(finetune_repo) not in sys.path:
        sys.path.insert(0, str(finetune_repo))
    from src.gguf_io import read_gguf
    from src.voice_encoder_pt import VoiceEncoderPT

    v_meta, v_state = read_gguf(enc_path)
    dev = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    return VoiceEncoderPT.from_gguf_dict(v_meta, v_state).to(dev).eval(), dev


def embed_wav(venc_pack, wav_24k: np.ndarray) -> np.ndarray | None:
    if venc_pack is None:
        return None
    import torch

    venc, dev = venc_pack
    if wav_24k.size < venc.spf:
        return None
    with torch.inference_mode():
        y = venc(torch.from_numpy(wav_24k).unsqueeze(0).to(dev))[0]
        v = y.mean(dim=0).float().cpu().numpy()
    norm = float(np.linalg.norm(v))
    return v / max(norm, 1e-8)


def _fade_edges(wav: np.ndarray, fade_samples: int = 240) -> np.ndarray:
    if wav.size == 0 or fade_samples <= 0:
        return wav
    n = min(fade_samples, wav.size // 4)
    if n <= 1:
        return wav
    out = wav.copy()
    ramp = np.linspace(0.0, 1.0, n, dtype=np.float32)
    out[:n] *= ramp
    out[-n:] *= ramp[::-1]
    return out


def synthesize_prompt(
    tts,
    raw_text: str,
    *,
    speaker: str,
    chunk_lines: int = 0,
    chunk_pause_ms: int = 260,
    sample_rate: int = 24000,
) -> tuple[np.ndarray, float]:
    """Synthesize `raw_text`, optionally chunking multi-line stanzas into `chunk_lines` couplets."""
    non_empty_lines = [ln for ln in raw_text.splitlines() if ln.strip()]
    if chunk_lines > 0 and len(non_empty_lines) > chunk_lines:
        chunks = chunk_poem_for_tts(raw_text, max_lines=chunk_lines, max_words=32, use_runorm=True)
        texts = [c["text_tts"] for c in chunks if c.get("text_tts")]
    else:
        texts = [normalize_ru_eval(raw_text)]

    if not texts:
        return np.zeros(0, dtype=np.float32), 0.0

    parts: list[np.ndarray] = []
    pause = np.zeros(int(sample_rate * max(0, chunk_pause_ms) / 1000.0), dtype=np.float32)
    t0 = time.perf_counter()
    for idx, txt in enumerate(texts):
        audio = tts.infer(txt, speaker=speaker)
        wav = np.asarray(audio, dtype=np.float32)
        if wav.ndim > 1:
            wav = wav.mean(axis=1)
        if len(texts) > 1:
            wav = _fade_edges(wav)
            if idx > 0 and pause.size > 0:
                parts.append(pause)
        parts.append(wav)
    elapsed = time.perf_counter() - t0
    return (np.concatenate(parts) if len(parts) > 1 else parts[0]), elapsed


def main() -> None:
    ap = argparse.ArgumentParser(description="Evaluate Russian NeuTTS Mini 1 poetry/hint/homograph benchmarks.")
    ap.add_argument("--model-dir", required=True, help="Dir containing neutts-backbone-q8_0.gguf & neutts-decoder-q8_0.gguf")
    ap.add_argument("--refs", required=True, help="JSONL of reference clips ({ref_id, speaker_id, gender, audio_path, text})")
    ap.add_argument(
        "--prompts",
        default=str(SCRIPT_DIR / "benchmarks" / "ru_poetry_prompts.jsonl"),
        help="JSONL of evaluation prompts ({id, category, text})",
    )
    ap.add_argument("--finetune-repo", default=None, help="Optional path to ekremcet/neutts-mini-1-finetune for spk sim")
    ap.add_argument("--asr-backend", default="gigaam", choices=["gigaam", "whisper"], help="ASR backend for WER (default: gigaam)")
    ap.add_argument("--gigaam-model", default="v4_rnnt", help="GigaAM model name when --asr-backend=gigaam")
    ap.add_argument("--gigaam-cache-dir", default=None, help="Optional cache dir for GigaAM checkpoints")
    ap.add_argument("--whisper-model", default="large-v3-turbo")
    ap.add_argument("--asr-device", default="auto", choices=["auto", "cuda", "cpu"])
    ap.add_argument("--whisper-device", default=None, choices=["auto", "cuda", "cpu"], help="Deprecated alias for --asr-device")
    ap.add_argument("--n-threads", type=int, default=4)
    ap.add_argument("--chunk-lines", type=int, default=2, help="Synthesize multi-line stanzas in chunks of N lines (0 = disable, default: 2)")
    ap.add_argument("--chunk-pause-ms", type=int, default=260, help="Silence pause (ms) between synthesized stanza chunks")
    ap.add_argument("--male-flip-hz", type=float, default=165.0)
    ap.add_argument("--female-flip-hz", type=float, default=155.0)
    ap.add_argument("--wer-gate", type=float, default=0.04, help="Go/No-Go WER threshold (default 4.0%)")
    ap.add_argument("--rtf-gate", type=float, default=0.15, help="Go/No-Go median CPU RTF threshold")
    ap.add_argument("--wav-dir", default="./eval_ru_wavs")
    ap.add_argument("--out-json", default="./eval_ru_results.json")
    args = ap.parse_args()

    os.environ["NEUTTS_TELEMETRY"] = "0"
    import torch
    from neutts import NeuTTSMini

    model_dir = Path(args.model_dir).resolve()
    wav_dir = Path(args.wav_dir).resolve()
    wav_dir.mkdir(parents=True, exist_ok=True)

    refs = [json.loads(ln) for ln in Path(args.refs).read_text(encoding="utf-8").splitlines() if ln.strip()]
    prompts = [json.loads(ln) for ln in Path(args.prompts).read_text(encoding="utf-8").splitlines() if ln.strip()]
    if not refs or not prompts:
        raise RuntimeError("Both --refs and --prompts must be non-empty JSONL files.")

    print(f"[eval] Loading NeuTTSMini(language='ru') from {model_dir} ...", flush=True)
    tts = NeuTTSMini(
        str(model_dir),
        language="ru",
        seed=42,
        n_threads=args.n_threads,
        watermark=False,
        telemetry=False,
    )

    venc_pack = load_voice_encoder(model_dir, Path(args.finetune_repo) if args.finetune_repo else None)
    ref_embeds: dict[str, np.ndarray | None] = {}
    for ref in refs:
        tts.add_voice(
            ref["ref_id"],
            ref["audio_path"],
            normalize_ru_eval(ref["text"]),
        )
        r_arr, r_sr = sf.read(ref["audio_path"], dtype="float32")
        if r_arr.ndim > 1:
            r_arr = r_arr.mean(axis=1)
        if int(r_sr) != 24000:
            g = math.gcd(int(r_sr), 24000)
            r_arr = resample_poly(r_arr, 24000 // g, int(r_sr) // g).astype(np.float32)
        ref_embeds[ref["ref_id"]] = embed_wav(venc_pack, r_arr)

    asr_dev_req = args.whisper_device if (args.whisper_device and args.asr_device == "auto") else args.asr_device
    if asr_dev_req == "auto":
        asr_dev = "cuda" if torch.cuda.is_available() else "cpu"
    else:
        asr_dev = asr_dev_req if (asr_dev_req == "cpu" or torch.cuda.is_available()) else "cpu"

    if args.asr_backend == "gigaam":
        from librivox_poetry import load_gigaam_asr

        asr_model_name = args.gigaam_model
        dl_root = Path(args.gigaam_cache_dir).resolve() if args.gigaam_cache_dir else None
        asr = load_gigaam_asr(asr_model_name, device=asr_dev, download_root=dl_root)
    else:
        from faster_whisper import WhisperModel

        asr_model_name = args.whisper_model
        asr = WhisperModel(
            asr_model_name,
            device=asr_dev,
            compute_type="float16" if asr_dev == "cuda" else "int8",
        )

    items_out: list[dict] = []
    by_cat: dict[str, list[dict]] = collections.defaultdict(list)
    silent_count = 0
    male_flips = 0
    female_flips = 0
    all_rtfs: list[float] = []
    all_sims: list[float] = []

    for ref in refs:
        gender = ref.get("gender", "unknown")
        for pr in prompts:
            cat = pr.get("category", "general")
            norm_text = normalize_ru_eval(pr["text"])
            wav, elapsed = synthesize_prompt(
                tts,
                pr["text"],
                speaker=ref["ref_id"],
                chunk_lines=args.chunk_lines,
                chunk_pause_ms=args.chunk_pause_ms,
            )
            dur = wav.size / 24000.0
            rtf = elapsed / max(dur, 1e-4)
            all_rtfs.append(rtf)

            peak = float(np.max(np.abs(wav))) if wav.size else 0.0
            is_silent = dur < 0.15 or peak < 0.015
            if is_silent:
                silent_count += 1

            cat_dir = wav_dir / cat
            cat_dir.mkdir(parents=True, exist_ok=True)
            wav_path = cat_dir / f"{ref['ref_id']}_{pr['id']}.wav"
            sf.write(str(wav_path), wav, 24000, subtype="PCM_16")

            hyp = ""
            if not is_silent:
                if args.asr_backend == "gigaam":
                    if dur > 25.0:
                        res = asr.transcribe_longform(str(wav_path))
                    else:
                        res = asr.transcribe(str(wav_path))
                    # Use GigaAM `raw` head when available so spoken numbers ("двести") aren't formatted as "200".
                    if isinstance(res, dict):
                        head = res.get("raw") or res.get("e2e")
                        hyp = str(getattr(head, "text", head) or "").strip()
                    else:
                        hyp = str(getattr(res, "text", res) or "").strip()
                else:
                    w16 = resample_poly(wav, 2, 3).astype(np.float32)
                    segs, _ = asr.transcribe(
                        w16,
                        language="ru",
                        beam_size=1,
                        vad_filter=True,
                        vad_parameters={"min_silence_duration_ms": 400},
                        condition_on_previous_text=False,
                    )
                    hyp = " ".join(s.text for s in segs).strip()

            ref_fold = fold_for_wer(norm_text)
            hyp_fold = fold_for_wer(hyp)
            rw = ref_fold.split()
            hw = hyp_fold.split()
            w_err = edit_distance(rw, hw)
            c_err = edit_distance(ref_fold, hyp_fold)

            f0 = median_f0_hz(wav) if not is_silent else None
            flipped = False
            if f0 is not None:
                if gender == "male" and f0 > args.male_flip_hz:
                    male_flips += 1
                    flipped = True
                elif gender == "female" and f0 < args.female_flip_hz:
                    female_flips += 1
                    flipped = True

            sim = None
            ref_emb = ref_embeds.get(ref["ref_id"])
            if ref_emb is not None and not is_silent:
                hyp_emb = embed_wav(venc_pack, wav)
                if hyp_emb is not None:
                    sim = float(np.dot(ref_emb, hyp_emb))
                    all_sims.append(sim)

            rec = {
                "ref_id": ref["ref_id"],
                "gender": gender,
                "prompt_id": pr["id"],
                "category": cat,
                "text": pr["text"],
                "hyp": hyp,
                "dur_s": round(dur, 3),
                "rtf": round(rtf, 4),
                "silent": is_silent,
                "w_err": w_err,
                "w_tot": len(rw),
                "c_err": c_err,
                "c_tot": max(1, len(ref_fold)),
                "f0_hz": round(f0, 1) if f0 is not None else None,
                "gender_flip": flipped,
                "spk_cos_sim": round(sim, 4) if sim is not None else None,
                "wav_path": str(wav_path),
            }
            items_out.append(rec)
            by_cat[cat].append(rec)

    cat_summary: dict[str, dict] = {}
    tot_we = sum(r["w_err"] for r in items_out)
    tot_wt = max(1, sum(r["w_tot"] for r in items_out))
    overall_wer = tot_we / tot_wt
    median_rtf = float(statistics.median(all_rtfs)) if all_rtfs else 0.0
    mean_sim = float(statistics.mean(all_sims)) if all_sims else None

    for cat, rows in sorted(by_cat.items()):
        we = sum(r["w_err"] for r in rows)
        wt = max(1, sum(r["w_tot"] for r in rows))
        ce = sum(r["c_err"] for r in rows)
        ct = max(1, sum(r["c_tot"] for r in rows))
        cat_summary[cat] = {
            "count": len(rows),
            "wer": round(we / wt, 4),
            "cer": round(ce / ct, 4),
            "silent": sum(1 for r in rows if r["silent"]),
            "gender_flips": sum(1 for r in rows if r["gender_flip"]),
            "median_rtf": round(float(statistics.median(r["rtf"] for r in rows)), 4),
        }

    gates = {
        "wer_ok": overall_wer < args.wer_gate,
        "silent_ok": silent_count == 0,
        "gender_flips_ok": (male_flips + female_flips) == 0,
        "rtf_ok": median_rtf < args.rtf_gate,
    }
    report = {
        "model_dir": str(model_dir),
        "refs_file": str(Path(args.refs).resolve()),
        "chunk_lines": args.chunk_lines,
        "asr_backend": args.asr_backend,
        "asr_model": asr_model_name,
        "n_refs": len(refs),
        "n_prompts": len(prompts),
        "n_takes": len(items_out),
        "overall_wer": round(overall_wer, 4),
        "median_rtf": round(median_rtf, 4),
        "mean_spk_cos_sim": round(mean_sim, 4) if mean_sim is not None else None,
        "silent_takes": silent_count,
        "male_flips": male_flips,
        "female_flips": female_flips,
        "gates": gates,
        "all_gates_passed": all(gates.values()),
        "by_category": cat_summary,
        "items": items_out,
    }
    out_path = Path(args.out_json).resolve()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")

    print("\n=== Russian NeuTTS Mini 1 Evaluation Summary ===")
    print(f"Takes: {len(items_out)} | Overall WER: {overall_wer*100:.2f}% | Median RTF: {median_rtf:.3f} | Silent: {silent_count} | Flips M/F: {male_flips}/{female_flips}")
    if mean_sim is not None:
        print(f"Mean speaker cosine similarity: {mean_sim:.4f}")
    print("\nBy category:")
    for cat, st in cat_summary.items():
        print(
            f"  - {cat:22s} n={st['count']:3d}  WER={st['wer']*100:5.2f}%  "
            f"CER={st['cer']*100:5.2f}%  silent={st['silent']}  flips={st['gender_flips']}  RTF={st['median_rtf']:.3f}"
        )
    print("\nGo/No-Go Gates:")
    for k, ok in gates.items():
        print(f"  [{'PASS' if ok else 'FAIL'}] {k}")
    print(f"\nReport written to: {out_path}")
    print(f"Listen manually to homograph pairs in: {wav_dir / 'homograph_stressed'} vs {wav_dir / 'homograph_unstressed'}")


if __name__ == "__main__":
    main()
