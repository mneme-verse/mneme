import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Search states: exactly one is visible at a time.
sealed class SearchState {
  const SearchState();
}

/// No query or author filter active.
class SearchInitial extends SearchState {
  const SearchInitial();
}

/// A query is in flight.
class SearchLoading extends SearchState {
  const SearchLoading();
}

/// Results for the latest settled query across Study, Authors, and Library.
class SearchLoaded extends SearchState {
  const SearchLoaded(
    this.poems, {
    this.studyPoems = const <Poem>[],
    this.chunks = const <StudyChunkItem>[],
    this.authors = const <AuthorListItem>[],
    this.queryText = '',
    this.studyOnly = false,
    this.customOnly = false,
    this.authorFilter,
    this.languageFilter,
    this.semanticActive = false,
  });

  /// Matching corpus (or custom-only) poems not already listed in [studyPoems].
  final List<Poem> poems;

  /// Matching enrolled poems from study.
  final List<Poem> studyPoems;

  /// Matching study chunks.
  final List<StudyChunkItem> chunks;

  /// Matching authors shown as filter chips when browsing without an author
  /// filter.
  final List<AuthorListItem> authors;

  /// Query text that produced these results.
  final String queryText;

  /// Whether results are restricted to enrolled study items.
  final bool studyOnly;

  /// Whether results are restricted to user-imported works.
  final bool customOnly;

  /// Active author filter, if any.
  final String? authorFilter;

  /// Active language filter, if any.
  final String? languageFilter;

  /// True when results include offline semantic vector ranking.
  final bool semanticActive;

  bool get isEmpty =>
      poems.isEmpty && studyPoems.isEmpty && chunks.isEmpty && authors.isEmpty;
}

/// The latest query failed.
class SearchError extends SearchState {
  const SearchError(this.message);

  /// Human-readable failure.
  final String message;
}

/// Debounced as-you-type unified search across Study chunks/poems, Authors,
/// and the full corpus.
class SearchCubit extends Cubit<SearchState> {
  SearchCubit(
    this._poetry, {
    this.study,
    this._debounce = const Duration(milliseconds: 250),
  }) : super(const SearchInitial());

  final PoetryRepository _poetry;
  final StudyRepository? study;
  final Duration _debounce;
  Timer? _timer;
  int _request = 0;

  /// Restarts the settle window for [query] and active filters.
  ///
  /// When [query], [authorFilter], and [customOnly] are empty/false, resets to
  /// [SearchInitial]. Pass `immediate: true` when toggling filters or clearing.
  void query(
    String query,
    List<String> activeLanguages, {
    bool studyOnly = false,
    bool customOnly = false,
    String? authorFilter,
    String? languageFilter,
    bool immediate = false,
  }) {
    _timer?.cancel();
    final trimmed = query.trim();
    if (trimmed.isEmpty && authorFilter == null && !customOnly) {
      _request++;
      emit(const SearchInitial());
      return;
    }

    final effectiveLanguages =
        languageFilter != null && activeLanguages.contains(languageFilter)
        ? <String>[languageFilter]
        : activeLanguages;

    emit(const SearchLoading());
    final ticket = ++_request;

    Future<void> run() => _execute(
      ticket: ticket,
      rawQuery: query,
      trimmed: trimmed,
      effectiveLanguages: effectiveLanguages,
      studyOnly: studyOnly,
      customOnly: customOnly,
      authorFilter: authorFilter,
      languageFilter: languageFilter,
    );

    if (immediate || _debounce == Duration.zero) {
      unawaited(run());
    } else {
      _timer = Timer(_debounce, () => unawaited(run()));
    }
  }

