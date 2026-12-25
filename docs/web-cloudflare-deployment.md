# Web Deployment on Cloudflare Pages & R2

Mneme Web compiles with Flutter Web and deploys to **Cloudflare Pages** (free tier), with full poem corpora and `sherpa-onnx` WASM streaming ASR models served from **Cloudflare R2** (10 GB free storage, zero egress fees). When R2 is not configured, the web app automatically falls back to the bundled demo seed corpus.

## Site Layout & Version Switcher

Every production deployment publishes a single Cloudflare Pages site containing:

- `/` — redirects to `/latest/` (or `/main/` before the first web-enabled release tag)
- `/latest/` — redirects to the newest web-enabled `v*` release
- `/vX.Y.Z/` — each release tag built with `--base-href /vX.Y.Z/`
- `/main/` — latest `main` branch built with `--base-href /main/`
- `/versions.json`, `/switcher.js`, `/switcher.css` — floating version selector injected into every build
- `/_headers` — sets `Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: credentialless` required for `sqlite3.wasm` OPFS and `sherpa-onnx` WASM workers

Every pull request to `main` is assembled together with other open same-repo PR previews onto the shared Cloudflare Pages **`staging`** branch (`https://staging.<project>.pages.dev/pr-<number>/`, with `/versions.json` and a PR switcher). Because all PR previews share one origin, browsers reuse `Cache Storage`, `OPFS`/`IndexedDB`, and `localStorage` (downloaded corpora and ASR models) across PRs while staying isolated from production (`https://<project>.pages.dev`). The workflow posts/updates a PR comment with the preview URL.

## One-Time Cloudflare Setup

1. **Create a Cloudflare Pages project** (Direct Upload, e.g. `mneme`).
2. **Create a Cloudflare R2 bucket** (e.g. `mneme-assets`) and enable a public domain or `r2.dev` URL.
3. **Configure CORS on the R2 bucket** so browsers can fetch corpus packs and `sherpa-onnx` models:
   ```json
   [
     {
       "AllowedOrigins": ["https://*.pages.dev", "http://localhost:*"],
       "AllowedMethods": ["GET", "HEAD"],
       "AllowedHeaders": ["*"],
       "ExposeHeaders": ["Content-Length", "Content-Range", "ETag"],
       "MaxAgeSeconds": 86400
     }
   ]
   ```
4. **Create a Cloudflare API token** with:
   - `Account` -> `Cloudflare Pages` -> `Edit`
   - `Account` -> `Workers R2 Storage` -> `Edit`
5. **Add GitHub Repository Secrets** (`Settings -> Secrets and variables -> Actions -> Secrets`):
   - `CLOUDFLARE_API_TOKEN`
   - `CLOUDFLARE_ACCOUNT_ID`
6. **Add GitHub Repository Variables** (`Settings -> Secrets and variables -> Actions -> Variables`):
   - `CLOUDFLARE_PAGES_PROJECT` (default: `mneme`)
   - `CLOUDFLARE_R2_BUCKET` (e.g. `mneme-assets`)
   - `MNEME_CORPUS_BASE_URL` (e.g. `https://<r2-public-host>/`; resolves the active `data-v*` release tag automatically)
   - `MNEME_SHERPA_MODELS_BASE_URL` (e.g. `https://<r2-public-host>/sherpa-models/`)
   - `MNEME_WEB_PROD_URL` (e.g. `https://mneme.pages.dev`)
7. **Populate R2 once** via `Actions -> web -> Run workflow`:
   - Set `sync_r2_corpora` to the active release tag (e.g. `data-v1.0+5`)
   - Check `sync_r2_sherpa_models`

## Local Web Development

```sh
# 1. Fetch sqlite3.wasm and drift_worker.js matching pubspec.lock
bash tool/fetch_web_runtime.sh

# 2. (Optional) Build sherpa-onnx WASM runtime (requires emsdk 4.0.23)
bash tool/build_sherpa_wasm.sh web/sherpa

# 3. Run or build (demo mode when MNEME_CORPUS_BASE_URL is omitted)
flutter build web --release -t lib/main_production.dart --base-href /main/
```

## Private R2 Cache for PoeTree Corpus Builds

Raw PoeTree ZIP archives from Zenodo (`poetree/17414036/<lang>.zip`, ~1.6 GB across 8 languages; individual files up to ~513 MB) can be cached in a **separate private R2 bucket** (public `r2.dev` access disabled, no CORS) to avoid slow or flaky Zenodo downloads in CI.

- **GitHub Repository Variable:** `CLOUDFLARE_R2_CACHE_BUCKET` (e.g. `mneme-cache`)
- **Secrets (reused):** `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`
- **Automatic read/write-through:** `tool/builder.dart` (and the `corpus-data` job in `.github/workflows/release.yaml`) checks the private R2 bucket before hitting Zenodo and uploads newly downloaded archives via R2's S3-compatible API using short-lived temporary credentials (`AWS4-HMAC-SHA256`, `UNSIGNED-PAYLOAD`). Pass `--no-r2-cache` to bypass it or `--r2-cache-bucket=<name>` to override the bucket name.
- **Manual warm-up:** run `Actions -> release -> Run workflow` with `warm_poetree_cache` enabled, or run locally:
  ```sh
  CLOUDFLARE_ACCOUNT_ID=<account-id> CLOUDFLARE_R2_CACHE_BUCKET=mneme-cache \
    dart run tool/builder.dart --warm-r2-cache --clean-after=poetree
  ```
