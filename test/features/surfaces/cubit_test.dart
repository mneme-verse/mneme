import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mocktail/mocktail.dart';

class MockPoetryRepository extends Mock implements PoetryRepository {
  @override
  Stream<Set<String>> get onPoemsDownloaded =>
      const Stream<Set<String>>.empty();

  @override
  Future<SearchPoemsResult> searchPoemsWithConfidence(
    String query,
    List<String> activeLanguages, {
    int limit = 20,
    int offset = 0,
    bool customOnly = false,
  }) async => SearchPoemsResult(
    poems: await searchPoems(
      query,
      activeLanguages,
      limit: limit,
      offset: offset,
      customOnly: customOnly,
    ),
  );

  @override
  Future<SearchPoemsResult> searchPoemsByAuthorWithConfidence(
    String authorName,
    String query,
    List<String> activeLanguages, {
    int limit = 30,
  }) async => SearchPoemsResult(
    poems: await searchPoemsByAuthor(
      authorName,
      query,
      activeLanguages,
      limit: limit,
    ),
  );
}

class MockStudyRepository extends Mock implements StudyRepository {}

/// Seeds an English in-memory database for the group repository.
Future<PoetryRepository> _seededRepo() async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final repo = PoetryRepository(db);
  await seedDatabase(db, language: 'en');
  return repo;
}

