#!/usr/bin/env python3
"""Preview & benchmark evaluator for Pokka 1.1/1.2 Russian poetry bundles.

Supports two modes:
  1. `--preview`: quickly synthesizes classic Russian poetry + stressed/unstressed homographs
     for fast listening checks (mid-training or after voice optimization).
  2. Full benchmark (default): runs all 60 prompts from
     `tool/tts_train/benchmarks/ru_poetry_prompts.jsonl` across selected voices (built-in
     `ru`/`ru-f`, optimized `.safetensors` poetry presets, or zero-shot WAV/FLAC refs),
     transcribes with GigaAM-v4 (`v4_rnnt`, or `faster-whisper` fallback), and checks Go/No-Go
     gates (WER, silence/cutoff, F0 gender flips, CPU RTF).

Important: Always encodes Russian text with Python `PokkaV5Frontend.encode("ru", ...,
allow_overrides=True)` + `tts.model.generate(ids, voice, ...)` when `--python-ru-frontend`
(default True) is enabled, so explicit `\\u0301` stress marks work identically even when
running on an unpatched PyPI `pokka-tts` Rust wheel.
"""

from __future__ import annotations

import argparse
import collections
import json
import re
import statistics
import sys
import time
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    import numpy as np

SCRIPT_DIR = Path(__file__).resolve().parent
TTS_TRAIN_DIR = SCRIPT_DIR.parent / "tts_train"
for _p in (SCRIPT_DIR, TTS_TRAIN_DIR):
    if str(_p) not in sys.path:
        sys.path.insert(0, str(_p))

from pokka_ru_data import MIMI_SAMPLE_RATE, normalize_ru_for_pokka, strip_stress_marks  # noqa: E402

PREVIEW_PROMPTS: list[dict[str, str]] = [
    {
        "id": "pushkin_lukomorye_stressed",
        "text": (
            "У лукомо́рья дуб зелёный;\n"
            "Злата́я цепь на ду́бе том:\n"
            "И днём и но́чью кот учёный\n"
            "Всё хо́дит по цепи́ круго́м."
        ),
    },
    {
        "id": "pushkin_winter_stressed",
        "text": (
            "Моро́з и со́лнце; день чуде́сный!\n"
            "Ещё ты дре́млешь, друг преле́стный —\n"
            "Пора́, краса́вица, просни́сь:\n"
            "Откро́й сомкну́ты не́гой взо́ры."
        ),
    },
    {
        "id": "homograph_zamok_stressed",
        "text": "Ста́рый за́мок стоя́л на холме́, а тяжёлый замо́к висе́л на воро́тах.",
    },
    {
        "id": "pushkin_winter_plain",
        "text": (
            "Мороз и солнце; день чудесный!\n"
            "Ещё ты дремлешь, друг прелестный —\n"
            "Пора, красавица, проснись:\n"
            "Открой сомкнуты негой взоры."
        ),
    },
]


def fold_for_wer(text: str) -> str:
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


def median_f0_hz(wav_24k: np.ndarray) -> float | None:
    import numpy as np
    from scipy.signal import resample_poly

    if wav_24k.size < 4096:
        return None
    w16 = resample_poly(wav_24k, 2, 3).astype(np.float32)
    frame_len = 640
    hop = 160
    if w16.size < frame_len:
        return None
    n_frames = 1 + (w16.size - frame_len) // hop
    frames = np.stack([w16[i * hop : i * hop + frame_len] for i in range(n_frames)], axis=0)
    rms = np.sqrt(np.mean(frames * frames, axis=1) + 1e-12)
    voiced_gate = max(1e-3, 0.2 * float(np.percentile(rms, 90)))
    min_lag = max(1, int(16000 / 400.0))
    max_lag = min(frame_len - 2, int(16000 / 60.0))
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
        vals.append(16000.0 / float(best_lag))
    return float(np.median(vals)) if len(vals) >= 4 else None


def is_gender_flip(gender: str, f0_hz: float | None) -> bool:
    if f0_hz is None:
        return False
    g = gender.lower()
    if g == "male" and f0_hz > 195.0:
        return True
    if g == "female" and f0_hz < 135.0:
        return True
    return False


def split_poem_chunks(text: str, max_chars: int = 220) -> list[str]:
    """Split multi-stanza Russian text at blank lines / line breaks cleanly without cutting lines."""
    norm = normalize_ru_for_pokka(text)
    if len(norm) <= max_chars:
        return [norm]
    chunks: list[str] = []
    cur: list[str] = []
    cur_len = 0
    for line in norm.split("\n"):
        line = line.strip()
        if not line:
            if cur:
                chunks.append("\n".join(cur))
                cur = []
                cur_len = 0
            continue
        add_len = len(line) + (1 if cur else 0)
        if cur and cur_len + add_len > max_chars:
            chunks.append("\n".join(cur))
            cur = [line]
            cur_len = len(line)
        else:
            cur.append(line)
            cur_len += add_len
    if cur:
        chunks.append("\n".join(cur))
    return chunks or [norm]


