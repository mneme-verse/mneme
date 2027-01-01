import 'package:bloc_test/bloc_test.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

void main() {
  late PoetryRepository poetry;
  late StudyRepository study;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final corpus = AppDatabase(NativeDatabase.memory());
    addTearDown(corpus.close);
    poetry = PoetryRepository(corpus);
    await seedDatabase(corpus, language: 'en');

    final studyDb = StudyDatabase(NativeDatabase.memory());
    addTearDown(studyDb.close);
    study = StudyRepository(
      studyDb,
      scheduler: fsrs.Scheduler(enableFuzzing: false),
    );
  });

  group('StudyCubit', () {
    blocTest<StudyCubit, StudyState>(
      'empty queue loads with no rows',
      build: () => StudyCubit(study, poetry),
      act: (cubit) => cubit.load(),
      expect: () => [
        const StudyLoading(),
        isA<StudyLoaded>()
            .having((state) => state.due, 'due', isEmpty)
            .having((state) => state.dueChunks, 'dueChunks', isEmpty)
            .having((state) => state.mistakeChunks, 'mistakeChunks', isEmpty)
            .having(
              (state) => state.unlearnedChunks,
              'unlearnedChunks',
              isEmpty,
            ),
      ],
    );

    blocTest<StudyCubit, StudyState>(
      'due card without chunks resolves its poem title',
      build: () => StudyCubit(study, poetry),
      setUp: () async {
        await study.getOrCreateCard('poetree:en:raven');
      },
      act: (cubit) => cubit.load(),
      expect: () => [
        const StudyLoading(),
        isA<StudyLoaded>()
            .having((state) => state.due.length, 'count', 1)
            .having(
              (state) => state.due.first.title,
              'title',
              'The Raven',
            ),
      ],
    );

    blocTest<StudyCubit, StudyState>(
      'loads due, mistake, and unlearned chunks and preserves selected tab',
      build: () => StudyCubit(study, poetry),
      setUp: () async {
        final poem = (await poetry.getPoemByKey('poetree:en:raven'))!;
        final normalized = normalizeRecitationText(poem.body);
        await study.recordRecitation(
          poemKey: poem.poemKey,
          normalizedText: normalized,
          feedback: const [
            (tokenIndex: 0, verdict: WordVerdict.wrong, heard: 'bad'),
            (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
          ],
        );
        // Unknown poem key is silently skipped.
        await study.addPoemToStudy(
          poemKey: 'poetree:en:missing',
          poemBody: 'Ghost line here',
        );
      },
      act: (cubit) async {
        await cubit.load();
        cubit
          ..selectTab(StudyTab.mistakes)
          ..selectTab(StudyTab.mistakes);
        await cubit.load();
      },
      expect: () => [
        const StudyLoading(),
        isA<StudyLoaded>()
            .having((s) => s.due, 'deduplicated poem due', isEmpty)
            .having((s) => s.dueChunks.length, 'dueChunks', 1)
            .having((s) => s.mistakeChunks.length, 'mistakeChunks', 1)
            .having((s) => s.activeTab, 'activeTab', StudyTab.due),
        isA<StudyLoaded>().having(
          (s) => s.activeTab,
          'activeTab',
          StudyTab.mistakes,
        ),
        const StudyLoading(),
        isA<StudyLoaded>().having(
          (s) => s.activeTab,
          'activeTab preserved',
          StudyTab.mistakes,
        ),
      ],
    );

    test('StudyChunkItem.copyFromChunk updates status and mistakes', () async {
      final poem = (await poetry.getPoemByKey('poetree:en:raven'))!;
      final chunks = await study.addPoemToStudy(
        poemKey: poem.poemKey,
        poemBody: poem.body,
      );
      final cubit = StudyCubit(study, poetry);
      addTearDown(cubit.close);
      await cubit.load();
      final loaded = cubit.state as StudyLoaded;
      final item = loaded.unlearnedChunks.first;

      final updatedRow = await study.submitChunkReview(
        chunkId: chunks.first.id,
        rating: fsrs.Rating.good,
      );
      final copied = item.copyFromChunk(updatedRow);
      expect(copied.status, StudyChunkStatus.mastered);
      expect(copied.wrongWordsCount, 0);
      expect(copied.mistakes, isEmpty);
    });

    test(
      'load reconciles stale chunks when poem stanza layout changes',
      () async {
        final poem = (await poetry.getPoemByKey('poetree:en:raven'))!;
        // Seed stale chunks from a different stanza split of the same poem.
        await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: 'Once upon\n\na midnight dreary...',
        );
        expect(await study.chunksForPoem(poem.poemKey), hasLength(2));

        final cubit = StudyCubit(study, poetry);
        addTearDown(cubit.close);
        await cubit.load();

        final loaded = cubit.state as StudyLoaded;
        expect(loaded.unlearnedChunks, hasLength(1));
        expect(await study.chunksForPoem(poem.poemKey), hasLength(1));
      },
    );

    test('queues concurrent load calls instead of dropping them', () async {
      final cubit = StudyCubit(study, poetry);
      addTearDown(cubit.close);
      final first = cubit.load();
      // Add a study card while the first load is still in flight.
      final mutation = study.getOrCreateCard('poetree:en:raven');
      final second = cubit.load();
      await Future.wait([first, mutation, second]);
      final loaded = cubit.state as StudyLoaded;
      expect(loaded.due, hasLength(1));
    });

    test(
      'filters disabled languages before pacing and excludes paced poems from '
      'whole-poem due',
      () async {
        final poem = (await poetry.getPoemByKey('poetree:en:raven'))!;
        await study.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        await study.getOrCreateCard(poem.poemKey);
        // Add a Russian poem (disabled when activeLanguages is ['en']).
        await study.addPoemToStudy(
          poemKey: 'poetree:ru:missing_lang',
          poemBody: 'Line one\nLine two',
        );

        final cubit = StudyCubit(
          study,
          poetry,
          activeLanguages: const ['en'],
          dailyNewChunkLimit: 1,
        );
        addTearDown(cubit.close);
        await cubit.load();
        final loaded = cubit.state as StudyLoaded;
        // Disabled-language chunk must not consume today's EN slot.
        expect(loaded.dueChunks, hasLength(1));
        expect(loaded.dueChunks.first.poemKey, poem.poemKey);

        // With limit 0, the EN chunk is paced out, yet its poem must not leak
        // into whole-poem due.
        final zeroCubit = StudyCubit(
          study,
          poetry,
          activeLanguages: const ['en'],
          dailyNewChunkLimit: 0,
        );
        addTearDown(zeroCubit.close);
        await zeroCubit.load();
        final zeroLoaded = zeroCubit.state as StudyLoaded;
        expect(zeroLoaded.dueChunks, isEmpty);
        expect(zeroLoaded.due, isEmpty);
        expect(zeroLoaded.hiddenNewChunksCount, 1);
      },
    );
  });
}
