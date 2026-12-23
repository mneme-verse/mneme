#!/usr/bin/env bash
# Builds a model-free sherpa-onnx WebAssembly streaming ASR runtime into
# web/sherpa/ (or $1). Unlike upstream's demo build, this strips --preload-file
# and exports Emscripten's FS runtime method so the browser worker can load
# language-specific streaming ONNX models dynamically from Cloudflare R2.
#
# Requirements: Emscripten SDK (emsdk 4.0.23 recommended) on PATH, cmake, git.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/web/sherpa}"
SHERPA_TAG="${SHERPA_ONNX_TAG:-v2.0.4}"
BUILD_ROOT="${SHERPA_BUILD_DIR:-/tmp/sherpa-onnx-wasm-build}"

if ! command -v emcc >/dev/null 2>&1; then
  echo "error: emcc not found on PATH. Activate emsdk (4.0.23) first." >&2
  exit 1
fi

EMSCRIPTEN_ROOT="${EMSCRIPTEN:-$(dirname "$(realpath "$(command -v emcc)")")}"
TOOLCHAIN="$EMSCRIPTEN_ROOT/cmake/Modules/Platform/Emscripten.cmake"
if [ ! -f "$TOOLCHAIN" ]; then
  echo "error: Emscripten toolchain not found at $TOOLCHAIN" >&2
  exit 1
fi

mkdir -p "$BUILD_ROOT" "$OUT_DIR"
SRC_DIR="$BUILD_ROOT/sherpa-onnx"

if [ ! -d "$SRC_DIR/.git" ]; then
  git clone --depth=1 --branch "$SHERPA_TAG" \
    https://github.com/k2-fsa/sherpa-onnx.git "$SRC_DIR"
fi

# Patch wasm/asr/CMakeLists.txt so it builds without preloaded model assets
# and exposes Emscripten FS for runtime model mounting from R2 / Cache Storage.
python3 - "$SRC_DIR/wasm/asr/CMakeLists.txt" <<'PY'
import pathlib, sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()

# Allow building without pre-downloaded encoder.onnx inside assets/
text = text.replace(
    'if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/assets/encoder.onnx")',
    'if(FALSE AND NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/assets/encoder.onnx")',
)
# Drop --preload-file so no model is baked into a giant .data bundle
text = text.replace(
    'string(APPEND MY_FLAGS "--preload-file ${CMAKE_CURRENT_SOURCE_DIR}/assets@. ")',
    '# Mneme loads streaming ONNX models dynamically via FS.writeFile',
)
# Export FS runtime method + MODULARIZE=1 + WASM_BIGINT=1 so the worker can
# cleanly instantiate and drive OnlineRecognizer, OfflineRecognizer (GigaAM v4),
# and Silero VAD (VoiceActivityDetector + CircularBuffer).
extra_exports = """  SherpaOnnxAcceptWaveformOffline
  SherpaOnnxCreateOfflineRecognizer
  SherpaOnnxCreateOfflineStream
  SherpaOnnxCreateOfflineStreamWithHotwords
  SherpaOnnxCreateOnlineStreamWithHotwords
  SherpaOnnxDecodeMultipleOfflineStreams
  SherpaOnnxDecodeOfflineStream
  SherpaOnnxDestroyOfflineRecognizer
  SherpaOnnxDestroyOfflineRecognizerResult
  SherpaOnnxDestroyOfflineStream
  SherpaOnnxDestroyOfflineStreamResultJson
  SherpaOnnxGetOfflineStreamResult
  SherpaOnnxOfflineRecognizerSetConfig
  SherpaOnnxCreateCircularBuffer
  SherpaOnnxDestroyCircularBuffer
  SherpaOnnxCircularBufferPush
  SherpaOnnxCircularBufferGet
  SherpaOnnxCircularBufferFree
  SherpaOnnxCircularBufferPop
  SherpaOnnxCircularBufferSize
  SherpaOnnxCircularBufferHead
  SherpaOnnxCircularBufferReset
  SherpaOnnxCreateVoiceActivityDetector
  SherpaOnnxDestroyVoiceActivityDetector
  SherpaOnnxVoiceActivityDetectorAcceptWaveform
  SherpaOnnxVoiceActivityDetectorEmpty
  SherpaOnnxVoiceActivityDetectorDetected
  SherpaOnnxVoiceActivityDetectorPop
  SherpaOnnxVoiceActivityDetectorClear
  SherpaOnnxVoiceActivityDetectorFront
  SherpaOnnxDestroySpeechSegment
  SherpaOnnxVoiceActivityDetectorReset
  SherpaOnnxVoiceActivityDetectorFlush
  SherpaOnnxFileExists
"""
if "SherpaOnnxCreateOfflineRecognizer" not in text:
    text = text.replace(
        "  SherpaOnnxGetOfflineStreamResultAsJson\n",
        "  SherpaOnnxGetOfflineStreamResultAsJson\n" + extra_exports,
    )
