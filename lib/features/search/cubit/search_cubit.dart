import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Scope selector for contextual search.
enum SearchScope {
  /// Search only inside enrolled poems and study chunks.
  study,

  /// Search across all active corpus languages.
  library,
}

/// Search states: exactly one is visible at a time.
sealed class SearchState {
  const SearchState();
}

/// No query entered yet.
class SearchInitial extends SearchState {
  const SearchInitial();
}

/// A query is in flight.
class SearchLoading extends SearchState {
  const SearchLoading();
}

/// Results for the latest settled query.
class SearchLoaded extends SearchState {
  const SearchLoaded(
    this.poems, {
    this.chunks = const <StudyChunkItem>[],
    this.scope = SearchScope.library,
    this.queryText = '',
    this.semanticActive = false,
  });

  /// Matching poems, at most the requested limit.
  final List<Poem> poems;

  /// Matching study chunks when searching in [SearchScope.study].
  final List<StudyChunkItem> chunks;

  /// Scope under which these results were fetched.
  final SearchScope scope;

  /// Query text that produced these results.
  final String queryText;

  /// True when results include offline semantic vector ranking.
  final bool semanticActive;

  bool get isEmpty => poems.isEmpty && chunks.isEmpty;
}

/// The latest query failed.
class SearchError extends SearchState {
  const SearchError(this.message);

  /// Human-readable failure.
  final String message;
}

/// Debounced as-you-type search supporting both Library and In-Study scopes.
class SearchCubit extends Cubit<SearchState> {
  SearchCubit(
    this._poetry, {
    this.study,
    this._debounce = const Duration(milliseconds: 300),
  }) : super(const SearchInitial());

  final PoetryRepository _poetry;
  final StudyRepository? study;
  final Duration _debounce;
  Timer? _timer;
  int _request = 0;

  /// Restarts the settle window for [query]; empty queries reset to initial.
  void query(
    String query,
    List<String> activeLanguages, {
    SearchScope scope = SearchScope.library,
  }) {
    _timer?.cancel();
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _request++;
      emit(const SearchInitial());
      return;
    }
    emit(const SearchLoading());
    final ticket = ++_request;
    _timer = Timer(_debounce, () async {
      try {
        final studyRepo = study;
        if (scope == SearchScope.study && studyRepo != null) {
          final lower = trimmed.toLowerCase();
          final allChunks = await studyRepo.studyChunks(limit: 200);
          final enrolledKeys = await studyRepo.studiedPoemKeys();
          final poemCache = <String, Poem?>{};
          Future<Poem?> resolvePoem(String key) async {
            if (poemCache.containsKey(key)) return poemCache[key];
            final poem = await _poetry.getPoemByKey(key);
            poemCache[key] = poem;
            return poem;
          }

          final matchedChunks = <StudyChunkItem>[];
          for (final row in allChunks) {
            final poem = await resolvePoem(row.poemKey);
            if (poem == null) continue;
            if (activeLanguages.isNotEmpty &&
                !activeLanguages.contains(poem.language)) {
              continue;
            }
            final haystack = '${row.excerpt} ${poem.title} ${poem.authorNames}'
                .toLowerCase();
            if (haystack.contains(lower)) {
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
          }

          final matchedPoems = <Poem>[];
          for (final key in enrolledKeys) {
            final poem = await resolvePoem(key);
            if (poem == null) continue;
            if (activeLanguages.isNotEmpty &&
                !activeLanguages.contains(poem.language)) {
              continue;
            }
            final haystack = '${poem.title} ${poem.authorNames} ${poem.body}'
                .toLowerCase();
            if (haystack.contains(lower)) {
              matchedPoems.add(poem);
            }
          }

          if (ticket == _request) {
            emit(
              SearchLoaded(
                matchedPoems,
                chunks: matchedChunks,
                scope: scope,
                queryText: trimmed,
              ),
            );
          }
          return;
        }

        final poems = await _poetry.searchPoems(query, activeLanguages);
        final semanticActive = _poetry.isSemanticSearchReady(activeLanguages);
        if (ticket == _request) {
          emit(
            SearchLoaded(
              poems,
              queryText: trimmed,
              semanticActive: semanticActive,
            ),
          );
        }
      } on Object catch (e) {
        if (ticket == _request) emit(SearchError(e.toString()));
      }
    });
  }

  @override
  Future<void> close() {
    _timer?.cancel();
    return super.close();
  }
}
