#!/usr/bin/env bash
# Stage-based RTX 4090 fine-tuning pipeline for Russian NeuTTS Mini 1 (Mneme).
#
# Usage:
#   tool/tts_train/run_pipeline.sh <stage>
#
# Stages:
#   setup          Clone ekremcet/neutts-mini-1-finetune, create venv, install deps
#   prepare        Download/stream clean RU datasets (Dialogs + RuLS [+ optional sources]) & RUAccent
#   audit          Gate 0: download neuphonic/neutts-mini-1 and audit frozen 10M minidec on 20 RU clips
#   synth          Generate Apache-2.0 Qwen3-TTS synthetic poetry stanzas & short hints (WER-gated)
#   pack           Force-align via MMS_FA (custom RU romanizer) & pack 12.5 Hz x_gt shards
#   train-r1       Stage 1: full BF16 + EMA training of 37M minitts backbone (with stress dropout)
#   train-r2       Stage 2: warm-start polish with MiniDec STFT+Mel loss & poetry/Dialogs boost
#   soup           FP32 weight soup of best checkpoints -> Q8_0 GGUF export
#   patch-runtime  Clone neuphonic/neutts, apply russian_normaliser.patch, build & install wheel
#   voices         Bake permanent .mtv voice files for Masha / Dima / Sveta (from Dialogs refs)
#   eval           Run Go/No-Go evaluation (stanzas, short hints, stressed/unstressed homographs)
#   all            Run setup -> prepare -> audit -> synth -> pack -> train-r1 -> train-r2 -> soup -> patch-runtime -> voices -> eval
#
# Key env overrides:
#   WORK_DIR=.tts_train_work          Working directory on NVMe SSD (~150-200 GB free recommended)
#   SOURCES=dialogs,ruls              Full clean set: dialogs,ruls,mailabs,common_voice,balalaika_longform,fleurs_val
#   MAILABS_DIR=""                    Optional local path to extracted M-AILABS ru_RU
#   POEMS_SOURCE=""                   Optional path to .poetree/ru, Mneme .db, or .txt/.jsonl
#   MNEME_STRESS_KEEP_PROB=0.65       Stress-dropout keep probability (0.65 = 65% stressed, 35% plain)
#   R50=""                            Override calibrated minitts.settings.r50 (auto-read from audit_ru.json)
#   BATCH_SIZE=32 GRAD_ACCUM=1        RTX 4090 (24 GB VRAM) defaults (< 6 GB for BF16 37M)
#   R1_STEPS=30000 R2_STEPS=3000      Training steps for Round 1 & Round 2 polish
#   HF_REPO=""                        Optional private HF repo for checkpoint backups
#   WHEEL_BUILD_MODE=auto             Wheel build mode: auto | native | podman | docker
#   CONTAINER_ENGINE=""               Optional engine override when auto (defaults to podman, then docker)
#   MANYLINUX_IMAGE=quay.io/pypa/manylinux_2_28_x86_64
#   PYTHON_TAG=cp312-cp312
#   PREPARE_NO_CACHE=0                Set to 1 to bypass per-source cache in prepare
#   RUACCENT_MODEL=cascade            RUAccent v2 tier: cascade | large | medium | small (or legacy 1.x name)
#   RUACCENT_THREADS=4                ONNX Runtime threads for RUAccent v2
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

SOURCES="${SOURCES:-dialogs,ruls}"
MAILABS_DIR="${MAILABS_DIR:-}"
POEMS_SOURCE="${POEMS_SOURCE:-}"
AUDIO_FORMAT="${AUDIO_FORMAT:-flac}"
export MNEME_STRESS_KEEP_PROB="${MNEME_STRESS_KEEP_PROB:-0.65}"

BATCH_SIZE="${BATCH_SIZE:-32}"
GRAD_ACCUM="${GRAD_ACCUM:-1}"
R1_STEPS="${R1_STEPS:-30000}"
R1_LR="${R1_LR:-2e-4}"
R2_STEPS="${R2_STEPS:-3000}"
R2_LR="${R2_LR:-5e-5}"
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
SKIP_RUACCENT="${SKIP_RUACCENT:-0}"
SKIP_SYNTH="${SKIP_SYNTH:-0}"

