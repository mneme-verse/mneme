#!/usr/bin/env bash
# End-to-end Russian poetry fine-tuning, voice optimization, export & evaluation pipeline
# for bgub/pokka (Pokka 1.1 weights + Pokka 1.2 runtime) on a single RTX 4090 (24 GB VRAM).
#
# Reuses Mneme's already-prepared `/work/data/{train,val}.jsonl` (24 kHz mono FLAC + RUAccent).
#
# Usage:
#   tool/pokka_train/run_pokka.sh [stage]
#
# Stages:
#   setup            Clone bgub/pokka + bgub/pocket-tts, install pokka-tts>=1.2.0, download weights
#   encode           FP32 Mimi encode train/val into /work/pokka_shards + voice .npz bundles
#   optimize-voices  Optimize 8.4 KB Russian poetry voice presets (~5 min on RTX 4090)
#   train            Fine-tune Pokka Mini (91M, default) or Pokka (421M) on Russian poetry
#   export           Export self-contained Q8 bundle + slim Web WASM bundle with Russian voices
#   preview          Synthesize 4 quick Russian poetry + homograph listening samples on CPU
#   eval             Full 60-prompt Russian poetry benchmark with GigaAM-v4 (v4_rnnt)
#   all              Smart idempotent run of setup -> encode -> optimize-voices -> train -> export -> eval
#
# Key environment overrides:
#   VARIANT=mini            # mini (91M, default, ~162 MB Q8 / ~143 MB web) or pokka (421M)
#   PURE_PERMISSIVE=1       # 1 = exclude `dialogs` (OpenRAIL), keeping 100% PD/CC0/CC-BY-4.0 (180.7 h)
#   STEPS=6000              # Fine-tuning optimizer steps (default 6000)
#   LR=2e-5                 # Peak LR (default 2e-5 for mini, 1e-5 for pokka)
#   BATCH_SIZE=16           # Micro-batch size (default 16 for mini, 4 for pokka)
#   GRAD_ACCUM=2            # Gradient accumulation (default 2 for mini, 8 for pokka)
#   SOURCE_WEIGHTS=...      # Default: librivox_poetry=0.45,ruls=0.30,common_voice=0.25
#   EXPORT_MODE=q8          # q8 (default), q6, q4, fp16, fp32
#   JOINT_VOICE_OPT=0       # 1 = jointly optimize voice presets on both Mini 91M + Flagship 421M
#   BUILD_RUST_PATCH=0      # 1 = rebuild pokka_rs wheel with explicit \u0301 Rust frontend fix (needs cargo+maturin)
#   FORCE=0                 # 1 = force re-running completed stages

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

WORK_DIR="${WORK_DIR:-/work}"
VENV_DIR="${VENV_DIR:-${WORK_DIR}/venv}"
PYTHON="${PYTHON:-${VENV_DIR}/bin/python}"
PIP="${PIP:-${VENV_DIR}/bin/pip}"

POKKA_REPO="${POKKA_REPO:-${WORK_DIR}/pokka}"
POCKET_TTS_REPO="${POCKET_TTS_REPO:-${WORK_DIR}/pocket-tts}"
POKKA_BASE_DIR="${POKKA_BASE_DIR:-${WORK_DIR}/pokka_base}"

DATA_DIR="${DATA_DIR:-${WORK_DIR}/data}"
SHARDS_DIR="${SHARDS_DIR:-${WORK_DIR}/pokka_shards}"
VOICES_WORK_DIR="${VOICES_WORK_DIR:-${WORK_DIR}/pokka_voices}"

VARIANT="${VARIANT:-mini}"
PURE_PERMISSIVE="${PURE_PERMISSIVE:-1}"
FORCE="${FORCE:-0}"
JOINT_VOICE_OPT="${JOINT_VOICE_OPT:-0}"
BUILD_RUST_PATCH="${BUILD_RUST_PATCH:-0}"

RUN_DIR="${RUN_DIR:-${WORK_DIR}/runs/pokka_ru_${VARIANT}}"
RELEASE_DIR="${RELEASE_DIR:-${WORK_DIR}/release_pokka_ru_${VARIANT}}"
WEB_RELEASE_DIR="${WEB_RELEASE_DIR:-${WORK_DIR}/release_pokka_ru_${VARIANT}_web}"
PREVIEW_DIR="${PREVIEW_DIR:-${WORK_DIR}/pokka_preview_${VARIANT}}"
EVAL_DIR="${EVAL_DIR:-${WORK_DIR}/pokka_eval_${VARIANT}}"

