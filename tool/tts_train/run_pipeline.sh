#!/usr/bin/env bash
# Stage-based RTX 4090 fine-tuning pipeline for Russian NeuTTS Mini 1 (Mneme).
#
# Usage:
#   tool/tts_train/run_pipeline.sh <stage>
#
# Stages:
#   setup          Clone ekremcet/neutts-mini-1-finetune, create venv, install deps
#   fetch-poetry   Politely download & Whisper-segment Public Domain Russian LibriVox poetry
#   prepare        Download/stream clean RU datasets (Dialogs + RuLS + CV + LibriVox poetry) & RUAccent
#   audit          Gate 0: download neuphonic/neutts-mini-1 and audit frozen 10M minidec on 20 RU clips
#   synth          Generate Apache-2.0 Qwen3-TTS synthetic poetry stanzas & short hints (WER-gated)
#   pack           Force-align via MMS_FA (custom RU romanizer) & pack 12.5 Hz x_gt shards
#   train-r1       Stage 1: full BF16 + EMA training of 37M minitts backbone (with stress dropout)
#   train-r2       Stage 2: warm-start polish with MiniDec STFT+Mel loss & poetry/Dialogs boost
#   soup           FP32 weight soup of best checkpoints -> Q8_0 GGUF export
#   patch-runtime  Clone neuphonic/neutts, apply russian_normaliser.patch, build & install wheel
#   voices         Bake permanent .mtv voice files (from REFS_FILE / refs_poetry.jsonl / refs_dialogs.jsonl)
#   select-refs    Pick clean declarative/poem Dialogs refs + top LibriVox poetry readers -> refs_poetry.jsonl
#   preview        Synthesize CPU-only preview WAVs from the latest (or CKPT) GGUF while training runs
#   eval           Run Go/No-Go evaluation (stanzas, short hints, stressed/unstressed homographs)
#   all            Run setup -> prepare -> audit -> synth -> pack -> train-r1 -> train-r2 -> soup -> patch-runtime -> voices -> eval
#
# Key env overrides:
#   WORK_DIR=.tts_train_work          Working directory on NVMe SSD (~150-200 GB free recommended)
#   SOURCES=dialogs,ruls,common_voice,librivox_poetry
#                                     Clean set (+ optional mailabs,fleurs_val)
#   DIALOGS_EMOTIONS=neutral,poem     Filter Dialogs emotions (set 'all' to disable filtering)
#   MDC_API_KEY=""                    Mozilla Data Collective API key (auto-downloads CV 28.0 Russian)
#   CV_MDC_ID=""                      MDC dataset ID (defaults to cmxnw26pm00dh06mnrvfgbm1t when MDC_API_KEY set)
#   CV_DIR=""                         Optional local path to official Common Voice .tar.gz or extracted ru/ dir
#   CV_REPO=fsicoli/common_voice_17_0 Fallback ungated CC0-1.0 Common Voice 17.0 HF mirror
#   CV_SPLITS=""                      CV splits (auto: validated for MDC/local CV, train,dev for HF mirror)
#   MAX_CV_HOURS=60                   Cap on Common Voice hours ingested (0 = unlimited)
#   LIBRIVOX_POETRY_DIR=""            Persistent cache dir for LibriVox poetry (defaults to WORK_DIR/downloads/librivox_poetry)
#   LIBRIVOX_IDENTIFIERS=""           Optional comma-separated Archive.org identifiers override
#   LIBRIVOX_DISCOVER=1               1 = 1 cached Archive.org catalog query + curated list; 0 = curated list only
#   LIBRIVOX_DELAY=3.0                Polite delay (seconds) between Archive.org HTTP requests
#   LIBRIVOX_STREAMS=4                Parallel HTTP Range streams per archive (1..4, default 4)
#   IA_ACCESS_KEY="" IA_SECRET_KEY="" Optional Archive.org S3 keys (Authorization: LOW) for higher rate limits
#   LIBRIVOX_MAX_BOOKS=0              Optional cap on number of LibriVox poetry books (0 = unlimited)
#   LIBRIVOX_MAX_HOURS=0              Cap on total LibriVox poetry hours (0 = unlimited; ~43 h raw -> ~25 h clean)
#   LIBRIVOX_MAX_SPEAKER_HOURS=8      Cap hours per LibriVox reader to prevent speaker skew (0 = unlimited)
#   LIBRIVOX_ASR_BACKEND=gigaam       ASR backend for LibriVox slicing: gigaam (default, v4) | whisper
#   LIBRIVOX_GIGAAM_MODEL=v4_rnnt     GigaAM model when LIBRIVOX_ASR_BACKEND=gigaam
#   LIBRIVOX_GIGAAM_BATCH=16          Batched GPU inference size for GigaAM transcribe_longform
#   LIBRIVOX_ASR_DEVICE=auto          auto | cuda | cpu (alias: LIBRIVOX_WHISPER_DEVICE)
#   LIBRIVOX_WHISPER_MODEL=large-v3-turbo  Fallback model when LIBRIVOX_ASR_BACKEND=whisper
#   LIBRIVOX_LIST_ONLY=0              Set 1 with 'fetch-poetry' to preview discovered books without downloading
#   LIBRIVOX_DOWNLOAD_ONLY=0          Set 1 with 'fetch-poetry' to download archives without ASR slicing
#   EVAL_ASR_BACKEND=gigaam           ASR backend for eval WER: gigaam (default, v4) | whisper
#   EVAL_GIGAAM_MODEL=v4_rnnt         GigaAM model for eval WER
#   EVAL_CHUNK_LINES=2                Chunk multi-line stanzas into N-line couplets in eval/preview (0 = single-pass)
#   EVAL_CHUNK_PAUSE_MS=260           Silence pause (ms) between synthesized couplets
#   REFS_FILE=""                      Override voice references JSONL (auto: refs_poetry.jsonl if present, else refs_dialogs.jsonl)
#   MAILABS_DIR=""                    Optional local path to extracted M-AILABS ru_RU
#   POEMS_SOURCE=""                   Optional path to .poetree/ru, Mneme .db, or .txt/.jsonl
#   MNEME_STRESS_KEEP_PROB=0.90       Full-stress probability (default 90% full / 5% partial / 5% plain for strict \u0301 obedience)
#   MNEME_STRESS_PARTIAL_PROB=0.05    Partial-stress probability (25-55% of stressed words kept)
#   R50=""                            Override calibrated minitts.settings.r50 (auto-read from audit_ru.json)
#   BATCH_SIZE=8 GRAD_ACCUM=4         Effective batch 32; fits 24 GB RTX 4090 without attention OOM
#   R2_BATCH_SIZE=8 R2_GRAD_ACCUM=4   Optional separate microbatch overrides for Stage 2 (MiniDec STFT+Mel)
#   R1_STEPS=12000 R1_SAVE_EVERY=1000 Stage 1 steps and checkpoint interval
#   R2_STEPS=1500 R2_LR=3e-5          Stage 2 polish steps and learning rate
#   R1_SOURCE_WEIGHTS=""              Optional explicit --source-weights for Stage 1
#   R2_SOURCE_WEIGHTS=""              Optional explicit --source-weights for Stage 2
#   SKIP_SYNTH=1                      Skip synthetic Qwen3-TTS stage by default (set 0 to enable)
#   FORCE=0                           Set to 1 to force re-running stages even if outputs already exist
#   CKPT=""                           Optional path to a checkpoint GGUF for preview (alias: PREVIEW_GGUF)
#   TEXT=""                           Optional custom Russian text for preview stage
#   VOICE=all                         Voice filter for preview stage: all | masha | dima | sveta
#   HF_REPO=""                        Optional private HF repo for checkpoint backups
#   WHEEL_BUILD_MODE=auto             Wheel build mode: auto | native | podman | docker
#   CONTAINER_ENGINE=""               Optional engine override when auto (defaults to podman, then docker)
#   MANYLINUX_IMAGE=quay.io/pypa/manylinux_2_28_x86_64
#   PYTHON_TAG=cp312-cp312
#   PREPARE_NO_CACHE=0                Set to 1 to bypass per-source cache in prepare
#   PREPARE_WORKERS=0                 Parallel workers in prepare (0=auto by CPU/RAM, 1=single-process)
#   PACK_FAST=1                       1 = batched BF16 GPU packer (align_and_pack_fast.py); 0 = legacy pack_parallel.py
#   PACK_REUSE=1                      1 = incrementally reuse unchanged clips from existing shards (disabled when FORCE=1)
#   PACK_BATCH_SIZE=32                GPU batch size for align_and_pack_fast.py (default 32; auto-halves on OOM)
#   PACK_IO_WORKERS=8                 CPU prefetch threads for FLAC decode + resample in pack
#   PACK_ALIGN_WORKERS=4              CPU threads for CTC Viterbi forced alignment in pack
#   PACK_WORKERS=4                    Parallel GPU processes when PACK_FAST=0
#   RUACCENT_MODEL=cascade            RUAccent v2 tier: cascade | large | medium | small (or legacy 1.x name)
#   RUACCENT_THREADS=4                ONNX Runtime threads for RUAccent v2 (used when PREPARE_WORKERS=1)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

