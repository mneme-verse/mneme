#!/usr/bin/env python3
"""Web sherpa-onnx GigaAM-v4 hotword calibration runner.

Mirrors `web/sherpa/mneme_sherpa_worker.js` SentencePiece tokenization and
hotword encoding, with configurable global `hotwordsScore`, `beamSize`, and
per-phrase `:score` values for 1-char prepositions, content words, and
multi-word bigrams/trigrams.

Also provides `--probe-score-semantics` to empirically verify whether
sherpa-onnx treats `:score` as an override or additive delta relative to
global `hotwords_score`.
"""

from __future__ import annotations

import argparse
import json
import multiprocessing as mp
import re
import tarfile
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

import requests
import soundfile as sf

SHERPA_MODEL_ID = "sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28"
SHERPA_MODEL_URL = (
    f"https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/{SHERPA_MODEL_ID}.tar.bz2"
)


def ensure_sherpa_model(model_dir: Path) -> Path:
    target = model_dir / SHERPA_MODEL_ID
    if (target / "encoder.int8.onnx").exists() and (target / "tokens.txt").exists():
        return target
    model_dir.mkdir(parents=True, exist_ok=True)
    archive = model_dir / f"{SHERPA_MODEL_ID}.tar.bz2"
    if not archive.exists():
        print(f"Downloading {SHERPA_MODEL_URL}...")
        with requests.get(SHERPA_MODEL_URL, stream=True, timeout=300) as r:
            r.raise_for_status()
            tmp = archive.with_suffix(".tmp")
            with tmp.open("wb") as f:
                for chunk in r.iter_content(chunk_size=1024 * 1024):
                    if chunk:
                        f.write(chunk)
            tmp.replace(archive)
    print(f"Extracting {archive.name}...")
    with tarfile.open(archive, "r:bz2") as tf:
        tf.extractall(model_dir, filter="data")
    return target


def parse_tokens_table(tokens_path: Path) -> Dict[str, Any]:
    token_set = set()
    max_piece_len = 0
    has_word_start = False
    has_upper = False
    has_lower = False
    for raw in tokens_path.read_text(encoding="utf-8").splitlines():
        trimmed = raw.strip()
        if not trimmed:
            continue
        tok = re.split(r"[ \t]", trimmed, maxsplit=1)[0]
        if not tok or (tok.startswith("<") and tok.endswith(">")):
            continue
        token_set.add(tok)
        if len(tok) > max_piece_len:
            max_piece_len = len(tok)
        if tok.startswith("\u2581"):
            has_word_start = True
        if not has_upper and re.search(r"[A-ZА-ЯЁ]", tok):
            has_upper = True
        if not has_lower and re.search(r"[a-zа-яё]", tok):
            has_lower = True
    return {
        "token_set": token_set,
        "max_piece_len": max_piece_len,
        "has_word_start": has_word_start,
        "uppercase_only": has_upper and not has_lower,
    }


def flip_first_letter(term: str) -> str:
    t = term.strip()
    if not t:
        return ""
    ch = t[0]
    code = ord(ch)
    flipped = None
    if 0x61 <= code <= 0x7A:
        flipped = chr(code - 32)
    elif 0x41 <= code <= 0x5A:
        flipped = chr(code + 32)
    elif 0x0410 <= code <= 0x042F:
        flipped = chr(code + 0x20)
    elif 0x0430 <= code <= 0x044F:
        flipped = chr(code - 0x20)
    elif code == 0x0401:
        flipped = chr(0x0451)
    elif code == 0x0451:
        flipped = chr(0x0401)
    return (flipped + t[1:]) if flipped else ""


def tokenize_word_to_pieces(word: str, table: Dict[str, Any]) -> Optional[List[str]]:
    s = ("\u2581" + word) if table["has_word_start"] else word
    token_set = table["token_set"]
    max_len_tbl = table["max_piece_len"]
    pieces: List[str] = []
    pos = 0
    while pos < len(s):
        max_len = min(max_len_tbl, len(s) - pos)
        matched = None
        for ln in range(max_len, 0, -1):
            cand = s[pos : pos + ln]
            if cand in token_set:
                matched = cand
                break
        if matched is None:
            return None
        pieces.append(matched)
        pos += len(matched)
    return pieces


