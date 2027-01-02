import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/search/hybrid_ranker.dart';

/// Search and filter states: exactly one is visible at a time.
sealed class SearchState {
  const SearchState();
}

/// Nothing loaded yet.
class SearchInitial extends SearchState {
  const SearchInitial();
}

/// A query or filter load is in flight.
class SearchLoading extends SearchState {
  const SearchLoading();
}

/// Loaded results for the active query, filters, and sort order.
class SearchLoaded extends SearchState {
  const SearchLoaded(
    this.poems, {
    this.studyPoems = const <Poem>[],
    this.studiedPoemKeys = const <String>{},
    this.editedCorpusPoemKeys = const <String>{},
    this.studyProgressByKey = const <String, double>{},
    this.chunks = const <StudyChunkItem>[],
    this.studyGroups = const <StudyPoemGroup>[],
    this.authors = const <AuthorListItem>[],
    this.studiedCountByAuthor = const <String, int>{},
    this.queryText = '',
    this.filters = const PoemFilterState(),
    this.semanticActive = false,
    this.hasMorePoems = false,
    this.pausedCount = 0,
    this.wholeLibraryCounts,
    this.isLoadingMore = false,
    this.studyStats,
    this.hasCloudPoems = false,
  });

  /// Matching poems for the active filters and sort order.
  final List<Poem> poems;

  /// Matching enrolled poems from study.
  final List<Poem> studyPoems;

  /// All poem keys currently enrolled in study (for badges).
  final Set<String> studiedPoemKeys;

  /// Built-in corpus poem keys that have local user edit overrides.
  final Set<String> editedCorpusPoemKeys;

  /// Ratio (`0.0..1.0`) of mastered chunks per studied poem key.
  final Map<String, double> studyProgressByKey;

  /// Matching study chunks.
  final List<StudyChunkItem> chunks;

  /// Matching study chunks and whole-poem due items grouped by parent poem.
  final List<StudyPoemGroup> studyGroups;

  /// Matching authors respecting active filters.
  final List<AuthorListItem> authors;

  /// Enrolled poem count per author name (used to pin studied authors in the
  /// author picker).
  final Map<String, int> studiedCountByAuthor;

  /// Trimmed query text that produced these results.
  final String queryText;

  /// Filter and sort state that produced these results.
  final PoemFilterState filters;

  /// True when results include offline semantic vector ranking.
  final bool semanticActive;

  /// True when more poems are available beyond the current page limit.
  final bool hasMorePoems;

  /// Count of enrolled items whose language is currently disabled.
  final int pausedCount;

  /// Counts matching the same text query across the full library when
  /// [filters] restricts status, source, length, or offline availability.
  final ({int authors, int poems})? wholeLibraryCounts;

  /// True while fetching an additional page of poems via `loadMore()`.
  final bool isLoadingMore;

  /// Optional daily study progress and streak stats.
  final StudyStats? studyStats;

  /// True when at least one poem in the active languages is not downloaded
  /// offline yet.
  final bool hasCloudPoems;

  bool get isEmpty =>
      poems.isEmpty && studyGroups.isEmpty && chunks.isEmpty && authors.isEmpty;

  /// Total items across all [studyGroups].
  int get totalStudyItems =>
      studyGroups.fold<int>(0, (sum, group) => sum + group.itemCount);

  /// Returns a copy preserving all results while updating provided fields.
  SearchLoaded copyWith({
    required bool isLoadingMore,
    List<Poem>? poems,
    bool? hasMorePoems,
    bool? hasCloudPoems,
  }) {
    return SearchLoaded(
      poems ?? this.poems,
      studyPoems: studyPoems,
      studiedPoemKeys: studiedPoemKeys,
      editedCorpusPoemKeys: editedCorpusPoemKeys,
      studyProgressByKey: studyProgressByKey,
      chunks: chunks,
      studyGroups: studyGroups,
      authors: authors,
      studiedCountByAuthor: studiedCountByAuthor,
      queryText: queryText,
      filters: filters,
      semanticActive: semanticActive,
      hasMorePoems: hasMorePoems ?? this.hasMorePoems,
      pausedCount: pausedCount,
      wholeLibraryCounts: wholeLibraryCounts,
      isLoadingMore: isLoadingMore,
      studyStats: studyStats,
      hasCloudPoems: hasCloudPoems ?? this.hasCloudPoems,
    );
  }
}

/// The latest query or filter load failed.
class SearchError extends SearchState {
  const SearchError(this.message);

  /// Human-readable failure.
  final String message;
}

/// Unified debounced search and strict GitHub-style filtering cubit driving
/// both `HomePage` and `AuthorPage`.
class SearchCubit extends Cubit<SearchState> {
  SearchCubit(
    this._poetry, {
    this.study,
    this.autoDownloadGuard,
    this.prefetchDelay = const Duration(milliseconds: 400),
    this.onCellularAutoDownloadBlocked,
    this._debounce = const Duration(milliseconds: 250),
  }) : super(const SearchInitial()) {
    _downloadSub = _poetry.onPoemsDownloaded.listen(_onPoemsDownloaded);
  }

  static const int pageSize = 30;
  static const int _sortedSearchCap = 5000;

