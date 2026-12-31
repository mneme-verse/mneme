#!/usr/bin/env python3
"""Builds a large multi-layer RU/EN speech corpus for boosting calibration.

Outputs 16 kHz mono PCM16 WAVs + `manifest.jsonl` + `manifest_summary.json`
under `--out-dir` (never committed to git).

Layer 1 — Real Human Speech (~260-300 clips/lang, 25+ speakers/lang):
  - EN: LibriSpeech (aligned LibriVox validation clean/other) + FLEURS EN
  - RU: RuLibriSpeech (LibriVox RU validation/test) + FLEURS RU + Golos crowd
  - Every clip receives automated perturbed-reference variants
    (substitution_phonetic, preposition_mutate, substitution_random).

Layer 2 — Real Mneme Poems + Local Open-Weight Multi-TTS (~260-300 clips/lang):
  - Samples stanzas from published Mneme release shards (`data-v1.0+17`),
    prioritizing rare words, proper nouns, and 1-char prepositions.
  - RU voices: Piper ONNX (5 voices) + Silero TTS v4_ru (5 voices).
  - EN voices: Piper ONNX (4 voices) + Kokoro-82M ONNX (5 voices).
  - Emits clean + controlled error readings with seeded acoustic augmentations.

Splits (`train` 60% / `val` 20% / `test` 20%) are strictly group-disjoint
(speaker-disjoint for Layer 1, poem-disjoint for Layer 2).
"""

from __future__ import annotations

import argparse
import io
import json
import math
import os
import random
import re
import sqlite3
import subprocess
import sys
import tempfile
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import perturbations as pert  # noqa: E402

SAMPLE_RATE = 16000
CORPUS_RELEASE_TAG = "data-v1.0+17"
CORPUS_RELEASE_BASE = f"https://github.com/mneme-verse/mneme/releases/download/{CORPUS_RELEASE_TAG}"

REQUIRED_MANIFEST_FIELDS = (
    "clip_id",
    "language",
    "layer",
    "source",
    "group_id",
    "split",
    "wav_path",
    "duration_s",
    "reference_text",
    "error_type",
    "perturbations",
)

# Language registry (extensible to FR and future languages).
LANG_CONFIG: Dict[str, Dict[str, Any]] = {
    "en": {
        "fleurs_code": "en_us",
        "piper_voices": [
            "en/en_US/lessac/medium/en_US-lessac-medium.onnx",
            "en/en_US/amy/medium/en_US-amy-medium.onnx",
            "en/en_GB/alan/medium/en_GB-alan-medium.onnx",
            "en/en_GB/alba/medium/en_GB-alba-medium.onnx",
        ],
        "kokoro_voices": ["af_heart", "af_bella", "am_michael", "bf_emma", "bm_george"],
        "silero_ru": False,
        "char_re": re.compile(r"[A-Za-z]"),
    },
    "ru": {
        "fleurs_code": "ru_ru",
        "piper_voices": [
            "ru/ru_RU/irina/medium/ru_RU-irina-medium.onnx",
            "ru/ru_RU/denis/medium/ru_RU-denis-medium.onnx",
            "ru/ru_RU/dmitri/medium/ru_RU-dmitri-medium.onnx",
            "ru/ru_RU/natasha/medium/ru_RU-natasha-medium.onnx",
            "ru/ru_RU/ruslan/medium/ru_RU-ruslan-medium.onnx",
        ],
        "kokoro_voices": [],
        "silero_ru": True,
        "char_re": re.compile(r"[А-Яа-яЁё]"),
    },
}


def validate_manifest_record(rec: Dict[str, Any]) -> None:
    missing = [k for k in REQUIRED_MANIFEST_FIELDS if k not in rec]
    if missing:
        raise ValueError(f"Manifest record missing fields: {missing}")
    if rec["split"] not in ("train", "val", "test"):
        raise ValueError(f"Invalid split: {rec['split']}")
    if rec["layer"] not in ("human", "tts"):
        raise ValueError(f"Invalid layer: {rec['layer']}")
    if not isinstance(rec["perturbations"], list):
        raise ValueError("perturbations must be a list")


def assign_disjoint_splits(
    group_ids: Sequence[str],
    seed: int = 20261229,
    train_ratio: float = 0.6,
    val_ratio: float = 0.2,
) -> Dict[str, str]:
    unique = sorted(set(group_ids))
    rng = random.Random(seed)
    rng.shuffle(unique)
    n = len(unique)
    n_train = max(1, int(round(n * train_ratio)))
    n_val = max(1, int(round(n * val_ratio)))
    if n >= 3 and n_train + n_val >= n:
        n_train = max(1, n - 2)
        n_val = 1
    out: Dict[str, str] = {}
    for i, gid in enumerate(unique):
        if i < n_train:
            out[gid] = "train"
        elif i < n_train + n_val:
            out[gid] = "val"
        else:
            out[gid] = "test"
    return out


