import 'package:drift/drift.dart';
// DriftRemoteException is only exported through the experimental remote
// API, and this use only reads its failure cause.
// ignore: implementation_imports
import 'package:drift/src/remote/communication.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:sqlite3/common.dart';

/// SQLITE_BUSY: a concurrent transaction holds the write lock.
const _sqliteBusy = 5;

/// SQLITE_CONSTRAINT_UNIQUE: a concurrent insert won the unique slot.
const _sqliteConstraintUnique = 2067;

/// SQLite primary result code for [error], unwrapping the isolate
/// boundary: drift serves databases from a background isolate and
/// surfaces failures as [DriftRemoteException]. Null when the error is
/// not a SQLite failure.
int? _sqliteResultCode(Object error) {
  final cause = error is DriftRemoteException ? error.remoteCause : error;
  return cause is SqliteException ? cause.resultCode : null;
}

/// SQLite extended result code for [error]. See [_sqliteResultCode].
int? _sqliteExtendedCode(Object error) {
  final cause = error is DriftRemoteException ? error.remoteCause : error;
  return cause is SqliteException ? cause.extendedResultCode : null;
}

/// Persists FSRS scheduling state, keyed by stable poem keys.
/// Cards are database-allocated (never time-based ids) and all datetimes
/// are stored as UTC epoch milliseconds. Review submission recomputes from
/// the stored card inside one transaction, and one (card, instant) slot
/// accepts a single review, so retried submissions cannot schedule twice.
/// The repository never grades recitation itself: callers pass an explicit
/// [fsrs.Rating].
class StudyRepository {
  StudyRepository(this._db, {fsrs.Scheduler? scheduler})
    : _scheduler = scheduler ?? fsrs.Scheduler();

  final StudyDatabase _db;
  final fsrs.Scheduler _scheduler;

  /// Returns the card for [poemKey], creating a new learning card when the
  /// poem has never been reviewed.
  Future<fsrs.Card> getOrCreateCard(String poemKey) {
    return _db.transaction(() => _getOrCreateCard(poemKey));
  }

  /// Cards due at [asOf] (default now), earliest first, at most [limit].
  Future<List<fsrs.Card>> dueCards({DateTime? asOf, int limit = 20}) async {
    final at = (asOf ?? DateTime.now().toUtc()).toUtc();
    final rows =
        await (_db.select(_db.studyCards)
              ..where(
                (card) => card.dueMillis.isSmallerOrEqualValue(
                  at.millisecondsSinceEpoch,
                ),
              )
              ..orderBy([(card) => OrderingTerm.asc(card.dueMillis)])
              ..limit(limit))
            .get();
    return [for (final row in rows) _toCard(row)];
  }

  /// Stable poem keys due at [asOf] (default now), earliest first.
  Future<List<String>> duePoemKeys({DateTime? asOf, int limit = 20}) async {
    final at = (asOf ?? DateTime.now().toUtc()).toUtc();
    final rows =
        await (_db.select(_db.studyCards)
              ..where(
                (card) => card.dueMillis.isSmallerOrEqualValue(
                  at.millisecondsSinceEpoch,
                ),
              )
              ..orderBy([(card) => OrderingTerm.asc(card.dueMillis)])
              ..limit(limit))
            .get();
    return [for (final row in rows) row.poemKey];
  }

  /// Review logs for [poemKey], newest first. Empty for unseen poems.
  Future<List<fsrs.ReviewLog>> reviewHistory(String poemKey) async {
    final card = await (_db.select(
      _db.studyCards,
    )..where((row) => row.poemKey.equals(poemKey))).getSingleOrNull();
    if (card == null) return [];
    final rows =
        await (_db.select(_db.studyReviewLogs)
              ..where((log) => log.cardId.equals(card.id))
              ..orderBy([(log) => OrderingTerm.desc(log.reviewMillis)]))
            .get();
    return [for (final row in rows) _toLog(row)];
  }

