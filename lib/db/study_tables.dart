// coverage:ignore-file
import 'package:drift/drift.dart';

/// Review state, keyed by stable corpus identity.
///
/// Lives in the study database, never in a downloadable corpus pack, so
/// review history survives corpus replacement.
class StudyCards extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Stable poem identity from the corpus builder, not a local row id.
  TextColumn get poemKey => text().withLength(min: 1, max: 256).unique()();

  /// FSRS `State` value.
  IntColumn get state => integer()();
  IntColumn get step => integer().nullable()();
  RealColumn get stability => real().nullable()();
  RealColumn get difficulty => real().nullable()();

  /// UTC epoch milliseconds. Integers keep due-ordering exact.
  IntColumn get dueMillis => integer()();
  IntColumn get lastReviewMillis => integer().nullable()();
}

class StudyReviewLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get cardId => integer().references(StudyCards, #id)();

  /// FSRS `Rating` value.
  IntColumn get rating => integer()();

  /// UTC epoch milliseconds.
  IntColumn get reviewMillis => integer()();
  IntColumn get reviewDurationMillis => integer().nullable()();

  /// One review slot per card and instant: retries of the same submission
  /// collide instead of scheduling twice. First submission wins.
  @override
  List<String> get customConstraints => [
    'UNIQUE (card_id, review_millis)',
  ];
}

/// Spaced repetition state for one poem chunk (stanza or line group).
///
/// Tracks FSRS scheduling, mistake counts, last word-level mistakes, and
/// learning status (`mistake`, `unlearned`, `mastered`) independently per
/// chunk so learners can drill problem stanzas and unlearned sections.
class StudyChunks extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Stable poem identity matching `StudyCards.poemKey`.
  TextColumn get poemKey => text().withLength(min: 1, max: 256)();

  /// Zero-based chunk index within the poem.
  IntColumn get chunkIndex => integer()();

  /// Inclusive start token index in the normalized poem.
  IntColumn get startToken => integer()();

  /// Exclusive end token index in the normalized poem.
  IntColumn get endToken => integer()();

  /// Zero-based inclusive first line index.
  IntColumn get startLine => integer()();

  /// Zero-based inclusive last line index.
  IntColumn get endLine => integer()();

  /// Short opening line preview of the chunk.
  TextColumn get excerpt => text()();

  /// Learning status: `mistake`, `unlearned`, or `mastered`.
  TextColumn get status => text()();

  /// Number of wrong/skipped/substituted words in the latest attempt.
  IntColumn get wrongWordsCount => integer().withDefault(const Constant(0))();

  /// Total words in this chunk.
  IntColumn get totalWordsCount => integer()();

  /// Accuracy of the latest attempt in [0.0, 1.0].
  RealColumn get lastScore => real().withDefault(const Constant(0))();

  /// Compact JSON of the latest word mistakes, null when none.
  TextColumn get lastMistakesJson => text().nullable()();

  /// FSRS `State` value.
  IntColumn get state => integer()();
  IntColumn get step => integer().nullable()();
  RealColumn get stability => real().nullable()();
  RealColumn get difficulty => real().nullable()();

  /// UTC epoch milliseconds when this chunk is next due for review.
  IntColumn get dueMillis => integer()();
  IntColumn get lastReviewMillis => integer().nullable()();

  /// UTC epoch milliseconds of the latest update to this chunk.
  IntColumn get updatedAtMillis => integer()();

  @override
  List<String> get customConstraints => [
    'UNIQUE (poem_key, start_token, end_token)',
  ];
}

/// Locally persisted reading history ordered by most recently opened poem.
class RecentPoems extends Table {
  /// Stable poem identity matching `StudyCards.poemKey`.
  TextColumn get poemKey => text().withLength(min: 1, max: 256)();

  /// Database row id of the poem inside its language pack.
  IntColumn get poemId => integer()();

  /// Display title of the poem.
  TextColumn get title => text()();

  /// Comma-separated author names.
  TextColumn get authorNames => text()();

  /// Corpus language code (`ru`, `en`).
  TextColumn get language => text().withLength(min: 1, max: 16)();

  /// UTC epoch milliseconds when the poem was last opened.
  IntColumn get lastOpenedMillis => integer()();

  @override
  Set<Column<Object>> get primaryKey => {poemKey};
}

/// User-imported literary works persisted outside replaceable corpus packs.
///
/// Stored in `study.db` with a `user:`-prefixed [poemKey] so imported works
/// survive corpus updates, reinstalls, and language toggles.
class UserPoems extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Stable unique identity prefixed with `user:` (e.g. `user:<32-hex>`).
  TextColumn get poemKey => text().withLength(min: 1, max: 256).unique()();

  /// Display title of the work.
  TextColumn get title => text()();

  /// Comma-separated author names, empty when unspecified.
  TextColumn get authorNames => text().withDefault(const Constant(''))();

  /// Full text body preserving line and stanza breaks.
  TextColumn get body => text()();

  /// Optional publication or composition year.
  TextColumn get year => text().nullable()();

  /// Language code (`ru` or `en`).
  TextColumn get language => text().withLength(min: 2, max: 5)();

  /// SHA-256 hex digest of normalized body text for duplicate detection.
  TextColumn get contentHash => text().withLength(min: 64, max: 64)();

  /// Optional original URL when imported from the web.
  TextColumn get sourceUrl => text().nullable()();

  /// UTC epoch milliseconds when created.
  IntColumn get createdAtMillis => integer()();

  /// UTC epoch milliseconds when last updated.
  IntColumn get updatedAtMillis => integer()();
}

/// Sliding normalized recitation passages for [UserPoems] enabling free-mode
/// recitation discovery without touching read-only corpus FTS packs.
class UserPoemPassages extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get userPoemId => integer().references(UserPoems, #id)();
  IntColumn get startToken => integer()();
  IntColumn get endToken => integer()();
  TextColumn get searchText => text()();
}

/// Per-chunk review history powering daily review counts, streaks,
/// new-chunk pacing budgets, and grade undo.
class StudyChunkReviewLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get chunkId => integer()();
  TextColumn get poemKey => text().withLength(min: 1, max: 256)();
  IntColumn get rating => integer()();
  IntColumn get reviewMillis => integer()();
  BoolColumn get wasNewChunk => boolean().withDefault(const Constant(false))();
}
