#!/usr/bin/env bash
# Syncs Mneme corpus packs (from a GitHub data release) and/or sherpa-onnx
# streaming ASR models to a Cloudflare R2 bucket with CORS-friendly headers.
#
# Required env:
#   CLOUDFLARE_API_TOKEN
#   CLOUDFLARE_ACCOUNT_ID
#   CLOUDFLARE_R2_BUCKET (e.g. mneme-assets)
#
# Usage:
#   tool/sync_r2_assets.sh --corpora data-v1.0+2
#   tool/sync_r2_assets.sh --sherpa-models
#   tool/sync_r2_assets.sh --corpora data-v1.0+2 --sherpa-models
set -euo pipefail

: "${CLOUDFLARE_R2_BUCKET:?CLOUDFLARE_R2_BUCKET must be set}"

SYNC_CORPORA=""
FROM_DIR=""
SYNC_MODELS=0
UPDATE_LATEST=1

while [ $# -gt 0 ]; do
  case "$1" in
    --corpora)
      SYNC_CORPORA="${2:?missing data release tag}"
      shift 2
      ;;
    --from-dir)
      FROM_DIR="${2:?missing local directory path}"
      shift 2
      ;;
    --sherpa-models)
      SYNC_MODELS=1
      shift
      ;;
    --no-latest)
      UPDATE_LATEST=0
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

r2_put() {
  local key="$1"
  local file="$2"
  local content_type="$3"
  local cache_control="${4:-public, max-age=31536000, immutable}"
  if [ -n "${CLOUDFLARE_API_TOKEN:-}" ] && [ -n "${CLOUDFLARE_ACCOUNT_ID:-}" ]; then
    local url="https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/r2/buckets/${CLOUDFLARE_R2_BUCKET}/objects/${key}"
    curl -fsS --retry 3 --retry-delay 2 --retry-all-errors -X PUT \
      -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
      -H "Content-Type: ${content_type}" \
      -H "Cache-Control: ${cache_control}" \
      --upload-file "$file" \
      "$url" > /dev/null
  else
    npx --yes wrangler@4 r2 object put \
      "${CLOUDFLARE_R2_BUCKET}/${key}" \
      --remote \
      --file "$file" \
      --content-type "$content_type" \
      --cache-control "$cache_control"
  fi
}

if [ -n "$SYNC_CORPORA" ]; then
  if [ -n "$FROM_DIR" ]; then
    echo "Using local corpus packs from ${FROM_DIR} for ${SYNC_CORPORA}..."
    CORPORA_DIR="$FROM_DIR"
  else
    echo "Downloading corpus packs from release ${SYNC_CORPORA}..."
    CORPORA_DIR="$WORK_DIR/corpora"
    mkdir -p "$CORPORA_DIR"
    gh release download "$SYNC_CORPORA" \
      --pattern 'manifest.json' \
      --pattern '*.db.zst' \
      --pattern '*.db.gz' \
      --pattern '*.bin.gz' \
      --dir "$CORPORA_DIR" \
      --clobber
  fi

  CONCURRENCY="${R2_SYNC_CONCURRENCY:-12}"
  pids=()
  names=()
  failed=0

  wait_for_slot() {
    while [ "${#pids[@]}" -ge "$CONCURRENCY" ]; do
      if ! wait "${pids[0]}"; then
        echo "error: failed to upload ${names[0]}" >&2
        failed=1
      fi
      pids=("${pids[@]:1}")
      names=("${names[@]:1}")
    done
  }

  for pack in "$CORPORA_DIR/"*.db.zst "$CORPORA_DIR/"*.db.gz "$CORPORA_DIR/"*.bin.gz; do
    [ -f "$pack" ] || continue
    name="$(basename "$pack")"
    content_type="application/gzip"
    case "$name" in
      *.zst) content_type="application/zstd" ;;
    esac
    wait_for_slot
    echo "Uploading ${SYNC_CORPORA}/${name} to R2..."
    r2_put "${SYNC_CORPORA}/${name}" "$pack" "$content_type" &
    pids+=("$!")
    names+=("$name")
  done

  for i in "${!pids[@]}"; do
    if ! wait "${pids[$i]}"; then
      echo "error: failed to upload ${names[$i]}" >&2
      failed=1
    fi
  done

  if [ "$failed" -ne 0 ]; then
    echo "error: one or more R2 uploads failed; aborting manifest upload." >&2
    exit 1
  fi

  if [ -f "$CORPORA_DIR/manifest.json" ]; then
    echo "Uploading ${SYNC_CORPORA}/manifest.json to R2..."
    r2_put "${SYNC_CORPORA}/manifest.json" \
      "$CORPORA_DIR/manifest.json" \
      "application/json" \
      "public, max-age=300"

    if [ "$UPDATE_LATEST" -eq 1 ]; then
      existing_latest="$WORK_DIR/existing_latest.json"
      if [ -n "${CLOUDFLARE_API_TOKEN:-}" ] && [ -n "${CLOUDFLARE_ACCOUNT_ID:-}" ]; then
        curl -fsS \
          -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
          "https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/r2/buckets/${CLOUDFLARE_R2_BUCKET}/objects/latest.json" \
          -o "$existing_latest" || rm -f "$existing_latest"
      fi
      python3 "${ROOT_DIR}/tool/update_latest_manifest.py" \
        --tag "$SYNC_CORPORA" \
        --manifest "$CORPORA_DIR/manifest.json" \
        --existing "$existing_latest" \
        --output "$WORK_DIR/latest.json"
      echo "Uploading latest.json (${SYNC_CORPORA}) to R2..."
      r2_put "latest.json" \
        "$WORK_DIR/latest.json" \
        "application/json" \
        "public, max-age=300"
    fi
  fi