  /// Applies [rating] to the card for [poemKey] and records the review.
  ///
  /// [reviewDateTime] defaults to now and is normalized to UTC, as FSRS
  /// requires. A repeated submission for the same card and instant returns
  /// the stored outcome without rescheduling; the first submission wins.
  Future<({fsrs.Card card, fsrs.ReviewLog log})> submitReview({
    required String poemKey,
    required fsrs.Rating rating,
    DateTime? reviewDateTime,
    int? reviewDuration,
  }) async {
    final at = (reviewDateTime ?? DateTime.now().toUtc()).toUtc();
    // A busy snapshot (concurrent writer) backs off and retries; anything
    // else propagates. Five attempts ride out submission bursts without
    // spinning forever on a wedged lock.
    for (var attempt = 0; ; attempt++) {
      try {
        return await _db.transaction(
          () => _submitOnce(
            poemKey: poemKey,
            rating: rating,
            at: at,
            reviewDuration: reviewDuration,
          ),
        );
      } on Exception catch (error) {
        if (_sqliteResultCode(error) != _sqliteBusy || attempt >= 4) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 50 * (attempt + 1)));
      }
    }
  }

  Future<({fsrs.Card card, fsrs.ReviewLog log})> _submitOnce({
    required String poemKey,
    required fsrs.Rating rating,
    required DateTime at,
    required int? reviewDuration,
  }) async {
    final card = await _getOrCreateCard(poemKey);
    final existing =
        await (_db.select(_db.studyReviewLogs)..where(
              (log) =>
                  log.cardId.equals(card.cardId) &
                  log.reviewMillis.equals(at.millisecondsSinceEpoch),
            ))
            .getSingleOrNull();
    if (existing != null) return (card: card, log: _toLog(existing));

    final result = _scheduler.reviewCard(
      card,
      rating,
      reviewDateTime: at,
      reviewDuration: reviewDuration,
    );
    // The log insert claims the slot first: on a lost race nothing has
    // been rescheduled yet, so returning the winner leaves no stale
    // loser state behind.
    try {
      await _db
          .into(_db.studyReviewLogs)
          .insert(
            StudyReviewLogsCompanion.insert(
              cardId: card.cardId,
              rating: rating.value,
              reviewMillis: at.millisecondsSinceEpoch,
              reviewDurationMillis: Value(reviewDuration),
            ),
          );
    } on Exception catch (error) {
      // A concurrent submission won this slot: return its outcome
      // instead of scheduling twice.
      if (_sqliteExtendedCode(error) != _sqliteConstraintUnique) rethrow;
      final winner =
          await (_db.select(_db.studyReviewLogs)..where(
                (log) =>
                    log.cardId.equals(card.cardId) &
                    log.reviewMillis.equals(at.millisecondsSinceEpoch),
              ))
              .getSingleOrNull();
      if (winner == null) rethrow;
      final fresh =
          await (_db.select(_db.studyCards)..where(
                (row) => row.id.equals(card.cardId),
              ))
              .getSingle();
      return (card: _toCard(fresh), log: _toLog(winner));
    }
    await (_db.update(
      _db.studyCards,
    )..where((row) => row.id.equals(card.cardId))).write(
      StudyCardsCompanion(
        state: Value(result.card.state.value),
        step: Value(result.card.step),
        stability: Value(result.card.stability),
        difficulty: Value(result.card.difficulty),
        dueMillis: Value(result.card.due.millisecondsSinceEpoch),
        lastReviewMillis: Value(
          result.card.lastReview?.millisecondsSinceEpoch,
        ),
      ),
    );
    return (card: result.card, log: result.reviewLog);
  }

  Future<fsrs.Card> _getOrCreateCard(String poemKey, {DateTime? now}) async {
    final existing =
        await (_db.select(_db.studyCards)..where(
              (row) => row.poemKey.equals(poemKey),
            ))
            .getSingleOrNull();
    if (existing != null) return _toCard(existing);

    final at = (now ?? DateTime.now().toUtc()).toUtc();
    try {
      final id = await _db
          .into(_db.studyCards)
          .insert(
            StudyCardsCompanion.insert(
              poemKey: poemKey,
              state: fsrs.State.learning.value,
              dueMillis: at.millisecondsSinceEpoch,
            ),
          );
      return fsrs.Card(cardId: id, due: at);
    } on Exception catch (error) {
      // A concurrent creation won the poem key: use its card.
      if (_sqliteExtendedCode(error) != _sqliteConstraintUnique) rethrow;
      final winner =
          await (_db.select(_db.studyCards)..where(
                (row) => row.poemKey.equals(poemKey),
              ))
              .getSingleOrNull();
      if (winner != null) return _toCard(winner);
      rethrow;
    }
  }

  fsrs.Card _toCard(StudyCard row) => fsrs.Card(
    cardId: row.id,
    state: fsrs.State.fromValue(row.state),
    step: row.step,
    stability: row.stability,
    difficulty: row.difficulty,
    due: DateTime.fromMillisecondsSinceEpoch(row.dueMillis, isUtc: true),
    lastReview: row.lastReviewMillis == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            row.lastReviewMillis!,
            isUtc: true,
          ),
  );

  fsrs.ReviewLog _toLog(StudyReviewLog row) => fsrs.ReviewLog(
    cardId: row.cardId,
    rating: fsrs.Rating.fromValue(row.rating),
    reviewDateTime: DateTime.fromMillisecondsSinceEpoch(
      row.reviewMillis,
      isUtc: true,
    ),
    reviewDuration: row.reviewDurationMillis,
  );

  fsrs.Card _chunkToCard(StudyChunk row) => fsrs.Card(
    cardId: row.id,
    state: fsrs.State.fromValue(row.state),
    step: row.step,
    stability: row.stability,
    difficulty: row.difficulty,
    due: DateTime.fromMillisecondsSinceEpoch(row.dueMillis, isUtc: true),
    lastReview: row.lastReviewMillis == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            row.lastReviewMillis!,
            isUtc: true,
          ),
  );

  /// Whether [poemKey] already has a spaced-repetition card.
  Future<bool> isStudyingPoem(String poemKey) async {
    final row = await (_db.select(
      _db.studyCards,
    )..where((card) => card.poemKey.equals(poemKey))).getSingleOrNull();
    return row != null;
  }

  /// Adds [poemKey] to spaced repetition and creates `unlearned` chunk entries
  /// for each stanza/chunk of [poemBody] that does not already exist.
  ///
  /// Existing chunk progress is preserved for matching stanzas; obsolete chunks
  /// whose boundaries no longer match [poemBody] are removed.
  Future<List<StudyChunk>> addPoemToStudy({
    required String poemKey,
    required String poemBody,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now().toUtc()).toUtc();
    return _db.transaction(() async {
      await _getOrCreateCard(poemKey, now: at);
      final normalized = normalizeRecitationText(poemBody);
      final chunks = splitPoemIntoChunks(normalized);
      final atMillis = at.millisecondsSinceEpoch;
      await _reconcileChunks(poemKey, chunks, atMillis);
      return chunksForPoem(poemKey);
    });
  }

  /// Reconciles stored chunks for [poemKey] against the current stanza
  /// boundaries of [poemBody].
  ///
  /// Removes obsolete chunks whose `(startToken, endToken)` no longer match
  /// [splitPoemIntoChunks], updates line/index metadata on surviving chunks
  /// (preserving their FSRS progress), and inserts any newly formed stanzas
  /// as `unlearned`. Returns true if any row was modified.
  Future<bool> syncPoemChunks({
    required String poemKey,
    required String poemBody,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now().toUtc()).toUtc();
    final chunks = splitPoemIntoChunks(normalizeRecitationText(poemBody));
    return _db.transaction(() async {
      final existing = await chunksForPoem(poemKey);
      if (existing.isEmpty) return false;
      final validSpans = <(int, int)>{
        for (final chunk in chunks) (chunk.startToken, chunk.endToken),
      };
      final hasObsolete = existing.any(
        (row) => !validSpans.contains((row.startToken, row.endToken)),
      );
      return _reconcileChunks(
        poemKey,
        chunks,
        at.millisecondsSinceEpoch,
        insertMissing: hasObsolete,
      );
    });
  }

  Future<bool> _reconcileChunks(
    String poemKey,
    List<PoemChunk> chunks,
    int atMillis, {
    bool insertMissing = true,
  }) async {
    final existing = await chunksForPoem(poemKey);
    final existingBySpan = <(int, int), StudyChunk>{
      for (final row in existing) (row.startToken, row.endToken): row,
    };
    final validSpans = <(int, int)>{
      for (final chunk in chunks) (chunk.startToken, chunk.endToken),
    };
    var changed = false;

    for (final row in existing) {
      if (!validSpans.contains((row.startToken, row.endToken))) {
        await (_db.delete(
          _db.studyChunks,
        )..where((r) => r.id.equals(row.id))).go();
        changed = true;
      }
    }

    for (final chunk in chunks) {
      final match = existingBySpan[(chunk.startToken, chunk.endToken)];
      if (match == null) {
        if (!insertMissing) continue;
        await _db
            .into(_db.studyChunks)
            .insert(
              StudyChunksCompanion.insert(
                poemKey: poemKey,
                chunkIndex: chunk.index,
                startToken: chunk.startToken,
                endToken: chunk.endToken,
                startLine: chunk.startLine,
                endLine: chunk.endLine,
                excerpt: chunk.excerpt,
                status: StudyChunkStatus.unlearned.value,
                totalWordsCount: chunk.tokenCount,
                state: fsrs.State.learning.value,
                dueMillis: atMillis,
                updatedAtMillis: atMillis,
              ),
              mode: InsertMode.insertOrIgnore,
            );
        changed = true;
      } else if (match.chunkIndex != chunk.index ||
          match.startLine != chunk.startLine ||
          match.endLine != chunk.endLine) {
        await (_db.update(
          _db.studyChunks,
        )..where((r) => r.id.equals(match.id))).write(
          StudyChunksCompanion(
            chunkIndex: Value(chunk.index),
            startLine: Value(chunk.startLine),
            endLine: Value(chunk.endLine),
            excerpt: Value(chunk.excerpt),
          ),
        );
        changed = true;
      }
    }
    return changed;
  }

  /// Records a completed recitation attempt into spaced repetition.
  ///
  /// Ensures [poemKey] has a `StudyCards` row and updates per-chunk status:
  /// - chunks with wrong/skipped/substituted words become `mistake` (due now),
  /// - cleanly recited chunks become `mastered` and advance via FSRS,
  /// - partially recited or untouched new chunks become `unlearned`.
  Future<RecitationStudySummary> recordRecitation({
    required String poemKey,
    required NormalizedText normalizedText,
    required List<WordFeedback> feedback,
    DateTime? now,
  }) async {
    final result = await recordRecitationWithSnapshot(
      poemKey: poemKey,
      normalizedText: normalizedText,
      feedback: feedback,
      now: now,
    );
    return result.summary;
  }

  /// Records a completed recitation attempt into spaced repetition and returns
  /// a [RecitationTakeSnapshot] so the take can be undone or re-rated without
  /// double-counting reviews.
  Future<RecitationRecordResult> recordRecitationWithSnapshot({
    required String poemKey,
    required NormalizedText normalizedText,
    required List<WordFeedback> feedback,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now().toUtc()).toUtc();
    final atMillis = at.millisecondsSinceEpoch;
    return _db.transaction(() async {
      final previousCard = await (_db.select(
        _db.studyCards,
      )..where((row) => row.poemKey.equals(poemKey))).getSingleOrNull();
      final previousChunks = await chunksForPoem(poemKey);
      final existed = previousCard != null;
      final poemCard = await _getOrCreateCard(poemKey, now: at);
      final evaluations = evaluateRecitationChunks(
        normalized: normalizedText,
        feedback: feedback,
      );
      final attemptedEvaluations = [
        for (final eval in evaluations)
          if (eval.wasAttempted) eval,
      ];
      final validSpans = <(int, int)>{
        for (final eval in evaluations)
          (eval.chunk.startToken, eval.chunk.endToken),
      };
      for (final row in previousChunks) {
        if (!validSpans.contains((row.startToken, row.endToken))) {
          await (_db.delete(
            _db.studyChunks,
          )..where((r) => r.id.equals(row.id))).go();
        }
      }
      var mistakeChunks = 0;
      var unlearnedChunks = 0;
      var masteredChunks = 0;

      for (final eval in evaluations) {
        final chunk = eval.chunk;
        final existing =
            await (_db.select(_db.studyChunks)..where(
                  (row) =>
                      row.poemKey.equals(poemKey) &
                      row.startToken.equals(chunk.startToken) &
                      row.endToken.equals(chunk.endToken),
                ))
                .getSingleOrNull();

        if (!eval.wasAttempted) {
          if (existing == null) {
            await _db
                .into(_db.studyChunks)
                .insert(
                  StudyChunksCompanion.insert(
                    poemKey: poemKey,
                    chunkIndex: chunk.index,
                    startToken: chunk.startToken,
                    endToken: chunk.endToken,
                    startLine: chunk.startLine,
                    endLine: chunk.endLine,
                    excerpt: chunk.excerpt,
                    status: StudyChunkStatus.unlearned.value,
                    totalWordsCount: chunk.tokenCount,
                    state: fsrs.State.learning.value,
                    dueMillis: atMillis,
                    updatedAtMillis: atMillis,
                  ),
                  mode: InsertMode.insertOrIgnore,
                );
            unlearnedChunks++;
          }
          continue;
        }

        if (eval.status == StudyChunkStatus.mistake) {
          mistakeChunks++;
          final mistakesJson = encodeMistakesJson(eval.mistakes);
          if (existing == null) {
            await _db
                .into(_db.studyChunks)
                .insert(
                  StudyChunksCompanion.insert(
                    poemKey: poemKey,
                    chunkIndex: chunk.index,
                    startToken: chunk.startToken,
                    endToken: chunk.endToken,
                    startLine: chunk.startLine,
                    endLine: chunk.endLine,
                    excerpt: chunk.excerpt,
                    status: StudyChunkStatus.mistake.value,
                    wrongWordsCount: Value(eval.wrongWords),
                    totalWordsCount: chunk.tokenCount,
                    lastScore: Value(eval.score),
                    lastMistakesJson: Value(mistakesJson),
                    state: fsrs.State.learning.value,
                    dueMillis: atMillis,
                    lastReviewMillis: Value(atMillis),
                    updatedAtMillis: atMillis,
                  ),
                );
          } else {
            final reviewed = _scheduler.reviewCard(
              _chunkToCard(existing),
              fsrs.Rating.again,
              reviewDateTime: at,
            );
            await (_db.update(
              _db.studyChunks,
            )..where((row) => row.id.equals(existing.id))).write(
              StudyChunksCompanion(
                status: Value(StudyChunkStatus.mistake.value),
                wrongWordsCount: Value(eval.wrongWords),
                lastScore: Value(eval.score),
                lastMistakesJson: Value(mistakesJson),
                state: Value(reviewed.card.state.value),
                step: Value(reviewed.card.step),
                stability: Value(reviewed.card.stability),
                difficulty: Value(reviewed.card.difficulty),
                dueMillis: Value(atMillis),
                lastReviewMillis: Value(atMillis),
                updatedAtMillis: Value(atMillis),
              ),
            );
          }
        } else if (eval.status == StudyChunkStatus.mastered) {
          masteredChunks++;
          final baseCard = existing != null
              ? _chunkToCard(existing)
              : fsrs.Card(cardId: 0, due: at);
          final reviewed = _scheduler.reviewCard(
            baseCard,
            fsrs.Rating.good,
            reviewDateTime: at,
          );
          if (existing == null) {
            await _db
                .into(_db.studyChunks)
                .insert(
                  StudyChunksCompanion.insert(
                    poemKey: poemKey,
                    chunkIndex: chunk.index,
                    startToken: chunk.startToken,
                    endToken: chunk.endToken,
                    startLine: chunk.startLine,
                    endLine: chunk.endLine,
                    excerpt: chunk.excerpt,
                    status: StudyChunkStatus.mastered.value,
                    wrongWordsCount: const Value(0),
                    totalWordsCount: chunk.tokenCount,
                    lastScore: Value(eval.score),
                    state: reviewed.card.state.value,
                    step: Value(reviewed.card.step),
                    stability: Value(reviewed.card.stability),
                    difficulty: Value(reviewed.card.difficulty),
                    dueMillis: reviewed.card.due.millisecondsSinceEpoch,
                    lastReviewMillis: Value(atMillis),
                    updatedAtMillis: atMillis,
                  ),
                );
          } else {
            await (_db.update(
              _db.studyChunks,
            )..where((row) => row.id.equals(existing.id))).write(
              StudyChunksCompanion(
                status: Value(StudyChunkStatus.mastered.value),
                wrongWordsCount: const Value(0),
                lastScore: Value(eval.score),
                lastMistakesJson: const Value(null),
                state: Value(reviewed.card.state.value),
                step: Value(reviewed.card.step),
                stability: Value(reviewed.card.stability),
                difficulty: Value(reviewed.card.difficulty),
                dueMillis: Value(reviewed.card.due.millisecondsSinceEpoch),
                lastReviewMillis: Value(atMillis),
                updatedAtMillis: Value(atMillis),
              ),
            );
          }
        } else {
          unlearnedChunks++;
          if (existing == null) {
            await _db
                .into(_db.studyChunks)
                .insert(
                  StudyChunksCompanion.insert(
                    poemKey: poemKey,
                    chunkIndex: chunk.index,
                    startToken: chunk.startToken,
                    endToken: chunk.endToken,
                    startLine: chunk.startLine,
                    endLine: chunk.endLine,
                    excerpt: chunk.excerpt,
                    status: StudyChunkStatus.unlearned.value,
                    wrongWordsCount: const Value(0),
                    totalWordsCount: chunk.tokenCount,
                    lastScore: Value(eval.score),
                    state: fsrs.State.learning.value,
                    dueMillis: atMillis,
                    updatedAtMillis: atMillis,
                  ),
                );
          } else {
            await (_db.update(
              _db.studyChunks,
            )..where((row) => row.id.equals(existing.id))).write(
              StudyChunksCompanion(
                status: Value(StudyChunkStatus.unlearned.value),
                wrongWordsCount: const Value(0),
                lastScore: Value(eval.score),
                lastMistakesJson: const Value(null),
                dueMillis: Value(atMillis),
                updatedAtMillis: Value(atMillis),
              ),
            );
          }
        }
      }

      if (mistakeChunks > 0 && poemCard.due.isAfter(at)) {
        await (_db.update(
          _db.studyCards,
        )..where((row) => row.id.equals(poemCard.cardId))).write(
          StudyCardsCompanion(dueMillis: Value(atMillis)),
        );
      }

      final summary = RecitationStudySummary(
        addedPoem: !existed,
        mistakeChunks: mistakeChunks,
        unlearnedChunks: unlearnedChunks,
        masteredChunks: masteredChunks,
      );
      final snapshot = RecitationTakeSnapshot(
        poemKey: poemKey,
        cardExistedBefore: existed,
        previousCard: previousCard,
        previousChunks: List<StudyChunk>.unmodifiable(previousChunks),
        allEvaluations: List<ChunkRecitationEvaluation>.unmodifiable(
          evaluations,
        ),
        attemptedEvaluations: List<ChunkRecitationEvaluation>.unmodifiable(
          attemptedEvaluations,
        ),
        recordedAt: at,
      );
      return RecitationRecordResult(summary: summary, snapshot: snapshot);
    });
  }

  /// Restores the database state for `snapshot.poemKey` to its exact state
  /// prior to recording the recitation take, removing any review logs created
  /// at or after `snapshot.recordedAt`.
  Future<void> restoreRecitationSnapshot(RecitationTakeSnapshot snapshot) {
    return _db.transaction(() => _restoreRecitationSnapshotInTxn(snapshot));
  }

  Future<void> _restoreRecitationSnapshotInTxn(
    RecitationTakeSnapshot snapshot,
  ) async {
    final atMillis = snapshot.recordedAt.millisecondsSinceEpoch;
    await (_db.delete(
      _db.studyChunks,
    )..where((row) => row.poemKey.equals(snapshot.poemKey))).go();
    await (_db.delete(_db.studyChunkReviewLogs)..where(
          (log) =>
              log.poemKey.equals(snapshot.poemKey) &
              log.reviewMillis.isBiggerOrEqualValue(atMillis),
        ))
        .go();
    for (final row in snapshot.previousChunks) {
      await _db
          .into(_db.studyChunks)
          .insert(
            StudyChunksCompanion.insert(
              id: Value(row.id),
              poemKey: row.poemKey,
              chunkIndex: row.chunkIndex,
              startToken: row.startToken,
              endToken: row.endToken,
              startLine: row.startLine,
              endLine: row.endLine,
              excerpt: row.excerpt,
              status: row.status,
              wrongWordsCount: Value(row.wrongWordsCount),
              totalWordsCount: row.totalWordsCount,
              lastScore: Value(row.lastScore),
              lastMistakesJson: Value(row.lastMistakesJson),
              state: row.state,
              step: Value(row.step),
              stability: Value(row.stability),
              difficulty: Value(row.difficulty),
              dueMillis: row.dueMillis,
              lastReviewMillis: Value(row.lastReviewMillis),
              updatedAtMillis: row.updatedAtMillis,
            ),
          );
    }
    if (!snapshot.cardExistedBefore) {
      await _deletePoemCard(snapshot.poemKey);
    } else if (snapshot.previousCard != null) {
      final prev = snapshot.previousCard!;
      await (_db.update(
        _db.studyCards,
      )..where((row) => row.poemKey.equals(snapshot.poemKey))).write(
        StudyCardsCompanion(
          state: Value(prev.state),
          step: Value(prev.step),
          stability: Value(prev.stability),
          difficulty: Value(prev.difficulty),
          dueMillis: Value(prev.dueMillis),
          lastReviewMillis: Value(prev.lastReviewMillis),
        ),
      );
    }
  }

  /// Re-applies [rating] uniformly across all attempted chunks in [snapshot]
  /// by restoring the pre-take snapshot first inside one transaction so
  /// repeated overrides never double-schedule or duplicate review logs.
  Future<void> overrideRecitationRating({
    required RecitationTakeSnapshot snapshot,
    required fsrs.Rating rating,
  }) {
    final at = snapshot.recordedAt;
    final atMillis = at.millisecondsSinceEpoch;
    return _db.transaction(() async {
      await _restoreRecitationSnapshotInTxn(snapshot);
      final poemCard = await _getOrCreateCard(snapshot.poemKey, now: at);
      final attemptedBySpan = <(int, int), ChunkRecitationEvaluation>{
        for (final eval in snapshot.attemptedEvaluations)
          (eval.chunk.startToken, eval.chunk.endToken): eval,
      };
      for (final eval in snapshot.allEvaluations) {
        final chunk = eval.chunk;
        final existing =
            await (_db.select(_db.studyChunks)..where(
                  (row) =>
                      row.poemKey.equals(snapshot.poemKey) &
                      row.startToken.equals(chunk.startToken) &
                      row.endToken.equals(chunk.endToken),
                ))
                .getSingleOrNull();
        if (!attemptedBySpan.containsKey((chunk.startToken, chunk.endToken))) {
          if (existing == null) {
            await _db
                .into(_db.studyChunks)
                .insert(
                  StudyChunksCompanion.insert(
                    poemKey: snapshot.poemKey,
                    chunkIndex: chunk.index,
                    startToken: chunk.startToken,
                    endToken: chunk.endToken,
                    startLine: chunk.startLine,
                    endLine: chunk.endLine,
                    excerpt: chunk.excerpt,
                    status: StudyChunkStatus.unlearned.value,
                    totalWordsCount: chunk.tokenCount,
                    state: fsrs.State.learning.value,
                    dueMillis: atMillis,
                    updatedAtMillis: atMillis,
                  ),
                  mode: InsertMode.insertOrIgnore,
                );
          }
          continue;
        }

        final wasNewChunk =
            existing == null || existing.lastReviewMillis == null;
        final currentStatus = existing == null
            ? StudyChunkStatus.unlearned
            : StudyChunkStatus.fromValue(existing.status);
        final baseCard = existing != null
            ? _chunkToCard(existing)
            : fsrs.Card(cardId: 0, due: at);
        final reviewed = _scheduler.reviewCard(
          baseCard,
          rating,
          reviewDateTime: at,
        );
        final hasMistakes = eval.mistakes.isNotEmpty;
        final StudyChunkStatus nextStatus;
        final int nextWrongWords;
        final String? nextMistakesJson;
        final double nextScore;
        switch (rating) {
          case fsrs.Rating.again:
            nextStatus = hasMistakes
                ? StudyChunkStatus.mistake
                : StudyChunkStatus.unlearned;
            nextWrongWords = hasMistakes ? eval.wrongWords : 0;
            nextMistakesJson = hasMistakes
                ? encodeMistakesJson(eval.mistakes)
                : null;
            nextScore = eval.score;
          case fsrs.Rating.hard:
            if (currentStatus == StudyChunkStatus.mastered && !hasMistakes) {
              nextStatus = StudyChunkStatus.mastered;
              nextWrongWords = 0;
              nextMistakesJson = null;
              nextScore = eval.score;
            } else if (hasMistakes) {
              nextStatus = StudyChunkStatus.mistake;
              nextWrongWords = eval.wrongWords;
              nextMistakesJson = encodeMistakesJson(eval.mistakes);
              nextScore = eval.score;
            } else {
              nextStatus = StudyChunkStatus.unlearned;
              nextWrongWords = 0;
              nextMistakesJson = null;
              nextScore = eval.score;
            }
          case fsrs.Rating.good:
          case fsrs.Rating.easy:
            nextStatus = StudyChunkStatus.mastered;
            nextWrongWords = 0;
            nextMistakesJson = null;
            nextScore = 1;
        }

        final int chunkId;
        if (existing == null) {
          chunkId = await _db
              .into(_db.studyChunks)
              .insert(
                StudyChunksCompanion.insert(
                  poemKey: snapshot.poemKey,
                  chunkIndex: chunk.index,
                  startToken: chunk.startToken,
                  endToken: chunk.endToken,
                  startLine: chunk.startLine,
                  endLine: chunk.endLine,
                  excerpt: chunk.excerpt,
                  status: nextStatus.value,
                  wrongWordsCount: Value(nextWrongWords),
                  totalWordsCount: chunk.tokenCount,
                  lastScore: Value(nextScore),
                  lastMistakesJson: Value(nextMistakesJson),
                  state: reviewed.card.state.value,
                  step: Value(reviewed.card.step),
                  stability: Value(reviewed.card.stability),
                  difficulty: Value(reviewed.card.difficulty),
                  dueMillis: reviewed.card.due.millisecondsSinceEpoch,
                  lastReviewMillis: Value(atMillis),
                  updatedAtMillis: atMillis,
                ),
              );
        } else {
          chunkId = existing.id;
          await (_db.update(
            _db.studyChunks,
          )..where((row) => row.id.equals(existing.id))).write(
            StudyChunksCompanion(
              status: Value(nextStatus.value),
              wrongWordsCount: Value(nextWrongWords),
              lastScore: Value(nextScore),
              lastMistakesJson: Value(nextMistakesJson),
              state: Value(reviewed.card.state.value),
              step: Value(reviewed.card.step),
              stability: Value(reviewed.card.stability),
              difficulty: Value(reviewed.card.difficulty),
              dueMillis: Value(reviewed.card.due.millisecondsSinceEpoch),
              lastReviewMillis: Value(atMillis),
              updatedAtMillis: Value(atMillis),
            ),
          );
        }

        await _db
            .into(_db.studyChunkReviewLogs)
            .insert(
              StudyChunkReviewLogsCompanion.insert(
                chunkId: chunkId,
                poemKey: snapshot.poemKey,
                rating: rating.value,
                reviewMillis: atMillis,
                wasNewChunk: Value(wasNewChunk),
              ),
            );
      }

      if (rating == fsrs.Rating.again && poemCard.due.isAfter(at)) {
        await (_db.update(
          _db.studyCards,
        )..where((row) => row.id.equals(poemCard.cardId))).write(
          StudyCardsCompanion(dueMillis: Value(atMillis)),
        );
      }
    });
  }

  /// Queries study chunks filtered by optional [status] and [dueOnly].
  Future<List<StudyChunk>> studyChunks({
    StudyChunkStatus? status,
    bool dueOnly = false,
    DateTime? asOf,
    int limit = 100,
  }) async {
    final at = (asOf ?? DateTime.now().toUtc()).toUtc();
    final query = _db.select(_db.studyChunks);
    if (status != null) {
      query.where((row) => row.status.equals(status.value));
    }
    if (dueOnly) {
      query.where(
        (row) => row.dueMillis.isSmallerOrEqualValue(at.millisecondsSinceEpoch),
      );
    }
    if (status == StudyChunkStatus.mistake) {
      query.orderBy([
        (row) => OrderingTerm.desc(row.wrongWordsCount),
        (row) => OrderingTerm.asc(row.dueMillis),
        (row) => OrderingTerm.asc(row.chunkIndex),
      ]);
    } else {
      query.orderBy([
        (row) => OrderingTerm.asc(row.dueMillis),
        (row) => OrderingTerm.asc(row.poemKey),
        (row) => OrderingTerm.asc(row.chunkIndex),
      ]);
    }
    query.limit(limit);
    return query.get();
  }

  /// Returns all study chunks for [poemKey] in poem order.
  Future<List<StudyChunk>> chunksForPoem(String poemKey) {
    return (_db.select(_db.studyChunks)
          ..where((row) => row.poemKey.equals(poemKey))
          ..orderBy([(row) => OrderingTerm.asc(row.chunkIndex)]))
        .get();
  }

  /// Returns one study chunk by id, or null if absent.
  Future<StudyChunk?> getChunkById(int id) {
    return (_db.select(
      _db.studyChunks,
    )..where((row) => row.id.equals(id))).getSingleOrNull();
  }

  /// Computes the next FSRS scheduling intervals for every rating of [card].
  Map<fsrs.Rating, Duration> previewIntervalsForCard(
    fsrs.Card card, {
    DateTime? asOf,
  }) {
    final at = (asOf ?? DateTime.now().toUtc()).toUtc();
    return <fsrs.Rating, Duration>{
      for (final rating in fsrs.Rating.values)
        rating: _scheduler
            .reviewCard(card, rating, reviewDateTime: at)
            .card
            .due
            .difference(at),
    };
  }

  /// Computes next FSRS intervals for the chunk with [chunkId].
  Future<Map<fsrs.Rating, Duration>> previewChunkIntervals(
    int chunkId, {
    DateTime? asOf,
  }) async {
    final existing = await getChunkById(chunkId);
    if (existing == null) return const <fsrs.Rating, Duration>{};
    return previewIntervalsForCard(_chunkToCard(existing), asOf: asOf);
  }

  /// Computes next FSRS intervals for the whole-poem card of [poemKey].
  Future<Map<fsrs.Rating, Duration>> previewPoemIntervals(
    String poemKey, {
    DateTime? asOf,
  }) async {
    final existing = await (_db.select(
      _db.studyCards,
    )..where((row) => row.poemKey.equals(poemKey))).getSingleOrNull();
    if (existing == null) return const <fsrs.Rating, Duration>{};
    return previewIntervalsForCard(_toCard(existing), asOf: asOf);
  }

  /// Applies an FSRS [rating] to the chunk with [chunkId] and updates its
  /// status and next due date.
  ///
  /// When the user completed a voice check before grading, pass [voiceMistakes]
  /// and [voiceScore] so the take's diagnostics are persisted atomically with
  /// this single FSRS review instead of triggering a second review.
  Future<StudyChunk> submitChunkReview({
    required int chunkId,
    required fsrs.Rating rating,
    List<SavedWordMistake>? voiceMistakes,
    double? voiceScore,
    DateTime? reviewDateTime,
  }) {
    final at = (reviewDateTime ?? DateTime.now().toUtc()).toUtc();
    final atMillis = at.millisecondsSinceEpoch;
    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.studyChunks,
      )..where((row) => row.id.equals(chunkId))).getSingle();
      await _getOrCreateCard(existing.poemKey);

      final wasNewChunk = existing.lastReviewMillis == null;
      final reviewed = _scheduler.reviewCard(
        _chunkToCard(existing),
        rating,
        reviewDateTime: at,
      );
      final currentStatus = StudyChunkStatus.fromValue(existing.status);
      final StudyChunkStatus nextStatus;
      final int nextDueMillis;
      final int nextWrongWords;
      final String? nextMistakesJson;
      final double nextScore;

      switch (rating) {
        case fsrs.Rating.again:
          if (voiceMistakes != null) {
            nextStatus = voiceMistakes.isNotEmpty
                ? StudyChunkStatus.mistake
                : StudyChunkStatus.unlearned;
            nextWrongWords = voiceMistakes.length;
            nextMistakesJson = voiceMistakes.isEmpty
                ? null
                : encodeMistakesJson(voiceMistakes);
            nextScore = voiceScore ?? existing.lastScore;
          } else {
            nextStatus = currentStatus == StudyChunkStatus.mistake
                ? StudyChunkStatus.mistake
                : StudyChunkStatus.unlearned;
            nextWrongWords = existing.wrongWordsCount;
            nextMistakesJson = existing.lastMistakesJson;
            nextScore = existing.lastScore;
          }
          nextDueMillis = reviewed.card.due.millisecondsSinceEpoch;
        case fsrs.Rating.hard:
          nextDueMillis = reviewed.card.due.millisecondsSinceEpoch;
          if (currentStatus == StudyChunkStatus.mastered) {
            nextStatus = StudyChunkStatus.mastered;
            nextWrongWords = existing.wrongWordsCount;
            nextMistakesJson = existing.lastMistakesJson;
            nextScore = existing.lastScore;
          } else if (voiceMistakes != null && voiceMistakes.isNotEmpty) {
            nextStatus = StudyChunkStatus.mistake;
            nextWrongWords = voiceMistakes.length;
            nextMistakesJson = encodeMistakesJson(voiceMistakes);
            nextScore = voiceScore ?? existing.lastScore;
          } else {
            nextStatus = StudyChunkStatus.unlearned;
            nextWrongWords = 0;
            nextMistakesJson = null;
            nextScore = voiceScore ?? 0;
          }
        case fsrs.Rating.good:
        case fsrs.Rating.easy:
          nextStatus = StudyChunkStatus.mastered;
          nextDueMillis = reviewed.card.due.millisecondsSinceEpoch;
          nextWrongWords = 0;
          nextMistakesJson = null;
          nextScore = 1;
      }

      await (_db.update(
        _db.studyChunks,
      )..where((row) => row.id.equals(chunkId))).write(
        StudyChunksCompanion(
          status: Value(nextStatus.value),
          wrongWordsCount: Value(nextWrongWords),
          lastMistakesJson: Value(nextMistakesJson),
          lastScore: Value(nextScore),
          state: Value(reviewed.card.state.value),
          step: Value(reviewed.card.step),
          stability: Value(reviewed.card.stability),
          difficulty: Value(reviewed.card.difficulty),
          dueMillis: Value(nextDueMillis),
          lastReviewMillis: Value(atMillis),
          updatedAtMillis: Value(atMillis),
        ),
      );

      await _db
          .into(_db.studyChunkReviewLogs)
          .insert(
            StudyChunkReviewLogsCompanion.insert(
              chunkId: chunkId,
              poemKey: existing.poemKey,
              rating: rating.value,
              reviewMillis: atMillis,
              wasNewChunk: Value(wasNewChunk),
            ),
          );

      return (_db.select(
        _db.studyChunks,
      )..where((row) => row.id.equals(chunkId))).getSingle();
    });
  }

  /// Restores a chunk row to [snapshot] and removes its latest chunk review
  /// log entry. Powers single-step undo after grading.
  Future<void> restoreChunkSnapshot(StudyChunk snapshot) {
    return _db.transaction(() async {
      await (_db.update(
        _db.studyChunks,
      )..where((row) => row.id.equals(snapshot.id))).write(
        StudyChunksCompanion(
          status: Value(snapshot.status),
          wrongWordsCount: Value(snapshot.wrongWordsCount),
          lastMistakesJson: Value(snapshot.lastMistakesJson),
          lastScore: Value(snapshot.lastScore),
          state: Value(snapshot.state),
          step: Value(snapshot.step),
          stability: Value(snapshot.stability),
          difficulty: Value(snapshot.difficulty),
          dueMillis: Value(snapshot.dueMillis),
          lastReviewMillis: Value(snapshot.lastReviewMillis),
          updatedAtMillis: Value(snapshot.updatedAtMillis),
        ),
      );
      final latestLog =
          await (_db.select(_db.studyChunkReviewLogs)
                ..where((log) => log.chunkId.equals(snapshot.id))
                ..orderBy([(log) => OrderingTerm.desc(log.id)])
                ..limit(1))
              .getSingleOrNull();
      if (latestLog != null) {
        await (_db.delete(
          _db.studyChunkReviewLogs,
        )..where((log) => log.id.equals(latestLog.id))).go();
      }
    });
  }

  /// Computes compact daily progress, streak, and mastery counts.
  Future<StudyStats> getStudyStats({DateTime? now}) async {
    final localNow = (now ?? DateTime.now()).toLocal();
    final today = DateTime(localNow.year, localNow.month, localNow.day);
    final chunkLogs = await _db.select(_db.studyChunkReviewLogs).get();
    final poemLogs = await _db.select(_db.studyReviewLogs).get();
    final chunks = await _db.select(_db.studyChunks).get();

    final reviewDays = <DateTime>{};
    var reviewedToday = 0;
    final newChunkIdsToday = <int>{};

    for (final log in chunkLogs) {
      final dt = DateTime.fromMillisecondsSinceEpoch(
        log.reviewMillis,
        isUtc: true,
      ).toLocal();
      final day = DateTime(dt.year, dt.month, dt.day);
      reviewDays.add(day);
      if (!day.isBefore(today)) {
        reviewedToday++;
        if (log.wasNewChunk) newChunkIdsToday.add(log.chunkId);
      }
    }
    for (final log in poemLogs) {
      final dt = DateTime.fromMillisecondsSinceEpoch(
        log.reviewMillis,
        isUtc: true,
      ).toLocal();
      final day = DateTime(dt.year, dt.month, dt.day);
      reviewDays.add(day);
      if (!day.isBefore(today)) {
        reviewedToday++;
      }
    }

    var streak = 0;
    var cursor = reviewDays.contains(today)
        ? today
        : today.subtract(const Duration(days: 1));
    while (reviewDays.contains(cursor)) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }

    final mastered = chunks
        .where(
          (c) =>
              StudyChunkStatus.fromValue(c.status) == StudyChunkStatus.mastered,
        )
        .length;

    return StudyStats(
      reviewedToday: reviewedToday,
      newLearnedToday: newChunkIdsToday.length,
      streakDays: streak,
      masteredChunks: mastered,
      totalChunks: chunks.length,
    );
  }

  /// Inserts or updates a recently opened poem in local history.
  Future<void> recordRecentPoem({
    required String poemKey,
    required int poemId,
    required String title,
    required String authorNames,
    required String language,
    DateTime? openedAt,
  }) async {
    final atMillis = (openedAt ?? DateTime.now().toUtc())
        .toUtc()
        .millisecondsSinceEpoch;
    await _db
        .into(_db.recentPoems)
        .insertOnConflictUpdate(
          RecentPoemsCompanion.insert(
            poemKey: poemKey,
            poemId: poemId,
            title: title,
            authorNames: authorNames,
            language: language,
            lastOpenedMillis: atMillis,
          ),
        );
  }

  /// Returns recently opened poems ordered most recent first.
  ///
  /// When [activeLanguages] is provided and non-empty, only poems belonging to
  /// those languages are returned.
  Future<List<RecentPoem>> recentPoems({
    List<String>? activeLanguages,
    int limit = 50,
  }) {
    final query = _db.select(_db.recentPoems);
    if (activeLanguages != null && activeLanguages.isNotEmpty) {
      query.where((row) => row.language.isIn(activeLanguages));
    }
    query
      ..orderBy([(row) => OrderingTerm.desc(row.lastOpenedMillis)])
      ..limit(limit);
    return query.get();
  }

  Future<void> _deletePoemCard(String poemKey) async {
    final card = await (_db.select(
      _db.studyCards,
    )..where((row) => row.poemKey.equals(poemKey))).getSingleOrNull();
    if (card != null) {
      await (_db.delete(
        _db.studyReviewLogs,
      )..where((log) => log.cardId.equals(card.id))).go();
      await (_db.delete(
        _db.studyCards,
      )..where((row) => row.id.equals(card.id))).go();
    }
  }

  /// Removes a poem card, its review logs, and all of its study chunks.
  Future<void> removePoemFromStudy(String poemKey) {
    return _db.transaction(() async {
      await _deletePoemCard(poemKey);
      await (_db.delete(
        _db.studyChunks,
      )..where((chunk) => chunk.poemKey.equals(poemKey))).go();
    });
  }

  /// Removes a single study chunk by [chunkId].
  ///
  /// When it was the last remaining chunk for its poem, also removes the
  /// parent poem card and review logs so it does not resurface as a whole-poem
  /// due review. Returns `true` if a chunk row was deleted.
  Future<bool> removeChunkFromStudy(int chunkId) {
    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.studyChunks,
      )..where((row) => row.id.equals(chunkId))).getSingleOrNull();
      if (existing == null) return false;
      await (_db.delete(
        _db.studyChunks,
      )..where((row) => row.id.equals(chunkId))).go();
      final remaining = await chunksForPoem(existing.poemKey);
      if (remaining.isEmpty) {
        await _deletePoemCard(existing.poemKey);
      }
      return true;
    });
  }

  /// Total number of due review items (due chunks plus due whole poems without
  /// chunks) at [asOf].
  Future<int> dueCount({DateTime? asOf, Set<String>? activePoemKeys}) async {
    final at = (asOf ?? DateTime.now().toUtc()).toUtc();
    final atMillis = at.millisecondsSinceEpoch;
    final chunks =
        await (_db.select(_db.studyChunks)..where(
              (row) => row.dueMillis.isSmallerOrEqualValue(atMillis),
            ))
            .get();
    final filteredChunks = activePoemKeys == null
        ? chunks
        : chunks.where((c) => activePoemKeys.contains(c.poemKey)).toList();
    final allChunkKeys = (await _db.select(_db.studyChunks).get())
        .map((c) => c.poemKey)
        .toSet();
    final cards =
        await (_db.select(_db.studyCards)..where(
              (row) => row.dueMillis.isSmallerOrEqualValue(atMillis),
            ))
            .get();
    final wholePoemDue = cards.where((card) {
      if (allChunkKeys.contains(card.poemKey)) return false;
      if (activePoemKeys != null && !activePoemKeys.contains(card.poemKey)) {
        return false;
      }
      return true;
    }).length;
    return filteredChunks.length + wholePoemDue;
  }

  /// Whether at least one chunk or whole-poem card is due at [asOf].
  Future<bool> hasDueItems({
    DateTime? asOf,
    Set<String>? activePoemKeys,
  }) async {
    return (await dueCount(asOf: asOf, activePoemKeys: activePoemKeys)) > 0;
  }

  /// Returns all unique poem keys currently enrolled in study.
  Future<Set<String>> studiedPoemKeys() async {
    final cards = await _db.select(_db.studyCards).get();
    final chunks = await _db.select(_db.studyChunks).get();
    return {
      for (final card in cards) card.poemKey,
      for (final chunk in chunks) chunk.poemKey,
    };
  }

  /// Creates a user-imported poem inside `study.db`, indexes its recitation
  /// passages, and optionally enrolls it into spaced repetition.
  Future<Poem> createUserPoem({
    required String title,
    required String body,
    required String language,
    String authorNames = '',
    String? year,
    String? sourceUrl,
    bool addToStudy = true,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now().toUtc()).toUtc();
    final atMillis = at.millisecondsSinceEpoch;
    final cleanTitle = title.trim();
    final cleanAuthor = authorNames.trim();
    final cleanYear = year?.trim().isEmpty ?? true ? null : year!.trim();
    final cleanBody = normalizeImportedBody(body);
    final contentHash = computePoemContentHash(cleanBody);
    final cleanSource = sourceUrl?.trim().isEmpty ?? true
        ? null
        : sourceUrl!.trim();
    final poemKey = generateUserPoemKey();

    return _db.transaction(() async {
      final insertedId = await _db
          .into(_db.userPoems)
          .insert(
            UserPoemsCompanion.insert(
              poemKey: poemKey,
              title: cleanTitle,
              authorNames: Value(cleanAuthor),
              body: cleanBody,
              year: Value(cleanYear),
              language: language,
              contentHash: contentHash,
              sourceUrl: Value(cleanSource),
              createdAtMillis: atMillis,
              updatedAtMillis: atMillis,
            ),
          );
      await _replaceUserPoemPassages(insertedId, cleanBody);
      if (addToStudy) {
        await _getOrCreateCard(poemKey, now: at);
        final chunks = splitPoemIntoChunks(normalizeRecitationText(cleanBody));
        await _reconcileChunks(poemKey, chunks, atMillis);
      }
      final row = await (_db.select(
        _db.userPoems,
      )..where((t) => t.id.equals(insertedId))).getSingle();
      return userPoemToPoem(row);
    });
  }

  /// Previews how editing a user poem's body from [oldBody] to [newBody]
  /// affects existing spaced-repetition chunks using normalized chunk text
  /// matching.
  Future<UserPoemEditImpact> previewUserPoemEditImpact({
    required String poemKey,
    required String oldBody,
    required String newBody,
  }) async {
    final existingChunks = await chunksForPoem(poemKey);
    final normalizedOld = normalizeRecitationText(
      normalizeImportedBody(oldBody),
    );
    final normalizedNew = normalizeRecitationText(
      normalizeImportedBody(newBody),
    );
    final plan = _planChunkPreservation(
      existingRows: existingChunks,
      oldNormalized: normalizedOld,
      newNormalized: normalizedNew,
    );
    return UserPoemEditImpact(
      preservedChunks: plan.preservedCount,
      resetStudiedChunks: plan.resetStudiedCount,
      addedChunks: plan.addedCount,
      totalNewChunks: plan.newChunks.length,
    );
  }

  /// Updates a user-imported poem, reindexes its passages, updates
  /// `recent_poems`, and preserves FSRS chunk progress (with remapped mistake
  /// token indices) for unchanged chunks matched by normalized text.
  Future<Poem?> updateUserPoem({
    required String poemKey,
    required String title,
    required String body,
    required String language,
    String authorNames = '',
    String? year,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now().toUtc()).toUtc();
    final atMillis = at.millisecondsSinceEpoch;
    final cleanTitle = title.trim();
    final cleanAuthor = authorNames.trim();
    final cleanYear = year?.trim().isEmpty ?? true ? null : year!.trim();
    final cleanBody = normalizeImportedBody(body);
    final contentHash = computePoemContentHash(cleanBody);

    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.userPoems,
      )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
      if (existing == null) return null;

      final bodyChanged = existing.body != cleanBody;
      await (_db.update(
        _db.userPoems,
      )..where((t) => t.id.equals(existing.id))).write(
        UserPoemsCompanion(
          title: Value(cleanTitle),
          authorNames: Value(cleanAuthor),
          body: Value(cleanBody),
          year: Value(cleanYear),
          language: Value(language),
          contentHash: Value(contentHash),
          updatedAtMillis: Value(atMillis),
        ),
      );

      if (bodyChanged) {
        await _replaceUserPoemPassages(existing.id, cleanBody);
        await _reconcileChunksPreservingProgress(
          poemKey: poemKey,
          oldBody: existing.body,
          newBody: cleanBody,
          atMillis: atMillis,
        );
      }

      await (_db.update(
        _db.recentPoems,
      )..where((row) => row.poemKey.equals(poemKey))).write(
        RecentPoemsCompanion(
          title: Value(cleanTitle),
          authorNames: Value(cleanAuthor),
          language: Value(language),
        ),
      );

      final updated = await (_db.select(
        _db.userPoems,
      )..where((t) => t.id.equals(existing.id))).getSingle();
      return userPoemToPoem(updated);
    });
  }

  /// Creates or updates an in-place overlay row in `user_poems` for a built-in
  /// corpus poem under the same [poemKey], preserving FSRS progress for
  /// unchanged chunks.
  Future<Poem> saveCorpusPoemOverride({
    required String poemKey,
    required String originalBody,
    required String title,
    required String body,
    required String language,
    String authorNames = '',
    String? year,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now().toUtc()).toUtc();
    final atMillis = at.millisecondsSinceEpoch;
    final cleanTitle = title.trim();
    final cleanAuthor = authorNames.trim();
    final cleanYear = year?.trim().isEmpty ?? true ? null : year!.trim();
    final cleanBody = normalizeImportedBody(body);
    final contentHash = computePoemContentHash(cleanBody);

    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.userPoems,
      )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
      final String previousBody;
      final int rowId;
      if (existing != null) {
        previousBody = existing.body;
        rowId = existing.id;
        await (_db.update(
          _db.userPoems,
        )..where((t) => t.id.equals(rowId))).write(
          UserPoemsCompanion(
            title: Value(cleanTitle),
            authorNames: Value(cleanAuthor),
            body: Value(cleanBody),
            year: Value(cleanYear),
            language: Value(language),
            contentHash: Value(contentHash),
            updatedAtMillis: Value(atMillis),
          ),
        );
      } else {
        previousBody = normalizeImportedBody(originalBody);
        rowId = await _db
            .into(_db.userPoems)
            .insert(
              UserPoemsCompanion.insert(
                poemKey: poemKey,
                title: cleanTitle,
                authorNames: Value(cleanAuthor),
                body: cleanBody,
                year: Value(cleanYear),
                language: language,
                contentHash: contentHash,
                createdAtMillis: atMillis,
                updatedAtMillis: atMillis,
              ),
            );
      }

      if (existing == null || previousBody != cleanBody) {
        await _replaceUserPoemPassages(rowId, cleanBody);
      }
      if (previousBody != cleanBody) {
        await _reconcileChunksPreservingProgress(
          poemKey: poemKey,
          oldBody: previousBody,
          newBody: cleanBody,
          atMillis: atMillis,
        );
      }

      await (_db.update(
        _db.recentPoems,
      )..where((row) => row.poemKey.equals(poemKey))).write(
        RecentPoemsCompanion(
          title: Value(cleanTitle),
          authorNames: Value(cleanAuthor),
          language: Value(language),
        ),
      );

      final saved = await (_db.select(
        _db.userPoems,
      )..where((t) => t.id.equals(rowId))).getSingle();
      return userPoemToPoem(saved);
    });
  }

  /// Removes a corpus poem override and reconciles study chunks back against
  /// [originalBody], preserving FSRS progress for matching chunks.
  Future<bool> revertCorpusPoemOverride({
    required String poemKey,
    required String originalBody,
    required String originalTitle,
    required String originalAuthorNames,
    required String originalLanguage,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now().toUtc()).toUtc();
    final atMillis = at.millisecondsSinceEpoch;
    final cleanOriginalBody = normalizeImportedBody(originalBody);

    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.userPoems,
      )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
      if (existing == null) return false;
      await _deleteUserPoemPassages(existing.id);
      await (_db.delete(
        _db.userPoems,
      )..where((t) => t.id.equals(existing.id))).go();

      if (existing.body != cleanOriginalBody) {
        await _reconcileChunksPreservingProgress(
          poemKey: poemKey,
          oldBody: existing.body,
          newBody: cleanOriginalBody,
          atMillis: atMillis,
        );
      }
      await (_db.update(
        _db.recentPoems,
      )..where((row) => row.poemKey.equals(poemKey))).write(
        RecentPoemsCompanion(
          title: Value(originalTitle),
          authorNames: Value(originalAuthorNames),
          language: Value(originalLanguage),
        ),
      );
      return true;
    });
  }

  /// Whether a corpus poem identified by [poemKey] has a saved local override.
  Future<bool> hasCorpusOverride(String poemKey) async {
    if (isUserPoemKey(poemKey)) return false;
    final row = await (_db.select(
      _db.userPoems,
    )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
    return row != null;
  }

  /// Returns all corpus poem keys that currently have local edit overrides.
  Future<Set<String>> overriddenCorpusPoemKeys() async {
    final rows = await _db.select(_db.userPoems).get();
    return {
      for (final row in rows)
        if (!isUserPoemKey(row.poemKey)) row.poemKey,
    };
  }

  /// Returns the saved source URL for a user-imported poem, or `null`.
  Future<String?> getUserPoemSourceUrl(String poemKey) async {
    final row = await (_db.select(
      _db.userPoems,
    )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
    final url = row?.sourceUrl?.trim();
    return (url == null || url.isEmpty) ? null : url;
  }

  Future<void> _reconcileChunksPreservingProgress({
    required String poemKey,
    required String oldBody,
    required String newBody,
    required int atMillis,
  }) async {
    final hasCard = await isStudyingPoem(poemKey);
    final existingChunks = await chunksForPoem(poemKey);
    if (!hasCard && existingChunks.isEmpty) return;
    final plan = _planChunkPreservation(
      existingRows: existingChunks,
      oldNormalized: normalizeRecitationText(oldBody),
      newNormalized: normalizeRecitationText(newBody),
    );
    await (_db.delete(
      _db.studyChunks,
    )..where((row) => row.poemKey.equals(poemKey))).go();
    for (var i = 0; i < plan.newChunks.length; i++) {
      final chunk = plan.newChunks[i];
      final prev = plan.matchedByNewIndex[i];
      if (prev != null) {
        final delta = chunk.startToken - prev.startToken;
        final remappedMistakes = _remapMistakesJson(
          prev.lastMistakesJson,
          delta,
        );
        await _db
            .into(_db.studyChunks)
            .insert(
              StudyChunksCompanion.insert(
                poemKey: poemKey,
                chunkIndex: chunk.index,
                startToken: chunk.startToken,
                endToken: chunk.endToken,
                startLine: chunk.startLine,
                endLine: chunk.endLine,
                excerpt: chunk.excerpt,
                status: prev.status,
                wrongWordsCount: Value(prev.wrongWordsCount),
                totalWordsCount: chunk.tokenCount,
                lastScore: Value(prev.lastScore),
                lastMistakesJson: Value(remappedMistakes),
                state: prev.state,
                step: Value(prev.step),
                stability: Value(prev.stability),
                difficulty: Value(prev.difficulty),
                dueMillis: prev.dueMillis,
                lastReviewMillis: Value(prev.lastReviewMillis),
                updatedAtMillis: prev.updatedAtMillis,
              ),
            );
      } else {
        await _db
            .into(_db.studyChunks)
            .insert(
              StudyChunksCompanion.insert(
                poemKey: poemKey,
                chunkIndex: chunk.index,
                startToken: chunk.startToken,
                endToken: chunk.endToken,
                startLine: chunk.startLine,
                endLine: chunk.endLine,
                excerpt: chunk.excerpt,
                status: StudyChunkStatus.unlearned.value,
                totalWordsCount: chunk.tokenCount,
                state: fsrs.State.learning.value,
                dueMillis: atMillis,
                updatedAtMillis: atMillis,
              ),
            );
      }
    }
  }

  /// Deletes a user-imported poem along with its FTS entries, passage index,
  /// study card, study chunks, review logs, and recent-history entry.
  Future<void> deleteUserPoem(String poemKey) {
    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.userPoems,
      )..where((t) => t.poemKey.equals(poemKey))).getSingleOrNull();
      if (existing != null) {
        await _deleteUserPoemPassages(existing.id);
        await (_db.delete(
          _db.userPoems,
        )..where((t) => t.id.equals(existing.id))).go();
      }
      await _deletePoemCard(poemKey);
      await (_db.delete(
        _db.studyChunks,
      )..where((chunk) => chunk.poemKey.equals(poemKey))).go();
      await (_db.delete(
        _db.recentPoems,
      )..where((recent) => recent.poemKey.equals(poemKey))).go();
    });
  }

  /// Finds an existing user-imported poem whose normalized body matches [body].
  Future<Poem?> findDuplicateUserPoem(
    String body, {
    String? excludePoemKey,
  }) async {
    final hash = computePoemContentHash(body);
    final query = _db.select(_db.userPoems)
      ..where((t) => t.contentHash.equals(hash));
    if (excludePoemKey != null) {
      query.where((t) => t.poemKey.isNotValue(excludePoemKey));
    }
    query.limit(1);
    final row = await query.getSingleOrNull();
    return row == null ? null : userPoemToPoem(row);
  }

  /// Returns user-imported poems ordered by most recently updated first.
  Future<List<Poem>> getUserPoems({
    List<String>? languages,
    int limit = 100,
  }) async {
    final query = _db.select(_db.userPoems);
    if (languages != null && languages.isNotEmpty) {
      query.where((t) => t.language.isIn(languages));
    }
    query
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAtMillis)])
      ..limit(limit);
    final rows = await query.get();
    return [for (final row in rows) userPoemToPoem(row)];
  }

  /// Counts user-imported poems, optionally filtered by [languages].
  Future<int> userPoemCount({List<String>? languages}) async {
    final query = _db.select(_db.userPoems);
    if (languages != null && languages.isNotEmpty) {
      query.where((t) => t.language.isIn(languages));
    }
    final rows = await query.get();
    return rows.length;
  }

  Future<void> _deleteUserPoemPassages(int userPoemId) async {
    await _db.customStatement(
      'INSERT INTO user_passages_fts (user_passages_fts, rowid, search_text) '
      "SELECT 'delete', id, search_text FROM user_poem_passages "
      'WHERE user_poem_id = ?',
      [userPoemId],
    );
    await (_db.delete(
      _db.userPoemPassages,
    )..where((t) => t.userPoemId.equals(userPoemId))).go();
  }

  Future<void> _replaceUserPoemPassages(int userPoemId, String body) async {
    await _deleteUserPoemPassages(userPoemId);
    final windows = buildPoemPassageWindows(body);
    if (windows.isEmpty) return;
    for (final window in windows) {
      final passageId = await _db
          .into(_db.userPoemPassages)
          .insert(
            UserPoemPassagesCompanion.insert(
              userPoemId: userPoemId,
              startToken: window.startToken,
              endToken: window.endToken,
              searchText: window.searchText,
            ),
          );
      await _db.customStatement(
        'INSERT INTO user_passages_fts (rowid, search_text) VALUES (?, ?)',
        [passageId, window.searchText],
      );
    }
  }
}