  final PoetryRepository _poetry;
  final StudyRepository? study;
  final AutoDownloadGuard? autoDownloadGuard;
  final Duration prefetchDelay;
  final void Function(VoidCallback onAllowAlways)?
  onCellularAutoDownloadBlocked;
  final Duration _debounce;
  Timer? _timer;
  Timer? _prefetchTimer;
  StreamSubscription<Set<String>>? _downloadSub;
  int _request = 0;

  String _lastQuery = '';
  List<String> _lastActiveLanguages = const <String>[];
  PoemFilterState _lastFilters = const PoemFilterState();
  int _lastPoemLimit = pageSize;

  List<String>? _cachedSortedKeys;
  List<Poem>? _cachedSortedPoems;
  bool _defaultBrowseActive = false;

  Future<void> _onPoemsDownloaded(Set<String> downloadedKeys) async {
    final current = state;
    if (isClosed || current is! SearchLoaded || downloadedKeys.isEmpty) {
      return;
    }
    final matchingIndexes = <int>[];
    for (var i = 0; i < current.poems.length; i++) {
      final poem = current.poems[i];
      if (!poem.bodyDownloaded && downloadedKeys.contains(poem.poemKey)) {
        matchingIndexes.add(i);
      }
    }
    final cachedPoems = _cachedSortedPoems;
    final hasCachedUpdate =
        cachedPoems != null &&
        cachedPoems.any(
          (p) => !p.bodyDownloaded && downloadedKeys.contains(p.poemKey),
        );
    if (matchingIndexes.isEmpty && !hasCachedUpdate) {
      if (_lastFilters.offlineOnly) {
        reload();
      } else if (current.hasCloudPoems) {
        final hasCloudPoems = await _poetry.hasUndownloadedPoems(
          _lastActiveLanguages,
        );
        final latest = state;
        if (!isClosed &&
            latest is SearchLoaded &&
            hasCloudPoems != latest.hasCloudPoems) {
          _safeEmit(
            latest.copyWith(
              hasCloudPoems: hasCloudPoems,
              isLoadingMore: latest.isLoadingMore,
            ),
          );
        }
      }
      return;
    }

    final refreshedByKey = <String, Poem>{};
    for (final key in downloadedKeys) {
      final target =
          current.poems.where((p) => p.poemKey == key).firstOrNull ??
          cachedPoems?.where((p) => p.poemKey == key).firstOrNull;
      if (target == null || target.bodyDownloaded) continue;
      final refreshed = await _poetry.getPoemByKey(
        key,
        language: target.language,
      );
      if (refreshed != null && refreshed.bodyDownloaded) {
        refreshedByKey[key] = refreshed;
      }
    }
    if (refreshedByKey.isEmpty || isClosed) return;

    if (cachedPoems != null) {
      _cachedSortedPoems = [
        for (final poem in cachedPoems) refreshedByKey[poem.poemKey] ?? poem,
      ];
    }

    final hasCloudPoems = await _poetry.hasUndownloadedPoems(
      _lastActiveLanguages,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! SearchLoaded) return;
    var changed = false;
    final updatedPoems = [
      for (final poem in latest.poems)
        if (!poem.bodyDownloaded && refreshedByKey.containsKey(poem.poemKey))
          () {
            changed = true;
            return refreshedByKey[poem.poemKey]!;
          }()
        else
          poem,
    ];
    if (changed || hasCloudPoems != latest.hasCloudPoems) {
      _safeEmit(
        latest.copyWith(
          poems: updatedPoems,
          hasCloudPoems: hasCloudPoems,
          isLoadingMore: latest.isLoadingMore,
        ),
      );
    }
  }

  /// Loads results for [query], [activeLanguages], and [filters].
  ///
  /// Pass `immediate: true` when changing filters, clearing, or doing initial
  /// loads so results update without debounce delay.
  void load({
    required String query,
    required List<String> activeLanguages,
    required PoemFilterState filters,
    int poemLimit = pageSize,
    bool immediate = false,
    bool loadingMore = false,
    bool preserveState = false,
  }) {
    _timer?.cancel();
    if (!loadingMore) {
      _prefetchTimer?.cancel();
      _prefetchTimer = null;
    }
    _lastQuery = query;
    _lastActiveLanguages = List<String>.unmodifiable(activeLanguages);
    _lastFilters = filters;
    _lastPoemLimit = poemLimit;

    final trimmed = query.trim();
    final effectiveLanguages =
        filters.language != null && activeLanguages.contains(filters.language)
        ? <String>[filters.language!]
        : activeLanguages;

    final current = state;
    final previousLoaded = loadingMore && current is SearchLoaded
        ? current
        : null;
    if (!loadingMore) {
      _cachedSortedKeys = null;
      _cachedSortedPoems = null;
      _defaultBrowseActive = false;
    }

    if (previousLoaded != null) {
      emit(previousLoaded.copyWith(isLoadingMore: true));
    } else if (!preserveState || current is! SearchLoaded) {
      emit(const SearchLoading());
    }
    final ticket = ++_request;

    Future<void> run() => _execute(
      ticket: ticket,
      rawQuery: query,
      trimmed: trimmed,
      activeLanguages: activeLanguages,
      effectiveLanguages: effectiveLanguages,
      filters: filters,
      poemLimit: poemLimit,
      previousLoaded: previousLoaded,
    );

    if (immediate || _debounce == Duration.zero) {
      unawaited(run());
    } else {
      _timer = Timer(_debounce, () => unawaited(run()));
    }
  }

