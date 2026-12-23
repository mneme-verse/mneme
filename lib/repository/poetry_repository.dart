import 'package:drift/drift.dart';
import 'package:mneme/db/database.dart';

/// Author entry decorated with its source corpus language.
class AuthorListItem {
  const AuthorListItem({required this.author, required this.language});

  final Author author;
  final String language;
}

/// Repository providing unified read access across one or more language
/// corpus databases.
class PoetryRepository {
  /// Creates a single-database repository for [db].
  PoetryRepository(AppDatabase db, {String language = 'ru'})
    : _databases = <String, AppDatabase>{language: db},
      _defaultLanguage = language;

  /// Creates a multi-language repository backed by [databases] keyed by
  /// language code (e.g., `{'ru': ruDb, 'en': enDb}`).
  PoetryRepository.multi(Map<String, AppDatabase> databases)
    : _databases = Map<String, AppDatabase>.unmodifiable(databases),
      _defaultLanguage = databases.keys.firstOrNull ?? 'ru';

  final Map<String, AppDatabase> _databases;
  final String _defaultLanguage;

  /// Active language codes backed by open databases.
  List<String> get activeLanguages => _databases.keys.toList(growable: false);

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

  /// Search poems using FTS5 with as-you-type prefix matching.
  ///
  /// [query] is the search string; the last term becomes a prefix query
  /// (`Pus` matches `Pushkin`), so results narrow while typing.
  /// [activeLanguages] filters results by language code.
  Future<List<Poem>> searchPoems(
    String query,
    List<String> activeLanguages, {
    int limit = 20,
    int offset = 0,
  }) async {
    final entries = _entriesFor(
      activeLanguages,
      restrictToExisting: _databases.length > 1,
    ).toList();
    if (entries.isEmpty) return const <Poem>[];

    final trimmed = query.trim();
    if (entries.length == 1) {
      return _searchInDb(
        entries.first.value,
        trimmed,
        limit: limit,
        offset: offset,
      );
    }

    final fetchCount = limit + offset;
    final perDb = await Future.wait([
      for (final entry in entries)
        _searchInDb(entry.value, trimmed, limit: fetchCount, offset: 0),
    ]);
    final merged = <Poem>[];
    final maxLen = perDb.fold<int>(
      0,
      (prev, list) => list.length > prev ? list.length : prev,
    );
    for (var i = 0; i < maxLen; i++) {
      for (final list in perDb) {
        if (i < list.length) merged.add(list[i]);
      }
    }
    if (offset >= merged.length) return const <Poem>[];
    final end = offset + limit;
    return merged.sublist(offset, end > merged.length ? merged.length : end);
  }

  Future<List<Poem>> _searchInDb(
    AppDatabase db,
    String trimmedQuery, {
    required int limit,
    required int offset,
  }) async {
    if (trimmedQuery.isEmpty) {
      return (db.select(db.poems)..limit(limit, offset: offset)).get();
    }
    final searchTerm = _prefixTerm(trimmedQuery);
    const sql = '''
      SELECT poems.* 
      FROM poems 
      JOIN poems_fts ON poems.id = poems_fts.rowid 
      WHERE poems_fts MATCH ? 
      LIMIT ? OFFSET ?
    ''';

    final variables = [
      Variable.withString(searchTerm),
      Variable.withInt(limit),
      Variable.withInt(offset),
    ];

    final rows = await db
        .customSelect(sql, variables: variables, readsFrom: {db.poems})
        .get();

    return rows.map((row) => db.poems.map(row.data)).toList();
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

  /// Get authors tagged with their source corpus language, sorted by poem
  /// count descending.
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
      ..sort((a, b) => b.author.poemCount.compareTo(a.author.poemCount));
    if (offset >= merged.length) return const <AuthorListItem>[];
    final end = offset + limit;
    return merged.sublist(offset, end > merged.length ? merged.length : end);
  }

  /// Searches authors across [activeLanguages] using `е`/`ё`-normalized
  /// substring matching, sorted by poem count descending and deduplicated by
  /// name.
  Future<List<AuthorListItem>> searchAuthors(
    String query,
    List<String> activeLanguages, {
    int limit = 8,
  }) async {
    final normalized = normalizeForSearch(query.trim());
    if (normalized.isEmpty) return const <AuthorListItem>[];

    final entries = _entriesFor(
      activeLanguages,
      restrictToExisting: _databases.length > 1,
    ).toList();
    if (entries.isEmpty) return const <AuthorListItem>[];

    final lists = await Future.wait([
      for (final entry in entries)
        () async {
          final db = entry.value;
          final rows =
              await (db.select(db.authors)..orderBy([
                    (t) => OrderingTerm(
                      expression: t.poemCount,
                      mode: OrderingMode.desc,
                    ),
                  ]))
                  .get();
          return [
            for (final author in rows)
              if (normalizeForSearch(author.name).contains(normalized))
                AuthorListItem(author: author, language: entry.key),
          ];
        }(),
    ]);

    final merged = [for (final list in lists) ...list]
      ..sort((a, b) => b.author.poemCount.compareTo(a.author.poemCount));

    final seen = <String>{};
    final result = <AuthorListItem>[];
    for (final item in merged) {
      if (seen.add(item.author.name)) {
        result.add(item);
        if (result.length >= limit) break;
      }
    }
    return result;
  }