/// Summary of how editing a user poem's body impacts stored chunk progress.
class UserPoemEditImpact {
  const UserPoemEditImpact({
    required this.preservedChunks,
    required this.resetStudiedChunks,
    required this.addedChunks,
    required this.totalNewChunks,
  });

  /// Existing chunks matched by normalized text whose progress is preserved.
  final int preservedChunks;

  /// Previously studied or mistaken chunks that no longer match and will reset.
  final int resetStudiedChunks;

  /// New chunks that will be created as `unlearned`.
  final int addedChunks;

  /// Total number of chunks in the edited body.
  final int totalNewChunks;
}

class _ChunkPreservationPlan {
  const _ChunkPreservationPlan({
    required this.newChunks,
    required this.matchedByNewIndex,
    required this.preservedCount,
    required this.resetStudiedCount,
    required this.addedCount,
  });

  final List<PoemChunk> newChunks;
  final Map<int, StudyChunk> matchedByNewIndex;
  final int preservedCount;
  final int resetStudiedCount;
  final int addedCount;
}

String _chunkSignature(NormalizedText normalized, int start, int end) {
  final safeStart = start.clamp(0, normalized.tokens.length);
  final safeEnd = end.clamp(safeStart, normalized.tokens.length);
  if (safeStart >= safeEnd) return '';
  return normalized.tokens
      .sublist(safeStart, safeEnd)
      .map((t) => t.key)
      .join(' ');
}

