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
SYNC_MODELS=0

while [ $# -gt 0 ]; do
  case "$1" in
    --corpora)
      SYNC_CORPORA="${2:?missing data release tag}"
      shift 2
      ;;
    --sherpa-models)
      SYNC_MODELS=1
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

r2_put() {
  local key="$1"
  local file="$2"
  local content_type="$3"
  local cache_control="${4:-public, max-age=31536000, immutable}"
  npx --yes wrangler@4 r2 object put \
    "${CLOUDFLARE_R2_BUCKET}/${key}" \
    --remote \
    --file "$file" \
    --content-type "$content_type" \
    --cache-control "$cache_control"
}

if [ -n "$SYNC_CORPORA" ]; then
  echo "Downloading corpus packs from release ${SYNC_CORPORA}..."
  mkdir -p "$WORK_DIR/corpora"
  gh release download "$SYNC_CORPORA" \
    --pattern 'manifest.json' \
    --pattern '*.db.gz' \
    --dir "$WORK_DIR/corpora" \
    --clobber

  for pack in "$WORK_DIR/corpora/"*.db.gz; do
    [ -f "$pack" ] || continue
    name="$(basename "$pack")"
    echo "Uploading ${SYNC_CORPORA}/${name} to R2..."
    r2_put "${SYNC_CORPORA}/${name}" "$pack" "application/gzip"
  done

  if [ -f "$WORK_DIR/corpora/manifest.json" ]; then
    echo "Uploading ${SYNC_CORPORA}/manifest.json to R2..."
    r2_put "${SYNC_CORPORA}/manifest.json" \
      "$WORK_DIR/corpora/manifest.json" \
      "application/json" \
      "public, max-age=300"
  fi
fi

if [ "$SYNC_MODELS" -eq 1 ]; then
  declare -A MODELS=(
    ["sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28"]="encoder.int8.onnx decoder.onnx joiner.onnx tokens.txt"
    ["sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06"]="encoder.onnx decoder.onnx joiner.onnx tokens.txt"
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
  done

  echo "Fetching silero_vad.onnx..."
  curl -fsSL \
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx" \
    -o "$WORK_DIR/silero_vad.onnx"
  echo "Uploading sherpa-models/silero_vad.onnx to R2..."
  r2_put "sherpa-models/silero_vad.onnx" \
    "$WORK_DIR/silero_vad.onnx" \
    "application/octet-stream"
fi

echo "R2 sync complete."
