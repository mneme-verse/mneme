# Google Play Submission Package & Console Cheat Sheet

Everything needed to publish **Mneme** (`io.github.mneme_verse.mneme`) on Google Play lives in this directory.

## 1. App Identity & URLs

| Field | Value |
| --- | --- |
| Package name (`applicationId`) | `io.github.mneme_verse.mneme` |
| Default language | `en-US` (plus `ru-RU` translation) |
| App or game | **App** |
| Free or paid | **Free** |
| Category | **Education** (or **Books & Reference**) |
| Suggested tags | Poetry, Memorization, Flashcards, Reading, Literature |
| Website | `https://mneme-verse.github.io/` |
| Privacy Policy URL | `https://mneme-verse.github.io/privacy/` |
| Support / Developer Email | `mneme-verse@proton.me` |
| License | Apache-2.0 (`https://github.com/mneme-verse/mneme`) |

## 2. Store Listing Texts & Assets

Texts follow Google Play UTF-8 character limits (validated by `test/tool/test_play_assets.py`):

- [`listings/en-US/`](listings/en-US/) — `title.txt` (≤ 30), `short_description.txt` (≤ 80), `full_description.txt` (≤ 4000), `release_notes.txt` (≤ 500)
- [`listings/ru-RU/`](listings/ru-RU/) — same 4 files in Russian

Visual assets are **gitignored** under `docs/google-play/assets/` so large binary PNGs stay out of git history. Generate the full upload-ready bundle (all PNG, RGB, zero alpha on feature graphics & screenshots) on demand:

- **One-click in GitHub Actions:** run [`.github/workflows/play-assets.yaml`](../../.github/workflows/play-assets.yaml) manually (`workflow_dispatch`) and download the **`google-play-assets`** artifact.
- **Locally:** `python3 tool/generate_play_assets.py` (or pass `--only-feature` to regenerate only the two feature graphics).

`web/icons/Icon-512.png` is the canonical `512×512` store icon (copied automatically to `assets/icon-512.png` on a full run).

| Asset | Path (when generated) | Dimensions |
| --- | --- | --- |
| App icon (shared) | [`../../web/icons/Icon-512.png`](../../web/icons/Icon-512.png) → `assets/icon-512.png` | `512×512` PNG |
| Feature graphic (EN) | `assets/en-US/feature-graphic.png` | `1024×500` RGB PNG |
| Feature graphic (RU) | `assets/ru-RU/feature-graphic.png` | `1024×500` RGB PNG |
| Phone screenshots (EN, 4) | `assets/en-US/phone-01-reader.png` … `phone-04-dark.png` | `1080×1920` RGB PNG |
| Phone screenshots (RU, 4) | `assets/ru-RU/phone-01-reader.png` … `phone-04-dark.png` | `1080×1920` RGB PNG |
| Tablet screenshots (EN, 2) | `assets/en-US/tablet-01-light.png`, `tablet-02-dark.png` | `1920×1200` RGB PNG |
| Tablet screenshots (RU, 2) | `assets/ru-RU/tablet-01-light.png`, `tablet-02-dark.png` | `1920×1200` RGB PNG |

## 3. App Content Declarations (Play Console → Policy → App content)

### Privacy Policy
- URL: `https://mneme-verse.github.io/privacy/`

### App Access
- **All functionality is available without special access** (no account, login, paywall, or region lock).

### Ads
- **No, my app does not contain ads.**

### Target Audience & Content
- **Recommended age groups:** **13–15, 16–17, 18 and over** (avoids Google Play Families Policy requirements while fitting classic literature; classic poetry occasionally contains mature literary themes).
- **Appeal to children unintentionally?** **No.**

### Content Rating (IARC Questionnaire)
- Category: **Reference, News, or Educational** (or Utility / Other).
- Violence, sexuality, profanity, drugs/alcohol, gambling, user-generated sharing: **No** (classic public-domain poetry library; users can import local private text files but cannot publish or share them with other users in-app).
- Shares user location, enables purchases, unrestricted web browsing: **No**.