_ChunkPreservationPlan _planChunkPreservation({
  required List<StudyChunk> existingRows,
  required NormalizedText oldNormalized,
  required NormalizedText newNormalized,
}) {
  final newChunks = splitPoemIntoChunks(newNormalized);
  final oldQueues = <String, List<StudyChunk>>{};
  for (final row in existingRows) {
    final sig = _chunkSignature(oldNormalized, row.startToken, row.endToken);
    if (sig.isEmpty) continue;
    oldQueues.putIfAbsent(sig, () => <StudyChunk>[]).add(row);
  }

  final matchedIds = <int>{};
  final matchedByNewIndex = <int, StudyChunk>{};
  var preservedCount = 0;
  var addedCount = 0;

  for (var i = 0; i < newChunks.length; i++) {
    final chunk = newChunks[i];
    final sig = _chunkSignature(
      newNormalized,
      chunk.startToken,
      chunk.endToken,
    );
    final queue = oldQueues[sig];
    if (queue != null && queue.isNotEmpty) {
      final matched = queue.removeAt(0);
      matchedIds.add(matched.id);
      matchedByNewIndex[i] = matched;
      preservedCount++;
    } else {
      addedCount++;
    }
  }

  var resetStudiedCount = 0;
  for (final row in existingRows) {
    if (matchedIds.contains(row.id)) continue;
    final wasStudied =
        row.status != StudyChunkStatus.unlearned.value ||
        row.lastReviewMillis != null;
    if (wasStudied) resetStudiedCount++;
  }

  return _ChunkPreservationPlan(
    newChunks: newChunks,
    matchedByNewIndex: matchedByNewIndex,
    preservedCount: preservedCount,
    resetStudiedCount: resetStudiedCount,
    addedCount: addedCount,
  );
}