  /// Increases the poem page limit by [pageSize] and reloads immediately
  /// while keeping the current list mounted to preserve scroll position.
  void loadMore() {
    if (state
        case SearchLoaded(isLoadingMore: true) ||
            SearchLoaded(hasMorePoems: false)) {
      return;
    }
    load(
      query: _lastQuery,
      activeLanguages: _lastActiveLanguages,
      filters: _lastFilters,
      poemLimit: _lastPoemLimit + pageSize,
      immediate: true,
      loadingMore: true,
    );
  }

  /// Re-runs the latest query and filters immediately while preserving the
  /// currently displayed list when already loaded.
  void reload() {
    load(
      query: _lastQuery,
      activeLanguages: _lastActiveLanguages,
      filters: _lastFilters,
      poemLimit: _lastPoemLimit,
      immediate: true,
      preserveState: true,
    );
  }

  /// Removes a single study chunk and reloads when deletion succeeded.
  Future<bool> removeChunk(int chunkId) async {
    final repo = study;
    if (repo == null) return false;
    final removed = await repo.removeChunkFromStudy(chunkId);
    if (removed && !isClosed) reload();
    return removed;
  }

  /// Removes an entire poem from study and reloads.
  Future<void> removePoem(String poemKey) async {
    final repo = study;
    if (repo == null) return;
    await repo.removePoemFromStudy(poemKey);
    if (!isClosed) reload();
  }