WORK_DIR="${WORK_DIR:-${REPO_ROOT}/.tts_train_work}"
VENV_DIR="${VENV_DIR:-${WORK_DIR}/venv}"
FINETUNE_DIR="${FINETUNE_DIR:-${WORK_DIR}/neutts-mini-1-finetune}"
NEUTTS_DIR="${NEUTTS_DIR:-${WORK_DIR}/neutts}"
BASE_MODEL_DIR="${BASE_MODEL_DIR:-${WORK_DIR}/base_model}"
DATA_DIR="${DATA_DIR:-${WORK_DIR}/data}"
SYNTH_DIR="${SYNTH_DIR:-${WORK_DIR}/synth}"
SHARDS_DIR="${SHARDS_DIR:-${WORK_DIR}/shards}"
RUNS_DIR="${RUNS_DIR:-${WORK_DIR}/runs}"
RELEASE_DIR="${RELEASE_DIR:-${WORK_DIR}/release_ru}"
WHEELS_DIR="${WHEELS_DIR:-${WORK_DIR}/wheels}"
VOICES_DIR="${VOICES_DIR:-${RELEASE_DIR}/voices}"

SOURCES="${SOURCES:-dialogs,ruls,common_voice,librivox_poetry}"
DIALOGS_EMOTIONS="${DIALOGS_EMOTIONS:-neutral,poem}"
CV_DIR="${CV_DIR:-}"
CV_MDC_ID="${CV_MDC_ID:-}"
CV_REPO="${CV_REPO:-fsicoli/common_voice_17_0}"
CV_SPLITS="${CV_SPLITS:-}"
MAX_CV_HOURS="${MAX_CV_HOURS:-60}"
LIBRIVOX_POETRY_DIR="${LIBRIVOX_POETRY_DIR:-${WORK_DIR}/downloads/librivox_poetry}"
LIBRIVOX_IDENTIFIERS="${LIBRIVOX_IDENTIFIERS:-}"
LIBRIVOX_DISCOVER="${LIBRIVOX_DISCOVER:-1}"
LIBRIVOX_DELAY="${LIBRIVOX_DELAY:-3.0}"
LIBRIVOX_STREAMS="${LIBRIVOX_STREAMS:-4}"
LIBRIVOX_MAX_BOOKS="${LIBRIVOX_MAX_BOOKS:-0}"
LIBRIVOX_MAX_HOURS="${LIBRIVOX_MAX_HOURS:-0}"
LIBRIVOX_MAX_SPEAKER_HOURS="${LIBRIVOX_MAX_SPEAKER_HOURS:-8}"
LIBRIVOX_ASR_BACKEND="${LIBRIVOX_ASR_BACKEND:-gigaam}"
LIBRIVOX_GIGAAM_MODEL="${LIBRIVOX_GIGAAM_MODEL:-v4_rnnt}"
LIBRIVOX_GIGAAM_BATCH="${LIBRIVOX_GIGAAM_BATCH:-16}"
LIBRIVOX_WHISPER_MODEL="${LIBRIVOX_WHISPER_MODEL:-large-v3-turbo}"
LIBRIVOX_ASR_DEVICE="${LIBRIVOX_ASR_DEVICE:-${LIBRIVOX_WHISPER_DEVICE:-auto}}"
LIBRIVOX_LIST_ONLY="${LIBRIVOX_LIST_ONLY:-0}"
LIBRIVOX_DOWNLOAD_ONLY="${LIBRIVOX_DOWNLOAD_ONLY:-0}"
EVAL_ASR_BACKEND="${EVAL_ASR_BACKEND:-gigaam}"
EVAL_GIGAAM_MODEL="${EVAL_GIGAAM_MODEL:-v4_rnnt}"
EVAL_CHUNK_LINES="${EVAL_CHUNK_LINES:-2}"
EVAL_CHUNK_PAUSE_MS="${EVAL_CHUNK_PAUSE_MS:-260}"
REFS_FILE="${REFS_FILE:-}"
MAILABS_DIR="${MAILABS_DIR:-}"
POEMS_SOURCE="${POEMS_SOURCE:-}"
AUDIO_FORMAT="${AUDIO_FORMAT:-flac}"
export MNEME_STRESS_KEEP_PROB="${MNEME_STRESS_KEEP_PROB:-0.90}"
export MNEME_STRESS_PARTIAL_PROB="${MNEME_STRESS_PARTIAL_PROB:-0.05}"
export PYTORCH_CUDA_ALLOC_CONF="${PYTORCH_CUDA_ALLOC_CONF:-expandable_segments:True}"

BATCH_SIZE="${BATCH_SIZE:-8}"
GRAD_ACCUM="${GRAD_ACCUM:-4}"
R2_BATCH_SIZE="${R2_BATCH_SIZE:-${BATCH_SIZE}}"
R2_GRAD_ACCUM="${R2_GRAD_ACCUM:-${GRAD_ACCUM}}"
R1_STEPS="${R1_STEPS:-12000}"
R1_SAVE_EVERY="${R1_SAVE_EVERY:-1000}"
R1_LR="${R1_LR:-2e-4}"
R2_STEPS="${R2_STEPS:-1500}"
R2_LR="${R2_LR:-3e-5}"
R1_SOURCE_WEIGHTS="${R1_SOURCE_WEIGHTS:-}"
R2_SOURCE_WEIGHTS="${R2_SOURCE_WEIGHTS:-}"
CFG_STEPS="${CFG_STEPS:-6}"
CFG_TEMP="${CFG_TEMP:-0.2}"
CFG_VOICE="${CFG_VOICE:-0.3}"
HF_REPO="${HF_REPO:-}"
WHEEL_BUILD_MODE="${WHEEL_BUILD_MODE:-auto}"
CONTAINER_ENGINE="${CONTAINER_ENGINE:-}"
MANYLINUX_IMAGE="${MANYLINUX_IMAGE:-quay.io/pypa/manylinux_2_28_x86_64}"
PYTHON_TAG="${PYTHON_TAG:-cp312-cp312}"
RUNORM_MODEL="${RUNORM_MODEL:-base}"
export RUNORM_MODEL
RUACCENT_MODEL="${RUACCENT_MODEL:-cascade}"
RUACCENT_THREADS="${RUACCENT_THREADS:-4}"
PREPARE_WORKERS="${PREPARE_WORKERS:-0}"
PACK_FAST="${PACK_FAST:-1}"
PACK_REUSE="${PACK_REUSE:-1}"
PACK_BATCH_SIZE="${PACK_BATCH_SIZE:-32}"
PACK_IO_WORKERS="${PACK_IO_WORKERS:-8}"
PACK_ALIGN_WORKERS="${PACK_ALIGN_WORKERS:-4}"
PACK_WORKERS="${PACK_WORKERS:-4}"
SKIP_RUACCENT="${SKIP_RUACCENT:-0}"
SKIP_SYNTH="${SKIP_SYNTH:-1}"
FORCE="${FORCE:-0}"

