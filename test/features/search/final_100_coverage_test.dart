import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockStudyCubit extends Mock implements StudyCubit {}

class _FakeDriver implements RecitationDriver {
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
  String get modelPath => '/tmp/model';

  @override
  String? get vadModelPath => null;

  @override
  String? get language => 'en';

  @override
  RecordedAudio? get lastRecording => null;

  bool _listening = false;

  @override
  bool get isListening => _listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async {
    _listening = true;
  }

  @override
  Future<void> stop() async {
    _listening = false;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> dispose() async {}
}

class _FakePlayer implements RecordingPlayer {
  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());

  @override
  ValueListenable<RecordingPlaybackState> get state => _state;

  @override
  Future<void> clear() async {}

  @override
  Future<void> dispose() async => _state.dispose();

  @override
  Future<void> load(RecordedAudio recording) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> seek(Duration position) async {}
}

Widget _wrap(
  Widget child, {
  PoetryRepository? poetry,
  StudyRepository? study,
  ResourceRepository? resources,
}) {
  final app = MaterialApp(
    theme: MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
  if (poetry == null && study == null && resources == null) return app;
  return MultiRepositoryProvider(
    providers: [
      if (poetry != null)
        RepositoryProvider<PoetryRepository>.value(value: poetry),
      if (study != null)
        RepositoryProvider<StudyRepository>.value(value: study),
      if (resources != null)
        RepositoryProvider<ResourceRepository>.value(value: resources),
    ],
    child: app,
  );
}

Future<
  ({
    AppDatabase db,
    StudyDatabase studyDb,
    StudyRepository study,
    PoetryRepository poetry,
    ResourceRepository resources,
  })
>
_seed() async {
  final db = AppDatabase(NativeDatabase.memory());
  final studyDb = StudyDatabase(NativeDatabase.memory());
  final study = StudyRepository(studyDb);
  final poetry = PoetryRepository(db, language: 'en', userPoemsDb: studyDb);
  final resources = _MockResourceRepository();
  when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));
  when(() => resources.isModelPresent(any())).thenReturn(true);
  when(() => resources.isLanguageInstalled(any())).thenReturn(true);
  when(
    () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
  ).thenReturn(false);

  await db.batchInsertAuthors([
    {'id': 1, 'name': 'Alice Poet', 'poem_count': 2},
    {'id': 2, 'name': 'Bob Bard', 'poem_count': 2},
  ]);
  await db.batchInsertPoems([
    {
      'id': 1,
      'title': 'Alpha Dawn',
      'author_names': 'Alice Poet',
      'body': 'First stanza line\n\nSecond stanza line',
      'year': '1901',
      'alt_titles': null,
      'poemKey': 'en:alpha',
      'language': 'en',
      'contentHash': 'a' * 64,
    },
    {
      'id': 2,
      'title': 'Beta Dusk',
      'author_names': 'Alice Poet, Bob Bard',
      'body': 'Shared verse line',
      'year': '1905',
      'alt_titles': null,
      'poemKey': 'en:beta',
      'language': 'en',
      'contentHash': 'b' * 64,
    },
    {
      'id': 3,
      'title': 'Gamma Night',
      'author_names': 'Bob Bard',
      'body': 'Quiet stars above',
      'year': '1910',
      'alt_titles': null,
      'poemKey': 'en:gamma',
      'language': 'en',
      'contentHash': 'c' * 64,
    },
  ]);
  await db.batchInsertPoemAuthors([
    {'poem_id': 1, 'author_id': 1},
    {'poem_id': 2, 'author_id': 1},
    {'poem_id': 2, 'author_id': 2},
    {'poem_id': 3, 'author_id': 2},
  ]);
  return (
    db: db,
    studyDb: studyDb,
    study: study,
    poetry: poetry,
    resources: resources,
  );
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  testWidgets('RecitationPage falls back to activeLanguage when '
      'availableLanguages is empty', (tester) async {
    final s = await _seed();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    await tester.pumpWidget(
      _wrap(
        RecitationPage(
          language: 'en',
          availableLanguages: const [],
          driver: _FakeDriver(),
          player: _FakePlayer(),
          autoStart: false,
          target: const RecitationTarget(
            poemId: 1,
            poemKey: 'en:alpha',
            poemTitle: 'Alpha Dawn',
            poemAuthorNames: 'Alice Poet',
            poemBody: 'First stanza line',
          ),
        ),
        poetry: s.poetry,
        study: s.study,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('recitation-target-author-link')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AuthorPage), findsOneWidget);
  });

  testWidgets('StudyView covers desktopMasterOnly whole-poem selection and '
      'reader onAuthorTap pop callback', (tester) async {
    final s = await _seed();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    final cubit = _MockStudyCubit();
    const whole = (
      poemId: 1,
      title: 'Alpha Dawn',
      authorNames: 'Alice Poet',
      poemKey: 'en:alpha',
      language: 'en',
    );
    const loaded = StudyLoaded([whole]);
    when(() => cubit.state).thenReturn(loaded);
    when(() => cubit.stream).thenAnswer((_) => const Stream.empty());
    when(cubit.close).thenAnswer((_) async {});
    when(cubit.load).thenAnswer((_) async {});

    // 1) Desktop master-only whole-poem selection.
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    StudySelection? picked;
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('study-whole-desktop'),
        child: _wrap(
          BlocProvider<StudyCubit>.value(
            value: cubit,
            child: StudyView(
              desktopMasterOnly: true,
              onSelectionChanged: (sel) => picked = sel,
            ),
          ),
          poetry: s.poetry,
          study: s.study,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alpha Dawn'));
    await tester.pump();
    expect(picked, isA<StudyPoemSelection>());

    // 2) Narrow screen whole-poem tap opens ReaderPage; tapping author pops
    //    and invokes onAuthorTap.
    await tester.binding.setSurfaceSize(const Size(420, 800));
    String? authorTapped;
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('study-whole-narrow'),
        child: _wrap(
          BlocProvider<StudyCubit>.value(
            value: cubit,
            child: StudyView(onAuthorTap: (a) => authorTapped = a),
          ),
          poetry: s.poetry,
          study: s.study,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alpha Dawn'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reader-author-link')));
    await tester.pumpAndSettle();
    expect(authorTapped, 'Alice Poet');
  });

  testWidgets('AuthorView covers onPoemChanged and chunk review updated=true '
      'refresh', (tester) async {
    final s = await _seed();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    final custom = await s.study.createUserPoem(
      title: 'Editable Verse',
      authorNames: 'Alice Poet',
      body: 'Single line verse',
      language: 'en',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    var changed = 0;
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: AuthorView(
            authorName: 'Alice Poet',
            activeLanguages: const ['en'],
            onStudyChanged: () => changed++,
          ),
        ),
        poetry: s.poetry,
        study: s.study,
      ),
    );
    await tester.pumpAndSettle();

    // 1) Open custom poem -> Edit -> Save -> triggers onPoemChanged.
    await tester.tap(find.text(custom.title));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-menu-edit')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('import-title-field')),
      'Edited Verse',
    );
    await tester.tap(find.byKey(const ValueKey('import-save-button')));
    await tester.pumpAndSettle();
    expect(changed, greaterThan(0));
    await tester.pageBack();
    await tester.pumpAndSettle();

    // 2) Switch to Due -> open ChunkReviewPage -> remove last chunk -> pops
    //    with true -> hits updated == true branch.
    final beforeCount = changed;
    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-status-due')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Single line verse'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chunk-review-overflow-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove chunk from study'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(changed, greaterThan(beforeCount));
  });

  testWidgets('HomePage covers remaining mobile and desktop callbacks', (
    tester,
  ) async {
    final s = await _seed();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // 1) Corpus-free HomePage with Status=All & empty query -> empty import.
    final emptyDb = AppDatabase(NativeDatabase.memory());
    final emptyStudyDb = StudyDatabase(NativeDatabase.memory());
    addTearDown(emptyDb.close);
    addTearDown(emptyStudyDb.close);
    final emptyStudy = StudyRepository(emptyStudyDb);
    final emptyPoetry = PoetryRepository(
      emptyDb,
      language: 'en',
      userPoemsDb: emptyStudyDb,
    );
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('home-empty-all'),
        child: _wrap(
          const HomePage(language: 'en', languages: ['en']),
          poetry: emptyPoetry,
          study: emptyStudy,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-status-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('study-empty-import-button')));
    await tester.pumpAndSettle();
    expect(find.byType(ImportPoemPage), findsOneWidget);

    // 2) Mobile HomePage: _openPoemByKey, _openChunks, group-practice,
    //    chunk-author-link.
    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('home-mobile-remaining'),
        child: _wrap(
          const HomePage(language: 'en', languages: ['en']),
          poetry: s.poetry,
          study: s.study,
          resources: s.resources,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Full poem menu -> _openPoemByKey(isDesktop: false).
    await tester.tap(find.byKey(const ValueKey('poem-card-menu-en:alpha')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full poem'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Practice poem button -> _openChunks(isDesktop: false) -> author link.
    await tester.tap(find.byKey(const ValueKey('group-practice-en:alpha')));
    await tester.pumpAndSettle();
    expect(find.byType(ChunkReviewPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chunk-author-link')));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    // 3) Desktop HomePage: right ChunkReviewPage author tap, co-author push,
    //    AuthorView onSelectChunks, RecitationPage onAuthorTap, and
    //    PoemListTile onAuthorTap.
    await s.db.batchInsertPoems([
      {
        'id': 99,
        'title': 'Long Voice Poem',
        'author_names': 'Bob Bard',
        'body': 'One two three four five six seven eight nine',
        'year': '1900',
        'alt_titles': null,
        'poemKey': 'en:long-voice',
        'language': 'en',
        'contentHash': '99'.padLeft(64, '0'),
      },
    ]);
    await s.db.customStatement(
      'INSERT INTO poem_passages (id, poem_id, start_token, end_token, '
      'search_text) VALUES (99, 99, 0, 9, ?)',
      ['one two three four five six seven eight nine'],
    );
    await s.db.customStatement(
      'INSERT INTO passages_fts (rowid, search_text) VALUES (99, ?)',
      ['one two three four five six seven eight nine'],
    );
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    _FakeDriver? voiceDriver;
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('home-desktop-remaining'),
        child: _wrap(
          HomePage(
            language: 'en',
            languages: const ['en'],
            voiceDriverFactory: ({required language, modelId}) {
              voiceDriver = _FakeDriver();
              return voiceDriver!;
            },
          ),
          poetry: s.poetry,
          study: s.study,
          resources: s.resources,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Open chunk in right pane, tap author link in ChunkReviewPage (1126).
    await tester.tap(find.text('First stanza line').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chunk-author-link')));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorView), findsOneWidget);

    // Inside Alice Poet's AuthorView, tap Beta Dusk, then tap Bob Bard in
    // right ReaderView to push second author onto _desktopAuthorStack (262).
    await tester.tap(find.text('Beta Dusk'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-author-link-1')));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorView), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('author-back-button')));
    await tester.pumpAndSettle();

    // Inside Alice Poet's AuthorView, filter Status=Due & tap chunk (563-567).
    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-status-due')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('First stanza line'));
    await tester.pumpAndSettle();
    expect(find.byType(ChunkReviewPage), findsOneWidget);

    // Back to Home -> voice search escalates to RecitationPage -> onAuthorTap.
    await tester.tap(find.byKey(const ValueKey('author-back-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-voice-search-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await voiceDriver!.onTranscript(
      'One two three four five six seven eight',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final rec = tester.widget<RecitationPage>(find.byType(RecitationPage));
    rec.onAuthorTap!('Bob Bard');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorView), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('author-back-button')));
    await tester.pumpAndSettle();

    // Switch Status=All -> tap author link on PoemListTile (962).
    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-status-all')));
    await tester.pumpAndSettle();
    final tileAuthor = find
        .descendant(
          of: find.byType(PoemListTile).first,
          matching: find.textContaining(RegExp('Alice Poet|Bob Bard')),
        )
        .first;
    await tester.tap(tileAuthor);
    await tester.pumpAndSettle();
    expect(find.byType(AuthorView), findsOneWidget);
  });
}