# ---------------------------------------------------------------------------
# Audio helpers
# ---------------------------------------------------------------------------
def to_mono_16k(samples: np.ndarray, sr: int) -> np.ndarray:
    import numpy as np
    from scipy import signal
    arr = np.asarray(samples, dtype=np.float32)
    if arr.ndim == 2:
        arr = arr.mean(axis=1)
    arr = np.nan_to_num(arr, nan=0.0, posinf=0.0, neginf=0.0)
    if sr != SAMPLE_RATE and len(arr) > 0:
        g = math.gcd(SAMPLE_RATE, sr)
        arr = signal.resample_poly(arr, SAMPLE_RATE // g, sr // g).astype(np.float32)
    peak = float(np.max(np.abs(arr))) if len(arr) else 0.0
    if peak > 0.98:
        arr = arr * (0.95 / peak)
    return arr


def decode_audio_bytes(data: bytes) -> Tuple[np.ndarray, int]:
    import soundfile as sf
    try:
        arr, sr = sf.read(io.BytesIO(data), dtype="float32", always_2d=False)
        return arr, int(sr)
    except Exception:
        with tempfile.NamedTemporaryFile(suffix=".audio", delete=False) as tf_in:
            tf_in.write(data)
            in_path = tf_in.name
        out_path = in_path + ".wav"
        try:
            subprocess.check_call(
                ["ffmpeg", "-y", "-i", in_path, "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "wav", out_path],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            arr, sr = sf.read(out_path, dtype="float32", always_2d=False)
            return arr, int(sr)
        finally:
            for p in (in_path, out_path):
                if os.path.exists(p):
                    os.unlink(p)


def write_wav_pcm16(path: Path, samples: np.ndarray) -> float:
    import numpy as np
    import soundfile as sf
    path.parent.mkdir(parents=True, exist_ok=True)
    clipped = np.clip(samples, -1.0, 1.0)
    sf.write(str(path), clipped, SAMPLE_RATE, subtype="PCM_16")
    return float(len(clipped)) / float(SAMPLE_RATE)


def apply_augmentation(samples: np.ndarray, rng: random.Random) -> Tuple[np.ndarray, str]:
    import numpy as np
    import soundfile as sf
    from scipy import signal
    roll = rng.random()
    if roll < 0.40:
        return samples, "clean"
    if roll < 0.60:
        # Synthetic exponentially-decaying room impulse response (reverb).
        rt60 = rng.uniform(0.18, 0.45)
        n_ir = int(SAMPLE_RATE * rt60)
        t = np.arange(n_ir, dtype=np.float32) / SAMPLE_RATE
        ir = np.random.default_rng(rng.randint(0, 2**31 - 1)).standard_normal(n_ir).astype(np.float32)
        ir *= np.exp(-6.9 * t / rt60)
        ir[0] = 1.0
        wet = rng.uniform(0.12, 0.28)
        conv = signal.fftconvolve(samples, ir, mode="full")[: len(samples)].astype(np.float32)
        conv_rms = float(np.sqrt(np.mean(conv * conv) + 1e-12))
        dry_rms = float(np.sqrt(np.mean(samples * samples) + 1e-12))
        if conv_rms > 0:
            conv *= dry_rms / conv_rms
        out = (1.0 - wet) * samples + wet * conv
        return to_mono_16k(out, SAMPLE_RATE), f"reverb_{rt60:.2f}s"
    if roll < 0.80:
        # Additive pink-ish room noise at SNR 12-20 dB.
        snr_db = rng.uniform(12.0, 20.0)
        nrng = np.random.default_rng(rng.randint(0, 2**31 - 1))
        white = nrng.standard_normal(len(samples)).astype(np.float32)
        b, a = signal.butter(2, 1200.0 / (SAMPLE_RATE / 2.0), btype="low")
        pink = signal.lfilter(b, a, white).astype(np.float32)
        sig_rms = float(np.sqrt(np.mean(samples * samples) + 1e-12))
        noi_rms = float(np.sqrt(np.mean(pink * pink) + 1e-12))
        scale = sig_rms / (noi_rms * (10.0 ** (snr_db / 20.0)) + 1e-12)
        out = samples + pink * scale
        return to_mono_16k(out, SAMPLE_RATE), f"noise_{snr_db:.1f}dB"
    if roll < 0.90:
        # Mobile microphone bandpass EQ (300-3800 Hz).
        sos = signal.butter(4, [300.0, 3800.0], btype="bandpass", fs=SAMPLE_RATE, output="sos")
        out = signal.sosfilt(sos, samples).astype(np.float32)
        return to_mono_16k(out, SAMPLE_RATE), "mic_eq"
    # Tempo perturbation via ffmpeg atempo (0.88x - 1.15x).
    tempo = rng.uniform(0.88, 1.15)
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tf_in:
        in_path = tf_in.name
    out_path = in_path + ".out.wav"
    try:
        sf.write(in_path, np.clip(samples, -1.0, 1.0), SAMPLE_RATE, subtype="PCM_16")
        subprocess.check_call(
            ["ffmpeg", "-y", "-i", in_path, "-filter:a", f"atempo={tempo:.3f}", "-ar", str(SAMPLE_RATE), "-ac", "1", out_path],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        out, sr = sf.read(out_path, dtype="float32", always_2d=False)
        return to_mono_16k(out, int(sr)), f"tempo_{tempo:.2f}x"
    except Exception:
        return samples, "clean"
    finally:
        for p in (in_path, out_path):
            if os.path.exists(p):
                os.unlink(p)


# ---------------------------------------------------------------------------
# Download helpers
# ---------------------------------------------------------------------------
def download_file(url: str, dst: Path) -> Path:
    import requests
    if dst.exists() and dst.stat().st_size > 0:
        return dst
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_suffix(dst.suffix + ".tmp")
    with requests.get(url, stream=True, timeout=180, headers={"User-Agent": "mneme-boosting-bench"}) as r:
        r.raise_for_status()
        with tmp.open("wb") as f:
            for chunk in r.iter_content(chunk_size=1024 * 1024):
                if chunk:
                    f.write(chunk)
    tmp.replace(dst)
    return dst


def clean_text(text: str) -> str:
    text = re.sub(r"\s+", " ", text or "").strip()
    return text


def iter_parquet_rows(parquet_path: Path, columns: Sequence[str]) -> Iterable[Dict[str, Any]]:
    import pyarrow.parquet as pq

    pf = pq.ParquetFile(parquet_path)
    avail = set(pf.schema_arrow.names)
    cols = [c for c in columns if c in avail]
    for batch in pf.iter_batches(batch_size=128, columns=cols):
        yield from batch.to_pylist()


def _extract_audio(audio_obj: Any) -> Tuple[np.ndarray, int]:
    import soundfile as sf
    if isinstance(audio_obj, dict):
        if audio_obj.get("bytes"):
            return decode_audio_bytes(audio_obj["bytes"])
        if audio_obj.get("path") and os.path.exists(audio_obj["path"]):
            return sf.read(audio_obj["path"], dtype="float32", always_2d=False)
    raise ValueError("Unsupported parquet audio payload")


# ---------------------------------------------------------------------------
# Layer 1: Real Human Speech
# ---------------------------------------------------------------------------
def collect_human_en(cache_dir: Path, target: int, rng: random.Random) -> List[Dict[str, Any]]:
    import requests
    sources = [
        ("librispeech_clean", "https://huggingface.co/datasets/openslr/librispeech_asr/resolve/main/all/validation.clean/0000.parquet"),
        ("librispeech_other", "https://huggingface.co/datasets/openslr/librispeech_asr/resolve/main/all/validation.other/0000.parquet"),
        ("fleurs_en", "https://huggingface.co/api/datasets/google/fleurs/parquet/en_us/test/0.parquet"),
        ("fleurs_en_val", "https://huggingface.co/api/datasets/google/fleurs/parquet/en_us/validation/0.parquet"),
    ]
    candidates: List[Dict[str, Any]] = []
    # Resolve fleurs direct parquet URLs via HF parquet API.
    resolved_sources: List[Tuple[str, str]] = []
    for name, url in sources:
        if "huggingface.co/api/datasets/google/fleurs/parquet" in url:
            try:
                api_url = "https://huggingface.co/api/datasets/google/fleurs/parquet/en_us"
                data = requests.get(api_url, timeout=30).json()
                split_key = "test" if name == "fleurs_en" else "validation"
                for u in data.get(split_key, []):
                    resolved_sources.append((name, u))
            except Exception as e:
                print(f"WARN: skipping {name}: {e}", file=sys.stderr)
        else:
            resolved_sources.append((name, url))

    for src_idx, (src_name, url) in enumerate(resolved_sources):
        fname = f"{src_name}_{src_idx}.parquet"
        try:
            pq_path = download_file(url, cache_dir / "parquet" / fname)
        except Exception as e:
            print(f"WARN: failed {src_name} ({url}): {e}", file=sys.stderr)
            continue
        is_fleurs = src_name.startswith("fleurs")
        cols = ["audio", "raw_transcription", "transcription", "text", "speaker_id", "id", "gender"]
        rows_by_spk: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
        for row in iter_parquet_rows(pq_path, cols):
            txt = clean_text(row.get("raw_transcription") or row.get("transcription") or row.get("text") or "")
            if is_fleurs:
                # FLEURS has no speaker_id; group loosely by id bucket or gender+id prefix.
                spk = f"fleurs_en_{row.get('id', rng.randint(0, 99999))}"
            else:
                spk = f"ls_{row.get('speaker_id', 'unk')}"
            words = pert.tokenize_with_spans(txt)
            if len(words) < 6 or len(words) > 65:
                continue
            if not LANG_CONFIG["en"]["char_re"].search(txt):
                continue
            # LibriSpeech transcripts are ALL CAPS; title/lower for realistic matching.
            if not is_fleurs and txt.isupper():
                txt = txt.capitalize()
            rows_by_spk[spk].append({"source": src_name, "group_id": spk, "text": txt, "audio": row.get("audio")})

        # Balanced speaker sampling (cap per speaker so we get many speakers).
        per_spk_cap = 4 if not is_fleurs else 1
        spk_list = sorted(rows_by_spk.keys())
        rng.shuffle(spk_list)
        bucket_quota = int(target * 0.40) if "clean" in src_name else (int(target * 0.35) if "other" in src_name else int(target * 0.25))
        picked = 0
        for spk in spk_list:
            items = rows_by_spk[spk]
            rng.shuffle(items)
            for item in items[:per_spk_cap]:
                candidates.append(item)
                picked += 1
                if picked >= bucket_quota + 30:
                    break
            if picked >= bucket_quota + 30:
                break
        print(f"  [en] collected {picked} raw candidates from {src_name} ({len(spk_list)} speakers)")
    return candidates


def collect_human_ru(cache_dir: Path, target: int, rng: random.Random) -> List[Dict[str, Any]]:
    import requests
    hf_datasets = [
        ("rulibrispeech", "bond005/rulibrispeech", ("validation", "test"), 6, int(target * 0.60)),
        ("golos_crowd", "bond005/sberdevices_golos_10h_crowd", ("validation",), 1, int(target * 0.25)),
    ]
    candidates: List[Dict[str, Any]] = []
    for src_name, repo, splits, per_spk_cap, quota in hf_datasets:
        try:
            meta = requests.get(f"https://huggingface.co/api/datasets/{repo}", timeout=30).json()
            files = [s["rfilename"] for s in meta.get("siblings", [])]
            parquets = [f for f in files if f.endswith(".parquet") and any(sp in f for sp in splits)]
        except Exception as e:
            print(f"WARN: failed metadata for {repo}: {e}", file=sys.stderr)
            continue
        rows_by_spk: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
        for rf in parquets[:2]:
            url = f"https://huggingface.co/datasets/{repo}/resolve/main/{rf}"
            try:
                pq_path = download_file(url, cache_dir / "parquet" / f"{src_name}_{Path(rf).name}")
            except Exception as e:
                print(f"WARN: failed {url}: {e}", file=sys.stderr)
                continue
            cols = ["audio", "transcription", "text", "speaker_id", "id", "path"]
            for idx, row in enumerate(iter_parquet_rows(pq_path, cols)):
                txt = clean_text(row.get("transcription") or row.get("text") or "")
                words = pert.tokenize_with_spans(txt)
                if len(words) < 5 or len(words) > 65:
                    continue
                if not LANG_CONFIG["ru"]["char_re"].search(txt):
                    continue
                raw_spk = row.get("speaker_id")
                if raw_spk is None and src_name == "rulibrispeech":
                    audio_p = ""
                    if isinstance(row.get("audio"), dict):
                        audio_p = str(row["audio"].get("path") or "")
                    stem = Path(audio_p).stem if audio_p else ""
                    if "_" in stem:
                        raw_spk = "_".join(stem.split("_")[:-1])
                    elif stem:
                        raw_spk = stem
                spk = f"{src_name}_{raw_spk if raw_spk is not None else row.get('id', idx)}"
                rows_by_spk[spk].append({"source": src_name, "group_id": spk, "text": txt, "audio": row.get("audio")})

        spk_list = sorted(rows_by_spk.keys())
        rng.shuffle(spk_list)
        picked = 0
        for spk in spk_list:
            items = rows_by_spk[spk]
            rng.shuffle(items)
            for item in items[:per_spk_cap]:
                candidates.append(item)
                picked += 1
                if picked >= quota + 40:
                    break
            if picked >= quota + 40:
                break
        print(f"  [ru] collected {picked} raw candidates from {src_name} ({len(spk_list)} speakers)")

    # FLEURS RU
    try:
        data = requests.get("https://huggingface.co/api/datasets/google/fleurs/parquet/ru_ru", timeout=30).json()
        f_urls = data.get("test", [])[:1] + data.get("validation", [])[:1]
        picked = 0
        for i, u in enumerate(f_urls):
            pq_path = download_file(u, cache_dir / "parquet" / f"fleurs_ru_{i}.parquet")
            for idx, row in enumerate(iter_parquet_rows(pq_path, ["audio", "raw_transcription", "transcription", "id"])):
                txt = clean_text(row.get("raw_transcription") or row.get("transcription") or "")
                words = pert.tokenize_with_spans(txt)
                if len(words) < 5 or len(words) > 65:
                    continue
                if not LANG_CONFIG["ru"]["char_re"].search(txt):
                    continue
                spk = f"fleurs_ru_{row.get('id', f'{i}_{idx}')}"
                candidates.append({"source": "fleurs_ru", "group_id": spk, "text": txt, "audio": row.get("audio")})
                picked += 1
                if picked >= int(target * 0.35) + 20:
                    break
            if picked >= int(target * 0.35) + 20:
                break
        print(f"  [ru] collected {picked} raw candidates from fleurs_ru")
    except Exception as e:
        print(f"WARN: failed fleurs_ru: {e}", file=sys.stderr)
    return candidates


def finalize_human_layer(
    lang: str,
    candidates: List[Dict[str, Any]],
    wav_dir: Path,
    target: int,
    rng: random.Random,
) -> List[Dict[str, Any]]:
    rng.shuffle(candidates)
    accepted: List[Dict[str, Any]] = []
    seen_texts = set()
    for item in candidates:
        if len(accepted) >= target:
            break
        key = pert.normalize_key(item["text"])
        if key in seen_texts:
            continue
        try:
            raw_samples, sr = _extract_audio(item["audio"])
            samples = to_mono_16k(raw_samples, sr)
        except Exception:
            continue
        dur = len(samples) / float(SAMPLE_RATE)
        if dur < 2.8 or dur > 18.0:
            continue
        seen_texts.add(key)
        idx = len(accepted)
        clip_id = f"{lang}_human_{idx:04d}"
        out_path = wav_dir / lang / "human" / f"{clip_id}.wav"
        dur_written = write_wav_pcm16(out_path, samples)
        accepted.append(
            {
                "clip_id": clip_id,
                "language": lang,
                "layer": "human",
                "source": item["source"],
                "group_id": item["group_id"],
                "split": "train",
                "wav_path": f"wav/{lang}/human/{clip_id}.wav",
                "duration_s": round(dur_written, 3),
                "reference_text": item["text"],
                "error_type": "clean",
                "rare_words": [],
                "perturbations": [],
            }
        )
    return accepted


# ---------------------------------------------------------------------------
# Layer 2: Real Mneme Poems + Local Open-Weight Multi-TTS
# ---------------------------------------------------------------------------
def _github_release_assets(repo: str, tag_or_latest: str) -> List[Dict[str, str]]:
    import requests

    endpoint = (
        f"repos/{repo}/releases/latest"
        if tag_or_latest == "latest"
        else f"repos/{repo}/releases/tags/{tag_or_latest}"
    )
    try:
        out = subprocess.check_output(
            ["gh", "api", endpoint, "--jq", "[.assets[] | {name, browser_download_url}]"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=30,
        )
        parsed = json.loads(out)
        if isinstance(parsed, list) and parsed:
            return parsed
    except Exception:
        pass
    resp = requests.get(
        f"https://api.github.com/{endpoint}",
        timeout=30,
        headers={"User-Agent": "mneme-boosting-bench"},
    )
    resp.raise_for_status()
    return [
        {"name": a["name"], "browser_download_url": a["browser_download_url"]}
        for a in resp.json().get("assets", [])
    ]


def sample_mneme_stanzas(lang: str, cache_dir: Path, n_stanzas: int, rng: random.Random) -> List[Dict[str, Any]]:
    import zstandard as zstd

    assets = _github_release_assets("mneme-verse/mneme", CORPUS_RELEASE_TAG)
    shards = [a["name"] for a in assets if a["name"].startswith(f"{lang}.shard.") and a["name"].endswith(".db.zst")]
    shards.sort()
    rng.shuffle(shards)

    stanzas: List[Dict[str, Any]] = []
    word_df: Counter[str] = Counter()
    dctx = zstd.ZstdDecompressor()

    for shard_name in shards[:10]:
        zst_path = download_file(f"{CORPUS_RELEASE_BASE}/{shard_name}", cache_dir / "shards" / shard_name)
        db_path = zst_path.with_suffix("")
        if not db_path.exists():
            with zst_path.open("rb") as fin, db_path.open("wb") as fout:
                dctx.copy_stream(fin, fout)
        con = sqlite3.connect(str(db_path))
        rows = con.execute("SELECT poem_key, body FROM shard_poems LIMIT 120").fetchall()
        con.close()
        for poem_key, body in rows:
            if not body:
                continue
            # Split into stanzas separated by blank lines.
            blocks = [b.strip() for b in re.split(r"\n\s*\n", body) if b.strip()]
            for bi, blk in enumerate(blocks[:3]):
                lines = [ln.strip() for ln in blk.splitlines() if ln.strip()]
                if not (4 <= len(lines) <= 8):
                    continue
                text = " ".join(lines)
                text = re.sub(r"\s+", " ", text).strip()
                # Skip HTML leftovers or excessive punctuation/digits.
                if "<" in text or ">" in text or re.search(r"\d{3,}", text):
                    continue
                toks = pert.tokenize_with_spans(text)
                if not (16 <= len(toks) <= 52):
                    continue
                if not LANG_CONFIG[lang]["char_re"].search(text):
                    continue
                unique_keys = {pert.normalize_key(t[0]) for t in toks if len(t[0]) >= 3}
                for k in unique_keys:
                    word_df[k] += 1
                stanzas.append({"poem_key": f"{lang}:{poem_key}", "stanza_idx": bi, "text": text, "tokens": [t[0] for t in toks]})
        if len(stanzas) >= n_stanzas * 8:
            break

    # Score stanzas for rare words, internal proper nouns, and 1-char prepositions.
    preps = set(pert.SINGLE_CHAR_PREPOSITIONS.get(lang, ()))
    scored: List[Tuple[float, Dict[str, Any]]] = []
    seen_poem = set()
    rng.shuffle(stanzas)
    for st in stanzas:
        if st["poem_key"] in seen_poem:
            continue
        rare_words: List[str] = []
        rare_score = 0.0
        has_prep = False
        has_proper = False
        for i, tok in enumerate(st["tokens"]):
            k = pert.normalize_key(tok)
            if k in preps:
                has_prep = True
            if i > 0 and tok[:1].isupper() and tok[1:].islower() and len(tok) >= 3:
                has_proper = True
            if len(k) >= 5 and word_df[k] <= 3:
                rare_words.append(tok)
                rare_score += 1.0 / max(1, word_df[k])
        st["rare_words"] = sorted(set(rare_words))[:8]
        total_score = rare_score + (1.0 if has_prep else 0.0) + (1.0 if has_proper else 0.0)
        scored.append((total_score + rng.random() * 0.5, st))
        seen_poem.add(st["poem_key"])

    scored.sort(key=lambda x: x[0], reverse=True)
    chosen = [x[1] for x in scored[:n_stanzas]]
    print(f"  [{lang}] sampled {len(chosen)} Mneme poem stanzas (from {len(stanzas)} candidates)")
    return chosen


def _load_piper_voices(lang: str, cache_dir: Path) -> List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]]:
    out: List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]] = []
    try:
        import numpy as np
        try:
            from piper_tts import PiperVoice
        except ImportError:
            from piper import PiperVoice
    except Exception as e:
        print(f"WARN: piper-tts unavailable: {e}", file=sys.stderr)
        return out
    for rel in LANG_CONFIG[lang]["piper_voices"]:
        name = Path(rel).stem
        onnx_url = f"https://huggingface.co/rhasspy/piper-voices/resolve/main/{rel}"
        json_url = onnx_url + ".json"
        try:
            onnx_p = download_file(onnx_url, cache_dir / "tts_models" / "piper" / Path(rel).name)
            download_file(json_url, cache_dir / "tts_models" / "piper" / (Path(rel).name + ".json"))
            voice = PiperVoice.load(str(onnx_p))

            def _make_fn(v: Any) -> Callable[[str], Tuple[np.ndarray, int]]:
                def _synth(text: str) -> Tuple[np.ndarray, int]:
                    if hasattr(v, "synthesize_stream_raw") and not hasattr(v, "synthesize"):
                        raw_pcm = b"".join(v.synthesize_stream_raw(text))
                        sr = int(getattr(getattr(v, "config", None), "sample_rate", 22050))
                        pcm = np.frombuffer(raw_pcm, dtype=np.int16).astype(np.float32) / 32768.0
                        return pcm, sr
                    chunks = list(v.synthesize(text))
                    if not chunks:
                        return np.zeros(0, dtype=np.float32), SAMPLE_RATE
                    first = chunks[0]
                    if hasattr(first, "audio_float_array"):
                        sr = int(first.sample_rate)
                        pcm = np.concatenate([np.asarray(c.audio_float_array, dtype=np.float32) for c in chunks])
                        return pcm, sr
                    # Fallback for piper-tts 1.2 synthesize() returning int16 bytes or arrays.
                    raw_pcm = b"".join(bytes(c) for c in chunks)
                    sr = int(getattr(getattr(v, "config", None), "sample_rate", 22050))
                    pcm = np.frombuffer(raw_pcm, dtype=np.int16).astype(np.float32) / 32768.0
                    return pcm, sr

                return _synth

            out.append((f"piper:{name}", _make_fn(voice)))
        except Exception as e:
            print(f"WARN: failed loading Piper voice {name}: {e}", file=sys.stderr)
    return out


def _load_silero_ru_voices(cache_dir: Path) -> List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]]:
    out: List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]] = []
    try:
        import numpy as np
        import torch

        model_url = os.environ.get(
            "SILERO_RU_MODEL_URL",
            "https://huggingface.co/azureshader/silero-model-v3-ru/resolve/main/model.pt",
        )
        model_path = download_file(model_url, cache_dir / "tts_models" / "silero" / "v3_ru_model.pt")
        importer = torch.package.PackageImporter(str(model_path))
        model = importer.load_pickle("tts_models", "model")
        for spk in ("aidar", "baya", "kseniya", "xenia", "eugene"):
            def _make_fn(m: Any, s: str) -> Callable[[str], Tuple[np.ndarray, int]]:
                def _synth(text: str) -> Tuple[np.ndarray, int]:
                    cleaned = re.sub(r"[^А-Яа-яЁё.,!?;:\-— ]+", " ", text)
                    cleaned = re.sub(r"\s+", " ", cleaned).strip()
                    if not cleaned:
                        return np.zeros(0, dtype=np.float32), 24000
                    audio = m.apply_tts(text=cleaned, speaker=s, sample_rate=24000)
                    return audio.numpy().astype(np.float32), 24000

                return _synth

            out.append((f"silero:{spk}", _make_fn(model, spk)))
    except Exception as e:
        print(f"WARN: Silero RU TTS unavailable: {e}", file=sys.stderr)
    return out