def encode_phrase_line(
    term: str,
    table: Dict[str, Any],
    word_score: Optional[float] = None,
    prep_score: Optional[float] = None,
    phrase_score: Optional[float] = None,
    use_per_phrase_scores: bool = False,
    global_score: Optional[float] = None,
) -> Optional[str]:
    words = [w for w in term.split() if w]
    if not words:
        return None
    token_set = table["token_set"]
    all_pieces: List[str] = []
    for w in words:
        pcs = tokenize_word_to_pieces(w, table)
        if not pcs:
            return None
        for p in pcs:
            if p not in token_set or p.startswith(":") or "/" in p:
                return None
            all_pieces.append(p)
    if len(all_pieces) < 2 or not all_pieces[0].startswith("\u2581"):
        return None
    line = " ".join(all_pieces)
    if use_per_phrase_scores:
        has_short = any(len(w) == 1 for w in words)
        if len(words) > 1:
            sc = prep_score if (has_short and prep_score is not None) else phrase_score
        else:
            sc = word_score
        if sc is not None:
            if sc <= 0:
                return None
            if global_score is None or abs(sc - global_score) > 1e-6:
                line = f"{line} :{sc:.2f}"
    return line


def encode_vocabulary_hotwords(
    terms: Sequence[str],
    table: Dict[str, Any],
    *,
    word_score: Optional[float] = None,
    prep_score: Optional[float] = None,
    phrase_score: Optional[float] = None,
    use_per_phrase_scores: bool = False,
    global_score: Optional[float] = None,
) -> str:
    if not table["has_word_start"] or not terms:
        return ""
    if global_score is not None and global_score <= 0:
        return ""
    seen = set()
    lines: List[str] = []
    for raw in terms:
        term = raw.strip()
        if not term or "/" in term or ":" in term:
            continue
        variants = [term.upper()] if table["uppercase_only"] else [term]
        if not table["uppercase_only"]:
            fl = flip_first_letter(term)
            if fl and fl != term:
                variants.append(fl)
        for v in variants:
            line = encode_phrase_line(
                v,
                table,
                word_score=word_score,
                prep_score=prep_score,
                phrase_score=phrase_score,
                use_per_phrase_scores=use_per_phrase_scores,
                global_score=global_score,
            )
            if line and line not in seen:
                seen.add(line)
                lines.append(line)
    return "\n".join(lines)


def create_recognizer(model_dir: Path, beam_size: int, hotwords_score: float, num_threads: int = 4):
    import sherpa_onnx

    return sherpa_onnx.OfflineRecognizer.from_transducer(
        encoder=str(model_dir / "encoder.int8.onnx"),
        decoder=str(model_dir / "decoder.onnx"),
        joiner=str(model_dir / "joiner.onnx"),
        tokens=str(model_dir / "tokens.txt"),
        num_threads=num_threads,
        sample_rate=16000,
        feature_dim=64,
        decoding_method="modified_beam_search",
        max_active_paths=beam_size,
        hotwords_score=hotwords_score,
        model_type="nemo_transducer",
    )