def synthesize_ru(
    tts,
    text: str,
    voice_lat: np.ndarray,
    *,
    temp: float = 0.25,
    seed: int = 470,
    pause_seconds: float = 0.22,
    use_python_ru_frontend: bool = True,
) -> tuple[np.ndarray, float]:
    """Synthesize Russian text via Pokka, returning `(wav_24k_f32, elapsed_s)`."""
    import numpy as np

    chunks = split_poem_chunks(text)
    pause = np.zeros(int(round(pause_seconds * MIMI_SAMPLE_RATE)), dtype=np.float32)

    t0 = time.perf_counter()
    parts: list[np.ndarray] = []
    for idx, ch in enumerate(chunks):
        ch_seed = seed + idx
        if use_python_ru_frontend:
            # Replace newlines with spaces so ByteLevel BPE treats line breaks as natural pauses
            # without emitting unexpected newline bytes; punctuation carries the prosodic pause.
            ch_in = re.sub(r"\s*\n\s*", " ", ch).strip()
            ids = tts.frontend.encode("ru", ch_in, allow_overrides=True)
            wav, _info = tts.model.generate(ids, voice_lat, temp=temp, seed=ch_seed)
        else:
            wav, _info = tts.generate(ch, lang="ru", voice=voice_lat, temp=temp, seed=ch_seed)
        arr = np.asarray(wav, dtype=np.float32).reshape(-1)
        if arr.size > 0:
            parts.append(arr)
            if idx + 1 < len(chunks) and pause.size > 0:
                parts.append(pause)
    dt = time.perf_counter() - t0
    if not parts:
        return np.zeros((0,), dtype=np.float32), dt
    return np.concatenate(parts, axis=0), dt