export PYTHONPATH="${SCRIPT_DIR}:${FINETUNE_DIR}:${PYTHONPATH:-}"

is_forced() {
  [ "${FORCE}" = "1" ]
}

has_shards() {
  local dir="$1"
  [ -d "${dir}" ] && compgen -G "${dir}/shard_*.pt" >/dev/null
}

has_fresh_shards() {
  local dir="$1"
  local manifest="$2"
  [ -f "${dir}/shard_00000.pt" ] && [ -f "${manifest}" ] && [ "${dir}/shard_00000.pt" -nt "${manifest}" ]
}

latest_ckpt() {
  local run_dir="$1"
  local latest_dir=""
  if [ -d "${run_dir}" ]; then
    latest_dir="$(compgen -G "${run_dir}/step_*" | sort | tail -n 1 || true)"
  fi
  if [ -n "${latest_dir}" ] && [ -f "${latest_dir}/trainer.pt" ]; then
    echo "${latest_dir}/trainer.pt"
  fi
}

latest_ema_ckpt() {
  local run_dir="$1"
  local latest_dir=""
  if [ -d "${run_dir}" ]; then
    latest_dir="$(compgen -G "${run_dir}/step_*" | sort | tail -n 1 || true)"
  fi
  if [ -z "${latest_dir}" ]; then
    return
  fi
  if [ -f "${latest_dir}/backbone_fp32.safetensors" ]; then
    echo "${latest_dir}/backbone_fp32.safetensors"
  elif [ -f "${latest_dir}/ema_state.pt" ]; then
    echo "${latest_dir}/ema_state.pt"
  elif [ -f "${latest_dir}/trainer.pt" ]; then
    echo "${latest_dir}/trainer.pt"
  fi
}

resolve_warm_start_ckpt() {
  local raw="$1"
  if [ -z "${raw}" ]; then
    return
  fi
  if [ -d "${raw}" ]; then
    if [ -f "${raw}/backbone_fp32.safetensors" ]; then
      echo "${raw}/backbone_fp32.safetensors"
    elif [ -f "${raw}/ema_state.pt" ]; then
      echo "${raw}/ema_state.pt"
    elif [ -f "${raw}/trainer.pt" ]; then
      echo "WARN: Using ${raw}/trainer.pt (raw weights); prefer backbone_fp32.safetensors for EMA warm-start." >&2
      echo "${raw}/trainer.pt"
    fi
    return
  fi
  if [[ "${raw}" == *trainer.pt ]] && [ -f "${raw}" ]; then
    local sibling
    sibling="$(dirname "${raw}")/backbone_fp32.safetensors"
    if [ -f "${sibling}" ]; then
      echo "WARN: ${raw} holds raw non-EMA weights; consider INIT_PT=${sibling} for clean EMA warm-start." >&2
    fi
  fi
  echo "${raw}"
}

resolve_source_weights() {
  local stage="$1"
  if [ "${stage}" = "r1" ] && [ -n "${R1_SOURCE_WEIGHTS}" ]; then
    echo "${R1_SOURCE_WEIGHTS}"
    return
  fi
  if [ "${stage}" = "r2" ] && [ -n "${R2_SOURCE_WEIGHTS}" ]; then
    echo "${R2_SOURCE_WEIGHTS}"
    return
  fi
  local has_synth=0
  if has_shards "${SHARDS_DIR}/synth"; then
    has_synth=1
  fi
  python3 - "${stage}" "${DATA_DIR}/manifest_summary.json" "${SOURCES}" "${has_synth}" <<'PY'
import json, sys
from pathlib import Path

stage, summary_path, sources_env, has_synth = sys.argv[1], Path(sys.argv[2]), sys.argv[3], sys.argv[4] == "1"

present = set()
if summary_path.is_file():
    summary = json.loads(summary_path.read_text(encoding="utf-8"))
    by_src = summary.get("by_source_hours") or {}
    if by_src:
        present = {str(k).strip().lower() for k, v in by_src.items() if float(v or 0) >= 0}
    else:
        present = {str(s).strip().lower() for s in summary.get("sources", []) if str(s).strip()}
else:
    present = {s.strip().lower() for s in sources_env.split(",") if s.strip()}

present.discard("fleurs_val")
if has_synth:
    present.update({"synth_stanza", "synth_short_hint"})

has_poetry = "librivox_poetry" in present
if stage == "r1":
    if has_poetry:
        weights_map = {
            "dialogs": "0.15",
            "librivox_poetry": "0.25",
            "ruls": "0.35",
            "common_voice": "0.25",
            "mailabs": "0.15",
            "synth_stanza": "0.10",
            "synth_short_hint": "0.05",
        }
    else:
        weights_map = {
            "dialogs": "0.15",
            "ruls": "0.45",
            "common_voice": "0.40",
            "mailabs": "0.20",
            "synth_stanza": "0.10",
            "synth_short_hint": "0.05",
        }
else:
    if has_poetry:
        weights_map = {
            "dialogs": "0.35",
            "librivox_poetry": "0.35",
            "ruls": "0.20",
            "common_voice": "0.10",
            "mailabs": "0.15",
            "synth_stanza": "0.20",
            "synth_short_hint": "0.10",
        }
    else:
        weights_map = {
            "dialogs": "0.35",
            "ruls": "0.40",
            "common_voice": "0.25",
            "mailabs": "0.20",
            "synth_stanza": "0.25",
            "synth_short_hint": "0.10",
        }

if len(present) >= 2 and present.issubset(weights_map):
    print(",".join(f"{k}={weights_map[k]}" for k in sorted(present)))
PY
}

activate_venv() {
  if [ -f "${VENV_DIR}/bin/activate" ]; then
    # shellcheck disable=SC1091
    source "${VENV_DIR}/bin/activate"
  else
    echo "ERROR: venv not found at ${VENV_DIR}. Run: $0 setup" >&2
    exit 1
  fi
}

resolve_r50() {
  if [ -n "${R50:-}" ]; then
    echo "${R50}"
    return
  fi
  local audit_json="${WORK_DIR}/audit_ru.json"
  if [ -f "${audit_json}" ]; then
    python3 - "${audit_json}" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
val = d.get("recommended_r50")
if val is None:
    val = (d.get("tokenizer_and_r50") or {}).get("recommended_r50")
if val is None:
    sys.exit(f"ERROR: recommended_r50 not found in {sys.argv[1]}. Pass R50=<float> explicitly.")
print(val)
PY
    return
  fi
  echo "ERROR: R50 is unset and ${audit_json} does not exist. Run: $0 audit" >&2
  exit 1
}

ensure_gigaam_installed() {
  if python3 -c "import gigaam, hydra, omegaconf, sentencepiece" >/dev/null 2>&1; then
    return
  fi
  echo "[gigaam] Installing MIT GigaAM-v4 package + lightweight deps (preserving torch/numpy/ort) ..."
  pip install "hydra-core>=1.3.0,<1.4.0" "omegaconf>=2.3.0,<2.4.0" "sentencepiece>=0.2.0"
  pip install --no-deps "git+https://github.com/salute-developers/GigaAM.git"
}