def probe_score_semantics(model_dir: Path, wav_path: Path) -> None:
    """Empirically checks whether `:score` overrides or adds to hotwords_score."""
    table = parse_tokens_table(model_dir / "tokens.txt")
    samples, sr = sf.read(str(wav_path), dtype="float32")
    if samples.ndim == 2:
        samples = samples.mean(axis=1)
    print(f"Probing sherpa-onnx :score semantics on {wav_path.name} ({len(samples)/sr:.1f}s)...")
    phrase = "доказательства"
    pcs = encode_phrase_line(phrase, table)
    if not pcs:
        print("Could not tokenize probe phrase")
        return
    cases_by_global = [
        (0.0, [("none", ""), ("colon_8.0", f"{pcs} :8.0")]),
        (
            2.0,
            [
                ("none", ""),
                ("no_suffix", pcs),
                ("colon_0.0", f"{pcs} :0.0"),
                ("colon_6.0", f"{pcs} :6.0"),
            ],
        ),
        (
            6.0,
            [
                ("none", ""),
                ("no_suffix", pcs),
                ("colon_0.0", f"{pcs} :0.0"),
                ("colon_2.0", f"{pcs} :2.0"),
            ],
        ),
    ]
    for global_sc, cases in cases_by_global:
        rec = create_recognizer(model_dir, beam_size=4, hotwords_score=global_sc, num_threads=2)
        for label, hw in cases:
            s = rec.create_stream(hotwords=hw) if hw else rec.create_stream()
            s.accept_waveform(sr, samples)
            rec.decode_stream(s)
            print(f"  global={global_sc} {label:10s} -> {s.result.text[:140]}")


def _sherpa_worker_fn(
    payload: Tuple[str, int, float, List[Tuple[str, str, str]]],
) -> List[Tuple[str, str, float]]:
    model_dir_str, beam, global_sc, items = payload
    rec = create_recognizer(Path(model_dir_str), beam, global_sc, num_threads=1)
    out: List[Tuple[str, str, float]] = []
    for job_id, wav_str, hw in items:
        pcm, sr = sf.read(wav_str, dtype="float32")
        if pcm.ndim == 2:
            pcm = pcm.mean(axis=1)
        t0 = time.perf_counter()
        stream = rec.create_stream(hotwords=hw) if hw else rec.create_stream()
        stream.accept_waveform(int(sr), pcm)
        rec.decode_stream(stream)
        dt_ms = (time.perf_counter() - t0) * 1000.0
        out.append((job_id, (stream.result.text or "").strip(), round(dt_ms, 2)))
    return out


