/// Upstream corpus source for a poem identified by its stable `poemKey`.
enum PoemSourceKind {
  /// PoeTree poetry corpus (`poetree:<lang>:<id>`).
  poeTree,

  /// Russian Wikisource (`wikisource:ru:...`).
  russianWikisource,

  /// English Wikisource (`wikisource:en:...`).
  englishWikisource,
}

/// Attribution details derived from a poem's stable `poemKey`.
class PoemSourceAttribution {
  /// Creates attribution details for [kind] with an optional [sourceUrl].
  const PoemSourceAttribution({required this.kind, this.sourceUrl});

  /// Corpus source that supplied the poem text.
  final PoemSourceKind kind;

  /// Optional canonical source URL (e.g. a Wikisource page permalink).
  final String? sourceUrl;
}

/// Canonical DOI URL for the PoeTree 1.0.0 corpus release on Zenodo.
const String poeTreeDatasetUrl = 'https://doi.org/10.5281/zenodo.17414036';

final RegExp _wikisourcePageIdPattern = RegExp(
  r'^wikisource:(ru|en):ws-(\d+)$',
);

/// Derives per-poem source attribution from [poemKey].
///
/// Returns `null` for user-imported works (`user:...`) and unrecognized keys.
PoemSourceAttribution? poemAttributionFromKey(String poemKey) {
  if (poemKey.startsWith('poetree:')) {
    return const PoemSourceAttribution(
      kind: PoemSourceKind.poeTree,
      sourceUrl: poeTreeDatasetUrl,
    );
  }
  final kind = switch (poemKey) {
    final k when k.startsWith('wikisource:ru:') =>
      PoemSourceKind.russianWikisource,
    final k when k.startsWith('wikisource:en:') =>
      PoemSourceKind.englishWikisource,
    _ => null,
  };
  if (kind != null) {
    final match = _wikisourcePageIdPattern.firstMatch(poemKey);
    final lang = match?.group(1);
    final pageId = match?.group(2);
    return PoemSourceAttribution(
      kind: kind,
      sourceUrl: lang == null || pageId == null
          ? null
          : 'https://$lang.wikisource.org/?curid=$pageId',
    );
  }
  return null;
}