  Future<void> _execute({
    required int ticket,
    required String rawQuery,
    required String trimmed,
    required List<String> activeLanguages,
    required List<String> effectiveLanguages,
    required PoemFilterState filters,
    required int poemLimit,
    required SearchLoaded? previousLoaded,
  }) async {
    try {
      if (previousLoaded != null) {
        if (_defaultBrowseActive) {
          final studied = study == null
              ? const <String>{}
              : await study!.studiedPoemKeys();
          final browse = await _poetry.getDefaultBrowseKeys(
            effectiveLanguages,
            limit: poemLimit,
            includeLibrary: filters.source != PoemSourceFilter.my,
            includeUser: filters.source != PoemSourceFilter.library,
            excludeKeys: filters.status == PoemStatusFilter.notStarted
                ? studied
                : const <String>{},
            offlineOnly: filters.offlineOnly,
          );
          if (ticket != _request) return;
          final existingKeys = {
            for (final poem in previousLoaded.poems) poem.poemKey,
          };
          final nextKeys = [
            for (final key in browse.keys)
              if (!existingKeys.contains(key)) key,
          ];
          final extra = await _poetry.getPoemsByKeysOrdered(
            nextKeys,
            effectiveLanguages,
          );
          if (ticket != _request) return;
          _safeEmit(
            previousLoaded.copyWith(
              poems: [...previousLoaded.poems, ...extra],
              hasMorePoems: browse.hasMore,
              isLoadingMore: false,
            ),
          );
          return;
        }
        final cachedPoems = _cachedSortedPoems;
        if (cachedPoems != null) {
          final hasMore = cachedPoems.length > poemLimit;
          final page = hasMore
              ? cachedPoems.sublist(0, poemLimit)
              : List<Poem>.of(cachedPoems);
          _safeEmit(
            previousLoaded.copyWith(
              poems: page,
              hasMorePoems: hasMore,
              isLoadingMore: false,
            ),
          );
          return;
        }
        final cachedKeys = _cachedSortedKeys;
        if (cachedKeys != null) {
          final start = previousLoaded.poems.length;
          final end = poemLimit < cachedKeys.length
              ? poemLimit
              : cachedKeys.length;
          final nextKeys = start < end
              ? cachedKeys.sublist(start, end)
              : const <String>[];
          final extra = await _poetry.getPoemsByKeysOrdered(
            nextKeys,
            effectiveLanguages,
          );
          if (ticket != _request) return;
          _safeEmit(
            previousLoaded.copyWith(
              poems: [...previousLoaded.poems, ...extra],
              hasMorePoems: end < cachedKeys.length,
              isLoadingMore: false,
            ),
          );
          return;
        }
      }

      final hasCloudPoems = await _poetry.hasUndownloadedPoems(activeLanguages);
      if (ticket != _request) return;

      bool matchesOffline(Poem poem) =>
          !filters.offlineOnly || poem.bodyDownloaded;

      final normalizedQuery = normalizeForSearch(trimmed);
      final normalizedAuthor = filters.author == null
          ? null
          : normalizeForSearch(filters.author!);

      final poemCache = <String, Poem?>{};
      Future<Poem?> resolvePoem(String key) async {
        if (poemCache.containsKey(key)) return poemCache[key];
        final poem = await _poetry.getPoemByKey(key);
        poemCache[key] = poem;
        return poem;
      }

      var studiedKeys = const <String>{};
      var editedCorpusKeys = const <String>{};
      StudyStats? studyStats;
      final recentCandidates = <Poem>[];
      final recentKeySet = <String>{};
      final studyProgressByKey = <String, double>{};
      final studiedCountByAuthor = <String, int>{};
      final matchedStudyPoems = <Poem>[];
      final studyCandidates = <Poem>[];
      Poem? studySearchHighConfidence;
      final matchedChunks = <StudyChunkItem>[];
      final matchedWholeDue = <DueReview>[];
      var pausedCount = 0;

      final studyRepo = study;
      if (studyRepo != null) {
        studiedKeys = await studyRepo.studiedPoemKeys();
        editedCorpusKeys = await studyRepo.overriddenCorpusPoemKeys();
        studyStats = await studyRepo.getStudyStats();
        if (filters.status == PoemStatusFilter.recent) {
          final recentRows = await studyRepo.recentPoems(
            activeLanguages: effectiveLanguages.isEmpty
                ? null
                : effectiveLanguages,
          );
          for (final row in recentRows) {
            final poem = await resolvePoem(row.poemKey);
            if (poem == null) continue;
            if (!_matchesSource(
              poem.poemKey,
              filters.source,
              editedCorpusKeys,
            )) {
              continue;
            }
            if (effectiveLanguages.isNotEmpty &&
                !effectiveLanguages.contains(poem.language)) {
              continue;
            }
            if (normalizedAuthor != null &&
                !_matchesAuthor(poem, normalizedAuthor)) {
              continue;
            }
            if (filters.length != PoemLengthFilter.all &&
                !_matchesLength(poem, filters.length)) {
              continue;
            }
            if (!matchesOffline(poem)) continue;
            if (recentKeySet.add(poem.poemKey)) {
              recentCandidates.add(poem);
            }
          }
        }
        final allChunks = await studyRepo.studyChunks(limit: 1000);

        final totalByKey = <String, int>{};
        final masteredByKey = <String, int>{};
        for (final row in allChunks) {
          totalByKey[row.poemKey] = (totalByKey[row.poemKey] ?? 0) + 1;
          if (StudyChunkStatus.fromValue(row.status) ==
              StudyChunkStatus.mastered) {
            masteredByKey[row.poemKey] = (masteredByKey[row.poemKey] ?? 0) + 1;
          }
        }
        for (final entry in totalByKey.entries) {
          studyProgressByKey[entry.key] =
              (masteredByKey[entry.key] ?? 0) / entry.value;
        }

        final countedPaused = <String>{};
        for (final key in studiedKeys) {
          final poem = await resolvePoem(key);
          if (poem == null) {
            if (activeLanguages.isNotEmpty && countedPaused.add(key)) {
              pausedCount++;
            }
            continue;
          }
          if (activeLanguages.isNotEmpty &&
              !activeLanguages.contains(poem.language)) {
            if (countedPaused.add(key)) pausedCount++;
            continue;
          }
          for (final authorName in splitAuthorNames(poem.authorNames)) {
            studiedCountByAuthor[authorName] =
                (studiedCountByAuthor[authorName] ?? 0) + 1;
          }
          if (!_matchesSource(poem.poemKey, filters.source, editedCorpusKeys)) {
            continue;
          }
          if (effectiveLanguages.isNotEmpty &&
              !effectiveLanguages.contains(poem.language)) {
            continue;
          }
          if (normalizedAuthor != null &&
              !_matchesAuthor(poem, normalizedAuthor)) {
            continue;
          }
          if (filters.length != PoemLengthFilter.all &&
              !_matchesLength(poem, filters.length)) {
            continue;
          }
          if (!matchesOffline(poem)) continue;
          studyCandidates.add(poem);
        }

        if (trimmed.isEmpty) {
          matchedStudyPoems.addAll(studyCandidates);
        } else if (studyCandidates.isNotEmpty) {
          final studyResult = await _poetry
              .searchPoemsWithinCandidatesWithConfidence(
                studyCandidates,
                rawQuery,
                effectiveLanguages,
                limit: studyCandidates.length,
              );
          if (ticket != _request) return;
          matchedStudyPoems.addAll(studyResult.poems);
          studySearchHighConfidence = studyResult.highConfidencePoem;
        }
        final matchedStudyKeySet = {
          for (final poem in matchedStudyPoems) poem.poemKey,
        };

        final needsChunks =
            filters.status.isChunkQueue ||
            (normalizedQuery.isNotEmpty &&
                filters.status != PoemStatusFilter.notStarted);
        if (needsChunks) {
          Future<List<StudyChunk>> fetchChunks() => switch (filters.status) {
            PoemStatusFilter.due => studyRepo.studyChunks(
              dueOnly: true,
              limit: 1000,
            ),
            PoemStatusFilter.mistakes => studyRepo.studyChunks(
              status: StudyChunkStatus.mistake,
              limit: 1000,
            ),
            PoemStatusFilter.unlearned => studyRepo.studyChunks(
              status: StudyChunkStatus.unlearned,
              limit: 1000,
            ),
            PoemStatusFilter.all ||
            PoemStatusFilter.recent ||
            PoemStatusFilter.inStudy ||
            PoemStatusFilter.notStarted => Future.value(allChunks),
          };
          var chunkRows = await fetchChunks();

          if (filters.status.isChunkQueue) {
            final keysToSync = <String>{for (final r in chunkRows) r.poemKey};
            var syncedAny = false;
            for (final key in keysToSync) {
              final poem = await resolvePoem(key);
              if (poem == null) continue;
              if (await studyRepo.syncPoemChunks(
                poemKey: poem.poemKey,
                poemBody: poem.body,
              )) {
                syncedAny = true;
              }
            }
            if (syncedAny) {
              chunkRows = await fetchChunks();
            }
          }

          for (final row in chunkRows) {
            if (filters.status == PoemStatusFilter.recent &&
                !recentKeySet.contains(row.poemKey)) {
              continue;
            }
            if (!_matchesSource(
              row.poemKey,
              filters.source,
              editedCorpusKeys,
            )) {
              continue;
            }
            final poem = await resolvePoem(row.poemKey);
            if (poem == null) continue;
            if (!matchesOffline(poem)) continue;
            if (!_matchesLength(poem, filters.length)) continue;
            if (effectiveLanguages.isNotEmpty &&
                !effectiveLanguages.contains(poem.language)) {
              continue;
            }
            if (normalizedAuthor != null &&
                !_matchesAuthor(poem, normalizedAuthor)) {
              continue;
            }
            if (normalizedQuery.isNotEmpty &&
                !matchedStudyKeySet.contains(row.poemKey)) {
              final haystack = normalizeForSearch(
                '${row.excerpt} ${poem.title} ${poem.authorNames}',
              );
              if (!haystack.contains(normalizedQuery)) continue;
            }
            matchedChunks.add(
              StudyChunkItem(
                chunkId: row.id,
                poemId: poem.id,
                poemKey: poem.poemKey,
                poemTitle: poem.title,
                authorNames: poem.authorNames,
                language: poem.language,
                poemBody: poem.body,
                chunkIndex: row.chunkIndex,
                startToken: row.startToken,
                endToken: row.endToken,
                startLine: row.startLine,
                endLine: row.endLine,
                excerpt: row.excerpt,
                status: StudyChunkStatus.fromValue(row.status),
                wrongWordsCount: row.wrongWordsCount,
                totalWordsCount: row.totalWordsCount,
                lastScore: row.lastScore,
                mistakes: decodeMistakesJson(row.lastMistakesJson),
              ),
            );
          }

          if (filters.status == PoemStatusFilter.due) {
            final chunkPoemKeys = {for (final c in matchedChunks) c.poemKey};
            final dueKeys = await studyRepo.duePoemKeys(limit: 200);
            for (final key in dueKeys) {
              if (chunkPoemKeys.contains(key)) continue;
              if (!_matchesSource(key, filters.source, editedCorpusKeys)) {
                continue;
              }
              final poem = await resolvePoem(key);
              if (poem == null) continue;
              if (!matchesOffline(poem)) continue;
              if (!_matchesLength(poem, filters.length)) continue;
              if (effectiveLanguages.isNotEmpty &&
                  !effectiveLanguages.contains(poem.language)) {
                continue;
              }
              if (normalizedAuthor != null &&
                  !_matchesAuthor(poem, normalizedAuthor)) {
                continue;
              }
              if (normalizedQuery.isNotEmpty &&
                  !matchedStudyKeySet.contains(key)) {
                continue;
              }
              matchedWholeDue.add((
                poemId: poem.id,
                title: poem.title,
                authorNames: poem.authorNames,
                poemKey: poem.poemKey,
                language: poem.language,
              ));
            }
          }
        }
      }

      if (ticket != _request) return;

      var studyGroups = groupStudyItemsByPoem(
        chunks: matchedChunks,
        wholePoemDue: matchedWholeDue,
        editedCorpusPoemKeys: editedCorpusKeys,
      );

      var poems = const <Poem>[];
      Poem? highConfidenceCandidate;
      var hasMorePoems = false;
      var semanticActive = false;
      var matchedAuthors = const <AuthorListItem>[];
      ({int authors, int poems})? wholeLibraryCounts;

      var recognizedChecked = false;
      RecognizedAuthorQuery? cachedRecognized;

      if (filters.status.isChunkQueue) {
        semanticActive =
            isSemanticQueryEligible(trimmed) &&
            _poetry.isSemanticSearchReady(effectiveLanguages);
        highConfidenceCandidate = studySearchHighConfidence;
        final derived = <Poem>[];
        for (final group in studyGroups) {
          final poem = await resolvePoem(group.poemKey);
          if (poem != null) derived.add(poem);
        }
        poems = sortPoems(
          derived,
          filters.sort,
          progressByKey: studyProgressByKey,
        );
        if (filters.sort != PoemSortOrder.defaultOrder) {
          final byKey = {for (final g in studyGroups) g.poemKey: g};
          studyGroups = [for (final poem in poems) ?byKey[poem.poemKey]];
        }
      } else if (filters.status == PoemStatusFilter.recent) {
        final matchedRecent = <Poem>[];
        if (trimmed.isEmpty) {
          matchedRecent.addAll(recentCandidates);
        } else if (recentCandidates.isNotEmpty) {
          final recentResult = await _poetry
              .searchPoemsWithinCandidatesWithConfidence(
                recentCandidates,
                rawQuery,
                effectiveLanguages,
                limit: recentCandidates.length,
              );
          if (ticket != _request) return;
          semanticActive =
              isSemanticQueryEligible(trimmed) &&
              _poetry.isSemanticSearchReady(effectiveLanguages);
          highConfidenceCandidate = recentResult.highConfidencePoem;
          matchedRecent.addAll(recentResult.poems);
        }
        poems = filters.sort == PoemSortOrder.defaultOrder
            ? matchedRecent
            : sortPoems(
                matchedRecent,
                filters.sort,
                progressByKey: studyProgressByKey,
              );
      } else if (filters.status == PoemStatusFilter.inStudy) {
        semanticActive =
            isSemanticQueryEligible(trimmed) &&
            _poetry.isSemanticSearchReady(effectiveLanguages);
        highConfidenceCandidate = studySearchHighConfidence;
        poems = sortPoems(
          matchedStudyPoems,
          filters.sort,
          progressByKey: studyProgressByKey,
          defaultBrowse: trimmed.isEmpty,
        );
      } else {
        final lengthActive = filters.length != PoemLengthFilter.all;
        final sortActive =
            filters.sort != PoemSortOrder.defaultOrder || lengthActive;
        final extraForNotStarted = filters.status == PoemStatusFilter.notStarted
            ? studiedKeys.length
            : 0;
        final fetchLimit = (sortActive || filters.offlineOnly)
            ? _sortedSearchCap
            : poemLimit + 1 + extraForNotStarted;
        bool matchesStatusKey(String key) =>
            filters.status != PoemStatusFilter.notStarted ||
            !studiedKeys.contains(key);
        bool matchesStatus(Poem poem) =>
            matchesStatusKey(poem.poemKey) &&
            _matchesLength(poem, filters.length) &&
            matchesOffline(poem);

        if (trimmed.isEmpty &&
            filters.author == null &&
            !lengthActive &&
            filters.sort == PoemSortOrder.defaultOrder) {
          _defaultBrowseActive = true;
          final browse = await _poetry.getDefaultBrowseKeys(
            effectiveLanguages,
            limit: poemLimit,
            includeLibrary: filters.source != PoemSourceFilter.my,
            includeUser: filters.source != PoemSourceFilter.library,
            excludeKeys: filters.status == PoemStatusFilter.notStarted
                ? studiedKeys
                : const <String>{},
            offlineOnly: filters.offlineOnly,
          );
          if (ticket != _request) return;
          hasMorePoems = browse.hasMore;
          poems = await _poetry.getPoemsByKeysOrdered(
            browse.keys,
            effectiveLanguages,
          );
        } else if (trimmed.isEmpty && filters.author == null && !lengthActive) {
          final entries = await _poetry.getPoemSortEntries(
            effectiveLanguages,
            includeLibrary: filters.source != PoemSourceFilter.my,
            includeUser: filters.source != PoemSourceFilter.library,
            offlineOnly: filters.offlineOnly,
          );
          if (ticket != _request) return;
          final filteredEntries = [
            for (final entry in entries)
              if (matchesStatusKey(entry.poemKey)) entry,
          ];
          final sortedEntries = sortPoemEntries(
            filteredEntries,
            filters.sort,
            progressByKey: studyProgressByKey,
            defaultBrowse: true,
          );
          final keys = [for (final entry in sortedEntries) entry.poemKey];
          _cachedSortedKeys = keys;
          hasMorePoems = keys.length > poemLimit;
          final pageKeys = hasMorePoems ? keys.sublist(0, poemLimit) : keys;
          poems = await _poetry.getPoemsByKeysOrdered(
            pageKeys,
            effectiveLanguages,
          );
        } else if (trimmed.isEmpty && filters.author == null && lengthActive) {
          final entries = await _poetry.getPoemSortEntries(
            effectiveLanguages,
            includeLibrary: filters.source != PoemSourceFilter.my,
            includeUser: filters.source != PoemSourceFilter.library,
            offlineOnly: filters.offlineOnly,
          );
          if (ticket != _request) return;
          final filteredEntries = [
            for (final entry in entries)
              if (matchesStatusKey(entry.poemKey) &&
                  (entry.lineCount == null ||
                      filters.length.matchesLineCount(entry.lineCount!)))
                entry,
          ];
          final sortedEntries = sortPoemEntries(
            filteredEntries,
            filters.sort,
            progressByKey: studyProgressByKey,
            defaultBrowse: true,
          );
          final hasUnknownLineCount = sortedEntries.any(
            (entry) => entry.lineCount == null,
          );
          if (!hasUnknownLineCount) {
            final keys = [for (final entry in sortedEntries) entry.poemKey];
            _cachedSortedKeys = keys;
            hasMorePoems = keys.length > poemLimit;
            final pageKeys = hasMorePoems ? keys.sublist(0, poemLimit) : keys;
            poems = await _poetry.getPoemsByKeysOrdered(
              pageKeys,
              effectiveLanguages,
            );
          } else {
            final capKeys = [
              for (final entry in sortedEntries.take(_sortedSearchCap))
                entry.poemKey,
            ];
            final loaded = await _poetry.getPoemsByKeysOrdered(
              capKeys,
              effectiveLanguages,
            );
            if (ticket != _request) return;
            final byLength = [
              for (final poem in loaded)
                if (_matchesLength(poem, filters.length)) poem,
            ];
            _cachedSortedPoems = byLength;
            hasMorePoems = byLength.length > poemLimit;
            poems = hasMorePoems ? byLength.sublist(0, poemLimit) : byLength;
          }
        } else if (trimmed.isEmpty && filters.author != null) {
          final byAuthor = await _poetry.getPoemsByAuthor(
            filters.author!,
            language: filters.language,
          );
          final fetched = [
            for (final poem in byAuthor)
              if ((effectiveLanguages.isEmpty ||
                      effectiveLanguages.contains(poem.language)) &&
                  _matchesSource(
                    poem.poemKey,
                    filters.source,
                    editedCorpusKeys,
                  ) &&
                  matchesStatus(poem))
                poem,
          ];
          final sorted = sortPoems(
            fetched,
            filters.sort,
            progressByKey: studyProgressByKey,
            defaultBrowse: true,
          );
          _cachedSortedPoems = sorted;
          hasMorePoems = sorted.length > poemLimit;
          poems = hasMorePoems ? sorted.sublist(0, poemLimit) : sorted;
        } else {
          List<Poem> fetched;
          if (filters.source == PoemSourceFilter.my) {
            final raw = await _poetry.searchPoems(
              rawQuery,
              effectiveLanguages,
              limit: fetchLimit,
              customOnly: true,
            );
            fetched = [
              for (final poem in raw)
                if ((normalizedAuthor == null ||
                        _matchesAuthor(poem, normalizedAuthor)) &&
                    matchesStatus(poem))
                  poem,
            ];
          } else if (filters.author != null) {
            final result = await _poetry.searchPoemsByAuthorWithConfidence(
              filters.author!,
              rawQuery,
              effectiveLanguages,
              limit: fetchLimit,
            );
            semanticActive =
                isSemanticQueryEligible(trimmed) &&
                _poetry.isSemanticSearchReady(effectiveLanguages);
            highConfidenceCandidate = result.highConfidencePoem;
            fetched = [
              for (final poem in result.poems)
                if (_matchesSource(
                      poem.poemKey,
                      filters.source,
                      editedCorpusKeys,
                    ) &&
                    matchesStatus(poem))
                  poem,
            ];
          } else {
            final recognized = await _poetry.recognizeAuthorInQuery(
              trimmed,
              effectiveLanguages,
            );
            recognizedChecked = true;
            cachedRecognized = recognized;
            if (ticket != _request) return;
            final rawLimit = filters.source == PoemSourceFilter.library
                ? fetchLimit * 2
                : fetchLimit;
            SearchPoemsResult result;
            var effectiveSemanticQuery = trimmed;
            if (recognized != null) {
              result = await _poetry.searchPoemsByAuthorWithConfidence(
                recognized.author.author.name,
                recognized.remainingQuery,
                effectiveLanguages,
                limit: rawLimit,
              );
              if (result.poems.isEmpty) {
                result = await _poetry.searchPoemsWithConfidence(
                  rawQuery,
                  effectiveLanguages,
                  limit: rawLimit,
                );
              } else {
                effectiveSemanticQuery = recognized.remainingQuery;
              }
            } else {
              result = await _poetry.searchPoemsWithConfidence(
                rawQuery,
                effectiveLanguages,
                limit: rawLimit,
              );
            }
            semanticActive =
                isSemanticQueryEligible(effectiveSemanticQuery) &&
                _poetry.isSemanticSearchReady(effectiveLanguages);
            highConfidenceCandidate = result.highConfidencePoem;
            fetched = [
              for (final poem in result.poems)
                if (_matchesSource(
                      poem.poemKey,
                      filters.source,
                      editedCorpusKeys,
                    ) &&
                    matchesStatus(poem))
                  poem,
            ];
          }

          final sorted = sortPoems(
            fetched,
            filters.sort,
            progressByKey: studyProgressByKey,
          );
          if (sortActive) {
            _cachedSortedPoems = sorted;
          }
          hasMorePoems = sorted.length > poemLimit;
          poems = hasMorePoems ? sorted.sublist(0, poemLimit) : sorted;
        }
      }

      if (ticket != _request) return;

      if (trimmed.isNotEmpty) {
        final foundAuthors = await _poetry.searchAuthors(
          trimmed,
          effectiveLanguages,
          limit: 20,
        );
        final recognized = filters.author == null
            ? (recognizedChecked
                  ? cachedRecognized
                  : await _poetry.recognizeAuthorInQuery(
                      trimmed,
                      effectiveLanguages,
                    ))
            : null;
        if (ticket != _request) return;

        final candidates = <AuthorListItem>[
          if (recognized != null) recognized.author,
          for (final item in foundAuthors)
            if (recognized == null ||
                item.author.name != recognized.author.author.name)
              item,
        ];

        if (filters.author != null) {
          matchedAuthors = [
            for (final item in candidates)
              if (normalizeForSearch(item.author.name) == normalizedAuthor)
                item,
          ];
        } else if (filters.restrictsLibrary) {
          final allowedNames = <String>{
            for (final poem in poems)
              for (final name in splitAuthorNames(poem.authorNames))
                normalizeForSearch(name),
            for (final group in studyGroups)
              for (final name in splitAuthorNames(group.authorNames))
                normalizeForSearch(name),
          };
          matchedAuthors = [
            for (final item in candidates)
              if (allowedNames.contains(normalizeForSearch(item.author.name)))
                item,
          ];
        } else {
          matchedAuthors = candidates;
        }

        if (filters.restrictsLibrary) {
          final libAuthors = await _poetry.countSearchAuthors(
            trimmed,
            effectiveLanguages,
          );
          final libPoems = await _poetry.countSearchPoems(
            rawQuery,
            effectiveLanguages,
          );
          wholeLibraryCounts = (authors: libAuthors, poems: libPoems);
        }
      }

      if (ticket == _request) {
        _safeEmit(
          SearchLoaded(
            poems,
            studyPoems: matchedStudyPoems,
            studiedPoemKeys: studiedKeys,
            editedCorpusPoemKeys: editedCorpusKeys,
            studyProgressByKey: studyProgressByKey,
            chunks: matchedChunks,
            studyGroups: studyGroups,
            authors: matchedAuthors,
            studiedCountByAuthor: studiedCountByAuthor,
            queryText: trimmed,
            filters: filters,
            semanticActive: semanticActive,
            hasMorePoems: hasMorePoems,
            pausedCount: pausedCount,
            wholeLibraryCounts: wholeLibraryCounts,
            studyStats: studyStats,
            hasCloudPoems: hasCloudPoems,
          ),
        );
        final candidate = highConfidenceCandidate;
        if (candidate != null &&
            _poetry.shardLoader != null &&
            !candidate.bodyDownloaded &&
            !isUserPoemKey(candidate.poemKey) &&
            candidate.shardId != null &&
            candidate.shardId!.isNotEmpty &&
            poems.any((p) => p.poemKey == candidate.poemKey)) {
          _schedulePrefetch(ticket, candidate);
        }
      }
    } on Object catch (e) {
      if (ticket == _request) _safeEmit(SearchError(e.toString()));
    }
  }