  Future<void> _execute({
    required int ticket,
    required String rawQuery,
    required String trimmed,
    required List<String> effectiveLanguages,
    required bool studyOnly,
    required bool customOnly,
    required String? authorFilter,
    required String? languageFilter,
  }) async {
    try {
      final normalizedQuery = normalizeForSearch(trimmed);
      final normalizedAuthor = authorFilter == null
          ? null
          : normalizeForSearch(authorFilter);

      final matchedChunks = <StudyChunkItem>[];
      final matchedStudyPoems = <Poem>[];

      final studyRepo = study;
      if (studyRepo != null) {
        final allChunks = await studyRepo.studyChunks(limit: 200);
        final enrolledKeys = await studyRepo.studiedPoemKeys();
        final poemCache = <String, Poem?>{};

        Future<Poem?> resolvePoem(String key) async {
          if (poemCache.containsKey(key)) return poemCache[key];
          final poem = await _poetry.getPoemByKey(key);
          poemCache[key] = poem;
          return poem;
        }

        for (final row in allChunks) {
          if (customOnly && !isUserPoemKey(row.poemKey)) continue;
          final poem = await resolvePoem(row.poemKey);
          if (poem == null) continue;
          if (effectiveLanguages.isNotEmpty &&
              !effectiveLanguages.contains(poem.language)) {
            continue;
          }
          if (normalizedAuthor != null &&
              !_matchesAuthor(poem, normalizedAuthor)) {
            continue;
          }
          if (normalizedQuery.isNotEmpty) {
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

        for (final key in enrolledKeys) {
          if (customOnly && !isUserPoemKey(key)) continue;
          final poem = await resolvePoem(key);
          if (poem == null) continue;
          if (effectiveLanguages.isNotEmpty &&
              !effectiveLanguages.contains(poem.language)) {
            continue;
          }
          if (normalizedAuthor != null &&
              !_matchesAuthor(poem, normalizedAuthor)) {
            continue;
          }
          if (normalizedQuery.isNotEmpty &&
              !_matchesPoem(poem, normalizedQuery)) {
            continue;
          }
          matchedStudyPoems.add(poem);
        }
      }

      if (ticket != _request) return;

      var matchedAuthors = const <AuthorListItem>[];
      var corpusPoems = const <Poem>[];
      var semanticActive = false;

      if (!studyOnly) {
        final studyKeySet = {for (final p in matchedStudyPoems) p.poemKey};
        if (customOnly) {
          final foundPoems = await _poetry.searchPoems(
            rawQuery,
            effectiveLanguages,
            customOnly: true,
          );
          corpusPoems = [
            for (final poem in foundPoems)
              if (!studyKeySet.contains(poem.poemKey) &&
                  (normalizedAuthor == null ||
                      _matchesAuthor(poem, normalizedAuthor)))
                poem,
          ];
        } else if (authorFilter != null) {
          if (trimmed.isEmpty) {
            final byAuthor = await _poetry.getPoemsByAuthor(
              authorFilter,
              language: languageFilter,
            );
            corpusPoems = [
              for (final poem in byAuthor)
                if ((effectiveLanguages.isEmpty ||
                        effectiveLanguages.contains(poem.language)) &&
                    !studyKeySet.contains(poem.poemKey))
                  poem,
            ];
          } else {
            final authorPoems = await _poetry.searchPoemsByAuthor(
              authorFilter,
              rawQuery,
              effectiveLanguages,
            );
            semanticActive = _poetry.isSemanticSearchReady(effectiveLanguages);
            corpusPoems = [
              for (final poem in authorPoems)
                if (!studyKeySet.contains(poem.poemKey)) poem,
            ];
          }
        } else {
          final foundAuthors = await _poetry.searchAuthors(
            trimmed,
            effectiveLanguages,
          );
          final recognized = await _poetry.recognizeAuthorInQuery(
            trimmed,
            effectiveLanguages,
          );
          if (ticket != _request) return;
          if (recognized != null) {
            final recognizedName = recognized.author.author.name;
            matchedAuthors = [
              recognized.author,
              for (final item in foundAuthors)
                if (item.author.name != recognizedName) item,
            ];
            var foundPoems = await _poetry.searchPoemsByAuthor(
              recognizedName,
              recognized.remainingQuery,
              effectiveLanguages,
            );
            if (foundPoems.isEmpty) {
              foundPoems = await _poetry.searchPoems(
                rawQuery,
                effectiveLanguages,
              );
            }
            semanticActive = _poetry.isSemanticSearchReady(effectiveLanguages);
            corpusPoems = [
              for (final poem in foundPoems)
                if (!studyKeySet.contains(poem.poemKey)) poem,
            ];
          } else {
            final foundPoems = await _poetry.searchPoems(
              rawQuery,
              effectiveLanguages,
            );
            semanticActive = _poetry.isSemanticSearchReady(effectiveLanguages);
            matchedAuthors = foundAuthors;
            corpusPoems = [
              for (final poem in foundPoems)
                if (!studyKeySet.contains(poem.poemKey)) poem,
            ];
          }
        }
      }

      if (ticket == _request) {
        _safeEmit(
          SearchLoaded(
            corpusPoems,
            studyPoems: matchedStudyPoems,
            chunks: matchedChunks,
            authors: matchedAuthors,
            queryText: trimmed,
            studyOnly: studyOnly,
            customOnly: customOnly,
            authorFilter: authorFilter,
            languageFilter: languageFilter,
            semanticActive: semanticActive,
          ),
        );
      }
    } on Object catch (e) {
      if (ticket == _request) _safeEmit(SearchError(e.toString()));
    }
  }

  void _safeEmit(SearchState next) {
    if (!isClosed) emit(next);
  }

  static bool _matchesAuthor(Poem poem, String normalizedAuthor) {
    final names = normalizeForSearch(poem.authorNames);
    return names.split(',').any((part) => part.trim() == normalizedAuthor) ||
        names.contains(normalizedAuthor);
  }

  static bool _matchesPoem(Poem poem, String normalizedQuery) {
    if (normalizeForSearch(poem.title).contains(normalizedQuery)) return true;
    final firstLine = poem.firstLine;
    if (firstLine != null &&
        normalizeForSearch(firstLine).contains(normalizedQuery)) {
      return true;
    }
    if (normalizeForSearch(poem.authorNames).contains(normalizedQuery)) {
      return true;
    }
    final alt = poem.altTitles;
    if (alt != null && normalizeForSearch(alt).contains(normalizedQuery)) {
      return true;
    }
    return normalizeForSearch(poem.body).contains(normalizedQuery);
  }

  @override
  Future<void> close() {
    _timer?.cancel();
    return super.close();
  }
}