String? _remapMistakesJson(String? mistakesJson, int tokenDelta) {
  if (mistakesJson == null || tokenDelta == 0) return mistakesJson;
  final decoded = decodeMistakesJson(mistakesJson);
  if (decoded.isEmpty) return mistakesJson;
  final shifted = <SavedWordMistake>[
    for (final m in decoded)
      (tokenIndex: m.tokenIndex + tokenDelta, heard: m.heard),
  ];
  return encodeMistakesJson(shifted);
}

/// Outcome of recording a recitation attempt into spaced repetition.
class RecitationStudySummary {
  const RecitationStudySummary({
    required this.addedPoem,
    required this.mistakeChunks,
    required this.unlearnedChunks,
    required this.masteredChunks,
  });

  /// True when this recitation created a new poem card in spaced repetition.
  final bool addedPoem;

  /// Number of attempted chunks recorded with mistakes.
  final int mistakeChunks;

  /// Number of newly added or partially recited unlearned chunks.
  final int unlearnedChunks;

  /// Number of chunks recited cleanly and scheduled via FSRS.
  final int masteredChunks;
}

/// Exact pre-take state captured while recording a recitation so the user can
/// undo the take or override its FSRS rating without double-counting reviews.
class RecitationTakeSnapshot {
  const RecitationTakeSnapshot({
    required this.poemKey,
    required this.cardExistedBefore,
    required this.previousCard,
    required this.previousChunks,
    required this.allEvaluations,
    required this.attemptedEvaluations,
    required this.recordedAt,
  });

