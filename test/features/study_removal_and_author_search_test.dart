import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

class _FakeRecitationDriver implements RecitationDriver {
  @override
  List<TimedToken> get lastTokens => const [];

  @override
  bool get isFinalTranscript => false;

  @override
  Future<AcousticRescoreResult?> rescoreSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async => null;

  @override
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async => null;

  @override
  FutureOr<void> Function(String text) onTranscript = (_) {};

  @override
  void Function(Object error) onError = (_) {};

  @override
  void Function(TranscribePrepareProgress? progress)? onPrepareProgress;

  @override
  void Function(double level)? onAudioLevel;

  @override
  String notificationText = '';

  @override
  String get modelPath => '/tmp/fake-model';

  @override
  String? get vadModelPath => null;

  @override
  String? get language => 'en';

  @override
  RecordedAudio? get lastRecording => null;

  bool listening = false;
  bool stopCalled = false;

  @override
  bool get isListening => listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async {
    listening = true;
  }

  @override
  Future<void> stop() async {
    listening = false;
    stopCalled = true;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> dispose() async {}
}

class _FakeRecordingPlayer implements RecordingPlayer {
  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());

  @override
  ValueListenable<RecordingPlaybackState> get state => _state;

  @override
  Future<void> clear() async {}

  @override
  Future<void> dispose() async {
    _state.dispose();
  }

  @override
  Future<void> load(RecordedAudio recording) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> seek(Duration position) async {}
}

Widget _wrapApp(
  Widget home, {
  Key? appKey,
  List<RepositoryProvider<dynamic>> providers = const [],
}) {
  final app = MaterialApp(
    key: appKey,
    theme: MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  );
  if (providers.isEmpty) return app;
  return MultiRepositoryProvider(providers: providers, child: app);
}

Future<({AppDatabase db, int firstPoemId, int secondPoemId})>
_seedAuthorDb() async {
  final db = AppDatabase(NativeDatabase.memory());
  final authorId = await db
      .into(db.authors)
      .insert(AuthorsCompanion.insert(name: 'Александр Пушкин', poemCount: 2));
  final firstId = await db
      .into(db.poems)
      .insert(
        PoemsCompanion.insert(
          poemKey: 'ru:winter',
          title: 'Зимнее утро',
          altTitles: const Value('Мороз и солнце'),
          body:
              'Мороз и солнце; день чудесный!\n'
              'Ещё ты дремлешь, друг прелестный',
          authorNames: 'Александр Пушкин',
          contentHash: '1' * 64,
          language: 'ru',
        ),
      );
  final secondId = await db
      .into(db.poems)
      .insert(
        PoemsCompanion.insert(
          poemKey: 'ru:birch',
          title: 'Берёза',
          body: 'Белая строка\n\nВторая тёплая строка',
          authorNames: 'Александр Пушкин',
          contentHash: '2' * 64,
          language: 'ru',
        ),
      );
  await db
      .into(db.poemAuthors)
      .insert(PoemAuthorsCompanion.insert(poemId: firstId, authorId: authorId));
  await db
      .into(db.poemAuthors)
      .insert(
        PoemAuthorsCompanion.insert(poemId: secondId, authorId: authorId),
      );
  return (db: db, firstPoemId: firstId, secondPoemId: secondId);
}