EXPORT_MODE="${EXPORT_MODE:-q8}"
SOURCE_WEIGHTS="${SOURCE_WEIGHTS:-librivox_poetry=0.45,ruls=0.30,common_voice=0.25}"
VOICES_PER_GENDER="${VOICES_PER_GENDER:-2}"

if [[ "${VARIANT}" == "mini" ]]; then
  BASE_CKPT_REL="pokka-mini-pytorch/model.safetensors"
  MODEL_CFG_REL="training/configs/model_mini_12l_native_v2.yaml"
  DEFAULT_BS=16
  DEFAULT_GA=2
  DEFAULT_LR="2e-5"
  DEFAULT_MIN_LR="2e-6"
elif [[ "${VARIANT}" == "pokka" ]]; then
  BASE_CKPT_REL="pokka-pytorch/model.safetensors"
  MODEL_CFG_REL="training/configs/model_421m_v51.yaml"
  DEFAULT_BS=4
  DEFAULT_GA=8
  DEFAULT_LR="1e-5"
  DEFAULT_MIN_LR="1e-6"
else
  echo "ERROR: VARIANT must be 'mini' or 'pokka' (got '${VARIANT}')" >&2
  exit 1
fi

STEPS="${STEPS:-6000}"
BATCH_SIZE="${BATCH_SIZE:-${DEFAULT_BS}}"
GRAD_ACCUM="${GRAD_ACCUM:-${DEFAULT_GA}}"
LR="${LR:-${DEFAULT_LR}}"
MIN_LR="${MIN_LR:-${DEFAULT_MIN_LR}}"
WARMUP_STEPS="${WARMUP_STEPS:-300}"
VAL_EVERY="${VAL_EVERY:-250}"
SAVE_EVERY="${SAVE_EVERY:-1000}"

BASE_CKPT="${POKKA_BASE_DIR}/${BASE_CKPT_REL}"
VOCOS_CKPT="${POKKA_BASE_DIR}/pokka-vocos/pokka-vocos.safetensors"
MODEL_CFG="${POKKA_REPO}/${MODEL_CFG_REL}"

if [[ "${PURE_PERMISSIVE}" == "1" ]]; then
  EXCLUDE_SOURCES="${EXCLUDE_SOURCES:-dialogs}"
else
  EXCLUDE_SOURCES="${EXCLUDE_SOURCES:-}"
fi

link_pokka_native() {
  # Ensure compiled `pokka._native*.so` from the installed `pokka-tts` wheel is visible inside
  # `${POKKA_REPO}/pokka/` so `PYTHONPATH=${POKKA_REPO}` scripts (`optimize_voice.py`,
  # `export_bundle.py`, `export_web_bundle.py`) can import both `pokka.train_lib` and `pokka._native`.
  [[ -d "${POKKA_REPO}/pokka" ]] || return 0
  "${PYTHON}" - <<PY
import sysconfig
from pathlib import Path

dst_dir = Path("${POKKA_REPO}/pokka")
for plat in {sysconfig.get_path("platlib"), sysconfig.get_path("purelib")}:
    if not plat:
        continue
    src_dir = Path(plat) / "pokka"
    if not src_dir.is_dir():
        continue
    for so in src_dir.glob("_native*.so"):
        target = dst_dir / so.name
        if not target.exists():
            target.symlink_to(so)
            print(f"[setup] Linked {target} -> {so}", flush=True)
PY
}

shards_have_clips() {
  local idx="$1"
  [[ -f "${idx}" ]] || return 1
  "${PYTHON}" -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if int(d.get('num_clips',0))>0 else 1)" "${idx}" 2>/dev/null
}

