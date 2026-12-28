# wikisource_extractor

Fast, license-compliant Rust CLI that extracts public-domain Russian (`ru`) and
English (`en`) poetry from Wikimedia Enterprise HTML snapshots (`.tar.gz` of
`.ndjson`) into PoeTree-compatible JSON files for `tool/builder.dart`.

## Why Enterprise HTML snapshots?

On `ru.wikisource.org` and `en.wikisource.org`, many poetry pages rely on
`<pages>` transclusions or book-specific templates rather than inline `<poem>`
tags. Enterprise HTML snapshots contain pre-rendered Parsoid HTML with all
templates and transclusions already expanded.

- **Monthly updates (recommended):** Free accounts at
  [enterprise.wikimedia.com](https://enterprise.wikimedia.com/pricing/) include
  30 monthly snapshot downloads of `ruwikisource_namespace_0` and
  `enwikisource_namespace_0`.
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

cargo run --release -- download --lang en
```

Or download the zero-auth `20250320` public archive for local testing:

```bash
cargo run --release -- download --lang ru --archive
cargo run --release -- download --lang en --archive
```

### 2. Extract public-domain poems and deduplicate against PoeTree

```bash
# Russian (backward-compatible default)
cargo run --release -- extract \
  --lang ru \
  --input ../../.wikisource/ruwikisource_namespace_0.tar.gz \
  --output-dir ../../.poetree/ru/wikisource \
  --poetree ../../.poetree/ru.zip \
  --max-death-year 1955 \
  --max-undated-poem-year 1925 \
  --report ../../.wikisource/extract_report_ru.json

# English
cargo run --release -- extract \
  --lang en \
  --input ../../.wikisource/enwikisource_namespace_0.tar.gz \
  --output-dir ../../.poetree/en/wikisource \
  --poetree ../../.poetree/en.zip \
  --max-death-year 1955 \
  --max-undated-poem-year 1925 \
  --report ../../.wikisource/extract_report_en.json
```

Pass `--poetree-ru` as an alias for `--poetree` for backwards compatibility.
Pass `--include-translations` only if you want translated works (skipped by
default because translators hold separate copyrights).

### 3. Rebuild Mneme databases

```bash
cd ../..
dart run tool/builder.dart --languages=ru,en --clean-before=db,gz
```

Each extracted file (`ws_<page_id>.json`) includes `"source_corpus": "wikisource"`,
so `tool/builder.dart` assigns `poemKey` as `wikisource:<lang>:ws-<page_id>` while
keeping PoeTree rows as `poetree:<lang>:<id>`.

## Output & Filtering Guarantees

- **Strict global public-domain gate (life+70):** keeps authors with
  `died <= 1955` (indexed from author pages, unambiguous inline dates, parent
  collection metadata, and PoeTree `<lang>.zip` author records). Authors with
  `died > 1955` are always rejected even if tagged with US-only PD templates.
  When death year is unknown offline, English also accepts explicit global
  `PD-old*` categories (excluding US-only `PD-US`/`PD-old-60-US`) or
  `year <= 1925`.
- **Stanza & formatting fidelity:** preserves stanza breaks via 1-based
  `stanza_id`, strips page numbers, `ws-noexport`, references, headers, and
  duplicate titles, and preserves `wst-gap` indentation.
- **English subpages & ProofreadPage fallback:** resolves subpage section
  titles, inherits poetry-collection status/year/PD-old from parent book pages,
  and falls back to `wst-block-center` / `prp-pages-output` only when strict
  `<br>`-ratio and line-length verse checks pass.
- **Language & genre filtering:** excludes revision/version hubs,
  disambiguations, TOCs, translations, and (for English) plays/drama and
  Old/Middle English (`þ`, `ð`, `ȝ`, `ƿ`).
- **Orthography:** rejects Russian pre-1918 orthography (`ѣ`, `ѳ`, `ѵ`, trailing
  `ъ`). For English, prefers modern editions over long-s (`ſ`) during edition
  collapsing and drops any surviving standalone long-s edition.
- **Deduplication:** collapses duplicate Wikisource editions per author
  (merging alternate titles into `alt_titles`) and deduplicates against PoeTree
  via normalized text and 6-word-gram overlap.
- **Lifespan-bounded years:** separates the copyright-gate year (`pd_year`,
  which may come from `ws-published` or a parent collection/anthology) from
  the emitted `year_created`. Output years prioritize creation-date fields
  (`ws-created`, `| ДАТАСОЗДАНИЯ =`) over publication fields, never inherit
  dates across differing or anonymous authors (anthologies/periodicals), drop
  dates outside a known author's lifespan (`< born + 5` or `> died`, ignoring
  inverted corrupted ranges and anonymous authors), and preserve the earliest
  valid year across collapsed editions.