fi

if [ "$SYNC_MODELS" -eq 1 ]; then
  declare -A MODELS=(
    ["sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28"]="encoder.int8.onnx decoder.onnx joiner.onnx tokens.txt"
  )
  declare -A MODEL_LICENSES=(
    ["sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28"]="${ROOT_DIR}/docs/licenses/MIT.txt"
  )

  for model_id in "${!MODELS[@]}"; do
    echo "Fetching ${model_id}..."
    archive="$WORK_DIR/${model_id}.tar.bz2"
    curl -fsSL \
      "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/${model_id}.tar.bz2" \
      -o "$archive"
    tar -xjf "$archive" -C "$WORK_DIR"

    for fname in ${MODELS[$model_id]}; do
      src="$WORK_DIR/${model_id}/${fname}"
      if [ ! -f "$src" ]; then
        echo "error: expected ${fname} inside ${model_id}" >&2
        exit 1
      fi
      ctype="application/octet-stream"
      if [[ "$fname" == *.txt ]]; then
        ctype="text/plain; charset=utf-8"
      fi
      echo "Uploading sherpa-models/${model_id}/${fname} to R2..."
      r2_put "sherpa-models/${model_id}/${fname}" "$src" "$ctype"
    done

    license_file="${MODEL_LICENSES[$model_id]:-}"
    if [ -n "$license_file" ]; then
      if [ ! -f "$license_file" ]; then
        echo "error: missing license file ${license_file} for ${model_id}" >&2
        exit 1
      fi
      echo "Uploading sherpa-models/${model_id}/LICENSE to R2..."
      r2_put "sherpa-models/${model_id}/LICENSE" "$license_file" "text/plain; charset=utf-8"
    fi
  done

  echo "Fetching silero_vad.onnx..."
  curl -fsSL \
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx" \
    -o "$WORK_DIR/silero_vad.onnx"
  echo "Uploading sherpa-models/silero_vad.onnx to R2..."
  r2_put "sherpa-models/silero_vad.onnx" \
    "$WORK_DIR/silero_vad.onnx" \
    "application/octet-stream"

  silero_license="${ROOT_DIR}/docs/licenses/Silero-VAD-MIT.txt"
  if [ ! -f "$silero_license" ]; then
    echo "error: missing license file ${silero_license} for silero_vad.onnx" >&2
    exit 1
  fi
  echo "Uploading sherpa-models/silero_vad.LICENSE to R2..."
  r2_put "sherpa-models/silero_vad.LICENSE" \
    "$silero_license" \
    "text/plain; charset=utf-8"
fi

echo "R2 sync complete."
