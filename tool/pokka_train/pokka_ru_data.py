#!/usr/bin/env python3
"""Shared Russian poetry dataset, stress-policy, Mimi-shard, and sampling helpers for Pokka 1.1.

All utilities in this module depend only on standard library + numpy (+ optional safetensors/torch)
so they can be unit-tested cleanly on CPU without a GPU or `pokka` wheel installed.
"""

from __future__ import annotations

import collections
import hashlib
import json
import math
import random
import re
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any, Callable, Iterable, Sequence

if TYPE_CHECKING:
    import numpy as np

ACUTE = "\u0301"
RU_VOWELS = frozenset("аеёиоуыэюяАЕЁИОУЫЭЮЯ")
RU_WORD_RE = re.compile(r"[А-Яа-яЁё]+(?:\u0301[А-Яа-яЁё]*)*")

# Pokka v5 Mimi constants (24 kHz mono, 12.5 Hz latent rate, 32-D continuous latents).
MIMI_SAMPLE_RATE = 24000
MIMI_FRAME_SAMPLES = 1920  # 80 ms per frame -> 12.5 Hz
MIMI_LATENT_DIM = 32
MIMI_MAX_FRAMES = 575  # 46.0 s upper bound (matches Pokka FRAME_BUCKETS[-1])

# Default pure-permissive source mix for Russian poetry fine-tuning.
# Excludes `dialogs` (OpenRAIL) by default when `pure_permissive=True` so fine-tuned
# weights stay strictly compatible with Apache-2.0 / CC-BY-4.0 / CC0 / Public Domain.
DEFAULT_SOURCE_WEIGHTS: dict[str, float] = {
    "librivox_poetry": 0.45,
    "ruls": 0.30,
    "common_voice": 0.25,
}
DEFAULT_EXCLUDE_PERMISSIVE: tuple[str, ...] = ("dialogs",)


def strip_stress_marks(text: str) -> str:
    """Remove combining acute accent marks (U+0301) while preserving `ё`/`Ё`."""
    return text.replace(ACUTE, "")


def normalize_ru_for_pokka(text: str) -> str:
    """Normalize Russian text for Pokka v5 while preserving combining acute (`\\u0301`)."""
    t = unicodedata.normalize("NFC", text)
    # Re-ensure combining acute stays attached only after Russian vowels (drop stray acutes).
    out: list[str] = []
    for ch in t:
        if ch == ACUTE:
            if out and out[-1] in RU_VOWELS and out[-1] not in ("ё", "Ё"):
                out.append(ch)
            continue
        out.append(ch)
    t = "".join(out)
    # Normalize common dash/quote/ellipsis variants and collapse whitespace.
    t = t.replace("\u00a0", " ").replace("\r\n", "\n").replace("\r", "\n")
    t = re.sub(r"[ \t]+", " ", t)
    t = re.sub(r"\n{3,}", "\n\n", t)
    return t.strip()


def apply_ru_stress_policy(
    text: str,
    rng: random.Random,
    *,
    full_prob: float = 0.85,
    partial_prob: float = 0.10,
    partial_word_keep: float = 0.50,
) -> tuple[str, str]:
    """Apply Russian stress-dropout augmentation to a pre-stressed transcript.

    Policy (default 85 / 10 / 5):
      - `full` (85%): keep all RUAccent `\\u0301` stress marks so the model strongly obeys
        explicit stress overrides on poetry & homographs (`за́мок`/`замо́к`, `це́пи`/`цепи́`).
      - `partial` (10%): keep `\\u0301` on ~50% of stressed words so mixed user input
        (where only tricky words have explicit stress) works seamlessly.
      - `plain` (5%): strip all `\\u0301` so unstressed fallback stays natural.

    Note: when encoding `plain` or dropped words via `PokkaV5Frontend`, Pokka's own
    unambiguous Wiktionary dictionary still adds safe stresses to plain words, matching
    inference behavior on plain Russian text!
    """
    if full_prob < 0 or partial_prob < 0 or full_prob + partial_prob > 1.0 + 1e-9:
        raise ValueError(
            f"Invalid stress probabilities: full_prob={full_prob}, partial_prob={partial_prob}"
        )
    if ACUTE not in text:
        return text, "plain"

    r = rng.random()
    if r < full_prob:
        return text, "full"
    if r < full_prob + partial_prob:
        def _maybe_drop(m: re.Match[str]) -> str:
            w = m.group(0)
            if ACUTE not in w:
                return w
            return w if rng.random() < partial_word_keep else strip_stress_marks(w)

        return RU_WORD_RE.sub(_maybe_drop, text), "partial"
    return strip_stress_marks(text), "plain"


