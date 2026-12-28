import 'package:flutter/foundation.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/repository/poetry_repository.dart';

/// Status filter in the unified GitHub-style filter bar.
enum PoemStatusFilter {
  /// All matching poems (library + custom works).
  all,

  /// Recently opened poems ordered most recent first.
  recent,

  /// Only poems enrolled in spaced repetition study.
  inStudy,

  /// Only poems not yet enrolled in spaced repetition study.
  notStarted,

  /// Chunks and whole poems currently due for FSRS review.
  due,

  /// Chunks where the learner made mistakes during recitation.
  mistakes,

  /// Chunks not yet cleanly recited or still being learned.
  unlearned;

  /// Whether this status displays the grouped chunk-review queue.
  bool get isChunkQueue =>
      this == PoemStatusFilter.due ||
      this == PoemStatusFilter.mistakes ||
      this == PoemStatusFilter.unlearned;
}

/// Source filter in the unified GitHub-style filter bar.
enum PoemSourceFilter {
  /// Both built-in library works and user-imported works.
  all,

  /// Only user-imported works (`user:` keys).
  my,

  /// Only built-in corpus library works.
  library,
}

/// Length bucket filter based on non-empty lines in the poem body.
enum PoemLengthFilter {
  /// Poems of any length.
  all,

  /// Short poems (up to 16 non-empty lines).
  short,

  /// Medium poems (17 to 48 non-empty lines).
  medium,

  /// Long poems (49 or more non-empty lines).
  long;

  /// Returns `true` when a poem with [lines] non-empty lines matches this
  /// bucket. Undownloaded poems (`lines <= 0`) match only [all].
  bool matchesLineCount(int lines) => switch (this) {
    PoemLengthFilter.all => true,
    PoemLengthFilter.short => lines > 0 && lines <= 16,
    PoemLengthFilter.medium => lines >= 17 && lines <= 48,
    PoemLengthFilter.long => lines >= 49,
  };
}

/// Counts non-empty lines in [body], returning `0` when [body] is blank.
int countPoemLength(String body) {
  if (body.trim().isEmpty) return 0;
  var count = 0;
  for (final line in body.split('\n')) {
    if (line.trim().isNotEmpty) count++;
  }
  return count;
}

/// Sort order for poem lists.
enum PoemSortOrder {
  /// Natural repository / relevance order.
  defaultOrder,

  /// Alphabetical by title (normalized `е`/`ё`).
  titleAsc,

  /// Chronological by publication year (missing/unparseable years last).
  yearAsc,

  /// Highest study progress first.
  studyProgress,
}

/// Immutable filter and sort configuration shared by Home and Author views.
@immutable
class PoemFilterState {
  const PoemFilterState({
    this.status = PoemStatusFilter.all,
    this.author,
    this.source = PoemSourceFilter.all,
    this.language,
    this.length = PoemLengthFilter.all,
    this.sort = PoemSortOrder.defaultOrder,
    this.offlineOnly = false,
  });

