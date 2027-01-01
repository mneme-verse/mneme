#!/usr/bin/env python3
"""Select clean declarative & poetry voice references from prepared train/dialog manifests.

Builds a curated `refs_poetry.jsonl` combining:
  1. Upgraded `dialogs` voices (Masha / Dima / Sveta) preferring `emotion == "poem"` and
     clean declarative endings (never `?`) so voice prompts don't inject rising question
     intonation into poetry recitation.
  2. Top Russian poetry readers from `librivox_poetry` (readers with sufficient training
     clips and highest SNR) so you can compare/bake genuine poetry-recitation voices.
"""

from __future__ import annotations

import argparse
import collections
import json
import statistics
import sys
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from ru_text import COMBINING_ACUTE


def score_poetry_ref(
    text: str,
    dur: float,
    snr: float,
    *,
    source: str = "dialogs",
    emotion: str = "",
) -> tuple[bool, float]:
    """Score a 4.5-8.0 s clip as a poetry voice prompt.

    Strongly prefers declarative sentences ending in `.` without `?` or `!`,
    containing explicit `\\u0301` stress marks, and close to ~6.2 s duration.
    """
    stripped = text.strip()
    if not stripped:
        return False, -1e9
    has_q = "?" in stripped
    has_excl = "!" in stripped
    has_ellipsis = "..." in stripped or "…" in stripped
    ends_period = stripped.endswith(".") and not has_ellipsis
    is_primary = (not has_q) and (not has_excl) and ends_period

    score = float(snr)
    if source == "dialogs":
        if emotion == "poem":
            score += 12.0
        elif emotion == "neutral":
            score += 4.0
    elif source == "librivox_poetry":
        score += 6.0

    if COMBINING_ACUTE in stripped:
        score += 3.0
    if has_q:
        score -= 25.0
    if has_excl:
        score -= 6.0
    if has_ellipsis:
        score -= 4.0

    # Ideal prompt length for NeuTTS Mini 1 voice encoder (~5.5-7.0 s).
    score -= 2.0 * abs(float(dur) - 6.2)
    return is_primary, score


def select_refs_from_rows(
    rows: list[dict[str, Any]],
    *,
    min_dur: float = 4.5,
    max_dur: float = 8.0,
    min_lvp_clips: int = 20,
    lvp_male: int = 2,
    lvp_female: int = 2,
    check_files: bool = True,
) -> list[dict[str, Any]]:
    """Pick best declarative/poetry reference per Dialogs speaker plus top LibriVox poetry readers."""
    by_spk: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    for r in rows:
        spk = str(r.get("speaker_id") or "").strip()
        if not spk:
            continue
        if check_files:
            ap = Path(str(r.get("audio_path") or ""))
            if not ap.is_file():
                continue
        by_spk[spk].append(r)

    def _best_clip_for_speaker(clips: list[dict[str, Any]], source: str) -> tuple[float, dict[str, Any]] | None:
        primary: list[tuple[float, dict[str, Any]]] = []
        fallback: list[tuple[float, dict[str, Any]]] = []
        for r in clips:
            dur = float(r.get("duration_s") or 0.0)
            if not (min_dur <= dur <= max_dur):
                continue
            text = str(r.get("text") or "").strip()
            if len(text.split()) < 6:
                continue
            snr = float(r.get("snr_proxy_db") or 20.0)
            emotion = str(r.get("emotion") or "").strip().lower()
            is_prim, sc = score_poetry_ref(text, dur, snr, source=source, emotion=emotion)
            if is_prim:
                primary.append((sc, r))
            fallback.append((sc, r))
        pool = primary if primary else fallback
        if not pool:
            return None
        pool.sort(key=lambda x: x[0], reverse=True)
        return pool[0]

    selected: list[dict[str, Any]] = []

    # 1. Dialogs voices (dima, masha, sveta) — sorted deterministically.
    dialog_spks = sorted(
        spk
        for spk, clips in by_spk.items()
        if any(str(c.get("source") or "") == "dialogs" for c in clips)
    )
    for spk in dialog_spks:
        d_clips = [c for c in by_spk[spk] if str(c.get("source") or "") == "dialogs"]
        best = _best_clip_for_speaker(d_clips, "dialogs")
        if best is None:
            continue
        _, rec = best
        selected.append(
            {
                "ref_id": f"{spk}_ref",
                "speaker_id": spk,
                "gender": str(rec.get("gender") or "unknown"),
                "source": "dialogs",
                "emotion": str(rec.get("emotion") or "neutral"),
                "audio_path": str(rec["audio_path"]),
                "text": str(rec["text"]),
                "duration_s": round(float(rec.get("duration_s") or 0.0), 3),
                "snr_proxy_db": round(float(rec.get("snr_proxy_db") or 0.0), 2),
            }
        )

    # 2. Top LibriVox poetry readers by gender (ranked by median speaker SNR + best clip score).
    lvp_candidates: dict[str, list[tuple[float, str, dict[str, Any]]]] = {"male": [], "female": []}
    for spk, clips in sorted(by_spk.items()):
        l_clips = [c for c in clips if str(c.get("source") or "") == "librivox_poetry"]
        if len(l_clips) < min_lvp_clips:
            continue
        genders = [str(c.get("gender") or "unknown") for c in l_clips]
        gender = collections.Counter(genders).most_common(1)[0][0]
        if gender not in lvp_candidates:
            continue
        best = _best_clip_for_speaker(l_clips, "librivox_poetry")
        if best is None:
            continue
        clip_score, rec = best
        med_snr = statistics.median(float(c.get("snr_proxy_db") or 20.0) for c in l_clips)
        # Reward well-represented, high-SNR readers.
        spk_score = med_snr + 0.5 * clip_score + min(len(l_clips), 300) * 0.02
        lvp_candidates[gender].append((spk_score, spk, rec))

    for gender, limit in (("male", lvp_male), ("female", lvp_female)):
        if limit <= 0:
            continue
        cands = sorted(lvp_candidates[gender], key=lambda x: x[0], reverse=True)
        for rank, (_, spk, rec) in enumerate(cands[:limit], start=1):
            short_name = f"poetry_{gender}_{rank}"
            selected.append(
                {
                    "ref_id": f"{short_name}_ref",
                    "speaker_id": short_name,
                    "orig_speaker_id": spk,
                    "gender": gender,
                    "source": "librivox_poetry",
                    "emotion": "poem",
                    "audio_path": str(rec["audio_path"]),
                    "text": str(rec["text"]),
                    "duration_s": round(float(rec.get("duration_s") or 0.0), 3),
                    "snr_proxy_db": round(float(rec.get("snr_proxy_db") or 0.0), 2),
                }
            )

    return selected


