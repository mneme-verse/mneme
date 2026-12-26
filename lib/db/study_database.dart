import 'package:drift/drift.dart';
import 'package:mneme/db/study_tables.dart';

part 'study_database.g.dart';

/// Private study database: FSRS cards, review logs, and chunk progress.
///
/// Separate file from any downloadable corpus pack; keyed by stable poem
/// keys so history survives corpus replacement.
@DriftDatabase(
  tables: [
    StudyCards,
    StudyReviewLogs,
    StudyChunks,
    RecentPoems,
    UserPoems,
    UserPoemPassages,
    StudyChunkReviewLogs,
  ],
)
class StudyDatabase extends _$StudyDatabase {
  StudyDatabase(super.e);

  @override
  int get schemaVersion => 5;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await createUserPoemSearchObjects();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(studyChunks);
      }
      if (from < 3) {
        await m.createTable(recentPoems);
      }
      if (from < 4) {
        await m.createTable(userPoems);
        await m.createTable(userPoemPassages);
        await createUserPoemSearchObjects();
      }
      if (from < 5) {
        await m.createTable(studyChunkReviewLogs);
      }
    },
  );

  /// Creates FTS5 virtual tables, indexes, and sync triggers for user poems.
  Future<void> createUserPoemSearchObjects() async {
    await customStatement(
      // ignore: lines_longer_than_80_chars // SQL statement
      "CREATE VIRTUAL TABLE IF NOT EXISTS user_poems_fts USING fts5(title, author_names, body, content='user_poems', content_rowid='id', prefix='2 3', tokenize='unicode61 remove_diacritics 2')",
    );
    await customStatement(
      'CREATE VIRTUAL TABLE IF NOT EXISTS user_passages_fts USING '
      "fts5(search_text, content='user_poem_passages', content_rowid='id')",
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS user_poem_passages_poem_id_idx '
      'ON user_poem_passages (user_poem_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS user_poems_content_hash_idx '
      'ON user_poems (content_hash)',
    );
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS user_poems_ai AFTER INSERT ON user_poems BEGIN
        INSERT INTO user_poems_fts (rowid, title, author_names, body)
        VALUES (new.id, new.title, new.author_names, new.body);
      END;
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS user_poems_ad AFTER DELETE ON user_poems BEGIN
        INSERT INTO user_poems_fts (user_poems_fts, rowid, title, author_names, body)
        VALUES ('delete', old.id, old.title, old.author_names, old.body);
      END;
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS user_poems_au AFTER UPDATE ON user_poems BEGIN
        INSERT INTO user_poems_fts (user_poems_fts, rowid, title, author_names, body)
        VALUES ('delete', old.id, old.title, old.author_names, old.body);
        INSERT INTO user_poems_fts (rowid, title, author_names, body)
        VALUES (new.id, new.title, new.author_names, new.body);
      END;
    ''');
  }
}