def load_voice_spec(tts, spec: str) -> tuple[str, str, np.ndarray]:
    """Parse a voice specification:
    - `ru` or `ru-f` (built-in preset name)
    - `name:gender:/path/to/preset.safetensors`
    - `name:gender:/path/to/ref.flac`
    - `/path/to/preset.safetensors`
    """
    import numpy as np
    import soundfile as sf
    from scipy.signal import resample_poly

    parts = spec.split(":", 2)
    if len(parts) == 3:
        label, gender, target = parts
    elif len(parts) == 2 and parts[0] in ("male", "female", "unknown"):
        gender, target = parts
        label = Path(target).stem
    else:
        target = spec
        label = Path(spec).stem
        if label in ("ru-f",) or "_f" in label.lower():
            gender = "female"
        elif label in ("ru",) or "_m" in label.lower():
            gender = "male"
        else:
            gender = "unknown"

    p = Path(target)
    if p.is_file() and p.suffix == ".safetensors":
        from safetensors.numpy import load_file

        data = load_file(str(p))
        key = "voice_latents" if "voice_latents" in data else next(iter(data.keys()))
        v = np.asarray(data[key], dtype=np.float32)
        return label, gender, v
    if p.is_file():
        wav, sr = sf.read(str(p), dtype="float32", always_2d=False)
        x = np.asarray(wav, dtype=np.float32)
        if x.ndim == 2:
            x = x.mean(axis=1)
        if int(sr) != MIMI_SAMPLE_RATE:
            import math

            g = math.gcd(int(sr), MIMI_SAMPLE_RATE)
            x = resample_poly(x, MIMI_SAMPLE_RATE // g, int(sr) // g).astype(np.float32)
        v = tts.encode_voice(x)
        return label, gender, np.asarray(v, dtype=np.float32)

    # Built-in preset name (e.g. "ru", "ru-f")
    v = tts.load_voice(target)
    return label, gender, np.asarray(v, dtype=np.float32)


def build_asr(backend: str, model_name: str):
    if backend == "gigaam":
        import gigaam

        model = gigaam.load_model(model_name)

        def _transcribe(wav_path: Path) -> str:
            return str(model.transcribe(str(wav_path)) or "").strip()

        return "gigaam", model_name, _transcribe

    from faster_whisper import WhisperModel

    dev = "cuda"
    ctype = "float16"
    try:
        import torch

        if not torch.cuda.is_available():
            dev, ctype = "cpu", "int8"
    except Exception:
        dev, ctype = "cpu", "int8"
    wmodel = WhisperModel(model_name, device=dev, compute_type=ctype)

    def _transcribe_w(wav_path: Path) -> str:
        segs, _ = wmodel.transcribe(str(wav_path), language="ru", beam_size=5, vad_filter=False)
        return " ".join(s.text.strip() for s in segs).strip()

    return "whisper", model_name, _transcribe_w


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Preview and benchmark Pokka Russian poetry bundles")
    ap.add_argument("--bundle-dir", type=str, required=True, help="Pokka bundle dir or HF repo 'bgub/pokka'")
    ap.add_argument("--variant", default="mini", help="HF variant when bundle-dir is a repo id (mini|pokka)")
    ap.add_argument("--backend", choices=["auto", "cpu", "cuda", "metal", "wgpu"], default="cpu")
    ap.add_argument(
        "--voice",
        action="append",
        default=None,
        help="Voice spec (repeatable): 'ru', 'ru-f', or 'label:gender:/path/to/preset.safetensors|.flac'",
    )
    ap.add_argument("--temp", type=float, default=0.25)
    ap.add_argument("--seed", type=int, default=470)
    ap.add_argument(
        "--python-ru-frontend",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Encode RU via Python PokkaV5Frontend(allow_overrides=True) so explicit \\u0301 works on stock wheels",
    )
    ap.add_argument("--preview", action="store_true", help="Synthesize 4 quick Russian poetry preview WAVs only")
    ap.add_argument(
        "--prompts",
        type=Path,
        default=TTS_TRAIN_DIR / "benchmarks" / "ru_poetry_prompts.jsonl",
    )
    ap.add_argument("--wav-dir", type=Path, required=True)
    ap.add_argument("--report-out", type=Path, default=None)
    ap.add_argument("--asr-backend", choices=["gigaam", "whisper"], default="gigaam")
    ap.add_argument("--asr-model", default="v4_rnnt")
    ap.add_argument("--wer-gate", type=float, default=0.05)
    ap.add_argument("--rtf-gate", type=float, default=0.15)
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> None:
    import numpy as np
    import soundfile as sf
    from pokka import PokkaTTS

    args = parse_args(argv)

    bundle_path = Path(args.bundle_dir)
    if bundle_path.is_dir():
        tts = PokkaTTS.from_pretrained(bundle_path, backend=args.backend)
    else:
        tts = PokkaTTS.from_pretrained(args.bundle_dir, variant=args.variant, backend=args.backend)
    print(f"[eval] Loaded Pokka from {args.bundle_dir} (backend={tts.backend})", flush=True)

    voice_specs = args.voice if args.voice else ["ru", "ru-f"]
    voices = [load_voice_spec(tts, vs) for vs in voice_specs]
    print(
        "[eval] Voices: " + ", ".join(f"{lbl}({g}, {v.shape[0]}f)" for lbl, g, v in voices),
        flush=True,
    )

    args.wav_dir.mkdir(parents=True, exist_ok=True)

    if args.preview:
        for lbl, _g, vlat in voices:
            for item in PREVIEW_PROMPTS:
                wav, dt = synthesize_ru(
                    tts,
                    item["text"],
                    vlat,
                    temp=args.temp,
                    seed=args.seed,
                    use_python_ru_frontend=args.python_ru_frontend,
                )
                dur = len(wav) / MIMI_SAMPLE_RATE
                rtf = dt / max(dur, 1e-6)
                out_wav = args.wav_dir / f"{lbl}_{item['id']}.wav"
                sf.write(str(out_wav), wav, MIMI_SAMPLE_RATE)
                print(
                    f"[preview] {out_wav.name:42s} dur={dur:5.2f}s rtf={rtf:.4f} ({1/max(rtf,1e-6):.1f}x RT)",
                    flush=True,
                )
        return

    prompts = [
        json.loads(line)
        for line in args.prompts.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    asr_backend, asr_model_name, transcribe_fn = build_asr(args.asr_backend, args.asr_model)
    print(f"[eval] ASR={asr_backend}:{asr_model_name} | prompts={len(prompts)} x voices={len(voices)}", flush=True)

    items_out: list[dict[str, Any]] = []
    by_cat: dict[str, dict[str, Any]] = collections.defaultdict(
        lambda: {"w_err": 0, "w_tot": 0, "c_err": 0, "c_tot": 0, "silent": 0, "flips": 0, "rtfs": [], "count": 0}
    )

    tot_w_err = 0
    tot_w_tot = 0
    silent_takes = 0
    male_flips = 0
    female_flips = 0
    all_rtfs: list[float] = []

    for lbl, gender, vlat in voices:
        for p in prompts:
            cat = str(p.get("category") or "general")
            pid = str(p["id"])
            text = str(p["text"])
            cat_dir = args.wav_dir / cat
            cat_dir.mkdir(parents=True, exist_ok=True)
            wav_path = cat_dir / f"{lbl}_{pid}.wav"

            wav, dt = synthesize_ru(
                tts,
                text,
                vlat,
                temp=args.temp,
                seed=args.seed,
                use_python_ru_frontend=args.python_ru_frontend,
            )
            dur_s = len(wav) / MIMI_SAMPLE_RATE
            rms = float(np.sqrt(np.mean(wav * wav))) if wav.size > 0 else 0.0
            silent = (dur_s < 0.25) or (rms < 0.005)
            rtf = dt / max(dur_s, 1e-6)
            sf.write(str(wav_path), wav, MIMI_SAMPLE_RATE)

            hyp = "" if silent else transcribe_fn(wav_path)
            ref_f = fold_for_wer(text)
            hyp_f = fold_for_wer(hyp)
            ref_w = ref_f.split()
            hyp_w = hyp_f.split()
            w_err = edit_distance(ref_w, hyp_w)
            w_tot = max(1, len(ref_w))
            c_err = edit_distance(ref_f, hyp_f)
            c_tot = max(1, len(ref_f))

            f0 = None if silent else median_f0_hz(wav)
            flip = is_gender_flip(gender, f0)

            tot_w_err += w_err
            tot_w_tot += w_tot
            if silent:
                silent_takes += 1
            if flip:
                if gender == "male":
                    male_flips += 1
                elif gender == "female":
                    female_flips += 1
            all_rtfs.append(rtf)

            c_stat = by_cat[cat]
            c_stat["w_err"] += w_err
            c_stat["w_tot"] += w_tot
            c_stat["c_err"] += c_err
            c_stat["c_tot"] += c_tot
            c_stat["silent"] += int(silent)
            c_stat["flips"] += int(flip)
            c_stat["rtfs"].append(rtf)
            c_stat["count"] += 1

            items_out.append(
                {
                    "voice": lbl,
                    "gender": gender,
                    "prompt_id": pid,
                    "category": cat,
                    "text": text,
                    "hyp": hyp,
                    "dur_s": round(dur_s, 2),
                    "rtf": round(rtf, 4),
                    "silent": silent,
                    "w_err": w_err,
                    "w_tot": w_tot,
                    "c_err": c_err,
                    "c_tot": c_tot,
                    "f0_hz": round(f0, 1) if f0 is not None else None,
                    "gender_flip": flip,
                    "wav_path": str(wav_path),
                }
            )

    overall_wer = tot_w_err / max(1, tot_w_tot)
    median_rtf = statistics.median(all_rtfs) if all_rtfs else 0.0
    gates = {
        "wer_ok": overall_wer <= args.wer_gate,
        "silent_ok": silent_takes == 0,
        "gender_flips_ok": (male_flips + female_flips) == 0,
        "rtf_ok": median_rtf <= args.rtf_gate,
    }
    report = {
        "bundle_dir": str(args.bundle_dir),
        "backend": tts.backend,
        "python_ru_frontend": args.python_ru_frontend,
        "asr_backend": asr_backend,
        "asr_model": asr_model_name,
        "n_voices": len(voices),
        "n_prompts": len(prompts),
        "n_takes": len(items_out),
        "overall_wer": round(overall_wer, 4),
        "median_rtf": round(median_rtf, 4),
        "silent_takes": silent_takes,
        "male_flips": male_flips,
        "female_flips": female_flips,
        "gates": gates,
        "all_gates_passed": all(gates.values()),
        "by_category": {
            cat: {
                "count": st["count"],
                "wer": round(st["w_err"] / max(1, st["w_tot"]), 4),
                "cer": round(st["c_err"] / max(1, st["c_tot"]), 4),
                "silent": st["silent"],
                "gender_flips": st["flips"],
                "median_rtf": round(statistics.median(st["rtfs"]), 4) if st["rtfs"] else 0.0,
            }
            for cat, st in sorted(by_cat.items())
        },
        "items": items_out,
    }

    summary = {k: v for k, v in report.items() if k != "items"}
    print(json.dumps(summary, ensure_ascii=False, indent=2), flush=True)

    if args.report_out is not None:
        args.report_out.parent.mkdir(parents=True, exist_ok=True)
        args.report_out.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"[eval] Saved full report -> {args.report_out}", flush=True)


if __name__ == "__main__":
    main()
