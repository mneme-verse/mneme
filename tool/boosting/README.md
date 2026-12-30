# Boosting Calibration Toolchain

Reproducible, offline calibration pipeline for Mneme's ASR phrase boosting
across **Native GigaAM-v4** (offline + streaming beam search with adaptive
gating) and **Web `sherpa-onnx`** (`modified_beam_search` + hotword `:score`
weights).

No WAV files, `.enc` caches, or Python virtual environments are committed to
git (`tool/boosting/work/` and `tool/boosting/.venv/` are gitignored).

## Quickstart

```bash
# 1. Install dev-only Python dependencies (requires ffmpeg on PATH)
python3 -m venv tool/boosting/.venv
tool/boosting/.venv/bin/pip install -r tool/boosting/requirements.txt

# 2. Build the large multi-layer RU/EN corpus (500+ clips/lang)
tool/boosting/.venv/bin/python tool/boosting/build_corpus.py \
  --languages ru,en \
  --clips-per-lang 520 \
  --out-dir tool/boosting/work/corpus

# 3. Build native encoder-cache evaluator (does not affect app/APK builds)
cmake -S tool/cmake -B /tmp/mneme-bench-eval \
  -DTRANSCRIBE_SOURCE_DIR="$PWD/third_party/transcribe.cpp" \
  -DCMAKE_BUILD_TYPE=Release \
  -DTRANSCRIBE_BUILD_SHARED=OFF \
  -DTRANSCRIBE_BUILD_TESTS=OFF \
  -DMNEME_BUILD_BENCH_TOOLS=ON \
  -G Ninja
cmake --build /tmp/mneme-bench-eval --target mneme_gigaam_eval -j 4

# 4. Run full optimization (baselines, gating ablations, Optuna sweep, Web sweep, held-out test)
tool/boosting/.venv/bin/python tool/boosting/optimize.py \
  --corpus-dir tool/boosting/work/corpus \
  --model /tmp/mneme-bench-cache/models/gigaam-v4-e2e-rnnt-Q8_0.gguf \
  --eval-bin /tmp/mneme-bench-eval/mneme_gigaam_eval \
  --lib /tmp/mneme-bench-build/transcribe/src/libtranscribe.so \
  --work-dir tool/boosting/work/results \
  --n-trials 80 \
  --threads 4 \
  --run-web-sherpa
```

## Optional Private R2 Cache

Uses `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, and
`CLOUDFLARE_R2_CACHE_BUCKET` (prefix `boosting-bench/v1/`):

```bash
tool/boosting/.venv/bin/python tool/boosting/r2_dataset_cache.py upload --corpus-dir tool/boosting/work/corpus
tool/boosting/.venv/bin/python tool/boosting/r2_dataset_cache.py download --corpus-dir tool/boosting/work/corpus
```

## Extending to Future Languages (e.g. FR)

Add an entry to `LANG_CONFIG` in `build_corpus.py`, register a Layer 1 human
dataset collector, and add short/1-char prepositions to `perturbations.py`.

## Licensing Note

All Python benchmark/TTS dependencies live strictly in this offline dev tool
(`tool/boosting/requirements.txt`) and are never linked into or shipped with
Mneme mobile/web builds.
