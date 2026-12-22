import 'package:drift/drift.dart';
import 'package:mneme/db/database.dart';

class PoetryRepository {
  PoetryRepository(this._db);

  final AppDatabase _db;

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
    // If query is empty, return standard list
    // (active DB is already language specific)
    if (query.trim().isEmpty) {
      return (_db.select(_db.poems)..limit(limit, offset: offset)).get();
    }

    // Use customSelect for FTS5
    // We select from poems table based on FTS match
    // Note: '?' in customSelect is a variable placeholder.
    // WHERE language IN (?) is tricky in raw SQL with Drift (list expansion).
    // Drift's customSelect handles variables but for IN clause it expects
    // explicit placeholders or we can build the query.

    // Safer approach: Use Variable.withString for activeLanguages?
    // No, IN takes a list. Drift `customSelect` variables are positional.
    // If we have variable number of languages, we need to generate
    // placeholders.

    final searchTerm = _prefixTerm(query);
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

    final rows = await _db
        .customSelect(
          sql,
          variables: variables,
          // No table object for poems_fts, but we read from poems effectively
          readsFrom: {_db.poems},
        )
        .get();

    return rows.map((row) => _db.poems.map(row.data)).toList();
  }

  /// Get a random poem from the active languages.
  Future<Poem?> getRandomPoem(List<String> activeLanguages) async {
    final query = _db.select(_db.poems)
      ..orderBy([(t) => OrderingTerm.random()])
      ..limit(1);

    return query.getSingleOrNull();
  }

  /// Get list of authors sorted by poem count (descending).
  Future<List<Author>> getAuthors({int limit = 20, int offset = 0}) {
    return (_db.select(_db.authors)
          ..orderBy([
            (t) =>
                OrderingTerm(expression: t.poemCount, mode: OrderingMode.desc),
          ])
          ..limit(limit, offset: offset))
        .get();
  }

  /// Get metadata value by key.
  Future<String?> getMetadata(String key) async {
    final query = _db.select(_db.metadata)..where((t) => t.key.equals(key));
    final result = await query.getSingleOrNull();
    return result?.value;
  }

  /// Finds recitation passages matching the recognized words.
  ///
  /// [termKeys] are normalized hypothesis keys. Each key becomes a quoted
  /// FTS5 term so hostile input stays a literal search and can never inject
  /// FTS syntax. At most 12 terms are considered: the first 4 anchor the
  /// passage start and the last 8 cover the live recitation edge, so long
  /// cumulative transcripts keep retrieving where the learner currently is.
  ///
  /// Uses a CTE so FTS5 ranks and limits before joining `poem_passages` and
  /// `poems`. Stage 1 queries pairwise `AND` combinations of the longest
  /// distinctive terms to avoid expensive common-word `OR` scans; Stage 2 falls
  /// back to an `OR` query of up to 6 distinctive terms when Stage 1 yields
  /// no hits or fewer than 2 terms are available. Empty input short-circuits
  /// to no candidates.
  Future<List<RecitationCandidate>> findCandidatePassages(
    List<String> termKeys, {
    int limit = 5,
  }) async {
    final keys = termKeys.where((term) => term.trim().isNotEmpty).toList();
    if (keys.isEmpty) return [];
    // First 4 anchor the passage start, last 8 the live recitation edge.
    // Short inputs keep every term through deduplication below.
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
      final staged = await _queryPassages(pairs.join(' OR '), limit);
      if (staged.isNotEmpty) return staged;
    }

    final fallback = [...selected]
      ..sort((a, b) => b.length.compareTo(a.length));
    final terms = fallback.take(6).map(_quoteFtsTerm).join(' OR ');
    return _queryPassages(terms, limit);
  }

  String _quoteFtsTerm(String term) => '"${term.replaceAll('"', '""')}"';

  Future<List<RecitationCandidate>> _queryPassages(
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
    final rows = await _db
        .customSelect(
          sql,
          variables: [
            Variable.withString(matchExpression),
            Variable.withInt(limit),
          ],
          readsFrom: {_db.poems, _db.poemPassages},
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
  Future<Poem?> getPoemById(int id) {
    return (_db.select(
      _db.poems,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  /// One poem by stable builder key, null when absent.
  Future<Poem?> getPoemByKey(String poemKey) {
    return (_db.select(
      _db.poems,
    )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
  }

  /// Poems for one author, most prolific ordering is the caller's concern;
  /// here insertion order keeps the author's list stable.
  Future<List<Poem>> getPoemsByAuthor(String authorName) async {
    final rows = await (_db.select(_db.poemAuthors).join([
      innerJoin(
        _db.authors,
        _db.authors.id.equalsExp(_db.poemAuthors.authorId),
      ),
      innerJoin(_db.poems, _db.poems.id.equalsExp(_db.poemAuthors.poemId)),
    ])..where(_db.authors.name.equals(authorName))).get();
    return rows.map((row) => row.readTable(_db.poems)).toList();
  }
}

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