export PYTHONPATH="${SCRIPT_DIR}:${FINETUNE_DIR}:${PYTHONPATH:-}"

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

stage_setup() {
  mkdir -p "${WORK_DIR}" "${DATA_DIR}" "${SYNTH_DIR}" "${SHARDS_DIR}" "${RUNS_DIR}" "${RELEASE_DIR}" "${WHEELS_DIR}"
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
  echo "[setup] Done. Next: accept gate at https://huggingface.co/neuphonic/neutts-mini-1 and run 'hf auth login'."
  echo "[setup] Optional for synth stage: pip install qwen-tts"
}

stage_prepare() {
  activate_venv
  local extra_args=(
    --runorm-model "${RUNORM_MODEL}"
    --ruaccent-model "${RUACCENT_MODEL}"
    --ruaccent-threads "${RUACCENT_THREADS}"
  )
  if [ -n "${MAILABS_DIR}" ]; then
    extra_args+=(--mailabs-dir "${MAILABS_DIR}")
  fi
  if [ "${SKIP_RUACCENT}" = "1" ]; then
    extra_args+=(--skip-ruaccent)
  fi
  if [ "${PREPARE_NO_CACHE:-0}" = "1" ]; then
    extra_args+=(--no-cache)
  fi
  python3 "${SCRIPT_DIR}/prepare_ru_manifests.py" \
    --out-dir "${DATA_DIR}" \
    --sources "${SOURCES}" \
    --audio-format "${AUDIO_FORMAT}" \
    "${extra_args[@]}"
}

stage_audit() {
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
  local pack_args=(
    --base-dir "${BASE_MODEL_DIR}"
    --lang ru
    --romanizer uroman
  )
  (
    cd "${FINETUNE_DIR}"
    python3 scripts/align_and_pack.py \
      --manifest "${DATA_DIR}/train.jsonl" \
      --out-dir "${SHARDS_DIR}/train" \
      "${pack_args[@]}"
    python3 scripts/align_and_pack.py \
      --manifest "${DATA_DIR}/val.jsonl" \
      --out-dir "${SHARDS_DIR}/val" \
      "${pack_args[@]}"
    if [ -f "${SYNTH_DIR}/synth_poetry.jsonl" ]; then
      python3 scripts/align_and_pack.py \
        --manifest "${SYNTH_DIR}/synth_poetry.jsonl" \
        --out-dir "${SHARDS_DIR}/synth" \
        "${pack_args[@]}"
    fi
  )
}

stage_train_r1() {
  activate_venv
  local r50
  r50="$(resolve_r50)"
  local train_dirs="${SHARDS_DIR}/train"
  if [ -d "${SHARDS_DIR}/synth" ]; then
    train_dirs="${train_dirs},${SHARDS_DIR}/synth"
  fi
  local hf_args=()
  if [ -n "${HF_REPO}" ]; then
    hf_args+=(--hf-repo "${HF_REPO}" --hf-subdir ru_r1)
  fi
  echo "[train-r1] Starting Stage 1 (steps=${R1_STEPS}, lr=${R1_LR}, r50=${r50}, stress_keep=${MNEME_STRESS_KEEP_PROB})"
  (
    cd "${FINETUNE_DIR}"
    python3 -m src.train_minitts \
      --base-gguf "${BASE_MODEL_DIR}/neutts-backbone-q8_0.gguf" \
      --lang ru --r50 "${r50}" \
      --train-shards "${train_dirs}" \
      --val-shards "${SHARDS_DIR}/val" \
      --out-dir "${RUNS_DIR}/ru_r1" \
      --batch-size "${BATCH_SIZE}" --grad-accum "${GRAD_ACCUM}" \
      --balanced-sampling --require-multi-clip --male-share 0.50 \
      --drop-ref-p 0.05 --drop-text-p 0.10 \
      --custom-normalizer "ru_text:normalize_ru_train_stress_dropout" \
      --ev-weight 0.5 --ev-label-smoothing 0.0 --flow-weight 1.0 \
      --ema-decay 0.999 --lr "${R1_LR}" --warmup-steps 500 --max-steps "${R1_STEPS}" \
      --cfg-steps "${CFG_STEPS}" --cfg-temp "${CFG_TEMP}" --cfg-voice "${CFG_VOICE}" \
      --save-every 2000 --eval-every 500 \
      "${hf_args[@]}"
  )
}