if "'FS'" not in text:
    text = text.replace(
        "'HEAPF64']",
        "'HEAPF64','FS']",
    )
if "MODULARIZE=1" not in text:
    text = text.replace(
        'set(MY_FLAGS " -s FORCE_FILESYSTEM=1',
        'set(MY_FLAGS " -sWASM_BIGINT=1 -s MODULARIZE=1 -s EXPORT_NAME=createSherpaOnnxAsrModule -s FORCE_FILESYSTEM=1',
    )
# Skip installing non-existent .data file
text = text.replace(
    '    "$<TARGET_FILE_DIR:sherpa-onnx-wasm-main-asr>/sherpa-onnx-wasm-main-asr.data"\n',
    '',
)

path.write_text(text)
PY

BUILD_DIR="$BUILD_ROOT/build"
mkdir -p "$BUILD_DIR"

export SHERPA_ONNX_IS_USING_BUILD_WASM_SH=ON
cmake -S "$SRC_DIR" -B "$BUILD_DIR" \
  -DCMAKE_INSTALL_PREFIX="$BUILD_DIR/install" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
  -DSHERPA_ONNX_ENABLE_PYTHON=OFF \
  -DSHERPA_ONNX_ENABLE_TESTS=OFF \
  -DSHERPA_ONNX_ENABLE_CHECK=OFF \
  -DBUILD_SHARED_LIBS=OFF \
  -DSHERPA_ONNX_ENABLE_PORTAUDIO=OFF \
  -DSHERPA_ONNX_ENABLE_JNI=OFF \
  -DSHERPA_ONNX_ENABLE_C_API=ON \
  -DSHERPA_ONNX_ENABLE_TTS=OFF \
  -DSHERPA_ONNX_ENABLE_WEBSOCKET=OFF \
  -DSHERPA_ONNX_ENABLE_GPU=OFF \
  -DSHERPA_ONNX_ENABLE_WASM=ON \
  -DSHERPA_ONNX_ENABLE_WASM_ASR=ON \
  -DSHERPA_ONNX_ENABLE_BINARY=OFF \
  -DSHERPA_ONNX_LINK_LIBSTDCPP_STATICALLY=OFF

cmake --build "$BUILD_DIR" --target sherpa-onnx-wasm-main-asr -j "$(nproc)"

cp "$BUILD_DIR/bin/sherpa-onnx-wasm-main-asr.js" "$OUT_DIR/"
cp "$BUILD_DIR/bin/sherpa-onnx-wasm-main-asr.wasm" "$OUT_DIR/"
cp "$SRC_DIR/wasm/asr/sherpa-onnx-asr.js" "$OUT_DIR/"
cp "$SRC_DIR/wasm/vad/sherpa-onnx-vad.js" "$OUT_DIR/"
for extra in \
  "$SRC_DIR/wasm/asr/sherpa-onnx-online-stream.js" \
  "$SRC_DIR/wasm/nodejs/sherpa-onnx-online-stream.js"; do
  if [ -f "$extra" ]; then
    cp "$extra" "$OUT_DIR/"
    break
  fi
done

ls -lh "$OUT_DIR"