stage_setup() {
  mkdir -p "${WORK_DIR}" "${DATA_DIR}" "${SYNTH_DIR}" "${SHARDS_DIR}" "${RUNS_DIR}" "${RELEASE_DIR}" "${WHEELS_DIR}"
  local stamp="${VENV_DIR}/.setup_done"
  if ! is_forced \
    && [ -d "${FINETUNE_DIR}" ] \
    && [ -x "${VENV_DIR}/bin/python" ] \
    && [ -f "${stamp}" ] \
    && [ "${stamp}" -nt "${SCRIPT_DIR}/requirements-ru.txt" ] \
    && [ "${stamp}" -nt "${FINETUNE_DIR}/requirements.txt" ]; then
    echo "[setup] Already complete (${stamp}); skipping (set FORCE=1 to reinstall)."
    return
  fi
  if [ ! -d "${FINETUNE_DIR}" ]; then
    git clone https://github.com/ekremcet/neutts-mini-1-finetune.git "${FINETUNE_DIR}"
  fi
  if [ ! -d "${VENV_DIR}" ]; then
    python3 -m venv "${VENV_DIR}"
  fi
  activate_venv
  pip install --upgrade pip
  pip install -r "${FINETUNE_DIR}/requirements.txt"
  pip install -r "${SCRIPT_DIR}/requirements-ru.txt"
  ensure_gigaam_installed
  touch "${stamp}"
  echo "[setup] Done. Next: accept gate at https://huggingface.co/neuphonic/neutts-mini-1 and run 'hf auth login'."
  echo "[setup] Optional for synth stage (SKIP_SYNTH=0): pip install qwen-tts"
}

stage_fetch_poetry() {
  activate_venv
  if [ "${LIBRIVOX_ASR_BACKEND}" = "gigaam" ] && [ "${LIBRIVOX_LIST_ONLY}" != "1" ] && [ "${LIBRIVOX_DOWNLOAD_ONLY}" != "1" ]; then
    ensure_gigaam_installed
  fi
  local extra_args=(
    --cache-dir "${LIBRIVOX_POETRY_DIR}"
    --delay "${LIBRIVOX_DELAY}"
    --streams "${LIBRIVOX_STREAMS}"
    --max-books "${LIBRIVOX_MAX_BOOKS}"
    --max-hours "${LIBRIVOX_MAX_HOURS}"
    --asr-backend "${LIBRIVOX_ASR_BACKEND}"
    --gigaam-model "${LIBRIVOX_GIGAAM_MODEL}"
    --gigaam-batch-size "${LIBRIVOX_GIGAAM_BATCH}"
    --whisper-model "${LIBRIVOX_WHISPER_MODEL}"
    --asr-device "${LIBRIVOX_ASR_DEVICE}"
    --audio-format "${AUDIO_FORMAT}"
  )
  if [ -n "${LIBRIVOX_IDENTIFIERS}" ]; then
    extra_args+=(--identifiers "${LIBRIVOX_IDENTIFIERS}")
  fi
  if [ "${LIBRIVOX_DISCOVER}" = "0" ]; then
    extra_args+=(--no-discover)
  fi
  if is_forced; then
    extra_args+=(--refresh-catalog)
  fi
  if [ "${LIBRIVOX_LIST_ONLY}" = "1" ]; then
    extra_args+=(--list-only)
  fi
  if [ "${LIBRIVOX_DOWNLOAD_ONLY}" = "1" ]; then
    extra_args+=(--download-only)
  fi
  python3 "${SCRIPT_DIR}/librivox_poetry.py" "${extra_args[@]}"
}

stage_prepare() {
  if ! is_forced \
    && [ "${PREPARE_NO_CACHE:-0}" != "1" ] \
    && [ -s "${DATA_DIR}/train.jsonl" ] \
    && [ -s "${DATA_DIR}/val.jsonl" ] \
    && [ -s "${DATA_DIR}/audit_20.jsonl" ] \
    && [ -s "${DATA_DIR}/manifest_summary.json" ]; then
    if python3 - \
      "${DATA_DIR}/manifest_summary.json" \
      "${SOURCES}" \
      "${DATA_DIR}" \
      "${DIALOGS_EMOTIONS}" \
      "${CV_DIR}" \
      "${CV_MDC_ID}" \
      "${CV_REPO}" \
      "${CV_SPLITS}" \
      "${MAX_CV_HOURS}" \
      "${LIBRIVOX_POETRY_DIR}" \
      "${LIBRIVOX_MAX_HOURS}" \
      "${LIBRIVOX_MAX_SPEAKER_HOURS}" \
      "${LIBRIVOX_DISCOVER}" <<'PY'
import json, os, sys
from pathlib import Path
summary = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
if summary.get("pipeline_v") != 2:
    sys.exit(1)
wanted = sorted({s.strip().lower() for s in sys.argv[2].split(",") if s.strip()})
have = sorted({str(s).strip().lower() for s in summary.get("sources", [])})
if have != wanted:
    sys.exit(1)
data_dir = Path(sys.argv[3]).resolve()
if "dialogs" in wanted:
    want_em = [e.strip().lower() for e in sys.argv[4].split(",") if e.strip()]
    want_em = ["all"] if (not want_em or "all" in want_em) else sorted(set(want_em))
    have_em = sorted({str(e).strip().lower() for e in summary.get("dialogs_emotions", [])})
    if have_em != want_em:
        sys.exit(1)
    if not (data_dir / "refs_dialogs.jsonl").is_file():
        sys.exit(1)
if "common_voice" in wanted:
    default_mdc_id = "cmxnw26pm00dh06mnrvfgbm1t"
    cv_dir_arg, cv_mdc_arg, cv_repo_arg, cv_splits_arg, max_cv_arg = sys.argv[5:10]
    mdc_dl_env = os.environ.get("MDC_DOWNLOAD_PATH", "").strip()
    downloads_dir = Path(mdc_dl_env).expanduser().resolve() if mdc_dl_env else (data_dir.parent / "downloads")
    effective_mdc = ""
    if cv_dir_arg.strip():
        want_cv_source = f"local:{Path(cv_dir_arg).expanduser().resolve()}"
    elif cv_mdc_arg.strip():
        effective_mdc = cv_mdc_arg.strip()
        want_cv_source = f"mdc:{effective_mdc}"
    elif os.environ.get("MDC_API_KEY", "").strip() or (downloads_dir / f"mdc_{default_mdc_id}.tar.gz").is_file():
        effective_mdc = default_mdc_id
        want_cv_source = f"mdc:{effective_mdc}"
    else:
        want_cv_source = f"hf:{cv_repo_arg}"
    if summary.get("cv_source") != want_cv_source:
        sys.exit(1)
    parsed_splits = [s.strip().lower() for s in cv_splits_arg.split(",") if s.strip()]
    want_splits = parsed_splits or (["validated"] if (cv_dir_arg.strip() or effective_mdc) else ["train", "dev"])
    if summary.get("cv_splits") != want_splits:
        sys.exit(1)
    if float(summary.get("max_cv_hours", -1)) != float(max_cv_arg):
        sys.exit(1)
if "librivox_poetry" in wanted:
    lvp_dir_arg, lvp_max_h, lvp_max_spk_h, lvp_disc = sys.argv[10:14]
    want_lvp_dir = str(Path(lvp_dir_arg).expanduser().resolve())
    if summary.get("librivox_poetry_dir") != want_lvp_dir:
        sys.exit(1)
    if float(summary.get("librivox_max_hours", -1)) != float(lvp_max_h):
        sys.exit(1)
    if float(summary.get("librivox_max_speaker_hours", -1)) != float(lvp_max_spk_h):
        sys.exit(1)
    if bool(summary.get("librivox_discover", True)) != (lvp_disc != "0"):
        sys.exit(1)
PY
    then
      echo "[prepare] Manifests already match v2 SOURCES=${SOURCES} DIALOGS_EMOTIONS=${DIALOGS_EMOTIONS} in ${DATA_DIR}; skipping (set FORCE=1 or PREPARE_NO_CACHE=1 to rebuild)."
      return
    fi
  fi
  activate_venv
  if [[ ",${SOURCES}," == *",librivox_poetry,"* ]] && [ "${LIBRIVOX_ASR_BACKEND}" = "gigaam" ]; then
    ensure_gigaam_installed
  fi
  local extra_args=(
    --dialogs-emotions "${DIALOGS_EMOTIONS}"
    --cv-repo "${CV_REPO}"
    --max-cv-hours "${MAX_CV_HOURS}"
    --librivox-poetry-dir "${LIBRIVOX_POETRY_DIR}"
    --librivox-delay "${LIBRIVOX_DELAY}"
    --librivox-streams "${LIBRIVOX_STREAMS}"
    --librivox-max-hours "${LIBRIVOX_MAX_HOURS}"
    --librivox-max-speaker-hours "${LIBRIVOX_MAX_SPEAKER_HOURS}"
    --librivox-asr-backend "${LIBRIVOX_ASR_BACKEND}"
    --librivox-gigaam-model "${LIBRIVOX_GIGAAM_MODEL}"
    --librivox-gigaam-batch-size "${LIBRIVOX_GIGAAM_BATCH}"
    --librivox-whisper-model "${LIBRIVOX_WHISPER_MODEL}"
    --librivox-asr-device "${LIBRIVOX_ASR_DEVICE}"
    --runorm-model "${RUNORM_MODEL}"
    --ruaccent-model "${RUACCENT_MODEL}"
    --ruaccent-threads "${RUACCENT_THREADS}"
    --workers "${PREPARE_WORKERS}"
  )
  if [ -n "${CV_DIR}" ]; then
    extra_args+=(--cv-dir "${CV_DIR}")
  fi
  if [ -n "${CV_MDC_ID}" ]; then
    extra_args+=(--cv-mdc-id "${CV_MDC_ID}")
  fi
  if [ -n "${CV_SPLITS}" ]; then
    extra_args+=(--cv-splits "${CV_SPLITS}")
  fi
  if [ -n "${LIBRIVOX_IDENTIFIERS}" ]; then
    extra_args+=(--librivox-identifiers "${LIBRIVOX_IDENTIFIERS}")
  fi
  if [ "${LIBRIVOX_DISCOVER}" = "0" ]; then
    extra_args+=(--librivox-no-discover)
  fi
  if [ -n "${MAILABS_DIR}" ]; then
    extra_args+=(--mailabs-dir "${MAILABS_DIR}")
  fi
  if [ "${SKIP_RUACCENT}" = "1" ]; then
    extra_args+=(--skip-ruaccent)
  fi
  if [ "${PREPARE_NO_CACHE:-0}" = "1" ] || is_forced; then
    extra_args+=(--no-cache)
  fi
  python3 "${SCRIPT_DIR}/prepare_ru_manifests.py" \
    --out-dir "${DATA_DIR}" \
    --sources "${SOURCES}" \
    --audio-format "${AUDIO_FORMAT}" \
    "${extra_args[@]}"
}

