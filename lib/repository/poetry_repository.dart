import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:mneme/db/database.dart';
import 'package:mneme/db/poem_length.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/search/hybrid_ranker.dart';
import 'package:mneme/search/search_confidence.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mneme/search/vector_index.dart';

export 'package:mneme/search/search_confidence.dart';

/// Author entry decorated with its source corpus language.
class AuthorListItem {
  const AuthorListItem({required this.author, required this.language});

  final Author author;
  final String language;
}

/// Result of recognizing an author name embedded inside a free-text query.
class RecognizedAuthorQuery {
  const RecognizedAuthorQuery({
    required this.author,
    required this.remainingQuery,
  });

  final AuthorListItem author;
  final String remainingQuery;
}

/// Repository providing unified read access across one or more language
/// corpus databases and optional user-imported works in [StudyDatabase].
class PoetryRepository {
  /// Creates a single-database repository for [db].
  PoetryRepository(
    AppDatabase db, {
    String language = 'ru',
    Map<String, FtsDatabase>? ftsDatabases,
    this.semanticSearch,
    this.shardLoader,
    this.userPoemsDb,
  }) : _databases = <String, AppDatabase>{language: db},
       _ftsDatabases = ftsDatabases == null
           ? <String, FtsDatabase>{}
           : Map<String, FtsDatabase>.of(ftsDatabases),
       _defaultLanguage = language;

  /// Creates a multi-language repository backed by [databases] keyed by
  /// language code (e.g., `{'ru': ruDb, 'en': enDb}`).
  ///
  /// [databases] may be empty when the user skipped corpus downloads and uses
  /// only imported works in [userPoemsDb].
  PoetryRepository.multi(
    Map<String, AppDatabase> databases, {
    Map<String, FtsDatabase>? ftsDatabases,
    this.semanticSearch,
    this.shardLoader,
    this.userPoemsDb,
  }) : _databases = Map<String, AppDatabase>.of(databases),
       _ftsDatabases = ftsDatabases == null
           ? <String, FtsDatabase>{}
           : Map<String, FtsDatabase>.of(ftsDatabases),
       _defaultLanguage = databases.keys.firstOrNull ?? 'ru';

  final Map<String, AppDatabase> _databases;
  final Map<String, FtsDatabase> _ftsDatabases;
  String _defaultLanguage;
  final SemanticSearchService? semanticSearch;
  final CorpusShardLoader? shardLoader;
  final StudyDatabase? userPoemsDb;
  final Map<String, List<_IndexedAuthor>> _indexedAuthorsCache =
      <String, List<_IndexedAuthor>>{};
  final Map<FtsDatabase, bool> _ftsHasFirstLineCache = <FtsDatabase, bool>{};
  final Map<String, ({int count, int limit, List<PoemSortEntry> entries})>
  _defaultBrowseCache =
      <String, ({int count, int limit, List<PoemSortEntry> entries})>{};
  final Map<String, ({int count, List<PoemSortEntry> entries})>
  _sortEntriesCache = <String, ({int count, List<PoemSortEntry> entries})>{};

  // In-memory overlay of poem bodies already read from a shard while its
  // chunked background SQLite merge is still running.
  final Map<String, String> _pendingShardBodies = <String, String>{};
  final Map<String, Future<void>> _pendingOverlayReady =
      <String, Future<void>>{};
  final Map<String, Future<void>> _pendingShardMerges =
      <String, Future<void>>{};
  final StreamController<Set<String>> _downloadedPoemsController =
      StreamController<Set<String>>.broadcast();
  Future<void> _mergeQueue = Future<void>.value();

  /// Broadcast stream emitting sets of `poemKey`s whose bodies just became
  /// available locally (via overlay or committed shard merge).
  Stream<Set<String>> get onPoemsDownloaded =>
      _downloadedPoemsController.stream;

  void _emitDownloadedKeys(Iterable<String> keys) {
    if (_downloadedPoemsController.isClosed) return;
    final set = keys.toSet();
    if (set.isNotEmpty) {
      _downloadedPoemsController.add(set);
    }
  }

  static const _backgroundMergeChunkSize = 40;
  static const _backgroundMergePause = Duration(milliseconds: 16);
  static const _authorDownloadPause = Duration(milliseconds: 8);

  Poem _withBody(Poem poem, String body) => poem.copyWith(
    body: body,
    bodyDownloaded: true,
    lineCount: Value(
      resolvePoemLineCount(body: body, storedLineCount: poem.lineCount),
    ),
  );

  Poem _applyPendingBody(Poem poem) {
    if (poem.bodyDownloaded) return poem;
    final pending = _pendingShardBodies[poem.poemKey];
    if (pending == null) return poem;
    return _withBody(poem, pending);
  }

  /// Waits for any in-flight background shard merges to finish committing.
  Future<void> waitForPendingShardMerges() async {
    while (_pendingShardMerges.isNotEmpty) {
      await Future.wait(_pendingShardMerges.values.toList());
    }
  }

  static final RegExp _edgePunctPattern = RegExp(
    r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$',
    unicode: true,
  );
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _ftsTokenPattern = RegExp(
    r'[\p{L}\p{N}]+',
    unicode: true,
  );

  /// Active language codes backed by open databases.
  List<String> get activeLanguages => _databases.keys.toList(growable: false);

  /// Replaces the open language corpus databases in place and clears cached
  /// indexes derived from the previous set of databases.
  void updateDatabases(Map<String, AppDatabase> databases) {
    _databases
      ..clear()
      ..addAll(databases);
    _defaultLanguage = _databases.keys.firstOrNull ?? 'ru';
    _indexedAuthorsCache.clear();
    _defaultBrowseCache.clear();
    _sortEntriesCache.clear();
  }

  /// Attaches, replaces, or clears the L2 full-text index database for
  /// [language] in place so existing consumers immediately use it.
  void setFtsDatabase(String language, FtsDatabase? ftsDatabase) {
    final previous = _ftsDatabases.remove(language);
    if (previous != null) {
      _ftsHasFirstLineCache.remove(previous);
    }
    if (ftsDatabase != null) {
      _ftsDatabases[language] = ftsDatabase;
    }
  }

  /// True when offline semantic search can run for at least one of [languages].
  bool isSemanticSearchReady(List<String> languages) {
    final service = semanticSearch;
    if (service == null) return false;
    final entries = _entriesFor(
      languages,
      restrictToExisting: _databases.length > 1,
    );
    return service.isReadyForAny([for (final e in entries) e.key]);
  }

  Iterable<MapEntry<String, AppDatabase>> _entriesFor(
    List<String>? languages, {
    bool restrictToExisting = true,
  }) {
    if (languages == null || languages.isEmpty) {
      return _databases.entries;
    }
    final filtered = _databases.entries.where(
      (entry) => languages.contains(entry.key),
    );
    if (filtered.isNotEmpty || restrictToExisting) {
      return filtered;
    }
    return _databases.entries;
  }

  /// Search poems using FTS5 (BM25-ranked) and optional hybrid RRF fusion
  /// with offline semantic vector search.
  ///
  /// [query] is the search string; the last term becomes a prefix query
  /// (`Pus` matches `Pushkin`), so results narrow while typing.
  /// [activeLanguages] filters results by language code.
  /// When [customOnly] is `true`, only user-imported works are returned.
  Future<List<Poem>> searchPoems(
    String query,
    List<String> activeLanguages, {
    int limit = 20,
    int offset = 0,
    bool customOnly = false,
  }) async {
    final result = await searchPoemsWithConfidence(
      query,
      activeLanguages,
      limit: limit,
      offset: offset,
      customOnly: customOnly,
    );
    return result.poems;
  }

  /// Searches poems and also evaluates whether the query matches a single poem
  /// with very high confidence using BM25 and semantic similarity signals.
  Future<SearchPoemsResult> searchPoemsWithConfidence(
    String query,
    List<String> activeLanguages, {
    int limit = 20,
    int offset = 0,
    bool customOnly = false,
  }) async {
    final trimmed = query.trim();
    final fetchDepth = limit + offset;
    if (trimmed.isEmpty) {
      final userMatches = await _searchUserPoems(
        trimmed,
        activeLanguages,
        limit: fetchDepth,
        offset: 0,
      );
      if (customOnly) {
        return SearchPoemsResult(poems: _slicePage(userMatches, offset, limit));
      }
      final entries = _entriesFor(
        activeLanguages,
        restrictToExisting: _databases.length > 1,
      ).toList();
      if (entries.isEmpty) {
        return SearchPoemsResult(poems: _slicePage(userMatches, offset, limit));
      }
      List<Poem> corpusMatches;
      if (entries.length == 1) {
        final hits = await _searchInDbWithScores(
          entries.first.key,
          entries.first.value,
          trimmed,
          limit: fetchDepth,
          offset: 0,
        );
        corpusMatches = [for (final h in hits) h.poem];
      } else {
        final perDb = await Future.wait([
          for (final entry in entries)
            _searchInDbWithScores(
              entry.key,
              entry.value,
              trimmed,
              limit: fetchDepth,
              offset: 0,
            ),
        ]);
        corpusMatches = [for (final h in mergeLexicalHits(perDb)) h.poem];
      }
      corpusMatches = await _applyOverridesToPoems(corpusMatches);
      if (userMatches.isEmpty) {
        return SearchPoemsResult(
          poems: _slicePage(corpusMatches, offset, limit),
        );
      }
      final seen = <String>{};
      final combined = <Poem>[];
      for (final poem in [...userMatches, ...corpusMatches]) {
        if (seen.add(poem.poemKey)) {
          combined.add(poem);
        }
      }
      return SearchPoemsResult(poems: _slicePage(combined, offset, limit));
    }

    final candidateDepth = fetchDepth < 60 ? 60 : fetchDepth;
    if (customOnly) {
      final userHits = await _searchUserPoemsWithScores(
        trimmed,
        activeLanguages,
        limit: candidateDepth,
        offset: 0,
      );
      final userByKey = {for (final h in userHits) h.poem.poemKey: h.poem};
      final ranked = rankHybridResults(
        query: trimmed,
        lexicalHits: userHits,
        limit: fetchDepth,
      );
      final ordered = [
        for (final item in ranked)
          if (userByKey[item.poemKey] != null) userByKey[item.poemKey]!,
      ];
      return SearchPoemsResult(poems: _slicePage(ordered, offset, limit));
    }

    final entries = _entriesFor(
      activeLanguages,
      restrictToExisting: _databases.length > 1,
    ).toList();
    if (entries.isEmpty) {
      final userHits = await _searchUserPoemsWithScores(
        trimmed,
        activeLanguages,
        limit: candidateDepth,
        offset: 0,
      );
      final userByKey = {for (final h in userHits) h.poem.poemKey: h.poem};
      final ranked = rankHybridResults(
        query: trimmed,
        lexicalHits: userHits,
        limit: fetchDepth,
      );
      final ordered = [
        for (final item in ranked)
          if (userByKey[item.poemKey] != null) userByKey[item.poemKey]!,
      ];
      return SearchPoemsResult(poems: _slicePage(ordered, offset, limit));
    }

    final targetLanguages = [for (final e in entries) e.key];
    final useHybrid =
        isSemanticQueryEligible(trimmed) &&
        (semanticSearch?.isReadyForAny(targetLanguages) ?? false);

    final userFuture = _searchUserPoemsWithScores(
      trimmed,
      activeLanguages,
      limit: candidateDepth,
      offset: 0,
    );
    final ftsFuture = Future.wait([
      for (final entry in entries)
        _searchInDbWithScores(
          entry.key,
          entry.value,
          trimmed,
          limit: candidateDepth,
          offset: 0,
        ),
    ]);
    final semanticFuture = useHybrid
        ? semanticSearch!.search(
            trimmed,
            targetLanguages,
            limit: candidateDepth,
          )
        : null;

    final userHits = await userFuture;
    final perDb = await ftsFuture;
    final semanticHits = semanticFuture == null
        ? const <VectorSearchHit>[]
        : await semanticFuture;

    final poemsByKey = <String, Poem>{};
    for (final hit in userHits) {
      poemsByKey[hit.poem.poemKey] = hit.poem;
    }
    final corpusRawPoems = <Poem>[
      for (final list in perDb)
        for (final hit in list) hit.poem,
    ];
    final resolvedCorpusPoems = await _applyOverridesToPoems(corpusRawPoems);
    for (final poem in resolvedCorpusPoems) {
      poemsByKey[poem.poemKey] = poem;
    }

    final mergedLexicalHits = mergeLexicalHits([userHits, ...perDb]);
    final resolvedLexicalHits = <LexicalSearchHit>[
      for (final hit in mergedLexicalHits)
        LexicalSearchHit(
          poem: poemsByKey[hit.poem.poemKey] ?? hit.poem,
          bm25: hit.bm25,
          isRelaxed: hit.isRelaxed,
        ),
    ];

    final undownloadedKeys = <String>{
      for (final hit in resolvedLexicalHits)
        if (hit.poem.body.trim().isEmpty) hit.poem.poemKey,
    };
    final bodyPhraseMatchKeys = undownloadedKeys.isEmpty
        ? const <String>{}
        : await _findBodyPhraseMatchKeys(entries, trimmed, undownloadedKeys);

    final ranked = rankHybridResults(
      query: trimmed,
      lexicalHits: resolvedLexicalHits,
      semanticHits: semanticHits,
      bodyPhraseMatchKeys: bodyPhraseMatchKeys,
      limit: fetchDepth,
    );

    final missingKeys = <String>[
      for (final item in ranked)
        if (!poemsByKey.containsKey(item.poemKey)) item.poemKey,
      if (semanticHits.isNotEmpty &&
          !poemsByKey.containsKey(semanticHits.first.poemKey))
        semanticHits.first.poemKey,
    ];
    if (missingKeys.isNotEmpty) {
      final hydrated = await _loadPoemsByKeys(entries, missingKeys);
      final resolvedHydrated = await _applyOverridesToPoems(
        hydrated.values.toList(),
      );
      for (final poem in resolvedHydrated) {
        poemsByKey[poem.poemKey] = poem;
      }
    }

    final orderedPoems = <Poem>[
      for (final item in ranked)
        if (poemsByKey[item.poemKey] != null) poemsByKey[item.poemKey]!,
    ];

    final resolvedHighConfidence = selectHighConfidencePoem(
      SearchConfidenceSignal(
        query: trimmed,
        lexicalHits: resolvedLexicalHits,
        semanticHits: semanticHits,
        poemsByKey: poemsByKey,
      ),
    );

    return SearchPoemsResult(
      poems: _slicePage(orderedPoems, offset, limit),
      highConfidencePoem: resolvedHighConfidence,
    );
  }