  /// Get metadata value by key.
  Future<String?> getMetadata(String key, {String? language}) async {
    final db =
        _databases[language ?? _defaultLanguage] ?? _databases.values.first;
    final query = db.select(db.metadata)..where((t) => t.key.equals(key));
    final result = await query.getSingleOrNull();
    return result?.value;
  }

  /// Finds recitation passages matching the recognized words across active
  /// databases (or scoped to [language] when supplied).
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
    if (entries.isEmpty) return [];
    if (entries.length == 1) {
      return _findPassagesInDb(entries.first.value, keys, limit: limit);
    }
    final perDb = await Future.wait([
      for (final entry in entries)
        _findPassagesInDb(entry.value, keys, limit: limit),
    ]);
    return [for (final list in perDb) ...list].take(limit).toList();
  }

  Future<List<RecitationCandidate>> _findPassagesInDb(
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
      final staged = await _queryPassages(db, pairs.join(' OR '), limit);
      if (staged.isNotEmpty) return staged;
    }

    final fallback = [...selected]
      ..sort((a, b) => b.length.compareTo(a.length));
    final terms = fallback.take(6).map(_quoteFtsTerm).join(' OR ');
    return _queryPassages(db, terms, limit);
  }

  String _quoteFtsTerm(String term) => '"${term.replaceAll('"', '""')}"';

  Future<List<RecitationCandidate>> _queryPassages(
    AppDatabase db,
    String matchExpression,
    int limit,
  ) async {
    const sql = '''
      WITH hits AS (
        SELECT rowid, rank
        FROM passages_fts
        WHERE passages_fts MATCH ?
        ORDER BY rank
        LIMIT ?
      )
      SELECT p.id AS passage_id, p.poem_id, p.start_token, p.end_token,
        poems.poem_key, poems.title, poems.author_names, poems.body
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
        RecitationCandidate(
          passageId: row.read<int>('passage_id'),
          poemId: row.read<int>('poem_id'),
          poemKey: row.read<String>('poem_key'),
          poemTitle: row.read<String>('title'),
          poemAuthorNames: row.read<String>('author_names'),
          poemBody: row.read<String>('body'),
          startToken: row.read<int>('start_token'),
          endToken: row.read<int>('end_token'),
        ),
    ];
  }

  /// One poem by database id, null when absent.
  ///
  /// When multiple language databases are open, pass [language] to disambiguate
  /// overlapping row ids.
  Future<Poem?> getPoemById(int id, {String? language}) async {
    final entries = _entriesFor(
      language == null ? null : <String>[language],
      restrictToExisting: false,
    );
    for (final entry in entries) {
      final db = entry.value;
      final poem = await (db.select(
        db.poems,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (poem != null) return poem;
    }
    return null;
  }

  /// One poem by stable builder key, null when absent.
  Future<Poem?> getPoemByKey(String poemKey, {String? language}) async {
    final entries = _entriesFor(
      language == null ? null : <String>[language],
      restrictToExisting: false,
    );
    for (final entry in entries) {
      final db = entry.value;
      final poem = await (db.select(
        db.poems,
      )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
      if (poem != null) return poem;
    }
    return null;
  }

  /// Returns the language code whose database owns [poemKey], or `null` if not
  /// found in any active database.
  Future<String?> languageForPoemKey(String poemKey) async {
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

  /// Poems for one author across active databases (or scoped to [language]).
  Future<List<Poem>> getPoemsByAuthor(
    String authorName, {
    String? language,
  }) async {
    final entries = _entriesFor(
      language == null ? null : <String>[language],
      restrictToExisting: false,
    );
    final result = <Poem>[];
    for (final entry in entries) {
      final db = entry.value;
      final rows = await (db.select(db.poemAuthors).join([
        innerJoin(db.authors, db.authors.id.equalsExp(db.poemAuthors.authorId)),
        innerJoin(db.poems, db.poems.id.equalsExp(db.poemAuthors.poemId)),
      ])..where(db.authors.name.equals(authorName))).get();
      result.addAll(rows.map((row) => row.readTable(db.poems)));
    }
    return result;
  }
}

/// Lowercases [value] and folds Russian `ё` to `е` for case- and
/// diaresis-insensitive matching.
String normalizeForSearch(String value) =>
    value.toLowerCase().replaceAll('ё', 'е');

/// Turns a raw query into an FTS5 prefix query on its last term, so
/// as-you-type input narrows results (`Pus` matches `Pushkin`). Terms that
/// cannot take the prefix operator pass through unchanged.
String _prefixTerm(String query) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return trimmed;
  final lastSpace = trimmed.lastIndexOf(RegExp(r'\s'));
  final head = lastSpace < 0 ? '' : '${trimmed.substring(0, lastSpace)} ';
  final tail = lastSpace < 0 ? trimmed : trimmed.substring(lastSpace + 1);
  if (tail.endsWith('*') || tail.endsWith('"')) return trimmed;
  if (!RegExp(r'[\p{L}\p{N}]$', unicode: true).hasMatch(tail)) {
    return trimmed;
  }
  return '$head$tail*';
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
  });

  final int passageId;
  final int poemId;
  final String poemKey;
  final String poemTitle;
  final String poemAuthorNames;
  final String poemBody;
  final int startToken;
  final int endToken;
}
