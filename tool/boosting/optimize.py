#!/usr/bin/env python3
"""End-to-end boosting calibration optimizer for Native GigaAM-v4 & Web sherpa-onnx.

Workflow:
1. Encode all clips in `manifest.jsonl` once via `mneme_gigaam_eval encode`
   (both offline and 320 ms streaming encoder outputs cached as .enc files).
2. Run baselines (unboosted, current hardcoded defaults, beam=1..4 RTF checks).
3. Run gating ablation arms on `train` via Optuna TPE, selecting Pareto-optimal
   feasible candidates under hard anti-hallucination caps on `val`:
     - Arm A: static constants only (all gates = 0)
     - Arm B: + acoustic_floor
     - Arm C: + margin_gate
     - Arm D: + entropy_gate
     - Arm E: acoustic_floor + margin_gate (+ gate_ilm)
4. Compare shared RU+EN winner vs RU-only and EN-only specialists on `val`.
   Per-language defaults are recommended ONLY if accuracy improves > +0.5%.
5. Optionally sweep Web `sherpa-onnx` global `hotwords_score` and per-phrase
   `:score` weights on `train`/`val`.
6. Evaluate winners ONCE on the held-out `test` split (never tuned on `test`!).
"""

from __future__ import annotations

import argparse
import json
import math
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent


def run_cmd(cmd: List[str], cwd: Optional[Path] = None) -> None:
    import os

    env = os.environ.copy()
    env.setdefault("MNEME_SKIP_NATIVE_HOOK", "1")
    subprocess.check_call(cmd, cwd=str(cwd) if cwd else None, env=env)


