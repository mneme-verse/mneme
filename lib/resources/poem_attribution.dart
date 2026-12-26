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
  /// Creates attribution details for [kind] with optional [sourceUrl] and
  /// direct [poemUrl].
  const PoemSourceAttribution({
    required this.kind,
    this.sourceUrl,
    this.poemUrl,
  });

  /// Corpus source that supplied the poem text.
  final PoemSourceKind kind;

  /// Optional canonical source URL (e.g. a Wikisource page permalink or the
  /// PoeTree Zenodo dataset DOI).
  final String? sourceUrl;

  /// Optional direct permalink to the poem page (e.g. PoeTree browser URL).
  final String? poemUrl;
}

/// Canonical DOI URL for the PoeTree 1.0.0 corpus release on Zenodo.
const String poeTreeDatasetUrl = 'https://doi.org/10.5281/zenodo.17414036';

final RegExp _poeTreeKeyPattern = RegExp(r'^poetree:([a-z]{2,5}):(.+)$');
final RegExp _digitsOnlyPattern = RegExp(r'^\d+$');
final RegExp _wikisourcePageIdPattern = RegExp(
  r'^wikisource:(ru|en):ws-(\d+)$',
);

/// Derives per-poem source attribution from [poemKey] and optional numeric
/// [poetreeId].
///
/// Returns `null` for user-imported works (`user:...`) and unrecognized keys.
PoemSourceAttribution? poemAttributionFromKey(
  String poemKey, {
  int? poetreeId,
}) {
  if (poemKey.startsWith('poetree:')) {
    final match = _poeTreeKeyPattern.firstMatch(poemKey);
    final lang = match?.group(1);
    final rawId = match?.group(2);
    final numericId = (poetreeId != null && poetreeId > 0)
        ? '$poetreeId'
        : (rawId != null && _digitsOnlyPattern.hasMatch(rawId) ? rawId : null);
    final poemUrl = (lang != null && numericId != null)
        ? 'https://poetree.org/browser/poem?corpus=$lang&id=$numericId'
        : null;
    return PoemSourceAttribution(
      kind: PoemSourceKind.poeTree,
      sourceUrl: poeTreeDatasetUrl,
      poemUrl: poemUrl,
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
