#!/usr/bin/env python3
"""Prepare clean non-NC/non-ND Russian TTS manifests for NeuTTS Mini 1 fine-tuning.

Outputs JSONL files compatible with `ekremcet/neutts-mini-1-finetune/scripts/align_and_pack.py`:
  {"id", "audio_path", "text", "speaker_id", "gender", "source", "snr_proxy_db"}

Supported `--sources` (comma-separated, default: `dialogs,ruls,common_voice`):
  - `dialogs`         : langswap/dialogs-ru-emotional-conversations (OpenRAIL, 3 actors: M/D/S)
  - `ruls`            : istupakov/russian_librispeech (PD/CC-BY-4.0, ~98 h)
  - `common_voice`    : Mozilla Data Collective Common Voice 28.0 (`--cv-mdc-id` / `MDC_API_KEY` or `--cv-dir`),
                        or fallback HF mirror `fsicoli/common_voice_17_0` (CC0-1.0, F0-verified multi-clip speakers)
  - `librivox_poetry` : Public Domain Russian poetry on LibriVox / Archive.org (polite sequential download +
                        Whisper poetic-chunk segmentation, cached under `<downloads>/librivox_poetry`)
  - `mailabs`         : optional local M-AILABS Russian directory via `--mailabs-dir` (Modified BSD-3-Clause, ~46.8 h)
  - `fleurs_val`      : google/fleurs ru_ru (CC-BY-4.0) — WRITTEN ONLY TO eval_fleurs.jsonl!

Also generates:
  - `train.jsonl`       (speaker-disjoint from val/eval)
  - `val.jsonl`         (held-out 1M+1F RuLS, up to 2M+2F CV, LibriVox poetry, and stratified Dialogs clips)
  - `eval_fleurs.jsonl` (when `fleurs_val` is enabled)
  - `refs_dialogs.jsonl`(best 5-8 s clean declarative `poem`/`neutral` reference clip per actor M/D/S)
  - `audit_20.jsonl`    (20 diverse Russian clips for Gate 0 `audit_base_model.py`)
"""

from __future__ import annotations

import argparse
import collections
import csv
import datetime as dt
import io
import itertools
import json
import math
import multiprocessing
import os
import random
import re
import subprocess
import sys
import tarfile
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Iterable

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly
from tqdm import tqdm

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from ru_text import clean_ru_typography, get_runorm, normalize_ru_text, strip_stress_marks

TARGET_SR = 24000
RUACCENT_V2_MODELS = ("small", "medium", "large", "cascade")
DEFAULT_MDC_API_URL = "https://mozilladatacollective.com/api"
# Common Voice Scripted Speech 28.0 - Russian (CC0-1.0, 257.49 h validated, 6.64 GB).
DEFAULT_CV_MDC_DATASET_ID = "cmxnw26pm00dh06mnrvfgbm1t"
_PYIN_WARNED = False

# Actor gender mapping for langswap/dialogs-ru-emotional-conversations.
DIALOGS_GENDER_MAP = {
    "M": "female",  # Masha
    "S": "female",  # Sveta
    "D": "male",    # Dima
}

DIALOGS_NAME_MAP = {
    "M": "masha",
    "S": "sveta",
    "D": "dima",
}