stage_audit() {
  if ! is_forced \
    && [ -s "${WORK_DIR}/audit_ru.json" ] \
    && [ -s "${BASE_MODEL_DIR}/neutts-backbone-q8_0.gguf" ]; then
    echo "[audit] Gate 0 already completed (${WORK_DIR}/audit_ru.json); skipping (set FORCE=1 to rerun)."
    return
  fi
  activate_venv
  local manifest="${DATA_DIR}/audit_20.jsonl"
  if [ ! -f "${manifest}" ]; then
    echo "ERROR: ${manifest} missing. Run '$0 prepare' first." >&2
    exit 1
  fi
  (
    cd "${FINETUNE_DIR}"
    python3 scripts/audit_base_model.py \
      --download --model-dir "${BASE_MODEL_DIR}" \
      --lang ru \
      --manifest "${manifest}" \
      --n-codec-clips 20 \
      --save-codec-wavs "${WORK_DIR}/audit_wavs" \
      --out-json "${WORK_DIR}/audit_ru.json"
  )
  echo "[audit] Gate 0 complete! Inspect ${WORK_DIR}/audit_wavs/*_recon.wav and ${WORK_DIR}/audit_ru.json"
  echo "[audit] Confirm byte_fallback=true, unk_frac=0.0, and clean Russian sibilants/soft consonants BEFORE training."
}

stage_synth() {
  if [ "${SKIP_SYNTH}" = "1" ]; then
    echo "[synth] SKIP_SYNTH=1 — skipping synthetic poetry generation."
    return
  fi
  if ! is_forced && [ -s "${SYNTH_DIR}/synth_poetry.jsonl" ]; then
    echo "[synth] Synthetic manifest already exists (${SYNTH_DIR}/synth_poetry.jsonl); skipping (set FORCE=1 to regenerate)."
    return
  fi
  activate_venv
  local refs="${DATA_DIR}/refs_dialogs.jsonl"
  if [ ! -f "${refs}" ]; then
    echo "ERROR: ${refs} missing. Ensure 'dialogs' was included in SOURCES during 'prepare'." >&2
    exit 1
  fi
  local extra_args=(
    --runorm-model "${RUNORM_MODEL}"
    --ruaccent-model "${RUACCENT_MODEL}"
    --ruaccent-threads "${RUACCENT_THREADS}"
  )
  if [ -n "${POEMS_SOURCE}" ]; then
    extra_args+=(--poems-source "${POEMS_SOURCE}")
  fi
  if [ "${SKIP_RUACCENT}" = "1" ]; then
    extra_args+=(--skip-ruaccent)
  fi
  python3 "${SCRIPT_DIR}/generate_poetry_synth.py" \
    --refs "${refs}" \
    --out-dir "${SYNTH_DIR}" \
    --audio-format "${AUDIO_FORMAT}" \
    "${extra_args[@]}"
}

stage_pack() {
  activate_venv
  _pack_one_manifest() {
    local manifest="$1"
    local out_dir="$2"
    local label="$3"
    local reuse_from="${4:-}"
    if ! is_forced && has_fresh_shards "${out_dir}" "${manifest}"; then
      echo "[pack] ${label} shards up-to-date in ${out_dir}; skipping (set FORCE=1 to repack)."
      return
    fi
    if [ "${PACK_FAST}" = "1" ]; then
      local reuse_args=()
      if is_forced || [ "${PACK_REUSE}" = "0" ]; then
        reuse_args+=(--no-reuse)
      elif [ -n "${reuse_from}" ]; then
        reuse_args+=(--reuse-from "${reuse_from}")
      fi
      python3 "${SCRIPT_DIR}/align_and_pack_fast.py" \
        --manifest "${manifest}" \
        --out-dir "${out_dir}" \
        --base-dir "${BASE_MODEL_DIR}" \
        --finetune-repo "${FINETUNE_DIR}" \
        --lang ru \
        --romanizer uroman \
        --custom-romanizer "ru_text:romanize_ru_for_mms_fa" \
        --batch-size "${PACK_BATCH_SIZE}" \
        --io-workers "${PACK_IO_WORKERS}" \
        --align-workers "${PACK_ALIGN_WORKERS}" \
        "${reuse_args[@]}"
    else
      rm -f "${out_dir}"/shard_*.pt
      python3 "${SCRIPT_DIR}/pack_parallel.py" \
        --align-script "${FINETUNE_DIR}/scripts/align_and_pack.py" \
        --manifest "${manifest}" \
        --out-dir "${out_dir}" \
        --base-dir "${BASE_MODEL_DIR}" \
        --lang ru \
        --romanizer uroman \
        --custom-romanizer "ru_text:romanize_ru_for_mms_fa" \
        --workers "${PACK_WORKERS}"
    fi
  }
  (
    cd "${FINETUNE_DIR}"
    _pack_one_manifest "${DATA_DIR}/train.jsonl" "${SHARDS_DIR}/train" "Train" "${SHARDS_DIR}/val"
    _pack_one_manifest "${DATA_DIR}/val.jsonl" "${SHARDS_DIR}/val" "Val"
    if [ "${SKIP_SYNTH}" != "1" ] && [ -s "${SYNTH_DIR}/synth_poetry.jsonl" ]; then
      _pack_one_manifest "${SYNTH_DIR}/synth_poetry.jsonl" "${SHARDS_DIR}/synth" "Synth"
    fi
  )
}