  /// Parses [json] defensively, falling back to neutral defaults on invalid or
  /// unknown values and normalizing blank strings to `null`.
  factory PoemFilterState.fromJson(Map<Object?, Object?> json) {
    String? asNonEmptyString(Object? value) {
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    final rawStatus = json['status'];
    final status = rawStatus is String
        ? (PoemStatusFilter.values
                  .where((e) => e.name == rawStatus)
                  .firstOrNull ??
              PoemStatusFilter.all)
        : PoemStatusFilter.all;

    final rawSource = json['source'];
    final source = rawSource is String
        ? (PoemSourceFilter.values
                  .where((e) => e.name == rawSource)
                  .firstOrNull ??
              PoemSourceFilter.all)
        : PoemSourceFilter.all;

    final rawLength = json['length'];
    final length = rawLength is String
        ? (PoemLengthFilter.values
                  .where((e) => e.name == rawLength)
                  .firstOrNull ??
              PoemLengthFilter.all)
        : PoemLengthFilter.all;

    final rawSort = json['sort'];
    final sort = rawSort is String
        ? (PoemSortOrder.values.where((e) => e.name == rawSort).firstOrNull ??
              PoemSortOrder.defaultOrder)
        : PoemSortOrder.defaultOrder;

    final offlineOnly =
        json['offlineOnly'] is bool && json['offlineOnly']! as bool;

    return PoemFilterState(
      status: status,
      author: asNonEmptyString(json['author']),
      source: source,
      language: asNonEmptyString(json['language']),
      length: length,
      sort: sort,
      offlineOnly: offlineOnly,
    );
  }

  final PoemStatusFilter status;
  final String? author;
  final PoemSourceFilter source;
  final String? language;
  final PoemLengthFilter length;
  final PoemSortOrder sort;
  final bool offlineOnly;

  /// True when [status], [source], [length], or [offlineOnly] narrows results
  /// away from the full library.
  bool get restrictsLibrary =>
      status != PoemStatusFilter.all ||
      source != PoemSourceFilter.all ||
      length != PoemLengthFilter.all ||
      offlineOnly;

  /// True when any filter or sort differs from [defaults].
  bool isModifiedFrom(PoemFilterState defaults) => this != defaults;

  /// Drops [language] if it is not present in [activeLanguages].
  PoemFilterState sanitizeLanguages(List<String> activeLanguages) {
    if (language != null && !activeLanguages.contains(language)) {
      return copyWith(clearLanguage: true);
    }
    return this;
  }

  /// Serializes this filter state into a JSON-compatible map.
  Map<String, Object?> toJson() => <String, Object?>{
    'status': status.name,
    'author': author,
    'source': source.name,
    'language': language,
    'length': length.name,
    'sort': sort.name,
    'offlineOnly': offlineOnly,
  };

  PoemFilterState copyWith({
    PoemStatusFilter? status,
    String? author,
    bool clearAuthor = false,
    PoemSourceFilter? source,
    String? language,
    bool clearLanguage = false,
    PoemLengthFilter? length,
    PoemSortOrder? sort,
    bool? offlineOnly,
  }) {
    return PoemFilterState(
      status: status ?? this.status,
      author: clearAuthor ? null : (author ?? this.author),
      source: source ?? this.source,
      language: clearLanguage ? null : (language ?? this.language),
      length: length ?? this.length,
      sort: sort ?? this.sort,
      offlineOnly: offlineOnly ?? this.offlineOnly,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PoemFilterState &&
        other.status == status &&
        other.author == author &&
        other.source == source &&
        other.language == language &&
        other.length == length &&
        other.sort == sort &&
        other.offlineOnly == offlineOnly;
  }

  @override
  int get hashCode =>
      Object.hash(status, author, source, language, length, sort, offlineOnly);
}

/// Study chunks and/or whole-poem due item grouped under a single parent poem.
class StudyPoemGroup {
  const StudyPoemGroup({
    required this.poemKey,
    required this.poemId,
    required this.title,
    required this.authorNames,
    required this.language,
    required this.chunks,
    this.wholePoemDue,
    this.isEdited = false,
  });

  final String poemKey;
  final int poemId;
  final String title;
  final String authorNames;
  final String language;
  final List<StudyChunkItem> chunks;
  final DueReview? wholePoemDue;

  /// True when a built-in corpus poem has local user edits.
  final bool isEdited;

  /// True when the underlying work is user-imported (`user:` key).
  bool get isCustom => isUserPoemKey(poemKey);

  /// Total items represented by this group (chunks, or 1 for whole-poem due).
  int get itemCount => chunks.isNotEmpty ? chunks.length : 1;

  /// Short poems (up to 3 chunks) expand automatically; long works collapse.
  bool get defaultExpanded => chunks.length <= 3;

  /// Sum of wrong words across all chunks in this group.
  int get totalWrongWords =>
      chunks.fold<int>(0, (sum, item) => sum + item.wrongWordsCount);
}

/// Groups [chunks] and [wholePoemDue] entries by `poemKey`, preserving
/// first-seen order.
List<StudyPoemGroup> groupStudyItemsByPoem({
  required List<StudyChunkItem> chunks,
  List<DueReview> wholePoemDue = const <DueReview>[],
  Set<String> editedCorpusPoemKeys = const <String>{},
}) {
  final order = <String>[];
  final chunksByKey = <String, List<StudyChunkItem>>{};
  final metaByKey = <String, StudyChunkItem>{};

  for (final chunk in chunks) {
    final list = chunksByKey[chunk.poemKey];
    if (list == null) {
      order.add(chunk.poemKey);
      chunksByKey[chunk.poemKey] = <StudyChunkItem>[chunk];
      metaByKey[chunk.poemKey] = chunk;
    } else {
      list.add(chunk);
    }
  }

  final wholeByKey = <String, DueReview>{};
  for (final review in wholePoemDue) {
    wholeByKey[review.poemKey] = review;
    if (!chunksByKey.containsKey(review.poemKey)) {
      order.add(review.poemKey);
    }
  }

  return [
    for (final key in order)
      if (metaByKey[key] case final first?)
        StudyPoemGroup(
          poemKey: key,
          poemId: first.poemId,
          title: first.poemTitle,
          authorNames: first.authorNames,
          language: first.language,
          chunks: List<StudyChunkItem>.unmodifiable(chunksByKey[key]!),
          wholePoemDue: wholeByKey[key],
          isEdited: editedCorpusPoemKeys.contains(key),
        )
      else
        StudyPoemGroup(
          poemKey: key,
          poemId: wholeByKey[key]!.poemId,
          title: wholeByKey[key]!.title,
          authorNames: wholeByKey[key]!.authorNames,
          language: wholeByKey[key]!.language,
          chunks: const <StudyChunkItem>[],
          wholePoemDue: wholeByKey[key],
          isEdited: editedCorpusPoemKeys.contains(key),
        ),
  ];
}

final RegExp _yearPattern = RegExp(r'\b(\d{4})\b');
final RegExp _tokenSplitPattern = RegExp(r'\s+');
final RegExp _edgePunctuationPattern = RegExp(
  r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$',
  unicode: true,
);

int? _parseYear(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final match = _yearPattern.firstMatch(raw);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

bool _isAsciiDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

String _naturalSortKey(String value) {
  final normalized = normalizeForSearch(value.trim());
  final stripped = normalized.replaceAll(_edgePunctuationPattern, '');
  return stripped.isEmpty ? normalized : stripped;
}

int _compareNaturalRaw(String a, String b) {
  var ia = 0;
  var ib = 0;
  final lenA = a.length;
  final lenB = b.length;

  while (ia < lenA && ib < lenB) {
    final ca = a.codeUnitAt(ia);
    final cb = b.codeUnitAt(ib);
    if (_isAsciiDigit(ca) && _isAsciiDigit(cb)) {
      var endA = ia;
      while (endA < lenA && _isAsciiDigit(a.codeUnitAt(endA))) {
        endA++;
      }
      var endB = ib;
      while (endB < lenB && _isAsciiDigit(b.codeUnitAt(endB))) {
        endB++;
      }

      var sigA = ia;
      while (sigA < endA - 1 && a.codeUnitAt(sigA) == 0x30) {
        sigA++;
      }
      var sigB = ib;
      while (sigB < endB - 1 && b.codeUnitAt(sigB) == 0x30) {
        sigB++;
      }

      final sigLenCmp = (endA - sigA).compareTo(endB - sigB);
      if (sigLenCmp != 0) return sigLenCmp;

      for (var k = 0; k < endA - sigA; k++) {
        final digitCmp = a
            .codeUnitAt(sigA + k)
            .compareTo(b.codeUnitAt(sigB + k));
        if (digitCmp != 0) return digitCmp;
      }

      ia = endA;
      ib = endB;
      continue;
    }

    if (ca != cb) return ca.compareTo(cb);
    ia++;
    ib++;
  }

  return (lenA - ia).compareTo(lenB - ib);
}

int _compareNaturalParts(
  String natA,
  String normA,
  String rawA,
  String natB,
  String normB,
  String rawB,
) {
  final keyCmp = _compareNaturalRaw(natA, natB);
  if (keyCmp != 0) return keyCmp;
  final normCmp = _compareNaturalRaw(normA, normB);
  if (normCmp != 0) return normCmp;
  return rawA.compareTo(rawB);
}

/// Compares [a] and [b] in natural human order: case-insensitive with `ё`
/// folded to `е`, ignoring leading/trailing punctuation when possible, and
/// comparing embedded Arabic digit runs numerically without integer overflow.
int compareNatural(String a, String b) => _compareNaturalParts(
  _naturalSortKey(a),
  normalizeForSearch(a),
  a,
  _naturalSortKey(b),
  normalizeForSearch(b),
  b,
);

List<T> _sortByMetadata<T>(
  List<T> items,
  PoemSortOrder sort, {
  required String Function(T item) keyOf,
  required String Function(T item) titleOf,
  required String? Function(T item) yearOf,
  required int Function(T item) popularityOf,
  Map<String, double> progressByKey = const <String, double>{},
  bool defaultBrowse = false,
}) {
  if (items.length <= 1 ||
      (sort == PoemSortOrder.defaultOrder && !defaultBrowse)) {
    return List<T>.of(items);
  }
  final decorated = [
    for (final item in items)
      () {
        final title = titleOf(item);
        return (
          item: item,
          title: title,
          natKey: _naturalSortKey(title),
          normKey: normalizeForSearch(title),
          isUser:
              sort == PoemSortOrder.defaultOrder && isUserPoemKey(keyOf(item)),
          popularity: sort == PoemSortOrder.defaultOrder
              ? popularityOf(item)
              : 0,
          year: sort == PoemSortOrder.yearAsc ? _parseYear(yearOf(item)) : null,
          progress: sort == PoemSortOrder.studyProgress
              ? (progressByKey[keyOf(item)] ?? -1.0)
              : 0.0,
        );
      }(),
  ];
  switch (sort) {
    case PoemSortOrder.defaultOrder:
      decorated.sort((a, b) {
        if (a.isUser != b.isUser) return a.isUser ? -1 : 1;
        final popCmp = b.popularity.compareTo(a.popularity);
        if (popCmp != 0) return popCmp;
        return _compareNaturalParts(
          a.natKey,
          a.normKey,
          a.title,
          b.natKey,
          b.normKey,
          b.title,
        );
      });
    case PoemSortOrder.titleAsc:
      decorated.sort(
        (a, b) => _compareNaturalParts(
          a.natKey,
          a.normKey,
          a.title,
          b.natKey,
          b.normKey,
          b.title,
        ),
      );
    case PoemSortOrder.yearAsc:
      decorated.sort((a, b) {
        final ya = a.year;
        final yb = b.year;
        if (ya == null && yb == null) {
          return _compareNaturalParts(
            a.natKey,
            a.normKey,
            a.title,
            b.natKey,
            b.normKey,
            b.title,
          );
        }
        if (ya == null) return 1;
        if (yb == null) return -1;
        final cmp = ya.compareTo(yb);
        if (cmp != 0) return cmp;
        return _compareNaturalParts(
          a.natKey,
          a.normKey,
          a.title,
          b.natKey,
          b.normKey,
          b.title,
        );
      });
    case PoemSortOrder.studyProgress:
      decorated.sort((a, b) {
        final cmp = b.progress.compareTo(a.progress);
        if (cmp != 0) return cmp;
        return _compareNaturalParts(
          a.natKey,
          a.normKey,
          a.title,
          b.natKey,
          b.normKey,
          b.title,
        );
      });
  }
  return [for (final entry in decorated) entry.item];
}

/// Returns a new list of [poems] ordered according to [sort].
///
/// When [defaultBrowse] is `true` and [sort] is [PoemSortOrder.defaultOrder],
/// user-imported poems come first, then library poems ordered by popularity
/// descending, and ties break naturally by title.
List<Poem> sortPoems(
  List<Poem> poems,
  PoemSortOrder sort, {
  Map<String, double> progressByKey = const <String, double>{},
  bool defaultBrowse = false,
}) => _sortByMetadata<Poem>(
  poems,
  sort,
  keyOf: (poem) => poem.poemKey,
  titleOf: (poem) => poem.title,
  yearOf: (poem) => poem.year,
  popularityOf: (poem) => poem.popularity ?? 0,
  progressByKey: progressByKey,
  defaultBrowse: defaultBrowse,
);

/// Returns a new list of lightweight [entries] ordered according to [sort].
///
/// When [defaultBrowse] is `true` and [sort] is [PoemSortOrder.defaultOrder],
/// user-imported poems come first, then library poems ordered by popularity
/// descending, and ties break naturally by title.
List<PoemSortEntry> sortPoemEntries(
  List<PoemSortEntry> entries,
  PoemSortOrder sort, {
  Map<String, double> progressByKey = const <String, double>{},
  bool defaultBrowse = false,
}) => _sortByMetadata<PoemSortEntry>(
  entries,
  sort,
  keyOf: (entry) => entry.poemKey,
  titleOf: (entry) => entry.title,
  yearOf: (entry) => entry.year,
  popularityOf: (entry) => entry.popularity,
  progressByKey: progressByKey,
  defaultBrowse: defaultBrowse,
);

/// Returns true when every token in [query] matches the prefix of some token
/// in at least one matched author's name (e.g. `"Пушкин"` or
/// `"Александр Пушкин"`).
bool isStrongAuthorQuery(String query, List<AuthorListItem> authors) {
  final normalized = normalizeForSearch(query.trim());
  if (normalized.isEmpty || authors.isEmpty) return false;
  final queryTokens = normalized
      .split(_tokenSplitPattern)
      .where((token) => token.isNotEmpty)
      .toList();
  if (queryTokens.isEmpty) return false;
  for (final item in authors) {
    final nameParts = normalizeForSearch(
      item.author.name,
    ).split(_tokenSplitPattern).where((part) => part.isNotEmpty).toList();
    if (nameParts.isEmpty) continue;
    final allMatched = queryTokens.every(
      (qToken) => nameParts.any((part) => part.startsWith(qToken)),
    );
    if (allMatched) return true;
  }
  return false;
}

/// Splits comma-separated [authorNames] into trimmed non-empty display names.
List<String> splitAuthorNames(String authorNames) {
  return [
    for (final part in authorNames.split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];
}
