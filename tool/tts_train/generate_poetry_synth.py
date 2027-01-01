#!/usr/bin/env python3
"""Generate verified synthetic Russian poetry stanzas & short hints via Qwen3-TTS (Apache-2.0).

Uses `Qwen/Qwen3-TTS-12Hz-1.7B-Base` to clone the 3 studio actors from `refs_dialogs.jsonl`
(`Masha`, `Dima`, `Sveta`) on:
  - 2–4 line Russian poetry stanzas (preserving rhythmic line-break pauses)
  - 1–3 word recitation hints (so the model never fades out or flips pitch on short cues)

Every generated clip is gated by `faster-whisper` (default `large-v3-turbo`) WER verification
and clipping/silence checks before writing `synth_poetry.jsonl`.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import random
import re
import sqlite3
import sys
from pathlib import Path

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly
from tqdm import tqdm

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from ru_text import chunk_poem_for_tts, clean_ru_typography, get_runorm, normalize_ru_text, strip_stress_marks

TARGET_SR = 24000
RUACCENT_V2_MODELS = ("small", "medium", "large", "cascade")

# Built-in fallback public-domain stanzas & short hints for smoke tests when --poems-source is omitted.
FALLBACK_POEMS = [
    "Мороз и солнце; день чудесный!\nЕщё ты дремлешь, друг прелестный —\nПора, красавица, проснись:\nОткрой сомкнуты негой взоры",
    "Белеет парус одинокой\nВ тумане моря голубом!..\nЧто ищет он в стране далёкой?\nЧто кинул он в краю родном?..",
    "Умом Россию не понять,\nАршином общим не измерить:\nУ ней особенная стать —\nВ Россию можно только верить.",
    "Ночь, улица, фонарь, аптека,\nБессмысленный и тусклый свет.\nЖиви ещё хоть четверть века —\nВсё будет так. Исхода нет.",
    "Белая берёза\nПод моим окном\nПринакрылась снегом,\nТочно серебром.",
    "Я помню чудное мгновенье:\nПередо мной явилась ты,\nКак мимолётное виденье,\nКак гений чистой красоты.",
    "Я к вам пришёл с приветом,\nРассказать, что солнце встало,\nЧто оно горячим светом\nПо листам затрепетало;",
    "Люблю грозу в начале мая,\nКогда весенний, первый гром,\nКак бы резвяся и играя,\nГрохочет в небе голубом.",
]

FALLBACK_SHORT_HINTS = [
    "Мороз и солнце",
    "Ещё ты дремлешь",
    "Белеет парус",
    "Умом Россию",
    "Ночь, улица",
    "Белая берёза",
    "Я помню",
    "Люблю грозу",
    "Точно серебром",
    "Исхода нет",
    "Дальше.",
    "Повтори.",
    "Начни сначала.",
    "Хорошо.",
    "Верно!",
]


def fold_for_wer(text: str) -> list[str]:
    t = strip_stress_marks(text).lower().replace("ё", "е")
    t = re.sub(r"[^а-яa-z0-9]+", " ", t)
    return t.split()


def word_error_rate(ref: str, hyp: str) -> float:
    r = fold_for_wer(ref)
    h = fold_for_wer(hyp)
    if not r:
        return 0.0 if not h else 1.0
    prev = list(range(len(h) + 1))
    for i, rw in enumerate(r, 1):
        cur = [i] + [0] * len(h)
        for j, hw in enumerate(h, 1):
            cost = 0 if rw == hw else 1
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        prev = cur
    return prev[-1] / len(r)


def resample_24k(arr: np.ndarray, sr: int) -> np.ndarray:
    if arr.ndim > 1:
        arr = arr.mean(axis=1)
    arr = np.asarray(arr, dtype=np.float32)
    if sr != TARGET_SR and arr.size:
        g = math.gcd(int(sr), TARGET_SR)
        arr = resample_poly(arr, TARGET_SR // g, int(sr) // g).astype(np.float32)
    peak = float(np.max(np.abs(arr))) if arr.size else 0.0
    if peak > 0.891:
        arr = arr * (0.891 / peak)
    return arr


def load_poems_texts(poems_source: Path | None) -> list[str]:
    """Load Russian poem texts from `.poetree/ru` dir, Mneme SQLite `.db`, or `.txt`/`.jsonl`."""
    if poems_source is None or not poems_source.exists():
        print("[synth] Using built-in fallback public-domain poems (pass --poems-source for full corpus).", flush=True)
        return list(FALLBACK_POEMS)

    poems: list[str] = []
    if poems_source.is_dir():
        for jp in sorted(poems_source.rglob("*.json")):
            try:
                data = json.loads(jp.read_text(encoding="utf-8"))
            except Exception:
                continue
            body = data.get("body")
            if isinstance(body, list):
                lines = [str(ln.get("text", "") if isinstance(ln, dict) else ln).strip() for ln in body]
                txt = "\n".join(ln for ln in lines if ln)
                if txt:
                    poems.append(txt)
            elif isinstance(body, str) and body.strip():
                poems.append(body.strip())
    elif poems_source.suffix.lower() in (".db", ".sqlite", ".sqlite3"):
        conn = sqlite3.connect(str(poems_source))
        try:
            cur = conn.execute("SELECT text FROM poems WHERE language = 'ru' AND text IS NOT NULL")
            for (txt,) in cur:
                if isinstance(txt, str) and txt.strip():
                    poems.append(txt.strip())
        finally:
            conn.close()
    elif poems_source.suffix.lower() == ".jsonl":
        for line in poems_source.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            obj = json.loads(line)
            txt = str(obj.get("text") or obj.get("body") or "").strip()
            if txt:
                poems.append(txt)
    else:
        raw = poems_source.read_text(encoding="utf-8")
        poems = [blk.strip() for blk in re.split(r"\n{3,}", raw) if blk.strip()]

    return poems or list(FALLBACK_POEMS)


def build_prompt_pool(
    poems: list[str],
    max_stanzas: int,
    max_short_hints: int,
    seed: int = 42,
) -> list[tuple[str, str]]:
    """Return list of `(category, raw_text)` pairs (`stanza` and `short_hint`)."""
    rng = random.Random(seed)
    stanzas: list[str] = []
    short_hints: list[str] = list(FALLBACK_SHORT_HINTS)

    for poem in poems:
        for ch in chunk_poem_for_tts(poem, max_lines=4, max_words=28):
            stanzas.append(ch["text_display"])
            # Harvest clean 1-3 word recitation cues from line starts.
            for line in ch["text_display"].splitlines():
                words = line.strip().split()
                if 1 <= len(words) <= 3:
                    short_hints.append(" ".join(words))
                elif len(words) >= 4:
                    k = rng.randint(1, 3)
                    short_hints.append(" ".join(words[:k]))

    # Deduplicate while preserving variety.
    stanzas = list(dict.fromkeys(stanzas))
    short_hints = list(dict.fromkeys(short_hints))
    rng.shuffle(stanzas)
    rng.shuffle(short_hints)

    items: list[tuple[str, str]] = [("stanza", t) for t in stanzas[:max_stanzas]]
    items.extend(("short_hint", t) for t in short_hints[:max_short_hints])
    rng.shuffle(items)
    return items


def main() -> None:
    ap = argparse.ArgumentParser(description="Generate verified synthetic Russian poetry via Qwen3-TTS (Apache-2.0).")
    ap.add_argument("--refs", required=True, help="JSONL of reference clips (e.g. refs_dialogs.jsonl)")
    ap.add_argument("--out-dir", required=True, help="Output directory for synth WAVs & synth_poetry.jsonl")
    ap.add_argument("--poems-source", default=None, help="Path to .poetree/ru dir, Mneme .db, or .txt/.jsonl")
    ap.add_argument("--teacher-model", default="Qwen/Qwen3-TTS-12Hz-1.7B-Base")
    ap.add_argument("--max-stanzas", type=int, default=4000)
    ap.add_argument("--max-short-hints", type=int, default=2000)
    ap.add_argument("--runorm-model", default="base", choices=["base", "lite", "rules", "none"], help="RUNorm model for contextual Russian normalization")
    ap.add_argument("--ruaccent-model", default="cascade", help="RUAccent model: v2 tiers (small|medium|cascade|large) or legacy 1.x name")
    ap.add_argument("--ruaccent-threads", type=int, default=min(4, os.cpu_count() or 1))
    ap.add_argument("--skip-ruaccent", action="store_true")
    ap.add_argument("--asr-backend", default="faster-whisper", choices=["faster-whisper", "none"])
    ap.add_argument("--whisper-model", default="large-v3-turbo")
    ap.add_argument("--max-wer", type=float, default=0.0, help="Strict WER ceiling (0.0 = exact match required)")
    ap.add_argument("--audio-format", default="flac", choices=["flac", "wav"])
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()

    out_dir = Path(args.out_dir).resolve()
    audio_dir = out_dir / "audio"
    audio_dir.mkdir(parents=True, exist_ok=True)
    refs = [json.loads(ln) for ln in Path(args.refs).read_text(encoding="utf-8").splitlines() if ln.strip()]
    if not refs:
        raise RuntimeError(f"No reference voices found in {args.refs}")

    poems = load_poems_texts(Path(args.poems_source) if args.poems_source else None)
    prompts = build_prompt_pool(poems, args.max_stanzas, args.max_short_hints, seed=args.seed)
    print(f"[synth] Built prompt pool: {len(prompts)} items across {len(refs)} studio voices", flush=True)

    runorm = get_runorm(args.runorm_model)
    accentizer = None
    accentizer_is_v2 = args.ruaccent_model in RUACCENT_V2_MODELS
    if not args.skip_ruaccent:
        from ruaccent import RUAccent

        hf_home = os.environ.get("HF_HOME")
        ruaccent_workdir = (Path(hf_home) / "ruaccent") if hf_home else (out_dir / "ruaccent_cache")
        ruaccent_workdir.mkdir(parents=True, exist_ok=True)
        accentizer = RUAccent()
        if accentizer_is_v2:
            accentizer.load(
                model=args.ruaccent_model,
                use_dictionary=True,
                threads=args.ruaccent_threads,
                workdir=str(ruaccent_workdir),
            )
        else:
            accentizer.load(
                omograph_model_size=args.ruaccent_model,
                use_dictionary=True,
                device="auto",
                workdir=str(ruaccent_workdir),
            )

    import torch
    from qwen_tts import Qwen3TTSModel

    print(f"[synth] Loading teacher {args.teacher_model} ...", flush=True)
    tts = Qwen3TTSModel.from_pretrained(
        args.teacher_model,
        device_map="cuda:0" if torch.cuda.is_available() else "cpu",
        dtype=torch.bfloat16 if torch.cuda.is_available() else torch.float32,
    )

    asr = None
    if args.asr_backend == "faster-whisper":
        from faster_whisper import WhisperModel

        asr = WhisperModel(
            args.whisper_model,
            device="cuda" if torch.cuda.is_available() else "cpu",
            compute_type="float16" if torch.cuda.is_available() else "int8",
        )

    rng = random.Random(args.seed)
    manifest_path = out_dir / "synth_poetry.jsonl"
    kept = 0
    dropped = 0

    with manifest_path.open("w", encoding="utf-8") as out_fh:
        for idx, (category, raw_text) in enumerate(tqdm(prompts, desc="synth")):
            ref = refs[idx % len(refs)]
            nl_pause = ", " if category == "stanza" else " "
            # Canonical order: clean typography -> RUNorm -> RUAccent -> finalize \u0301
            cleaned = clean_ru_typography(raw_text, newline_pause=nl_pause)
            if runorm is not None and cleaned:
                cleaned = str(runorm.norm(cleaned))
            text_for_tts = normalize_ru_text(cleaned, keep_stress=False, newline_pause=nl_pause, use_runorm=False)
            if not text_for_tts:
                dropped += 1
                continue

            train_text = cleaned
            if accentizer is not None:
                if accentizer_is_v2:
                    train_text = accentizer.process_all(train_text)
                else:
                    train_text = accentizer.process_yo(train_text)
                    train_text = accentizer.process_all(train_text)
            train_text = normalize_ru_text(
                train_text,
                keep_stress=True,
                newline_pause=nl_pause,
                use_runorm=False,
            )
            if not train_text:
                dropped += 1
                continue

            try:
                wavs, sr = tts.generate_voice_clone(
                    text=text_for_tts,
                    language="Russian",
                    ref_audio=ref["audio_path"],
                    ref_text=strip_stress_marks(ref["text"]),
                )
            except Exception as exc:
                print(f"[synth] WARN idx={idx}: {exc}", flush=True)
                dropped += 1
                continue

            wav = resample_24k(np.asarray(wavs[0], dtype=np.float32), int(sr))
            dur = wav.size / TARGET_SR
            if dur < 0.6 or dur > 14.5 or float(np.max(np.abs(wav))) < 0.02:
                dropped += 1
                continue

            # Optional ASR gate to discard hallucinations or mispronunciations.
            if asr is not None:
                w16 = resample_poly(wav, 2, 3).astype(np.float32)  # 24 kHz -> 16 kHz
                segments, _ = asr.transcribe(w16, language="ru", beam_size=1, vad_filter=False)
                hyp = " ".join(seg.text for seg in segments).strip()
                wer = word_error_rate(train_text, hyp)
                if wer > args.max_wer:
                    dropped += 1
                    continue

            utt_id = f"synth_{category}_{ref['speaker_id']}_{idx:06d}"
            wav_path = audio_dir / f"{utt_id}.{args.audio_format}"
            sf.write(str(wav_path), wav, TARGET_SR, subtype="PCM_16", format=args.audio_format.upper())

            rec = {
                "id": utt_id,
                "audio_path": str(wav_path.resolve()),
                "text": train_text,
                "speaker_id": ref["speaker_id"],
                "gender": ref["gender"],
                "source": f"synth_{category}",
                "snr_proxy_db": 35.0,
            }
            out_fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
            kept += 1

    print(f"[DONE] synth_poetry.jsonl: kept={kept}, dropped={dropped}, out={manifest_path}", flush=True)


if __name__ == "__main__":
    main()