stage_train_r1() {
  local run_dir="${RUNS_DIR}/ru_r1"
  local final_ckpt="${run_dir}/step_$(printf '%06d' "${R1_STEPS}")/trainer.pt"
  if ! is_forced && [ -f "${final_ckpt}" ]; then
    echo "[train-r1] Final checkpoint already exists (${final_ckpt}); skipping (set FORCE=1 to retrain)."
    return
  fi
  activate_venv
  local r50
  r50="$(resolve_r50)"
  local train_dirs="${SHARDS_DIR}/train"
  if has_shards "${SHARDS_DIR}/synth"; then
    train_dirs="${train_dirs},${SHARDS_DIR}/synth"
  fi
  local src_weights_spec
  src_weights_spec="$(resolve_source_weights r1)"
  local src_weights=()
  if [ -n "${src_weights_spec}" ]; then
    src_weights=(--source-weights "${src_weights_spec}")
  fi
  local resume_args=()
  if ! is_forced; then
    local latest_r1
    latest_r1="$(latest_ckpt "${run_dir}")"
    if [ -n "${latest_r1}" ]; then
      echo "[train-r1] Resuming from checkpoint: ${latest_r1}"
      resume_args+=(--init-pt "${latest_r1}")
    fi
  fi
  local hf_args=()
  if [ -n "${HF_REPO}" ]; then
    hf_args+=(--hf-repo "${HF_REPO}" --hf-subdir ru_r1)
  fi
  echo "[train-r1] Starting Stage 1 (steps=${R1_STEPS}, save_every=${R1_SAVE_EVERY}, bs=${BATCH_SIZE}x${GRAD_ACCUM}, lr=${R1_LR}, r50=${r50}, stress_keep=${MNEME_STRESS_KEEP_PROB}, stress_partial=${MNEME_STRESS_PARTIAL_PROB}, weights=${src_weights_spec:-auto})"
  (
    cd "${FINETUNE_DIR}"
    python3 -m src.train_minitts \
      --base-gguf "${BASE_MODEL_DIR}/neutts-backbone-q8_0.gguf" \
      --lang ru --r50 "${r50}" \
      --train-shards "${train_dirs}" \
      --val-shards "${SHARDS_DIR}/val" \
      --out-dir "${run_dir}" \
      --batch-size "${BATCH_SIZE}" --grad-accum "${GRAD_ACCUM}" \
      --balanced-sampling --require-multi-clip --male-share 0.50 \
      "${src_weights[@]}" \
      --drop-ref-p 0.05 --drop-text-p 0.10 \
      --custom-normalizer "ru_text:normalize_ru_train_stress_dropout" \
      --ev-weight 0.5 --ev-label-smoothing 0.0 --flow-weight 1.0 \
      --ema-decay 0.999 --lr "${R1_LR}" --warmup-steps 500 --max-steps "${R1_STEPS}" \
      --cfg-steps "${CFG_STEPS}" --cfg-temp "${CFG_TEMP}" --cfg-voice "${CFG_VOICE}" \
      --save-every "${R1_SAVE_EVERY}" --eval-every 500 \
      "${resume_args[@]}" \
      "${hf_args[@]}"
  )
}

stage_train_r2() {
  local run_dir="${RUNS_DIR}/ru_r2"
  local final_ckpt="${run_dir}/step_$(printf '%06d' "${R2_STEPS}")/trainer.pt"
  if ! is_forced && [ -f "${final_ckpt}" ]; then
    echo "[train-r2] Final checkpoint already exists (${final_ckpt}); skipping (set FORCE=1 to retrain)."
    return
  fi
  activate_venv
  local r50
  r50="$(resolve_r50)"
  local init_args=()
  local latest_r2=""
  if ! is_forced; then
    latest_r2="$(latest_ckpt "${run_dir}")"
  fi
  if [ -n "${latest_r2}" ]; then
    echo "[train-r2] Resuming Stage 2 from checkpoint: ${latest_r2}"
    init_args+=(--init-pt "${latest_r2}")
  else
    local init_pt
    init_pt="$(resolve_warm_start_ckpt "${INIT_PT:-$(latest_ema_ckpt "${RUNS_DIR}/ru_r1")}")"
    if [ -z "${init_pt}" ] || [ ! -f "${init_pt}" ]; then
      echo "ERROR: Stage 1 checkpoint not found under ${RUNS_DIR}/ru_r1. Run '$0 train-r1' first." >&2
      exit 1
    fi
    echo "[train-r2] Warm-starting Stage 2 polish from EMA weights: ${init_pt}"
    init_args+=(--init-pt "${init_pt}" --warm-start)
  fi
  local train_dirs="${SHARDS_DIR}/train"
  if has_shards "${SHARDS_DIR}/synth"; then
    train_dirs="${train_dirs},${SHARDS_DIR}/synth"
  fi
  local src_weights_spec
  src_weights_spec="$(resolve_source_weights r2)"
  local src_weights=()
  if [ -n "${src_weights_spec}" ]; then
    src_weights=(--source-weights "${src_weights_spec}")
  fi
  local hf_args=()
  if [ -n "${HF_REPO}" ]; then
    hf_args+=(--hf-repo "${HF_REPO}" --hf-subdir ru_r2)
  fi
  echo "[train-r2] Starting Stage 2 (steps=${R2_STEPS}, bs=${R2_BATCH_SIZE}x${R2_GRAD_ACCUM}, lr=${R2_LR}, r50=${r50}, stress_keep=${MNEME_STRESS_KEEP_PROB}, stress_partial=${MNEME_STRESS_PARTIAL_PROB}, weights=${src_weights_spec:-auto})"
  (
    cd "${FINETUNE_DIR}"
    python3 -m src.train_minitts \
      --base-gguf "${BASE_MODEL_DIR}/neutts-backbone-q8_0.gguf" \
      --dec-gguf "${BASE_MODEL_DIR}/neutts-decoder-q8_0.gguf" \
      "${init_args[@]}" \
      --lang ru --r50 "${r50}" \
      --train-shards "${train_dirs}" \
      --val-shards "${SHARDS_DIR}/val" \
      --out-dir "${run_dir}" \
      --batch-size "${R2_BATCH_SIZE}" --grad-accum "${R2_GRAD_ACCUM}" \
      --balanced-sampling --require-multi-clip --male-share 0.50 \
      "${src_weights[@]}" \
      --drop-ref-p 0.05 --drop-text-p 0.05 \
      --custom-normalizer "ru_text:normalize_ru_train_stress_dropout" \
      --ev-weight 0.5 --ev-label-smoothing 0.0 --flow-weight 1.0 \
      --stft-weight 0.15 --mel-weight 0.5 \
      --ema-decay 0.999 --lr "${R2_LR}" --warmup-steps 150 --max-steps "${R2_STEPS}" \
      --cfg-steps "${CFG_STEPS}" --cfg-temp "${CFG_TEMP}" --cfg-voice "${CFG_VOICE}" \
      --save-every 500 --eval-every 250 \
      "${hf_args[@]}"
  )
}

stage_soup() {
  activate_venv
  local r50
  r50="$(resolve_r50)"
  local c1="${CKPT1:-$(latest_ema_ckpt "${RUNS_DIR}/ru_r1")}"
  local c2="${CKPT2:-$(latest_ema_ckpt "${RUNS_DIR}/ru_r2")}"
  if [ -z "${c1}" ] || [ ! -f "${c1}" ] || [ -z "${c2}" ] || [ ! -f "${c2}" ]; then
    echo "ERROR: Missing checkpoints for soup (c1='${c1}', c2='${c2}'). Run train-r1 and train-r2 first." >&2
    exit 1
  fi
  local out_backbone="${RELEASE_DIR}/neutts-backbone-q8_0.gguf"
  local out_decoder="${RELEASE_DIR}/neutts-decoder-q8_0.gguf"
  if ! is_forced \
    && [ -s "${out_backbone}" ] \
    && [ -s "${out_decoder}" ] \
    && [ "${out_backbone}" -nt "${c1}" ] \
    && [ "${out_backbone}" -nt "${c2}" ]; then
    echo "[soup] Release bundle already up-to-date (${out_backbone}); skipping (set FORCE=1 to rebuild)."
    return
  fi
  mkdir -p "${RELEASE_DIR}"
  (
    cd "${FINETUNE_DIR}"
    python3 scripts/soup_checkpoints.py \
      --base-gguf "${BASE_MODEL_DIR}/neutts-backbone-q8_0.gguf" \
      --lang ru --r50 "${r50}" \
      --ckpts "${c1},${c2}" \
      --weights "${SOUP_WEIGHTS:-0.5,0.5}" \
      --prefer-ema \
      --cfg-steps "${CFG_STEPS}" --cfg-temp "${CFG_TEMP}" --cfg-voice "${CFG_VOICE}" \
      --out-dir "${RELEASE_DIR}"
  )
  cp -f "${BASE_MODEL_DIR}/neutts-decoder-q8_0.gguf" "${RELEASE_DIR}/"
  if [ -f "${BASE_MODEL_DIR}/neutts-voice-encoder-q8_0.gguf" ]; then
    cp -f "${BASE_MODEL_DIR}/neutts-voice-encoder-q8_0.gguf" "${RELEASE_DIR}/"
  fi
  echo "[soup] Exported release bundle to ${RELEASE_DIR}"
}