def resample_mono_24k(arr: np.ndarray, sr: int) -> np.ndarray:
    """Convert to mono float32 at 24 kHz with DC removal and mild peak guard."""
    if arr.ndim > 1:
        # Handle both (N, C) and (C, N) arrays cleanly.
        if arr.shape[0] <= 4 and arr.shape[1] > arr.shape[0]:
            arr = arr.mean(axis=0)
        else:
            arr = arr.mean(axis=1)
    arr = np.asarray(arr, dtype=np.float32)
    if arr.size == 0:
        return arr
    arr = arr - float(np.mean(arr))
    if int(sr) != TARGET_SR:
        g = math.gcd(int(sr), TARGET_SR)
        arr = resample_poly(arr, TARGET_SR // g, int(sr) // g).astype(np.float32)
    peak = float(np.max(np.abs(arr)))
    if peak > 0.891:
        arr = arr * (0.891 / peak)
    return arr


def is_clipped(arr: np.ndarray, max_frac: float = 0.005) -> bool:
    if arr.size == 0:
        return True
    return float(np.mean(np.abs(arr) >= 0.995)) > max_frac


def compute_snr_proxy_db(arr: np.ndarray, sr: int = TARGET_SR) -> float:
    """Estimate utterance SNR in dB using 20 ms frame RMS percentiles (p95 vs p10)."""
    frame_len = max(1, int(sr * 0.02))
    n_frames = arr.size // frame_len
    if n_frames < 5:
        return 0.0
    frames = arr[: n_frames * frame_len].reshape(n_frames, frame_len)
    rms = np.sqrt(np.mean(frames * frames, axis=1) + 1e-12)
    noise_floor = max(float(np.percentile(rms, 10)), 1e-6)
    signal_level = max(float(np.percentile(rms, 95)), noise_floor)
    return float(round(20.0 * math.log10(signal_level / noise_floor), 2))


def _estimate_median_f0_autocorr(
    w16: np.ndarray,
    sr: int = 16000,
    fmin: float = 60.0,
    fmax: float = 400.0,
) -> float | None:
    """Estimate median voiced F0 (Hz) via FFT autocorrelation without librosa."""
    frame_len = 640  # 40 ms at 16 kHz
    hop = 160        # 10 ms at 16 kHz
    if w16.size < frame_len:
        return None

    n_frames = 1 + (w16.size - frame_len) // hop
    frames = np.stack([w16[i * hop : i * hop + frame_len] for i in range(n_frames)], axis=0)
    rms = np.sqrt(np.mean(frames * frames, axis=1) + 1e-12)
    p90_rms = float(np.percentile(rms, 90))
    voiced_gate = max(1e-3, 0.2 * p90_rms)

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
        best_lag: int | None = None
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
                delta = max(-0.5, min(0.5, (y0 - y2) / denom))
                lag_f = best_lag + delta
        if lag_f > 0.0:
            vals.append(float(sr) / lag_f)

    if len(vals) < 4:
        return None
    return float(np.median(vals))


def estimate_median_f0_hz(arr: np.ndarray, sr: int = TARGET_SR) -> float | None:
    """Estimate median voiced fundamental frequency (Hz) via librosa.pyin with NumPy fallback."""
    global _PYIN_WARNED
    if arr.size < sr * 0.5:
        return None
    g = math.gcd(int(sr), 16000)
    w16 = resample_poly(arr, 16000 // g, int(sr) // g).astype(np.float32) if int(sr) != 16000 else arr
    # Cap analysis window to 6 s for speed.
    if w16.size > 16000 * 6:
        w16 = w16[: 16000 * 6]

    if not _PYIN_WARNED:
        try:
            import librosa
        except ImportError:
            librosa = None

        if librosa is not None:
            try:
                f0, voiced, _ = librosa.pyin(w16, fmin=60.0, fmax=400.0, sr=16000, frame_length=1024)
                vals = f0[voiced & np.isfinite(f0)]
                if vals.size >= 4:
                    return float(np.median(vals))
            except Exception as exc:
                print(
                    f"[f0] librosa.pyin failed ({exc}); falling back to autocorrelation F0 estimator",
                    flush=True,
                )
                _PYIN_WARNED = True

    return _estimate_median_f0_autocorr(w16, sr=16000)


def infer_gender_from_f0(median_f0: float | None) -> str:
    if median_f0 is None:
        return "unknown"
    if median_f0 < 155.0:
        return "male"
    if median_f0 > 170.0:
        return "female"
    return "unknown"


def save_audio(out_path: Path, arr: np.ndarray, audio_format: str) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = out_path.with_name(f".{out_path.name}.tmp")
    subtype = "PCM_16"
    try:
        sf.write(str(tmp_path), arr, TARGET_SR, subtype=subtype, format=audio_format.upper())
        os.replace(tmp_path, out_path)
    finally:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)


def save_audio_if_missing(out_path: Path, arr: np.ndarray, audio_format: str) -> None:
    if out_path.is_file() and out_path.stat().st_size > 0:
        return
    save_audio(out_path, arr, audio_format)


def decode_audio_bytes(raw_bytes: bytes, *, filename: str = "") -> tuple[np.ndarray, int]:
    """Decode audio bytes via libsndfile, falling back to ffmpeg pipe for formats like MP3."""
    try:
        with sf.SoundFile(io.BytesIO(raw_bytes)) as f:
            return f.read(dtype="float32"), int(f.samplerate)
    except Exception as sf_exc:
        proc = subprocess.run(
            [
                "ffmpeg",
                "-hide_banner",
                "-loglevel",
                "error",
                "-i",
                "pipe:0",
                "-f",
                "wav",
                "-acodec",
                "pcm_s16le",
                "pipe:1",
            ],
            input=raw_bytes,
            capture_output=True,
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout:
            err = proc.stderr.decode("utf-8", errors="replace").strip()
            raise RuntimeError(
                f"Failed to decode audio bytes ({filename or 'pipe'}): soundfile={sf_exc}; ffmpeg={err}"
            ) from sf_exc
        with sf.SoundFile(io.BytesIO(proc.stdout)) as f:
            return f.read(dtype="float32"), int(f.samplerate)


def cast_audio_decode_false(ds, column: str = "audio"):
    """Disable datasets' built-in audio decoding so dict bytes/path work without torchcodec."""
    try:
        from datasets import Audio

        return ds.cast_column(column, Audio(decode=False))
    except Exception:
        return ds


def extract_hf_audio(audio_field) -> tuple[np.ndarray, int] | None:
    """Handle HF Audio dict (`array`/`sampling_rate`, `bytes`, `path`) and torchcodec AudioDecoder."""
    if audio_field is None:
        return None
    if isinstance(audio_field, dict):
        if audio_field.get("array") is not None and audio_field.get("sampling_rate"):
            return np.asarray(audio_field["array"], dtype=np.float32), int(audio_field["sampling_rate"])
        if audio_field.get("bytes"):
            return decode_audio_bytes(audio_field["bytes"])
        if audio_field.get("path") and Path(audio_field["path"]).is_file():
            arr, sr = sf.read(audio_field["path"], dtype="float32")
            return arr, int(sr)
    # datasets 4.x returns torchcodec.decoders.AudioDecoder when decode=True.
    if hasattr(audio_field, "get_all_samples"):
        samples = audio_field.get_all_samples()
        data = samples.data
        if hasattr(data, "detach"):
            data = data.detach().cpu().numpy()
        return np.asarray(data, dtype=np.float32), int(samples.sample_rate)
    return None


def detect_csv_delimiter(header_line: str) -> str:
    """Detect CSV delimiter (`|`, `,`, `;`, or `\\t`) from a header line."""
    counts = {d: header_line.count(d) for d in ("|", ",", ";", "\t")}
    best = max(counts, key=lambda d: counts[d])
    return best if counts[best] > 0 else ","


def parse_ruls_speaker_id(row: dict) -> str:
    """Extract speaker ID from RuLS rows (`audio/<reader_id>/<book_id>/<file>.wav`)."""
    filepath = str(row.get("audio_filepath") or "").replace("\\", "/").strip()
    if filepath:
        parts = [p for p in filepath.split("/") if p]
        # Expected layout: audio/<speaker_id>/<book_id>/<utterance>.wav
        if len(parts) >= 3 and parts[0].lower() == "audio":
            return f"ruls_{parts[1]}"
        if len(parts) >= 3:
            return f"ruls_{parts[0]}"
    raw_spk = str(row.get("speaker_id") or row.get("reader_id") or row.get("id") or "0").strip()
    if raw_spk == "0" or raw_spk == str(row.get("id", "")).strip():
        m = re.match(r"^([^_-]+)[_-]", raw_spk)
        if m:
            raw_spk = m.group(1)
    return f"ruls_{raw_spk}"


def dedup_key(text: str) -> str:
    t = strip_stress_marks(text).lower()
    t = re.sub(r"[^а-яёa-z0-9]+", " ", t)
    return " ".join(t.split())


class TextAccentizer:
    """Lazy wrapper around MIT-licensed `Den4ikAI/ruaccent` (v2 ONNX engine or legacy 1.x)."""

    def __init__(
        self,
        enabled: bool = True,
        model_size: str = "cascade",
        device: str = "auto",
        threads: int = 4,
        workdir: Path | None = None,
    ):
        self.enabled = enabled
        self.model_size = model_size
        self.device = device
        self.threads = threads
        self.workdir = Path(workdir) if workdir else None
        self._accentizer = None
        self._is_v2 = model_size in RUACCENT_V2_MODELS

    def ensure_loaded(self) -> None:
        if not self.enabled or self._accentizer is not None:
            return
        from ruaccent import RUAccent

        if self.workdir is not None:
            self.workdir.mkdir(parents=True, exist_ok=True)
        workdir_str = str(self.workdir) if self.workdir is not None else None

        acc = RUAccent()
        if self.model_size in RUACCENT_V2_MODELS:
            self._is_v2 = True
            acc.load(
                model=self.model_size,
                use_dictionary=True,
                threads=self.threads,
                workdir=workdir_str,
            )
        else:
            self._is_v2 = False
            acc.load(
                omograph_model_size=self.model_size,
                use_dictionary=True,
                device=self.device,
                workdir=workdir_str,
            )
        self._accentizer = acc

    def accentize(self, text: str) -> str:
        if not self.enabled:
            return text
        self.ensure_loaded()
        assert self._accentizer is not None
        if self._is_v2:
            # v2 process_all restores 'ё' and marks '+' stress in a single pass.
            return self._accentizer.process_all(text)
        out = self._accentizer.process_yo(text)
        out = self._accentizer.process_all(out)
        return out

    def to_worker_config(self, runorm_model: str | None = None, *, disable_pyin: bool = False) -> dict:
        return {
            "enabled": self.enabled,
            "model_size": self.model_size,
            "device": self.device,
            "workdir": str(self.workdir) if self.workdir is not None else None,
            "runorm_model": runorm_model if runorm_model is not None else os.environ.get("RUNORM_MODEL", "base"),
            "disable_pyin": disable_pyin,
        }


def prepare_text(raw_text: str, accentizer: TextAccentizer, runorm=None) -> str:
    t = clean_ru_typography(raw_text, newline_pause=", ")
    if not t:
        return ""
    rn = runorm if runorm is not None else get_runorm()
    if "\u0301" not in t:
        if rn is not None:
            t = str(rn.norm(t))
        t = accentizer.accentize(t)
        return normalize_ru_text(t, keep_stress=True, newline_pause=", ", use_runorm=False)
    return normalize_ru_text(t, keep_stress=True, newline_pause=", ", normalizer=rn, use_runorm=rn is not None)


_WORKER_ACCENTIZER: TextAccentizer | None = None


def resolve_num_workers(requested: int = 0) -> int:
    """Resolve worker process count: explicit >0, or auto capped by CPU cores and available RAM."""
    if requested > 0:
        return int(requested)
    cpus = os.cpu_count() or 1
    cpu_cap = max(1, cpus - 2) if cpus >= 4 else max(1, cpus)
    cpu_cap = min(cpu_cap, 12)
    mem_cap = cpu_cap
    meminfo = Path("/proc/meminfo")
    if meminfo.is_file():
        try:
            for line in meminfo.read_text(encoding="utf-8", errors="ignore").splitlines():
                if line.startswith("MemAvailable:"):
                    avail_kb = int(line.split()[1])
                    # ~1.5 GiB headroom per worker for RUAccent + optional RUNorm + audio buffers.
                    mem_cap = max(1, int(avail_kb // (1536 * 1024)))
                    break
        except Exception:
            pass
    return max(1, min(cpu_cap, mem_cap))


def _probe_pyin_disabled() -> bool:
    """Probe librosa.pyin once in the parent so broken Numba/NumPy logs a single warning."""
    global _PYIN_WARNED
    if _PYIN_WARNED:
        return True
    try:
        import librosa  # noqa: F401
        probe = np.zeros(16000, dtype=np.float32)
        estimate_median_f0_hz(probe, sr=16000)
    except Exception:
        pass
    return _PYIN_WARNED


def _init_prepare_worker(cfg: dict) -> None:
    """Initializer for spawned worker processes (deadlock-free with ONNX Runtime)."""
    global _WORKER_ACCENTIZER, _PYIN_WARNED
    os.environ["OMP_NUM_THREADS"] = "1"
    os.environ["OPENBLAS_NUM_THREADS"] = "1"
    os.environ["MKL_NUM_THREADS"] = "1"
    runorm_model = str(cfg.get("runorm_model") or "base")
    os.environ["RUNORM_MODEL"] = runorm_model
    _PYIN_WARNED = bool(cfg.get("disable_pyin", False))
    workdir = Path(cfg["workdir"]) if cfg.get("workdir") else None
    _WORKER_ACCENTIZER = TextAccentizer(
        enabled=bool(cfg.get("enabled", True)),
        model_size=str(cfg.get("model_size") or "cascade"),
        device=str(cfg.get("device") or "auto"),
        threads=1,
        workdir=workdir,
    )
    _WORKER_ACCENTIZER.ensure_loaded()
    get_runorm(runorm_model)


def _process_clip_task(task: dict, accentizer: TextAccentizer | None = None) -> dict:
    """Decode, filter, F0-estimate, normalize/accentize, and save a single audio clip."""
    acc = accentizer if accentizer is not None else _WORKER_ACCENTIZER
    if acc is None:
        raise RuntimeError("Worker accentizer is not initialized")

    try:
        if "src_path" in task:
            src_path = Path(task["src_path"])
            if task.get("read_via_sf"):
                arr, sr = sf.read(str(src_path), dtype="float32")
            else:
                arr, sr = decode_audio_bytes(src_path.read_bytes(), filename=src_path.name)
        elif "audio_bytes" in task:
            arr, sr = decode_audio_bytes(task["audio_bytes"], filename=str(task.get("filename") or ""))
        elif "audio_pair" in task:
            arr, sr = task["audio_pair"]
        else:
            return {"status": "decode_error", "detail": "missing audio input"}
    except Exception as exc:
        return {"status": "decode_error", "detail": str(exc)}

    w24 = resample_mono_24k(arr, sr)
    dur = w24.size / TARGET_SR
    if dur < float(task["min_dur"]) or dur > float(task["max_dur"]) or is_clipped(w24):
        return {"status": "filtered"}
    snr = compute_snr_proxy_db(w24)
    if snr < float(task["min_snr_db"]):
        return {"status": "filtered"}

    f0 = estimate_median_f0_hz(w24) if task.get("need_f0") else None
    norm_text = prepare_text(str(task["raw_text"]), acc)
    if not norm_text:
        return {"status": "filtered"}

    out_path = Path(task["out_path"])
    save_audio_if_missing(out_path, w24, str(task["audio_format"]))
    rec = {
        "id": str(task["utt_id"]),
        "audio_path": str(out_path.resolve()),
        "text": norm_text,
        "speaker_id": str(task["speaker_id"]),
        "gender": str(task["gender"]),
        "source": str(task["source"]),
        "snr_proxy_db": snr,
        "duration_s": round(dur, 3),
    }
    extra_fields = task.get("extra_fields")
    if extra_fields:
        rec.update(extra_fields)
    return {"status": "ok", "record": rec, "f0": f0}


def _iter_processed_tasks(
    task_iter: Iterable[dict],
    *,
    workers: int,
    accentizer: TextAccentizer,
    desc: str,
    total: int | None = None,
) -> Iterable[dict]:
    """Process clip tasks sequentially (workers<=1) or via bounded-window spawn Pool."""
    if workers <= 1:
        for task in tqdm(task_iter, desc=desc, total=total):
            yield _process_clip_task(task, accentizer=accentizer)
        return

    disable_pyin = _probe_pyin_disabled()
    worker_cfg = accentizer.to_worker_config(disable_pyin=disable_pyin)
    ctx = multiprocessing.get_context("spawn")
    window_size = max(32, workers * 24)
    chunksize = 4

    pbar = None
    try:
        cand = tqdm(total=total, desc=f"{desc} (x{workers})")
        if hasattr(cand, "update") and hasattr(cand, "close"):
            pbar = cand
    except Exception:
        pbar = None

    pool = ctx.Pool(processes=workers, initializer=_init_prepare_worker, initargs=(worker_cfg,))
    completed_cleanly = False
    try:
        it = iter(task_iter)
        while True:
            batch = list(itertools.islice(it, window_size))
            if not batch:
                break
            for res in pool.imap(_process_clip_task, batch, chunksize=chunksize):
                if pbar is not None:
                    pbar.update(1)
                yield res
        completed_cleanly = True
    finally:
        if pbar is not None:
            pbar.close()
        if completed_cleanly:
            pool.close()
        else:
            pool.terminate()
        pool.join()


def write_text_atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.with_name(f".{path.name}.tmp")
    try:
        with tmp_path.open("w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, path)
    finally:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)


def write_json_atomic(path: Path, obj: dict) -> None:
    write_text_atomic(path, json.dumps(obj, ensure_ascii=False, indent=2) + "\n")


def write_jsonl(path: Path, rows: Iterable[dict]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.with_name(f".{path.name}.tmp")
    count = 0
    try:
        with tmp_path.open("w", encoding="utf-8") as fh:
            for row in rows:
                fh.write(json.dumps(row, ensure_ascii=False) + "\n")
                count += 1
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, path)
    finally:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
    return count


def read_jsonl(path: Path) -> list[dict]:
    rows: list[dict] = []
    with path.open("r", encoding="utf-8") as fh:
        for line in fh:
            if line.strip():
                rows.append(json.loads(line))
    return rows


def load_source_cache(
    cache_dir: Path,
    source: str,
    expected_meta: dict,
    *,
    has_refs: bool = False,
) -> tuple[list[dict], list[dict]] | None:
    """Return cached `(records, refs)` when metadata matches and all audio files exist."""
    meta_path = cache_dir / f"{source}.meta.json"
    recs_path = cache_dir / f"{source}.jsonl"
    refs_path = cache_dir / f"{source}_refs.jsonl"
    if not (meta_path.is_file() and recs_path.is_file()):
        return None
    if has_refs and not refs_path.is_file():
        return None
    try:
        stored_meta = json.loads(meta_path.read_text(encoding="utf-8"))
        if stored_meta != expected_meta:
            return None
        records = read_jsonl(recs_path)
        refs = read_jsonl(refs_path) if has_refs else []
    except Exception:
        return None
    if not records:
        return None
    for rec in records:
        audio_path = Path(rec.get("audio_path", ""))
        if not (audio_path.is_file() and audio_path.stat().st_size > 0):
            return None
    return records, refs


def save_source_cache(
    cache_dir: Path,
    source: str,
    meta: dict,
    records: list[dict],
    refs: list[dict] | None = None,
) -> None:
    if not records:
        return
    cache_dir.mkdir(parents=True, exist_ok=True)
    write_jsonl(cache_dir / f"{source}.jsonl", records)
    if refs is not None:
        write_jsonl(cache_dir / f"{source}_refs.jsonl", refs)
    write_json_atomic(cache_dir / f"{source}.meta.json", meta)


def download_hf_snapshot_cached(
    repo_id: str,
    *,
    allow_patterns: list[str],
    cache_dir: Path | None = None,
    force_refresh: bool = False,
    validator=None,
    tag: str = "",
) -> Path:
    """Return a local cached HF dataset snapshot without network calls when valid."""
    from huggingface_hub import snapshot_download

    label = tag or repo_id
    cache_dir_str = str(cache_dir) if cache_dir else None
    if not force_refresh:
        try:
            local_dir = Path(
                snapshot_download(
                    repo_id=repo_id,
                    repo_type="dataset",
                    allow_patterns=allow_patterns,
                    cache_dir=cache_dir_str,
                    local_files_only=True,
                )
            )
            if validator is None or validator(local_dir):
                print(f"[{label}] Using local cached HF snapshot: {local_dir}", flush=True)
                return local_dir
        except (FileNotFoundError, OSError, Exception):
            pass

    print(f"[{label}] Downloading {repo_id} ...", flush=True)
    return Path(
        snapshot_download(
            repo_id=repo_id,
            repo_type="dataset",
            allow_patterns=allow_patterns,
            cache_dir=cache_dir_str,
        )
    )


def parse_allowed_emotions(spec: str) -> set[str] | None:
    """Parse comma-separated emotion allowlist; `'all'` or empty disables filtering."""
    cleaned = (spec or "").strip().lower()
    if not cleaned or cleaned == "all":
        return None
    items = {part.strip().lower() for part in cleaned.split(",") if part.strip()}
    if not items or "all" in items:
        return None
    return items


def score_dialogs_ref(text: str, dur: float, snr: float, emotion: str) -> tuple[bool, float]:
    """Score a 5-8 s poem/neutral Dialogs clip as a voice prompt, preferring declarative endings."""
    is_primary_declarative = ("?" not in text) and ("!" not in text) and text.rstrip().endswith(".")
    style_bonus = 10.0 if emotion == "poem" else 4.0
    len_bonus = -abs(dur - 6.5)
    return is_primary_declarative, snr + style_bonus + len_bonus


def ingest_dialogs(
    *,
    audio_dir: Path,
    audio_format: str,
    accentizer: TextAccentizer,
    min_dur: float,
    max_dur: float,
    min_snr_db: float,
    max_hours: float,
    hf_cache_dir: Path | None,
    no_cache: bool = False,
    allowed_emotions: set[str] | None = None,
    workers: int = 1,
) -> tuple[list[dict], list[dict]]:
    """Download and process `langswap/dialogs-ru-emotional-conversations` (OpenRAIL)."""
    local_dir = download_hf_snapshot_cached(
        "langswap/dialogs-ru-emotional-conversations",
        allow_patterns=["metadata.csv", "train.csv", "val.csv", "test.csv", "wavs/*", "LICENSE*", "README.md"],
        cache_dir=hf_cache_dir,
        force_refresh=no_cache,
        tag="dialogs",
        validator=lambda d: (
            (d / "metadata.csv").is_file()
            and (d / "wavs").is_dir()
            and sum(1 for _ in (d / "wavs").iterdir()) >= 9900
        ),
    )

    records: list[dict] = []
    primary_ref_candidates: dict[str, list[tuple[float, dict]]] = collections.defaultdict(list)
    fallback_ref_candidates: dict[str, list[tuple[float, dict]]] = collections.defaultdict(list)
    emotion_counts: collections.Counter[str] = collections.Counter()
    total_s = 0.0
    max_s = max_hours * 3600.0 if max_hours > 0 else float("inf")
    (audio_dir / "dialogs").mkdir(parents=True, exist_ok=True)

    def _record_ref_candidate(rec: dict, dur: float, snr: float, emotion: str, norm_text: str) -> None:
        if 5.0 <= dur <= 8.0 and emotion in ("poem", "neutral"):
            is_primary, score = score_dialogs_ref(norm_text, dur, snr, emotion)
            spk_key = rec["speaker_id"]
            if is_primary:
                primary_ref_candidates[spk_key].append((score, rec))
            fallback_ref_candidates[spk_key].append((score, rec))

    csv_files = [local_dir / n for n in ("metadata.csv", "train.csv", "val.csv", "test.csv") if (local_dir / n).is_file()]
    if csv_files and (local_dir / "wavs").is_dir():
        meta_path = csv_files[0]
        with meta_path.open("r", encoding="utf-8-sig", newline="") as fh:
            header_line = fh.readline()
            delimiter = detect_csv_delimiter(header_line)
            fh.seek(0)
            reader = csv.DictReader(fh, delimiter=delimiter)
            raw_rows = list(reader)
        print(f"[dialogs] Loaded {len(raw_rows)} rows from {meta_path.name} (delimiter={delimiter!r})", flush=True)

        def _resolve_dialog_wav(rel_wav: str) -> Path | None:
            cand = Path(rel_wav)
            if cand.is_file():
                return cand
            cand = local_dir / rel_wav
            if cand.is_file():
                return cand
            cand = local_dir / "wavs" / Path(rel_wav).name
            if cand.is_file():
                return cand
            return None

        def _row_rel_wav(row: dict) -> str:
            return (
                row.get("audio_path")
                or row.get("file_name")
                or row.get("wav")
                or row.get("path")
                or row.get("filename")
                or ""
            ).strip()

        # The HF repo genuinely contains 9,996 wavs (10k-file dir limit) while metadata.csv lists 11,796 rows.
        missing_count = 0
        tasks: list[dict] = []
        for idx, row in enumerate(raw_rows):
            rel_wav = _row_rel_wav(row)
            src_wav = _resolve_dialog_wav(rel_wav) if rel_wav else None
            if src_wav is None or not src_wav.is_file():
                missing_count += 1
                continue
            emotion = str(row.get("emotion") or row.get("style") or "neutral").strip().lower()
            if allowed_emotions is not None and emotion not in allowed_emotions:
                continue
            raw_spk = str(row.get("speaker_id") or row.get("speaker") or "M").strip().upper()[:1]
            gender = DIALS_GENDER_MAP_SAFE(raw_spk)
            spk_name = DIALOGS_NAME_MAP.get(raw_spk, raw_spk.lower())
            raw_text = str(row.get("text") or row.get("transcript") or "").strip()
            if not raw_text:
                continue
            utt_id = f"dialogs_{spk_name}_{idx:06d}"
            tasks.append(
                {
                    "src_path": str(src_wav),
                    "read_via_sf": True,
                    "raw_text": raw_text,
                    "utt_id": utt_id,
                    "out_path": str(audio_dir / "dialogs" / f"{utt_id}.{audio_format}"),
                    "audio_format": audio_format,
                    "speaker_id": f"dialogs_{spk_name}",
                    "gender": gender,
                    "source": "dialogs",
                    "min_dur": min_dur,
                    "max_dur": max_dur,
                    "min_snr_db": min_snr_db,
                    "need_f0": False,
                    "extra_fields": {"emotion": emotion},
                }
            )
        if missing_count > 0:
            print(
                f"[dialogs] {len(raw_rows) - missing_count}/{len(raw_rows)} metadata rows have wav files "
                f"({missing_count} absent in HF repo); skipping missing.",
                flush=True,
            )

        for res in _iter_processed_tasks(
            tasks,
            workers=workers,
            accentizer=accentizer,
            desc="dialogs",
            total=len(tasks),
        ):
            if total_s >= max_s:
                break
            if res["status"] != "ok":
                continue
            rec = res["record"]
            dur = float(rec["duration_s"])
            snr = float(rec["snr_proxy_db"])
            emotion = str(rec.get("emotion") or "neutral")
            records.append(rec)
            emotion_counts[emotion] += 1
            total_s += dur
            _record_ref_candidate(rec, dur, snr, emotion, rec["text"])
    else:
        # Fallback: stream preview/default parquet if wavs directory layout differs.
        from datasets import load_dataset

        print("[dialogs] Falling back to HF datasets parquet loader ...", flush=True)
        ds = load_dataset("langswap/dialogs-ru-emotional-conversations", split="train")
        ds = cast_audio_decode_false(ds, "audio")
        decode_failures = 0
        for idx, row in enumerate(tqdm(ds, desc="dialogs-hf")):
            if total_s >= max_s:
                break
            emotion = str(row.get("emotion") or "neutral").strip().lower()
            if allowed_emotions is not None and emotion not in allowed_emotions:
                continue
            audio_field = row.get("audio")
            decoded = extract_hf_audio(audio_field)
            if decoded is None:
                if audio_field is not None:
                    decode_failures += 1
                    if decode_failures >= 5 and not records:
                        raise RuntimeError(
                            f"[dialogs] Failed to decode audio field (type={type(audio_field).__name__})."
                        )
                continue
            w24 = resample_mono_24k(decoded[0], decoded[1])
            dur = w24.size / TARGET_SR
            if dur < min_dur or dur > max_dur or is_clipped(w24):
                continue
            snr = compute_snr_proxy_db(w24)
            if snr < min_snr_db:
                continue
            raw_spk = str(row.get("speaker_id") or "M").strip().upper()[:1]
            spk_name = DIALOGS_NAME_MAP.get(raw_spk, raw_spk.lower())
            norm_text = prepare_text(str(row.get("text") or ""), accentizer)
            if not norm_text:
                continue
            utt_id = f"dialogs_{spk_name}_{idx:06d}"
            out_path = audio_dir / "dialogs" / f"{utt_id}.{audio_format}"
            save_audio_if_missing(out_path, w24, audio_format)
            rec = {
                "id": utt_id,
                "audio_path": str(out_path.resolve()),
                "text": norm_text,
                "speaker_id": f"dialogs_{spk_name}",
                "gender": DIALS_GENDER_MAP_SAFE(raw_spk),
                "source": "dialogs",
                "snr_proxy_db": snr,
                "emotion": emotion,
                "duration_s": round(dur, 3),
            }
            records.append(rec)
            emotion_counts[emotion] += 1
            total_s += dur
            _record_ref_candidate(rec, dur, snr, emotion, norm_text)

    refs: list[dict] = []
    for spk_id in sorted(fallback_ref_candidates):
        cands = primary_ref_candidates.get(spk_id) or fallback_ref_candidates[spk_id]
        cands.sort(key=lambda pair: pair[0], reverse=True)
        best = cands[0][1]
        refs.append(
            {
                "ref_id": f"{spk_id}_ref",
                "speaker_id": best["speaker_id"],
                "gender": best["gender"],
                "audio_path": best["audio_path"],
                "text": best["text"],
                "emotion": best.get("emotion", "neutral"),
                "duration_s": best["duration_s"],
            }
        )

    print(
        f"[dialogs] Kept {len(records)} clips ({total_s / 3600:.2f} h), {len(refs)} voice refs, "
        f"emotions={dict(sorted(emotion_counts.items()))}",
        flush=True,
    )
    return records, refs


def DIALS_GENDER_MAP_SAFE(raw_spk: str) -> str:
    return DIALOGS_GENDER_MAP.get(raw_spk, "unknown")


def ingest_ruls(
    *,
    audio_dir: Path,
    audio_format: str,
    accentizer: TextAccentizer,
    min_dur: float,
    max_dur: float,
    min_snr_db: float,
    max_hours: float,
    hf_cache_dir: Path | None = None,
    no_cache: bool = False,
    workers: int = 1,
) -> list[dict]:
    """Download/cache and process `istupakov/russian_librispeech` (PD / CC-BY-4.0, ~98 h)."""
    from datasets import load_dataset

    local_dir: Path | None = None
    try:
        local_dir = download_hf_snapshot_cached(
            "istupakov/russian_librispeech",
            allow_patterns=["data/*.parquet"],
            cache_dir=hf_cache_dir,
            force_refresh=no_cache,
            tag="ruls",
            validator=lambda d: (
                (d / "data").is_dir()
                and len(list((d / "data").glob("train-*.parquet"))) >= 24
                and len(list((d / "data").glob("validation-*.parquet"))) >= 1
                and len(list((d / "data").glob("test-*.parquet"))) >= 1
            ),
        )
    except Exception as exc:
        print(f"[ruls] Snapshot cache unavailable ({exc}); falling back to HTTP streaming.", flush=True)

    records: list[dict] = []
    total_s = 0.0
    max_s = max_hours * 3600.0 if max_hours > 0 else float("inf")
    spk_f0_samples: dict[str, list[float]] = collections.defaultdict(list)
    spk_f0_requested: collections.Counter[str] = collections.Counter()
    (audio_dir / "ruls").mkdir(parents=True, exist_ok=True)

    for split_name in ("train", "validation", "test"):
        if total_s >= max_s:
            break
        try:
            split_files = (
                sorted((local_dir / "data").glob(f"{split_name}-*.parquet"))
                if local_dir is not None and (local_dir / "data").is_dir()
                else []
            )
            if split_files:
                ds = load_dataset(
                    "parquet",
                    data_files=[str(p) for p in split_files],
                    split="train",
                    streaming=True,
                )
            else:
                ds = load_dataset("istupakov/russian_librispeech", split=split_name, streaming=True)
            ds = cast_audio_decode_false(ds, "audio")
        except Exception as exc:
            print(f"[ruls] Skipping split {split_name}: {exc}", flush=True)
            continue
        decode_failures = 0

        def _ruls_task_iter():
            nonlocal decode_failures
            for idx, row in enumerate(ds):
                if total_s >= max_s:
                    break
                raw_dur = row.get("duration")
                if isinstance(raw_dur, (int, float)) and (raw_dur < min_dur or raw_dur > max_dur):
                    continue
                raw_text = str(
                    row.get("text_no_preprocessing")
                    or row.get("text")
                    or row.get("transcript")
                    or row.get("sentence")
                    or ""
                ).strip()
                if not raw_text:
                    continue
                audio_field = row.get("audio")
                task_audio: dict = {}
                if isinstance(audio_field, dict) and audio_field.get("bytes"):
                    task_audio["audio_bytes"] = audio_field["bytes"]
                    task_audio["filename"] = str(audio_field.get("path") or f"ruls_{idx}")
                elif isinstance(audio_field, dict) and audio_field.get("path") and Path(audio_field["path"]).is_file():
                    task_audio["src_path"] = str(audio_field["path"])
                    task_audio["read_via_sf"] = True
                else:
                    decoded = extract_hf_audio(audio_field)
                    if decoded is None:
                        if audio_field is not None:
                            decode_failures += 1
                            if decode_failures >= 5 and not records:
                                raise RuntimeError(
                                    f"[ruls] Failed to decode audio field (type={type(audio_field).__name__})."
                                )
                        continue
                    task_audio["audio_pair"] = decoded

                speaker_id = parse_ruls_speaker_id(row)
                need_f0 = len(spk_f0_samples[speaker_id]) < 12 and spk_f0_requested[speaker_id] < 24
                if need_f0:
                    spk_f0_requested[speaker_id] += 1
                utt_id = f"ruls_{split_name}_{idx:06d}"
                yield {
                    **task_audio,
                    "raw_text": raw_text,
                    "utt_id": utt_id,
                    "out_path": str(audio_dir / "ruls" / f"{utt_id}.{audio_format}"),
                    "audio_format": audio_format,
                    "speaker_id": speaker_id,
                    "gender": "unknown",
                    "source": "ruls",
                    "min_dur": min_dur,
                    "max_dur": max_dur,
                    "min_snr_db": min_snr_db,
                    "need_f0": need_f0,
                }

        for res in _iter_processed_tasks(
            _ruls_task_iter(),
            workers=workers,
            accentizer=accentizer,
            desc=f"ruls:{split_name}",
        ):
            if total_s >= max_s:
                break
            if res["status"] == "decode_error":
                decode_failures += 1
                if decode_failures >= 5 and not records:
                    raise RuntimeError(f"[ruls] Failed to decode audio ({res.get('detail')}).")
                continue
            if res["status"] != "ok":
                continue
            rec = res["record"]
            f0 = res.get("f0")
            if f0 is not None and len(spk_f0_samples[rec["speaker_id"]]) < 12:
                spk_f0_samples[rec["speaker_id"]].append(float(f0))
            records.append(rec)
            total_s += float(rec["duration_s"])

    # Assign speaker-level gender from median F0 across up to 12 clips.
    spk_gender = {
        spk: infer_gender_from_f0(float(np.median(vals)) if vals else None)
        for spk, vals in spk_f0_samples.items()
    }
    for rec in records:
        rec["gender"] = spk_gender.get(rec["speaker_id"], "unknown")
    gender_counts = collections.Counter(
        spk_gender.get(spk, "unknown") for spk in {r["speaker_id"] for r in records}
    )

    print(
        f"[ruls] Kept {len(records)} clips ({total_s / 3600:.2f} h) across {len(gender_counts)} speakers "
        f"(male={gender_counts['male']}, female={gender_counts['female']}, unknown={gender_counts['unknown']})",
        flush=True,
    )
    return records


def ingest_mailabs(
    *,
    mailabs_dir: Path,
    audio_dir: Path,
    audio_format: str,
    accentizer: TextAccentizer,
    min_dur: float,
    max_dur: float,
    min_snr_db: float,
    max_hours: float,
    workers: int = 1,
) -> list[dict]:
    """Process a local M-AILABS Russian corpus tree (`ru_RU/by_book/<gender>/<speaker>/<book>/metadata.csv`)."""
    if not mailabs_dir.is_dir():
        print(f"[mailabs] Skipping: directory not found ({mailabs_dir})", flush=True)
        return []

    records: list[dict] = []
    total_s = 0.0
    max_s = max_hours * 3600.0 if max_hours > 0 else float("inf")
    (audio_dir / "mailabs").mkdir(parents=True, exist_ok=True)
    meta_files = sorted(mailabs_dir.rglob("metadata.csv"))
    tasks: list[dict] = []
    for meta in meta_files:
        parts = [p.lower() for p in meta.parts]
        gender = "female" if "female" in parts else ("male" if "male" in parts else "unknown")
        speaker_name = meta.parent.parent.name
        speaker_id = f"mailabs_{speaker_name}"
        wav_dir = meta.parent / "wavs"
        if not wav_dir.is_dir():
            continue

        with meta.open("r", encoding="utf-8") as fh:
            for line_idx, line in enumerate(fh):
                cols = line.rstrip("\n").split("|")
                if len(cols) < 2:
                    continue
                stem = cols[0].strip()
                raw_text = (cols[2] if len(cols) >= 3 and cols[2].strip() else cols[1]).strip()
                wav_path = wav_dir / (stem if stem.endswith(".wav") else f"{stem}.wav")
                if not wav_path.is_file() or not raw_text:
                    continue
                utt_id = f"mailabs_{speaker_name}_{meta.parent.name}_{line_idx:05d}"
                tasks.append(
                    {
                        "src_path": str(wav_path),
                        "read_via_sf": True,
                        "raw_text": raw_text,
                        "utt_id": utt_id,
                        "out_path": str(audio_dir / "mailabs" / f"{utt_id}.{audio_format}"),
                        "audio_format": audio_format,
                        "speaker_id": speaker_id,
                        "gender": gender,
                        "source": "mailabs",
                        "min_dur": min_dur,
                        "max_dur": max_dur,
                        "min_snr_db": min_snr_db,
                        "need_f0": False,
                    }
                )

    for res in _iter_processed_tasks(
        tasks,
        workers=workers,
        accentizer=accentizer,
        desc="mailabs",
        total=len(tasks),
    ):
        if total_s >= max_s:
            break
        if res["status"] != "ok":
            continue
        rec = res["record"]
        records.append(rec)
        total_s += float(rec["duration_s"])

    print(f"[mailabs] Kept {len(records)} clips ({total_s / 3600:.2f} h)", flush=True)
    return records


def parse_cv_tsv(tsv_path: Path) -> list[dict]:
    """Parse a Common Voice TSV without quote parsing and drop downvoted or incomplete rows."""
    rows: list[dict] = []
    with tsv_path.open("r", encoding="utf-8-sig", newline="") as fh:
        reader = csv.DictReader(fh, delimiter="\t", quoting=csv.QUOTE_NONE)
        for row in reader:
            client_id = str(row.get("client_id") or "").strip()
            sentence = str(row.get("sentence") or "").strip()
            rel_path = str(row.get("path") or "").strip()
            if not client_id or not sentence or not rel_path:
                continue
            raw_down = str(row.get("down_votes") or "").strip()
            if raw_down:
                try:
                    if int(float(raw_down)) > 0:
                        continue
                except ValueError:
                    pass
            rows.append(row)
    return rows


def _parse_iso_utc(raw: str | None) -> dt.datetime | None:
    if not raw:
        return None
    text = str(raw).strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        parsed = dt.datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.astimezone(dt.timezone.utc)


def _extract_http_error_detail(exc: urllib.error.HTTPError) -> str:
    try:
        raw = exc.read().decode("utf-8", errors="replace").strip()
    except Exception:
        return ""
    if not raw:
        return ""
    try:
        body = json.loads(raw)
        if isinstance(body, dict):
            return str(body.get("message") or body.get("error") or raw)
    except ValueError:
        pass
    return raw


def _request_mdc_download_session(dataset_id: str, api_key: str, api_url: str) -> dict:
    session_url = f"{api_url.rstrip('/')}/datasets/{dataset_id}/download"
    req = urllib.request.Request(
        session_url,
        data=b"",
        method="POST",
        headers={
            "Authorization": f"Bearer {api_key}",
            "Accept": "application/json",
            "User-Agent": "mneme-tts-train/2.0",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detail = _extract_http_error_detail(exc)
        suffix = f" — {detail}" if detail else ""
        if exc.code == 401:
            raise RuntimeError(
                f"[mdc] Authentication failed (401): check MDC_API_KEY{suffix}"
            ) from exc
        if exc.code == 403:
            raise RuntimeError(
                f"[mdc] Access denied (403) for dataset {dataset_id}: accept its terms in a browser at "
                f"https://mozilladatacollective.com/datasets/{dataset_id} and complete your MDC profile{suffix}"
            ) from exc
        if exc.code in (404, 410):
            raise FileNotFoundError(
                f"[mdc] Dataset {dataset_id} not found or removed ({exc.code}){suffix}"
            ) from exc
        if exc.code == 429:
            raise RuntimeError(f"[mdc] Rate limit exceeded (429); retry later{suffix}") from exc
        raise RuntimeError(f"[mdc] Download session request failed ({exc.code}){suffix}") from exc

    download_url = str(payload.get("downloadUrl") or "").strip()
    if not download_url:
        raise RuntimeError(f"[mdc] Unexpected download session response: {payload}")
    size_bytes = int(payload["sizeBytes"]) if payload.get("sizeBytes") else 0
    return {
        "download_url": download_url,
        "size_bytes": size_bytes,
        "checksum": str(payload.get("checksum") or "").strip() or None,
        "expires_at": str(payload.get("expiresAt") or "").strip() or None,
    }


def _stream_presigned_url_to_part(
    download_url: str,
    part_path: Path,
    *,
    expected_size: int = 0,
    max_attempts: int = 3,
) -> None:
    chunk_size = 1 << 20  # 1 MiB
    for attempt in range(1, max_attempts + 1):
        offset = part_path.stat().st_size if part_path.exists() else 0
        if expected_size > 0 and offset >= expected_size:
            return
        headers = {"User-Agent": "mneme-tts-train/2.0"}
        if offset > 0:
            headers["Range"] = f"bytes={offset}-"
        # Presigned storage URL: never send MDC Authorization header here.
        req = urllib.request.Request(download_url, method="GET", headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=120) as resp:
                status = getattr(resp, "status", 200)
                if offset > 0 and status != 206:
                    mode = "wb"
                    offset = 0
                else:
                    mode = "ab" if offset > 0 else "wb"
                total = expected_size
                if total <= 0:
                    cl = resp.headers.get("Content-Length") if resp.headers else None
                    if cl and str(cl).isdigit():
                        total = offset + int(cl)
                pbar = None
                try:
                    cand = tqdm(
                        total=total or None,
                        initial=offset,
                        unit="B",
                        unit_scale=True,
                        unit_divisor=1024,
                        desc=part_path.name,
                    )
                    if hasattr(cand, "update") and hasattr(cand, "close"):
                        pbar = cand
                except Exception:
                    pbar = None
                try:
                    with part_path.open(mode) as fh:
                        while True:
                            chunk = resp.read(chunk_size)
                            if not chunk:
                                break
                            fh.write(chunk)
                            if pbar is not None:
                                pbar.update(len(chunk))
                finally:
                    if pbar is not None:
                        pbar.close()
            return
        except urllib.error.HTTPError:
            raise
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            if attempt >= max_attempts:
                raise RuntimeError(
                    f"[mdc] Interrupted downloading {part_path.name} after {attempt} attempts: {exc}"
                ) from exc
            wait_s = 2 * attempt
            print(
                f"[mdc] Stream interrupted ({exc}); retrying in {wait_s}s "
                f"(attempt {attempt + 1}/{max_attempts}) ...",
                flush=True,
            )
            time.sleep(wait_s)


def download_mdc_dataset_cached(
    dataset_id: str,
    download_dir: Path,
    *,
    api_key: str | None = None,
    api_url: str | None = None,
    force_refresh: bool = False,
    max_attempts: int = 3,
) -> Path:
    """Download a Mozilla Data Collective archive once with .part resume and atomic finalization."""
    download_dir.mkdir(parents=True, exist_ok=True)
    target_path = download_dir / f"mdc_{dataset_id}.tar.gz"
    if not force_refresh and target_path.is_file() and target_path.stat().st_size > 0:
        print(f"[common_voice] Using cached MDC archive: {target_path}", flush=True)
        return target_path

    part_path = download_dir / f"{target_path.name}.part"
    resume_path = download_dir / f"mdc_{dataset_id}.resume.json"
    stored_state: dict = {}
    if not force_refresh and resume_path.is_file():
        try:
            loaded = json.loads(resume_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                stored_state = loaded
        except Exception:
            stored_state = {}

    # Try resuming an unexpired presigned URL without consuming a new download session.
    plan: dict | None = None
    if not force_refresh and part_path.is_file() and stored_state.get("download_url"):
        expires_at = _parse_iso_utc(stored_state.get("expires_at"))
        if expires_at is not None and expires_at > dt.datetime.now(dt.timezone.utc) + dt.timedelta(seconds=30):
            print(f"[common_voice] Resuming interrupted MDC download: {part_path}", flush=True)
            try:
                _stream_presigned_url_to_part(
                    str(stored_state["download_url"]),
                    part_path,
                    expected_size=int(stored_state.get("size_bytes") or 0),
                    max_attempts=max_attempts,
                )
                plan = stored_state
            except urllib.error.HTTPError as exc:
                if exc.code not in (401, 403, 410):
                    raise
                print(
                    f"[common_voice] Stored MDC presigned URL expired ({exc.code}); requesting fresh session ...",
                    flush=True,
                )

    if plan is None:
        key = (api_key if api_key is not None else os.environ.get("MDC_API_KEY", "")).strip()
        if not key:
            raise RuntimeError(
                f"[common_voice] MDC_API_KEY is required to download dataset {dataset_id} "
                f"(or pass --cv-dir /path/to/archive.tar.gz)."
            )
        base_url = (api_url or os.environ.get("MDC_API_URL") or DEFAULT_MDC_API_URL).strip()
        print(f"[common_voice] Requesting Mozilla Data Collective download for {dataset_id} ...", flush=True)
        plan = _request_mdc_download_session(dataset_id, key, base_url)
        prev_checksum = stored_state.get("checksum")
        new_checksum = plan.get("checksum")
        if force_refresh or not new_checksum or prev_checksum != new_checksum:
            part_path.unlink(missing_ok=True)
        write_json_atomic(resume_path, plan)
        _stream_presigned_url_to_part(
            str(plan["download_url"]),
            part_path,
            expected_size=int(plan.get("size_bytes") or 0),
            max_attempts=max_attempts,
        )

    expected_size = int(plan.get("size_bytes") or 0)
    actual_size = part_path.stat().st_size if part_path.is_file() else 0
    if expected_size > 0 and actual_size < expected_size:
        raise RuntimeError(
            f"[mdc] Incomplete download for {dataset_id}: got {actual_size}/{expected_size} bytes. "
            f"Re-run to resume from {part_path}."
        )
    os.replace(part_path, target_path)
    resume_path.unlink(missing_ok=True)
    print(f"[common_voice] Downloaded MDC archive: {target_path} ({actual_size / (1024 ** 3):.2f} GiB)", flush=True)
    return target_path


def extract_cv_archive_cached(archive_path: Path, *, force_refresh: bool = False) -> Path:
    """Safely extract an official Mozilla Common Voice tar/tar.gz archive once."""
    name = archive_path.name
    for suffix in (".tar.gz", ".tgz", ".tar.bz2", ".tar.xz", ".tar"):
        if name.endswith(suffix):
            name = name[: -len(suffix)]
            break
    extract_dir = archive_path.parent / f"{name}_extracted"
    stamp = extract_dir / ".extracted.ok"
    if not force_refresh and stamp.is_file():
        return extract_dir

    extract_dir.mkdir(parents=True, exist_ok=True)
    print(f"[common_voice] Extracting {archive_path} -> {extract_dir} ...", flush=True)
    with tarfile.open(archive_path, mode="r:*") as tf:
        try:
            tf.extractall(extract_dir, filter="data")
        except TypeError:
            # Python < 3.12 fallback: validate against path traversal manually.
            resolved_root = extract_dir.resolve()
            for member in tf.getmembers():
                dest = (resolved_root / member.name).resolve()
                if not str(dest).startswith(str(resolved_root)):
                    raise RuntimeError(f"Unsafe tar member path: {member.name!r}")
            tf.extractall(extract_dir)
    write_text_atomic(stamp, f"{archive_path.name}\n")
    return extract_dir


def find_local_cv_locale_dir(root: Path, locale: str = "ru") -> Path:
    """Locate the Common Voice locale directory containing *.tsv and clips/."""
    if (root / "clips").is_dir() and any(root.glob("*.tsv")):
        return root
    candidates: list[Path] = []
    for clips_dir in root.rglob("clips"):
        if clips_dir.is_dir() and any(clips_dir.parent.glob("*.tsv")):
            candidates.append(clips_dir.parent)
    if not candidates:
        raise FileNotFoundError(
            f"[common_voice] Could not find Common Voice TSVs + clips/ under {root}"
        )
    locale_matches = [c for c in candidates if c.name.lower() == locale.lower()]
    pool = locale_matches or candidates
    pool.sort(key=lambda p: len(p.parts))
    return pool[0]


def ingest_common_voice(
    *,
    cv_repo: str,
    audio_dir: Path,
    audio_format: str,
    accentizer: TextAccentizer,
    min_dur: float,
    max_dur: float,
    min_snr_db: float,
    max_hours: float,
    hf_cache_dir: Path | None = None,
    no_cache: bool = False,
    splits: tuple[str, ...] = ("train", "dev"),
    cv_dir: Path | None = None,
    cv_mdc_id: str = "",
    downloads_dir: Path | None = None,
    seed: int = 42,
    workers: int = 1,
) -> list[dict]:
    """Load Russian Common Voice (CC0-1.0) from local/MDC archive or HF mirror, F0-verifying speakers."""
    min_cv_snr = max(min_snr_db, 18.0)

    records: list[dict] = []
    spk_f0_samples: dict[str, list[float]] = collections.defaultdict(list)
    spk_f0_requested: collections.Counter[str] = collections.Counter()
    spk_declared: dict[str, str] = {}
    total_s = 0.0
    max_s = max_hours * 3600.0 if max_hours > 0 else float("inf")
    decode_failures = 0
    (audio_dir / "common_voice").mkdir(parents=True, exist_ok=True)

    def _record_declared_gender(speaker_id: str, row: dict) -> None:
        declared = str(row.get("gender") or "").strip().lower()
        if declared in ("male", "male_masculine"):
            spk_declared[speaker_id] = "male"
        elif declared in ("female", "female_feminine"):
            spk_declared[speaker_id] = "female"

    local_cv_source: Path | None = None
    if cv_dir is not None:
        local_cv_source = Path(cv_dir).expanduser().resolve()
    elif cv_mdc_id.strip():
        dl_dir = downloads_dir or (audio_dir.parent.parent / "downloads")
        local_cv_source = download_mdc_dataset_cached(
            cv_mdc_id.strip(),
            dl_dir,
            force_refresh=no_cache,
        )

    if local_cv_source is not None:
        active_splits = tuple(s.strip().lower() for s in splits if s.strip()) or ("validated",)
        if local_cv_source.is_file():
            extracted_root = extract_cv_archive_cached(local_cv_source, force_refresh=no_cache)
            locale_dir = find_local_cv_locale_dir(extracted_root, locale="ru")
        elif local_cv_source.is_dir():
            locale_dir = find_local_cv_locale_dir(local_cv_source, locale="ru")
        else:
            raise FileNotFoundError(f"[common_voice] Local CV path does not exist: {local_cv_source}")

        clips_dir = locale_dir / "clips"
        excluded_paths: set[str] = set()
        test_tsv = locale_dir / "test.tsv"
        if "test" not in active_splits and test_tsv.is_file():
            excluded_paths = {Path(str(r["path"]).strip()).name for r in parse_cv_tsv(test_tsv)}

        seen_clips: set[str] = set()
        merged_rows: list[tuple[str, dict]] = []
        client_counts: collections.Counter[str] = collections.Counter()
        for sp in active_splits:
            tsv_path = locale_dir / f"{sp}.tsv"
            if not tsv_path.is_file():
                print(f"[common_voice] Missing TSV for split {sp}: {tsv_path}", flush=True)
                continue
            for r in parse_cv_tsv(tsv_path):
                clip_name = Path(str(r["path"]).strip()).name
                if clip_name in seen_clips or clip_name in excluded_paths:
                    continue
                seen_clips.add(clip_name)
                merged_rows.append((sp, r))
                client_counts[str(r["client_id"]).strip()] += 1

        eligible_rows = [
            (sp, r) for sp, r in merged_rows if client_counts[str(r["client_id"]).strip()] >= 3
        ]
        eligible_speakers = sum(1 for cnt in client_counts.values() if cnt >= 3)
        print(
            f"[common_voice] Local corpus {locale_dir} splits={list(active_splits)}: "
            f"{len(eligible_rows)}/{len(merged_rows)} clips across "
            f"{eligible_speakers}/{len(client_counts)} speakers (>=3 clips, excluded_test={len(excluded_paths)})",
            flush=True,
        )
        rng = random.Random(seed)
        rng.shuffle(eligible_rows)

        def _local_cv_task_iter():
            for sp, row in eligible_rows:
                if total_s >= max_s:
                    break
                rel_path = str(row["path"]).strip()
                clip_path = clips_dir / rel_path
                if not clip_path.is_file():
                    clip_path = clips_dir / Path(rel_path).name
                if not clip_path.is_file():
                    continue
                raw_text = str(row.get("sentence") or "").strip()
                client_id = str(row.get("client_id") or "").strip()
                if not raw_text or not client_id:
                    continue
                speaker_id = f"cv_{client_id[:12]}"
                _record_declared_gender(speaker_id, row)
                need_f0 = len(spk_f0_samples[speaker_id]) < 8 and spk_f0_requested[speaker_id] < 16
                if need_f0:
                    spk_f0_requested[speaker_id] += 1
                utt_id = f"cv_{sp}_{Path(rel_path).stem}"
                yield {
                    "src_path": str(clip_path),
                    "read_via_sf": False,
                    "raw_text": raw_text,
                    "utt_id": utt_id,
                    "out_path": str(audio_dir / "common_voice" / f"{utt_id}.{audio_format}"),
                    "audio_format": audio_format,
                    "speaker_id": speaker_id,
                    "gender": "unknown",
                    "source": "common_voice",
                    "min_dur": min_dur,
                    "max_dur": max_dur,
                    "min_snr_db": min_cv_snr,
                    "need_f0": need_f0,
                }

        for res in _iter_processed_tasks(
            _local_cv_task_iter(),
            workers=workers,
            accentizer=accentizer,
            desc="cv:local",
            total=len(eligible_rows),
        ):
            if total_s >= max_s:
                break
            if res["status"] == "decode_error":
                decode_failures += 1
                if decode_failures >= 5 and not records:
                    raise RuntimeError(f"[common_voice] Failed to decode local clip ({res.get('detail')}).")
                continue
            if res["status"] != "ok":
                continue
            rec = res["record"]
            f0 = res.get("f0")
            if f0 is not None and len(spk_f0_samples[rec["speaker_id"]]) < 8:
                spk_f0_samples[rec["speaker_id"]].append(float(f0))
            records.append(rec)
            total_s += float(rec["duration_s"])
    else:
        active_splits = tuple(s.strip().lower() for s in splits if s.strip()) or ("train", "dev")
        local_dir: Path | None = None
        allow_patterns = (
            [f"transcript/ru/{s}.tsv" for s in active_splits]
            + [f"audio/ru/{s}/*.tar" for s in active_splits]
        )
        try:
            local_dir = download_hf_snapshot_cached(
                cv_repo,
                allow_patterns=allow_patterns,
                cache_dir=hf_cache_dir,
                force_refresh=no_cache,
                tag="common_voice",
                validator=lambda d: (
                    (d / "transcript" / "ru" / f"{active_splits[0]}.tsv").is_file()
                    and bool(list((d / "audio" / "ru" / active_splits[0]).glob("*.tar")))
                ),
            )
        except Exception as exc:
            print(f"[common_voice] Snapshot cache unavailable ({exc}); falling back to HTTP streaming.", flush=True)

        has_tar_layout = local_dir is not None and (
            (local_dir / "transcript" / "ru" / f"{active_splits[0]}.tsv").is_file()
            and bool(list((local_dir / "audio" / "ru" / active_splits[0]).glob("*.tar")))
        )

        if has_tar_layout:
            assert local_dir is not None
            split_rows: dict[str, list[dict]] = {}
            global_client_counts: collections.Counter[str] = collections.Counter()
            for sp in active_splits:
                tsv_path = local_dir / "transcript" / "ru" / f"{sp}.tsv"
                if not tsv_path.is_file():
                    print(f"[common_voice] Missing TSV for split {sp}: {tsv_path}", flush=True)
                    continue
                rows = parse_cv_tsv(tsv_path)
                split_rows[sp] = rows
                for r in rows:
                    global_client_counts[str(r["client_id"]).strip()] += 1

            eligible_clients = sum(1 for cnt in global_client_counts.values() if cnt >= 3)
            print(
                f"[common_voice] Parsed splits={list(split_rows)} "
                f"({eligible_clients}/{len(global_client_counts)} speakers have >=3 clips)",
                flush=True,
            )

            for sp in active_splits:
                if total_s >= max_s:
                    break
                rows = split_rows.get(sp) or []
                if not rows:
                    continue
                meta_by_basename = {
                    Path(str(r["path"]).strip()).name: r
                    for r in rows
                    if global_client_counts[str(r["client_id"]).strip()] >= 3
                }
                tar_paths = sorted((local_dir / "audio" / "ru" / sp).glob("*.tar"))
                for tar_path in tar_paths:
                    if total_s >= max_s:
                        break
                    with tarfile.open(tar_path, mode="r:*") as tf:
                        def _tar_task_iter():
                            for member in tf:
                                if total_s >= max_s:
                                    break
                                if not member.isfile():
                                    continue
                                base_name = Path(member.name).name
                                row = meta_by_basename.get(base_name)
                                if row is None:
                                    continue
                                raw_text = str(row.get("sentence") or "").strip()
                                client_id = str(row.get("client_id") or "").strip()
                                if not raw_text or not client_id:
                                    continue
                                extracted = tf.extractfile(member)
                                if extracted is None:
                                    continue
                                raw_bytes = extracted.read()
                                speaker_id = f"cv_{client_id[:12]}"
                                _record_declared_gender(speaker_id, row)
                                need_f0 = len(spk_f0_samples[speaker_id]) < 8 and spk_f0_requested[speaker_id] < 16
                                if need_f0:
                                    spk_f0_requested[speaker_id] += 1
                                utt_id = f"cv_{sp}_{Path(str(row['path']).strip()).stem}"
                                yield {
                                    "audio_bytes": raw_bytes,
                                    "filename": member.name,
                                    "raw_text": raw_text,
                                    "utt_id": utt_id,
                                    "out_path": str(audio_dir / "common_voice" / f"{utt_id}.{audio_format}"),
                                    "audio_format": audio_format,
                                    "speaker_id": speaker_id,
                                    "gender": "unknown",
                                    "source": "common_voice",
                                    "min_dur": min_dur,
                                    "max_dur": max_dur,
                                    "min_snr_db": min_cv_snr,
                                    "need_f0": need_f0,
                                }

                        for res in _iter_processed_tasks(
                            _tar_task_iter(),
                            workers=workers,
                            accentizer=accentizer,
                            desc=f"cv:{sp}:{tar_path.name}",
                        ):
                            if total_s >= max_s:
                                break
                            if res["status"] == "decode_error":
                                decode_failures += 1
                                if decode_failures >= 5 and not records:
                                    raise RuntimeError(
                                        f"[common_voice] Failed to decode audio member ({res.get('detail')})."
                                    )
                                continue
                            if res["status"] != "ok":
                                continue
                            rec = res["record"]
                            f0 = res.get("f0")
                            if f0 is not None and len(spk_f0_samples[rec["speaker_id"]]) < 8:
                                spk_f0_samples[rec["speaker_id"]].append(float(f0))
                            records.append(rec)
                            total_s += float(rec["duration_s"])
        else:
            from datasets import load_dataset

            print(f"[common_voice] Streaming {cv_repo} (ru) ...", flush=True)
            ds = load_dataset(cv_repo, "ru", split="train", streaming=True)
            ds = cast_audio_decode_false(ds, "audio")
            for idx, row in enumerate(tqdm(ds, desc="common_voice")):
                if total_s >= max_s:
                    break
                audio_field = row.get("audio")
                decoded = extract_hf_audio(audio_field)
                if decoded is None:
                    if audio_field is not None:
                        decode_failures += 1
                        if decode_failures >= 5 and not records:
                            raise RuntimeError(
                                f"[common_voice] Failed to decode audio field (type={type(audio_field).__name__})."
                            )
                    continue
                w24 = resample_mono_24k(decoded[0], decoded[1])
                dur = w24.size / TARGET_SR
                if dur < min_dur or dur > max_dur or is_clipped(w24):
                    continue
                snr = compute_snr_proxy_db(w24)
                if snr < min_cv_snr:
                    continue
                raw_text = str(row.get("sentence") or "").strip()
                client_id = str(row.get("client_id") or "").strip()
                if not raw_text or not client_id:
                    continue
                speaker_id = f"cv_{client_id[:12]}"
                _record_declared_gender(speaker_id, row)
                if len(spk_f0_samples[speaker_id]) < 8:
                    f0 = estimate_median_f0_hz(w24)
                    if f0 is not None:
                        spk_f0_samples[speaker_id].append(f0)
                norm_text = prepare_text(raw_text, accentizer)
                if not norm_text:
                    continue
                utt_id = f"cv_{idx:07d}"
                out_path = audio_dir / "common_voice" / f"{utt_id}.{audio_format}"
                save_audio_if_missing(out_path, w24, audio_format)
                records.append(
                    {
                        "id": utt_id,
                        "audio_path": str(out_path.resolve()),
                        "text": norm_text,
                        "speaker_id": speaker_id,
                        "gender": "unknown",
                        "source": "common_voice",
                        "snr_proxy_db": snr,
                        "duration_s": round(dur, 3),
                    }
                )
                total_s += dur

    # Drop isolated speakers (< 3 clips) and F0/label mismatches to protect pitch prior.
    counts = collections.Counter(r["speaker_id"] for r in records)
    valid_gender: dict[str, str] = {}
    for spk, f0s in spk_f0_samples.items():
        if counts[spk] < 3 or not f0s:
            continue
        f0_gender = infer_gender_from_f0(float(np.median(f0s)))
        decl = spk_declared.get(spk)
        if decl and f0_gender != "unknown" and decl != f0_gender:
            continue
        resolved = f0_gender if f0_gender != "unknown" else (decl or "unknown")
        if resolved in ("male", "female"):
            valid_gender[spk] = resolved

    filtered = [
        {**r, "gender": valid_gender[r["speaker_id"]]}
        for r in records
        if r["speaker_id"] in valid_gender
    ]
    kept_s = sum(r["duration_s"] for r in filtered)
    gender_counts = collections.Counter(valid_gender.values())
    print(
        f"[common_voice] Kept {len(filtered)}/{len(records)} clips ({kept_s / 3600:.2f} h) "
        f"across {len(valid_gender)} F0-verified speakers "
        f"(male={gender_counts['male']}, female={gender_counts['female']})",
        flush=True,
    )
    return filtered


def ingest_librivox_poetry(
    *,
    cache_dir: Path,
    audio_dir: Path,
    audio_format: str,
    accentizer: TextAccentizer,
    min_dur: float,
    max_dur: float,
    min_snr_db: float,
    max_hours: float = 30.0,
    max_speaker_hours: float = 8.0,
    discover: bool = True,
    explicit_identifiers: list[str] | None = None,
    delay_s: float = 3.0,
    streams: int = 4,
    asr_backend: str = "gigaam",
    gigaam_model: str = "v4_rnnt",
    gigaam_batch_size: int = 16,
    whisper_model: str = "large-v3-turbo",
    asr_device: str = "auto",
    whisper_device: str | None = None,
    workers: int = 1,
) -> list[dict]:
    """Ingest Public Domain Russian LibriVox poetry with polite downloading, GigaAM-v4 slicing, and RUAccent."""
    from librivox_poetry import prepare_librivox_poetry

    raw_rows = prepare_librivox_poetry(
        cache_dir=cache_dir,
        discover=discover,
        explicit_identifiers=explicit_identifiers,
        delay_s=delay_s,
        streams=streams,
        max_hours=max_hours,
        asr_backend=asr_backend,
        gigaam_model=gigaam_model,
        gigaam_batch_size=gigaam_batch_size,
        whisper_model=whisper_model,
        asr_device=asr_device,
        whisper_device=whisper_device,
        audio_format=audio_format,
        min_dur=max(1.5, min_dur),
        max_dur=min(14.0, max_dur),
    )
    if not raw_rows:
        print("[librivox_poetry] No segmented clips available.", flush=True)
        return []

    # Slightly relaxed SNR floor for clean amateur LibriVox mics (still drops noisy recordings).
    poetry_min_snr = min(min_snr_db, 14.0)
    max_spk_s = max_speaker_hours * 3600.0 if max_speaker_hours > 0 else float("inf")
    max_total_s = max_hours * 3600.0 if max_hours > 0 else float("inf")

    # Apply per-speaker hour cap before accentization so prolific readers don't skew the mix.
    spk_dur_pre: dict[str, float] = collections.defaultdict(float)
    capped_rows: list[dict] = []
    for row in raw_rows:
        spk = str(row.get("speaker_id") or "")
        dur = float(row.get("duration_s") or 0.0)
        if not spk or dur <= 0:
            continue
        if spk_dur_pre[spk] >= max_spk_s:
            continue
        spk_dur_pre[spk] += dur
        capped_rows.append(row)

    def _task_iter() -> Iterable[dict]:
        for row in capped_rows:
            utt_id = str(row["id"])
            out_path = audio_dir / "librivox_poetry" / f"{utt_id}.{audio_format}"
            yield {
                "src_path": str(row["audio_path"]),
                "read_via_sf": True,
                "raw_text": str(row["text"]),
                "utt_id": utt_id,
                "speaker_id": str(row["speaker_id"]),
                "gender": "unknown",
                "source": "librivox_poetry",
                "out_path": str(out_path),
                "audio_format": audio_format,
                "min_dur": min_dur,
                "max_dur": max_dur,
                "min_snr_db": poetry_min_snr,
                "need_f0": True,
                "extra_fields": {"book_id": str(row.get("book_id") or "")},
            }

    records: list[dict] = []
    spk_f0_samples: dict[str, list[float]] = collections.defaultdict(list)
    total_s = 0.0
    for res in _iter_processed_tasks(
        _task_iter(),
        workers=workers,
        accentizer=accentizer,
        desc="librivox_poetry",
        total=len(capped_rows),
    ):
        if res["status"] != "ok":
            continue
        rec = res["record"]
        f0 = res.get("f0")
        if f0 is not None and len(spk_f0_samples[rec["speaker_id"]]) < 12:
            spk_f0_samples[rec["speaker_id"]].append(float(f0))
        records.append(rec)
        total_s += float(rec["duration_s"])
        if total_s >= max_total_s:
            break

    counts = collections.Counter(r["speaker_id"] for r in records)
    spk_gender: dict[str, str] = {}
    for spk, cnt in counts.items():
        if cnt < 3:
            continue
        f0s = spk_f0_samples.get(spk) or []
        spk_gender[spk] = infer_gender_from_f0(float(np.median(f0s))) if f0s else "unknown"

    filtered = [
        {**r, "gender": spk_gender[r["speaker_id"]]}
        for r in records
        if r["speaker_id"] in spk_gender
    ]
    kept_s = sum(r["duration_s"] for r in filtered)
    gender_counts = collections.Counter(spk_gender.values())
    print(
        f"[librivox_poetry] Kept {len(filtered)}/{len(records)} clips ({kept_s / 3600:.2f} h) "
        f"across {len(spk_gender)} speakers "
        f"(male={gender_counts['male']}, female={gender_counts['female']}, unknown={gender_counts['unknown']})",
        flush=True,
    )
    return filtered


def ingest_fleurs_eval(
    *,
    audio_dir: Path,
    audio_format: str,
    accentizer: TextAccentizer,
    max_items: int = 300,
) -> list[dict]:
    """Download `google/fleurs` (ru_ru, CC-BY-4.0) strictly for held-out evaluation."""
    from datasets import load_dataset

    print("[fleurs_val] Loading google/fleurs (ru_ru, test) ...", flush=True)
    ds = load_dataset("google/fleurs", "ru_ru", split="test", streaming=True)
    ds = cast_audio_decode_false(ds, "audio")
    records: list[dict] = []
    decode_failures = 0
    for idx, row in enumerate(tqdm(ds, desc="fleurs_val", total=max_items)):
        if idx >= max_items:
            break
        audio_field = row.get("audio")
        decoded = extract_hf_audio(audio_field)
        if decoded is None:
            if audio_field is not None:
                decode_failures += 1
                if decode_failures >= 5 and not records:
                    raise RuntimeError(
                        f"[fleurs_val] Failed to decode audio field (type={type(audio_field).__name__})."
                    )
            continue
        w24 = resample_mono_24k(decoded[0], decoded[1])
        dur = w24.size / TARGET_SR
        if dur < 1.0 or dur > 20.0:
            continue
        raw_text = str(row.get("raw_transcription") or row.get("transcription") or "").strip()
        if not raw_text:
            continue
        norm_text = prepare_text(raw_text, accentizer)
        utt_id = f"fleurs_{idx:05d}"
        out_path = audio_dir / "fleurs_val" / f"{utt_id}.{audio_format}"
        save_audio_if_missing(out_path, w24, audio_format)
        gender_val = row.get("gender")
        gender = "male" if gender_val == 0 else ("female" if gender_val == 1 else "unknown")
        records.append(
            {
                "id": utt_id,
                "audio_path": str(out_path.resolve()),
                "text": norm_text,
                "speaker_id": f"fleurs_{utt_id}",
                "gender": gender,
                "source": "fleurs_val",
                "snr_proxy_db": compute_snr_proxy_db(w24),
                "duration_s": round(dur, 3),
            }
        )
    print(f"[fleurs_val] Saved {len(records)} eval clips", flush=True)
    return records


def split_train_val(
    records: list[dict],
    seed: int = 42,
    val_dialogs_per_spk: int = 40,
    val_ruls_per_spk: int = 80,
    val_cv_per_spk: int = 20,
    val_cv_spks_per_gender: int = 2,
    val_poetry_per_spk: int = 40,
) -> tuple[list[dict], list[dict], list[str]]:
    """Hold out 1M+1F RuLS speakers, up to 2M+2F CV speakers, LibriVox poetry val, and stratified Dialogs clips."""
    rng = random.Random(seed)
    holdout_speakers: list[str] = []
    val_rows: list[dict] = []

    ruls_by_spk: dict[str, list[dict]] = collections.defaultdict(list)
    ruls_spk_gender: dict[str, str] = {}
    cv_by_spk: dict[str, list[dict]] = collections.defaultdict(list)
    cv_spk_gender: dict[str, str] = {}
    poetry_by_spk: dict[str, list[dict]] = collections.defaultdict(list)
    poetry_spk_gender: dict[str, str] = {}
    dialogs_by_spk: dict[str, list[dict]] = collections.defaultdict(list)

    for r in records:
        src = r["source"]
        if src == "ruls":
            ruls_by_spk[r["speaker_id"]].append(r)
            ruls_spk_gender[r["speaker_id"]] = r["gender"]
        elif src == "common_voice":
            cv_by_spk[r["speaker_id"]].append(r)
            cv_spk_gender[r["speaker_id"]] = r["gender"]
        elif src == "librivox_poetry":
            poetry_by_spk[r["speaker_id"]].append(r)
            poetry_spk_gender[r["speaker_id"]] = r["gender"]
        elif src == "dialogs":
            dialogs_by_spk[r["speaker_id"]].append(r)

    for target_gender in ("male", "female"):
        cands = [
            (len(items), spk)
            for spk, items in ruls_by_spk.items()
            if ruls_spk_gender.get(spk) == target_gender and len(items) >= 25
        ]
        if cands:
            cands.sort()
            # Pick a mid-sized speaker for held-out evaluation.
            chosen_spk = cands[len(cands) // 2][1]
            holdout_speakers.append(chosen_spk)
            spk_items = list(ruls_by_spk[chosen_spk])
            rng.shuffle(spk_items)
            val_rows.extend(spk_items[:val_ruls_per_spk])

    for target_gender in ("male", "female"):
        cands = sorted(
            spk
            for spk, items in cv_by_spk.items()
            if cv_spk_gender.get(spk) == target_gender and len(items) >= 10
        )
        rng.shuffle(cands)
        for chosen_spk in cands[:val_cv_spks_per_gender]:
            holdout_speakers.append(chosen_spk)
            spk_items = list(cv_by_spk[chosen_spk])
            rng.shuffle(spk_items)
            val_rows.extend(spk_items[:val_cv_per_spk])

    # For LibriVox poetry, only hold out a full speaker when >= 3 speakers of that gender exist
    # so we never starve train of a rare female poetry voice; otherwise take stratified clips.
    for target_gender in ("male", "female"):
        cands = [
            (len(items), spk)
            for spk, items in poetry_by_spk.items()
            if poetry_spk_gender.get(spk) == target_gender and len(items) >= 25
        ]
        if len(cands) >= 3:
            cands.sort()
            chosen_spk = cands[len(cands) // 2][1]
            holdout_speakers.append(chosen_spk)
            spk_items = list(poetry_by_spk[chosen_spk])
            rng.shuffle(spk_items)
            val_rows.extend(spk_items[:val_poetry_per_spk])
        else:
            for _, spk in sorted(cands):
                spk_items = list(poetry_by_spk[spk])
                rng.shuffle(spk_items)
                n_take = min(15, max(1, len(spk_items) // 20))
                val_rows.extend(spk_items[:n_take])

    for spk, items in sorted(dialogs_by_spk.items()):
        shuffled = list(items)
        rng.shuffle(shuffled)
        val_rows.extend(shuffled[:val_dialogs_per_spk])

    # If no speakers matched, hold out up to 5% (max 300) random fallback.
    if not val_rows:
        shuffled = list(records)
        rng.shuffle(shuffled)
        n_val = max(1, min(300, len(shuffled) // 20))
        val_rows = shuffled[:n_val]

    rng.shuffle(val_rows)
    holdout_set = set(holdout_speakers)
    val_ids = {r["id"] for r in val_rows}
    val_text_keys = {dedup_key(r["text"]) for r in val_rows}
    train_rows = [
        r
        for r in records
        if r["id"] not in val_ids
        and r["speaker_id"] not in holdout_set
        and dedup_key(r["text"]) not in val_text_keys
    ]
    return train_rows, val_rows, holdout_speakers


def build_audit_20(records: list[dict], seed: int = 42) -> list[dict]:
    """Select 20 diverse Russian clips (preferring poetry + Dialogs neutral + RuLS) for Gate 0."""
    rng = random.Random(seed)
    poems = [r for r in records if r.get("emotion") == "poem" or r["source"] == "librivox_poetry"]
    dialogs_other = [r for r in records if r["source"] == "dialogs" and r.get("emotion") != "poem"]
    ruls_items = [r for r in records if r["source"] == "ruls"]
    other_items = [r for r in records if r["source"] not in ("dialogs", "ruls", "librivox_poetry")]

    rng.shuffle(poems)
    rng.shuffle(dialogs_other)
    rng.shuffle(ruls_items)
    rng.shuffle(other_items)

    chosen: list[dict] = []
    chosen.extend(poems[:8])
    chosen.extend(dialogs_other[:6])
    chosen.extend(ruls_items[: max(0, 20 - len(chosen))])
    if len(chosen) < 20:
        chosen.extend(other_items[: 20 - len(chosen)])
    if len(chosen) < 20:
        seen = {r["id"] for r in chosen}
        rest = [r for r in records if r["id"] not in seen]
        rng.shuffle(rest)
        chosen.extend(rest[: 20 - len(chosen)])
    return chosen[:20]


def main() -> None:
    ap = argparse.ArgumentParser(description="Prepare clean Russian TTS manifests for NeuTTS Mini 1.")
    ap.add_argument("--out-dir", required=True, help="Output dir for JSONL manifests and resampled audio")
    ap.add_argument(
        "--sources",
        default="dialogs,ruls,common_voice",
        help="Comma-separated: dialogs,ruls,common_voice,librivox_poetry,mailabs,fleurs_val",
    )
    ap.add_argument(
        "--dialogs-emotions",
        default="neutral,poem",
        help="Comma-separated Dialogs emotions to keep (default: neutral,poem; 'all' disables filtering)",
    )
    ap.add_argument("--mailabs-dir", default=None, help="Local path to extracted M-AILABS Russian corpus")
    ap.add_argument(
        "--librivox-poetry-dir",
        default="",
        help="Persistent cache dir for LibriVox Russian poetry (defaults to <downloads>/librivox_poetry)",
    )
    ap.add_argument(
        "--librivox-identifiers",
        default="",
        help="Optional comma-separated Archive.org identifiers override for librivox_poetry",
    )
    ap.add_argument(
        "--librivox-no-discover",
        action="store_true",
        help="Only use curated verified Russian LibriVox poetry books (skip Archive.org catalog query)",
    )
    ap.add_argument(
        "--librivox-delay",
        type=float,
        default=3.0,
        help="Polite delay in seconds between Archive.org HTTP requests (default: 3.0)",
    )
    ap.add_argument(
        "--librivox-streams",
        type=int,
        default=4,
        help="Parallel HTTP Range streams per LibriVox archive (1..4, default: 4)",
    )
    ap.add_argument("--librivox-max-hours", type=float, default=0.0, help="Cap total LibriVox poetry hours (0 = unlimited)")
    ap.add_argument(
        "--librivox-max-speaker-hours",
        type=float,
        default=8.0,
        help="Cap hours per LibriVox poetry reader to prevent speaker skew (0 = unlimited)",
    )
    ap.add_argument(
        "--librivox-asr-backend",
        default="gigaam",
        choices=["gigaam", "whisper"],
        help="ASR backend for LibriVox poetry slicing (default: gigaam)",
    )
    ap.add_argument("--librivox-gigaam-model", default="v4_rnnt", help="GigaAM model for LibriVox slicing")
    ap.add_argument("--librivox-gigaam-batch-size", type=int, default=16, help="Batched GPU size for GigaAM longform")
    ap.add_argument("--librivox-whisper-model", default="large-v3-turbo", help="faster-whisper model for LibriVox slicing")
    ap.add_argument("--librivox-asr-device", default="auto", choices=["auto", "cuda", "cpu"])
    ap.add_argument("--librivox-whisper-device", default=None, choices=["auto", "cuda", "cpu"])
    ap.add_argument(
        "--cv-dir",
        default=None,
        help="Optional local path to official Common Voice .tar.gz archive or extracted ru/ directory",
    )
    ap.add_argument(
        "--cv-mdc-id",
        default="",
        help=(
            f"Mozilla Data Collective dataset ID for Common Voice (auto-defaults to {DEFAULT_CV_MDC_DATASET_ID} "
            "for CV 28.0 ru when MDC_API_KEY is set)"
        ),
    )
    ap.add_argument("--cv-repo", default="fsicoli/common_voice_17_0", help="Fallback HF repo for Common Voice ru (CC0-1.0)")
    ap.add_argument(
        "--cv-splits",
        default="",
        help="Comma-separated Common Voice splits (default: validated for MDC/local CV, train,dev for HF mirror)",
    )
    ap.add_argument("--audio-format", default="flac", choices=["flac", "wav"], help="Saved audio format (flac saves ~50% SSD)")
    ap.add_argument("--min-dur", type=float, default=1.2)
    ap.add_argument("--max-dur", type=float, default=14.5)
    ap.add_argument("--min-snr-db", type=float, default=16.0)
    ap.add_argument("--max-hours-per-source", type=float, default=0.0, help="0 = unlimited")
    ap.add_argument("--max-cv-hours", type=float, default=60.0)
    ap.add_argument("--runorm-model", default="base", choices=["base", "lite", "rules", "none"], help="RUNorm contextual normalization model")
    ap.add_argument("--ruaccent-model", default="cascade", help="RUAccent model: v2 tiers (small|medium|cascade|large) or legacy 1.x name")
    ap.add_argument("--ruaccent-threads", type=int, default=min(4, os.cpu_count() or 1), help="ONNX Runtime threads for RUAccent v2 (used when --workers=1)")
    ap.add_argument("--ruaccent-device", default="auto", choices=["auto", "cpu", "cuda"])
    ap.add_argument(
        "--workers",
        type=int,
        default=0,
        help="Parallel worker processes for audio/RUAccent preprocessing (0=auto, 1=single-process)",
    )
    ap.add_argument("--skip-ruaccent", action="store_true", help="Skip stress/yo annotation (fast smoke test)")
    ap.add_argument("--no-cache", action="store_true", help="Ignore per-source cache under <out-dir>/cache and re-ingest")
    ap.add_argument("--hf-cache-dir", default=None)
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()

    num_workers = resolve_num_workers(args.workers)
    print(f"[prepare] Using {num_workers} worker process(es) (requested={args.workers})", flush=True)

    os.environ["RUNORM_MODEL"] = args.runorm_model
    # Fail fast if the requested RUNorm backend is missing (and warm downloads before spawning workers).
    get_runorm(args.runorm_model)

    out_dir = Path(args.out_dir).resolve()
    audio_dir = out_dir / "audio"
    cache_dir = out_dir / "cache"
    mdc_dl_env = os.environ.get("MDC_DOWNLOAD_PATH", "").strip()
    downloads_dir = Path(mdc_dl_env).expanduser().resolve() if mdc_dl_env else (out_dir.parent / "downloads")
    audio_dir.mkdir(parents=True, exist_ok=True)
    sources = {s.strip().lower() for s in args.sources.split(",") if s.strip()}
    allowed_emotions = parse_allowed_emotions(args.dialogs_emotions)
    dialogs_emotions_meta = sorted(allowed_emotions) if allowed_emotions is not None else ["all"]

    cv_dir_path = Path(args.cv_dir).expanduser().resolve() if args.cv_dir else None
    effective_cv_mdc_id = ""
    if cv_dir_path is not None:
        cv_source_id = f"local:{cv_dir_path}"
    elif args.cv_mdc_id.strip():
        effective_cv_mdc_id = args.cv_mdc_id.strip()
        cv_source_id = f"mdc:{effective_cv_mdc_id}"
    elif os.environ.get("MDC_API_KEY", "").strip() or (
        downloads_dir / f"mdc_{DEFAULT_CV_MDC_DATASET_ID}.tar.gz"
    ).is_file():
        effective_cv_mdc_id = DEFAULT_CV_MDC_DATASET_ID
        cv_source_id = f"mdc:{effective_cv_mdc_id}"
    else:
        cv_source_id = f"hf:{args.cv_repo}"

    parsed_cv_splits = tuple(s.strip().lower() for s in args.cv_splits.split(",") if s.strip())
    if parsed_cv_splits:
        cv_splits = parsed_cv_splits
    elif cv_dir_path is not None or effective_cv_mdc_id:
        cv_splits = ("validated",)
    else:
        cv_splits = ("train", "dev")

    librivox_cache_dir = (
        Path(args.librivox_poetry_dir).expanduser().resolve()
        if args.librivox_poetry_dir.strip()
        else (downloads_dir / "librivox_poetry")
    )
    librivox_explicit = (
        [x.strip() for x in args.librivox_identifiers.split(",") if x.strip()]
        if args.librivox_identifiers.strip()
        else None
    )

    hf_home = os.environ.get("HF_HOME")
    ruaccent_workdir = (Path(hf_home) / "ruaccent") if hf_home else (cache_dir / "ruaccent")
    accentizer = TextAccentizer(
        enabled=not args.skip_ruaccent,
        model_size=args.ruaccent_model,
        device=args.ruaccent_device,
        threads=args.ruaccent_threads,
        workdir=ruaccent_workdir,
    )
    # Fail fast before downloading large datasets if RUAccent is misconfigured (and warm cache before spawn).
    accentizer.ensure_loaded()

    all_records: list[dict] = []
    dialog_refs: list[dict] = []
    hf_cache = Path(args.hf_cache_dir) if args.hf_cache_dir else None

    base_meta = {
        "audio_format": args.audio_format,
        "min_dur": args.min_dur,
        "max_dur": args.max_dur,
        "min_snr_db": args.min_snr_db,
        "runorm_model": args.runorm_model,
        "ruaccent_model": args.ruaccent_model,
        "skip_ruaccent": args.skip_ruaccent,
    }

    if "dialogs" in sources:
        dialogs_meta = {
            **base_meta,
            "max_hours": args.max_hours_per_source,
            "dialogs_emotions": dialogs_emotions_meta,
            "schema_v": 3,
        }
        cached = None if args.no_cache else load_source_cache(cache_dir, "dialogs", dialogs_meta, has_refs=True)
        if cached is not None:
            recs, refs = cached
            print(f"[dialogs] Loaded {len(recs)} clips, {len(refs)} voice refs from cache", flush=True)
        else:
            recs, refs = ingest_dialogs(
                audio_dir=audio_dir,
                audio_format=args.audio_format,
                accentizer=accentizer,
                min_dur=args.min_dur,
                max_dur=args.max_dur,
                min_snr_db=args.min_snr_db,
                max_hours=args.max_hours_per_source,
                hf_cache_dir=hf_cache,
                no_cache=args.no_cache,
                allowed_emotions=allowed_emotions,
                workers=num_workers,
            )
            save_source_cache(cache_dir, "dialogs", dialogs_meta, recs, refs=refs)
        all_records.extend(recs)
        dialog_refs = refs

    if "ruls" in sources:
        ruls_meta = {**base_meta, "max_hours": args.max_hours_per_source, "schema_v": 3}
        cached = None if args.no_cache else load_source_cache(cache_dir, "ruls", ruls_meta)
        if cached is not None:
            recs = cached[0]
            print(f"[ruls] Loaded {len(recs)} clips from cache", flush=True)
        else:
            recs = ingest_ruls(
                audio_dir=audio_dir,
                audio_format=args.audio_format,
                accentizer=accentizer,
                min_dur=args.min_dur,
                max_dur=args.max_dur,
                min_snr_db=args.min_snr_db,
                max_hours=args.max_hours_per_source,
                hf_cache_dir=hf_cache,
                no_cache=args.no_cache,
                workers=num_workers,
            )
            save_source_cache(cache_dir, "ruls", ruls_meta, recs)
        all_records.extend(recs)

    if "mailabs" in sources:
        if args.mailabs_dir:
            mailabs_meta = {
                **base_meta,
                "max_hours": args.max_hours_per_source,
                "mailabs_dir": str(Path(args.mailabs_dir).resolve()),
                "schema_v": 3,
            }
            cached = None if args.no_cache else load_source_cache(cache_dir, "mailabs", mailabs_meta)
            if cached is not None:
                recs = cached[0]
                print(f"[mailabs] Loaded {len(recs)} clips from cache", flush=True)
            else:
                recs = ingest_mailabs(
                    mailabs_dir=Path(args.mailabs_dir),
                    audio_dir=audio_dir,
                    audio_format=args.audio_format,
                    accentizer=accentizer,
                    min_dur=args.min_dur,
                    max_dur=args.max_dur,
                    min_snr_db=args.min_snr_db,
                    max_hours=args.max_hours_per_source,
                    workers=num_workers,
                )
                save_source_cache(cache_dir, "mailabs", mailabs_meta, recs)
            all_records.extend(recs)
        else:
            print("[mailabs] Skipping: pass --mailabs-dir /path/to/ru_RU to enable M-AILABS.", flush=True)

    if "common_voice" in sources:
        cv_meta = {
            **base_meta,
            "max_hours": args.max_cv_hours,
            "cv_source": cv_source_id,
            "cv_splits": list(cv_splits),
            "schema_v": 3,
        }
        cached = None if args.no_cache else load_source_cache(cache_dir, "common_voice", cv_meta)
        if cached is not None:
            recs = cached[0]
            print(f"[common_voice] Loaded {len(recs)} clips from cache ({cv_source_id})", flush=True)
        else:
            recs = ingest_common_voice(
                cv_repo=args.cv_repo,
                audio_dir=audio_dir,
                audio_format=args.audio_format,
                accentizer=accentizer,
                min_dur=args.min_dur,
                max_dur=args.max_dur,
                min_snr_db=args.min_snr_db,
                max_hours=args.max_cv_hours,
                hf_cache_dir=hf_cache,
                no_cache=args.no_cache,
                splits=cv_splits,
                cv_dir=cv_dir_path,
                cv_mdc_id=effective_cv_mdc_id,
                downloads_dir=downloads_dir,
                seed=args.seed,
                workers=num_workers,
            )
            save_source_cache(cache_dir, "common_voice", cv_meta, recs)
        all_records.extend(recs)

    if "librivox_poetry" in sources:
        lvp_asr_model = args.librivox_gigaam_model if args.librivox_asr_backend == "gigaam" else args.librivox_whisper_model
        lvp_meta = {
            **base_meta,
            "cache_dir": str(librivox_cache_dir),
            "discover": not args.librivox_no_discover,
            "identifiers": librivox_explicit or [],
            "max_hours": args.librivox_max_hours,
            "max_speaker_hours": args.librivox_max_speaker_hours,
            "asr_backend": args.librivox_asr_backend,
            "asr_model": lvp_asr_model,
            "schema_v": 4,
        }
        cached = None if args.no_cache else load_source_cache(cache_dir, "librivox_poetry", lvp_meta)
        if cached is not None:
            recs = cached[0]
            print(f"[librivox_poetry] Loaded {len(recs)} clips from cache", flush=True)
        else:
            recs = ingest_librivox_poetry(
                cache_dir=librivox_cache_dir,
                audio_dir=audio_dir,
                audio_format=args.audio_format,
                accentizer=accentizer,
                min_dur=args.min_dur,
                max_dur=args.max_dur,
                min_snr_db=args.min_snr_db,
                max_hours=args.librivox_max_hours,
                max_speaker_hours=args.librivox_max_speaker_hours,
                discover=not args.librivox_no_discover,
                explicit_identifiers=librivox_explicit,
                delay_s=args.librivox_delay,
                streams=args.librivox_streams,
                asr_backend=args.librivox_asr_backend,
                gigaam_model=args.librivox_gigaam_model,
                gigaam_batch_size=args.librivox_gigaam_batch_size,
                whisper_model=args.librivox_whisper_model,
                asr_device=args.librivox_asr_device,
                whisper_device=args.librivox_whisper_device,
                workers=num_workers,
            )
            save_source_cache(cache_dir, "librivox_poetry", lvp_meta, recs)
        all_records.extend(recs)

    eval_fleurs_rows: list[dict] = []
    if "fleurs_val" in sources:
        fleurs_meta = {
            "audio_format": args.audio_format,
            "runorm_model": args.runorm_model,
            "ruaccent_model": args.ruaccent_model,
            "skip_ruaccent": args.skip_ruaccent,
            "max_items": 300,
            "schema_v": 3,
        }
        cached = None if args.no_cache else load_source_cache(cache_dir, "fleurs_val", fleurs_meta)
        if cached is not None:
            eval_fleurs_rows = cached[0]
            print(f"[fleurs_val] Loaded {len(eval_fleurs_rows)} eval clips from cache", flush=True)
        else:
            eval_fleurs_rows = ingest_fleurs_eval(
                audio_dir=audio_dir,
                audio_format=args.audio_format,
                accentizer=accentizer,
            )
            save_source_cache(cache_dir, "fleurs_val", fleurs_meta, eval_fleurs_rows)
        write_jsonl(out_dir / "eval_fleurs.jsonl", eval_fleurs_rows)

    if not all_records:
        raise RuntimeError("No training records collected! Check --sources and network/HF access.")

    # Deduplicate against FLEURS eval texts if loaded.
    if eval_fleurs_rows:
        fleurs_keys = {dedup_key(r["text"]) for r in eval_fleurs_rows}
        before = len(all_records)
        all_records = [r for r in all_records if dedup_key(r["text"]) not in fleurs_keys]
        if before != len(all_records):
            print(f"[dedup] Dropped {before - len(all_records)} clips overlapping eval_fleurs.jsonl", flush=True)

    train_rows, val_rows, holdout_speakers = split_train_val(all_records, seed=args.seed)
    audit_rows = build_audit_20(val_rows + train_rows, seed=args.seed)

    # Strip auxiliary keys before writing final manifests matching upstream schema.
    def _clean_row(r: dict) -> dict:
        return {
            "id": r["id"],
            "audio_path": r["audio_path"],
            "text": r["text"],
            "speaker_id": r["speaker_id"],
            "gender": r["gender"],
            "source": r["source"],
            "snr_proxy_db": r["snr_proxy_db"],
        }

    n_train = write_jsonl(out_dir / "train.jsonl", (_clean_row(r) for r in train_rows))
    n_val = write_jsonl(out_dir / "val.jsonl", (_clean_row(r) for r in val_rows))
    n_audit = write_jsonl(out_dir / "audit_20.jsonl", (_clean_row(r) for r in audit_rows))
    if dialog_refs:
        write_jsonl(out_dir / "refs_dialogs.jsonl", dialog_refs)

    train_h = sum(r["duration_s"] for r in train_rows) / 3600.0
    val_h = sum(r["duration_s"] for r in val_rows) / 3600.0
    summary = {
        "pipeline_v": 2,
        "train_clips": n_train,
        "train_hours": round(train_h, 2),
        "val_clips": n_val,
        "val_hours": round(val_h, 2),
        "audit_clips": n_audit,
        "holdout_speakers": holdout_speakers,
        "sources": sorted(sources),
        "dialogs_emotions": dialogs_emotions_meta,
        "by_source_hours": {
            src: round(sum(r["duration_s"] for r in train_rows if r["source"] == src) / 3600.0, 2)
            for src in sorted({r["source"] for r in train_rows})
        },
        "by_gender_hours": {
            g: round(sum(r["duration_s"] for r in train_rows if r["gender"] == g) / 3600.0, 2)
            for g in sorted({r["gender"] for r in train_rows})
        },
    }
    if "common_voice" in sources:
        summary["cv_source"] = cv_source_id
        summary["cv_splits"] = list(cv_splits)
        summary["max_cv_hours"] = args.max_cv_hours
    if "librivox_poetry" in sources:
        summary["librivox_poetry_dir"] = str(librivox_cache_dir)
        summary["librivox_max_hours"] = args.librivox_max_hours
        summary["librivox_max_speaker_hours"] = args.librivox_max_speaker_hours
        summary["librivox_discover"] = not args.librivox_no_discover
    write_json_atomic(out_dir / "manifest_summary.json", summary)
    print(json.dumps(summary, ensure_ascii=False, indent=2), flush=True)


if __name__ == "__main__":
    main()