stage_setup() {
  echo "=== [pokka:setup] Preparing bgub/pokka + bgub/pocket-tts + checkpoints ==="
  mkdir -p "${POKKA_BASE_DIR}"

  if [[ ! -d "${POKKA_REPO}/.git" ]]; then
    git clone --depth 1 https://github.com/bgub/pokka.git "${POKKA_REPO}"
  else
    echo "[setup] Using existing ${POKKA_REPO}"
  fi

  if [[ ! -d "${POCKET_TTS_REPO}/.git" ]]; then
    git clone --depth 1 https://github.com/bgub/pocket-tts.git "${POCKET_TTS_REPO}"
  else
    echo "[setup] Using existing ${POCKET_TTS_REPO}"
  fi

  # Apply explicit Russian \u0301 stress patch to Rust frontend source (idempotent).
  local patch_file="${SCRIPT_DIR}/patches/pokka_ru_explicit_stress.patch"
  if [[ -f "${patch_file}" ]]; then
    if git -C "${POKKA_REPO}" apply --reverse --check "${patch_file}" >/dev/null 2>&1; then
      echo "[setup] Explicit Russian stress patch already applied to ${POKKA_REPO}"
    elif git -C "${POKKA_REPO}" apply --check "${patch_file}" >/dev/null 2>&1; then
      git -C "${POKKA_REPO}" apply "${patch_file}"
      echo "[setup] Applied explicit Russian stress patch to ${POKKA_REPO}/rust/pokka-core/src/frontend.rs"
    else
      echo "[setup] WARN: Could not auto-apply ${patch_file} (upstream changed); Python frontend bypass still active."
    fi
  fi

  # Install/upgrade pokka-tts>=1.2.0 (includes prebuilt pokka_rs Rust runtime + word timestamps)
  # plus lightweight training dependencies for pocket-tts.
  "${PIP}" install -q --upgrade "pokka-tts>=1.2.0" pyyaml pydantic safetensors tokenizers

  # Install pocket-tts in editable mode without clobbering CUDA torch.
  if ! "${PYTHON}" -c "import pocket_tts, training.modules.model" >/dev/null 2>&1; then
    "${PIP}" install -q --no-deps -e "${POCKET_TTS_REPO}"
  fi

  if [[ "${BUILD_RUST_PATCH}" == "1" ]]; then
    if command -v cargo >/dev/null 2>&1 && "${PYTHON}" -c "import maturin" >/dev/null 2>&1; then
      echo "[setup] Building patched pokka_rs wheel with maturin ..."
      (cd "${POKKA_REPO}/rust/pokka-py" && "${VENV_DIR}/bin/maturin" develop --release)
    else
      echo "[setup] WARN: BUILD_RUST_PATCH=1 requested, but cargo or maturin is missing; skipping Rust rebuild."
    fi
  fi

  link_pokka_native

  # Download canonical Pokka 1.1 PyTorch weights + Pokka Vocos + built-in voices (Apache-2.0 / CC-BY-4.0).
  "${PYTHON}" - <<PY
from pathlib import Path
from huggingface_hub import snapshot_download

allow = [
    "pokka-mini-pytorch/*",
    "pokka-vocos/*",
    "voices/voices.json",
    "voices/ATTRIBUTION.md",
    "voices/presets/ru.safetensors",
    "voices/presets/ru-f.safetensors",
    "LICENSE",
    "LICENSES.md",
]
if "${VARIANT}" == "pokka" or "${JOINT_VOICE_OPT}" == "1":
    allow.append("pokka-pytorch/*")

dst = Path("${POKKA_BASE_DIR}")
print(f"[setup] Downloading bgub/pokka files ({allow}) -> {dst}", flush=True)
snapshot_download(
    repo_id="bgub/pokka",
    local_dir=str(dst),
    allow_patterns=allow,
)
print("[setup] Download complete.", flush=True)
PY
}

stage_encode() {
  echo "=== [pokka:encode] FP32 Mimi encoding train/val -> ${SHARDS_DIR} ==="
  if [[ ! -f "${BASE_CKPT}" ]]; then
    echo "ERROR: Base checkpoint missing (${BASE_CKPT}). Run 'setup' first." >&2
    exit 1
  fi
  link_pokka_native
  if [[ "${FORCE}" == "1" ]]; then
    rm -rf "${SHARDS_DIR}/train" "${SHARDS_DIR}/val"
  fi
  "${PYTHON}" "${SCRIPT_DIR}/encode_mimi_ru.py" \
    --train-manifest "${DATA_DIR}/train.jsonl" \
    --val-manifest "${DATA_DIR}/val.jsonl" \
    --out-dir "${SHARDS_DIR}" \
    --checkpoint "${BASE_CKPT}" \
    --model-config "${MODEL_CFG}" \
    --pokka-repo "${POKKA_REPO}" \
    --pocket-tts-repo "${POCKET_TTS_REPO}" \
    --exclude-sources "${EXCLUDE_SOURCES}" \
    --export-voice-clips-dir "${VOICES_WORK_DIR}/clips" \
    --voices-per-gender "${VOICES_PER_GENDER}"
}