def main() -> None:
    ap = argparse.ArgumentParser(description="Select clean declarative & poetry voice references from train.jsonl.")
    ap.add_argument("--manifest", required=True, help="Path to prepared train.jsonl")
    ap.add_argument("--out", required=True, help="Output JSONL path (e.g. /work/data/refs_poetry.jsonl)")
    ap.add_argument("--min-dur", type=float, default=4.5)
    ap.add_argument("--max-dur", type=float, default=8.0)
    ap.add_argument("--min-lvp-clips", type=int, default=20)
    ap.add_argument("--lvp-male", type=int, default=2, help="Number of male LibriVox poetry readers to include")
    ap.add_argument("--lvp-female", type=int, default=2, help="Number of female LibriVox poetry readers to include")
    ap.add_argument("--dialogs-only", action="store_true", help="Only emit upgraded Dialogs voices (no LibriVox readers)")
    args = ap.parse_args()

    manifest_path = Path(args.manifest)
    if not manifest_path.is_file():
        raise FileNotFoundError(f"Manifest not found: {manifest_path}")

    rows = [json.loads(ln) for ln in manifest_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
    selected = select_refs_from_rows(
        rows,
        min_dur=args.min_dur,
        max_dur=args.max_dur,
        min_lvp_clips=args.min_lvp_clips,
        lvp_male=0 if args.dialogs_only else args.lvp_male,
        lvp_female=0 if args.dialogs_only else args.lvp_female,
        check_files=True,
    )
    if not selected:
        raise RuntimeError(f"No suitable reference clips found in {manifest_path}")

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = out_path.with_name(f".{out_path.name}.tmp")
    with tmp_path.open("w", encoding="utf-8") as fh:
        for rec in selected:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
    tmp_path.replace(out_path)

    print(f"[select-refs] Selected {len(selected)} voice references -> {out_path}:", flush=True)
    for rec in selected:
        print(
            f"  - {rec['ref_id']:18s} ({rec['gender']:6s}, {rec['source']:15s}, "
            f"emo={rec['emotion']:7s}, {rec['duration_s']:.2f}s, snr={rec['snr_proxy_db']:.1f}dB): "
            f"{rec['text'][:85]}",
            flush=True,
        )


if __name__ == "__main__":
    main()
