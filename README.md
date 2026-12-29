# Mneme

[![License: Apache 2.0][license_badge]][license_link]

**Mneme** is an open-source poetry memorization app for **Android** and the **Web**. It combines distraction-free reading, **FSRS spaced repetition**, and **100% offline voice recitation** so you can learn poems at your own pace and practice reciting aloud with real-time feedback.

## Try & Install

- **Website:** Visit [mneme-verse.github.io](https://mneme-verse.github.io/) for an overview and the [Privacy Policy](https://mneme-verse.github.io/privacy/).
- **Web app:** Open [mneme-07u.pages.dev](https://mneme-07u.pages.dev) directly in a modern desktop or mobile browser. Reading and voice recognition work offline after downloading the language data and speech model into browser storage.
- **Android:** Prebuilt `arm64` APKs are published on [GitHub Releases](https://github.com/mneme-verse/mneme/releases) for tagged app releases (and preview APKs built from `main` are available in [GitHub Actions](https://github.com/mneme-verse/mneme/actions)).

## Features

- **Offline Voice Recitation:** Start reciting any poem aloud without picking it first — Mneme locates the poem live, highlights matched, skipped, and substituted words in real time, supports cross-script phonetic matching for foreign passages (such as French or Latin lines in Russian poetry), and lets you play back your recording. All speech recognition runs locally on your device.
- **Spaced Repetition (FSRS):** Learn poems stanza by stanza or as whole works with FSRS scheduling. Review **Due** items, drill **Mistakes**, or pace **Unlearned** stanzas with a customizable daily new-chunk limit. Practice with progressive letter hiding (tap any hidden word to peek), voice checks, or self-grading (*Again / Hard / Good / Easy*).
- **Russian & English Poetry Libraries:** Explore public-domain poetry from PoeTree and Wikisource. Start immediately with a lightweight authors-and-titles catalog while poem texts download on demand, or save an author's full works and optional offline search modules to your device.
- **Flexible Search & Custom Filters:** Search by title, author, exact quote (offline full-text search), or mood and theme (offline semantic search). Filter by study status, poem length, language, author, or offline availability, and save custom filter presets.
- **Import & Edit Your Own Poems:** Add any poem — including copyrighted or personal texts — by pasting, importing `.txt`/`.md` files, importing from a URL, or sharing from other Android apps. Edit texts anytime (with an option to revert to the original) while keeping progress on unchanged stanzas.
- **Calm, Customizable Reading:** Choose between **Modern** and bookish **Classic** themes, Light / Dark / System appearance, adjustable serif font size, English and Russian UI, and a resizable two-pane layout on larger screens.
- **Private by Design:** No accounts, no ads, no analytics. Your voice recordings, study progress, and imported poems stay on your device.

## Data Sources & Attribution

This application uses poetry data from the **[PoeTree corpus](https://versologie.cz/poetree/)** provided under **CC BY-SA 4.0**. The PoeTree project aggregates and standardizes poetry corpora from multiple sources across 11 languages.

If you use this application or its data in your research, please cite the following:

**Dataset:**
> Plecháč, P., Šeļa, A., Bermúdez Sabel, H., Bobenhausen, K., Cinková, S., Dale, I. L., Delente, É., De Sisto, M., Haider, T., Hammerich, B., Horváth, P., Kvinnsland, R., Kočnik, N., Kolár, R., Korchagin, K., Martynenko, A., Mittmann, A., Nagy, B., Navarro Colorado, B., … Sitchinava, D. (2025). PoeTree. Poetry Corpora in Czech, English, French, German, Hungarian, Italian, Norwegian, Portuguese, Russian, Slovenian, and Spanish (1.0.0) [Data set]. Zenodo. https://doi.org/10.5281/zenodo.17414036

**Article:**
> PoeTree: Poetry Treebanks in Czech, English, French, German, Hungarian, Italian, Portuguese, Russian, Slovenian and Spanish. (2025). *Research Data Journal for the Humanities and Social Sciences*, 9, 1-17. https://doi.org/10.1163/24523666-bja10044

Additional poetry entries are sourced from Wikisource under **CC BY-SA 4.0 / Public Domain** and accessed via [Wikimedia Enterprise](https://enterprise.wikimedia.com/):
- **Russian Wikisource** (`wikisource:ru:`): [Русская Викитека](https://ru.wikisource.org/)
- **English Wikisource** (`wikisource:en:`): [en.wikisource.org](https://en.wikisource.org/)

Per-poem source attribution is displayed directly in the reader UI. Mneme is an independent project and is not affiliated with or endorsed by the PoeTree team or the Wikimedia Foundation, per the [Wikimedia Trademark Policy](https://foundation.wikimedia.org/wiki/Trademark_policy).

## Contributing & Development

Looking to build Mneme from source, run the corpus pipeline, or contribute? See [`DEVELOPMENT.md`](DEVELOPMENT.md) for setup, architecture, and testing instructions, and [`AGENTS.md`](AGENTS.md) for repository conventions and license compliance rules.

## License

Mneme is licensed under the [Apache License 2.0](LICENSE).

[license_badge]: https://img.shields.io/badge/license-Apache2.0-blue.svg
[license_link]: https://opensource.org/license/apache-2-0
