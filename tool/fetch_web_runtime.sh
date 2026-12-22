#!/usr/bin/env bash
# Downloads sqlite3.wasm and drift_worker.js matching the versions pinned in
# pubspec.lock into web/. Safe to run repeatedly; skips download when the
# matching version marker is already present.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCKFILE="$ROOT_DIR/pubspec.lock"
WEB_DIR="$ROOT_DIR/web"
MARKER="$WEB_DIR/.drift-web-runtime.version"

locked_version() {
  local pkg="$1"
  awk -v pkg="$pkg" '
    $0 == "  " pkg ":" { in_pkg = 1; next }
    in_pkg && /^    version:/ {
      gsub(/"/, "", $2)
      print $2
      exit
    }
    in_pkg && /^  [^ ]/ { exit }
  ' "$LOCKFILE"
}

SQLITE3_VERSION="$(locked_version sqlite3)"
DRIFT_VERSION="$(locked_version drift)"

if [ -z "$SQLITE3_VERSION" ] || [ -z "$DRIFT_VERSION" ]; then
  echo "error: could not parse sqlite3/drift versions from $LOCKFILE" >&2
  exit 1
fi

EXPECTED="sqlite3=${SQLITE3_VERSION};drift=${DRIFT_VERSION}"
if [ -f "$MARKER" ] && [ "$(cat "$MARKER")" = "$EXPECTED" ] \
  && [ -s "$WEB_DIR/sqlite3.wasm" ] && [ -s "$WEB_DIR/drift_worker.js" ]; then
  echo "Web Drift runtime already up to date ($EXPECTED)."
else
  mkdir -p "$WEB_DIR"

  echo "Fetching sqlite3.wasm (${SQLITE3_VERSION})..."
  curl -fsSL \
    "https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-${SQLITE3_VERSION}/sqlite3.wasm" \
    -o "$WEB_DIR/sqlite3.wasm.tmp"
  mv "$WEB_DIR/sqlite3.wasm.tmp" "$WEB_DIR/sqlite3.wasm"

  echo "Fetching drift_worker.js (${DRIFT_VERSION})..."
  curl -fsSL \
    "https://github.com/simolus3/drift/releases/download/drift-${DRIFT_VERSION}/drift_worker.js" \
    -o "$WEB_DIR/drift_worker.js.tmp"
  mv "$WEB_DIR/drift_worker.js.tmp" "$WEB_DIR/drift_worker.js"

  printf '%s\n' "$EXPECTED" > "$MARKER"
  echo "Installed web Drift runtime ($EXPECTED)."
fi

TINYASR_COMMIT="27a9038d667b49350b529dfcadb45c210f98be75"
TINYASR_DIR="$WEB_DIR/tinyasr"
TINYASR_WASM="$TINYASR_DIR/tinyasr.wasm"
TINYASR_MARKER="$TINYASR_DIR/.tinyasr-wasm.version"
LOCAL_TINYASR_WASM="$ROOT_DIR/third_party/tinyasr/web/tinyasr.wasm"

if [ -f "$TINYASR_MARKER" ] && [ "$(cat "$TINYASR_MARKER")" = "$TINYASR_COMMIT" ] \
  && [ -s "$TINYASR_WASM" ]; then
  echo "tinyasr WASM runtime already up to date ($TINYASR_COMMIT)."
else
  mkdir -p "$TINYASR_DIR"
  if [ -s "$LOCAL_TINYASR_WASM" ]; then
    echo "Copying tinyasr.wasm from third_party/tinyasr/web/..."
    cp "$LOCAL_TINYASR_WASM" "$TINYASR_WASM.tmp"
  else
    echo "Fetching tinyasr.wasm (${TINYASR_COMMIT})..."
    curl -fsSL \
      "https://raw.githubusercontent.com/dkaraush/tinyasr/${TINYASR_COMMIT}/web/tinyasr.wasm" \
      -o "$TINYASR_WASM.tmp"
  fi
  mv "$TINYASR_WASM.tmp" "$TINYASR_WASM"
  printf '%s\n' "$TINYASR_COMMIT" > "$TINYASR_MARKER"
  echo "Installed tinyasr WASM runtime ($TINYASR_COMMIT)."
fi
