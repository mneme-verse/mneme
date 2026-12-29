import 'package:sqlite3/sqlite3.dart';

export 'package:mneme/db/corpus_body_carry_over_drift.dart';

/// Copies poem bodies (and their recitation passages) that were already
/// downloaded into the previous corpus database at [previousPath] into the
/// freshly unpacked catalog/full pack at [stagedPath].
///
/// A poem is carried over only when it is still undownloaded in the staged
/// database and the previous copy has the same `poem_key` and
/// `content_hash`, i.e. its text did not change between corpus releases.
/// This keeps a new catalog release from forcing users to re-download shards
/// whose content is identical. Updating `poems.body` fires the staged
/// `poems_au` trigger, so `poems_fts` stays consistent; passages are copied
/// together with their `passages_fts` rows.
///
/// Runs in a single transaction and returns the number of carried poems.
/// Returns `0` without modifying [stagedPath] when the previous database is
/// unreadable or lacks the required columns.
int carryOverDownloadedBodies({
  required String stagedPath,
  required String previousPath,
}) {
  final db = sqlite3.open(stagedPath);
  try {
    db.execute('ATTACH DATABASE ? AS prev', [previousPath]);
    try {
      final prevCols = _columns(db, 'prev', 'poems');
      if (!prevCols.containsAll(const ['poem_key', 'content_hash', 'body'])) {
        return 0;
      }
      final stagedCols = _columns(db, 'main', 'poems');
      if (!stagedCols.contains('body_downloaded')) return 0;
      // Pre-v3 databases had no shards: every stored body was downloaded.
      final prevDownloaded = prevCols.contains('body_downloaded')
          ? 'o.body_downloaded = 1'
          : '1';
      final copyPassages =
          _columns(db, 'prev', 'poem_passages').contains('search_text') &&
          _columns(db, 'main', 'poem_passages').contains('search_text');

      db.execute('BEGIN');
      try {
        db
          ..execute('DROP TABLE IF EXISTS temp.carry')
          ..execute('''
            CREATE TEMP TABLE carry AS
            SELECT n.id AS new_id, o.id AS old_id, o.body AS body
            FROM main.poems n
            JOIN prev.poems o
              ON o.poem_key = n.poem_key AND o.content_hash = n.content_hash
            WHERE n.body_downloaded = 0 AND $prevDownloaded AND o.body != ''
          ''');
        final carried =
            db.select('SELECT COUNT(*) AS n FROM temp.carry').single['n']
                as int;
        if (carried == 0) {
          db.execute('ROLLBACK');
          return 0;
        }
        db.execute('''
          UPDATE main.poems SET body = c.body, body_downloaded = 1
          FROM temp.carry c WHERE main.poems.id = c.new_id
        ''');
        if (copyPassages) {
          db
            ..execute('''
              INSERT INTO main.passages_fts (passages_fts, rowid, search_text)
              SELECT 'delete', id, search_text FROM main.poem_passages
              WHERE poem_id IN (SELECT new_id FROM temp.carry)
            ''')
            ..execute('''
              DELETE FROM main.poem_passages
              WHERE poem_id IN (SELECT new_id FROM temp.carry)
            ''')
            ..execute('''
              INSERT INTO main.poem_passages
                (poem_id, start_token, end_token, search_text)
              SELECT c.new_id, p.start_token, p.end_token, p.search_text
              FROM prev.poem_passages p
              JOIN temp.carry c ON c.old_id = p.poem_id
              ORDER BY p.id
            ''')
            ..execute('''
              INSERT INTO main.passages_fts (rowid, search_text)
              SELECT id, search_text FROM main.poem_passages
              WHERE poem_id IN (SELECT new_id FROM temp.carry)
            ''');
        }
        db
          ..execute('DROP TABLE temp.carry')
          ..execute('COMMIT');
        return carried;
      } on Object {
        if (!db.autocommit) db.execute('ROLLBACK');
        rethrow;
      }
    } finally {
      db.execute('DETACH DATABASE prev');
    }
  } on SqliteException {
    return 0;
  } finally {
    db.close();
  }
}

Set<String> _columns(Database db, String schema, String table) => {
  for (final row in db.select('PRAGMA $schema.table_info($table)'))
    row['name'] as String,
};
