# Mneme Development Guide

[![style: very good analysis](https://img.shields.io/badge/style-very_good_analysis-B22C89.svg)](https://pub.dev/packages/very_good_analysis)

This guide covers local setup, architecture, corpus tooling, builds, and testing for Mneme. For a user-facing overview of the app, see [`README.md`](README.md). For commit, PR, and license compliance rules, see [`AGENTS.md`](AGENTS.md).

## Architecture & Tech Stack

- **Framework:** Flutter (Dart `^3.13.0`, Flutter `^3.44.0`; CI runs Flutter `3.50.x`).
- **State & Persistence:** `flutter_bloc` / `bloc`, `drift` + `sqlite3`, `fsrs`, `shared_preferences`.
- **Offline Speech Recognition** (word checking, not automatic pronunciation or stress grading):
  - **Android (`arm64-v8a`) & Linux desktop:** [`transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp) via Dart FFI. Host Linux builds compile via [`hook/build.dart`](hook/build.dart), while Android `arm64` release builds compile via [`.github/actions/build-android-native/action.yml`](.github/actions/build-android-native/action.yml) with local patches in `tool/cmake/patches/`. Models and SHA-256 hashes are pinned in [`docs/model-lock.json`](docs/model-lock.json):
    - `gigaam-v4-e2e-rnnt-q8_0` — default Russian & English model with native stateful streaming
    - `nemotron-3.5-asr-streaming-0.6b-q8_0` — multilingual streaming option
    - `silero-vad-v6.2-f32` — voice activity detection
  - **Web:** `sherpa-onnx` WebAssembly (`web/sherpa/`, built with [`tool/build_sherpa_wasm.sh`](tool/build_sherpa_wasm.sh)), running GigaAM v4 + Silero VAD inside a Web Worker.
- **Cross-Script Phonetics:** `third_party/uccharan` (Rust C-API for Android/Linux and WASM for Web) for IPA-based matching across scripts (such as Latin or French passages inside Russian poems).
- **Modular Offline Library & Search:**
  - **L0:** Lightweight catalog SQLite pack (authors, titles, metadata)
  - **L1:** On-demand author/bucket poem body shards
  - **L2:** Full-text search (`FTS5`) index
  - **L3 / L4:** Shared embedding model and per-language vector indexes for semantic search

## Local Environment Setup

### 1. Git Submodules

Required for native Linux/Android speech recognition (`transcribe.cpp`) and cross-script phonetics (`uccharan`) builds:

```sh
git submodule update --init --recursive
```

### 2. Very Good CLI

Required for running tests with optimizations and matching local git hooks:

```sh
dart pub global activate very_good_cli
```

### 3. Lefthook (Git Hooks)

We use [Lefthook](https://github.com/evilmartians/lefthook) to check formatting, static analysis, and tests before commits (see [`lefthook.yml`](lefthook.yml)).

**Installation:**

```sh
# macOS
brew install lefthook

# Linux / Windows / Others
go install github.com/evilmartians/lefthook@latest
```

**Setup:**

```sh
lefthook install
```

## Running the App

This project defines 3 flavors:

- `development`
- `staging`
- `production`

Run a flavor via VS Code / Android Studio launch configurations or from the CLI:

```sh
# Development
flutter run --flavor development --target lib/main_development.dart

# Staging
flutter run --flavor staging --target lib/main_staging.dart

# Production
flutter run --flavor production --target lib/main_production.dart
```

> **Tip:** Set `MNEME_SKIP_NATIVE_HOOK=1` when running or building targets that do not need host native compilation via `hook/build.dart` (for example, Android builds that already stage `arm64-v8a` libraries in `jniLibs`, or web builds).

### Local Web Development

```sh
# 1. Fetch sqlite3.wasm and drift_worker.js matching pubspec.lock
bash tool/fetch_web_runtime.sh

# 2. (Optional) Build sherpa-onnx WASM runtime (requires emsdk 4.0.23)
bash tool/build_sherpa_wasm.sh web/sherpa

# 3. Build web release (falls back to bundled demo seed when MNEME_CORPUS_BASE_URL is omitted)
flutter build web --release -t lib/main_production.dart --base-href /main/
```

For Cloudflare Pages multi-version deployments, PR staging previews, and R2 asset hosting, see [`docs/web-cloudflare-deployment.md`](docs/web-cloudflare-deployment.md).

## Corpus & Database Pipeline

Database assets under `assets/database/` are downloaded at runtime from published corpus releases (Tags `data-v*`, kept separate from app tags `v*`).

### Production Corpus ETL (PoeTree + Wikisource)

Build SQLite corpus packs from the [PoeTree corpus](https://zenodo.org/records/17414036) (and optional Russian/English Wikisource overlays):

```sh
dart run tool/builder.dart
```

**Common Options:**

- `--clean-before` — clean specific files BEFORE processing (`poetree`, `db`, `zst`)
- `--clean-after` — clean specific files AFTER processing (`poetree`, `db`)
- `--languages=cs,en,ru` — download and build only specified languages (comma-separated)
- `--no-r2-cache` — bypass the private Cloudflare R2 archive cache
- `--warm-r2-cache` — populate the private R2 cache with missing Zenodo archives

**Examples:**

```sh
# Download only English and Russian corpora
dart run tool/builder.dart --languages=en,ru

# Clean databases and archives before rebuilding
dart run tool/builder.dart --clean-before=db,zst

# Clean up source files after processing
dart run tool/builder.dart --clean-after=poetree
```

**Note:** Initial download is ~1.6 GB for all corpora. Extracted content uses ~21 GB.

### Author Names Snapshots

`tool/builder.dart` resolves raw PoeTree author strings offline using versioned snapshots in `tool/author_names/<lang>.json` and manual corrections in `tool/author_overrides.json` (which always take precedence). To refresh snapshots from Wikidata and print a QA report:

```sh
dart run tool/resolve_authors.dart
```

Pass `--languages=ru` to refresh specific corpora, or `--draft-overrides=/tmp/author_drafts.json` to look up VIAF/Wikidata candidates for unmatched authors.

### Mock Database (Development/Testing)

For quick local testing with sample data:

```sh
dart run tool/mock_db_generator.dart
```

### Popularity, Semantic Vectors & Wikisource Extraction

- [`tool/build_popularity.py`](tool/build_popularity.py) — builds author/poem popularity snapshots from Wikimedia pageview dumps
- [`tool/build_vectors.py`](tool/build_vectors.py) — builds per-language semantic search vector indexes
- `tool/wikisource_extractor/` — Rust extractor for Russian and English Wikisource overlays via Wikimedia Enterprise
- [`.github/workflows/monthly-corpus-refresh.yaml`](.github/workflows/monthly-corpus-refresh.yaml) — automated monthly corpus, Wikisource, popularity, and vector refresh workflow

### Publishing & R2 Asset Sync

- [`tool/publish_data.dart`](tool/publish_data.dart) — publishes built corpus packs and manifests to GitHub `data-v*` releases
- [`tool/sync_r2_assets.sh`](tool/sync_r2_assets.sh) — mirrors corpus releases and `sherpa-onnx` web models to Cloudflare R2

## Testing, Coverage & Quality Checks

### Unit & Widget Tests

CI (`.github/workflows/main.yaml`) enforces **100% line coverage** across `lib/`.

```sh
very_good test --coverage --test-randomize-ordering-seed random
```

Generate and inspect the HTML coverage report with [lcov](https://github.com/linux-test-project/lcov):

```sh
genhtml coverage/lcov.info -o coverage/
open coverage/index.html
```

### Formatting & Static Analysis

```sh
dart format --output=none --set-exit-if-changed lib test
flutter analyze
```

### License Compliance

Mandatory before committing or opening a PR whenever dependencies, submodules, models, or license files change (also enforced in CI):

```sh
python3 tool/check_licenses.py
```

### Web, Tooling & Rust Tests

```sh
# Web JS bridge unit tests
node --test test/web/*.mjs

# Python unit tests (tooling & web site assembler)
python3 -m unittest discover -s test/tool -p 'test_*.py' -v
python3 -m unittest discover -s test/web -p 'test_*.py' -v

# Playwright Web E2E test (real sherpa-onnx WASM + GigaAM v4 + Silero VAD)
python3 test/e2e/web_recitation_e2e.py --build-dir build/web

# Rust Wikisource extractor checks
cargo fmt --manifest-path tool/wikisource_extractor/Cargo.toml --check
cargo clippy --manifest-path tool/wikisource_extractor/Cargo.toml --all-targets -- -D warnings
cargo test --manifest-path tool/wikisource_extractor/Cargo.toml
```

### Google Play App Bundle (`.aab`) & Verification

Release builds produce both a sideloadable `arm64-v8a` APK and a signed Google Play `.aab` bundle. Both artifacts are verified for required native libraries, ABI exclusivity, 16 KB ELF/ZIP page-size alignment (Android 15+), and AAB signing metadata via [`tool/verify_android_artifact.py`](tool/verify_android_artifact.py):

```sh
flutter build appbundle --release --flavor production -t lib/main_production.dart \
  --target-platform android-arm64 --android-project-arg=shrink=false
python3 tool/verify_android_artifact.py --require-signed \
  build/app/outputs/bundle/productionRelease/app-production-release.aab
```

In GitHub Actions, run [`.github/workflows/release.yaml`](.github/workflows/release.yaml) manually with `build_android_bundle: true` to download signed `mneme-production-arm64-bundle` artifacts (`.aab` + `.apk` + `.sha256`) for Google Play testing, or push a `v*` tag to also publish them to a GitHub Release.

Store listing copy, EN/RU metadata, and Play Console declarations live in [`docs/google-play/README.md`](docs/google-play/README.md). Generated PNG assets under `docs/google-play/assets/` are gitignored; generate the 15-file bundle locally or run [`.github/workflows/play-assets.yaml`](.github/workflows/play-assets.yaml) manually to download the `google-play-assets` CI artifact:

```sh
python3 tool/generate_play_assets.py
```

## Website (`site/`)

The official bilingual (EN / RU) landing page and Privacy Policy live in `site/` and are published to `https://mneme-verse.github.io/` (hosted in `mneme-verse/mneme-verse.github.io`). The Flutter Web app remains hosted on Cloudflare Pages (`https://mneme-07u.pages.dev`) for native `COOP`/`COEP` headers.

```sh
# Local preview
python3 -m http.server -d site 8080

# Validate HTML structure, links, fonts, screenshots, and EN/RU i18n parity
python3 -m unittest discover -s test/site -p 'test_*.py' -v

# Refresh the 8 real Classic-theme WebP screenshots from https://mneme-07u.pages.dev/main/
python3 tool/capture_site_screenshots.py
```

[`.github/workflows/site.yaml`](.github/workflows/site.yaml) runs automatically on PRs and pushes to `main` touching `site/`, `test/site/`, `tool/capture_site_screenshots.py`, or `.github/workflows/site.yaml`, and via `workflow_run` after the `web` workflow completes a production deploy on `main` (it recaptures the 8 screenshots from `${MNEME_WEB_PROD_URL}/main/`, validates `site/`, and mirrors it to `mneme-verse/mneme-verse.github.io`). It can also be run manually via `workflow_dispatch` (with `deploy` and `refresh_screenshots` boolean inputs). To enable automated pushes to `mneme-verse/mneme-verse.github.io`, add either:

- `SITE_DEPLOY_KEY` (an SSH deploy key with write access to `mneme-verse/mneme-verse.github.io`), or
- `SITE_DEPLOY_TOKEN` (a fine-grained personal access token with `contents: write` on `mneme-verse/mneme-verse.github.io`).

## Additional Docs & Conventions

- [`AGENTS.md`](AGENTS.md) — semantic commit/PR prefixes, capitalization rules, PR template, and license compliance policy
- [`docs/web-cloudflare-deployment.md`](docs/web-cloudflare-deployment.md) — Cloudflare Pages and R2 deployment setup
- [`docs/model-lock.json`](docs/model-lock.json) — pinned ASR/VAD models, SHA-256 checksums, and upstream licenses
- [`docs/compression.md`](docs/compression.md) — historical database compression notes