def clip_key_from_record(rec: dict[str, Any]) -> str:
    """Stable unique key for a manifest record (for incremental shard reuse)."""
    cid = str(rec.get("clip_id") or rec.get("id") or "").strip()
    if cid:
        return cid
    ap = str(rec.get("audio_path") or "")
    spk = str(rec.get("speaker_id") or "")
    return hashlib.sha1(f"{spk}:{ap}".encode("utf-8")).hexdigest()[:16]


def filter_manifest_records(
    manifest_path: Path,
    *,
    exclude_sources: Iterable[str] = DEFAULT_EXCLUDE_PERMISSIVE,
    include_sources: Iterable[str] | None = None,
    min_dur_s: float = 1.5,
    max_dur_s: float = 25.0,
    require_audio_exists: bool = True,
) -> tuple[list[dict[str, Any]], dict[str, int]]:
    """Load a Mneme JSONL manifest (`train.jsonl` / `val.jsonl`) and filter cleanly."""
    excluded = {s.strip().lower() for s in exclude_sources if s.strip()}
    included = (
        {s.strip().lower() for s in include_sources if s.strip()}
        if include_sources is not None
        else None
    )
    stats: dict[str, int] = collections.Counter()
    kept: list[dict[str, Any]] = []
    seen_keys: set[str] = set()

    with manifest_path.open("r", encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            stats["total"] += 1
            rec = json.loads(line)
            src = str(rec.get("source") or "unknown").strip().lower()
            if included is not None and src not in included:
                stats["skip_source"] += 1
                continue
            if src in excluded:
                stats["skip_source"] += 1
                continue

            raw_dur = rec.get("duration_s")
            if raw_dur is None:
                raw_dur = rec.get("duration")
            dur: float | None = None
            if raw_dur is not None:
                dur = float(raw_dur)
                if dur < min_dur_s or dur > max_dur_s:
                    stats["skip_duration"] += 1
                    continue

            raw_text = str(rec.get("text") or "").strip()
            norm_text = normalize_ru_for_pokka(raw_text)
            if len(strip_stress_marks(norm_text)) < 2:
                stats["skip_text"] += 1
                continue

            audio_path = str(rec.get("audio_path") or "").strip()
            if not audio_path or (require_audio_exists and not Path(audio_path).is_file()):
                stats["skip_missing_audio"] += 1
                continue

            key = clip_key_from_record(rec)
            if key in seen_keys:
                stats["skip_dup"] += 1
                continue
            seen_keys.add(key)

            kept.append(
                {
                    "clip_key": key,
                    "speaker_id": str(rec.get("speaker_id") or f"{src}_spk"),
                    "source": src,
                    "gender": str(rec.get("gender") or "unknown").lower(),
                    "audio_path": audio_path,
                    "text": norm_text,
                    "duration_s": dur,
                }
            )
            stats["kept"] += 1
            stats[f"src:{src}"] += 1

    return kept, dict(stats)


def make_voice_prefix_samples(wave_24k: np.ndarray, clip_key: str) -> np.ndarray:
    """Deterministic 2.00–4.96 s (25–62 frame) voice prefix, matching Pokka's encode_mimi_v52.py."""
    import numpy as np

    seconds = 2.0 + (int(hashlib.sha256(clip_key.encode("utf-8")).hexdigest()[:8], 16) % 38) * 0.08
    n = min(len(wave_24k), round(seconds * MIMI_SAMPLE_RATE))
    return np.ascontiguousarray(wave_24k[:n], dtype=np.float32)


@dataclass(frozen=True)
class EncodedClipMeta:
    clip_key: str
    speaker_id: str
    source: str
    gender: str
    text: str
    duration_s: float
    shard_id: int
    local_idx: int
    n_frames: int
    voice_frames: int


class MimiShardWriter:
    """Writes Pokka-compatible fp16 Mimi latent shards (`shard_XXXXX.safetensors`) + `index.json`.

    Supports incremental/resumable encoding: existing valid shards and their clip keys are loaded
    on startup and skipped, while newly encoded clips are appended into new shard files.
    """

    def __init__(self, out_dir: Path, *, max_clips_per_shard: int = 2000):
        self.out_dir = Path(out_dir)
        self.out_dir.mkdir(parents=True, exist_ok=True)
        self.max_clips_per_shard = max(1, int(max_clips_per_shard))
        self.index_path = self.out_dir / "index.json"

        self.entries: list[dict[str, Any]] = []
        self.existing_keys: set[str] = set()
        self.next_shard_id: int = 0
        self.codec_hash: str | None = None

        self._buf_meta: list[dict[str, Any]] = []
        self._buf_latents: list[np.ndarray] = []
        self._buf_voices: list[np.ndarray] = []

        self._load_existing()

    def _load_existing(self) -> None:
        if not self.index_path.is_file():
            return
        try:
            data = json.loads(self.index_path.read_text(encoding="utf-8"))
        except Exception:
            return
        entries = data.get("clips") or []
        valid_entries: list[dict[str, Any]] = []
        max_shard = -1
        for e in entries:
            sid = int(e["shard_id"])
            if (self.out_dir / f"shard_{sid:05d}.safetensors").is_file():
                valid_entries.append(e)
                self.existing_keys.add(str(e["clip_key"]))
                if sid > max_shard:
                    max_shard = sid
        self.entries = valid_entries
        self.next_shard_id = max_shard + 1
        self.codec_hash = data.get("codec_hash")

    def has_clip(self, clip_key: str) -> bool:
        return clip_key in self.existing_keys

    def add(
        self,
        rec: dict[str, Any],
        latent_f32: np.ndarray,
        voice_f32: np.ndarray,
    ) -> None:
        import numpy as np

        lat = np.asarray(latent_f32, dtype=np.float32)
        voc = np.asarray(voice_f32, dtype=np.float32)
        if lat.ndim != 2 or lat.shape[1] != MIMI_LATENT_DIM or lat.shape[0] < 4:
            raise ValueError(f"Bad latent shape {lat.shape} for {rec.get('clip_key')}")
        if voc.ndim != 2 or voc.shape[1] != MIMI_LATENT_DIM or voc.shape[0] < 4:
            raise ValueError(f"Bad voice shape {voc.shape} for {rec.get('clip_key')}")
        if not (np.isfinite(lat).all() and np.isfinite(voc).all()):
            raise ValueError(f"Non-finite Mimi latent for {rec.get('clip_key')}")

        dur_val = rec.get("duration_s")
        if dur_val is None:
            dur_val = lat.shape[0] * MIMI_FRAME_SAMPLES / float(MIMI_SAMPLE_RATE)
        self._buf_meta.append(
            {
                "clip_key": str(rec["clip_key"]),
                "speaker_id": str(rec["speaker_id"]),
                "source": str(rec["source"]),
                "gender": str(rec.get("gender", "unknown")),
                "text": str(rec["text"]),
                "duration_s": round(float(dur_val), 3),
                "n_frames": int(lat.shape[0]),
                "voice_frames": int(voc.shape[0]),
            }
        )
        self._buf_latents.append(lat)
        self._buf_voices.append(voc)
        self.existing_keys.add(str(rec["clip_key"]))

        if len(self._buf_meta) >= self.max_clips_per_shard:
            self.flush()

    def flush(self) -> Path | None:
        if not self._buf_meta:
            return None
        import numpy as np
        from safetensors.numpy import save_file

        shard_id = self.next_shard_id
        lat_cat = np.concatenate(self._buf_latents, axis=0)
        voc_cat = np.concatenate(self._buf_voices, axis=0)

        lat_offsets = np.zeros(len(self._buf_latents) + 1, dtype=np.int64)
        voc_offsets = np.zeros(len(self._buf_voices) + 1, dtype=np.int64)
        cur_l = 0
        cur_v = 0
        for i, (la, vo) in enumerate(zip(self._buf_latents, self._buf_voices)):
            cur_l += la.shape[0]
            cur_v += vo.shape[0]
            lat_offsets[i + 1] = cur_l
            voc_offsets[i + 1] = cur_v

        lat_sum = lat_cat.sum(axis=0, dtype=np.float64).astype(np.float64)
        lat_sumsq = np.square(lat_cat, dtype=np.float64).sum(axis=0, dtype=np.float64)

        shard_path = self.out_dir / f"shard_{shard_id:05d}.safetensors"
        tmp_path = self.out_dir / f".shard_{shard_id:05d}.safetensors.tmp"
        save_file(
            {
                "latent": np.ascontiguousarray(lat_cat.astype(np.float16)),
                "latent_offsets": lat_offsets,
                "voice": np.ascontiguousarray(voc_cat.astype(np.float16)),
                "voice_offsets": voc_offsets,
                "sum": lat_sum,
                "sumsq": lat_sumsq,
            },
            str(tmp_path),
        )
        tmp_path.replace(shard_path)

        for local_idx, m in enumerate(self._buf_meta):
            entry = dict(m)
            entry["shard_id"] = shard_id
            entry["local_idx"] = local_idx
            self.entries.append(entry)

        self.next_shard_id += 1
        self._buf_meta.clear()
        self._buf_latents.clear()
        self._buf_voices.clear()
        self.save_index()
        return shard_path

    def save_index(self) -> None:
        by_src: dict[str, int] = collections.Counter()
        total_frames = 0
        speakers: set[str] = set()
        for e in self.entries:
            by_src[e["source"]] += 1
            total_frames += int(e["n_frames"])
            speakers.add(e["speaker_id"])

        payload = {
            "format": "mneme_pokka_mimi_v1",
            "sample_rate": MIMI_SAMPLE_RATE,
            "frame_samples": MIMI_FRAME_SAMPLES,
            "latent_dim": MIMI_LATENT_DIM,
            "codec_hash": self.codec_hash,
            "num_clips": len(self.entries),
            "num_shards": self.next_shard_id,
            "num_speakers": len(speakers),
            "total_hours": round(total_frames * MIMI_FRAME_SAMPLES / MIMI_SAMPLE_RATE / 3600.0, 3),
            "by_source_clips": dict(sorted(by_src.items())),
            "clips": self.entries,
        }
        tmp = self.index_path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        tmp.replace(self.index_path)


class MimiShardStore:
    """In-memory or LRU-cached reader for `MimiShardWriter` shards.

    At 180 h of 12.5 Hz fp16 `[T, 32]` latents, the entire dataset is only ~520 MB of RAM
    (latents + voice prefixes combined ~850 MB), so keeping all shards in RAM on a 64 GB host
    gives zero disk I/O latency during RTX 4090 training!
    """

    def __init__(self, shard_dir: Path, *, preload_ram: bool = True):
        self.shard_dir = Path(shard_dir)
        index_path = self.shard_dir / "index.json"
        if not index_path.is_file():
            raise FileNotFoundError(f"Missing Mimi shard index: {index_path}")
        self.meta = json.loads(index_path.read_text(encoding="utf-8"))
        self.clips: list[EncodedClipMeta] = [
            EncodedClipMeta(
                clip_key=str(e["clip_key"]),
                speaker_id=str(e["speaker_id"]),
                source=str(e["source"]),
                gender=str(e.get("gender", "unknown")),
                text=str(e["text"]),
                duration_s=float(e["duration_s"]),
                shard_id=int(e["shard_id"]),
                local_idx=int(e["local_idx"]),
                n_frames=int(e["n_frames"]),
                voice_frames=int(e["voice_frames"]),
            )
            for e in self.meta["clips"]
        ]
        self._shards: dict[int, dict[str, np.ndarray]] = {}
        if preload_ram:
            shard_ids = sorted({c.shard_id for c in self.clips})
            for sid in shard_ids:
                self._load_shard(sid)

    def _load_shard(self, shard_id: int) -> dict[str, np.ndarray]:
        if shard_id not in self._shards:
            from safetensors.numpy import load_file

            path = self.shard_dir / f"shard_{shard_id:05d}.safetensors"
            self._shards[shard_id] = load_file(str(path))
        return self._shards[shard_id]

    def get_latent(self, idx: int) -> np.ndarray:
        c = self.clips[idx]
        s = self._load_shard(c.shard_id)
        lo = int(s["latent_offsets"][c.local_idx])
        hi = int(s["latent_offsets"][c.local_idx + 1])
        return s["latent"][lo:hi]

    def get_voice(self, idx: int) -> np.ndarray:
        c = self.clips[idx]
        s = self._load_shard(c.shard_id)
        lo = int(s["voice_offsets"][c.local_idx])
        hi = int(s["voice_offsets"][c.local_idx + 1])
        return s["voice"][lo:hi]

    def __len__(self) -> int:
        return len(self.clips)


class SourceBalancedSpeakerSampler:
    """Samples `(target_idx, voice_prompt_idx)` pairs with configurable source shares.

    Key design choices for expressive Russian poetry TTS:
      1. **Source balancing:** upsamples `librivox_poetry` (default 45%) relative to prose
         (`ruls` 30%) and multi-speaker `common_voice` (25%) so poetic meter/cadence stays
         front-and-center without overfitting to a few readers.
      2. **Speaker balance within each source:** uses `n_clips ** speaker_power` (default 0.5,
         square-root smoothing) so prolific speakers do not drown out smaller poetry readers.
      3. **Cross-clip voice prompt pairing:** always draws the voice prompt from a DIFFERENT
         clip of the SAME speaker (when the speaker has >= 2 clips), preventing copy-paste
         leakage between prompt and target audio.
    """

    def __init__(
        self,
        clips: Sequence[EncodedClipMeta],
        *,
        source_weights: dict[str, float] | None = None,
        speaker_power: float = 0.5,
        min_target_frames: int = 12,
        max_target_frames: int = MIMI_MAX_FRAMES - 1,
    ):
        self.clips = list(clips)
        self.by_speaker: dict[str, list[int]] = collections.defaultdict(list)
        self.by_source_speakers: dict[str, dict[str, list[int]]] = collections.defaultdict(
            lambda: collections.defaultdict(list)
        )

        for idx, c in enumerate(self.clips):
            if c.n_frames < min_target_frames or c.n_frames > max_target_frames:
                continue
            self.by_speaker[c.speaker_id].append(idx)
            self.by_source_speakers[c.source][c.speaker_id].append(idx)

        if not self.by_source_speakers:
            raise ValueError("No eligible clips for SourceBalancedSpeakerSampler")

        sw_map = dict(DEFAULT_SOURCE_WEIGHTS if source_weights is None else source_weights)
        self.sources = sorted(self.by_source_speakers.keys())
        raw_sw = [max(0.0, float(sw_map.get(s, 0.1))) for s in self.sources]
        tot_sw = sum(raw_sw)
        if tot_sw <= 0:
            raw_sw = [1.0] * len(self.sources)
            tot_sw = float(len(self.sources))
        self.source_probs = [x / tot_sw for x in raw_sw]

        self.speaker_tables: dict[str, tuple[list[str], list[float]]] = {}
        for src, spk_map in self.by_source_speakers.items():
            spks = sorted(spk_map.keys())
            w = [math.pow(len(spk_map[s]), float(speaker_power)) for s in spks]
            tot_w = sum(w)
            self.speaker_tables[src] = (spks, [x / tot_w for x in w])

    def summary(self) -> dict[str, Any]:
        return {
            "sources": {
                src: {
                    "prob": round(float(p), 4),
                    "speakers": len(self.by_source_speakers[src]),
                    "clips": sum(len(v) for v in self.by_source_speakers[src].values()),
                }
                for src, p in zip(self.sources, self.source_probs)
            },
            "total_speakers": len(self.by_speaker),
            "total_clips": sum(len(v) for v in self.by_speaker.values()),
        }

    def sample_pair(self, rng: random.Random) -> tuple[int, int]:
        # 1. Pick source according to target shares.
        u = rng.random()
        acc = 0.0
        src = self.sources[-1]
        for s, p in zip(self.sources, self.source_probs):
            acc += float(p)
            if u <= acc:
                src = s
                break

        # 2. Pick speaker within source using smoothed speaker weights.
        spks, probs = self.speaker_tables[src]
        u2 = rng.random()
        acc2 = 0.0
        spk = spks[-1]
        for s, p in zip(spks, probs):
            acc2 += float(p)
            if u2 <= acc2:
                spk = s
                break

        # 3. Pick target clip and a different prompt clip from the same speaker.
        cand = self.by_source_speakers[src][spk]
        tgt_idx = cand[rng.randrange(len(cand))]
        all_spk = self.by_speaker[spk]
        if len(all_spk) > 1:
            others = [i for i in all_spk if i != tgt_idx]
            vp_idx = others[rng.randrange(len(others))] if others else tgt_idx
        else:
            vp_idx = tgt_idx
        return tgt_idx, vp_idx

    def sample_batch_indices(self, batch_size: int, rng: random.Random) -> list[tuple[int, int]]:
        return [self.sample_pair(rng) for _ in range(batch_size)]


def select_voice_prompt_crop(
    voice_latent: np.ndarray,
    rng: random.Random,
    *,
    min_frames: int = 25,
    max_frames: int = 62,
) -> np.ndarray:
    """Slice a 2.0–4.96 s (`25..62` frame) voice prompt latent slice cleanly."""
    t = voice_latent.shape[0]
    if t <= min_frames:
        return voice_latent
    hi = min(t, max_frames)
    n = rng.randint(min_frames, hi)
    start = rng.randint(0, t - n) if t > n else 0
    return voice_latent[start : start + n]


def build_voice_clips_npz(
    store: MimiShardStore,
    speaker_id: str,
    encode_text_fn: Callable[[str], Sequence[int]],
    out_path: Path,
    *,
    max_clips: int = 64,
    voice_init_frames: int = 62,
    min_clip_dur_s: float = 3.0,
    max_clip_dur_s: float = 12.0,
    seed: int = 42,
) -> dict[str, Any]:
    """Export a single speaker's clips to the exact `.npz` schema for `optimize_voice.py`.

    Schema expected by `bgub/pokka/post-training/optimize_voice.py`:
      - `voice_init`: float32 `(T_v, 32)` initial voice latent (target 62 frames = 4.96 s)
      - `n_clips`: int64 scalar
      - `lat_{i}`: float32 `(T_i, 32)` Mimi latents
      - `tok_{i}`: int64 `(L_i,)` Pokka v5 token IDs
    """
    import numpy as np

    candidates = [
        i
        for i, c in enumerate(store.clips)
        if c.speaker_id == speaker_id and min_clip_dur_s <= c.duration_s <= max_clip_dur_s
    ]
    if len(candidates) < 6:
        raise ValueError(
            f"Speaker {speaker_id!r} has only {len(candidates)} clips in "
            f"[{min_clip_dur_s}, {max_clip_dur_s}]s (need >= 6)"
        )

    # Pick the clip closest to 5.5 s as the voice_init anchor (and exclude it from training clips
    # so optimization generalizes beyond the anchor clip).
    anchor_idx = min(candidates, key=lambda i: abs(store.clips[i].duration_s - 5.5))
    anchor_lat = store.get_latent(anchor_idx).astype(np.float32)
    if anchor_lat.shape[0] >= voice_init_frames:
        voice_init = anchor_lat[:voice_init_frames].copy()
    else:
        voice_init = anchor_lat.copy()

    rest = [i for i in candidates if i != anchor_idx]
    rng = random.Random(seed)
    rng.shuffle(rest)
    picked = rest[:max_clips]

    arrays: dict[str, np.ndarray] = {
        "voice_init": np.ascontiguousarray(voice_init, dtype=np.float32),
        "n_clips": np.int64(len(picked)),
    }
    for out_i, idx in enumerate(picked):
        c = store.clips[idx]
        toks = np.asarray(list(encode_text_fn(c.text)), dtype=np.int64)
        arrays[f"lat_{out_i}"] = np.ascontiguousarray(store.get_latent(idx).astype(np.float32))
        arrays[f"tok_{out_i}"] = toks

    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    np.savez(str(out_path), **arrays)
    return {
        "speaker_id": speaker_id,
        "gender": store.clips[anchor_idx].gender,
        "source": store.clips[anchor_idx].source,
        "anchor_clip_key": store.clips[anchor_idx].clip_key,
        "voice_init_frames": int(voice_init.shape[0]),
        "n_clips": len(picked),
        "npz_path": str(out_path),
    }


def select_top_poetry_speakers(
    store: MimiShardStore,
    *,
    source: str = "librivox_poetry",
    min_clips: int = 20,
    min_clip_dur_s: float = 3.0,
    max_clip_dur_s: float = 12.0,
    per_gender: int = 2,
) -> list[dict[str, Any]]:
    """Pick top male & female `librivox_poetry` readers by clean clip count for voice presets."""
    by_spk: dict[str, list[EncodedClipMeta]] = collections.defaultdict(list)
    for c in store.clips:
        if c.source == source and min_clip_dur_s <= c.duration_s <= max_clip_dur_s:
            by_spk[c.speaker_id].append(c)

    by_gender: dict[str, list[tuple[int, str, float]]] = collections.defaultdict(list)
    for spk, items in by_spk.items():
        if len(items) < min_clips:
            continue
        g = items[0].gender
        total_dur = sum(x.duration_s for x in items)
        by_gender[g].append((len(items), spk, total_dur))

    selected: list[dict[str, Any]] = []
    for g in ("male", "female"):
        ranked = sorted(by_gender.get(g, []), key=lambda x: (-x[0], -x[2], x[1]))
        for rank_i, (cnt, spk, dur) in enumerate(ranked[:per_gender], 1):
            selected.append(
                {
                    "preset_name": f"ru_poetry_{g[0]}{rank_i}",
                    "speaker_id": spk,
                    "gender": g,
                    "eligible_clips": cnt,
                    "eligible_hours": round(dur / 3600.0, 3),
                }
            )
    return selected


def collate_pokka_batch(
    latents_list: Sequence[np.ndarray],
    voice_list: Sequence[np.ndarray],
    tokens_list: Sequence[Sequence[int]],
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, list[np.ndarray]]:
    """Pack variable-length Mimi latents & voice prompts into Pokka `TrainableTTS` batch tensors.

    CRITICAL Pokka invariant:
      `lat` is allocated to `max_t + 1` frames so EVEN the longest clip in the batch has a
      trailing `mask[:, T] == False` position for positive EOS supervision!
    """
    import numpy as np

    bsz = len(latents_list)
    if bsz == 0:
        raise ValueError("Empty batch")
    max_t = max(x.shape[0] for x in latents_list) + 1
    max_v = max(v.shape[0] for v in voice_list)

    lat = np.zeros((bsz, max_t, MIMI_LATENT_DIM), dtype=np.float32)
    mask = np.zeros((bsz, max_t), dtype=np.bool_)
    voice = np.zeros((bsz, max_v, MIMI_LATENT_DIM), dtype=np.float32)
    voice_counts = np.zeros((bsz,), dtype=np.int64)
    tokens: list[np.ndarray] = []

    for i, (la, vo, tok) in enumerate(zip(latents_list, voice_list, tokens_list)):
        t = la.shape[0]
        tv = vo.shape[0]
        lat[i, :t] = la.astype(np.float32, copy=False)
        mask[i, :t] = True
        voice[i, :tv] = vo.astype(np.float32, copy=False)
        voice_counts[i] = tv
        tokens.append(np.asarray(tok, dtype=np.int64))

    return lat, mask, voice, voice_counts, tokens