### Data Safety
- **Does your app collect or share any of the required user data types?** **No.**
  - All study progress (`study.db`), preferences, downloaded corpora, and user-imported texts remain stored locally on the device (standard OS Android Auto Backup applies and can be disabled in Android settings).
  - All speech recognition runs 100% locally via `transcribe.cpp`; microphone audio is never transmitted to any server.
  - No accounts, analytics SDKs, crash-reporting SDKs, or ad SDKs are included.
  - Public poetry corpora and speech models are fetched directly from Cloudflare R2 / GitHub Releases / Hugging Face only when initiated by the user (standard HTTP transport metadata only).
  - "Import from URL" fetches only the explicit webpage requested by the user.

### Financial Features / Health / Government / News
- Mark **None / No** for each.

## 4. Foreground Service Permissions Declarations

Because `AndroidManifest.xml` declares `FOREGROUND_SERVICE_MICROPHONE` and `FOREGROUND_SERVICE_DATA_SYNC`, Play Console requires written justification and a short demo video link (an unlisted YouTube video works well) for each permission.

### `FOREGROUND_SERVICE_MICROPHONE`
- **Use case:** Audio recording / live voice recitation checking.
- **Copy-paste description (English):**
  > Mneme lets users practice reciting poetry aloud with 100% offline, on-device speech recognition. When a user explicitly taps the Recite / microphone button, a foreground microphone service (`RecitationForegroundService`) keeps the live audio stream and optional local playback recording active if the screen dims or locks during a longer poem. The user sees a persistent notification with an action to stop at any time. No audio is ever uploaded or sent to any server; everything is processed locally via `transcribe.cpp`.

### `FOREGROUND_SERVICE_DATA_SYNC`
- **Use case:** User-initiated large file downloads (offline data transfer).
- **Copy-paste description (English):**
  > Mneme allows users to download optional offline speech recognition models (~200–250 MB) and modular public-domain poetry corpora/search indexes from public hosts so the app works completely offline. When a user triggers a download, `DownloadForegroundService` runs with a visible progress notification so the multi-megabyte transfer completes reliably if the user switches apps or locks the screen, and can be canceled at any time from the notification or in-app Downloads panel.

### Short Demo Video Checklist (for Play Console review)
Record a 30–60s screen capture showing:
1. Opening Mneme → selecting a poem → tapping **Recite** (microphone permission prompt + persistent notification visible while screen locks/switches briefly, then stopping cleanly).
2. Starting a corpus or model download → persistent progress notification visible while switching to Home screen and back.

## 5. Building & Uploading the Signed `.aab`

1. In GitHub Actions, run [`.github/workflows/release.yaml`](../../.github/workflows/release.yaml) manually (`workflow_dispatch`) with **`build_android_bundle: true`** (or push a `v*` tag to also publish a GitHub Release).
2. Download the **`mneme-production-arm64-bundle`** workflow artifact containing:
   - `mneme-*-production-arm64.aab` (verified signed, `arm64-v8a` only, 16 KB ELF aligned)
   - `mneme-*-production-arm64.apk` (verified sideload APK, 16 KB ELF & ZIP aligned)
   - `.sha256` checksum files
3. In Google Play Console:
   - Enable **Play App Signing** (your existing repository keystore acts as the **upload key** — keep it backed up securely; never regenerate it).
   - **Internal testing track** (fast private link, up to 100 testers, no 14-day wait): upload `.aab`, add testers' Google accounts, copy the opt-in link.
   - **Closed testing track** (mandatory for new personal Play accounts targeting public Production): recruit at least **12 opted-in testers** for **14 consecutive days**, then apply for Production access.
   - Note: `versionCode` is computed from `git rev-list --count HEAD`, so every newer commit on `main` automatically yields a strictly higher `versionCode` accepted by Play Console.
