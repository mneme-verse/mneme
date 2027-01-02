import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:mneme/db/study_database.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

void main() {
  late StudyDatabase db;
  late StudyRepository repo;
  final t0 = DateTime.utc(2026, 9, 13, 12);

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = StudyDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    repo = StudyRepository(
      db,
      scheduler: fsrs.Scheduler(enableFuzzing: false),
    );
  });

  group('StudyRepository chunks and enrollment', () {
    const body = 'Alpha beta gamma\n\nDelta epsilon zeta';

    test(
      'addPoemToStudy enrolls poem and creates unlearned chunks idempotently',
      () async {
        expect(await repo.isStudyingPoem('poem:1'), isFalse);

        final chunks = await repo.addPoemToStudy(
          poemKey: 'poem:1',
          poemBody: body,
          now: t0,
        );
        expect(await repo.isStudyingPoem('poem:1'), isTrue);
        expect(chunks, hasLength(2));
        expect(chunks.every((c) => c.status == 'unlearned'), isTrue);
        expect(
          await repo.duePoemKeys(asOf: t0.add(const Duration(minutes: 1))),
          [
            'poem:1',
          ],
        );

        // Adding again preserves existing chunks without duplicating.
        final again = await repo.addPoemToStudy(
          poemKey: 'poem:1',
          poemBody: body,
          now: t0,
        );
        expect(again, hasLength(2));
      },
    );

    test(
      'recordRecitation creates mistake, mastered, and unlearned chunks',
      () async {
        final normalized = normalizeRecitationText(body);
        // Chunk 0 (0..2): 1 mistake. Chunk 1 (3..5): untouched -> unlearned.
        final first = await repo.recordRecitation(
          poemKey: 'poem:1',
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.wrong, heard: 'wrong'),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          ],
          now: t0,
        );
        expect(first.addedPoem, isTrue);
        expect(first.mistakeChunks, 1);
        expect(first.unlearnedChunks, 1);
        expect(first.masteredChunks, 0);

        final mistakes = await repo.studyChunks(
          status: StudyChunkStatus.mistake,
        );
        expect(mistakes, hasLength(1));
        expect(mistakes.first.wrongWordsCount, 1);
        expect(decodeMistakesJson(mistakes.first.lastMistakesJson), [
          (tokenIndex: 1, heard: 'wrong'),
        ]);

        final unlearned = await repo.studyChunks(
          status: StudyChunkStatus.unlearned,
        );
        expect(unlearned, hasLength(1));

        // Second take: master chunk 0, partial attempt on chunk 1.
        final second = await repo.recordRecitation(
          poemKey: 'poem:1',
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 4, verdict: WordVerdict.pending, heard: null),
          ],
          now: t0.add(const Duration(minutes: 5)),
        );
        expect(second.addedPoem, isFalse);
        expect(second.masteredChunks, 1);
        expect(second.unlearnedChunks, 1);

        final all = await repo.chunksForPoem('poem:1');
        expect(all[0].status, 'mastered');
        expect(all[0].lastMistakesJson, isNull);
        expect(all[1].status, 'unlearned');

        // Third take: grade poem card into future, then stumble on chunk 0
        // again — verifies existing chunk -> mistake update and poem due reset.
        await repo.submitReview(
          poemKey: 'poem:1',
          rating: fsrs.Rating.easy,
          reviewDateTime: t0.add(const Duration(minutes: 6)),
        );
        final third = await repo.recordRecitation(
          poemKey: 'poem:1',
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.wrong, heard: 'oops'),
            (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          ],
          now: t0.add(const Duration(minutes: 7)),
        );
        expect(third.mistakeChunks, 1);
        final dueKeys = await repo.duePoemKeys(
          asOf: t0.add(const Duration(minutes: 8)),
        );
        expect(dueKeys, ['poem:1']);
      },
    );

    test(
      'recordRecitation handles new mastered and new partial chunks',
      () async {
        final normalized = normalizeRecitationText(body);
        final summary = await repo.recordRecitation(
          poemKey: 'poem:fresh',
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 4, verdict: WordVerdict.pending, heard: null),
          ],
          now: t0,
        );
        expect(summary.masteredChunks, 1);
        expect(summary.unlearnedChunks, 1);
      },
    );

    test('submitChunkReview handles again, hard, good, and easy', () async {
      final normalized = normalizeRecitationText(body);
      await repo.recordRecitation(
        poemKey: 'poem:review',
        normalizedText: normalized,
        feedback: const [
          (tokenIndex: 0, verdict: WordVerdict.wrong, heard: 'x'),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
        ],
        now: t0,
      );
      final chunks = await repo.chunksForPoem('poem:review');
      final mistakeChunk = chunks[0];
      final unlearnedChunk = chunks[1];

      expect((await repo.getChunkById(mistakeChunk.id))?.id, mistakeChunk.id);
      expect(await repo.getChunkById(99999), isNull);

      // Again on mistake keeps mistake status and schedules FSRS learning step.
      final afterAgainMistake = await repo.submitChunkReview(
        chunkId: mistakeChunk.id,
        rating: fsrs.Rating.again,
        reviewDateTime: t0,
      );
      expect(afterAgainMistake.status, 'mistake');
      expect(
        afterAgainMistake.dueMillis,
        greaterThan(t0.millisecondsSinceEpoch),
      );

      // Again on unlearned keeps unlearned status.
      final afterAgainUnlearned = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.again,
        reviewDateTime: t0,
      );
      expect(afterAgainUnlearned.status, 'unlearned');

      // Hard on unlearned keeps unlearned status.
      final afterHardUnlearned = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.hard,
        reviewDateTime: t0.add(const Duration(minutes: 1)),
      );
      expect(afterHardUnlearned.status, 'unlearned');

      // Good on mistake marks mastered and clears mistakes.
      final afterGood = await repo.submitChunkReview(
        chunkId: mistakeChunk.id,
        rating: fsrs.Rating.good,
        reviewDateTime: t0.add(const Duration(minutes: 2)),
      );
      expect(afterGood.status, 'mastered');
      expect(afterGood.wrongWordsCount, 0);
      expect(afterGood.lastMistakesJson, isNull);

      // Hard on mastered keeps mastered status.
      final afterHardMastered = await repo.submitChunkReview(
        chunkId: mistakeChunk.id,
        rating: fsrs.Rating.hard,
        reviewDateTime: t0.add(const Duration(minutes: 3)),
      );
      expect(afterHardMastered.status, 'mastered');

      // Easy on unlearned marks mastered.
      final afterEasy = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.easy,
        reviewDateTime: t0.add(const Duration(minutes: 4)),
      );
      expect(afterEasy.status, 'mastered');

      // dueOnly filters out future-scheduled chunks.
      final dueNow = await repo.studyChunks(
        dueOnly: true,
        asOf: t0.add(const Duration(minutes: 4)),
      );
      expect(dueNow, isEmpty);

      // Again with non-empty voiceMistakes persists mistakes and score.
      final afterAgainVoice = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.again,
        voiceMistakes: const [(tokenIndex: 3, heard: 'oops')],
        voiceScore: 0.5,
        reviewDateTime: t0.add(const Duration(minutes: 5)),
      );
      expect(afterAgainVoice.status, 'mistake');
      expect(afterAgainVoice.wrongWordsCount, 1);
      expect(afterAgainVoice.lastScore, 0.5);
      expect(afterAgainVoice.lastMistakesJson, isA<String>());

      // Again with voiceMistakes and omitted voiceScore keeps lastScore.
      final afterAgainKeepScore = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.again,
        voiceMistakes: const [(tokenIndex: 3, heard: 'oops')],
        reviewDateTime: t0.add(const Duration(minutes: 5, seconds: 30)),
      );
      expect(afterAgainKeepScore.lastScore, 0.5);

      // Again with empty voiceMistakes clears mistakes and sets unlearned.
      final afterAgainEmptyVoice = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.again,
        voiceMistakes: const [],
        voiceScore: 0,
        reviewDateTime: t0.add(const Duration(minutes: 6)),
      );
      expect(afterAgainEmptyVoice.status, 'unlearned');
      expect(afterAgainEmptyVoice.wrongWordsCount, 0);
      expect(afterAgainEmptyVoice.lastMistakesJson, isNull);

      // Hard with non-empty voiceMistakes keeps mistake status and saves them.
      final afterHardVoiceMistakes = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.hard,
        voiceMistakes: const [(tokenIndex: 3, heard: 'miss')],
        voiceScore: 0.6,
        reviewDateTime: t0.add(const Duration(minutes: 7)),
      );
      expect(afterHardVoiceMistakes.status, 'mistake');
      expect(afterHardVoiceMistakes.wrongWordsCount, 1);
      expect(afterHardVoiceMistakes.lastScore, 0.6);

      // Hard with voiceMistakes and omitted voiceScore keeps lastScore.
      final afterHardKeepScore = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.hard,
        voiceMistakes: const [(tokenIndex: 3, heard: 'miss')],
        reviewDateTime: t0.add(const Duration(minutes: 7, seconds: 30)),
      );
      expect(afterHardKeepScore.lastScore, 0.6);

      // Hard on mistake without voiceMistakes clears stale mistake metadata.
      final afterHardClearMistake = await repo.submitChunkReview(
        chunkId: unlearnedChunk.id,
        rating: fsrs.Rating.hard,
        reviewDateTime: t0.add(const Duration(minutes: 8)),
      );
      expect(afterHardClearMistake.status, 'unlearned');
      expect(afterHardClearMistake.wrongWordsCount, 0);
      expect(afterHardClearMistake.lastMistakesJson, isNull);
    });

    test(
      'migrates v1 study database to v2 creating study_chunks table',
      () async {
        final raw = sqlite3.sqlite3.openInMemory()
          ..execute('''
          CREATE TABLE study_cards (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            poem_key TEXT NOT NULL UNIQUE,
            state INTEGER NOT NULL,
            step INTEGER NULL,
            stability REAL NULL,
            difficulty REAL NULL,
            due_millis INTEGER NOT NULL,
            last_review_millis INTEGER NULL
          );
        ''')
          ..execute('''
          CREATE TABLE study_review_logs (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            card_id INTEGER NOT NULL REFERENCES study_cards (id),
            rating INTEGER NOT NULL,
            review_millis INTEGER NOT NULL,
            review_duration_millis INTEGER NULL,
            UNIQUE (card_id, review_millis)
          );
        ''')
          ..execute('PRAGMA user_version = 1;');

        final migrated = StudyDatabase(NativeDatabase.opened(raw));
        addTearDown(migrated.close);
        final migratedRepo = StudyRepository(migrated);
        final chunks = await migratedRepo.addPoemToStudy(
          poemKey: 'poem:migrated',
          poemBody: body,
          now: t0,
        );
        expect(chunks, hasLength(2));
      },
    );

    test(
      'syncPoemChunks reconciles stale chunks and preserves surviving progress',
      () async {
        // Returns false when poem has no chunks yet.
        expect(
          await repo.syncPoemChunks(
            poemKey: 'poem:none',
            poemBody: 'One two',
            now: t0,
          ),
          isFalse,
        );

        // Start with 3 stanzas (tokens: 0..2, 2..4, 4..6).
        const oldBody = 'Alpha beta\n\nGamma delta\n\nEpsilon zeta';
        final initial = await repo.addPoemToStudy(
          poemKey: 'poem:sync',
          poemBody: oldBody,
          now: t0,
        );
        expect(initial, hasLength(3));
        // Mark the third stanza mastered so we can verify progress survives
        // when its chunkIndex/startLine shift after earlier stanzas merge.
        await repo.submitChunkReview(
          chunkId: initial[2].id,
          rating: fsrs.Rating.good,
          reviewDateTime: t0,
        );

        // New corpus merges first two stanzas into one (0..4) and keeps the
        // third stanza (4..6) at a shifted chunkIndex/lineIndex.
        const newBody = 'Alpha beta\nGamma delta\n\nEpsilon zeta';
        final changed = await repo.syncPoemChunks(
          poemKey: 'poem:sync',
          poemBody: newBody,
          now: t0,
        );
        expect(changed, isTrue);

        final synced = await repo.chunksForPoem('poem:sync');
        expect(synced, hasLength(2));
        expect((synced[0].startToken, synced[0].endToken), (0, 4));
        expect(synced[0].status, 'unlearned');
        expect((synced[1].startToken, synced[1].endToken), (4, 6));
        expect(synced[1].chunkIndex, 1);
        expect(synced[1].startLine, 3);
        expect(synced[1].status, 'mastered');

        // Second sync is a no-op.
        expect(
          await repo.syncPoemChunks(
            poemKey: 'poem:sync',
            poemBody: newBody,
            now: t0,
          ),
          isFalse,
        );
      },
    );

    test('recordRecitation prunes obsolete chunks from prior layout', () async {
      await repo.addPoemToStudy(
        poemKey: 'poem:reconcile',
        poemBody: 'One two\n\nThree four',
        now: t0,
      );
      expect(await repo.chunksForPoem('poem:reconcile'), hasLength(2));

      final merged = normalizeRecitationText('One two\nThree four');
      await repo.recordRecitation(
        poemKey: 'poem:reconcile',
        normalizedText: merged,
        feedback: const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
        ],
        now: t0,
      );

      final after = await repo.chunksForPoem('poem:reconcile');
      expect(after, hasLength(1));
      expect((after.single.startToken, after.single.endToken), (0, 4));
      expect(after.single.status, 'mastered');
    });

    test(
      'preview intervals, restoreChunkSnapshot, and getStudyStats',
      () async {
        await repo.addPoemToStudy(
          poemKey: 'poem:stats',
          poemBody: 'One two\n\nThree four',
          now: t0,
        );
        final chunks = await repo.chunksForPoem('poem:stats');
        expect(await repo.previewChunkIntervals(99999, asOf: t0), isEmpty);
        expect(await repo.previewPoemIntervals('missing', asOf: t0), isEmpty);

        final chunkIntervals = await repo.previewChunkIntervals(
          chunks.first.id,
          asOf: t0,
        );
        expect(chunkIntervals.keys, containsAll(fsrs.Rating.values));
        final poemIntervals = await repo.previewPoemIntervals(
          'poem:stats',
          asOf: t0,
        );
        expect(poemIntervals.keys, containsAll(fsrs.Rating.values));

        final before = (await repo.getChunkById(chunks.first.id))!;
        final reviewed = await repo.submitChunkReview(
          chunkId: chunks.first.id,
          rating: fsrs.Rating.good,
          reviewDateTime: t0,
        );
        expect(reviewed.status, 'mastered');

        // Log a whole-poem review on the previous day to test streak counting.
        final yesterday = t0.subtract(const Duration(days: 1));
        await repo.submitReview(
          poemKey: 'poem:stats',
          rating: fsrs.Rating.good,
          reviewDateTime: yesterday,
        );
        await repo.submitReview(
          poemKey: 'poem:stats',
          rating: fsrs.Rating.good,
          reviewDateTime: t0,
        );

        final statsToday = await repo.getStudyStats(now: t0);
        expect(statsToday.reviewedToday, 2);
        expect(statsToday.newLearnedToday, 1);
        expect(statsToday.streakDays, 2);
        expect(statsToday.masteredChunks, 1);
        expect(statsToday.totalChunks, 2);

        // Yesterday-only streak still counts as 1 on next day.
        final tomorrow = t0.add(const Duration(days: 1));
        final statsTomorrow = await repo.getStudyStats(now: tomorrow);
        expect(statsTomorrow.reviewedToday, 0);
        expect(statsTomorrow.streakDays, 2);

        // Undo restores chunk snapshot and removes its chunk review log.
        await repo.restoreChunkSnapshot(before);
        final restored = (await repo.getChunkById(chunks.first.id))!;
        expect(restored.status, before.status);
        expect(restored.lastReviewMillis, before.lastReviewMillis);
        final afterUndo = await repo.getStudyStats(now: t0);
        expect(afterUndo.reviewedToday, 1);
        expect(afterUndo.newLearnedToday, 0);
        expect(afterUndo.masteredChunks, 0);
      },
    );

    test(
      'applyDailyNewChunkPacing preserves reviewed and caps new chunks',
      () async {
        await repo.addPoemToStudy(
          poemKey: 'poem:p1',
          poemBody: 'One\n\nTwo\n\nThree',
          now: t0,
        );
        await repo.addPoemToStudy(
          poemKey: 'poem:p2',
          poemBody: 'Four\n\nFive',
          now: t0,
        );
        final p1 = await repo.chunksForPoem('poem:p1');
        final p2 = await repo.chunksForPoem('poem:p2');
        await repo.submitChunkReview(
          chunkId: p2.last.id,
          rating: fsrs.Rating.again,
          reviewDateTime: t0,
        );
        final p2LastReviewed = (await repo.getChunkById(p2.last.id))!;
        final rows = [p1[2], p1[0], p1[1], p2[0], p2LastReviewed];

        final paced = applyDailyNewChunkPacing(
          rows,
          dailyLimit: 2,
          newLearnedToday: 0,
        );
        expect(paced.hiddenNewCount, 2);
        expect(
          paced.allowed.map((c) => (c.poemKey, c.chunkIndex)).toList(),
          [
            ('poem:p2', 1),
            ('poem:p1', 0),
            ('poem:p1', 1),
          ],
        );

        final unlocked = applyDailyNewChunkPacing(
          rows,
          dailyLimit: 2,
          newLearnedToday: 1,
          extraAllowance: 3,
        );
        expect(unlocked.hiddenNewCount, 0);
        expect(unlocked.allowed, hasLength(5));
      },
    );

    test(
      'corpus poem override save, inspect, and revert reconcile chunks',
      () async {
        const key = 'en:sonnet:18';
        const originalBody = 'Line one\n\nLine two\n\nFootnote 1';
        const editedBody = 'Line one\n\nLine two';
        await repo.recordRecentPoem(
          poemId: 1,
          poemKey: key,
          language: 'en',
          title: 'Sonnet 18',
          authorNames: 'Shakespeare',
        );
        await repo.addPoemToStudy(
          poemKey: key,
          poemBody: originalBody,
          now: t0,
        );
        final initialChunks = await repo.chunksForPoem(key);
        await repo.submitChunkReview(
          chunkId: initialChunks.first.id,
          rating: fsrs.Rating.good,
          reviewDateTime: t0,
        );

        expect(await repo.hasCorpusOverride(key), isFalse);
        expect(await repo.hasCorpusOverride('user:abc'), isFalse);
        expect(await repo.overriddenCorpusPoemKeys(), isEmpty);

        // Revert with no override returns false.
        expect(
          await repo.revertCorpusPoemOverride(
            poemKey: key,
            originalBody: originalBody,
            originalTitle: 'Sonnet 18',
            originalAuthorNames: 'Shakespeare',
            originalLanguage: 'en',
            now: t0,
          ),
          isFalse,
        );

        // Save initial override -> removes footnote chunk, preserves stanza 1.
        final saved = await repo.saveCorpusPoemOverride(
          poemKey: key,
          originalBody: originalBody,
          title: 'Sonnet 18 (Clean)',
          body: editedBody,
          language: 'en',
          authorNames: 'Shakespeare',
          year: '1609',
          now: t0,
        );
        expect(saved.title, 'Sonnet 18 (Clean)');
        expect(saved.year, '1609');
        expect(await repo.hasCorpusOverride(key), isTrue);
        expect(await repo.overriddenCorpusPoemKeys(), {key});
        final afterSave = await repo.chunksForPoem(key);
        expect(afterSave, hasLength(2));
        expect(afterSave.first.status, 'mastered');

        // Update existing override metadata & blank year.
        final updated = await repo.saveCorpusPoemOverride(
          poemKey: key,
          originalBody: originalBody,
          title: 'Sonnet 18 (Edited)',
          body: editedBody,
          language: 'en',
          authorNames: 'William Shakespeare',
          year: '   ',
          now: t0.add(const Duration(minutes: 1)),
        );
        expect(updated.title, 'Sonnet 18 (Edited)');
        expect(updated.year, isNull);

        // Revert restores original body and reconciles chunks back to 3.
        final reverted = await repo.revertCorpusPoemOverride(
          poemKey: key,
          originalBody: originalBody,
          originalTitle: 'Sonnet 18',
          originalAuthorNames: 'Shakespeare',
          originalLanguage: 'en',
          now: t0.add(const Duration(minutes: 2)),
        );
        expect(reverted, isTrue);
        expect(await repo.hasCorpusOverride(key), isFalse);
        final afterRevert = await repo.chunksForPoem(key);
        expect(afterRevert, hasLength(3));
        expect(afterRevert.first.status, 'mastered');
      },
    );

    test('migrates StudyDatabase from schema v4 to v5', () async {
      final raw = sqlite3.sqlite3.openInMemory()
        ..execute('''
        CREATE TABLE study_cards (
          poem_key TEXT PRIMARY KEY,
          state INTEGER NOT NULL DEFAULT 1,
          step INTEGER,
          stability REAL,
          difficulty REAL,
          due_millis INTEGER NOT NULL,
          last_review_millis INTEGER,
          created_at_millis INTEGER NOT NULL,
          updated_at_millis INTEGER NOT NULL
        );
        CREATE TABLE study_review_logs (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          poem_key TEXT NOT NULL,
          rating INTEGER NOT NULL,
          review_millis INTEGER NOT NULL
        );
        CREATE TABLE recent_poems (
          poem_key TEXT PRIMARY KEY,
          language TEXT NOT NULL,
          title TEXT NOT NULL,
          author_names TEXT NOT NULL DEFAULT '',
          last_opened_millis INTEGER NOT NULL
        );
        CREATE TABLE study_chunks (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          poem_key TEXT NOT NULL,
          chunk_index INTEGER NOT NULL,
          start_token INTEGER NOT NULL,
          end_token INTEGER NOT NULL,
          start_line INTEGER NOT NULL,
          end_line INTEGER NOT NULL,
          excerpt TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'unlearned',
          wrong_words_count INTEGER NOT NULL DEFAULT 0,
          total_words_count INTEGER NOT NULL DEFAULT 0,
          last_score REAL,
          last_mistakes_json TEXT,
          state INTEGER NOT NULL DEFAULT 1,
          step INTEGER,
          stability REAL,
          difficulty REAL,
          due_millis INTEGER NOT NULL,
          last_review_millis INTEGER,
          created_at_millis INTEGER NOT NULL,
          updated_at_millis INTEGER NOT NULL
        );
        CREATE TABLE user_poems (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          poem_key TEXT NOT NULL UNIQUE,
          title TEXT NOT NULL,
          author_names TEXT NOT NULL DEFAULT '',
          body TEXT NOT NULL,
          year TEXT,
          language TEXT NOT NULL,
          source_url TEXT,
          content_hash TEXT NOT NULL,
          created_at_millis INTEGER NOT NULL,
          updated_at_millis INTEGER NOT NULL
        );
        CREATE TABLE user_poem_passages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_poem_id INTEGER NOT NULL,
          start_token INTEGER NOT NULL,
          end_token INTEGER NOT NULL,
          search_text TEXT NOT NULL
        );
        PRAGMA user_version = 4;
      ''');
      final migrated = StudyDatabase(NativeDatabase.opened(raw));
      addTearDown(migrated.close);
      final logs = await migrated.select(migrated.studyChunkReviewLogs).get();
      expect(logs, isEmpty);
      expect(migrated.schemaVersion, 5);
    });
  });

  group('Recitation snapshots, undo, and FSRS rating override', () {
    const body = 'Alpha beta gamma\n\nDelta epsilon zeta';

    test(
      'restores newly added poem completely on undo and overrides ratings '
      'idempotently without duplicate logs',
      () async {
        final normalized = normalizeRecitationText(body);
        final recorded = await repo.recordRecitationWithSnapshot(
          poemKey: 'poem:snap-new',
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.wrong, heard: 'oops'),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          ],
          now: t0,
        );
        expect(recorded.summary.addedPoem, isTrue);
        expect(recorded.summary.mistakeChunks, 1);
        expect(recorded.summary.unlearnedChunks, 1);
        expect(await repo.isStudyingPoem('poem:snap-new'), isTrue);

        // Override to Again -> chunk 0 keeps mistake, poem due reset.
        await repo.overrideRecitationRating(
          snapshot: recorded.snapshot,
          rating: fsrs.Rating.again,
        );
        var chunks = await repo.chunksForPoem('poem:snap-new');
        expect(chunks[0].status, 'mistake');
        expect(chunks[0].wrongWordsCount, 1);
        expect(chunks[1].status, 'unlearned');
        var logs = await db.select(db.studyChunkReviewLogs).get();
        expect(logs, hasLength(1));

        // Override to Hard -> mistake kept for chunk with mistakes.
        await repo.overrideRecitationRating(
          snapshot: recorded.snapshot,
          rating: fsrs.Rating.hard,
        );
        chunks = await repo.chunksForPoem('poem:snap-new');
        expect(chunks[0].status, 'mistake');
        logs = await db.select(db.studyChunkReviewLogs).get();
        expect(logs, hasLength(1));

        // Override to Easy -> mastered uniformly, still only 1 log entry.
        await repo.overrideRecitationRating(
          snapshot: recorded.snapshot,
          rating: fsrs.Rating.easy,
        );
        chunks = await repo.chunksForPoem('poem:snap-new');
        expect(chunks[0].status, 'mastered');
        expect(chunks[0].wrongWordsCount, 0);
        expect(chunks[0].lastMistakesJson, isNull);
        expect(chunks[0].lastScore, 1);
        logs = await db.select(db.studyChunkReviewLogs).get();
        expect(logs, hasLength(1));

        // Undo removes newly created poem card, chunks, and logs completely.
        await repo.restoreRecitationSnapshot(recorded.snapshot);
        expect(await repo.isStudyingPoem('poem:snap-new'), isFalse);
        expect(await repo.chunksForPoem('poem:snap-new'), isEmpty);
        expect(await db.select(db.studyChunkReviewLogs).get(), isEmpty);
      },
    );

    test(
      'restores previously studied poem card and chunks and handles Hard '
      'on mastered and clean new chunks',
      () async {
        final normalized = normalizeRecitationText(body);
        final initialChunks = await repo.addPoemToStudy(
          poemKey: 'poem:snap-existing',
          poemBody: body,
          now: t0,
        );
        await repo.submitChunkReview(
          chunkId: initialChunks[0].id,
          rating: fsrs.Rating.good,
          reviewDateTime: t0,
        );
        final beforeCard = await repo.getOrCreateCard('poem:snap-existing');
        final t1 = t0.add(const Duration(hours: 2));

        final recorded = await repo.recordRecitationWithSnapshot(
          poemKey: 'poem:snap-existing',
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 4, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 5, verdict: WordVerdict.correct, heard: null),
          ],
          now: t1,
        );
        expect(recorded.summary.addedPoem, isFalse);

        // Hard preserves previously mastered chunk 0 and marks unlearned chunk
        // 1 as unlearned when clean.
        await repo.overrideRecitationRating(
          snapshot: recorded.snapshot,
          rating: fsrs.Rating.hard,
        );
        var chunks = await repo.chunksForPoem('poem:snap-existing');
        expect(chunks[0].status, 'mastered');
        expect(chunks[1].status, 'unlearned');

        // Again on clean chunks sets unlearned.
        await repo.overrideRecitationRating(
          snapshot: recorded.snapshot,
          rating: fsrs.Rating.again,
        );
        chunks = await repo.chunksForPoem('poem:snap-existing');
        expect(chunks[0].status, 'unlearned');
        expect(chunks[1].status, 'unlearned');

        // Good sets both mastered.
        await repo.overrideRecitationRating(
          snapshot: recorded.snapshot,
          rating: fsrs.Rating.good,
        );
        chunks = await repo.chunksForPoem('poem:snap-existing');
        expect(chunks.every((c) => c.status == 'mastered'), isTrue);

        // Undo restores original chunk IDs/statuses and original poem card.
        await repo.restoreRecitationSnapshot(recorded.snapshot);
        chunks = await repo.chunksForPoem('poem:snap-existing');
        expect(chunks[0].id, initialChunks[0].id);
        expect(chunks[0].status, 'mastered');
        expect(chunks[1].status, 'unlearned');
        final restoredCard = await repo.getOrCreateCard('poem:snap-existing');
        expect(restoredCard.due, beforeCard.due);
        final logs = await db.select(db.studyChunkReviewLogs).get();
        expect(logs, hasLength(1));
        expect(logs.single.reviewMillis, t0.millisecondsSinceEpoch);
      },
    );

    test(
      'overrideRecitationRating with again pulls future card due date back',
      () async {
        final normalized = normalizeRecitationText(body);
        await repo.addPoemToStudy(
          poemKey: 'poem:snap-future',
          poemBody: body,
          now: t0,
        );
        await repo.submitReview(
          poemKey: 'poem:snap-future',
          rating: fsrs.Rating.easy,
          reviewDateTime: t0,
        );
        final cardBefore = await repo.getOrCreateCard('poem:snap-future');
        final t1 = t0.add(const Duration(minutes: 5));
        expect(cardBefore.due.isAfter(t1), isTrue);

        final recorded = await repo.recordRecitationWithSnapshot(
          poemKey: 'poem:snap-future',
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          ],
          now: t1,
        );
        await repo.overrideRecitationRating(
          snapshot: recorded.snapshot,
          rating: fsrs.Rating.again,
        );
        final cardAfter = await repo.getOrCreateCard('poem:snap-future');
        expect(cardAfter.due, t1);
      },
    );
  });
}