StudyChunkItem _toItem(Poem poem, StudyChunk row) => StudyChunkItem(
  chunkId: row.id,
  poemId: poem.id,
  poemKey: poem.poemKey,
  poemTitle: poem.title,
  authorNames: poem.authorNames,
  language: poem.language,
  poemBody: poem.body,
  chunkIndex: row.chunkIndex,
  startToken: row.startToken,
  endToken: row.endToken,
  startLine: row.startLine,
  endLine: row.endLine,
  excerpt: row.excerpt,
  status: StudyChunkStatus.fromValue(row.status),
  wrongWordsCount: row.wrongWordsCount,
  totalWordsCount: row.totalWordsCount,
  lastScore: row.lastScore,
  mistakes: decodeMistakesJson(row.lastMistakesJson),
);

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('StudyRepository.removeChunkFromStudy & syncPoemChunks', () {
    late StudyDatabase studyDb;
    late StudyRepository repo;
    final t0 = DateTime.utc(2026, 12, 23, 5);

    setUp(() {
      studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      repo = StudyRepository(
        studyDb,
        scheduler: fsrs.Scheduler(enableFuzzing: false),
      );
    });

    test('returns false for missing chunk id', () async {
      expect(await repo.removeChunkFromStudy(99999), isFalse);
    });

    test(
      'removes single chunk without resurrecting it on syncPoemChunks',
      () async {
        const body = 'Alpha beta\n\nGamma delta';
        final chunks = await repo.addPoemToStudy(
          poemKey: 'en:two',
          poemBody: body,
          now: t0,
        );
        expect(chunks, hasLength(2));

        expect(await repo.removeChunkFromStudy(chunks.first.id), isTrue);
        expect(await repo.isStudyingPoem('en:two'), isTrue);
        final remaining = await repo.chunksForPoem('en:two');
        expect(remaining.map((c) => c.id), [chunks.last.id]);

        // Subsequent syncPoemChunks must not recreate the deleted chunk.
        expect(
          await repo.syncPoemChunks(
            poemKey: 'en:two',
            poemBody: body,
            now: t0,
          ),
          isFalse,
        );
        expect(await repo.chunksForPoem('en:two'), hasLength(1));

        // Removing the last chunk cleans up the poem card too.
        expect(await repo.removeChunkFromStudy(chunks.last.id), isTrue);
        expect(await repo.isStudyingPoem('en:two'), isFalse);
        expect(await repo.duePoemKeys(asOf: t0), isEmpty);
      },
    );
  });

  group('StudyCubit removal methods', () {
    test('removeChunk and removePoem reload state', () async {
      final seeded = await _seedAuthorDb();
      addTearDown(seeded.db.close);
      final poetry = PoetryRepository(seeded.db);
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final study = StudyRepository(studyDb);
      final birch = (await poetry.getPoemByKey('ru:birch'))!;
      final chunks = await study.addPoemToStudy(
        poemKey: birch.poemKey,
        poemBody: birch.body,
      );
      await study.addPoemToStudy(poemKey: 'ru:winter', poemBody: '');

      final cubit = StudyCubit(study, poetry, activeLanguages: const ['ru']);
      addTearDown(cubit.close);
      await cubit.load();
      expect((cubit.state as StudyLoaded).dueChunks, hasLength(2));

      expect(await cubit.removeChunk(chunks.first.id), isTrue);
      expect((cubit.state as StudyLoaded).dueChunks, hasLength(1));

      await cubit.removePoem('ru:winter');
      expect((cubit.state as StudyLoaded).due, isEmpty);
    });
  });

  group('StudyPage removal menus', () {
    testWidgets(
      'removes chunk and poem from StudyPage card menus with confirmation',
      (tester) async {
        final seeded = await _seedAuthorDb();
        addTearDown(seeded.db.close);
        final poetry = PoetryRepository(seeded.db);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final birch = (await poetry.getPoemByKey('ru:birch'))!;
        final chunks = await study.addPoemToStudy(
          poemKey: birch.poemKey,
          poemBody: birch.body,
        );
        await study.addPoemToStudy(poemKey: 'ru:winter', poemBody: '');
        await studyDb
            .update(studyDb.studyChunks)
            .write(const StudyChunksCompanion(dueMillis: Value(0)));

        await tester.pumpWidget(
          _wrapApp(
            const StudyPage(activeLanguages: ['ru']),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Cancel removing first chunk.
        await tester.tap(
          find.byKey(ValueKey('chunk-card-menu-${chunks.first.id}')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove chunk from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(await study.chunksForPoem(birch.poemKey), hasLength(2));

        // Confirm removing first chunk.
        await tester.tap(
          find.byKey(ValueKey('chunk-card-menu-${chunks.first.id}')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove chunk from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(find.text('Chunk removed from study'), findsOneWidget);
        expect(await study.chunksForPoem(birch.poemKey), hasLength(1));

        // Confirm removing whole poem from remaining chunk card menu.
        await tester.tap(
          find.byKey(ValueKey('chunk-card-menu-${chunks.last.id}')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove poem from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(await study.isStudyingPoem(birch.poemKey), isFalse);

        // Cancel then confirm removing whole-poem due card.
        await tester.tap(
          find.byKey(const ValueKey('poem-card-menu-ru:winter')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(await study.isStudyingPoem('ru:winter'), isTrue);

        await tester.tap(
          find.byKey(const ValueKey('poem-card-menu-ru:winter')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(await study.isStudyingPoem('ru:winter'), isFalse);
      },
    );
  });

  group('ChunkReviewPage removal', () {
    testWidgets(
      'full-screen removes chunk, stops listening driver, and pops when empty',
      (tester) async {
        final seeded = await _seedAuthorDb();
        addTearDown(seeded.db.close);
        final poetry = PoetryRepository(seeded.db);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final birch = (await poetry.getPoemByKey('ru:birch'))!;
        final winter = (await poetry.getPoemByKey('ru:winter'))!;
        final birchRows = await study.addPoemToStudy(
          poemKey: birch.poemKey,
          poemBody: birch.body,
        );
        final winterRows = await study.addPoemToStudy(
          poemKey: winter.poemKey,
          poemBody: winter.body,
        );
        final items = [
          for (final r in birchRows) _toItem(birch, r),
          _toItem(winter, winterRows.first),
        ];
        final driver = _FakeRecitationDriver();
        bool? popResult;

        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  popResult = await Navigator.of(context).push(
                    ChunkReviewPage.route(
                      chunks: items,
                      initialIndex: 1,
                      recitationDriver: driver,
                      recordingPlayer: _FakeRecordingPlayer(),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        // Cancel removing chunk.
        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove chunk from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(await study.chunksForPoem(birch.poemKey), hasLength(2));

        // Remove middle chunk while driver is listening -> index stays 1.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(driver.isListening, isTrue);
        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove chunk from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(driver.stopCalled, isTrue);
        expect(await study.chunksForPoem(birch.poemKey), hasLength(1));

        // Remove last item (winter) -> index clamps from 1 to 0.
        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove chunk from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(await study.isStudyingPoem(winter.poemKey), isFalse);

        // Remove remaining poem (birch) -> empties queue and pops true.
        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove poem from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(popResult, isTrue);
        expect(await study.isStudyingPoem(birch.poemKey), isFalse);
      },
    );

    testWidgets('embedded remove chunk invokes onCompleted', (tester) async {
      final seeded = await _seedAuthorDb();
      addTearDown(seeded.db.close);
      final poetry = PoetryRepository(seeded.db);
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final study = StudyRepository(studyDb);
      final birch = (await poetry.getPoemByKey('ru:birch'))!;
      final rows = await study.addPoemToStudy(
        poemKey: birch.poemKey,
        poemBody: birch.body,
      );
      var completed = 0;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: ChunkReviewPage(
              chunks: [_toItem(birch, rows.first)],
              embedded: true,
              recitationDriver: _FakeRecitationDriver(),
              recordingPlayer: _FakeRecordingPlayer(),
              onCompleted: () => completed++,
            ),
          ),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetry),
            RepositoryProvider<StudyRepository>.value(value: study),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('chunk-review-overflow-menu')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove chunk from study'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(completed, equals(1));
    });
  });

  group('ReaderView removal in reviewMode', () {
    testWidgets('full-screen reviewMode pops true on remove', (tester) async {
      final seeded = await _seedAuthorDb();
      addTearDown(seeded.db.close);
      final poetry = PoetryRepository(seeded.db);
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final study = StudyRepository(studyDb);
      await study.addPoemToStudy(poemKey: 'ru:winter', poemBody: '');
      bool? popResult;

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                popResult = await Navigator.of(context).push(
                  ReaderPage.route(
                    poemId: seeded.firstPoemId,
                    poemKey: 'ru:winter',
                    language: 'ru',
                    reviewMode: true,
                  ),
                );
              },
              child: const Text('Review'),
            ),
          ),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetry),
            RepositoryProvider<StudyRepository>.value(value: study),
          ],
        ),
      );
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from study'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(popResult, isTrue);
      expect(await study.isStudyingPoem('ru:winter'), isFalse);
    });

    testWidgets(
      'embedded reviewMode shows overflow menu and calls onReviewCompleted',
      (tester) async {
        final seeded = await _seedAuthorDb();
        addTearDown(seeded.db.close);
        final poetry = PoetryRepository(seeded.db);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        await study.addPoemToStudy(poemKey: 'ru:winter', poemBody: '');
        final cubit = ReaderCubit(poetry, study);
        addTearDown(cubit.close);
        await cubit.load(seeded.firstPoemId, poemKey: 'ru:winter');
        var completed = false;

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: BlocProvider.value(
                value: cubit,
                child: ReaderView(
                  reviewMode: true,
                  embedded: true,
                  onReviewCompleted: () => completed = true,
                ),
              ),
            ),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(completed, isTrue);
      },
    );
  });

  group('HomePage inline in-author search', () {
    testWidgets(
      'navigates to AuthorPage and filters by title, altTitles, body line, '
      'and е/ё equivalence',
      (tester) async {
        final seeded = await _seedAuthorDb();
        addTearDown(seeded.db.close);
        final poetry = PoetryRepository(seeded.db);

        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'ru', languages: ['ru']),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Type partial author name -> Authors tab opens automatically.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'пуш',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('search-author-result-Александр Пушкин')),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(const ValueKey('author-search-input')),
            matching: find.text('Search / recite'),
          ),
          findsOneWidget,
        );
        expect(find.text('Зимнее утро'), findsOneWidget);
        expect(find.text('Берёза'), findsOneWidget);

        // Search by е matching ё in title ("Берёза").
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'Береза',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('Берёза'), findsOneWidget);
        expect(find.text('Зимнее утро'), findsNothing);

        // Search by body line ("теплая" matching "Вторая тёплая строка").
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'теплая',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('Берёза'), findsOneWidget);

        // Search by altTitles.
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'Мороз и солнце',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('Зимнее утро'), findsOneWidget);
        expect(find.text('Берёза'), findsNothing);

        // Empty state + clear button.
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'нет такого',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('No matches found'), findsOneWidget);
        await tester.tap(find.byTooltip('Clear search'));
        await tester.pumpAndSettle();
        expect(find.text('Зимнее утро'), findsOneWidget);
      },
    );

    testWidgets(
      'works in Desktop HomePage two-pane layout with embedded AuthorView',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final seeded = await _seedAuthorDb();
        addTearDown(seeded.db.close);
        final poetry = PoetryRepository(seeded.db);

        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'ru', languages: ['ru']),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
            ],
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Пушкин',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('search-author-result-Александр Пушкин')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('author-search-input')),
            matching: find.text('Search / recite'),
          ),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'чудесный',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AuthorView),
            matching: find.text('Зимнее утро'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AuthorView),
            matching: find.text('Берёза'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets('empty poem body renders cleanly inside AuthorPage', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final authorId = await db
          .into(db.authors)
          .insert(AuthorsCompanion.insert(name: 'Anon', poemCount: 1));
      final poemId = await db
          .into(db.poems)
          .insert(
            PoemsCompanion.insert(
              poemKey: 'en:empty',
              title: 'Empty Poem',
              body: '   ',
              authorNames: 'Anon',
              contentHash: '3' * 64,
              language: 'en',
            ),
          );
      await db
          .into(db.poemAuthors)
          .insert(
            PoemAuthorsCompanion.insert(poemId: poemId, authorId: authorId),
          );
      final poetry = PoetryRepository(db, language: 'en');
      await tester.pumpWidget(
        _wrapApp(
          const HomePage(language: 'en', languages: ['en']),
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetry),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'Anon',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('search-author-result-Anon')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Empty Poem'), findsOneWidget);
    });
  });
}