stage_optimize_voices() {
  echo "=== [pokka:optimize-voices] Optimizing 8.4 KB Russian poetry voice presets ==="
  link_pokka_native
  local clips_dir="${VOICES_WORK_DIR}/clips"
  local presets_dir="${VOICES_WORK_DIR}/presets"
  mkdir -p "${presets_dir}"

  if [[ ! -f "${clips_dir}/voice_candidates.json" ]]; then
    echo "ERROR: Missing ${clips_dir}/voice_candidates.json. Run 'encode' first." >&2
    exit 1
  fi

  local ckpt_for_opt="${VOICE_OPT_CKPT:-}"
  if [[ -z "${ckpt_for_opt}" ]]; then
    if [[ -f "${RUN_DIR}/best/model.safetensors" ]]; then
      ckpt_for_opt="${RUN_DIR}/best/model.safetensors"
    else
      ckpt_for_opt="${BASE_CKPT}"
    fi
  fi

  local opt_args=(--checkpoint "${ckpt_for_opt}" --model-config "${MODEL_CFG}" --model-name "${VARIANT}")
  if [[ "${JOINT_VOICE_OPT}" == "1" && "${VARIANT}" == "mini" && -f "${POKKA_BASE_DIR}/pokka-pytorch/model.safetensors" ]]; then
    opt_args+=(
      --checkpoint "${POKKA_BASE_DIR}/pokka-pytorch/model.safetensors"
      --model-config "${POKKA_REPO}/training/configs/model_421m_v51.yaml"
      --model-name "pokka-421m"
    )
  fi

  local stamp_file="${presets_dir}/.optimized_ckpt"
  local ckpt_sig="${ckpt_for_opt}:$(stat -c '%Y' "${ckpt_for_opt}" 2>/dev/null || echo 0):joint=${JOINT_VOICE_OPT}"
  local prev_sig=""
  [[ -f "${stamp_file}" ]] && prev_sig="$(cat "${stamp_file}")"

  for npz in "${clips_dir}"/*.npz; do
    [[ -f "${npz}" ]] || continue
    local name
    name="$(basename "${npz}" .npz)"
    local out_st="${presets_dir}/${name}.safetensors"
    if [[ -f "${out_st}" && "${FORCE}" != "1" && "${prev_sig}" == "${ckpt_sig}" ]]; then
      echo "[optimize-voices] Reusing existing ${out_st}"
      continue
    fi
    echo "[optimize-voices] Optimizing ${name} from ${npz} against ${ckpt_for_opt} ..."
    (
      cd "${POKKA_REPO}"
      PYTHONPATH="${POCKET_TTS_REPO}:${POKKA_REPO}:${PYTHONPATH:-}" \
        "${PYTHON}" "${POKKA_REPO}/post-training/optimize_voice.py" \
        "${opt_args[@]}" \
        --clips-npz "${npz}" \
        --out "${out_st}" \
        --steps "${VOICE_OPT_STEPS:-240}" \
        --batch-size "${VOICE_OPT_BS:-8}"
    )
  done
  printf '%s' "${ckpt_sig}" > "${stamp_file}"

  # Build a Pokka-compatible voices registry merging built-in ru/ru-f + our poetry presets.
  "${PYTHON}" - <<PY
import json, shutil
from pathlib import Path

base_voices = Path("${POKKA_BASE_DIR}/voices")
presets_dir = Path("${presets_dir}")
merged_dir = Path("${VOICES_WORK_DIR}/bundle_voices")
merged_presets = merged_dir / "presets"
merged_presets.mkdir(parents=True, exist_ok=True)

reg = {"version": "pokka-ru-1", "default_by_lang": {"ru": "ru"}, "default_by_variety": {}, "voices": []}
if (base_voices / "voices.json").is_file():
    base_reg = json.loads((base_voices / "voices.json").read_text(encoding="utf-8"))
    if base_reg.get("version"):
        reg["version"] = base_reg["version"]
    for v in base_reg.get("voices", []):
        if v.get("id") in ("ru", "ru-f"):
            src = base_voices / v.get("preset_file", f"presets/{v['id']}.safetensors")
            if src.is_file():
                shutil.copy2(src, merged_presets / src.name)
                entry = dict(v)
                entry["preset_file"] = f"presets/{src.name}"
                reg["voices"].append(entry)

cands = json.loads(Path("${clips_dir}/voice_candidates.json").read_text(encoding="utf-8"))
for c in cands:
    pid = c["preset_name"]
    src = presets_dir / f"{pid}.safetensors"
    if not src.is_file():
        continue
    shutil.copy2(src, merged_presets / src.name)
    reg["voices"].append({
        "id": pid,
        "language": "ru",
        "gender": c["gender"],
        "source": f"LibriVox Public Domain ({c['speaker_id']})",
        "license": "CC0-1.0 / Public Domain",
        "preset_file": f"presets/{pid}.safetensors",
    })

(merged_dir / "voices.json").write_text(json.dumps(reg, ensure_ascii=False, indent=2), encoding="utf-8")
if (base_voices / "ATTRIBUTION.md").is_file():
    shutil.copy2(base_voices / "ATTRIBUTION.md", merged_dir / "ATTRIBUTION.md")
print(f"[optimize-voices] Bundled {len(reg['voices'])} Russian voices -> {merged_dir}", flush=True)
PY
}

stage_train() {
  echo "=== [pokka:train] Fine-tuning Pokka (${VARIANT}) -> ${RUN_DIR} ==="
  link_pokka_native
  if ! shards_have_clips "${SHARDS_DIR}/train/index.json"; then
    echo "ERROR: Missing or empty ${SHARDS_DIR}/train/index.json. Run 'encode' first." >&2
    exit 1
  fi
  local resume_flag=()
  if [[ "${FORCE}" != "1" && -f "${RUN_DIR}/latest_trainer.pt" ]]; then
    resume_flag=(--resume)
  fi
  "${PYTHON}" "${SCRIPT_DIR}/train_pokka_ru.py" \
    --variant "${VARIANT}" \
    --init-checkpoint "${BASE_CKPT}" \
    --model-config "${MODEL_CFG}" \
    --train-shards "${SHARDS_DIR}/train" \
    --val-shards "${SHARDS_DIR}/val" \
    --out-dir "${RUN_DIR}" \
    --pokka-repo "${POKKA_REPO}" \
    --pocket-tts-repo "${POCKET_TTS_REPO}" \
    --steps "${STEPS}" \
    --batch-size "${BATCH_SIZE}" \
    --grad-accum "${GRAD_ACCUM}" \
    --lr "${LR}" \
    --min-lr "${MIN_LR}" \
    --warmup-steps "${WARMUP_STEPS}" \
    --source-weights "${SOURCE_WEIGHTS}" \
    --val-every "${VAL_EVERY}" \
    --save-every "${SAVE_EVERY}" \
    "${resume_flag[@]}"
}

stage_export() {
  echo "=== [pokka:export] Exporting Q8 + Web WASM bundles -> ${RELEASE_DIR} ==="
  link_pokka_native
  local ckpt="${EXPORT_CKPT:-${RUN_DIR}/best/model.safetensors}"
  if [[ ! -f "${ckpt}" ]]; then
    echo "ERROR: Checkpoint not found at ${ckpt}. Run 'train' first (or set EXPORT_CKPT)." >&2
    exit 1
  fi

  local voices_arg=()
  if [[ -d "${VOICES_WORK_DIR}/bundle_voices" ]]; then
    voices_arg=(--voices-dir "${VOICES_WORK_DIR}/bundle_voices" --voices-scope all)
  elif [[ -d "${POKKA_BASE_DIR}/voices" ]]; then
    voices_arg=(--voices-dir "${POKKA_BASE_DIR}/voices" --voices-scope all)
  fi

  (
    cd "${POKKA_REPO}"
    PYTHONPATH="${POCKET_TTS_REPO}:${POKKA_REPO}:${PYTHONPATH:-}" \
      "${PYTHON}" "${POKKA_REPO}/post-training/export_bundle.py" \
      --checkpoint "${ckpt}" \
      --model-config "${MODEL_CFG}" \
      --vocos "${VOCOS_CKPT}" \
      --mode "${EXPORT_MODE}" \
      --vocos-mode q8 \
      --default-cfg 1.0 \
      --out-dir "${RELEASE_DIR}" \
      --verify-backend cpu \
      "${voices_arg[@]}"

    if [[ "${VARIANT}" == "mini" ]]; then
      echo "[export] Exporting slim Web WASM bundle -> ${WEB_RELEASE_DIR}"
      PYTHONPATH="${POCKET_TTS_REPO}:${POKKA_REPO}:${PYTHONPATH:-}" \
        "${PYTHON}" "${POKKA_REPO}/post-training/export_web_bundle.py" \
        "${RELEASE_DIR}" \
        "${WEB_RELEASE_DIR}" \
        --all-dicts
    fi
  )
}

stage_preview() {
  echo "=== [pokka:preview] Synthesizing quick Russian poetry preview WAVs ==="
  local bundle="${PREVIEW_BUNDLE:-${RELEASE_DIR}}"
  if [[ ! -d "${bundle}" ]]; then
    echo "[preview] ${bundle} not found; previewing upstream bgub/pokka (${VARIANT})"
    bundle="bgub/pokka"
  fi

  local voice_flags=(--voice ru --voice ru-f)
  if [[ -d "${VOICES_WORK_DIR}/presets" ]]; then
    for st in "${VOICES_WORK_DIR}/presets"/*.safetensors; do
      [[ -f "${st}" ]] || continue
      local lbl
      lbl="$(basename "${st}" .safetensors)"
      local g="male"
      [[ "${lbl}" == *"_f"* ]] && g="female"
      voice_flags+=(--voice "${lbl}:${g}:${st}")
    done
  fi

  "${PYTHON}" "${SCRIPT_DIR}/eval_pokka_ru.py" \
    --bundle-dir "${bundle}" \
    --variant "${VARIANT}" \
    --backend cpu \
    --preview \
    --wav-dir "${PREVIEW_DIR}" \
    "${voice_flags[@]}"
}

stage_eval() {
  echo "=== [pokka:eval] Running full 60-prompt Russian poetry benchmark (GigaAM-v4) ==="
  local bundle="${EVAL_BUNDLE:-${RELEASE_DIR}}"
  if [[ ! -d "${bundle}" ]]; then
    echo "ERROR: Exported bundle not found at ${bundle}. Run 'export' first." >&2
    exit 1
  fi

  local voice_flags=(--voice ru --voice ru-f)
  if [[ -d "${VOICES_WORK_DIR}/presets" ]]; then
    for st in "${VOICES_WORK_DIR}/presets"/*.safetensors; do
      [[ -f "${st}" ]] || continue
      local lbl
      lbl="$(basename "${st}" .safetensors)"
      local g="male"
      [[ "${lbl}" == *"_f"* ]] && g="female"
      voice_flags+=(--voice "${lbl}:${g}:${st}")
    done
  fi

  "${PYTHON}" "${SCRIPT_DIR}/eval_pokka_ru.py" \
    --bundle-dir "${bundle}" \
    --variant "${VARIANT}" \
    --backend cpu \
    --wav-dir "${EVAL_DIR}/wavs" \
    --report-out "${EVAL_DIR}/report.json" \
    --asr-backend "${ASR_BACKEND:-gigaam}" \
    --asr-model "${ASR_MODEL:-v4_rnnt}" \
    "${voice_flags[@]}"
}

STAGE="${1:-all}"
case "${STAGE}" in
  setup) stage_setup ;;
  encode) stage_encode ;;
  optimize-voices) stage_optimize_voices ;;
  train) stage_train ;;
  export) stage_export ;;
  preview) stage_preview ;;
  eval) stage_eval ;;
  all)
    if [[ "${FORCE}" == "1" || ! -f "${BASE_CKPT}" || ! -f "${VOCOS_CKPT}" ]]; then
      stage_setup
    else
      echo "[all] Skipping setup (base weights present in ${POKKA_BASE_DIR})"
      link_pokka_native
    fi

    if [[ "${FORCE}" == "1" ]] || ! shards_have_clips "${SHARDS_DIR}/train/index.json" || ! shards_have_clips "${SHARDS_DIR}/val/index.json"; then
      stage_encode
    else
      echo "[all] Skipping encode (Mimi shards present in ${SHARDS_DIR})"
    fi

    if [[ "${FORCE}" == "1" || ! -f "${RUN_DIR}/best/model.safetensors" ]]; then
      stage_train
    else
      echo "[all] Skipping train (${RUN_DIR}/best/model.safetensors present)"
    fi

    stage_optimize_voices
    stage_export
    stage_eval
    ;;
  *)
    echo "Usage: $0 {setup|encode|optimize-voices|train|export|preview|eval|all}" >&2
    exit 2
    ;;
esac