def _load_kokoro_en_voices(cache_dir: Path) -> List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]]:
    out: List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]] = []
    try:
        import numpy as np
        from kokoro_onnx import Kokoro

        raw_assets = _github_release_assets("thewh1teagle/kokoro-onnx", "latest")
        assets = {a["name"]: a["browser_download_url"] for a in raw_assets}
        # fp32 ONNX runs ~3.4x faster than int8 on x86_64 CPUs without VNNI.
        model_url = assets.get("kokoro-v1.0.onnx") or assets.get("kokoro-v1.0.int8.onnx")
        voices_url = assets.get("voices-v1.0.bin")
        if not model_url or not voices_url:
            raise RuntimeError("Missing kokoro-v1.0 release assets")
        model_p = download_file(model_url, cache_dir / "tts_models" / "kokoro" / Path(model_url).name)
        voices_p = download_file(voices_url, cache_dir / "tts_models" / "kokoro" / "voices-v1.0.bin")
        kokoro = Kokoro(str(model_p), str(voices_p))
        for spk in LANG_CONFIG["en"]["kokoro_voices"]:
            kokoro_lang = "en-gb" if spk.startswith("b") else "en-us"

            def _make_fn(k: Any, s: str, lg: str) -> Callable[[str], Tuple[np.ndarray, int]]:
                def _synth(text: str) -> Tuple[np.ndarray, int]:
                    samples, sr = k.create(text, voice=s, speed=1.0, lang=lg)
                    return np.asarray(samples, dtype=np.float32), int(sr)

                return _synth

            out.append((f"kokoro:{spk}", _make_fn(kokoro, spk, kokoro_lang)))
    except Exception as e:
        print(f"WARN: Kokoro EN TTS unavailable: {e}", file=sys.stderr)
    return out