stage_patch_runtime() {
  activate_venv
  local stamp="${WHEELS_DIR}/.installed_ru"
  if ! is_forced \
    && [ -f "${stamp}" ] \
    && [ "${stamp}" -nt "${SCRIPT_DIR}/patches/russian_normaliser.patch" ] \
    && python3 -c "import neutts" >/dev/null 2>&1; then
    echo "[patch-runtime] Patched neutts wheel already installed (${stamp}); skipping (set FORCE=1 to rebuild)."
    return
  fi
  if [ ! -d "${NEUTTS_DIR}" ]; then
    git clone --recurse-submodules https://github.com/neuphonic/neutts.git "${NEUTTS_DIR}"
  fi
  (
    cd "${NEUTTS_DIR}"
    if ! git apply --check "${SCRIPT_DIR}/patches/russian_normaliser.patch" 2>/dev/null; then
      echo "[patch-runtime] Patch already applied or upstream moved; checking manually..."
    else
      git apply "${SCRIPT_DIR}/patches/russian_normaliser.patch"
      echo "[patch-runtime] Applied russian_normaliser.patch cleanly."
    fi
  )
  mkdir -p "${WHEELS_DIR}"
  rm -f "${WHEELS_DIR}"/neutts-*.whl

  local mode="${WHEEL_BUILD_MODE}"
  if [ "${mode}" = "auto" ]; then
    if [ -f /run/.containerenv ] || [ -f /.dockerenv ]; then
      mode="native"
    elif [ -n "${CONTAINER_ENGINE}" ]; then
      mode="${CONTAINER_ENGINE}"
    elif command -v podman >/dev/null 2>&1; then
      mode="podman"
    elif command -v docker >/dev/null 2>&1; then
      mode="docker"
    else
      mode="native"
    fi
  fi

  case "${mode}" in
    native)
      echo "[patch-runtime] Building neutts wheel natively in current environment..."
      python3 -m pip install --no-cache-dir scikit-build-core cmake ninja
      python3 -m pip wheel --no-build-isolation --no-deps -w "${WHEELS_DIR}" "${NEUTTS_DIR}"
      ;;
    podman)
      echo "[patch-runtime] Building neutts wheel with Podman (${MANYLINUX_IMAGE})..."
      local podman_user_args=()
      if [ "$(id -u)" != "0" ]; then
        podman_user_args+=(--userns=keep-id)
      fi
      podman run --rm \
        "${podman_user_args[@]}" \
        --security-opt=label=disable \
        -e HOME=/tmp \
        -e PIP_CACHE_DIR=/tmp/pip-cache \
        -e PY_TAG="${PYTHON_TAG}" \
        -v "${NEUTTS_DIR}:/src/neutts" \
        -v "${WHEELS_DIR}:/out/wheels" \
        "${MANYLINUX_IMAGE}" \
        bash -lc '
          set -euo pipefail
          PY="/opt/python/${PY_TAG}/bin/python"
          "${PY}" -m pip install --no-cache-dir --user scikit-build-core cmake ninja
          export PATH="/tmp/.local/bin:${PATH}"
          "${PY}" -m pip wheel --no-build-isolation --no-deps -w /out/wheels /src/neutts
          ls -lh /out/wheels/neutts-*.whl
        '
      ;;
    docker)
      echo "[patch-runtime] Building neutts wheel with Docker..."
      "${FINETUNE_DIR}/scripts/build_linux_wheel.sh" "${NEUTTS_DIR}" "${WHEELS_DIR}"
      ;;
    *)
      echo "ERROR: Invalid WHEEL_BUILD_MODE='${mode}'. Expected auto|native|podman|docker." >&2
      exit 1
      ;;
  esac

  pip install --force-reinstall "${WHEELS_DIR}"/neutts-*.whl
  touch "${stamp}"
  echo "[patch-runtime] Installed patched neutts wheel with language='ru'."
}

resolve_refs_file() {
  if [ -n "${REFS_FILE}" ]; then
    echo "${REFS_FILE}"
  elif [ -s "${DATA_DIR}/refs_poetry.jsonl" ]; then
    echo "${DATA_DIR}/refs_poetry.jsonl"
  else
    echo "${DATA_DIR}/refs_dialogs.jsonl"
  fi
}

stage_select_refs() {
  local out_refs="${REFS_FILE:-${DATA_DIR}/refs_poetry.jsonl}"
  if ! is_forced && [ -s "${out_refs}" ] && [ "${out_refs}" -nt "${DATA_DIR}/train.jsonl" ]; then
    echo "[select-refs] Poetry references already up-to-date (${out_refs}); skipping (set FORCE=1 to rebuild)."
    return
  fi
  activate_venv
  if [ ! -f "${DATA_DIR}/train.jsonl" ]; then
    echo "ERROR: ${DATA_DIR}/train.jsonl missing. Run '$0 prepare' first." >&2
    exit 1
  fi
  python3 "${SCRIPT_DIR}/select_poetry_refs.py" \
    --manifest "${DATA_DIR}/train.jsonl" \
    --out "${out_refs}"
}

stage_voices() {
  local stamp="${VOICES_DIR}/.voices_done"
  local backbone="${RELEASE_DIR}/neutts-backbone-q8_0.gguf"
  local refs
  refs="$(resolve_refs_file)"
  if ! is_forced \
    && [ -f "${stamp}" ] \
    && [ -f "${backbone}" ] \
    && [ "${stamp}" -nt "${backbone}" ] \
    && [ "${stamp}" -nt "${refs}" ] \
    && compgen -G "${VOICES_DIR}/*.mtv" >/dev/null; then
    echo "[voices] Baked .mtv voices already up-to-date in ${VOICES_DIR}; skipping (set FORCE=1 to rebake)."
    return
  fi
  activate_venv
  mkdir -p "${VOICES_DIR}"
  python3 - "${RELEASE_DIR}" "${refs}" "${VOICES_DIR}" <<'PY'
import json, sys
from pathlib import Path
from neutts import NeuTTSMini
from ru_text import normalize_ru_eval

model_dir, refs_path, out_dir = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
tts = NeuTTSMini(
    str(model_dir),
    language="ru",
    seed=42,
    watermark=False,
    telemetry=False,
)
for ln in refs_path.read_text(encoding="utf-8").splitlines():
    if not ln.strip():
        continue
    r = json.loads(ln)
    name = r["speaker_id"].replace("dialogs_", "")
    out_mtv = out_dir / f"{name}.mtv"
    tts.add_voice(name, r["audio_path"], normalize_ru_eval(r["text"]), save_as=str(out_mtv))
    print(f"[voices] Saved {out_mtv}")
PY
  touch "${stamp}"
}