  static List<Poem> _slicePage(List<Poem> items, int offset, int limit) {
    if (offset >= items.length || limit <= 0) return const <Poem>[];
    final end = offset + limit;
    return items.sublist(offset, end > items.length ? items.length : end);
  }

  /// Counts all poems matching [query] via FTS5 across [activeLanguages] and
  /// user-imported works without applying a result cap.
  Future<int> countSearchPoems(
    String query,
    List<String> activeLanguages,
  ) async {
    final searchTerm = _prefixTerm(query);
    if (searchTerm.isEmpty) return 0;

    final userCount = await _countUserPoems(searchTerm, activeLanguages);
    final entries = _entriesFor(
      activeLanguages,
      restrictToExisting: _databases.length > 1,
    ).toList();
    if (entries.isEmpty) return userCount;

    final perDbCounts = await Future.wait([
      for (final entry in entries)
        _countInDb(entry.key, entry.value, searchTerm),
    ]);
    return perDbCounts.fold<int>(userCount, (sum, count) => sum + count);
  }

  Future<int> _countUserPoems(
    String searchTerm,
    List<String> activeLanguages,
  ) async {
    final db = userPoemsDb;
    if (db == null) return 0;

    final hasLangFilter = activeLanguages.isNotEmpty;
    final langPlaceholders = hasLangFilter
        ? List.filled(activeLanguages.length, '?').join(', ')
        : '';
    final sql =
        'SELECT COUNT(*) AS total '
        'FROM user_poems '
        'JOIN user_poems_fts ON user_poems.id = user_poems_fts.rowid '
        'WHERE user_poems_fts MATCH ? '
        '${hasLangFilter ? 'AND user_poems.language IN '
                  '($langPlaceholders)' : ''}';
    final variables = <Variable<Object>>[
      Variable.withString(searchTerm),
      if (hasLangFilter)
        for (final lang in activeLanguages) Variable.withString(lang),
    ];
    final row = await db
        .customSelect(sql, variables: variables, readsFrom: {db.userPoems})
        .getSingle();
    return row.read<int>('total');
  }

  Future<int> _countInDb(
    String language,
    AppDatabase db,
    String searchTerm,
  ) async {
    final ftsDb = _ftsDatabases[language];
    if (ftsDb != null) {
      final rows = await ftsDb.select(
        'SELECT COUNT(*) AS total FROM poems_fts WHERE poems_fts MATCH ?',
        [searchTerm],
      );
      return (rows.first['total']! as num).toInt();
    }
    final row = await db
        .customSelect(
          'SELECT COUNT(*) AS total FROM poems_fts WHERE poems_fts MATCH ?',
          variables: [Variable.withString(searchTerm)],
          readsFrom: {db.poems},
        )
        .getSingle();
    return row.read<int>('total');
  }

  Future<List<Poem>> _searchUserPoems(
    String trimmedQuery,
    List<String> activeLanguages, {
    required int limit,
    required int offset,
  }) async {
    final hits = await _searchUserPoemsWithScores(
      trimmedQuery,
      activeLanguages,
      limit: limit,
      offset: offset,
    );
    return [for (final hit in hits) hit.poem];
  }

  Future<List<LexicalSearchHit>> _searchUserPoemsWithScores(
    String trimmedQuery,
    List<String> activeLanguages, {
    required int limit,
    required int offset,
  }) async {
    final db = userPoemsDb;
    if (db == null || limit <= 0) return const <LexicalSearchHit>[];

    if (trimmedQuery.isEmpty) {
      final query = db.select(db.userPoems);
      if (activeLanguages.isNotEmpty) {
        query.where((t) => t.language.isIn(activeLanguages));
      }
      query
        ..orderBy([(t) => OrderingTerm.desc(t.updatedAtMillis)])
        ..limit(limit, offset: offset);
      final rows = await query.get();
      return [
        for (final row in rows) LexicalSearchHit(poem: userPoemToPoem(row)),
      ];
    }

    final searchTerm = _prefixTerm(trimmedQuery);
    if (searchTerm.isEmpty) return const <LexicalSearchHit>[];

    final hasLangFilter = activeLanguages.isNotEmpty;
    final langPlaceholders = hasLangFilter
        ? List.filled(activeLanguages.length, '?').join(', ')
        : '';

    Future<List<LexicalSearchHit>> queryUserFts(
      String matchExpr, {
      required int queryLimit,
      required int queryOffset,
      bool isRelaxed = false,
    }) async {
      final sql =
          'SELECT user_poems.*, '
          'bm25(user_poems_fts, 10.0, 5.0, 1.0) AS bm25_score '
          'FROM user_poems '
          'JOIN user_poems_fts ON user_poems.id = user_poems_fts.rowid '
          'WHERE user_poems_fts MATCH ? '
          '${hasLangFilter ? 'AND user_poems.language IN '
                    '($langPlaceholders) ' : ''}'
          'ORDER BY bm25(user_poems_fts, 10.0, 5.0, 1.0), user_poems.id '
          'LIMIT ? OFFSET ?';
      final variables = <Variable<Object>>[
        Variable.withString(matchExpr),
        if (hasLangFilter)
          for (final lang in activeLanguages) Variable.withString(lang),
        Variable.withInt(queryLimit),
        Variable.withInt(queryOffset),
      ];
      final rows = await db
          .customSelect(sql, variables: variables, readsFrom: {db.userPoems})
          .get();
      return [
        for (final row in rows)
          LexicalSearchHit(
            poem: userPoemToPoem(db.userPoems.map(row.data)),
            bm25: (row.data['bm25_score'] as num?)?.toDouble(),
            isRelaxed: isRelaxed,
          ),
      ];
    }

    final strictHits = await queryUserFts(
      searchTerm,
      queryLimit: limit,
      queryOffset: offset,
    );
    if (offset != 0 ||
        strictHits.length >= 3 ||
        _hasStrongExactHit(trimmedQuery, strictHits)) {
      return strictHits;
    }

    final relaxedExprs = _buildRelaxedFtsExprs(trimmedQuery);
    if (relaxedExprs.isEmpty) return strictHits;

    final seen = {for (final h in strictHits) h.poem.poemKey};
    final combined = List<LexicalSearchHit>.of(strictHits);
    for (final expr in relaxedExprs) {
      final relaxedHits = await queryUserFts(
        expr,
        queryLimit: limit,
        queryOffset: 0,
        isRelaxed: true,
      );
      if (relaxedHits.isEmpty) continue;
      for (final hit in relaxedHits) {
        if (combined.length >= limit) break;
        if (seen.add(hit.poem.poemKey)) {
          combined.add(hit);
        }
      }
      break;
    }
    return combined;
  }

  Future<Set<String>> _findBodyPhraseMatchKeys(
    List<MapEntry<String, AppDatabase>> entries,
    String query,
    Set<String> candidateKeys,
  ) async {
    if (entries.isEmpty || candidateKeys.isEmpty) return const <String>{};
    final words = normalizedSearchWords(query);
    if (words.length < 2) return const <String>{};

    final foldedPhrase = words.join(' ');
    final origWords = [
      for (final m in _ftsTokenPattern.allMatches(query.toLowerCase()))
        m.group(0)!,
    ];
    final origPhrase = origWords.join(' ');
    final phraseExpr = origPhrase != foldedPhrase && origPhrase.isNotEmpty
        ? 'body : ("$foldedPhrase" OR "$origPhrase")'
        : 'body : "$foldedPhrase"';
    final candidates = candidateKeys.toList();
    final matched = <String>{};
    const chunkSize = 200;

    for (final entry in entries) {
      final ftsDb = _ftsDatabases[entry.key];
      if (ftsDb == null) continue;
      for (var i = 0; i < candidates.length; i += chunkSize) {
        final end = math.min(i + chunkSize, candidates.length);
        final chunk = candidates.sublist(i, end);
        final placeholders = List.filled(chunk.length, '?').join(', ');
        try {
          final rows = await ftsDb.select(
            'SELECT pi.poem_key FROM poems_fts '
            'JOIN poems_index pi ON pi.poem_id = poems_fts.rowid '
            'WHERE poems_fts MATCH ? AND pi.poem_key IN ($placeholders)',
            [phraseExpr, ...chunk],
          );
          for (final row in rows) {
            final key = row['poem_key'];
            if (key is String) matched.add(key);
          }
        } on Object {
          // Ignore legacy/malformed FTS tables and fall back to in-memory
          // classification.
        }
      }
    }

    return matched;
  }

  /// Merges per-database lexical hits by BM25 score when available, falling
  /// back to round-robin interleaving when all scores are null.
  @visibleForTesting
  static List<LexicalSearchHit> mergeLexicalHits(
    List<List<LexicalSearchHit>> perDb,
  ) {
    if (perDb.isEmpty) return const <LexicalSearchHit>[];
    if (perDb.length == 1) return perDb.first;
    final all = <LexicalSearchHit>[for (final list in perDb) ...list];
    final hasAnyScore = all.any((h) => h.bm25 != null);
    if (!hasAnyScore) {
      final merged = <LexicalSearchHit>[];
      final maxLen = perDb.fold<int>(
        0,
        (prev, list) => list.length > prev ? list.length : prev,
      );
      for (var i = 0; i < maxLen; i++) {
        for (final list in perDb) {
          if (i < list.length) merged.add(list[i]);
        }
      }
      return merged;
    }
    final indexed =
        [for (var i = 0; i < all.length; i++) (index: i, hit: all[i])]
          ..sort((a, b) {
            final aScore = a.hit.bm25;
            final bScore = b.hit.bm25;
            if (aScore != null && bScore != null) {
              final cmp = aScore.compareTo(bScore);
              if (cmp != 0) return cmp;
            } else if (aScore != null) {
              return -1;
            } else if (bScore != null) {
              return 1;
            }
            return a.index.compareTo(b.index);
          });
    return [for (final entry in indexed) entry.hit];
  }

  Future<Map<String, Poem>> _loadPoemsByKeys(
    List<MapEntry<String, AppDatabase>> entries,
    List<String> keys,
  ) async {
    final result = <String, Poem>{};
    if (keys.isEmpty) return result;
    for (final entry in entries) {
      final db = entry.value;
      final rows = await (db.select(
        db.poems,
      )..where((t) => t.poemKey.isIn(keys))).get();
      for (final poem in rows) {
        result.putIfAbsent(poem.poemKey, () => _applyPendingBody(poem));
      }
    }
    return result;
  }

  Future<bool> _ftsHasFirstLine(FtsDatabase ftsDb) async {
    final cached = _ftsHasFirstLineCache[ftsDb];
    if (cached != null) return cached;
    final rows = await ftsDb.select('PRAGMA table_info(poems_fts)');
    final hasFirstLine = rows.any((row) => row['name'] == 'first_line');
    _ftsHasFirstLineCache[ftsDb] = hasFirstLine;
    return hasFirstLine;
  }

  bool _hasStrongExactHit(String query, List<LexicalSearchHit> hits) {
    for (final hit in hits) {
      final tier = classifyExactMatch(query, hit.poem);
      if (tier == ExactMatchTier.exactTitle ||
          tier == ExactMatchTier.titlePrefix ||
          tier == ExactMatchTier.firstLine ||
          tier == ExactMatchTier.authorAndTitle) {
        return true;
      }
    }
    return false;
  }

  Future<List<LexicalSearchHit>> _searchMetadataInDb(
    AppDatabase db,
    String searchTerm, {
    required int limit,
  }) async {
    const sql = '''
      SELECT poems.*, bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0) AS bm25_score
      FROM poems
      JOIN poems_fts ON poems.id = poems_fts.rowid
      WHERE poems_fts MATCH ?
      ORDER BY COALESCE(poems.popularity, 0) DESC,
        bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0), poems.id
      LIMIT ?
    ''';
    final titleRows = await db
        .customSelect(
          sql,
          variables: [
            Variable.withString('{title alt_titles} : ($searchTerm)'),
            Variable.withInt(limit),
          ],
          readsFrom: {db.poems},
        )
        .get();
    final metaRows = await db
        .customSelect(
          sql,
          variables: [
            Variable.withString(
              '{title author_names alt_titles first_line} : ($searchTerm)',
            ),
            Variable.withInt(limit),
          ],
          readsFrom: {db.poems},
        )
        .get();

    final seen = <String>{};
    final hits = <LexicalSearchHit>[];
    for (final row in [...titleRows, ...metaRows]) {
      final poem = _applyPendingBody(db.poems.map(row.data));
      if (seen.add(poem.poemKey)) {
        hits.add(
          LexicalSearchHit(
            poem: poem,
            bm25: (row.data['bm25_score'] as num?)?.toDouble(),
          ),
        );
      }
    }
    return hits;
  }

  Future<List<LexicalSearchHit>> _runFtsQueryInDb(
    String language,
    AppDatabase db,
    String searchExpr, {
    required int limit,
    required int offset,
    bool isRelaxed = false,
  }) async {
    final ftsDb = _ftsDatabases[language];
    if (ftsDb != null) {
      final hasFirstLine = await _ftsHasFirstLine(ftsDb);
      final bm25Expr = hasFirstLine
          ? 'bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0)'
          : 'bm25(poems_fts, 10.0, 5.0, 1.0, 5.0)';
      final ftsRows = await ftsDb.select(
        'SELECT pi.poem_key, $bm25Expr AS bm25_score FROM poems_fts '
        'JOIN poems_index pi ON pi.poem_id = poems_fts.rowid '
        'WHERE poems_fts MATCH ? '
        'ORDER BY $bm25Expr, pi.poem_id '
        'LIMIT ? OFFSET ?',
        [searchExpr, limit, offset],
      );
      if (ftsRows.isEmpty) return const <LexicalSearchHit>[];
      final orderedKeys = [
        for (final row in ftsRows) row['poem_key']! as String,
      ];
      final scoresByKey = <String, double?>{
        for (final row in ftsRows)
          row['poem_key']! as String: (row['bm25_score'] as num?)?.toDouble(),
      };
      final byKey = await _loadPoemsByKeys([
        MapEntry(language, db),
      ], orderedKeys);
      return [
        for (final key in orderedKeys)
          if (byKey[key] != null)
            LexicalSearchHit(
              poem: byKey[key]!,
              bm25: scoresByKey[key],
              isRelaxed: isRelaxed,
            ),
      ];
    }

    const sql = '''
      SELECT poems.*, bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0) AS bm25_score
      FROM poems
      JOIN poems_fts ON poems.id = poems_fts.rowid
      WHERE poems_fts MATCH ?
      ORDER BY bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0), poems.id
      LIMIT ? OFFSET ?
    ''';

    final variables = [
      Variable.withString(searchExpr),
      Variable.withInt(limit),
      Variable.withInt(offset),
    ];

    final rows = await db
        .customSelect(sql, variables: variables, readsFrom: {db.poems})
        .get();

    return [
      for (final row in rows)
        LexicalSearchHit(
          poem: _applyPendingBody(db.poems.map(row.data)),
          bm25: (row.data['bm25_score'] as num?)?.toDouble(),
          isRelaxed: isRelaxed,
        ),
    ];
  }

  Future<List<LexicalSearchHit>> _searchInDbWithinKeysWithScores(
    String language,
    AppDatabase db,
    String trimmedQuery,
    Map<String, Poem> candidateByKey, {
    required int limit,
  }) async {
    final searchTerm = _prefixTerm(trimmedQuery);
    if (searchTerm.isEmpty || candidateByKey.isEmpty) {
      return const <LexicalSearchHit>[];
    }
    final keys = candidateByKey.keys.toList();
    const chunkSize = 200;
    final ftsDb = _ftsDatabases[language];

    Future<List<LexicalSearchHit>> runScoped(
      String matchExpr, {
      bool isRelaxed = false,
    }) async {
      final scored = <({String key, double? bm25})>[];
      if (ftsDb != null) {
        final hasFirstLine = await _ftsHasFirstLine(ftsDb);
        final bm25Expr = hasFirstLine
            ? 'bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0)'
            : 'bm25(poems_fts, 10.0, 5.0, 1.0, 5.0)';
        for (var i = 0; i < keys.length; i += chunkSize) {
          final end = math.min(i + chunkSize, keys.length);
          final chunk = keys.sublist(i, end);
          final placeholders = List.filled(chunk.length, '?').join(', ');
          final rows = await ftsDb.select(
            'SELECT pi.poem_key, $bm25Expr AS bm25_score FROM poems_fts '
            'JOIN poems_index pi ON pi.poem_id = poems_fts.rowid '
            'WHERE poems_fts MATCH ? AND pi.poem_key IN ($placeholders) '
            'ORDER BY $bm25Expr, pi.poem_id',
            [matchExpr, ...chunk],
          );
          for (final row in rows) {
            final key = row['poem_key']! as String;
            if (candidateByKey.containsKey(key)) {
              scored.add((
                key: key,
                bm25: (row['bm25_score'] as num?)?.toDouble(),
              ));
            }
          }
        }
      } else {
        for (var i = 0; i < keys.length; i += chunkSize) {
          final end = math.min(i + chunkSize, keys.length);
          final chunk = keys.sublist(i, end);
          final placeholders = List.filled(chunk.length, '?').join(', ');
          final rows = await db
              .customSelect(
                'SELECT poems.poem_key, '
                'bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0) AS bm25_score '
                'FROM poems '
                'JOIN poems_fts ON poems.id = poems_fts.rowid '
                'WHERE poems_fts MATCH ? AND poems.poem_key IN ($placeholders) '
                'ORDER BY bm25(poems_fts, 10.0, 5.0, 1.0, 5.0, 8.0), poems.id',
                variables: [
                  Variable.withString(matchExpr),
                  for (final k in chunk) Variable.withString(k),
                ],
                readsFrom: {db.poems},
              )
              .get();
          for (final row in rows) {
            final key = row.read<String>('poem_key');
            if (candidateByKey.containsKey(key)) {
              scored.add((
                key: key,
                bm25: (row.data['bm25_score'] as num?)?.toDouble(),
              ));
            }
          }
        }
      }
      scored.sort((a, b) {
        final aScore = a.bm25 ?? 0.0;
        final bScore = b.bm25 ?? 0.0;
        return aScore.compareTo(bScore);
      });
      final top = scored.length > limit ? scored.sublist(0, limit) : scored;
      return [
        for (final entry in top)
          LexicalSearchHit(
            poem: candidateByKey[entry.key]!,
            bm25: entry.bm25,
            isRelaxed: isRelaxed,
          ),
      ];
    }

    final strictHits = await runScoped(searchTerm);
    if (strictHits.length >= 3 ||
        _hasStrongExactHit(trimmedQuery, strictHits)) {
      return strictHits;
    }

    final relaxedExprs = _buildRelaxedFtsExprs(trimmedQuery);
    if (relaxedExprs.isEmpty) return strictHits;

    final seen = {for (final h in strictHits) h.poem.poemKey};
    final combined = List<LexicalSearchHit>.of(strictHits);
    for (final expr in relaxedExprs) {
      final relaxedHits = await runScoped(expr, isRelaxed: true);
      if (relaxedHits.isEmpty) continue;
      for (final hit in relaxedHits) {
        if (combined.length >= limit) break;
        if (seen.add(hit.poem.poemKey)) {
          combined.add(hit);
        }
      }
      break;
    }
    return combined;
  }

  Future<List<LexicalSearchHit>> _searchInDbWithScores(
    String language,
    AppDatabase db,
    String trimmedQuery, {
    required int limit,
    required int offset,
  }) async {
    if (trimmedQuery.isEmpty) {
      final rows = await (db.select(
        db.poems,
      )..limit(limit, offset: offset)).get();
      return [
        for (final row in rows) LexicalSearchHit(poem: _applyPendingBody(row)),
      ];
    }
    final rawTokens = [
      for (final m in _ftsTokenPattern.allMatches(trimmedQuery)) m.group(0)!,
    ];
    final searchTerm = _prefixTerm(trimmedQuery);
    if (rawTokens.isEmpty || searchTerm.isEmpty) {
      return const <LexicalSearchHit>[];
    }

    final ftsDb = _ftsDatabases[language];
    final isSingleChar = rawTokens.length == 1 && rawTokens.first.length == 1;
    if (ftsDb != null && isSingleChar) {
      return _searchMetadataInDb(db, searchTerm, limit: limit);
    }

    final primaryHits = await _runFtsQueryInDb(
      language,
      db,
      searchTerm,
      limit: limit,
      offset: offset,
    );

    List<LexicalSearchHit> strictHits;
    if (offset == 0) {
      final metaHits = await _searchMetadataInDb(db, searchTerm, limit: limit);
      final seen = <String>{for (final h in primaryHits) h.poem.poemKey};
      strictHits = [
        ...primaryHits,
        for (final hit in metaHits)
          if (seen.add(hit.poem.poemKey)) hit,
      ];
    } else {
      strictHits = primaryHits;
    }

    if (offset != 0 ||
        strictHits.length >= 3 ||
        _hasStrongExactHit(trimmedQuery, strictHits)) {
      return strictHits;
    }

    final relaxedExprs = _buildRelaxedFtsExprs(trimmedQuery);
    if (relaxedExprs.isEmpty) return strictHits;

    final seen = {for (final h in strictHits) h.poem.poemKey};
    final combined = List<LexicalSearchHit>.of(strictHits);
    for (final expr in relaxedExprs) {
      final relaxedHits = await _runFtsQueryInDb(
        language,
        db,
        expr,
        limit: limit,
        offset: 0,
        isRelaxed: true,
      );
      if (relaxedHits.isEmpty) continue;
      for (final hit in relaxedHits) {
        if (combined.length >= limit) break;
        if (seen.add(hit.poem.poemKey)) {
          combined.add(hit);
        }
      }
      break;
    }
    return combined;
  }

  /// Get a random poem from the active languages.
  Future<Poem?> getRandomPoem(List<String> activeLanguages) async {
    final entries = _entriesFor(activeLanguages, restrictToExisting: false);
    for (final entry in entries) {
      final db = entry.value;
      final poem =
          await (db.select(db.poems)
                ..orderBy([(t) => OrderingTerm.random()])
                ..limit(1))
              .getSingleOrNull();
      if (poem != null) return poem;
    }
    return null;
  }

  /// Get list of authors sorted by poem count (descending).
  Future<List<Author>> getAuthors({
    int limit = 20,
    int offset = 0,
    String? language,
  }) async {
    final items = await getAuthorItems(
      limit: limit,
      offset: offset,
      languages: language == null ? null : <String>[language],
    );
    return [for (final item in items) item.author];
  }

  static int _compareAuthorsByPopularity(AuthorListItem a, AuthorListItem b) {
    final popCmp = (b.author.popularity ?? 0).compareTo(
      a.author.popularity ?? 0,
    );
    if (popCmp != 0) return popCmp;
    return b.author.poemCount.compareTo(a.author.poemCount);
  }

  /// Get authors tagged with their source corpus language, sorted by popularity
  /// descending and then poem count descending.
  Future<List<AuthorListItem>> getAuthorItems({
    int limit = 20,
    int offset = 0,
    List<String>? languages,
  }) async {
    final entries = _entriesFor(languages).toList();
    if (entries.isEmpty) return const <AuthorListItem>[];
    if (entries.length == 1) {
      final entry = entries.first;
      final db = entry.value;
      final rows =
          await (db.select(db.authors)
                ..orderBy([
                  (t) => OrderingTerm(
                    expression: t.popularity,
                    mode: OrderingMode.desc,
                  ),
                  (t) => OrderingTerm(
                    expression: t.poemCount,
                    mode: OrderingMode.desc,
                  ),
                ])
                ..limit(limit, offset: offset))
              .get();
      return [
        for (final author in rows)
          AuthorListItem(author: author, language: entry.key),
      ];
    }

    final fetchCount = limit + offset;
    final lists = await Future.wait([
      for (final entry in entries)
        () async {
          final db = entry.value;
          final rows =
              await (db.select(db.authors)
                    ..orderBy([
                      (t) => OrderingTerm(
                        expression: t.popularity,
                        mode: OrderingMode.desc,
                      ),
                      (t) => OrderingTerm(
                        expression: t.poemCount,
                        mode: OrderingMode.desc,
                      ),
                    ])
                    ..limit(fetchCount))
                  .get();
          return [
            for (final author in rows)
              AuthorListItem(author: author, language: entry.key),
          ];
        }(),
    ]);
    final merged = [for (final list in lists) ...list]
      ..sort(_compareAuthorsByPopularity);
    if (offset >= merged.length) return const <AuthorListItem>[];
    final end = offset + limit;
    return merged.sublist(offset, end > merged.length ? merged.length : end);
  }

  Future<List<_IndexedAuthor>> _indexedAuthorsSorted(
    List<String> activeLanguages,
  ) async {
    final entries = _entriesFor(
      activeLanguages,
      restrictToExisting: _databases.length > 1,
    ).toList();
    if (entries.isEmpty) return const <_IndexedAuthor>[];

    final cacheKey = [for (final e in entries) e.key].join('\u0000');
    final cached = _indexedAuthorsCache[cacheKey];
    if (cached != null) return cached;

    final lists = await Future.wait([
      for (final entry in entries)
        () async {
          final db = entry.value;
          final rows =
              await (db.select(db.authors)..orderBy([
                    (t) => OrderingTerm(
                      expression: t.popularity,
                      mode: OrderingMode.desc,
                    ),
                    (t) => OrderingTerm(
                      expression: t.poemCount,
                      mode: OrderingMode.desc,
                    ),
                  ]))
                  .get();
          return [
            for (final author in rows)
              AuthorListItem(author: author, language: entry.key),
          ];
        }(),
    ]);

    final merged = [for (final list in lists) ...list]
      ..sort(_compareAuthorsByPopularity);

    final seen = <String>{};
    final indexed = <_IndexedAuthor>[];
    for (final item in merged) {
      if (!seen.add(item.author.name)) continue;
      final normalized = normalizeForSearch(item.author.name);
      final nameParts = normalizedSearchWords(item.author.name);
      indexed.add(
        _IndexedAuthor(
          item: item,
          normalizedName: normalized,
          nameParts: nameParts,
        ),
      );
    }
    _indexedAuthorsCache[cacheKey] = indexed;
    return indexed;
  }

  Future<List<AuthorListItem>> _userPoemAuthors(
    List<String> activeLanguages,
  ) async {
    final db = userPoemsDb;
    if (db == null) return const <AuthorListItem>[];
    final query = db.select(db.userPoems);
    if (activeLanguages.isNotEmpty) {
      query.where((t) => t.language.isIn(activeLanguages));
    }
    final rows = await query.get();
    final counts = <String, ({int count, String language})>{};
    for (final row in rows) {
      if (!isUserPoemKey(row.poemKey)) continue;
      for (final raw in row.authorNames.split(',')) {
        final name = raw.trim();
        if (name.isEmpty) continue;
        final prev = counts[name];
        counts[name] = (
          count: (prev?.count ?? 0) + 1,
          language: prev?.language ?? row.language,
        );
      }
    }
    var syntheticId = -1;
    final items = <AuthorListItem>[
      for (final entry in counts.entries)
        AuthorListItem(
          author: Author(
            id: syntheticId--,
            name: entry.key,
            poemCount: entry.value.count,
          ),
          language: entry.value.language,
        ),
    ]..sort((a, b) => b.author.poemCount.compareTo(a.author.poemCount));
    return items;
  }

  /// Searches authors across [activeLanguages] using `е`/`ё`- and
  /// diacritic-normalized substring and order-independent token-prefix
  /// matching, sorted by popularity/poem count descending and deduplicated by
  /// name.
  Future<List<AuthorListItem>> searchAuthors(
    String query,
    List<String> activeLanguages, {
    int limit = 8,
  }) async {
    final normalized = normalizeForSearch(query.trim());
    if (normalized.isEmpty) return const <AuthorListItem>[];
    final queryWords = normalizedSearchWords(normalized);

    final corpusAuthors = await _indexedAuthorsSorted(activeLanguages);
    final userAuthors = await _userPoemAuthors(activeLanguages);
    final seen = <String>{};
    final result = <AuthorListItem>[];

    for (final item in userAuthors) {
      final normName = normalizeForSearch(item.author.name);
      final nameParts = normalizedSearchWords(normName);
      if (_matchesAuthorName(normName, nameParts, normalized, queryWords) &&
          seen.add(item.author.name)) {
        result.add(item);
        if (result.length >= limit) return result;
      }
    }
    for (final entry in corpusAuthors) {
      if (_matchesAuthorName(
            entry.normalizedName,
            entry.nameParts,
            normalized,
            queryWords,
          ) &&
          seen.add(entry.item.author.name)) {
        result.add(entry.item);
        if (result.length >= limit) break;
      }
    }
    return result;
  }

  /// Counts all authors matching [query] across [activeLanguages] using
  /// `е`/`ё`- and diacritic-normalized substring and order-independent
  /// token-prefix matching, deduplicated by name without applying a result cap.
  Future<int> countSearchAuthors(
    String query,
    List<String> activeLanguages,
  ) async {
    final normalized = normalizeForSearch(query.trim());
    if (normalized.isEmpty) return 0;
    final queryWords = normalizedSearchWords(normalized);

    final corpusAuthors = await _indexedAuthorsSorted(activeLanguages);
    final userAuthors = await _userPoemAuthors(activeLanguages);
    final seen = <String>{};

    for (final item in userAuthors) {
      final normName = normalizeForSearch(item.author.name);
      final nameParts = normalizedSearchWords(normName);
      if (_matchesAuthorName(normName, nameParts, normalized, queryWords)) {
        seen.add(item.author.name);
      }
    }
    for (final entry in corpusAuthors) {
      if (_matchesAuthorName(
        entry.normalizedName,
        entry.nameParts,
        normalized,
        queryWords,
      )) {
        seen.add(entry.item.author.name);
      }
    }
    return seen.length;
  }

  /// Returns all authors across [activeLanguages] (combining built-in corpus
  /// authors and user-imported work authors), deduplicated by name and sorted
  /// by poem count descending.
  Future<List<AuthorListItem>> getAllAuthorItems(
    List<String> activeLanguages,
  ) async {
    final corpusAuthors = await _indexedAuthorsSorted(activeLanguages);
    final userAuthors = await _userPoemAuthors(activeLanguages);
    final byName = <String, AuthorListItem>{};
    for (final entry in corpusAuthors) {
      byName[entry.item.author.name] = entry.item;
    }
    for (final item in userAuthors) {
      final existing = byName[item.author.name];
      if (existing == null) {
        byName[item.author.name] = item;
      } else {
        byName[item.author.name] = AuthorListItem(
          author: Author(
            id: existing.author.id,
            name: existing.author.name,
            poemCount: existing.author.poemCount + item.author.poemCount,
            popularity: existing.author.popularity,
          ),
          language: existing.language,
        );
      }
    }
    return byName.values.toList()..sort(_compareAuthorsByPopularity);
  }

  /// Detects an author name (including inflected Russian surname cases and
  /// English possessives) inside a multi-word free-text [query].
  ///
  /// Returns `null` when fewer than two tokens are present, when every token
  /// belongs to the author's name, or when only an ambiguous common-word
  /// surname matches.
  Future<RecognizedAuthorQuery?> recognizeAuthorInQuery(
    String query,
    List<String> activeLanguages,
  ) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;
    final rawTokens = trimmed.split(_whitespacePattern);
    if (rawTokens.length < 2) return null;

    final normalizedTokens = [
      for (final token in rawTokens)
        normalizeForSearch(token.replaceAll(_edgePunctPattern, '')),
    ];

    final authors = await _indexedAuthorsSorted(activeLanguages);
    RecognizedAuthorQuery? best;
    var bestMatchCount = 0;

    for (final entry in authors) {
      if (_nonPersonAuthorNames.contains(entry.normalizedName)) continue;
      final nameParts = entry.nameParts;
      if (nameParts.isEmpty || nameParts.last.length < 3) continue;

      final surname = nameParts.last;
      final matchedIndices = <int>{};
      for (var i = 0; i < normalizedTokens.length; i++) {
        if (matchesAuthorToken(normalizedTokens[i], surname)) {
          matchedIndices.add(i);
        }
      }
      if (matchedIndices.isEmpty) continue;

      for (var i = 0; i < normalizedTokens.length; i++) {
        if (matchedIndices.contains(i)) continue;
        final token = normalizedTokens[i];
        if (token.length < 3) continue;
        for (var p = 0; p < nameParts.length - 1; p++) {
          if (matchesAuthorToken(token, nameParts[p])) {
            matchedIndices.add(i);
            break;
          }
        }
      }

      if (matchedIndices.length == rawTokens.length) return null;
      if (matchedIndices.length == 1 &&
          _ambiguousSurnameWords.contains(surname)) {
        continue;
      }
      if (matchedIndices.length == 1 && rawTokens.length >= 5) {
        final idx = matchedIndices.first;
        final isEdge = idx == 0 || idx == rawTokens.length - 1;
        final hasAdjacentCue =
            (idx > 0 && _poetryCueWords.contains(normalizedTokens[idx - 1])) ||
            (idx + 1 < normalizedTokens.length &&
                _poetryCueWords.contains(normalizedTokens[idx + 1]));
        if (!isEdge && !hasAdjacentCue) continue;
      }

      if (matchedIndices.length > bestMatchCount) {
        final remaining = [
          for (var i = 0; i < rawTokens.length; i++)
            if (!matchedIndices.contains(i)) rawTokens[i],
        ];
        bestMatchCount = matchedIndices.length;
        best = RecognizedAuthorQuery(
          author: entry.item,
          remainingQuery: remaining.join(' '),
        );
      }
    }
    return best;
  }

  /// Searches poems strictly scoped to [authorName] using FTS5, substring
  /// fallback, and optional hybrid RRF fusion with author-scoped semantic
  /// vector search.
  Future<List<Poem>> searchPoemsByAuthor(
    String authorName,
    String query,
    List<String> activeLanguages, {
    int limit = 30,
  }) async {
    final result = await searchPoemsByAuthorWithConfidence(
      authorName,
      query,
      activeLanguages,
      limit: limit,
    );
    return result.poems;
  }

  /// Searches poems scoped to [authorName] and evaluates whether the query
  /// matches a single poem with very high confidence.
  Future<SearchPoemsResult> searchPoemsByAuthorWithConfidence(
    String authorName,
    String query,
    List<String> activeLanguages, {
    int limit = 30,
  }) async {
    final entries = _entriesFor(
      activeLanguages,
      restrictToExisting: _databases.length > 1,
    ).toList();
    final filterLangs = entries.isNotEmpty
        ? [for (final e in entries) e.key]
        : activeLanguages;
    final byAuthor = await getPoemsByAuthor(
      authorName,
      language: filterLangs.length == 1 ? filterLangs.first : null,
    );
    final scoped = [
      for (final poem in byAuthor)
        if (filterLangs.isEmpty || filterLangs.contains(poem.language)) poem,
    ];
    return searchPoemsWithinCandidatesWithConfidence(
      scoped,
      query,
      activeLanguages,
      limit: limit,
    );
  }

  /// Searches within an explicit list of [candidates] using hybrid FTS5 +
  /// semantic ranking (when ready) plus token-matching fallback, and evaluates
  /// whether the query matches a single poem with very high confidence.
  Future<SearchPoemsResult> searchPoemsWithinCandidatesWithConfidence(
    List<Poem> candidates,
    String query,
    List<String> activeLanguages, {
    int limit = 30,
  }) async {
    if (candidates.isEmpty) {
      return const SearchPoemsResult(poems: <Poem>[]);
    }

    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return SearchPoemsResult(poems: candidates);
    }

    final entries = _entriesFor(
      activeLanguages,
      restrictToExisting: _databases.length > 1,
    ).toList();
    final filterLangs = entries.isNotEmpty
        ? [for (final e in entries) e.key]
        : activeLanguages;

    final candidateByKey = <String, Poem>{
      for (final poem in candidates) poem.poemKey: poem,
    };
    final candidateKeys = candidateByKey.keys.toSet();
    final candidateDepth = limit * 3 < 60 ? 60 : limit * 3;
    final targetLanguages = [for (final e in entries) e.key];

    final useSemantic =
        isSemanticQueryEligible(trimmed) &&
        targetLanguages.isNotEmpty &&
        (semanticSearch?.isReadyForAny(targetLanguages) ?? false);
    final ftsFuture = entries.isEmpty
        ? Future.value(const <List<LexicalSearchHit>>[])
        : Future.wait([
            for (final entry in entries)
              _searchInDbWithinKeysWithScores(
                entry.key,
                entry.value,
                trimmed,
                candidateByKey,
                limit: candidateDepth,
              ),
          ]);
    final userHitsFuture = _searchUserPoemsWithScores(
      trimmed,
      filterLangs,
      limit: candidateDepth,
      offset: 0,
    );
    final semanticFuture = useSemantic
        ? semanticSearch!.search(
            trimmed,
            targetLanguages,
            limit: candidateDepth,
            allowedPoemKeys: candidateKeys,
          )
        : null;
    final perDb = await ftsFuture;
    final userHits = await userHitsFuture;
    final semanticHits = semanticFuture == null
        ? const <VectorSearchHit>[]
        : await semanticFuture;
    final mergedHits = mergeLexicalHits([userHits, ...perDb]);
    final lexicalSeen = <String>{};
    final lexicalHits = <LexicalSearchHit>[];
    for (final hit in mergedHits) {
      final key = hit.poem.poemKey;
      if (candidateKeys.contains(key) && lexicalSeen.add(key)) {
        lexicalHits.add(
          LexicalSearchHit(
            poem: candidateByKey[key] ?? hit.poem,
            bm25: hit.bm25,
            isRelaxed: hit.isRelaxed,
          ),
        );
      }
    }

    final normalizedQuery = normalizeForSearch(trimmed);
    for (final poem in candidates) {
      if (!lexicalSeen.contains(poem.poemKey) &&
          _matchesPoemText(poem, normalizedQuery)) {
        lexicalSeen.add(poem.poemKey);
        lexicalHits.add(LexicalSearchHit(poem: poem));
      }
    }

    final undownloadedKeys = <String>{
      for (final hit in lexicalHits)
        if (hit.poem.body.trim().isEmpty) hit.poem.poemKey,
    };
    final bodyPhraseMatchKeys = undownloadedKeys.isEmpty || entries.isEmpty
        ? const <String>{}
        : await _findBodyPhraseMatchKeys(entries, trimmed, undownloadedKeys);

    final ranked = rankHybridResults(
      query: trimmed,
      lexicalHits: lexicalHits,
      semanticHits: semanticHits,
      bodyPhraseMatchKeys: bodyPhraseMatchKeys,
      limit: limit,
    );
    final highConfidencePoem = selectHighConfidencePoem(
      SearchConfidenceSignal(
        query: trimmed,
        lexicalHits: lexicalHits,
        semanticHits: semanticHits,
        poemsByKey: candidateByKey,
      ),
    );
    return SearchPoemsResult(
      poems: [
        for (final item in ranked)
          if (candidateByKey[item.poemKey] != null)
            candidateByKey[item.poemKey]!,
      ],
      highConfidencePoem: highConfidencePoem,
    );
  }

  /// Get metadata value by key.
  Future<String?> getMetadata(String key, {String? language}) async {
    if (_databases.isEmpty) return null;
    final db =
        _databases[language ?? _defaultLanguage] ?? _databases.values.first;
    final query = db.select(db.metadata)..where((t) => t.key.equals(key));
    final result = await query.getSingleOrNull();
    return result?.value;
  }

  /// Finds recitation passages matching the recognized words across active
  /// databases and user-imported works (or scoped to [language] when supplied).
  Future<List<RecitationCandidate>> findCandidatePassages(
    List<String> termKeys, {
    int limit = 5,
    String? language,
  }) async {
    final keys = termKeys.where((term) => term.trim().isNotEmpty).toList();
    if (keys.isEmpty) return [];
    final entries = _entriesFor(
      language == null ? null : <String>[language],
      restrictToExisting: false,
    ).toList();
    final userFuture = _findPassagesInUserDb(
      keys,
      limit: limit,
      language: language,
    );
    if (entries.isEmpty) {
      return userFuture;
    }
    final corpusFuture = entries.length == 1
        ? _findPassagesInDb(
            entries.first.key,
            entries.first.value,
            keys,
            limit: limit,
          )
        : Future.wait([
            for (final entry in entries)
              _findPassagesInDb(entry.key, entry.value, keys, limit: limit),
          ]).then((perDb) => [for (final list in perDb) ...list]);
    final userHits = await userFuture;
    final corpusHits = await corpusFuture;
    final overrideKeys = await _overriddenCorpusKeys();
    final filteredCorpus = overrideKeys.isEmpty
        ? corpusHits
        : [
            for (final hit in corpusHits)
              if (!overrideKeys.contains(hit.poemKey)) hit,
          ];
    if (userHits.isEmpty) return filteredCorpus.take(limit).toList();
    return [...userHits, ...filteredCorpus].take(limit).toList();
  }

  Future<List<RecitationCandidate>> _findPassagesInUserDb(
    List<String> keys, {
    required int limit,
    String? language,
  }) async {
    final db = userPoemsDb;
    if (db == null || limit <= 0) return const <RecitationCandidate>[];
    final tailStart = keys.length - 8 < 4 ? 4 : keys.length - 8;
    final selected = <String>[];
    for (final term in [
      ...keys.take(4),
      if (keys.length > 4) ...keys.sublist(tailStart),
    ]) {
      if (!selected.contains(term)) {
        selected.add(term);
      }
    }
    final long4 = selected.where((term) => term.length >= 4).toList();
    final long3 = selected.where((term) => term.length >= 3).toList();
    final pool = long4.length >= 2
        ? long4
        : (long3.length >= 2 ? long3 : selected);
    final ranked = [...pool]..sort((a, b) => b.length.compareTo(a.length));

    if (ranked.length >= 2) {
      final top = ranked.take(4).toList();
      final pairs = [
        for (var i = 0; i < top.length; i++)
          for (var j = i + 1; j < top.length; j++)
            '(${_quoteFtsTerm(top[i])} AND ${_quoteFtsTerm(top[j])})',
      ];
      final staged = await _queryUserPassages(
        db,
        pairs.join(' OR '),
        limit,
        language: language,
      );
      if (staged.isNotEmpty) return staged;
    }

    final fallback = [...selected]
      ..sort((a, b) => b.length.compareTo(a.length));
    final terms = fallback.take(6).map(_quoteFtsTerm).join(' OR ');
    return _queryUserPassages(db, terms, limit, language: language);
  }

  Future<List<RecitationCandidate>> _queryUserPassages(
    StudyDatabase db,
    String matchExpression,
    int limit, {
    String? language,
  }) async {
    final hasLang = language != null && language.isNotEmpty;
    final sql =
        '''
      WITH hits AS (
        SELECT rowid, rank
        FROM user_passages_fts
        WHERE user_passages_fts MATCH ?
        ORDER BY rank
        LIMIT ?
      )
      SELECT p.id AS passage_id, p.user_poem_id, p.start_token, p.end_token,
        u.poem_key, u.title, u.author_names, u.body
      FROM hits
      JOIN user_poem_passages p ON p.id = hits.rowid
      JOIN user_poems u ON u.id = p.user_poem_id
      ${hasLang ? 'WHERE u.language = ?' : ''}
      ORDER BY hits.rank, p.id
    ''';
    final rows = await db
        .customSelect(
          sql,
          variables: [
            Variable.withString(matchExpression),
            Variable.withInt(limit),
            if (hasLang) Variable.withString(language),
          ],
          readsFrom: {db.userPoems, db.userPoemPassages},
        )
        .get();
    return [
      for (final row in rows)
        RecitationCandidate(
          passageId: -row.read<int>('passage_id'),
          poemId: -row.read<int>('user_poem_id'),
          poemKey: row.read<String>('poem_key'),
          poemTitle: row.read<String>('title'),
          poemAuthorNames: row.read<String>('author_names'),
          poemBody: row.read<String>('body'),
          startToken: row.read<int>('start_token'),
          endToken: row.read<int>('end_token'),
        ),
    ];
  }

  Future<List<RecitationCandidate>> _findPassagesInDb(
    String language,
    AppDatabase db,
    List<String> keys, {
    required int limit,
  }) async {
    final tailStart = keys.length - 8 < 4 ? 4 : keys.length - 8;
    final selected = <String>[];
    for (final term in [
      ...keys.take(4),
      if (keys.length > 4) ...keys.sublist(tailStart),
    ]) {
      if (!selected.contains(term)) {
        selected.add(term);
      }
    }

    final long4 = selected.where((term) => term.length >= 4).toList();
    final long3 = selected.where((term) => term.length >= 3).toList();
    final pool = long4.length >= 2
        ? long4
        : (long3.length >= 2 ? long3 : selected);
    final ranked = [...pool]..sort((a, b) => b.length.compareTo(a.length));

    if (ranked.length >= 2) {
      final top = ranked.take(4).toList();
      final pairs = [
        for (var i = 0; i < top.length; i++)
          for (var j = i + 1; j < top.length; j++)
            '(${_quoteFtsTerm(top[i])} AND ${_quoteFtsTerm(top[j])})',
      ];
      final staged = await _queryPassages(
        language,
        db,
        pairs.join(' OR '),
        limit,
        isStrongPassageMatch: keys.length >= 3,
      );
      if (staged.isNotEmpty) return staged;
    }

    final fallback = [...selected]
      ..sort((a, b) => b.length.compareTo(a.length));
    final terms = fallback.take(6).map(_quoteFtsTerm).join(' OR ');
    return _queryPassages(language, db, terms, limit);
  }

  String _quoteFtsTerm(String term) => '"${term.replaceAll('"', '""')}"';

  Future<List<RecitationCandidate>> _queryPassages(
    String language,
    AppDatabase db,
    String matchExpression,
    int limit, {
    bool isStrongPassageMatch = false,
  }) async {
    final ftsDb = _ftsDatabases[language];
    if (ftsDb != null) {
      final rows = await ftsDb.select(
        '''
        WITH hits AS (
          SELECT rowid, rank FROM passages_fts
          WHERE passages_fts MATCH ? ORDER BY rank LIMIT ?
        )
        SELECT p.id AS passage_id, p.poem_id, p.poem_key,
          p.start_token, p.end_token, hits.rank AS fts_rank
        FROM hits JOIN poem_passages p ON p.id = hits.rowid
        ORDER BY hits.rank, p.id
        ''',
        [matchExpression, limit],
      );
      if (rows.isEmpty) return const <RecitationCandidate>[];
      final poemKeys = [for (final row in rows) row['poem_key']! as String];
      final byKey = await _loadPoemsByKeys([MapEntry(language, db)], poemKeys);
      final candidates = <RecitationCandidate>[];
      for (final row in rows) {
        final key = row['poem_key']! as String;
        final poem = byKey[key];
        if (poem == null) continue;
        candidates.add(
          RecitationCandidate(
            passageId: row['passage_id']! as int,
            poemId: poem.id,
            poemKey: poem.poemKey,
            poemTitle: poem.title,
            poemAuthorNames: poem.authorNames,
            poemBody: poem.body,
            startToken: row['start_token']! as int,
            endToken: row['end_token']! as int,
            bodyDownloaded: poem.bodyDownloaded,
            shardId: poem.shardId,
            language: poem.language,
            isStrongPassageMatch: isStrongPassageMatch,
            ftsRank: (row['fts_rank'] as num?)?.toDouble(),
          ),
        );
      }
      return candidates;
    }

    const sql = '''
      WITH hits AS (
        SELECT rowid, rank
        FROM passages_fts
        WHERE passages_fts MATCH ?
        ORDER BY rank
        LIMIT ?
      )
      SELECT p.id AS passage_id, p.poem_id, p.start_token, p.end_token,
        hits.rank AS fts_rank,
        poems.poem_key, poems.title, poems.author_names, poems.body,
        poems.body_downloaded, poems.shard_id, poems.language
      FROM hits
      JOIN poem_passages p ON p.id = hits.rowid
      JOIN poems ON poems.id = p.poem_id
      ORDER BY hits.rank, p.id
    ''';
    final rows = await db
        .customSelect(
          sql,
          variables: [
            Variable.withString(matchExpression),
            Variable.withInt(limit),
          ],
          readsFrom: {db.poems, db.poemPassages},
        )
        .get();
    return [
      for (final row in rows)
        () {
          final poemKey = row.read<String>('poem_key');
          final dbDownloaded = row.read<int>('body_downloaded') != 0;
          final pendingBody = dbDownloaded
              ? null
              : _pendingShardBodies[poemKey];
          return RecitationCandidate(
            passageId: row.read<int>('passage_id'),
            poemId: row.read<int>('poem_id'),
            poemKey: poemKey,
            poemTitle: row.read<String>('title'),
            poemAuthorNames: row.read<String>('author_names'),
            poemBody: pendingBody ?? row.read<String>('body'),
            startToken: row.read<int>('start_token'),
            endToken: row.read<int>('end_token'),
            bodyDownloaded: dbDownloaded || pendingBody != null,
            shardId: row.readNullable<String>('shard_id'),
            language: row.read<String>('language'),
            isStrongPassageMatch: isStrongPassageMatch,
            ftsRank: row.readNullable<double>('fts_rank'),
          );
        }(),
    ];
  }

  /// Ensures [poem]'s body and recitation passages are available immediately
  /// (using an in-memory overlay when backed by a shard) while merging the full
  /// shard into SQLite in chunked background transactions.
  ///
  /// Set [awaitMerge] to `true` when callers require the rows to be committed
  /// to SQLite before returning.
  Future<Poem?> ensurePoemBodyLoaded(
    Poem poem, {
    String? language,
    bool awaitMerge = false,
  }) async {
    if (poem.bodyDownloaded) return poem;
    final loader = shardLoader;
    final shardId = poem.shardId;
    if (loader == null || shardId == null || shardId.isEmpty) return poem;

    final lang =
        language ??
        (_databases.containsKey(poem.language)
            ? poem.language
            : await languageOfPoem(poem));
    final db = _databases[lang];
    if (db == null) return poem;

    final mergeKey = '$lang/$shardId';
    final cachedBody = _pendingShardBodies[poem.poemKey];
    if (cachedBody != null) {
      if (awaitMerge) {
        await _pendingShardMerges[mergeKey];
      }
      return _withBody(poem, cachedBody);
    }

    final pendingOverlay = _pendingOverlayReady[mergeKey];
    if (pendingOverlay != null) {
      return _resolveAfterOverlay(
        poem,
        lang: lang,
        mergeKey: mergeKey,
        overlayReady: pendingOverlay,
        awaitMerge: awaitMerge,
      );
    }

    final includePassages = !_ftsDatabases.containsKey(lang);

    if (loader is ProgressiveShardLoader) {
      final handle = await loader.openShardForPoem(
        language: lang,
        shardId: shardId,
        priorityPoemKey: poem.poemKey,
        includePassages: includePassages,
      );
      if (handle == null) return poem;

      final existingOverlay = _pendingOverlayReady[mergeKey];
      if (existingOverlay != null) {
        await handle.dispose();
        return _resolveAfterOverlay(
          poem,
          lang: lang,
          mergeKey: mergeKey,
          overlayReady: existingOverlay,
          awaitMerge: awaitMerge,
        );
      }

      final priorityBody = handle.priorityBody;
      if (priorityBody != null) {
        _pendingShardBodies[poem.poemKey] = priorityBody;
        _emitDownloadedKeys([poem.poemKey]);
      }
      final mergeFuture = _scheduleBackgroundShardMerge(
        mergeKey: mergeKey,
        db: db,
        includePassages: includePassages,
        readPayload: handle.readRemaining,
        onMerged: handle.cleanupRawCache,
        onDispose: handle.dispose,
      );
      if (awaitMerge) {
        await mergeFuture;
      }
      if (priorityBody != null) {
        return _withBody(poem, priorityBody);
      }
      await mergeFuture;
      return (await getPoemByKey(poem.poemKey, language: lang)) ?? poem;
    }

    final payload = await loader.loadShard(language: lang, shardId: shardId);
    if (payload == null || payload.isEmpty) return poem;

    String? matchedBody;
    for (final entry in payload.poemBodies) {
      _pendingShardBodies[entry.poemKey] = entry.body;
      if (entry.poemKey == poem.poemKey) {
        matchedBody = entry.body;
      }
    }
    _emitDownloadedKeys([
      for (final entry in payload.poemBodies) entry.poemKey,
    ]);
    final mergeFuture = _scheduleBackgroundShardMerge(
      mergeKey: mergeKey,
      db: db,
      includePassages: includePassages,
      readPayload: () async => payload,
      overlayAlreadyPopulated: true,
    );
    if (awaitMerge) {
      await mergeFuture;
    }
    if (matchedBody != null) {
      return _withBody(poem, matchedBody);
    }
    await mergeFuture;
    return (await getPoemByKey(poem.poemKey, language: lang)) ?? poem;
  }

  Future<Poem> _resolveAfterOverlay(
    Poem poem, {
    required String lang,
    required String mergeKey,
    required Future<void> overlayReady,
    required bool awaitMerge,
  }) async {
    await overlayReady;
    final overlayBody = _pendingShardBodies[poem.poemKey];
    if (overlayBody != null) {
      if (awaitMerge) {
        await _pendingShardMerges[mergeKey];
      }
      return _withBody(poem, overlayBody);
    }
    await _pendingShardMerges[mergeKey];
    return (await getPoemByKey(poem.poemKey, language: lang)) ?? poem;
  }

  Future<void> _scheduleBackgroundShardMerge({
    required String mergeKey,
    required AppDatabase db,
    required bool includePassages,
    required Future<ShardPayload> Function() readPayload,
    Future<void> Function()? onMerged,
    Future<void> Function()? onDispose,
    bool overlayAlreadyPopulated = false,
  }) {
    final existing = _pendingShardMerges[mergeKey];
    if (existing != null) return existing;

    final overlayCompleter = Completer<void>();
    _pendingOverlayReady[mergeKey] = overlayCompleter.future;

    late final Future<void> mergeFuture;
    mergeFuture = () async {
      ShardPayload payload;
      try {
        payload = await readPayload();
        if (!overlayAlreadyPopulated) {
          for (final entry in payload.poemBodies) {
            _pendingShardBodies[entry.poemKey] = entry.body;
          }
          _emitDownloadedKeys([
            for (final entry in payload.poemBodies) entry.poemKey,
          ]);
        }
      } on Object {
        await onDispose?.call();
        if (!overlayCompleter.isCompleted) {
          overlayCompleter.complete();
        }
        return;
      } finally {
        if (!overlayCompleter.isCompleted) {
          overlayCompleter.complete();
        }
      }

      if (payload.isEmpty) {
        await onDispose?.call();
        return;
      }

      final dbTask = _mergeQueue.then((_) async {
        try {
          await db.mergeShardData(
            poemBodies: payload.poemBodies,
            passages: includePassages ? payload.passages : const [],
            chunkSize: _backgroundMergeChunkSize,
            chunkPause: _backgroundMergePause,
            includePassages: includePassages,
            onBodiesChunkCommitted: (persistedKeys) {
              persistedKeys.forEach(_pendingShardBodies.remove);
              _sortEntriesCache.clear();
            },
          );
          if (onMerged != null) {
            try {
              await onMerged();
            } on Object {
              // Cache cleanup is best-effort after commit succeeds.
            }
          }
        } on Object {
          // Database may close during teardown or language switch.
        }
      });
      _mergeQueue = dbTask;
      await dbTask;
    }();

    _pendingShardMerges[mergeKey] = mergeFuture;
    unawaited(
      mergeFuture.whenComplete(() {
        if (identical(_pendingShardMerges[mergeKey], mergeFuture)) {
          unawaited(_pendingShardMerges.remove(mergeKey));
        }
        if (identical(
          _pendingOverlayReady[mergeKey],
          overlayCompleter.future,
        )) {
          unawaited(_pendingOverlayReady.remove(mergeKey));
        }
      }),
    );
    return mergeFuture;
  }

  /// Downloads and merges all missing shards for [authorName].
  ///
  /// When [language] is provided, only that language is downloaded. Otherwise
  /// [languages] (or all open databases) are scanned. When [isCancelled]
  /// returns `true` before a shard begins, remaining shards are skipped.
  ///
  /// Returns the number of newly downloaded shards merged.
  Future<int> downloadAuthorPoems(
    String authorName, {
    String? language,
    List<String>? languages,
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final loader = shardLoader;
    if (loader == null) return 0;

    final List<String> targetLanguages;
    if (language != null && language.isNotEmpty) {
      targetLanguages = _databases.containsKey(language)
          ? <String>[language]
          : const <String>[];
    } else if (languages != null && languages.isNotEmpty) {
      targetLanguages = [
        for (final lang in languages)
          if (_databases.containsKey(lang)) lang,
      ];
    } else {
      targetLanguages = _databases.keys.toList(growable: false);
    }
    if (targetLanguages.isEmpty) return 0;

    Future<List<({String language, String shardId})>> collectMissing() async {
      final result = <({String language, String shardId})>[];
      final seen = <String>{};
      for (final lang in targetLanguages) {
        final poems = await getPoemsByAuthor(authorName, language: lang);
        for (final poem in poems) {
          final shardId = poem.shardId;
          if (!poem.bodyDownloaded && shardId != null && shardId.isNotEmpty) {
            final key = '$lang/$shardId';
            if (seen.add(key)) {
              result.add((language: lang, shardId: shardId));
            }
          }
        }
      }
      result.sort((a, b) {
        final byLang = a.language.compareTo(b.language);
        return byLang != 0 ? byLang : a.shardId.compareTo(b.shardId);
      });
      return result;
    }

    final initialShards = <String>{};
    for (final lang in targetLanguages) {
      final poems = await getPoemsByAuthor(authorName, language: lang);
      for (final poem in poems) {
        final shardId = poem.shardId;
        if (shardId != null && shardId.isNotEmpty) {
          initialShards.add('$lang/$shardId');
        }
      }
    }
    final inFlight = <Future<void>>[
      for (final key in initialShards) ?_pendingShardMerges[key],
    ];
    if (inFlight.isNotEmpty) {
      await Future.wait(inFlight);
    }

    final neededShards = await collectMissing();
    if (neededShards.isEmpty) return 0;

    onProgress?.call(0, neededShards.length);
    var completed = 0;
    for (final item in neededShards) {
      if (isCancelled?.call() ?? false) break;
      final lang = item.language;
      final shardId = item.shardId;
      final db = _databases[lang];
      if (db == null) continue;
      final includePassages = !_ftsDatabases.containsKey(lang);
      final pending = _pendingShardMerges['$lang/$shardId'];
      if (pending != null) {
        await pending;
        completed++;
        onProgress?.call(completed, neededShards.length);
        continue;
      }
      final payload = await loader.loadShard(language: lang, shardId: shardId);
      if (payload == null) {
        continue;
      }
      if (!payload.isEmpty) {
        await db.mergeShardData(
          poemBodies: payload.poemBodies,
          passages: includePassages ? payload.passages : const [],
          chunkSize: _backgroundMergeChunkSize,
          chunkPause: _authorDownloadPause,
          includePassages: includePassages,
          onBodiesChunkCommitted: (persistedKeys) {
            persistedKeys.forEach(_pendingShardBodies.remove);
            _sortEntriesCache.clear();
          },
        );
        _emitDownloadedKeys([
          for (final entry in payload.poemBodies) entry.poemKey,
        ]);
        if (loader is ProgressiveShardLoader) {
          try {
            await loader.cleanupShardCache(language: lang, shardId: shardId);
          } on Object {
            // Best-effort raw cache cleanup after successful merge.
          }
        }
      }
      completed++;
      onProgress?.call(completed, neededShards.length);
    }
    return completed;
  }

  /// Returns downloaded/total poem counts across active databases (or scoped
  /// to [language]).
  Future<({int downloaded, int total})> downloadStats({
    String? language,
  }) async {
    final entries = _entriesFor(
      language == null ? null : <String>[language],
      restrictToExisting: false,
    );
    var downloaded = 0;
    var total = 0;
    final pendingKeysJson = _pendingShardBodies.isEmpty
        ? null
        : json.encode(_pendingShardBodies.keys.toList());
    for (final entry in entries) {
      final row = await entry.value
          .customSelect(
            'SELECT '
            'COALESCE(SUM(CASE WHEN body_downloaded = 1 THEN 1 ELSE 0 END), 0)'
            ' AS downloaded, '
            'COUNT(*) AS total FROM poems',
            readsFrom: {entry.value.poems},
          )
          .getSingle();
      downloaded += row.read<int>('downloaded');
      total += row.read<int>('total');

      if (pendingKeysJson != null) {
        final pendingRow = await entry.value
            .customSelect(
              'SELECT COUNT(*) AS pending FROM poems '
              'WHERE body_downloaded = 0 '
              'AND poem_key IN (SELECT value FROM json_each(?))',
              variables: [Variable.withString(pendingKeysJson)],
              readsFrom: {entry.value.poems},
            )
            .getSingle();
        downloaded += pendingRow.read<int>('pending');
      }
    }
    return (downloaded: downloaded, total: total);
  }

  /// True when at least one poem in [activeLanguages] (or across all active
  /// databases when empty) has not been downloaded offline yet.
  Future<bool> hasUndownloadedPoems(List<String> activeLanguages) async {
    if (activeLanguages.isEmpty) {
      final stats = await downloadStats();
      return stats.downloaded < stats.total;
    }
    for (final lang in activeLanguages) {
      final stats = await downloadStats(language: lang);
      if (stats.downloaded < stats.total) return true;
    }
    return false;
  }

  /// Returns downloaded/total poem counts for [authorName].
  Future<({int downloaded, int total})> authorDownloadStats(
    String authorName, {
    String? language,
  }) async {
    final poems = await getPoemsByAuthor(authorName, language: language);
    final downloaded = poems.where((p) => p.bodyDownloaded).length;
    return (downloaded: downloaded, total: poems.length);
  }

  Poem _applyUserOverride(Poem corpus, UserPoem override) {
    return corpus.copyWith(
      title: override.title,
      authorNames: override.authorNames,
      body: override.body,
      year: Value(override.year),
      contentHash: override.contentHash,
      bodyDownloaded: true,
      firstLine: const Value(null),
    );
  }

  Future<UserPoem?> _getUserOverride(String poemKey) async {
    final db = userPoemsDb;
    if (db == null) return null;
    return (db.select(
      db.userPoems,
    )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
  }

  Future<Map<String, UserPoem>> _getUserOverridesForKeys(
    Iterable<String> keys,
  ) async {
    final db = userPoemsDb;
    if (db == null) return const <String, UserPoem>{};
    final list = keys.toSet().toList();
    if (list.isEmpty) return const <String, UserPoem>{};
    final rows = await (db.select(
      db.userPoems,
    )..where((t) => t.poemKey.isIn(list))).get();
    return {for (final row in rows) row.poemKey: row};
  }

  Future<Set<String>> _overriddenCorpusKeys() async {
    final db = userPoemsDb;
    if (db == null) return const <String>{};
    final rows = await db.select(db.userPoems).get();
    return {
      for (final row in rows)
        if (!isUserPoemKey(row.poemKey)) row.poemKey,
    };
  }

  Future<List<Poem>> _applyOverridesToPoems(List<Poem> poems) async {
    if (userPoemsDb == null || poems.isEmpty) return poems;
    final overrides = await _getUserOverridesForKeys(
      poems.map((p) => p.poemKey),
    );
    if (overrides.isEmpty) return poems;
    return [
      for (final poem in poems)
        if (overrides[poem.poemKey] case final override?)
          _applyUserOverride(poem, override)
        else
          poem,
    ];
  }

  /// Reads the unmodified corpus poem for [poemKey], ignoring any local edit
  /// override stored in [userPoemsDb].
  Future<Poem?> getOriginalCorpusPoemByKey(
    String poemKey, {
    String? language,
  }) async {
    final entries = _entriesFor(
      language == null ? null : <String>[language],
      restrictToExisting: false,
    );
    for (final entry in entries) {
      final db = entry.value;
      final poem = await (db.select(
        db.poems,
      )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
      if (poem != null) return _applyPendingBody(poem);
    }
    return null;
  }

  /// One poem by database id, null when absent.
  ///
  /// Negative IDs resolve user-imported works from [userPoemsDb].
  /// When multiple language databases are open, pass [language] to disambiguate
  /// overlapping row ids.
  Future<Poem?> getPoemById(int id, {String? language}) async {
    if (id < 0) {
      final db = userPoemsDb;
      if (db == null) return null;
      final row = await (db.select(
        db.userPoems,
      )..where((t) => t.id.equals(-id))).getSingleOrNull();
      return row == null ? null : userPoemToPoem(row);
    }
    final entries = _entriesFor(
      language == null ? null : <String>[language],
      restrictToExisting: false,
    );
    for (final entry in entries) {
      final db = entry.value;
      final poem = await (db.select(
        db.poems,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (poem != null) {
        final override = await _getUserOverride(poem.poemKey);
        return override != null
            ? _applyUserOverride(poem, override)
            : _applyPendingBody(poem);
      }
    }
    return null;
  }

  /// One poem by stable builder key or `user:` key, null when absent.
  Future<Poem?> getPoemByKey(String poemKey, {String? language}) async {
    if (isUserPoemKey(poemKey)) {
      final row = await _getUserOverride(poemKey);
      return row == null ? null : userPoemToPoem(row);
    }
    final override = await _getUserOverride(poemKey);
    final corpus = await getOriginalCorpusPoemByKey(
      poemKey,
      language: language,
    );
    if (override != null && corpus != null) {
      return _applyUserOverride(corpus, override);
    }
    if (override != null) return userPoemToPoem(override);
    return corpus;
  }

  /// Finds any user-imported or corpus poem whose normalized body matches
  /// [contentHash], optionally skipping [excludePoemKey].
  Future<Poem?> findPoemByContentHash(
    String contentHash, {
    String? excludePoemKey,
  }) async {
    final userDb = userPoemsDb;
    if (userDb != null) {
      final query = userDb.select(userDb.userPoems)
        ..where((t) => t.contentHash.equals(contentHash));
      if (excludePoemKey != null) {
        query.where((t) => t.poemKey.isNotValue(excludePoemKey));
      }
      query.limit(1);
      final row = await query.getSingleOrNull();
      if (row != null) return userPoemToPoem(row);
    }
    for (final entry in _databases.entries) {
      final db = entry.value;
      final query = db.select(db.poems)
        ..where((t) => t.contentHash.equals(contentHash));
      if (excludePoemKey != null) {
        query.where((t) => t.poemKey.isNotValue(excludePoemKey));
      }
      query.limit(1);
      final poem = await query.getSingleOrNull();
      if (poem != null) return _applyPendingBody(poem);
    }
    return null;
  }

  /// Returns the language code whose database owns [poemKey], or `null` if not
  /// found in any active database or [userPoemsDb].
  Future<String?> languageForPoemKey(String poemKey) async {
    if (isUserPoemKey(poemKey)) {
      final db = userPoemsDb;
      if (db == null) return null;
      final row = await (db.select(
        db.userPoems,
      )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
      return row?.language;
    }
    for (final entry in _databases.entries) {
      final db = entry.value;
      final poem = await (db.select(
        db.poems,
      )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
      if (poem != null) return entry.key;
    }
    return null;
  }

  /// Returns the language code matching `poem.poemKey` among active databases,
  /// falling back to `_defaultLanguage`.
  Future<String> languageOfPoem(Poem poem) async {
    return (await languageForPoemKey(poem.poemKey)) ?? _defaultLanguage;
  }

  /// Poems for one author across active databases and [userPoemsDb] (or scoped
  /// to [language]).
  Future<List<Poem>> getPoemsByAuthor(
    String authorName, {
    String? language,
  }) async {
    final result = <Poem>[];
    final overrideKeys = <String>{};
    final userDb = userPoemsDb;
    if (userDb != null) {
      final query = userDb.select(userDb.userPoems);
      if (language != null && language.isNotEmpty) {
        query.where((t) => t.language.equals(language));
      }
      final targetNorm = normalizeForSearch(authorName.trim());
      final rows = await query.get();
      for (final row in rows) {
        if (!isUserPoemKey(row.poemKey)) overrideKeys.add(row.poemKey);
        final hasMatch = row.authorNames
            .split(',')
            .any((part) => normalizeForSearch(part.trim()) == targetNorm);
        if (hasMatch) result.add(userPoemToPoem(row));
      }
    }
    final entries = _entriesFor(
      language == null ? null : <String>[language],
      restrictToExisting: false,
    );
    for (final entry in entries) {
      final db = entry.value;
      final rows = await (db.select(db.poemAuthors).join([
        innerJoin(db.authors, db.authors.id.equalsExp(db.poemAuthors.authorId)),
        innerJoin(db.poems, db.poems.id.equalsExp(db.poemAuthors.poemId)),
      ])..where(db.authors.name.equals(authorName))).get();
      for (final row in rows) {
        final poem = row.readTable(db.poems);
        if (overrideKeys.contains(poem.poemKey)) continue;
        result.add(_applyPendingBody(poem));
      }
    }
    return result;
  }

  /// Lightweight metadata across active databases and [userPoemsDb] so callers
  /// can sort the entire library before hydrating a single page of [Poem] rows.
  Future<List<PoemSortEntry>> getPoemSortEntries(
    List<String> activeLanguages, {
    bool includeLibrary = true,
    bool includeUser = true,
    bool offlineOnly = false,
  }) async {
    final seen = <String>{};
    final result = <PoemSortEntry>[];

    final userDb = userPoemsDb;
    if (userDb != null && (includeUser || includeLibrary)) {
      final hasLang = activeLanguages.isNotEmpty;
      final placeholders = List.filled(activeLanguages.length, '?').join(', ');
      final conditions = <String>[
        if (hasLang) 'language IN ($placeholders)',
        if (!includeUser) "poem_key NOT LIKE '$userPoemKeyPrefix%'",
      ];
      final whereClause = conditions.isEmpty
          ? ''
          : 'WHERE ${conditions.join(' AND ')}';
      final rows = await userDb
          .customSelect(
            'SELECT poem_key, title, year, language, body FROM user_poems '
            '$whereClause',
            variables: [
              if (hasLang)
                for (final lang in activeLanguages) Variable.withString(lang),
            ],
            readsFrom: {userDb.userPoems},
          )
          .get();
      for (final row in rows) {
        final key = row.read<String>('poem_key');
        if (seen.add(key)) {
          result.add((
            poemKey: key,
            title: row.read<String>('title'),
            year: row.readNullable<String>('year'),
            language: row.read<String>('language'),
            popularity: 0,
            lineCount: countPoemLength(row.read<String>('body')),
          ));
        }
      }
    }

    if (includeLibrary) {
      final entries = _entriesFor(
        activeLanguages,
        restrictToExisting: _databases.length > 1,
      );
      for (final entry in entries) {
        final lang = entry.key;
        final db = entry.value;
        final List<PoemSortEntry> langEntries;
        if (offlineOnly) {
          final rows = await db
              .customSelect(
                'SELECT poem_key, title, year, language, '
                'COALESCE(popularity, 0) AS popularity, line_count '
                'FROM poems '
                'WHERE body_downloaded = 1',
                readsFrom: {db.poems},
              )
              .get();
          langEntries = [
            for (final row in rows)
              (
                poemKey: row.read<String>('poem_key'),
                title: row.read<String>('title'),
                year: row.readNullable<String>('year'),
                language: row.read<String>('language'),
                popularity: row.read<int>('popularity'),
                lineCount: row.readNullable<int>('line_count'),
              ),
          ];
        } else {
          final countRow = await db
              .customSelect(
                'SELECT COUNT(*) AS c FROM poems',
                readsFrom: {db.poems},
              )
              .getSingle();
          final totalCount = countRow.read<int>('c');
          final cached = _sortEntriesCache[lang];
          if (cached != null && cached.count == totalCount) {
            langEntries = cached.entries;
          } else {
            final rows = await db
                .customSelect(
                  'SELECT poem_key, title, year, language, '
                  'COALESCE(popularity, 0) AS popularity, '
                  'CASE '
                  'WHEN line_count IS NOT NULL THEN line_count '
                  'WHEN body_downloaded = 0 THEN 0 '
                  'ELSE NULL '
                  'END AS line_count '
                  'FROM poems',
                  readsFrom: {db.poems},
                )
                .get();
            langEntries = [
              for (final row in rows)
                (
                  poemKey: row.read<String>('poem_key'),
                  title: row.read<String>('title'),
                  year: row.readNullable<String>('year'),
                  language: row.read<String>('language'),
                  popularity: row.read<int>('popularity'),
                  lineCount: row.readNullable<int>('line_count'),
                ),
            ];
            _sortEntriesCache[lang] = (count: totalCount, entries: langEntries);
          }
        }
        for (final item in langEntries) {
          if (seen.add(item.poemKey)) {
            result.add(item);
          }
        }
      }
    }

    return result;
  }

  static final _digitsRun = RegExp(r'\d+');

  static int _compareBrowseTitle(String a, String b) {
    final normA = normalizeForSearch(a);
    final normB = normalizeForSearch(b);
    final natCmp = _compareNaturalStrings(normA, normB);
    if (natCmp != 0) return natCmp;
    return a.compareTo(b);
  }

  static int _compareNaturalStrings(String a, String b) {
    if (a == b) return 0;
    final matchesA = _digitsRun.allMatches(a).iterator;
    final matchesB = _digitsRun.allMatches(b).iterator;
    var posA = 0;
    var posB = 0;
    while (matchesA.moveNext() && matchesB.moveNext()) {
      final mA = matchesA.current;
      final mB = matchesB.current;
      final textCmp = a
          .substring(posA, mA.start)
          .compareTo(b.substring(posB, mB.start));
      if (textCmp != 0) return textCmp;
      final numA = BigInt.parse(mA.group(0)!);
      final numB = BigInt.parse(mB.group(0)!);
      final numCmp = numA.compareTo(numB);
      if (numCmp != 0) return numCmp;
      posA = mA.end;
      posB = mB.end;
    }
    return a.substring(posA).compareTo(b.substring(posB));
  }

  /// Fast paged key lookup for unfiltered default Library browse
  /// (`defaultOrder` with no query, author, or length filter).
  ///
  /// Uses SQLite `ORDER BY COALESCE(popularity, 0) DESC ... LIMIT ?` with a
  /// `COUNT(*)`-keyed per-language cache so switching to Library never loads
  /// the entire corpus into Dart memory or sorts it synchronously on the UI
  /// thread.
  Future<({List<String> keys, bool hasMore})> getDefaultBrowseKeys(
    List<String> activeLanguages, {
    required int limit,
    bool includeLibrary = true,
    bool includeUser = true,
    Set<String> excludeKeys = const <String>{},
    bool offlineOnly = false,
  }) async {
    final seen = <String>{};
    final combined = <String>[];

    final userDb = userPoemsDb;
    if (userDb != null && includeUser) {
      final hasLang = activeLanguages.isNotEmpty;
      final placeholders = List.filled(activeLanguages.length, '?').join(', ');
      final conditions = <String>[
        "poem_key LIKE '$userPoemKeyPrefix%'",
        if (hasLang) 'language IN ($placeholders)',
      ];
      final rows = await userDb
          .customSelect(
            'SELECT poem_key, title FROM user_poems '
            'WHERE ${conditions.join(' AND ')}',
            variables: [
              if (hasLang)
                for (final lang in activeLanguages) Variable.withString(lang),
            ],
            readsFrom: {userDb.userPoems},
          )
          .get();
      final userItems = [
        for (final row in rows)
          if (!excludeKeys.contains(row.read<String>('poem_key')))
            (
              poemKey: row.read<String>('poem_key'),
              title: row.read<String>('title'),
            ),
      ]..sort((a, b) => _compareBrowseTitle(a.title, b.title));
      for (final item in userItems) {
        if (seen.add(item.poemKey)) {
          combined.add(item.poemKey);
        }
      }
    }

    if (!includeLibrary || combined.length > limit) {
      return (
        keys: combined.length > limit ? combined.sublist(0, limit) : combined,
        hasMore: combined.length > limit,
      );
    }

    final corpusNeeded = (limit - combined.length) + 1 + excludeKeys.length;
    final fetchLimit = corpusNeeded < 120 ? 120 : corpusNeeded;
    final corpusCandidates = <PoemSortEntry>[];
    final entries = _entriesFor(
      activeLanguages,
      restrictToExisting: _databases.length > 1,
    );
    for (final entry in entries) {
      final lang = entry.key;
      final db = entry.value;
      final List<PoemSortEntry> langEntries;
      if (offlineOnly) {
        final rows = await db
            .customSelect(
              'SELECT poem_key, title, year, language, '
              'COALESCE(popularity, 0) AS popularity '
              'FROM poems '
              'WHERE body_downloaded = 1 '
              'ORDER BY COALESCE(popularity, 0) DESC, '
              "LOWER(REPLACE(title, 'ё', 'е')) ASC, "
              'title ASC '
              'LIMIT ?',
              variables: [Variable.withInt(fetchLimit)],
              readsFrom: {db.poems},
            )
            .get();
        langEntries = [
          for (final row in rows)
            (
              poemKey: row.read<String>('poem_key'),
              title: row.read<String>('title'),
              year: row.readNullable<String>('year'),
              language: row.read<String>('language'),
              popularity: row.read<int>('popularity'),
              lineCount: null,
            ),
        ];
      } else {
        final countRow = await db
            .customSelect(
              'SELECT COUNT(*) AS c FROM poems',
              readsFrom: {db.poems},
            )
            .getSingle();
        final totalCount = countRow.read<int>('c');
        final cached = _defaultBrowseCache[lang];
        if (cached != null &&
            cached.count == totalCount &&
            (cached.limit >= corpusNeeded ||
                cached.entries.length >= totalCount)) {
          langEntries = cached.entries;
        } else {
          final rows = await db
              .customSelect(
                'SELECT poem_key, title, year, language, '
                'COALESCE(popularity, 0) AS popularity '
                'FROM poems '
                'ORDER BY COALESCE(popularity, 0) DESC, '
                "LOWER(REPLACE(title, 'ё', 'е')) ASC, "
                'title ASC '
                'LIMIT ?',
                variables: [Variable.withInt(fetchLimit)],
                readsFrom: {db.poems},
              )
              .get();
          langEntries = [
            for (final row in rows)
              (
                poemKey: row.read<String>('poem_key'),
                title: row.read<String>('title'),
                year: row.readNullable<String>('year'),
                language: row.read<String>('language'),
                popularity: row.read<int>('popularity'),
                lineCount: null,
              ),
          ];
          _defaultBrowseCache[lang] = (
            count: totalCount,
            limit: fetchLimit,
            entries: langEntries,
          );
        }
      }
      corpusCandidates.addAll(langEntries);
    }

    if (corpusCandidates.length > 1) {
      corpusCandidates.sort((a, b) {
        final popCmp = b.popularity.compareTo(a.popularity);
        if (popCmp != 0) return popCmp;
        return _compareBrowseTitle(a.title, b.title);
      });
    }
    for (final item in corpusCandidates) {
      if (excludeKeys.contains(item.poemKey)) continue;
      if (seen.add(item.poemKey)) {
        combined.add(item.poemKey);
        if (combined.length > limit) break;
      }
    }

    final hasMore = combined.length > limit;
    return (
      keys: hasMore ? combined.sublist(0, limit) : combined,
      hasMore: hasMore,
    );
  }

  /// Hydrates full [Poem] rows for [poemKeys] across active databases and
  /// [userPoemsDb], preserving the exact order of [poemKeys].
  Future<List<Poem>> getPoemsByKeysOrdered(
    List<String> poemKeys,
    List<String> activeLanguages,
  ) async {
    if (poemKeys.isEmpty) return const <Poem>[];

    final byKey = <String, Poem>{};
    final overrides = await _getUserOverridesForKeys(poemKeys);
    final corpusKeys = <String>[];
    for (final key in poemKeys) {
      final override = overrides[key];
      if (override != null) {
        byKey[key] = userPoemToPoem(override);
      } else if (!isUserPoemKey(key)) {
        corpusKeys.add(key);
      }
    }

    if (corpusKeys.isNotEmpty) {
      final entries = _entriesFor(
        activeLanguages,
        restrictToExisting: _databases.length > 1,
      ).toList();
      if (entries.isNotEmpty) {
        byKey.addAll(await _loadPoemsByKeys(entries, corpusKeys));
      }
    }

    return [for (final key in poemKeys) ?byKey[key]];
  }
}

/// Lightweight poem metadata used to sort across the full library before
/// hydrating a single page of full [Poem] rows.
typedef PoemSortEntry = ({
  String poemKey,
  String title,
  String? year,
  String language,
  int popularity,
  int? lineCount,
});

/// Lowercases [value], folds Russian `ё` to `е`, and strips non-Cyrillic
/// combining diacritics for case- and diacritic-insensitive matching.
String normalizeForSearch(String value) => foldSearchText(value);

bool _matchesAuthorName(
  String normalizedName,
  List<String> nameParts,
  String normalizedQuery,
  List<String> queryWords,
) =>
    normalizedName.contains(normalizedQuery) ||
    (queryWords.isNotEmpty &&
        queryWords.every((qt) => nameParts.any((p) => p.startsWith(qt))));

const Set<String> _nonPersonAuthorNames = <String>{
  'unknown author',
  'anonymous',
  'русская народная песня',
  'русские народные песни',
};

const Set<String> _poetryCueWords = <String>{
  'стихи',
  'стих',
  'стихотворение',
  'поэма',
  'poem',
  'poems',
  'by',
};

const Set<String> _ambiguousSurnameWords = <String>{
  // Russian common words appearing as author surnames.
  'песня',
  'песни',
  'бедный',
  'великий',
  'кони',
  'белый',
  'черный',
  'северный',
  'светлый',
  'красный',
  'новый',
  'старый',
  'добрый',
  'вольный',
  'милый',
  'нежный',
  'тихий',
  'даль',
  'май',
  'сон',
  'мир',
  'день',
  'ночь',
  'море',
  'снег',
  'лес',
  'сад',
  'дом',
  'ветер',
  'зима',
  'осень',
  'весна',
  'лето',
  // English common words appearing as author surnames.
  'white',
  'black',
  'green',
  'brown',
  'gray',
  'grey',
  'wood',
  'stone',
  'king',
  'day',
  'hill',
  'west',
  'long',
  'young',
  'love',
  'rose',
  'snow',
  'wild',
  'author',
  'anonymous',
  'how',
  'little',
  'child',
  'cloud',
  'woods',
  'hope',
  'lord',
  'tree',
  'story',
  'more',
  'lover',
  'forest',
  'call',
  'blind',
  'bell',
  'crow',
  'field',
  'fields',
  'glass',
  'hall',
  'hills',
  'hood',
  'law',
  'pain',
  'read',
  'street',
  'temple',
  'truth',
  'very',
  'work',
  'may',
  'english',
  'french',
  'farmer',
  'hunter',
  'merry',
  'victor',
  'abbey',
  'chant',
  'valentine',
  'david',
  'george',
  'henry',
  'charles',
  'thomas',
  'william',
  'joseph',
  'ireland',
  'strong',
  'swift',
  'smart',
  'sharp',
  'rich',
  'price',
  'prior',
  'rice',
  'savage',
  'reed',
  'burns',
  'frost',
  'gay',
  'grave',
  'graves',
  'hale',
  'hand',
  'hardy',
  'house',
  'joy',
  'key',
  'knight',
  'lake',
  'land',
  'lane',
  'leaf',
  'light',
  'low',
  'mark',
  'marsh',
  'moon',
  'moss',
  'new',
  'noble',
  'north',
  'park',
  'pearl',
  'pike',
  'power',
  'prince',
  'ray',
  'ring',
  'rock',
  'rush',
  'sage',
  'sand',
  'sands',
  'short',
  'silver',
  'small',
  'south',
  'spark',
  'spring',
  'star',
  'stark',
  'stern',
  'summer',
  'sun',
  'swan',
  'sweet',
  'thorn',
  'town',
  'true',
  'wall',
  'war',
  'water',
  'waters',
  'way',
  'wells',
  'wind',
  'winter',
  'wise',
  'wolf',
  'word',
  'wren',
};

bool _matchesPoemText(Poem poem, String normalizedQuery) {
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
  if (normalizeForSearch(poem.body).contains(normalizedQuery)) return true;
  final queryTokens = <String>{
    for (final match in PoetryRepository._ftsTokenPattern.allMatches(
      normalizedQuery,
    ))
      match.group(0)!,
  };
  if (queryTokens.isEmpty) return false;
  final haystack = normalizeForSearch(
    '${poem.title} ${firstLine ?? ''} ${poem.authorNames} '
    '${alt ?? ''} ${poem.body}',
  );
  return queryTokens.every(haystack.contains);
}

/// Quotes a single FTS5 token and expands Russian `е`/`ё` variants (at most
/// the last 4 `е` positions) because SQLite FTS5 does not fold `ё` to `е`.
String _ftsTokenExpr(String token, {bool prefix = false}) {
  final suffix = prefix ? '*' : '';
  final folded = token.toLowerCase().replaceAll('ё', 'е');
  if (folded.length < 2) return '"$token"$suffix';
  final ePositions = <int>[];
  for (var i = 0; i < folded.length; i++) {
    if (folded.codeUnitAt(i) == 0x0435) {
      ePositions.add(i);
    }
  }
  if (ePositions.isEmpty) return '"$token"$suffix';
  final targetPositions = ePositions.length > 4
      ? ePositions.sublist(ePositions.length - 4)
      : ePositions;
  final lower = token.toLowerCase();
  final variants = <String>{
    '"$lower"$suffix',
    '"$folded"$suffix',
    for (final pos in targetPositions)
      '"${folded.substring(0, pos)}ё${folded.substring(pos + 1)}"$suffix',
  };
  return '(${variants.join(' OR ')})';
}

/// Sanitizes a raw user query into a safe FTS5 MATCH expression with prefix
/// matching on the last term (`Pus` matches `Pushkin`) and `е`/`ё` expansion.
String _prefixTerm(String query) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return '';

  // Keep letters, numbers, and apostrophes/hyphens within tokens; quote every
  // token so punctuation and FTS5 keywords (AND/OR/NOT/NEAR) never cause
  // syntax errors. Deduplicate normalized tokens (keeping the final token at
  // the end for prefix matching) so stuttered speech does not produce
  // duplicate MATCH clauses.
  final tokenMatches = PoetryRepository._ftsTokenPattern.allMatches(trimmed);
  final rawTokens = [for (final m in tokenMatches) m.group(0)!];
  if (rawTokens.isEmpty) return '';

  final lastToken = rawTokens.last;
  final lastNorm = normalizeForSearch(lastToken);
  final seen = <String>{};
  final parts = <String>[];
  for (final token in rawTokens) {
    final norm = normalizeForSearch(token);
    if (norm == lastNorm) continue;
    if (seen.add(norm)) {
      parts.add(_ftsTokenExpr(token));
    }
  }
  parts.add(_ftsTokenExpr(lastToken, prefix: true));
  return parts.join(' AND ');
}

/// Builds staged relaxed FTS5 expressions (triples first, then pairs) for
/// queries with at least 3 unique tokens so a single typo or inflection still
/// surfaces relevant poems.
List<String> _buildRelaxedFtsExprs(String query) {
  final seen = <String>{};
  final unique = <({int index, String token, String norm})>[];
  var idx = 0;
  for (final m in PoetryRepository._ftsTokenPattern.allMatches(query)) {
    final token = m.group(0)!;
    final norm = normalizeForSearch(token);
    if (seen.add(norm)) {
      unique.add((index: idx++, token: token, norm: norm));
    }
  }
  if (unique.length < 3) return const <String>[];

  final meaningful = [
    for (final item in unique)
      if (item.norm.length >= 3) item,
  ];
  final pool = (meaningful.length >= 3 ? meaningful : unique)
    ..sort((a, b) {
      final lenCmp = b.norm.length.compareTo(a.norm.length);
      if (lenCmp != 0) return lenCmp;
      return a.index.compareTo(b.index);
    });
  final top = pool.length > 6 ? pool.sublist(0, 6) : pool;

  List<String> buildCombos(
    int k,
    List<({int index, String token, String norm})> items,
  ) {
    final combos = <String>[];
    if (k == 3) {
      for (var i = 0; i < items.length; i++) {
        for (var j = i + 1; j < items.length; j++) {
          for (var m = j + 1; m < items.length; m++) {
            combos.add(
              '(${_ftsTokenExpr(items[i].token)} AND '
              '${_ftsTokenExpr(items[j].token)} AND '
              '${_ftsTokenExpr(items[m].token)})',
            );
          }
        }
      }
    } else {
      for (var i = 0; i < items.length; i++) {
        for (var j = i + 1; j < items.length; j++) {
          combos.add(
            '(${_ftsTokenExpr(items[i].token)} AND '
            '${_ftsTokenExpr(items[j].token)})',
          );
        }
      }
    }
    return combos;
  }

  if (top.length == 3) {
    return [buildCombos(2, top).join(' OR ')];
  }
  if (top.length == 4) {
    return [
      buildCombos(3, top).join(' OR '),
      buildCombos(2, top).join(' OR '),
    ];
  }
  return [
    buildCombos(3, top.sublist(0, 5)).join(' OR '),
    buildCombos(2, top.sublist(0, 4)).join(' OR '),
  ];
}

class _IndexedAuthor {
  const _IndexedAuthor({
    required this.item,
    required this.normalizedName,
    required this.nameParts,
  });

  final AuthorListItem item;
  final String normalizedName;
  final List<String> nameParts;
}

/// One FTS passage hit: the poem it belongs to plus the token window the
/// hypothesis matched. The cubit normalizes [poemBody] for detailed
/// alignment; the window bounds select the expected tokens.
class RecitationCandidate {
  const RecitationCandidate({
    required this.passageId,
    required this.poemId,
    required this.poemTitle,
    required this.poemBody,
    required this.startToken,
    required this.endToken,
    this.poemKey = '',
    this.poemAuthorNames = '',
    this.bodyDownloaded = true,
    this.shardId,
    this.language = '',
    this.isStrongPassageMatch = false,
    this.ftsRank,
  });

  final int passageId;
  final int poemId;
  final String poemKey;
  final String poemTitle;
  final String poemAuthorNames;
  final String poemBody;
  final int startToken;
  final int endToken;
  final bool bodyDownloaded;
  final String? shardId;
  final String language;
  final bool isStrongPassageMatch;
  final double? ftsRank;
}