  final String poemKey;
  final bool cardExistedBefore;
  final StudyCard? previousCard;
  final List<StudyChunk> previousChunks;
  final List<ChunkRecitationEvaluation> allEvaluations;
  final List<ChunkRecitationEvaluation> attemptedEvaluations;
  final DateTime recordedAt;
}

/// Combined outcome and pre-take snapshot from
/// [StudyRepository.recordRecitationWithSnapshot].
class RecitationRecordResult {
  const RecitationRecordResult({
    required this.summary,
    required this.snapshot,
  });

  final RecitationStudySummary summary;
  final RecitationTakeSnapshot snapshot;
}

/// Compact daily progress, streak, and overall chunk mastery counts.
class StudyStats {
  const StudyStats({
    required this.reviewedToday,
    required this.newLearnedToday,
    required this.streakDays,
    required this.masteredChunks,
    required this.totalChunks,
  });

  /// Total chunk and whole-poem reviews logged today (local calendar day).
  final int reviewedToday;

  /// Distinct chunks reviewed for the very first time today.
  final int newLearnedToday;

  /// Consecutive local calendar days with at least one review.
  final int streakDays;

  /// Total chunks currently in `mastered` status.
  final int masteredChunks;

  /// Total chunks across all enrolled poems.
  final int totalChunks;
}