  void _schedulePrefetch(int ticket, Poem poem) {
    _prefetchTimer?.cancel();
    if (prefetchDelay == Duration.zero) {
      unawaited(_runPrefetch(ticket, poem));
      return;
    }
    _prefetchTimer = Timer(prefetchDelay, () {
      _prefetchTimer = null;
      unawaited(_runPrefetch(ticket, poem));
    });
  }

  Future<void> _runPrefetch(int ticket, Poem poem) async {
    if (isClosed || ticket != _request || poem.bodyDownloaded) return;
    final shardId = poem.shardId;
    if (shardId == null || shardId.isEmpty) return;
    final shardKey = '${poem.language}/$shardId';
    final guard = autoDownloadGuard;
    if (guard != null) {
      if (guard.isShardFailed(shardKey) || guard.isSpeculativeInFlight) {
        return;
      }
      final check = await guard.checkPermission();
      if (isClosed || ticket != _request) return;
      if (check == AutoDownloadCheckResult.blockedCellular) {
        onCellularAutoDownloadBlocked?.call(() {
          if (!isClosed && ticket == _request) {
            unawaited(_runPrefetch(ticket, poem));
          }
        });
        return;
      }
      if (check != AutoDownloadCheckResult.allowed) return;
      if (!guard.tryAcquireSpeculativeSlot()) return;
    }

    try {
      final loaded = await _poetry.ensurePoemBodyLoaded(
        poem,
        language: poem.language,
      );
      if (loaded == null || !loaded.bodyDownloaded) {
        guard?.markShardFailed(shardKey);
      }
    } on Object {
      guard?.markShardFailed(shardKey);
    } finally {
      guard?.releaseSpeculativeSlot();
    }
  }

  void _safeEmit(SearchState next) {
    if (!isClosed) emit(next);
  }

  static bool _matchesSource(
    String poemKey,
    PoemSourceFilter source,
    Set<String> editedCorpusKeys,
  ) {
    return switch (source) {
      PoemSourceFilter.all => true,
      PoemSourceFilter.my =>
        isUserPoemKey(poemKey) || editedCorpusKeys.contains(poemKey),
      PoemSourceFilter.library => !isUserPoemKey(poemKey),
    };
  }

  static bool _matchesLength(Poem poem, PoemLengthFilter filter) {
    if (filter == PoemLengthFilter.all) return true;
    return filter.matchesLineCount(
      resolvePoemLineCount(
        body: poem.body,
        storedLineCount: poem.lineCount,
        bodyDownloaded: poem.bodyDownloaded,
      ),
    );
  }

  static bool _matchesAuthor(Poem poem, String normalizedAuthor) {
    final names = normalizeForSearch(poem.authorNames);
    return names.split(',').any((part) => part.trim() == normalizedAuthor) ||
        names.contains(normalizedAuthor);
  }

  @override
  Future<void> close() async {
    _timer?.cancel();
    _prefetchTimer?.cancel();
    await _downloadSub?.cancel();
    return super.close();
  }
}
