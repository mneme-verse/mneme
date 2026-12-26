import 'package:flutter/foundation.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/repository/poetry_repository.dart';

/// Status filter in the unified GitHub-style filter bar.
enum PoemStatusFilter {
  /// All matching poems (library + custom works).
  all,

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

/// Category tab shown when a text search query is active.
enum SearchResultCategory {
  /// Matching authors.
  authors,

  /// Matching poems.
  poems,

  /// Matching study passages grouped by poem.
  passages,
}

/// Immutable filter and sort configuration shared by Home and Author views.
@immutable
class PoemFilterState {
  const PoemFilterState({
    this.status = PoemStatusFilter.due,
    this.author,
    this.source = PoemSourceFilter.all,
    this.language,
    this.length = PoemLengthFilter.all,
    this.sort = PoemSortOrder.defaultOrder,
  });

  final PoemStatusFilter status;
  final String? author;
  final PoemSourceFilter source;
  final String? language;
  final PoemLengthFilter length;
  final PoemSortOrder sort;

  /// True when [status], [source], or [length] narrows results away from the
  /// full library.
  bool get restrictsLibrary =>
      status != PoemStatusFilter.all ||
      source != PoemSourceFilter.all ||
      length != PoemLengthFilter.all;

  /// True when any filter or sort differs from [defaults].
  bool isModifiedFrom(PoemFilterState defaults) => this != defaults;

  PoemFilterState copyWith({
    PoemStatusFilter? status,
    String? author,
    bool clearAuthor = false,
    PoemSourceFilter? source,
    String? language,
    bool clearLanguage = false,
    PoemLengthFilter? length,
    PoemSortOrder? sort,
  }) {
    return PoemFilterState(
      status: status ?? this.status,
      author: clearAuthor ? null : (author ?? this.author),
      source: source ?? this.source,
      language: clearLanguage ? null : (language ?? this.language),
      length: length ?? this.length,
      sort: sort ?? this.sort,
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
        other.sort == sort;
  }

  @override
  int get hashCode =>
      Object.hash(status, author, source, language, length, sort);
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

/// Compares [a] and [b] in natural human order: case-insensitive with `ё`
/// folded to `е`, ignoring leading/trailing punctuation when possible, and
/// comparing embedded Arabic digit runs numerically without integer overflow.
int compareNatural(String a, String b) {
  final keyCmp = _compareNaturalRaw(_naturalSortKey(a), _naturalSortKey(b));
  if (keyCmp != 0) return keyCmp;
  final normCmp = _compareNaturalRaw(
    normalizeForSearch(a),
    normalizeForSearch(b),
  );
  if (normCmp != 0) return normCmp;
  return a.compareTo(b);
}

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
  final result = List<T>.of(items);
  switch (sort) {
    case PoemSortOrder.defaultOrder:
      result.sort((a, b) {
        final aUser = isUserPoemKey(keyOf(a));
        final bUser = isUserPoemKey(keyOf(b));
        if (aUser != bUser) return aUser ? -1 : 1;
        final popCmp = popularityOf(b).compareTo(popularityOf(a));
        if (popCmp != 0) return popCmp;
        return compareNatural(titleOf(a), titleOf(b));
      });
    case PoemSortOrder.titleAsc:
      result.sort((a, b) => compareNatural(titleOf(a), titleOf(b)));
    case PoemSortOrder.yearAsc:
      result.sort((a, b) {
        final ya = _parseYear(yearOf(a));
        final yb = _parseYear(yearOf(b));
        if (ya == null && yb == null) {
          return compareNatural(titleOf(a), titleOf(b));
        }
        if (ya == null) return 1;
        if (yb == null) return -1;
        final cmp = ya.compareTo(yb);
        if (cmp != 0) return cmp;
        return compareNatural(titleOf(a), titleOf(b));
      });
    case PoemSortOrder.studyProgress:
      result.sort((a, b) {
        final pa = progressByKey[keyOf(a)] ?? -1;
        final pb = progressByKey[keyOf(b)] ?? -1;
        final cmp = pb.compareTo(pa);
        if (cmp != 0) return cmp;
        return compareNatural(titleOf(a), titleOf(b));
      });
  }
  return result;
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
