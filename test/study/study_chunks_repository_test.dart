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

      // Again on mistake keeps mistake status and due now.
      final afterAgainMistake = await repo.submitChunkReview(
        chunkId: mistakeChunk.id,
        rating: fsrs.Rating.again,
        reviewDateTime: t0,
      );
      expect(afterAgainMistake.status, 'mistake');
      expect(afterAgainMistake.dueMillis, t0.millisecondsSinceEpoch);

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
  });
}