def _build_voice_ring(
    lang: str,
    piper_voices: List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]],
    other_voices: List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]],
) -> List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]]:
    if not other_voices or not piper_voices:
        return piper_voices + other_voices
    if lang == "en":
        # Weighted ~70% Piper / ~30% Kokoro ring so EN finishes quickly while
        # covering all 4 Piper + 5 Kokoro voices evenly.
        ring: List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]] = []
        pi = 0
        oi = 0
        while len(ring) < 17:
            for _ in range(2):
                if len(ring) < 17:
                    ring.append(piper_voices[pi % len(piper_voices)])
                    pi += 1
            if len(ring) < 17:
                ring.append(other_voices[oi % len(other_voices)])
                oi += 1
        return ring
    return piper_voices + other_voices


def _load_jsonl(path: Path) -> List[Dict[str, Any]]:
    if not path.exists():
        return []
    out: List[Dict[str, Any]] = []
    for ln in path.read_text(encoding="utf-8").splitlines():
        if ln.strip():
            out.append(json.loads(ln))
    return out


def _write_jsonl(path: Path, rows: Sequence[Dict[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as f:
        for rec in rows:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")


def _append_jsonl(path: Path, rec: Dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")


def build_tts_layer(
    lang: str,
    cache_dir: Path,
    out_dir: Path,
    target: int,
    vocab_index: Dict[str, Any],
    rng: random.Random,
) -> List[Dict[str, Any]]:
    wav_dir = out_dir / "wav"
    ckpt_path = out_dir / f"records_{lang}_tts.jsonl"
    existing = [r for r in _load_jsonl(ckpt_path) if (out_dir / r["wav_path"]).exists()]
    if len(existing) >= target:
        print(f"  [{lang}] reusing {len(existing[:target])} cached TTS clips from {ckpt_path.name}")
        return existing[:target]

    piper_voices = _load_piper_voices(lang, cache_dir)
    other_voices: List[Tuple[str, Callable[[str], Tuple[np.ndarray, int]]]] = []
    if LANG_CONFIG[lang]["silero_ru"]:
        other_voices.extend(_load_silero_ru_voices(cache_dir))
    if LANG_CONFIG[lang]["kokoro_voices"]:
        other_voices.extend(_load_kokoro_en_voices(cache_dir))
    all_voices = piper_voices + other_voices
    if not all_voices:
        raise RuntimeError(f"No local TTS voices available for {lang}")
    voice_ring = _build_voice_ring(lang, piper_voices, other_voices)
    print(f"  [{lang}] loaded {len(all_voices)} local TTS voice(s): {[v[0] for v in all_voices]}")

    n_stanzas = max(20, int(target * 0.65))
    stanzas = sample_mneme_stanzas(lang, cache_dir, n_stanzas, rng)
    error_kinds = [
        "substitution_phonetic",
        "substitution_random",
        "preposition_delete",
        "word_skip",
        "stumble_restart",
    ]

    records: List[Dict[str, Any]] = list(existing)
    if len(records) != len(_load_jsonl(ckpt_path)):
        _write_jsonl(ckpt_path, records)
    done_keys = {(r["group_id"], r["error_type"] == "clean") for r in records}
    idx = len(records)
    if idx > 0:
        print(f"  [{lang}] resuming TTS synthesis from {idx}/{target} clips...")
    for si, st in enumerate(stanzas):
        if len(records) >= target:
            break
        voice_name, synth_fn = voice_ring[si % len(voice_ring)]
        clean_key = (st["poem_key"], True)
        if clean_key not in done_keys:
            try:
                raw, sr = synth_fn(st["text"])
                samples = to_mono_16k(raw, sr)
                if len(samples) >= SAMPLE_RATE * 1.5 and len(samples) <= SAMPLE_RATE * 25.0:
                    aug_samples, aug_kind = apply_augmentation(samples, rng)
                    clip_id = f"{lang}_tts_{idx:04d}"
                    out_path = wav_dir / lang / "tts" / f"{clip_id}.wav"
                    dur = write_wav_pcm16(out_path, aug_samples)
                    rec = {
                        "clip_id": clip_id,
                        "language": lang,
                        "layer": "tts",
                        "source": voice_name,
                        "augmentation": aug_kind,
                        "group_id": st["poem_key"],
                        "split": "train",
                        "wav_path": f"wav/{lang}/tts/{clip_id}.wav",
                        "duration_s": round(dur, 3),
                        "reference_text": st["text"],
                        "spoken_text": st["text"],
                        "error_type": "clean",
                        "original_words": [],
                        "replacement_words": [],
                        "rare_words": st.get("rare_words", []),
                        "perturbations": [],
                    }
                    records.append(rec)
                    done_keys.add(clean_key)
                    _append_jsonl(ckpt_path, rec)
                    idx += 1
                    if idx % 20 == 0:
                        print(f"  [{lang}] TTS progress: {idx}/{target}", flush=True)
            except Exception as e:
                print(f"WARN: TTS clean synth failed ({voice_name}): {e}", file=sys.stderr)
                continue

        if len(records) >= target:
            break

        err_key = (st["poem_key"], False)
        if err_key in done_keys:
            continue
        # Error reading (different voice when available for realism)
        err_voice_name, err_synth_fn = voice_ring[(si + 1) % len(voice_ring)]
        err_kind = error_kinds[si % len(error_kinds)]
        mut = pert.mutate_spoken_tts_text(st["text"], lang, vocab_index, rng, err_kind)
        if mut is None:
            mut = pert.mutate_spoken_tts_text(st["text"], lang, vocab_index, rng, "word_skip")
        if mut is not None:
            try:
                raw_e, sr_e = err_synth_fn(mut.text)
                samples_e = to_mono_16k(raw_e, sr_e)
                if len(samples_e) >= SAMPLE_RATE * 1.5 and len(samples_e) <= SAMPLE_RATE * 25.0:
                    aug_e, aug_kind_e = apply_augmentation(samples_e, rng)
                    clip_id = f"{lang}_tts_{idx:04d}"
                    out_path = wav_dir / lang / "tts" / f"{clip_id}.wav"
                    dur_e = write_wav_pcm16(out_path, aug_e)
                    rec_e = {
                        "clip_id": clip_id,
                        "language": lang,
                        "layer": "tts",
                        "source": err_voice_name,
                        "augmentation": aug_kind_e,
                        "group_id": st["poem_key"],
                        "split": "train",
                        "wav_path": f"wav/{lang}/tts/{clip_id}.wav",
                        "duration_s": round(dur_e, 3),
                        "reference_text": st["text"],
                        "spoken_text": mut.text,
                        "error_type": mut.error_type,
                        "original_words": mut.original_words,
                        "replacement_words": mut.replacement_words,
                        "rare_words": st.get("rare_words", []),
                        "perturbations": [],
                    }
                    records.append(rec_e)
                    done_keys.add(err_key)
                    _append_jsonl(ckpt_path, rec_e)
                    idx += 1
                    if idx % 20 == 0:
                        print(f"  [{lang}] TTS progress: {idx}/{target}", flush=True)
            except Exception as e:
                print(f"WARN: TTS error synth failed ({err_voice_name}): {e}", file=sys.stderr)
    return records


def build_language(
    lang: str,
    clips_per_lang: int,
    out_dir: Path,
    cache_dir: Path,
    seed: int,
) -> List[Dict[str, Any]]:
    rng = random.Random(seed + (101 if lang == "ru" else 202))
    human_target = clips_per_lang // 2
    tts_target = clips_per_lang - human_target
    wav_dir = out_dir / "wav"
    human_ckpt = out_dir / f"records_{lang}_human.jsonl"

    print(f"=== Building language={lang} (human={human_target}, tts={tts_target}) ===")
    existing_human = [r for r in _load_jsonl(human_ckpt) if (out_dir / r["wav_path"]).exists()]
    if len(existing_human) >= human_target:
        human_recs = existing_human[:human_target]
        human_texts = [r["reference_text"] for r in human_recs]
        vocab_index = pert.build_vocab_index(human_texts, lang)
        print(f"  [{lang}] reusing {len(human_recs)} cached human clips from {human_ckpt.name}")
    else:
        if lang == "en":
            raw_human = collect_human_en(cache_dir, human_target, rng)
        elif lang == "ru":
            raw_human = collect_human_ru(cache_dir, human_target, rng)
        else:
            raise ValueError(f"Unsupported language '{lang}' (register it in LANG_CONFIG)")

        human_recs = finalize_human_layer(lang, raw_human, wav_dir, human_target, rng)
        human_texts = [r["reference_text"] for r in human_recs]
        vocab_index = pert.build_vocab_index(human_texts, lang)

        # Generate automated perturbed-reference cases for every human clip.
        for rec in human_recs:
            perts: List[Dict[str, Any]] = []
            p_phon = pert.perturb_reference_phonetic(rec["reference_text"], lang, vocab_index, rng, max_edits=2)
            if p_phon is not None:
                perts.append(
                    {
                        "text": p_phon.text,
                        "error_type": p_phon.error_type,
                        "original_words": p_phon.original_words,
                        "replacement_words": p_phon.replacement_words,
                    }
                )
            p_prep = pert.perturb_reference_preposition(rec["reference_text"], lang, rng, max_edits=2)
            if p_prep is not None:
                perts.append(
                    {
                        "text": p_prep.text,
                        "error_type": p_prep.error_type,
                        "original_words": p_prep.original_words,
                        "replacement_words": p_prep.replacement_words,
                    }
                )
            p_rand = pert.perturb_reference_random(rec["reference_text"], lang, vocab_index, rng, max_edits=1)
            if p_rand is not None:
                perts.append(
                    {
                        "text": p_rand.text,
                        "error_type": p_rand.error_type,
                        "original_words": p_rand.original_words,
                        "replacement_words": p_rand.replacement_words,
                    }
                )
            rec["perturbations"] = perts
        _write_jsonl(human_ckpt, human_recs)

    tts_recs = build_tts_layer(lang, cache_dir, out_dir, tts_target, vocab_index, rng)

    # Also build perturbed-reference tests on clean TTS clips for extra coverage.
    tts_vocab_index = pert.build_vocab_index(human_texts + [r["reference_text"] for r in tts_recs], lang)
    for rec in tts_recs:
        if rec["error_type"] == "clean" and not rec.get("perturbations"):
            perts = []
            p_phon = pert.perturb_reference_phonetic(rec["reference_text"], lang, tts_vocab_index, rng, max_edits=2)
            if p_phon is not None:
                perts.append(
                    {
                        "text": p_phon.text,
                        "error_type": p_phon.error_type,
                        "original_words": p_phon.original_words,
                        "replacement_words": p_phon.replacement_words,
                    }
                )
            p_prep = pert.perturb_reference_preposition(rec["reference_text"], lang, rng, max_edits=2)
            if p_prep is not None:
                perts.append(
                    {
                        "text": p_prep.text,
                        "error_type": p_prep.error_type,
                        "original_words": p_prep.original_words,
                        "replacement_words": p_prep.replacement_words,
                    }
                )
            rec["perturbations"] = perts

    # Strictly group-disjoint splits per layer!
    human_splits = assign_disjoint_splits([r["group_id"] for r in human_recs], seed=seed)
    tts_splits = assign_disjoint_splits([r["group_id"] for r in tts_recs], seed=seed + 17)
    for r in human_recs:
        r["split"] = human_splits[r["group_id"]]
        validate_manifest_record(r)
    for r in tts_recs:
        r["split"] = tts_splits[r["group_id"]]
        validate_manifest_record(r)

    all_recs = human_recs + tts_recs
    # Verify zero group leakage across splits.
    for layer_name, subset in (("human", human_recs), ("tts", tts_recs)):
        groups_by_split: Dict[str, set[str]] = defaultdict(set)
        for r in subset:
            groups_by_split[r["split"]].add(r["group_id"])
        for a, b in (("train", "val"), ("train", "test"), ("val", "test")):
            overlap = groups_by_split[a] & groups_by_split[b]
            if overlap:
                raise RuntimeError(f"Group leakage in {lang}/{layer_name} between {a} and {b}: {list(overlap)[:5]}")
    _write_jsonl(out_dir / f"records_{lang}.jsonl", all_recs)
    return all_recs


def _write_merged_manifest(out_dir: Path, langs: Sequence[str], seed: int) -> None:
    all_records: List[Dict[str, Any]] = []
    for lang in langs:
        lang_recs = _load_jsonl(out_dir / f"records_{lang}.jsonl")
        if not lang_recs:
            raise RuntimeError(f"Missing records_{lang}.jsonl in {out_dir}")
        for r in lang_recs:
            validate_manifest_record(r)
        for layer_name in ("human", "tts"):
            groups_by_split: Dict[str, set[str]] = defaultdict(set)
            for r in lang_recs:
                if r["layer"] == layer_name:
                    groups_by_split[r["split"]].add(r["group_id"])
            for a, b in (("train", "val"), ("train", "test"), ("val", "test")):
                overlap = groups_by_split[a] & groups_by_split[b]
                if overlap:
                    raise RuntimeError(f"Group leakage in {lang}/{layer_name} between {a} and {b}: {list(overlap)[:5]}")
        all_records.extend(lang_recs)

    manifest_path = out_dir / "manifest.jsonl"
    _write_jsonl(manifest_path, all_records)

    summary: Dict[str, Any] = {
        "seed": seed,
        "corpus_release_tag": CORPUS_RELEASE_TAG,
        "total_clips": len(all_records),
        "by_language": {},
    }
    for lang in langs:
        sub = [r for r in all_records if r["language"] == lang]
        by_split = Counter(r["split"] for r in sub)
        by_layer = Counter(r["layer"] for r in sub)
        by_source = Counter(r["source"] for r in sub)
        by_err = Counter(r["error_type"] for r in sub)
        speakers = len({r["group_id"] for r in sub if r["layer"] == "human"})
        poems = len({r["group_id"] for r in sub if r["layer"] == "tts"})
        summary["by_language"][lang] = {
            "clips": len(sub),
            "duration_min": round(sum(r["duration_s"] for r in sub) / 60.0, 2),
            "human_speakers": speakers,
            "mneme_poems": poems,
            "splits": dict(by_split),
            "layers": dict(by_layer),
            "sources": dict(by_source),
            "error_types": dict(by_err),
            "perturbations": sum(len(r["perturbations"]) for r in sub),
        }

    summary_path = out_dir / "manifest_summary.json"
    summary_path.write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps(summary, indent=2, ensure_ascii=False))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--languages", default="ru,en")
    parser.add_argument("--clips-per-lang", type=int, default=520)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--cache-dir", type=Path, default=None)
    parser.add_argument("--seed", type=int, default=20261229)
    parser.add_argument("--merge-only", action="store_true")
    args = parser.parse_args()

    cache_dir = args.cache_dir or (args.out_dir.parent / "downloads")
    args.out_dir.mkdir(parents=True, exist_ok=True)
    cache_dir.mkdir(parents=True, exist_ok=True)

    langs = [x.strip() for x in args.languages.split(",") if x.strip()]
    if not args.merge_only:
        for lang in langs:
            build_language(lang, args.clips_per_lang, args.out_dir, cache_dir, args.seed)
    _write_merged_manifest(args.out_dir, langs, args.seed)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
