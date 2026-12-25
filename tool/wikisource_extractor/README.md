# wikisource_extractor

Fast, license-compliant Rust CLI that extracts public-domain Russian poetry from
Wikimedia Enterprise HTML snapshots (`.tar.gz` of `.ndjson`) into
PoeTree-compatible JSON files for `tool/builder.dart`.

## Why Enterprise HTML snapshots?

On `ru.wikisource.org`, roughly 25% of poetry pages rely on `<pages>`
transclusions or book-specific templates rather than inline `<poem>` tags.
Enterprise HTML snapshots contain pre-rendered Parsoid HTML with all templates
and transclusions already expanded into `<div class="poem">` blocks.

- **Monthly updates (recommended):** Free accounts at
  [enterprise.wikimedia.com](https://enterprise.wikimedia.com/pricing/) include
  30 monthly snapshot downloads of `ruwikisource_namespace_0`.
- **Zero-auth archive (for testing):** The public mirror at
  `dumps.wikimedia.org/other/enterprise_html/` is frozen at `20250320`, using
  the exact same NDJSON schema.

## Build

```bash
cd tool/wikisource_extractor
cargo build --release
```

## Usage

### 1. Download a snapshot

Using a free Wikimedia Enterprise account (monthly fresh snapshots):

```bash
export WME_USERNAME="your-username"
export WME_PASSWORD="your-password"
# or: export WME_ACCESS_TOKEN="eyJ..."

cargo run --release -- download \
  --output ../../.wikisource/ruwikisource_namespace_0.tar.gz
```

Or download the zero-auth `20250320` public archive for local testing:

```bash
cargo run --release -- download --archive \
  --output ../../.wikisource/ruwikisource_namespace_0.tar.gz
```

### 2. Extract public-domain Russian poems and deduplicate against PoeTree

```bash
cargo run --release -- extract \
  --input ../../.wikisource/ruwikisource_namespace_0.tar.gz \
  --output-dir ../../.poetree/ru/wikisource \
  --poetree-ru ../../.poetree/ru.zip \
  --max-death-year 1955 \
  --max-undated-poem-year 1925 \
  --report ../../.wikisource/extract_report.json
```

Pass `--include-translations` only if you want translated works (skipped by
default because translators hold separate copyrights).

### 3. Rebuild the Russian Mneme database

```bash
cd ../..
dart run tool/builder.dart --languages=ru --clean-before=db,gz
```

Each extracted file (`ws_<page_id>.json`) includes `"source_corpus": "wikisource"`,
so `tool/builder.dart` assigns `poemKey` as `wikisource:ru:ws-<page_id>` while
keeping PoeTree rows as `poetree:ru:<id>`.

## Output & Filtering Guarantees

- Preserves stanza breaks via 1-based `stanza_id` values.
- Strips `<span class="pagenumber">`, `ws-noexport`, references, edit links,
  and duplicate `poem-title` headings during DOM traversal.
- Filters out revision hubs, disambiguations, TOCs, `/ДО` subpages,
  pre-1918 orthography (`ѣ`, `ѳ`, `ѵ`, trailing `ъ`), translations, and prose
  lines longer than 220 characters.
- Enforces the public-domain gate after indexing all author pages in the
  archive (so record order in the `.tar.gz` does not matter).
- Collapses duplicate Wikisource editions per author (preferring `ё`/high
  quality/stanzas/year) and merges alternate titles into `alt_titles`.
- Deduplicates against PoeTree `ru.zip` (or an extracted `.poetree/ru/`
  directory) via normalized text and 6-word-gram overlap.