def write_jsonl(path: Path, rows: List[Dict[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")


def read_score(report_path: Path) -> Dict[str, Any]:
    return json.loads(report_path.read_text(encoding="utf-8"))


def eval_configs(
    *,
    eval_bin: Path,
    model: Path,
    jobs: Path,
    cache_dir: Path,
    manifest: Path,
    configs: List[Dict[str, Any]],
    baseline_res: Optional[Path],
    work_dir: Path,
    tag: str,
    threads: int,
    max_sub_halluc: float,
    max_prep_halluc: float,
    max_common_reg: float,
) -> Tuple[Dict[str, Any], Path]:
    cfg_path = work_dir / f"configs_{tag}.jsonl"
    res_path = work_dir / f"results_{tag}.jsonl"
    score_path = work_dir / f"scores_{tag}.json"
    write_jsonl(cfg_path, configs)
    run_cmd(
        [
            str(eval_bin),
            "eval",
            "--model",
            str(model),
            "--jobs",
            str(jobs),
            "--cache-dir",
            str(cache_dir),
            "--configs",
            str(cfg_path),
            "--out",
            str(res_path),
            "--threads",
            str(threads),
        ]
    )
    score_cmd = [
        "dart",
        "run",
        str(SCRIPT_DIR / "dart_bridge.dart"),
        "score",
        "--manifest",
        str(manifest),
        "--results",
        str(res_path),
        "--out",
        str(score_path),
        "--max-sub-halluc",
        str(max_sub_halluc),
        "--max-prep-halluc",
        str(max_prep_halluc),
        "--max-common-reg",
        str(max_common_reg),
    ]
    if baseline_res is not None:
        score_cmd.extend(["--baseline", str(baseline_res)])
    run_cmd(score_cmd)
    return read_score(score_path), res_path


def _eval_unboosted_fast(
    *,
    eval_bin: Path,
    model: Path,
    jobs_path: Path,
    cache_dir: Path,
    out_res: Path,
    unboosted_cfg: Dict[str, Any],
    work_dir: Path,
    tag: str,
    threads: int,
) -> Path:
    """Evaluates unboosted (word_boost=0, phrase_boost=0) once per unique
    (clip_id, mode), preferring ::clean jobs, and replicates transcripts to all
    matching jobs in original order (bit-identical, ~3x faster)."""
    all_jobs = _read_jsonl(jobs_path)
    rep_by_key: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for j in all_jobs:
        key = (str(j["clip_id"]), str(j.get("mode", "offline")))
        if key not in rep_by_key or str(j["id"]).endswith("::clean"):
            rep_by_key[key] = j
    dedup_jobs_path = work_dir / f"jobs_unb_dedup_{tag}.jsonl"
    dedup_res_path = work_dir / f"results_unb_dedup_{tag}.jsonl"
    cfg_path = work_dir / f"cfg_unb_{tag}.jsonl"
    write_jsonl(dedup_jobs_path, list(rep_by_key.values()))
    write_jsonl(cfg_path, [unboosted_cfg])
    run_cmd(
        [
            str(eval_bin),
            "eval",
            "--model",
            str(model),
            "--jobs",
            str(dedup_jobs_path),
            "--cache-dir",
            str(cache_dir),
            "--configs",
            str(cfg_path),
            "--out",
            str(dedup_res_path),
            "--threads",
            str(threads),
        ]
    )
    by_key: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for row in _read_jsonl(dedup_res_path):
        cid = str(row["job_id"]).split("::", 1)[0]
        mode = str(row.get("mode", "offline"))
        by_key[(cid, mode)] = row
    out_rows: List[Dict[str, Any]] = []
    for j in all_jobs:
        key = (str(j["clip_id"]), str(j.get("mode", "offline")))
        src = by_key[key]
        out_rows.append(
            {
                "config_id": unboosted_cfg["id"],
                "job_id": j["id"],
                "mode": j.get("mode", "offline"),
                "transcript": src["transcript"],
                "decode_ms": src["decode_ms"],
            }
        )
    write_jsonl(out_res, out_rows)
    return out_res


def objective_from_bucket(
    b: Dict[str, Any],
    *,
    max_sub_halluc: float,
    max_prep_halluc: float,
    max_common_reg: float,
    tts_bucket: Optional[Dict[str, Any]] = None,
    max_tts_err_halluc: float = 0.05,
) -> Tuple[bool, float]:
    """Returns (feasible, scalar_score) prioritizing hard anti-hallucination caps."""
    clean_acc = float(b.get("clean_word_acc", 0.0))
    if int(b.get("rare_expected", 0)) > 0:
        rare_acc = float(b["rare_word_acc"])
    elif tts_bucket is not None and int(tts_bucket.get("rare_expected", 0)) > 0:
        rare_acc = float(tts_bucket["rare_word_acc"])
    else:
        rare_acc = clean_acc
    sub_rate = float(b.get("sub_hallucination_rate", 0.0))
    prep_rate = float(b.get("prep_hallucination_rate", 0.0))
    common_reg = float(b.get("common_word_regression", 0.0))
    tts_src = tts_bucket if tts_bucket is not None else b
    tts_err_targets = int(tts_src.get("tts_err_targets", 0))
    tts_err_rate = float(tts_src.get("tts_err_hallucination_rate", 0.0))

    penalty = 0.0
    if sub_rate > max_sub_halluc:
        penalty += 20.0 * (sub_rate - max_sub_halluc)
    if prep_rate > max_prep_halluc:
        penalty += 20.0 * (prep_rate - max_prep_halluc)
    if common_reg > max_common_reg:
        penalty += 15.0 * (common_reg - max_common_reg)
    if tts_err_targets > 0 and tts_err_rate > max_tts_err_halluc:
        penalty += 5.0 * (tts_err_rate - max_tts_err_halluc)

    feasible = (
        sub_rate <= max_sub_halluc
        and prep_rate <= max_prep_halluc
        and common_reg <= max_common_reg
        and (tts_err_targets == 0 or tts_err_rate <= max_tts_err_halluc)
    )
    # Maximize clean accuracy + rare-word recovery while penalizing cap breaches heavily.
    score = (0.65 * clean_acc + 0.35 * rare_acc) - 0.15 * sub_rate - 0.05 * prep_rate - penalty
    return feasible, score


def run_arm_optuna(
    arm_name: str,
    *,
    n_trials: int,
    eval_bin: Path,
    model: Path,
    train_jobs: Path,
    cache_dir: Path,
    manifest: Path,
    baseline_res: Path,
    work_dir: Path,
    threads: int,
    human_bucket_key: str,
    tts_bucket_key: str,
    max_sub_halluc: float,
    max_prep_halluc: float,
    max_common_reg: float,
    seed: int = 20261229,
) -> Dict[str, Any]:
    import optuna

    optuna.logging.set_verbosity(optuna.logging.WARNING)
    # Deterministic seed offset independent of PYTHONHASHSEED.
    arm_seed = seed + sum((i + 1) * ord(ch) for i, ch in enumerate(arm_name)) % 1000
    sampler = optuna.samplers.TPESampler(seed=arm_seed)

    # Batch trials in groups of 8 so every single eval call stays well under 600s.
    batch_size = 8
    ckpt_path = work_dir / f"arm_{arm_name}.json"
    best_cfg: Optional[Dict[str, Any]] = None
    best_val = -1e9
    best_feasible = False
    best_metrics: Dict[str, Any] = {}
    all_records: List[Dict[str, Any]] = []

    study = optuna.create_study(direction="maximize", sampler=sampler)
    distributions: Dict[str, Any] = {
        "beam_size": optuna.distributions.CategoricalDistribution([2, 3]),
        "word_boost": optuna.distributions.FloatDistribution(0.2, 1.8),
        "phrase_boost": optuna.distributions.FloatDistribution(0.0, 1.0),
        "min_word_boost": optuna.distributions.FloatDistribution(0.5, 4.0),
        "bigram_bonus": optuna.distributions.FloatDistribution(0.0, 1.2),
        "ilm_weight": optuna.distributions.FloatDistribution(0.0, 0.7),
    }
    if arm_name in ("arm_b_floor", "arm_e_floor_margin"):
        distributions["acoustic_floor"] = optuna.distributions.FloatDistribution(1.5, 8.0)
    if arm_name in ("arm_f_cont_floor", "arm_g_intra_floor", "arm_h_cont_floor_margin"):
        distributions["acoustic_floor"] = optuna.distributions.FloatDistribution(1.0, 6.0)
        distributions["continuation_floor_delta"] = optuna.distributions.FloatDistribution(0.5, 8.0)
    if arm_name in ("arm_c_margin", "arm_e_floor_margin", "arm_h_cont_floor_margin"):
        distributions["margin_gate"] = optuna.distributions.FloatDistribution(0.3, 4.0)
    if arm_name == "arm_h_cont_floor_margin":
        distributions["continuation_intra_only"] = optuna.distributions.CategoricalDistribution([True, False])
    if arm_name == "arm_d_entropy":
        distributions["entropy_gate"] = optuna.distributions.FloatDistribution(0.05, 0.6)
    if arm_name != "arm_a_static":
        distributions["gate_ilm"] = optuna.distributions.CategoricalDistribution([True, False])

    if ckpt_path.exists():
        prev = json.loads(ckpt_path.read_text(encoding="utf-8"))
        prev_recs = prev.get("all_records") or []
        for rec in prev_recs:
            c = rec["cfg"]
            params = {k: c[k] for k in distributions if k in c}
            if "continuation_floor_delta" in distributions and "continuation_floor" in c and "acoustic_floor" in c:
                delta = round(float(c["continuation_floor"]) - float(c["acoustic_floor"]), 3)
                params["continuation_floor_delta"] = min(8.0, max(0.5, delta))
            study.add_trial(
                optuna.trial.create_trial(
                    params=params,
                    distributions=distributions,
                    value=float(rec["objective"]),
                )
            )
            all_records.append(rec)
            feas = bool(rec["feasible"])
            obj = float(rec["objective"])
            if (feas and not best_feasible) or (feas == best_feasible and obj > best_val):
                best_feasible = feas
                best_val = obj
                best_cfg = c
                best_metrics = rec.get("metrics", {})
        if all_records:
            print(f"  [{arm_name}] resumed from {len(all_records)}/{n_trials} checkpointed trials", flush=True)

    done = len(all_records)

    def _snapshot() -> Dict[str, Any]:
        return {
            "arm": arm_name,
            "completed_trials": done,
            "best_cfg": best_cfg,
            "best_feasible": best_feasible,
            "best_objective": best_val,
            "best_train_metrics": best_metrics,
            "all_records": all_records,
            "top_candidates": sorted(
                all_records,
                key=lambda r: (1 if r["feasible"] else 0, r["objective"]),
                reverse=True,
            )[:5],
        }

    while done < n_trials:
        cur_n = min(batch_size, n_trials - done)
        trials = [study.ask() for _ in range(cur_n)]
        cfgs: List[Dict[str, Any]] = []
        for idx, tr in enumerate(trials):
            cfg: Dict[str, Any] = {
                "id": f"{arm_name}_t{done + idx:03d}",
                # Restrict search to beam=2..3 to stay within the <= +15-20% mobile RTF budget.
                "beam_size": tr.suggest_categorical("beam_size", [2, 3]),
                "word_boost": round(tr.suggest_float("word_boost", 0.2, 1.8), 3),
                "phrase_boost": round(tr.suggest_float("phrase_boost", 0.0, 1.0), 3),
                "min_word_boost": round(tr.suggest_float("min_word_boost", 0.5, 4.0), 3),
                "bigram_bonus": round(tr.suggest_float("bigram_bonus", 0.0, 1.2), 3),
                "ilm_weight": round(tr.suggest_float("ilm_weight", 0.0, 0.7), 3),
                "ilm_mode": 0,
                "acoustic_floor": 0.0,
                "continuation_floor": 0.0,
                "continuation_intra_only": False,
                "margin_gate": 0.0,
                "entropy_gate": 0.0,
                "gate_ilm": True,
            }
            if arm_name in ("arm_b_floor", "arm_e_floor_margin"):
                cfg["acoustic_floor"] = round(tr.suggest_float("acoustic_floor", 1.5, 8.0), 3)
            if arm_name in ("arm_f_cont_floor", "arm_g_intra_floor", "arm_h_cont_floor_margin"):
                af = round(tr.suggest_float("acoustic_floor", 1.0, 6.0), 3)
                delta = round(tr.suggest_float("continuation_floor_delta", 0.5, 8.0), 3)
                cfg["acoustic_floor"] = af
                cfg["continuation_floor"] = round(af + delta, 3)
            if arm_name == "arm_g_intra_floor":
                cfg["continuation_intra_only"] = True
            if arm_name == "arm_h_cont_floor_margin":
                cfg["continuation_intra_only"] = tr.suggest_categorical("continuation_intra_only", [True, False])
            if arm_name in ("arm_c_margin", "arm_e_floor_margin", "arm_h_cont_floor_margin"):
                cfg["margin_gate"] = round(tr.suggest_float("margin_gate", 0.3, 4.0), 3)
            if arm_name == "arm_d_entropy":
                cfg["entropy_gate"] = round(tr.suggest_float("entropy_gate", 0.05, 0.6), 3)
            if arm_name != "arm_a_static":
                cfg["gate_ilm"] = tr.suggest_categorical("gate_ilm", [True, False])
            cfgs.append(cfg)

        scores, _ = eval_configs(
            eval_bin=eval_bin,
            model=model,
            jobs=train_jobs,
            cache_dir=cache_dir,
            manifest=manifest,
            configs=cfgs,
            baseline_res=baseline_res,
            work_dir=work_dir,
            tag=f"{arm_name}_b{done:03d}",
            threads=threads,
            max_sub_halluc=max_sub_halluc,
            max_prep_halluc=max_prep_halluc,
            max_common_reg=max_common_reg,
        )
        for tr, cfg in zip(trials, cfgs):
            buckets = scores.get(cfg["id"], {}).get("buckets", {})
            b_human = buckets.get(human_bucket_key, {})
            b_tts = buckets.get(tts_bucket_key, {})
            feasible, obj = objective_from_bucket(
                b_human,
                max_sub_halluc=max_sub_halluc,
                max_prep_halluc=max_prep_halluc,
                max_common_reg=max_common_reg,
                tts_bucket=b_tts,
            )
            study.tell(tr, obj)
            all_records.append(
                {"cfg": cfg, "feasible": feasible, "objective": obj, "metrics": b_human, "tts_metrics": b_tts}
            )
            if (feasible and not best_feasible) or (feasible == best_feasible and obj > best_val):
                best_feasible = feasible
                best_val = obj
                best_cfg = cfg
                best_metrics = b_human
        done += cur_n
        ckpt_path.write_text(json.dumps(_snapshot(), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(
            f"  [{arm_name}] {done}/{n_trials} trials | best={'OK' if best_feasible else 'CAP'} "
            f"obj={best_val:.4f} acc={best_metrics.get('clean_word_acc', 0):.4f} "
            f"sub={best_metrics.get('sub_hallucination_rate', 0):.4f} "
            f"prep={best_metrics.get('prep_hallucination_rate', 0):.4f}",
            flush=True,
        )

    return _snapshot()


def _extract_unboosted(res_path: Path, out_path: Path, cfg_id: str) -> Path:
    needle = f'"config_id": "{cfg_id}"'
    needle_compact = f'"config_id":"{cfg_id}"'
    lines = [
        ln
        for ln in res_path.read_text(encoding="utf-8").splitlines()
        if needle in ln or needle_compact in ln
    ]
    out_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return out_path


def _read_jsonl(path: Path) -> List[Dict[str, Any]]:
    return [json.loads(ln) for ln in path.read_text(encoding="utf-8").splitlines() if ln.strip()]


def _build_stratified_jobs(
    manifest: Path,
    full_jobs: Path,
    out_jobs: Path,
    split: str,
    target_clips: int,
    seed: int = 20261229,
) -> Path:
    import random

    rows = [r for r in _read_jsonl(manifest) if r.get("split") == split]
    buckets: Dict[Tuple[str, str, bool], List[str]] = {}
    for r in rows:
        key = (str(r.get("language")), str(r.get("layer")), r.get("error_type") == "clean")
        buckets.setdefault(key, []).append(str(r["clip_id"]))
    rng = random.Random(seed)
    for vals in buckets.values():
        vals.sort()
        rng.shuffle(vals)
    chosen: set[str] = set()
    keys = sorted(buckets.keys())
    if target_clips <= 0 or target_clips >= len(rows):
        chosen = {str(r["clip_id"]) for r in rows}
    else:
        per_bucket = max(1, target_clips // max(1, len(keys)))
        for k in keys:
            chosen.update(buckets[k][:per_bucket])
        # Fill remainder round-robin across buckets.
        idx = per_bucket
        while len(chosen) < target_clips:
            added = False
            for k in keys:
                if idx < len(buckets[k]):
                    chosen.add(buckets[k][idx])
                    added = True
                    if len(chosen) >= target_clips:
                        break
            if not added:
                break
            idx += 1
    kept = [j for j in _read_jsonl(full_jobs) if j.get("clip_id") in chosen]
    write_jsonl(out_jobs, kept)
    print(f"Built stratified subset {out_jobs.name}: {len(chosen)} clips, {len(kept)} jobs")
    return out_jobs


def run_sherpa_sweep(
    *,
    manifest: Path,
    jobs_dir: Path,
    work_dir: Path,
    threads: int,
    max_sub_halluc: float,
    max_prep_halluc: float,
    max_common_reg: float,
    sherpa_screen_clips: int = 32,
    sherpa_val_clips: int = 80,
    sherpa_test_clips: int = 80,
    max_new_configs: int = 0,
    sherpa_phase: str = "all",
) -> Optional[Dict[str, Any]]:
    model_dir = work_dir.parent / "sherpa_models"
    sherpa_cache = work_dir / "sherpa_cache"
    sherpa_cache.mkdir(parents=True, exist_ok=True)
    # Every boosted config uses hotwords_score > 0 (sherpa-onnx v2.0.4 ignores
    # per-phrase :score overrides when global hotwords_score <= 0).
    sherpa_cfgs = [
        {"id": "sherpa_unboosted", "beam_size": 4, "hotwords_score": 0.0, "use_per_phrase_scores": False},
        {"id": "sherpa_cur_1.5", "beam_size": 4, "hotwords_score": 1.5, "use_per_phrase_scores": False},
        {"id": "sherpa_g_0.8", "beam_size": 4, "hotwords_score": 0.8, "use_per_phrase_scores": False},
        {"id": "sherpa_g_1.0", "beam_size": 4, "hotwords_score": 1.0, "use_per_phrase_scores": False},
        {"id": "sherpa_g_1.2", "beam_size": 4, "hotwords_score": 1.2, "use_per_phrase_scores": False},
        {"id": "sherpa_g_1.0_b3", "beam_size": 3, "hotwords_score": 1.0, "use_per_phrase_scores": False},
        {"id": "sherpa_pp_noprep_1.0", "beam_size": 4, "hotwords_score": 1.0, "use_per_phrase_scores": True, "word_score": 1.0, "prep_score": 0.0, "phrase_score": 1.0},
        {"id": "sherpa_pp_conservative", "beam_size": 4, "hotwords_score": 1.0, "use_per_phrase_scores": True, "word_score": 1.0, "prep_score": 0.4, "phrase_score": 1.2},
        {"id": "sherpa_pp_balanced", "beam_size": 4, "hotwords_score": 1.0, "use_per_phrase_scores": True, "word_score": 1.2, "prep_score": 0.5, "phrase_score": 1.5},
    ]

    def _count_offline_jobs(jobs_p: Path) -> int:
        return sum(1 for j in _read_jsonl(jobs_p) if j.get("mode", "offline") == "offline")

    def _count_lines(path: Path) -> int:
        if not path.exists():
            return -1
        return sum(1 for ln in path.read_text(encoding="utf-8").splitlines() if ln.strip())

    def _ensure_offline_subset(full_jobs: Path, out_jobs: Path, split: str, target_clips: int, seed: int) -> Path:
        if target_clips <= 0:
            if not out_jobs.exists():
                write_jsonl(out_jobs, [j for j in _read_jsonl(full_jobs) if j.get("mode", "offline") == "offline"])
            return out_jobs
        if not out_jobs.exists():
            _build_stratified_jobs(manifest, full_jobs, out_jobs, split, target_clips, seed=seed)
            write_jsonl(out_jobs, [j for j in _read_jsonl(out_jobs) if j.get("mode", "offline") == "offline"])
        return out_jobs

    def _run_and_score(cfgs: List[Dict[str, Any]], jobs_p: Path, tag: str) -> Optional[Dict[str, Any]]:
        expected_n = _count_offline_jobs(jobs_p)
        per_cfg_paths: List[Path] = []
        ran_new = 0
        missing = 0
        for c in cfgs:
            cid = c["id"]
            c_res = sherpa_cache / f"sherpa_{tag}_{cid}.jsonl"
            if _count_lines(c_res) == expected_n:
                print(f"  [sherpa] reusing cached {c_res.name} ({expected_n} jobs)", flush=True)
                per_cfg_paths.append(c_res)
                continue
            if max_new_configs > 0 and ran_new >= max_new_configs:
                missing += 1
                continue
            c_cfg = sherpa_cache / f"cfg_{tag}_{cid}.jsonl"
            write_jsonl(c_cfg, [c])
            run_cmd(
                [
                    sys.executable,
                    str(SCRIPT_DIR / "sherpa_eval.py"),
                    "--model-dir",
                    str(model_dir),
                    "--manifest",
                    str(manifest),
                    "--jobs",
                    str(jobs_p),
                    "--configs",
                    str(c_cfg),
                    "--out",
                    str(c_res),
                    "--threads",
                    str(threads),
                    "--workers",
                    "4",
                ]
            )
            ran_new += 1
            per_cfg_paths.append(c_res)

        if missing > 0:
            print(
                f"  [sherpa:{tag}] ran {ran_new} new config(s); {missing} remaining — re-run to continue.",
                flush=True,
            )
            return None

        res_p = work_dir / f"sherpa_{tag}_results.jsonl"
        unb_p = work_dir / f"sherpa_unboosted_{tag}.jsonl"
        sc_p = work_dir / f"sherpa_{tag}_scores.json"
        merged_lines: List[str] = []
        for p in per_cfg_paths:
            merged_lines.extend(ln for ln in p.read_text(encoding="utf-8").splitlines() if ln.strip())
        res_p.write_text("\n".join(merged_lines) + "\n", encoding="utf-8")
        _extract_unboosted(res_p, unb_p, "sherpa_unboosted")
        run_cmd(
            [
                "dart",
                "run",
                str(SCRIPT_DIR / "dart_bridge.dart"),
                "score",
                "--manifest",
                str(manifest),
                "--results",
                str(res_p),
                "--baseline",
                str(unb_p),
                "--out",
                str(sc_p),
                "--max-sub-halluc",
                str(max_sub_halluc),
                "--max-prep-halluc",
                str(max_prep_halluc),
                "--max-common-reg",
                str(max_common_reg),
            ]
        )
        return read_score(sc_p)

    def _rank_sherpa(scores: Dict[str, Any], cfg: Dict[str, Any]) -> Tuple[int, float]:
        buckets = scores.get(cfg["id"], {}).get("buckets", {})
        b_human = buckets.get("val::human::offline", {})
        b_tts = buckets.get("val::tts::offline", {})
        feas, obj = objective_from_bucket(
            b_human,
            max_sub_halluc=max_sub_halluc,
            max_prep_halluc=max_prep_halluc,
            max_common_reg=max_common_reg,
            tts_bucket=b_tts,
        )
        return (1 if feas else 0), obj

    def _want_phase(name: str) -> bool:
        return sherpa_phase == "all" or sherpa_phase == name

    summary_p = work_dir / "sherpa_summary.json"
    existing = json.loads(summary_p.read_text(encoding="utf-8")) if summary_p.exists() else {}
    screen_scores = existing.get("screen_scores")
    val_scores = existing.get("val_scores")
    test_scores = existing.get("test_scores")
    sherpa_winner = existing.get("winner")
    finalists_p = work_dir / "sherpa_finalists.json"

    val_jobs_full = jobs_dir / "jobs_val.jsonl"
    if _want_phase("screen"):
        if sherpa_screen_clips > 0:
            screen_jobs = _ensure_offline_subset(
                val_jobs_full,
                jobs_dir / "jobs_val_sherpa_screen.jsonl",
                "val",
                sherpa_screen_clips,
                seed=20261231,
            )
            res_sc = _run_and_score(sherpa_cfgs, screen_jobs, "val_screen")
            if res_sc is None:
                return None
            screen_scores = res_sc
            screen_ranked = sorted(
                [(_rank_sherpa(screen_scores, c), c) for c in sherpa_cfgs if c["id"] != "sherpa_unboosted"],
                key=lambda x: (x[0][0], x[0][1]),
                reverse=True,
            )
            finalist_cfgs = [sherpa_cfgs[0], sherpa_cfgs[1]]
            seen_ids = {c["id"] for c in finalist_cfgs}
            # Ensure best global-only, best per-phrase :score, and top-3 enter val.
            for _, c in screen_ranked[:3]:
                if c["id"] not in seen_ids:
                    finalist_cfgs.append(c)
                    seen_ids.add(c["id"])
            for pred in (
                lambda c: not c.get("use_per_phrase_scores", False),
                lambda c: bool(c.get("use_per_phrase_scores", False)),
            ):
                for _, c in screen_ranked:
                    if pred(c) and c["id"] not in seen_ids:
                        finalist_cfgs.append(c)
                        seen_ids.add(c["id"])
                        break
        else:
            screen_scores = None
            finalist_cfgs = sherpa_cfgs
        finalists_p.write_text(json.dumps(finalist_cfgs, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    if _want_phase("val"):
        val_jobs_sub = _ensure_offline_subset(
            val_jobs_full,
            jobs_dir / "jobs_val_sherpa_val.jsonl",
            "val",
            sherpa_val_clips,
            seed=20261232,
        )
        finalist_cfgs = json.loads(finalists_p.read_text(encoding="utf-8")) if finalists_p.exists() else sherpa_cfgs
        res_val = _run_and_score(finalist_cfgs, val_jobs_sub, "val")
        if res_val is None:
            return None
        val_scores = res_val
        ranked = sorted(
            [(_rank_sherpa(val_scores, c), c) for c in finalist_cfgs if c["id"] != "sherpa_unboosted"],
            key=lambda x: (x[0][0], x[0][1]),
            reverse=True,
        )
        sherpa_winner = ranked[0][1]

    if _want_phase("test"):
        if not sherpa_winner:
            raise RuntimeError("Cannot run sherpa test phase before val winner is selected")
        test_jobs_sub = _ensure_offline_subset(
            jobs_dir / "jobs_test.jsonl",
            jobs_dir / "jobs_test_sherpa_test.jsonl",
            "test",
            sherpa_test_clips,
            seed=20261233,
        )
        test_cfgs = [sherpa_cfgs[0], sherpa_cfgs[1]]
        if sherpa_winner["id"] not in {c["id"] for c in test_cfgs}:
            test_cfgs.append(sherpa_winner)
        res_test = _run_and_score(test_cfgs, test_jobs_sub, "test")
        if res_test is None:
            return None
        test_scores = res_test

    return {
        "winner": sherpa_winner,
        "screen_scores": screen_scores,
        "val_scores": val_scores,
        "test_scores": test_scores,
    }


def _unboosted_cfgs() -> List[Dict[str, Any]]:
    return [
        {
            "id": "unboosted",
            "beam_size": 4,
            "word_boost": 0.0,
            "phrase_boost": 0.0,
            "min_word_boost": 0.0,
            "bigram_bonus": 0.0,
            "ilm_weight": 0.0,
            "ilm_mode": 0,
        },
        {
            "id": "current_default",
            "beam_size": 2,
            "word_boost": 0.237,
            "phrase_boost": 0.213,
            "min_word_boost": 0.521,
            "bigram_bonus": 0.773,
            "ilm_weight": 0.207,
            "ilm_mode": 0,
            "acoustic_floor": 1.522,
            "continuation_floor": 0.0,
            "continuation_intra_only": False,
            "margin_gate": 0.0,
            "entropy_gate": 0.0,
            "gate_ilm": False,
        },
    ]


def _write_summary(work_dir: Path, primary_mode: str, args: argparse.Namespace) -> Path:
    arms = [
        "arm_a_static",
        "arm_b_floor",
        "arm_c_margin",
        "arm_d_entropy",
        "arm_e_floor_margin",
        "arm_f_cont_floor",
        "arm_g_intra_floor",
        "arm_h_cont_floor_margin",
    ]
    arm_results: Dict[str, Any] = {}
    for arm in arms:
        p = work_dir / f"arm_{arm}.json"
        if p.exists():
            arm_results[arm] = json.loads(p.read_text(encoding="utf-8"))
    val_info_p = work_dir / "val_summary.json"
    val_info = json.loads(val_info_p.read_text(encoding="utf-8")) if val_info_p.exists() else {}
    test_p = work_dir / "scores_final_test.json"
    test_scores = read_score(test_p) if test_p.exists() else None
    sherpa_p = work_dir / "sherpa_summary.json"
    sherpa_out = json.loads(sherpa_p.read_text(encoding="utf-8")) if sherpa_p.exists() else None

    summary = {
        "primary_mode": primary_mode,
        "constraints": {
            "max_sub_halluc": args.max_sub_halluc,
            "max_prep_halluc": args.max_prep_halluc,
            "max_common_reg": args.max_common_reg,
            "max_tts_err_halluc": 0.05,
        },
        "arm_results": arm_results,
        "arm_val_summary": val_info.get("arm_val_summary"),
        "beam_ablation_val": val_info.get("beam_ablation_val"),
        "shared_winner": val_info.get("shared_winner"),
        "per_lang_winners": val_info.get("per_lang_winners"),
        "val_scores_summary": val_info.get("val_scores_summary"),
        "test_scores": test_scores,
        "sherpa_winner": sherpa_out["winner"] if sherpa_out else None,
        "sherpa_screen_scores": sherpa_out.get("screen_scores") if sherpa_out else None,
        "sherpa_val_scores": sherpa_out["val_scores"] if sherpa_out else None,
        "sherpa_test_scores": sherpa_out["test_scores"] if sherpa_out else None,
    }
    out_summary = work_dir / "optimization_summary.json"
    out_summary.write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Saved optimization summary to {out_summary}")
    return out_summary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus-dir", type=Path, required=True)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--eval-bin", type=Path, required=True)
    parser.add_argument("--lib", type=Path, required=True)
    parser.add_argument("--work-dir", type=Path, required=True)
    parser.add_argument("--n-trials", type=int, default=64)
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--max-sub-halluc", type=float, default=0.02)
    parser.add_argument("--max-prep-halluc", type=float, default=0.02)
    parser.add_argument("--max-common-reg", type=float, default=0.001)
    parser.add_argument("--run-web-sherpa", action="store_true")
    parser.add_argument("--mode", choices=["stream", "offline", "both"], default="both")
    parser.add_argument(
        "--stage",
        choices=["all", "encode", "prepare", "baselines", "ablate", "val", "test", "sherpa"],
        default="all",
    )
    parser.add_argument("--arm", default=None, help="Single arm name for --stage ablate")
    parser.add_argument("--arms", default=None, help="Comma-separated list of arms to run for --stage ablate")
    parser.add_argument("--shard", default=None, help="Single encode shard: ru_train,en_train,val,test")
    parser.add_argument("--train-search-clips", type=int, default=80)
    parser.add_argument("--refine-full-train", action="store_true", help="Refine top-4 arm candidates on 100%% of train")
    parser.add_argument(
        "--val-phase",
        choices=["all", "stream", "beam", "offline"],
        default="all",
        help="Resumable sub-phase for --stage val",
    )
    parser.add_argument("--max-new-configs", type=int, default=0, help="Run at most N uncached configs per call (0=all)")
    parser.add_argument("--sherpa-screen-clips", type=int, default=32)
    parser.add_argument("--sherpa-val-clips", type=int, default=80)
    parser.add_argument("--sherpa-test-clips", type=int, default=80)
    parser.add_argument(
        "--sherpa-phase",
        choices=["all", "screen", "val", "test"],
        default="all",
        help="Resumable sub-phase for --stage sherpa",
    )
    args = parser.parse_args()

    manifest = args.corpus_dir / "manifest.jsonl"
    enc_dir = args.work_dir / "enc_cache"
    jobs_dir = args.work_dir / "jobs"
    shards_dir = args.work_dir / "shards"
    args.work_dir.mkdir(parents=True, exist_ok=True)
    jobs_dir.mkdir(parents=True, exist_ok=True)
    shards_dir.mkdir(parents=True, exist_ok=True)

    primary_mode = "stream" if args.mode in ("stream", "both") else "offline"
    train_human_bucket = f"train::human::{primary_mode}"
    train_tts_bucket = f"train::tts::{primary_mode}"
    val_human_bucket = f"val::human::{primary_mode}"
    val_tts_bucket = f"val::tts::{primary_mode}"
    all_arms = [
        "arm_a_static",
        "arm_b_floor",
        "arm_c_margin",
        "arm_d_entropy",
        "arm_e_floor_margin",
        "arm_f_cont_floor",
        "arm_g_intra_floor",
        "arm_h_cont_floor_margin",
    ]
    unboosted_cfg = _unboosted_cfgs()

    def want(name: str) -> bool:
        return args.stage == "all" or args.stage == name

    # 1. Encode corpus shards once into .enc cache (resumable; train only needs primary_mode)
    if want("encode"):
        print("=== Step 1: Encoding corpus shards into .enc cache ===")
        rows = _read_jsonl(manifest)
        shard_defs = [
            ("ru_train", [r for r in rows if r["split"] == "train" and r["language"] == "ru"], [f"--{primary_mode}-only"]),
            ("en_train", [r for r in rows if r["split"] == "train" and r["language"] == "en"], [f"--{primary_mode}-only"]),
            ("val", [r for r in rows if r["split"] == "val"], [] if args.mode == "both" else [f"--{args.mode}-only"]),
            ("test", [r for r in rows if r["split"] == "test"], [] if args.mode == "both" else [f"--{args.mode}-only"]),
        ]
        # Copy relative wav_path resolution by storing manifest next to shard? Pass absolute wav_path in shard manifests!
        manifest_dir = manifest.parent
        for sname, srows, enc_flags in shard_defs:
            if args.shard and args.shard != sname:
                continue
            s_manifest = shards_dir / f"manifest_{sname}.jsonl"
            fixed_rows = []
            for r in srows:
                rr = dict(r)
                wp = Path(rr["wav_path"])
                if not wp.is_absolute():
                    rr["wav_path"] = str((manifest_dir / wp).resolve())
                fixed_rows.append(rr)
            write_jsonl(s_manifest, fixed_rows)
            print(f"  Encoding shard {sname} ({len(fixed_rows)} clips, flags={enc_flags})...")
            run_cmd(
                [
                    str(args.eval_bin),
                    "encode",
                    "--model",
                    str(args.model),
                    "--manifest",
                    str(s_manifest),
                    "--cache-dir",
                    str(enc_dir),
                    "--threads",
                    str(args.threads),
                    *enc_flags,
                ]
            )

    # 2. Prepare exact Mneme vocabulary jobs per split (train=primary_mode, val/test=args.mode)
    if want("prepare"):
        print("=== Step 2: Preparing exact Mneme vocabulary jobs ===")
        for split in ("train", "val", "test"):
            split_mode = primary_mode if split == "train" else args.mode
            run_cmd(
                [
                    "dart",
                    "run",
                    str(SCRIPT_DIR / "dart_bridge.dart"),
                    "prepare-jobs",
                    "--manifest",
                    str(manifest),
                    "--out",
                    str(jobs_dir / f"jobs_{split}.jsonl"),
                    "--mode",
                    split_mode,
                    "--split",
                    split,
                ]
            )
        if args.train_search_clips > 0:
            _build_stratified_jobs(
                manifest,
                jobs_dir / "jobs_train.jsonl",
                jobs_dir / "jobs_train_search.jsonl",
                "train",
                args.train_search_clips,
            )

    # 3. Baselines (unboosted only via clean-clip deduplication; current_default runs in --stage val)
    if want("baselines"):
        print("=== Step 3: Running fast unboosted baselines (train + val) ===")
        _eval_unboosted_fast(
            eval_bin=args.eval_bin,
            model=args.model,
            jobs_path=jobs_dir / "jobs_train.jsonl",
            cache_dir=enc_dir,
            out_res=args.work_dir / "results_unboosted_train.jsonl",
            unboosted_cfg=unboosted_cfg[0],
            work_dir=args.work_dir,
            tag="train",
            threads=args.threads,
        )
        if (jobs_dir / "jobs_train_search.jsonl").exists():
            allowed = {j["id"] for j in _read_jsonl(jobs_dir / "jobs_train_search.jsonl")}
            sub_unb = [
                ln
                for ln in (args.work_dir / "results_unboosted_train.jsonl").read_text(encoding="utf-8").splitlines()
                if ln.strip() and json.loads(ln)["job_id"] in allowed
            ]
            (args.work_dir / "results_unboosted_train_search.jsonl").write_text(
                "\n".join(sub_unb) + "\n", encoding="utf-8"
            )
        _eval_unboosted_fast(
            eval_bin=args.eval_bin,
            model=args.model,
            jobs_path=jobs_dir / "jobs_val.jsonl",
            cache_dir=enc_dir,
            out_res=args.work_dir / "results_unboosted_val.jsonl",
            unboosted_cfg=unboosted_cfg[0],
            work_dir=args.work_dir,
            tag="val",
            threads=args.threads,
        )
        run_cmd(
            [
                "dart",
                "run",
                str(SCRIPT_DIR / "dart_bridge.dart"),
                "score",
                "--manifest",
                str(manifest),
                "--results",
                str(args.work_dir / "results_unboosted_val.jsonl"),
                "--out",
                str(args.work_dir / "scores_unboosted_val.json"),
                "--max-sub-halluc",
                str(args.max_sub_halluc),
                "--max-prep-halluc",
                str(args.max_prep_halluc),
                "--max-common-reg",
                str(args.max_common_reg),
            ]
        )

    # 4. Gating ablation arms
    if want("ablate"):
        if args.arm:
            target_arms = [args.arm]
        elif args.arms:
            target_arms = [a.strip() for a in args.arms.split(",") if a.strip()]
            unknown = [a for a in target_arms if a not in all_arms]
            if unknown:
                raise SystemExit(f"Unknown arm(s): {', '.join(unknown)}. Valid: {', '.join(all_arms)}")
        else:
            target_arms = all_arms
        search_jobs = (
            jobs_dir / "jobs_train_search.jsonl"
            if (args.train_search_clips > 0 and (jobs_dir / "jobs_train_search.jsonl").exists())
            else jobs_dir / "jobs_train.jsonl"
        )
        search_unb = (
            args.work_dir / "results_unboosted_train_search.jsonl"
            if search_jobs.name == "jobs_train_search.jsonl"
            else args.work_dir / "results_unboosted_train.jsonl"
        )
        full_train_jobs = jobs_dir / "jobs_train.jsonl"
        full_train_unb = args.work_dir / "results_unboosted_train.jsonl"
        for arm in target_arms:
            print(f"=== Step 4: Arm {arm} (search={search_jobs.name}, n_trials={args.n_trials}) ===")
            res = run_arm_optuna(
                arm,
                n_trials=args.n_trials,
                eval_bin=args.eval_bin,
                model=args.model,
                train_jobs=search_jobs,
                cache_dir=enc_dir,
                manifest=manifest,
                baseline_res=search_unb,
                work_dir=args.work_dir,
                threads=args.threads,
                human_bucket_key=train_human_bucket,
                tts_bucket_key=train_tts_bucket,
                max_sub_halluc=args.max_sub_halluc,
                max_prep_halluc=args.max_prep_halluc,
                max_common_reg=args.max_common_reg,
            )
            # Optional full-train refinement (off by default; top-3 go straight to 100% val).
            if args.refine_full_train and search_jobs != full_train_jobs:
                top_cfgs = []
                for cand in res["top_candidates"][:4]:
                    c = dict(cand["cfg"])
                    c["id"] = f"full_{c['id']}"
                    top_cfgs.append(c)
                full_scores, _ = eval_configs(
                    eval_bin=args.eval_bin,
                    model=args.model,
                    jobs=full_train_jobs,
                    cache_dir=enc_dir,
                    manifest=manifest,
                    configs=top_cfgs,
                    baseline_res=full_train_unb,
                    work_dir=args.work_dir,
                    tag=f"{arm}_full_train",
                    threads=args.threads,
                    max_sub_halluc=args.max_sub_halluc,
                    max_prep_halluc=args.max_prep_halluc,
                    max_common_reg=args.max_common_reg,
                )
                refined = []
                for c in top_cfgs:
                    bks = full_scores.get(c["id"], {}).get("buckets", {})
                    bh = bks.get(train_human_bucket, {})
                    bt = bks.get(train_tts_bucket, {})
                    feas, obj = objective_from_bucket(
                        bh,
                        max_sub_halluc=args.max_sub_halluc,
                        max_prep_halluc=args.max_prep_halluc,
                        max_common_reg=args.max_common_reg,
                        tts_bucket=bt,
                    )
                    refined.append({"cfg": c, "feasible": feas, "objective": obj, "metrics": bh, "tts_metrics": bt})
                refined.sort(key=lambda r: (1 if r["feasible"] else 0, r["objective"]), reverse=True)
                res["full_train_top"] = refined
                res["best_cfg"] = refined[0]["cfg"]
                res["best_feasible"] = refined[0]["feasible"]
                res["best_objective"] = refined[0]["objective"]
                res["best_train_metrics"] = refined[0]["metrics"]
                print(
                    f"  [{arm}] full-train best={'OK' if res['best_feasible'] else 'CAP'} "
                    f"obj={res['best_objective']:.4f} acc={res['best_train_metrics'].get('clean_word_acc', 0):.4f} "
                    f"sub={res['best_train_metrics'].get('sub_hallucination_rate', 0):.4f} "
                    f"prep={res['best_train_metrics'].get('prep_hallucination_rate', 0):.4f}",
                    flush=True,
                )
            (args.work_dir / f"arm_{arm}.json").write_text(
                json.dumps(res, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
            )

    # 5. Evaluate finalists + beam=1..4 + offline parity on 100% of `val` (chunked & cached)
    if want("val"):
        val_cache = args.work_dir / "val_cache"
        val_cache.mkdir(parents=True, exist_ok=True)
        unb_val_res = args.work_dir / "results_unboosted_val.jsonl"
        val_all_jobs = _read_jsonl(jobs_dir / "jobs_val.jsonl")
        val_stream_jobs_p = jobs_dir / "jobs_val_stream.jsonl"
        val_offline_jobs_p = jobs_dir / "jobs_val_offline.jsonl"
        val_stream_jobs = [j for j in val_all_jobs if j.get("mode", "offline") == "stream"]
        val_offline_jobs = [j for j in val_all_jobs if j.get("mode", "offline") == "offline"]
        if not val_stream_jobs_p.exists():
            write_jsonl(val_stream_jobs_p, val_stream_jobs)
        if not val_offline_jobs_p.exists():
            write_jsonl(val_offline_jobs_p, val_offline_jobs)

        def _val_phase_wanted(name: str) -> bool:
            return args.val_phase == "all" or args.val_phase == name

        def _count_lines_file(p: Path) -> int:
            if not p.exists():
                return -1
            return sum(1 for ln in p.read_text(encoding="utf-8").splitlines() if ln.strip())

        def _run_cached_val(cfgs: List[Dict[str, Any]], mode: str, mode_jobs_p: Path, expected_n: int, tag: str) -> Optional[Dict[str, Any]]:
            per_paths: List[Path] = []
            ran_new = 0
            missing = 0
            uncached_batch: List[Dict[str, Any]] = []
            for c in cfgs:
                cid = c["id"]
                cp = val_cache / f"val_{mode}_{cid}.jsonl"
                if _count_lines_file(cp) == expected_n:
                    print(f"  [val:{mode}] reusing cached {cp.name} ({expected_n} jobs)", flush=True)
                    per_paths.append(cp)
                    continue
                if args.max_new_configs > 0 and (ran_new + len(uncached_batch)) >= args.max_new_configs:
                    missing += 1
                    continue
                uncached_batch.append(c)

            if uncached_batch:
                batch_cfg_p = val_cache / f"cfg_batch_{tag}.jsonl"
                batch_res_p = val_cache / f"res_batch_{tag}.jsonl"
                write_jsonl(batch_cfg_p, uncached_batch)
                run_cmd(
                    [
                        str(args.eval_bin),
                        "eval",
                        "--model",
                        str(args.model),
                        "--jobs",
                        str(mode_jobs_p),
                        "--cache-dir",
                        str(enc_dir),
                        "--configs",
                        str(batch_cfg_p),
                        "--out",
                        str(batch_res_p),
                        "--threads",
                        str(args.threads),
                    ]
                )
                grouped: Dict[str, List[str]] = {c["id"]: [] for c in uncached_batch}
                for ln in batch_res_p.read_text(encoding="utf-8").splitlines():
                    if not ln.strip():
                        continue
                    cid = json.loads(ln)["config_id"]
                    if cid in grouped:
                        grouped[cid].append(ln)
                for c in uncached_batch:
                    cid = c["id"]
                    cp = val_cache / f"val_{mode}_{cid}.jsonl"
                    cp.write_text("\n".join(grouped[cid]) + "\n", encoding="utf-8")
                    per_paths.append(cp)
                    ran_new += 1

            if missing > 0:
                print(
                    f"  [val:{mode}] ran {ran_new} new config(s); {missing} remaining — re-run to continue.",
                    flush=True,
                )
                return None

            merged_p = args.work_dir / f"results_{tag}.jsonl"
            score_p = args.work_dir / f"scores_{tag}.json"
            merged_lines: List[str] = []
            for p in per_paths:
                merged_lines.extend(ln for ln in p.read_text(encoding="utf-8").splitlines() if ln.strip())
            # Include unboosted rows for this mode so unboosted buckets appear directly in scores.
            unb_lines = [
                ln
                for ln in unb_val_res.read_text(encoding="utf-8").splitlines()
                if ln.strip() and json.loads(ln).get("mode", "offline") == mode
            ]
            merged_lines.extend(unb_lines)
            merged_p.write_text("\n".join(merged_lines) + "\n", encoding="utf-8")
            unb_mode_p = args.work_dir / f"results_unboosted_val_{mode}.jsonl"
            unb_mode_p.write_text("\n".join(unb_lines) + "\n", encoding="utf-8")
            # Score unboosted separately first (without --baseline) because dart_bridge
            # skips kind==unboosted when --baseline is set!
            unb_sc_p = args.work_dir / f"scores_unboosted_val_{mode}.json"
            run_cmd(
                [
                    "dart",
                    "run",
                    str(SCRIPT_DIR / "dart_bridge.dart"),
                    "score",
                    "--manifest",
                    str(manifest),
                    "--results",
                    str(unb_mode_p),
                    "--out",
                    str(unb_sc_p),
                    "--max-sub-halluc",
                    str(args.max_sub_halluc),
                    "--max-prep-halluc",
                    str(args.max_prep_halluc),
                    "--max-common-reg",
                    str(args.max_common_reg),
                ]
            )
            run_cmd(
                [
                    "dart",
                    "run",
                    str(SCRIPT_DIR / "dart_bridge.dart"),
                    "score",
                    "--manifest",
                    str(manifest),
                    "--results",
                    str(merged_p),
                    "--baseline",
                    str(unb_mode_p),
                    "--out",
                    str(score_p),
                    "--max-sub-halluc",
                    str(args.max_sub_halluc),
                    "--max-prep-halluc",
                    str(args.max_prep_halluc),
                    "--max-common-reg",
                    str(args.max_common_reg),
                ]
            )
            sc = read_score(score_p)
            unb_sc = read_score(unb_sc_p)
            if "unboosted" in unb_sc:
                sc["unboosted"] = unb_sc["unboosted"]
            score_p.write_text(json.dumps(sc, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
            return sc

        val_summary_p = args.work_dir / "val_summary.json"
        val_summary: Dict[str, Any] = (
            json.loads(val_summary_p.read_text(encoding="utf-8")) if val_summary_p.exists() else {}
        )

        if _val_phase_wanted("stream"):
            print("=== Step 5a: Evaluating ablation finalists on 100% of val (stream) ===")
            val_candidates: List[Dict[str, Any]] = [unboosted_cfg[1]]
            for arm in all_arms:
                ap = args.work_dir / f"arm_{arm}.json"
                if not ap.exists():
                    continue
                ares = json.loads(ap.read_text(encoding="utf-8"))
                pool = ares.get("full_train_top") or ares.get("top_candidates") or []
                for cand in pool[:3]:
                    c = dict(cand["cfg"])
                    c["id"] = f"val_{c['id'].removeprefix('full_')}"
                    val_candidates.append(c)

            val_scores = _run_cached_val(
                val_candidates,
                "stream",
                val_stream_jobs_p,
                len(val_stream_jobs),
                "finalists_val_stream",
            )
            if val_scores is None:
                return 0

            def rank_val(cfg_id: str, lang_filter: Optional[str] = None) -> Tuple[int, float, Dict[str, Any], Dict[str, Any]]:
                buckets = val_scores.get(cfg_id, {}).get("buckets", {})
                if lang_filter:
                    hk = f"val::{lang_filter}::human::{primary_mode}"
                    tk = f"val::{lang_filter}::tts::{primary_mode}"
                else:
                    hk = val_human_bucket
                    tk = val_tts_bucket
                b_human = buckets.get(hk, {})
                b_tts = buckets.get(tk, {})
                feas, obj = objective_from_bucket(
                    b_human,
                    max_sub_halluc=args.max_sub_halluc,
                    max_prep_halluc=args.max_prep_halluc,
                    max_common_reg=args.max_common_reg,
                    tts_bucket=b_tts,
                )
                return (1 if feas else 0), obj, b_human, b_tts

            shared_ranked = sorted(
                [(rank_val(c["id"]), c) for c in val_candidates],
                key=lambda x: (x[0][0], x[0][1]),
                reverse=True,
            )
            shared_winner = shared_ranked[0][1]

            arm_val_summary: Dict[str, Any] = {}
            for arm in all_arms:
                cands = [c for c in val_candidates if c["id"].startswith(f"val_{arm}_")]
                if not cands:
                    continue
                ar = sorted(
                    [(rank_val(c["id"]), c) for c in cands],
                    key=lambda x: (x[0][0], x[0][1]),
                    reverse=True,
                )
                arm_val_summary[arm] = {
                    "cfg": ar[0][1],
                    "feasible": bool(ar[0][0][0]),
                    "objective": ar[0][0][1],
                    "human_metrics": ar[0][0][2],
                    "tts_metrics": ar[0][0][3],
                }

            per_lang_winners: Dict[str, Any] = {}
            for lang in ("ru", "en"):
                lr = sorted(
                    [(rank_val(c["id"], lang), c) for c in val_candidates],
                    key=lambda x: (x[0][0], x[0][1]),
                    reverse=True,
                )
                per_lang_winners[lang] = {
                    "cfg": lr[0][1],
                    "feasible": bool(lr[0][0][0]),
                    "val_metrics": lr[0][0][2],
                    "val_tts_metrics": lr[0][0][3],
                    "shared_val_metrics": rank_val(shared_winner["id"], lang)[2],
                    "shared_val_tts_metrics": rank_val(shared_winner["id"], lang)[3],
                }

            test_ids = {"unboosted", "current_default", shared_winner["id"]}
            for info in per_lang_winners.values():
                test_ids.add(info["cfg"]["id"])
            val_summary["arm_val_summary"] = arm_val_summary
            val_summary["shared_winner"] = shared_winner
            val_summary["per_lang_winners"] = per_lang_winners
            val_summary["val_scores_summary"] = {
                cid: val_scores.get(cid, {}).get("buckets", {}) for cid in sorted(test_ids)
            }
            val_summary_p.write_text(json.dumps(val_summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
            _write_summary(args.work_dir, primary_mode, args)

        if _val_phase_wanted("beam"):
            print("=== Step 5b: Running beam_size=1..4 ablation on 100% of val (stream) ===")
            shared_winner = val_summary["shared_winner"]
            beam_cfgs = []
            for bsz in (1, 2, 3, 4):
                bc = dict(shared_winner)
                bc["id"] = f"beam_{bsz}"
                bc["beam_size"] = bsz
                beam_cfgs.append(bc)
            beam_scores = _run_cached_val(
                beam_cfgs,
                "stream",
                val_stream_jobs_p,
                len(val_stream_jobs),
                "beam_ablation_val",
            )
            if beam_scores is None:
                return 0
            val_summary["beam_ablation_val"] = beam_scores
            val_summary_p.write_text(json.dumps(val_summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
            _write_summary(args.work_dir, primary_mode, args)

        if _val_phase_wanted("offline"):
            print("=== Step 5c: Running offline parity check on 100% of val ===")
            shared_winner = val_summary["shared_winner"]
            off_cfgs = [unboosted_cfg[1], shared_winner]
            off_scores = _run_cached_val(
                off_cfgs,
                "offline",
                val_offline_jobs_p,
                len(val_offline_jobs),
                "finalists_val_offline",
            )
            if off_scores is None:
                return 0
            merged_summary = val_summary.get("val_scores_summary", {})
            for cid in ("unboosted", "current_default", shared_winner["id"]):
                if cid in off_scores:
                    merged_summary.setdefault(cid, {}).update(off_scores[cid].get("buckets", {}))
            val_summary["val_scores_summary"] = merged_summary
            val_summary_p.write_text(json.dumps(val_summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
            _write_summary(args.work_dir, primary_mode, args)

    # 6. One-shot held-out `test` evaluation
    if want("test"):
        print("=== Step 6: One-shot held-out test evaluation ===")
        val_info = json.loads((args.work_dir / "val_summary.json").read_text(encoding="utf-8"))
        shared_winner = val_info["shared_winner"]
        per_lang_winners = val_info["per_lang_winners"]
        test_cfgs = [unboosted_cfg[1], shared_winner]
        seen_ids = {"unboosted", *(c["id"] for c in test_cfgs)}
        for info in per_lang_winners.values():
            if info["cfg"]["id"] not in seen_ids:
                test_cfgs.append(info["cfg"])
                seen_ids.add(info["cfg"]["id"])
        base_test_res = _eval_unboosted_fast(
            eval_bin=args.eval_bin,
            model=args.model,
            jobs_path=jobs_dir / "jobs_test.jsonl",
            cache_dir=enc_dir,
            out_res=args.work_dir / "results_unboosted_test.jsonl",
            unboosted_cfg=unboosted_cfg[0],
            work_dir=args.work_dir,
            tag="test",
            threads=args.threads,
        )
        run_cmd(
            [
                "dart",
                "run",
                str(SCRIPT_DIR / "dart_bridge.dart"),
                "score",
                "--manifest",
                str(manifest),
                "--results",
                str(base_test_res),
                "--out",
                str(args.work_dir / "scores_unboosted_test.json"),
                "--max-sub-halluc",
                str(args.max_sub_halluc),
                "--max-prep-halluc",
                str(args.max_prep_halluc),
                "--max-common-reg",
                str(args.max_common_reg),
            ]
        )
        test_scores, _ = eval_configs(
            eval_bin=args.eval_bin,
            model=args.model,
            jobs=jobs_dir / "jobs_test.jsonl",
            cache_dir=enc_dir,
            manifest=manifest,
            configs=test_cfgs,
            baseline_res=base_test_res,
            work_dir=args.work_dir,
            tag="final_test",
            threads=args.threads,
            max_sub_halluc=args.max_sub_halluc,
            max_prep_halluc=args.max_prep_halluc,
            max_common_reg=args.max_common_reg,
        )
        unb_test_sc = read_score(args.work_dir / "scores_unboosted_test.json")
        if "unboosted" in unb_test_sc:
            test_scores["unboosted"] = unb_test_sc["unboosted"]
            (args.work_dir / "scores_final_test.json").write_text(
                json.dumps(test_scores, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
            )
        _write_summary(args.work_dir, primary_mode, args)

    # 7. Web sherpa-onnx sweep (resumable via --sherpa-phase screen|val|test|all)
    if want("sherpa") or (args.stage == "all" and args.run_web_sherpa):
        print(f"=== Step 7: Running Web sherpa-onnx sweep (phase={args.sherpa_phase}) ===")
        sherpa_out = run_sherpa_sweep(
            manifest=manifest,
            jobs_dir=jobs_dir,
            work_dir=args.work_dir,
            threads=args.threads,
            max_sub_halluc=args.max_sub_halluc,
            max_prep_halluc=args.max_prep_halluc,
            max_common_reg=args.max_common_reg,
            sherpa_screen_clips=args.sherpa_screen_clips,
            sherpa_val_clips=args.sherpa_val_clips,
            sherpa_test_clips=args.sherpa_test_clips,
            max_new_configs=args.max_new_configs,
            sherpa_phase=args.sherpa_phase,
        )
        if sherpa_out is not None:
            (args.work_dir / "sherpa_summary.json").write_text(
                json.dumps(sherpa_out, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
            )
            _write_summary(args.work_dir, primary_mode, args)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