void main() {
  late PoetryRepository repo;

  setUp(() async => repo = await _seededRepo());

  group('ReaderCubit', () {
    setUp(() => registerFallbackValue(fsrs.Rating.good));

    blocTest<ReaderCubit, ReaderState>(
      'loads a poem by id',
      build: () => ReaderCubit(repo),
      act: (cubit) => cubit.load(1),
      expect: () => [
        const ReaderLoading(),
        isA<ReaderLoaded>().having(
          (state) => state.poem.title,
          'title',
          'The Raven',
        ),
      ],
    );

    blocTest<ReaderCubit, ReaderState>(
      'missing poem emits missing',
      build: () => ReaderCubit(repo),
      act: (cubit) => cubit.load(999),
      expect: () => [const ReaderLoading(), const ReaderMissing()],
    );

    blocTest<ReaderCubit, ReaderState>(
      'repository failure emits error, never throws',
      build: () {
        final failing = MockPoetryRepository();
        when(
          () => failing.getPoemById(any()),
        ).thenThrow(Exception('db gone'));
        return ReaderCubit(failing);
      },
      act: (cubit) => cubit.load(1),
      expect: () => [const ReaderLoading(), isA<ReaderError>()],
    );

    late MockStudyRepository study;

    blocTest<ReaderCubit, ReaderState>(
      'grade records the rating for the loaded poem',
      build: () {
        study = MockStudyRepository();
        when(() => study.isStudyingPoem(any())).thenAnswer((_) async => false);
        when(
          () => study.hasCorpusOverride(any()),
        ).thenAnswer((_) async => false);
        when(
          () => study.getUserPoemSourceUrl(any()),
        ).thenAnswer((_) async => null);
        when(
          () => study.previewPoemIntervals(any()),
        ).thenAnswer((_) async => const {});
        when(
          () => study.submitReview(
            poemKey: any(named: 'poemKey'),
            rating: any(named: 'rating'),
          ),
        ).thenAnswer(
          (_) async => (
            card: fsrs.Card(cardId: 1),
            log: fsrs.ReviewLog(
              cardId: 1,
              rating: fsrs.Rating.good,
              reviewDateTime: DateTime.utc(2026, 9, 13),
            ),
          ),
        );
        return ReaderCubit(repo, study);
      },
      act: (cubit) async {
        await cubit.load(1);
        await cubit.grade(fsrs.Rating.good);
      },
      expect: () => [
        const ReaderLoading(),
        isA<ReaderLoaded>(),
      ],
      verify: (_) => verify(
        () => study.submitReview(
          poemKey: 'poetree:en:raven',
          rating: fsrs.Rating.good,
        ),
      ).called(1),
    );

    blocTest<ReaderCubit, ReaderState>(
      'addToStudy enrolls the loaded poem and emits isInStudy true',
      build: () {
        study = MockStudyRepository();
        when(() => study.isStudyingPoem(any())).thenAnswer((_) async => false);
        when(
          () => study.hasCorpusOverride(any()),
        ).thenAnswer((_) async => false);
        when(
          () => study.getUserPoemSourceUrl(any()),
        ).thenAnswer((_) async => null);
        when(
          () => study.previewPoemIntervals(any()),
        ).thenAnswer((_) async => const {});
        when(
          () => study.addPoemToStudy(
            poemKey: any(named: 'poemKey'),
            poemBody: any(named: 'poemBody'),
          ),
        ).thenAnswer((_) async => const []);
        return ReaderCubit(repo, study);
      },
      act: (cubit) async {
        await cubit.load(1);
        await cubit.addToStudy();
      },
      expect: () => [
        const ReaderLoading(),
        isA<ReaderLoaded>().having((s) => s.isInStudy, 'isInStudy', isFalse),
        isA<ReaderLoaded>().having((s) => s.isInStudy, 'isInStudy', isTrue),
      ],
      verify: (_) => verify(
        () => study.addPoemToStudy(
          poemKey: 'poetree:en:raven',
          poemBody: any(named: 'poemBody'),
        ),
      ).called(1),
    );

    blocTest<ReaderCubit, ReaderState>(
      'addToStudy without a study repository is a no-op',
      build: () => ReaderCubit(repo),
      act: (cubit) async {
        await cubit.load(1);
        final added = await cubit.addToStudy();
        expect(added, isFalse);
      },
      expect: () => [
        const ReaderLoading(),
        isA<ReaderLoaded>(),
      ],
    );

    blocTest<ReaderCubit, ReaderState>(
      'grade without a study repository is a no-op',
      build: () => ReaderCubit(repo),
      act: (cubit) async {
        await cubit.load(1);
        await cubit.grade(fsrs.Rating.good);
      },
      expect: () => [
        const ReaderLoading(),
        isA<ReaderLoaded>(),
      ],
    );
  });

  group('SearchCubit', () {
    blocTest<SearchCubit, SearchState>(
      'empty query with all status loads library poems',
      build: () => SearchCubit(repo, debounce: Duration.zero),
      act: (cubit) => cubit.load(
        query: '   ',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
      ),
      wait: const Duration(milliseconds: 20),
      expect: () => [
        const SearchLoading(),
        isA<SearchLoaded>().having(
          (state) => state.poems.map((p) => p.title),
          'titles',
          contains('The Raven'),
        ),
      ],
    );

    blocTest<SearchCubit, SearchState>(
      'debounced query settles into poem and author results',
      build: () => SearchCubit(repo, debounce: Duration.zero),
      act: (cubit) => cubit.load(
        query: 'Poe',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
      ),
      wait: const Duration(milliseconds: 20),
      expect: () => [
        const SearchLoading(),
        isA<SearchLoaded>()
            .having(
              (state) => state.poems.map((poem) => poem.title),
              'titles',
              contains('The Raven'),
            )
            .having(
              (state) => state.authors.map((a) => a.author.name),
              'authors',
              contains('Edgar Allan Poe'),
            ),
      ],
    );

    blocTest<SearchCubit, SearchState>(
      'repository failure emits error',
      build: () {
        final failing = MockPoetryRepository();
        when(
          () => failing.searchPoems(
            any(),
            any(),
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
            customOnly: any(named: 'customOnly'),
          ),
        ).thenThrow(Exception('db gone'));
        when(
          () => failing.recognizeAuthorInQuery(any(), any()),
        ).thenAnswer((_) async => null);
        return SearchCubit(failing, debounce: Duration.zero);
      },
      act: (cubit) => cubit.load(
        query: 'Rav',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
      ),
      wait: const Duration(milliseconds: 20),
      expect: () => [const SearchLoading(), isA<SearchError>()],
    );

    blocTest<SearchCubit, SearchState>(
      'rapid keystrokes keep only the latest result',
      build: () => SearchCubit(
        repo,
        debounce: const Duration(milliseconds: 30),
      ),
      act: (cubit) => cubit
        ..load(
          query: 'Rav',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.all),
        )
        ..load(
          query: 'Annabel',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.all),
        ),
      wait: const Duration(milliseconds: 150),
      expect: () => [
        const SearchLoading(),
        isA<SearchLoaded>().having(
          (state) => state.poems.map((poem) => poem.title),
          'titles',
          contains('Annabel Lee'),
        ),
      ],
    );

    blocTest<SearchCubit, SearchState>(
      'author filter loads poems for author with empty query',
      build: () => SearchCubit(repo, debounce: Duration.zero),
      act: (cubit) => cubit.load(
        query: '',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(
          status: PoemStatusFilter.all,
          author: 'Edgar Allan Poe',
        ),
        immediate: true,
      ),
      wait: const Duration(milliseconds: 20),
      expect: () => [
        const SearchLoading(),
        isA<SearchLoaded>()
            .having((state) => state.authors, 'authors', isEmpty)
            .having(
              (state) => state.poems.map((p) => p.title),
              'titles',
              containsAll(['The Raven', 'Annabel Lee']),
            ),
      ],
    );

    blocTest<SearchCubit, SearchState>(
      'implicit author recognition deduplicates recognized author chip',
      build: () {
        final mockRepo = MockPoetryRepository();
        const poe = AuthorListItem(
          author: Author(id: 1, name: 'Edgar Allan Poe', poemCount: 50),
          language: 'en',
        );
        const other = AuthorListItem(
          author: Author(id: 2, name: 'Other Poet', poemCount: 10),
          language: 'en',
        );
        when(
          () => mockRepo.searchAuthors(
            any(),
            any(),
            limit: any(named: 'limit'),
          ),
        ).thenAnswer((_) async => const [other, poe]);
        when(
          () => mockRepo.recognizeAuthorInQuery(any(), any()),
        ).thenAnswer(
          (_) async => const RecognizedAuthorQuery(
            author: poe,
            remainingQuery: 'raven',
          ),
        );
        when(
          () => mockRepo.searchPoemsByAuthor(
            any(),
            any(),
            any(),
            limit: any(named: 'limit'),
          ),
        ).thenAnswer((_) async => const []);
        when(
          () => mockRepo.searchPoems(
            any(),
            any(),
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
            customOnly: any(named: 'customOnly'),
          ),
        ).thenAnswer((_) async => const []);
        when(
          () => mockRepo.isSemanticSearchReady(any()),
        ).thenReturn(false);
        return SearchCubit(mockRepo, debounce: Duration.zero);
      },
      act: (cubit) => cubit.load(
        query: 'raven Poe',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(status: PoemStatusFilter.all),
        immediate: true,
      ),
      wait: const Duration(milliseconds: 20),
      expect: () => [
        const SearchLoading(),
        isA<SearchLoaded>().having(
          (state) => state.authors.map((a) => a.author.name).toList(),
          'authors',
          ['Edgar Allan Poe', 'Other Poet'],
        ),
      ],
    );

    test('skips corpus search when superseded after study lookup', () async {
      final studyGate = Completer<List<StudyChunk>>();
      final mockStudy = MockStudyRepository();
      final mockRepo = MockPoetryRepository();
      when(
        () => mockStudy.studyChunks(limit: any(named: 'limit')),
      ).thenAnswer((_) => studyGate.future);
      when(mockStudy.studiedPoemKeys).thenAnswer((_) async => const <String>{});
      when(
        () => mockRepo.searchAuthors(any(), any(), limit: any(named: 'limit')),
      ).thenAnswer((_) async => const []);
      when(
        () => mockRepo.recognizeAuthorInQuery(any(), any()),
      ).thenAnswer((_) async => null);
      when(
        () => mockRepo.searchPoems(
          any(),
          any(),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          customOnly: any(named: 'customOnly'),
        ),
      ).thenAnswer((_) async => const []);
      when(() => mockRepo.isSemanticSearchReady(any())).thenReturn(false);

      final cubit = SearchCubit(
        mockRepo,
        study: mockStudy,
        debounce: Duration.zero,
      );
      addTearDown(cubit.close);

      cubit
        ..load(
          query: 'first',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.all),
          immediate: true,
        )
        ..load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.inStudy),
          immediate: true,
        );
      studyGate.complete(const []);
      await Future<void>.delayed(Duration.zero);

      verifyNever(
        () => mockRepo.searchPoems(
          any(),
          any(),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          customOnly: any(named: 'customOnly'),
        ),
      );
    });

    test('skips poem search when superseded after author lookup', () async {
      final authorGate = Completer<RecognizedAuthorQuery?>();
      final mockRepo = MockPoetryRepository();
      when(
        () => mockRepo.searchAuthors(any(), any(), limit: any(named: 'limit')),
      ).thenAnswer((_) async => const []);
      when(
        () => mockRepo.recognizeAuthorInQuery(any(), any()),
      ).thenAnswer((_) => authorGate.future);
      when(
        () => mockRepo.searchPoems(
          any(),
          any(),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          customOnly: any(named: 'customOnly'),
        ),
      ).thenAnswer((_) async => const []);
      when(() => mockRepo.isSemanticSearchReady(any())).thenReturn(false);

      final cubit = SearchCubit(mockRepo, debounce: Duration.zero);
      addTearDown(cubit.close);

      cubit
        ..load(
          query: 'first query',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.all),
          immediate: true,
        )
        ..load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.inStudy),
          immediate: true,
        );
      authorGate.complete(null);
      await Future<void>.delayed(Duration.zero);

      verifyNever(
        () => mockRepo.searchPoems(
          any(),
          any(),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          customOnly: any(named: 'customOnly'),
        ),
      );
    });
  });

  group('emit-after-close safety', () {
    test('ReaderCubit ignores late load completion after close', () async {
      final completer = Completer<Poem?>();
      final mockRepo = MockPoetryRepository();
      when(
        () => mockRepo.getPoemById(any(), language: any(named: 'language')),
      ).thenAnswer((_) => completer.future);

      final cubit = ReaderCubit(mockRepo);
      final future = cubit.load(1);
      await cubit.close();
      completer.complete(null);
      await future;
    });

    test('SearchCubit ignores late query completion after close', () async {
      final completer = Completer<List<AuthorListItem>>();
      final mockRepo = MockPoetryRepository();
      when(
        () => mockRepo.searchAuthors(any(), any(), limit: any(named: 'limit')),
      ).thenAnswer((_) => completer.future);
      when(
        () => mockRepo.recognizeAuthorInQuery(any(), any()),
      ).thenAnswer((_) async => null);
      when(
        () => mockRepo.searchPoems(
          any(),
          any(),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          customOnly: any(named: 'customOnly'),
        ),
      ).thenAnswer((_) async => const []);
      when(() => mockRepo.isSemanticSearchReady(any())).thenReturn(false);

      final cubit = SearchCubit(mockRepo, debounce: Duration.zero)
        ..load(
          query: 'Poe',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.all),
          immediate: true,
        );
      await cubit.close();
      completer.complete(const []);
      await Future<void>.delayed(Duration.zero);
    });

    test('StudyCubit ignores late load completion after close', () async {
      final completer = Completer<List<StudyChunk>>();
      final mockStudy = MockStudyRepository();
      final mockPoetry = MockPoetryRepository();
      when(
        () => mockStudy.studyChunks(
          status: any(named: 'status'),
          dueOnly: any(named: 'dueOnly'),
        ),
      ).thenAnswer((_) => completer.future);
      when(mockStudy.duePoemKeys).thenAnswer((_) async => const []);

      final cubit = StudyCubit(mockStudy, mockPoetry);
      final future = cubit.load();
      await cubit.close();
      completer.complete(const []);
      await future;
    });
  });
}