stage_train_r2() {
  activate_venv
  local r50
  r50="$(resolve_r50)"
  local init_pt="${INIT_PT:-$(ls -1d "${RUNS_DIR}/ru_r1"/step_* | sort | tail -n 1)/trainer.pt}"
  local train_dirs="${SHARDS_DIR}/train"
  local src_weights=()
  if [ -d "${SHARDS_DIR}/synth" ]; then
    train_dirs="${train_dirs},${SHARDS_DIR}/synth"
    src_weights=(--source-weights "dialogs=0.40,synth_stanza=0.25,synth_short_hint=0.10,ruls=0.25")
  fi
  local hf_args=()
  if [ -n "${HF_REPO}" ]; then
    hf_args+=(--hf-repo "${HF_REPO}" --hf-subdir ru_r2)
  fi
  echo "[train-r2] Starting Stage 2 polish from ${init_pt} (steps=${R2_STEPS}, lr=${R2_LR}, r50=${r50})"
  (
    cd "${FINETUNE_DIR}"
    python3 -m src.train_minitts \
      --base-gguf "${BASE_MODEL_DIR}/neutts-backbone-q8_0.gguf" \
      --dec-gguf "${BASE_MODEL_DIR}/neutts-decoder-q8_0.gguf" \
      --init-pt "${init_pt}" --warm-start \
      --lang ru --r50 "${r50}" \
      --train-shards "${train_dirs}" \
      --val-shards "${SHARDS_DIR}/val" \
      --out-dir "${RUNS_DIR}/ru_r2" \
      --batch-size "${BATCH_SIZE}" --grad-accum "${GRAD_ACCUM}" \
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
  local c1="${CKPT1:-$(ls -1d "${RUNS_DIR}/ru_r1"/step_* | sort | tail -n 1)/trainer.pt}"
  local c2="${CKPT2:-$(ls -1d "${RUNS_DIR}/ru_r2"/step_* | sort | tail -n 1)/trainer.pt}"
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
  echo "[patch-runtime] Installed patched neutts wheel with language='ru'."
}

stage_voices() {
  activate_venv
  mkdir -p "${VOICES_DIR}"
  python3 - "${RELEASE_DIR}" "${DATA_DIR}/refs_dialogs.jsonl" "${VOICES_DIR}" <<'PY'
import json, sys
from pathlib import Path
from neutts import NeuTTSMini
from ru_text import normalize_ru_eval

model_dir, refs_path, out_dir = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
tts = NeuTTSMini(str(model_dir), language="ru")
for ln in refs_path.read_text(encoding="utf-8").splitlines():
    if not ln.strip():
        continue
    r = json.loads(ln)
    name = r["speaker_id"].replace("dialogs_", "")
    tts.add_voice(name, r["audio_path"], normalize_ru_eval(r["text"]))
    out_mtv = out_dir / f"{name}.mtv"
    tts.save_voice(name, str(out_mtv))
    print(f"[voices] Saved {out_mtv}")
PY
}

stage_eval() {
  activate_venv
  python3 "${SCRIPT_DIR}/eval_ru_poetry.py" \
    --model-dir "${RELEASE_DIR}" \
    --refs "${DATA_DIR}/refs_dialogs.jsonl" \
    --prompts "${SCRIPT_DIR}/benchmarks/ru_poetry_prompts.jsonl" \
    --finetune-repo "${FINETUNE_DIR}" \
    --wav-dir "${WORK_DIR}/eval_wavs" \
    --out-json "${WORK_DIR}/eval_ru_results.json"
}

stage="${1:-}"
case "${stage}" in
  setup) stage_setup ;;
  prepare) stage_prepare ;;
  audit) stage_audit ;;
  synth) stage_synth ;;
  pack) stage_pack ;;
  train-r1) stage_train_r1 ;;
  train-r2) stage_train_r2 ;;
  soup) stage_soup ;;
  patch-runtime) stage_patch_runtime ;;
  voices) stage_voices ;;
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
    stage_voices
    stage_eval
    ;;
  *)
    echo "Usage: $0 {setup|prepare|audit|synth|pack|train-r1|train-r2|soup|patch-runtime|voices|eval|all}" >&2
    exit 1
    ;;
esac