/// Enforces sequential stanza unlocking and a daily new-chunk budget without
/// ever blocking already-reviewed or due review chunks.
({List<StudyChunk> allowed, int hiddenNewCount}) applyDailyNewChunkPacing(
  List<StudyChunk> dueRows, {
  required int dailyLimit,
  required int newLearnedToday,
  int extraAllowance = 0,
}) {
  final reviewed = <StudyChunk>[];
  final newChunks = <StudyChunk>[];
  final poemOrder = <String, int>{};

  for (final row in dueRows) {
    final isNew =
        row.lastReviewMillis == null &&
        StudyChunkStatus.fromValue(row.status) == StudyChunkStatus.unlearned;
    if (isNew) {
      poemOrder.putIfAbsent(row.poemKey, () => poemOrder.length);
      newChunks.add(row);
    } else {
      reviewed.add(row);
    }
  }

  newChunks.sort((a, b) {
    final byPoem = poemOrder[a.poemKey]!.compareTo(poemOrder[b.poemKey]!);
    if (byPoem != 0) return byPoem;
    return a.chunkIndex.compareTo(b.chunkIndex);
  });

  final budget = (dailyLimit + extraAllowance - newLearnedToday).clamp(
    0,
    newChunks.length,
  );
  return (
    allowed: [...reviewed, ...newChunks.take(budget)],
    hiddenNewCount: newChunks.length - budget,
  );
}