stage_preview() {
  activate_venv
  if ! python3 -c "import neutts" >/dev/null 2>&1; then
    stage_patch_runtime
  fi

  local backbone="${PREVIEW_GGUF:-${CKPT:-}}"
  if [ -z "${backbone}" ]; then
    local latest_dir=""
    if [ -d "${RUNS_DIR}/ru_r2" ]; then
      latest_dir="$(compgen -G "${RUNS_DIR}/ru_r2/step_*" | sort | tail -n 1 || true)"
    fi
    if [ -z "${latest_dir}" ] && [ -d "${RUNS_DIR}/ru_r1" ]; then
      latest_dir="$(compgen -G "${RUNS_DIR}/ru_r1/step_*" | sort | tail -n 1 || true)"
    fi
    if [ -n "${latest_dir}" ] && [ -f "${latest_dir}/neutts-backbone-q8_0.gguf" ]; then
      backbone="${latest_dir}/neutts-backbone-q8_0.gguf"
    elif [ -f "${RELEASE_DIR}/neutts-backbone-q8_0.gguf" ]; then
      backbone="${RELEASE_DIR}/neutts-backbone-q8_0.gguf"
    fi
  fi
  if [ -z "${backbone}" ] || [ ! -f "${backbone}" ]; then
    echo "ERROR: No checkpoint GGUF found. Pass CKPT=/path/to/neutts-backbone-q8_0.gguf or wait for first save_every checkpoint." >&2
    exit 1
  fi
  local refs
  refs="$(resolve_refs_file)"
  if [ ! -f "${refs}" ]; then
    echo "ERROR: ${refs} missing. Run '$0 prepare' or '$0 select-refs' first." >&2
    exit 1
  fi

  local model_dir="${WORK_DIR}/preview_model"
  local out_dir="${WORK_DIR}/preview_wavs"
  mkdir -p "${model_dir}" "${out_dir}"
  ln -sf "$(realpath "${backbone}")" "${model_dir}/neutts-backbone-q8_0.gguf"
  ln -sf "$(realpath "${BASE_MODEL_DIR}/neutts-decoder-q8_0.gguf")" "${model_dir}/neutts-decoder-q8_0.gguf"
  if [ -f "${BASE_MODEL_DIR}/neutts-voice-encoder-q8_0.gguf" ]; then
    ln -sf "$(realpath "${BASE_MODEL_DIR}/neutts-voice-encoder-q8_0.gguf")" "${model_dir}/neutts-voice-encoder-q8_0.gguf"
  fi

  echo "[preview] Using backbone (CPU-only): ${backbone} | refs=${refs} | chunk_lines=${EVAL_CHUNK_LINES}"
  python3 - "${model_dir}" "${refs}" "${out_dir}" "${VOICE:-all}" "${TEXT:-}" "${EVAL_CHUNK_LINES}" "${EVAL_CHUNK_PAUSE_MS}" <<'PY'
import json, sys
from pathlib import Path
import soundfile as sf
from neutts import NeuTTSMini
from eval_ru_poetry import synthesize_prompt
from ru_text import normalize_ru_eval

model_dir, refs_path, out_dir = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
voice_filter = sys.argv[4].strip().lower()
custom_text = sys.argv[5].strip()
chunk_lines = int(sys.argv[6])
chunk_pause_ms = int(sys.argv[7])

refs = [json.loads(ln) for ln in refs_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
if voice_filter and voice_filter != "all":
    refs = [r for r in refs if r["speaker_id"].replace("dialogs_", "").lower() == voice_filter]
if not refs:
    sys.exit(f"ERROR: No voice matching VOICE={voice_filter!r} in {refs_path}")

if custom_text:
    prompts = [("custom", custom_text)]
else:
    prompts = [
        ("stanza_pushkin", "Моро\u0301з и со\u0301лнце; день чуде\u0301сный!\nЕщё ты дре\u0301млешь, друг преле\u0301стный —\nПора\u0301, краса\u0301вица, просни\u0301сь:\nОткро\u0301й сомкну\u0301ты не\u0301гой взо\u0301ры."),
        ("stanza_lukomorye", "У лукомо\u0301рья дуб зелёный;\nЗлата\u0301я цепь на ду\u0301бе том:\nИ днём и но\u0301чью кот учёный\nВсё хо\u0301дит по цепи\u0301 круго\u0301м."),
        ("homograph_stressed", "Стари\u0301нный за\u0301мок стоя\u0301л на холме\u0301, а тяжёлый замо\u0301к на воро\u0301тах заржаве\u0301л."),
        ("homograph_unstressed", "Старинный замок стоял на холме, а тяжёлый замок на воротах заржавел."),
    ]

tts = NeuTTSMini(
    str(model_dir),
    language="ru",
    seed=42,
    n_threads=4,
    watermark=False,
    telemetry=False,
)
for r in refs:
    name = r["speaker_id"].replace("dialogs_", "")
    tts.add_voice(name, r["audio_path"], normalize_ru_eval(r["text"]))
    for cat, raw in prompts:
        wav, elapsed = synthesize_prompt(
            tts,
            raw,
            speaker=name,
            chunk_lines=chunk_lines,
            chunk_pause_ms=chunk_pause_ms,
        )
        dur = wav.size / 24000.0
        rtf = elapsed / max(dur, 1e-4)
        out_wav = out_dir / f"{name}_{cat}.wav"
        sf.write(str(out_wav), wav, 24000, subtype="PCM_16")
        print(f"[preview] {out_wav} (dur={dur:.2f}s, cpu_rtf={rtf:.3f})", flush=True)
PY
}

stage_eval() {
  local results_json="${WORK_DIR}/eval_ru_results.json"
  local backbone="${RELEASE_DIR}/neutts-backbone-q8_0.gguf"
  local refs
  refs="$(resolve_refs_file)"
  if ! is_forced \
    && [ -s "${results_json}" ] \
    && [ -f "${backbone}" ] \
    && [ "${results_json}" -nt "${backbone}" ] \
    && [ "${results_json}" -nt "${refs}" ]; then
    echo "[eval] Evaluation results already up-to-date (${results_json}); skipping (set FORCE=1 to re-eval)."
    return
  fi
  activate_venv
  if [ "${EVAL_ASR_BACKEND}" = "gigaam" ]; then
    ensure_gigaam_installed
  fi
  echo "[eval] Using refs=${refs} | chunk_lines=${EVAL_CHUNK_LINES}"
  python3 "${SCRIPT_DIR}/eval_ru_poetry.py" \
    --model-dir "${RELEASE_DIR}" \
    --refs "${refs}" \
    --prompts "${SCRIPT_DIR}/benchmarks/ru_poetry_prompts.jsonl" \
    --finetune-repo "${FINETUNE_DIR}" \
    --asr-backend "${EVAL_ASR_BACKEND}" \
    --gigaam-model "${EVAL_GIGAAM_MODEL}" \
    --gigaam-cache-dir "${LIBRIVOX_POETRY_DIR}/gigaam_models" \
    --chunk-lines "${EVAL_CHUNK_LINES}" \
    --chunk-pause-ms "${EVAL_CHUNK_PAUSE_MS}" \
    --wav-dir "${WORK_DIR}/eval_wavs" \
    --out-json "${results_json}"
}

stage="${1:-}"
case "${stage}" in
  setup) stage_setup ;;
  fetch-poetry) stage_fetch_poetry ;;
  prepare) stage_prepare ;;
  audit) stage_audit ;;
  synth) stage_synth ;;
  pack) stage_pack ;;
  train-r1) stage_train_r1 ;;
  train-r2) stage_train_r2 ;;
  soup) stage_soup ;;
  patch-runtime) stage_patch_runtime ;;
  select-refs) stage_select_refs ;;
  voices) stage_voices ;;
  preview) stage_preview ;;
  eval) stage_eval ;;
  all)
    stage_setup
    stage_prepare
    stage_audit
    stage_synth
    stage_pack
    stage_train_r1
    stage_train_r2
    stage_soup
    stage_patch_runtime
    stage_select_refs
    stage_voices
    stage_eval
    ;;
  *)
    echo "Usage: $0 {setup|fetch-poetry|prepare|audit|synth|pack|train-r1|train-r2|soup|patch-runtime|select-refs|voices|preview|eval|all}" >&2
    exit 1
    ;;
esac