def run_eval(args: argparse.Namespace) -> int:
    model_dir = ensure_sherpa_model(args.model_dir)
    if args.probe_wav:
        probe_score_semantics(model_dir, args.probe_wav)
        return 0

    table = parse_tokens_table(model_dir / "tokens.txt")
    manifest: Dict[str, Dict[str, Any]] = {}
    manifest_dir = args.manifest.parent
    for line in args.manifest.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        row = json.loads(line)
        manifest[row["clip_id"]] = row

    jobs: List[Dict[str, Any]] = []
    for line in args.jobs.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        j = json.loads(line)
        if j.get("mode", "offline") != "offline":
            continue
        if args.max_jobs > 0 and len(jobs) >= args.max_jobs:
            break
        jobs.append(j)

    configs: List[Dict[str, Any]] = []
    for line in args.configs.read_text(encoding="utf-8").splitlines():
        if line.strip():
            configs.append(json.loads(line))

    wav_paths: Dict[str, str] = {}
    for j in jobs:
        cid = j["clip_id"]
        if cid in wav_paths or cid not in manifest:
            continue
        wav_p = Path(manifest[cid]["wav_path"])
        if not wav_p.is_absolute():
            wav_p = manifest_dir / wav_p
        wav_paths[cid] = str(wav_p.resolve())

    args.out.parent.mkdir(parents=True, exist_ok=True)
    workers = max(1, int(args.workers))
    with args.out.open("w", encoding="utf-8") as fout:
        for cfg in configs:
            cfg_id = cfg["id"]
            beam = int(cfg.get("beam_size", 4))
            global_sc = float(cfg.get("hotwords_score", 1.5))
            use_pp = bool(cfg.get("use_per_phrase_scores", False))
            w_sc = cfg.get("word_score")
            p_sc = cfg.get("prep_score")
            ph_sc = cfg.get("phrase_score")
            t_cfg0 = time.perf_counter()

            # Build decode items; for unboosted (hotwords_score <= 0), decode
            # one job per unique clip_id (preferring ::clean) and replicate.
            valid_jobs = [j for j in jobs if j["clip_id"] in wav_paths]
            decode_items: List[Tuple[str, str, str]] = []
            unboosted = global_sc <= 0.0
            if unboosted:
                rep_by_clip: Dict[str, Dict[str, Any]] = {}
                for j in valid_jobs:
                    cid = j["clip_id"]
                    if cid not in rep_by_clip or j["id"].endswith("::clean"):
                        rep_by_clip[cid] = j
                for j in rep_by_clip.values():
                    decode_items.append((j["id"], wav_paths[j["clip_id"]], ""))
            else:
                for j in valid_jobs:
                    sched = j.get("vocab_schedule") or []
                    terms = sched[0].get("terms", []) if sched else []
                    hw = encode_vocabulary_hotwords(
                        terms,
                        table,
                        word_score=float(w_sc) if w_sc is not None else None,
                        prep_score=float(p_sc) if p_sc is not None else None,
                        phrase_score=float(ph_sc) if ph_sc is not None else None,
                        use_per_phrase_scores=use_pp,
                        global_score=global_sc,
                    )
                    decode_items.append((j["id"], wav_paths[j["clip_id"]], hw))

            by_job_id: Dict[str, Tuple[str, float]] = {}
            if workers > 1 and len(decode_items) >= 2 * workers:
                chunks = [decode_items[i::workers] for i in range(workers)]
                payloads = [(str(model_dir), beam, global_sc, ch) for ch in chunks if ch]
                ctx = mp.get_context("spawn")
                with ProcessPoolExecutor(max_workers=len(payloads), mp_context=ctx) as ex:
                    for part in ex.map(_sherpa_worker_fn, payloads):
                        for jid, text, dt_ms in part:
                            by_job_id[jid] = (text, dt_ms)
            else:
                rec = create_recognizer(model_dir, beam, global_sc, args.threads)
                for jid, wav_str, hw in decode_items:
                    pcm, sr = sf.read(wav_str, dtype="float32")
                    if pcm.ndim == 2:
                        pcm = pcm.mean(axis=1)
                    t0 = time.perf_counter()
                    stream = rec.create_stream(hotwords=hw) if hw else rec.create_stream()
                    stream.accept_waveform(int(sr), pcm)
                    rec.decode_stream(stream)
                    dt_ms = (time.perf_counter() - t0) * 1000.0
                    by_job_id[jid] = ((stream.result.text or "").strip(), round(dt_ms, 2))

            by_clip: Dict[str, Tuple[str, float]] = {}
            if unboosted:
                for jid, val in by_job_id.items():
                    by_clip[jid.split("::", 1)[0]] = val

            for j in valid_jobs:
                jid = j["id"]
                text, dt_ms = by_clip[j["clip_id"]] if unboosted else by_job_id[jid]
                fout.write(
                    json.dumps(
                        {
                            "config_id": cfg_id,
                            "job_id": jid,
                            "mode": "offline",
                            "transcript": text,
                            "decode_ms": dt_ms,
                        },
                        ensure_ascii=False,
                    )
                    + "\n"
                )
            fout.flush()
            note = f" ({len(decode_items)} unique decoded)" if unboosted else ""
            print(
                f"  [sherpa] {cfg_id}: {len(valid_jobs)} jobs{note} in "
                f"{time.perf_counter() - t_cfg0:.1f}s (workers={workers if (workers > 1 and len(decode_items) >= 2 * workers) else 1})",
                flush=True,
            )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--jobs", type=Path)
    parser.add_argument("--configs", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--max-jobs", type=int, default=0)
    parser.add_argument("--probe-wav", type=Path, default=None)
    args = parser.parse_args()
    if args.probe_wav is None and not (args.manifest and args.jobs and args.configs and args.out):
        parser.error("Provide --probe-wav or all of --manifest, --jobs, --configs, --out")
    return run_eval(args)


if __name__ == "__main__":
    raise SystemExit(main())
