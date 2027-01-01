import 'dart:async';

import 'package:drift/drift.dart' hide Column, isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/search/widgets/study_poem_group_tile.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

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

  bool listening = false;
  bool stopped = false;

  @override
  bool get isListening => listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async => listening = true;

  @override
  Future<void> stop() async {
    listening = false;
    stopped = true;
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
  Size? size,
}) {
  var home = child;
  if (size != null) {
    home = MediaQuery(
      data: MediaQueryData(size: size),
      child: child,
    );
  }
  final app = MaterialApp(
    theme: MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  );
  if (poetry == null && study == null) return app;
  return MultiRepositoryProvider(
    providers: [
      if (poetry != null)
        RepositoryProvider<PoetryRepository>.value(value: poetry),
      if (study != null)
        RepositoryProvider<StudyRepository>.value(value: study),
    ],
    child: app,
  );
}

Future<
  ({
    AppDatabase db,
    StudyDatabase studyDb,
    PoetryRepository poetry,
    StudyRepository study,
  })
>
_seedFull() async {
  final db = AppDatabase(NativeDatabase.memory());
  final studyDb = StudyDatabase(NativeDatabase.memory());
  await db.batchInsertAuthors([
    {'id': 1, 'name': 'Alice Poet', 'poem_count': 2},
    {'id': 2, 'name': 'Bob Bard', 'poem_count': 1},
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
      'contentHash': '1' * 64,
    },
    {
      'id': 2,
      'title': 'Beta Dusk',
      'author_names': 'Alice Poet, Bob Bard',
      'body': 'Evening verse line',
      'year': '1902',
      'alt_titles': null,
      'poemKey': 'en:beta',
      'language': 'en',
      'contentHash': '2' * 64,
    },
    {
      'id': 3,
      'title': 'Gamma Night',
      'author_names': 'Bob Bard',
      'body': 'Night sky verse',
      'year': '1903',
      'alt_titles': null,
      'poemKey': 'en:gamma',
      'language': 'en',
      'contentHash': '3' * 64,
    },
  ]);
  await db.batchInsertPoemAuthors([
    {'poem_id': 1, 'author_id': 1},
    {'poem_id': 2, 'author_id': 1},
    {'poem_id': 2, 'author_id': 2},
    {'poem_id': 3, 'author_id': 2},
  ]);
  final study = StudyRepository(studyDb);
  final poetry = PoetryRepository(db, language: 'en', userPoemsDb: studyDb);
  return (db: db, studyDb: studyDb, poetry: poetry, study: study);
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  test(
    'PoetryRepository.getAllAuthorItems merges corpus and custom authors',
    () async {
      final s = await _seedFull();
      addTearDown(s.db.close);
      addTearDown(s.studyDb.close);

      // Same author as corpus + brand-new custom author.
      await s.study.createUserPoem(
        title: 'Custom Alice',
        authorNames: 'Alice Poet',
        body: 'Custom line',
        language: 'en',
        addToStudy: false,
      );
      await s.study.createUserPoem(
        title: 'Custom Carol',
        authorNames: 'Carol Writer',
        body: 'Carol line',
        language: 'en',
        addToStudy: false,
      );

      final authors = await s.poetry.getAllAuthorItems(const ['en']);
      final byName = {
        for (final a in authors) a.author.name: a.author.poemCount,
      };
      expect(byName['Alice Poet'], 3);
      expect(byName['Bob Bard'], 1);
      expect(byName['Carol Writer'], 1);
    },
  );

  test('SearchCubit covers loadMore, mistakes, unlearned, paused, remove, '
      'source library, and no-study guards', () async {
    final s = await _seedFull();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // Seed custom poem + mistakes/unlearned/paused items.
    final custom = await s.study.createUserPoem(
      title: 'My Mistake Ode',
      authorNames: 'Alice Poet',
      body: 'Alpha beta\n\nGamma delta',
      language: 'en',
    );
    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    await s.study.addPoemToStudy(poemKey: 'missing:ghost', poemBody: 'ghost');
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(status: Value('mistake')));

    // No-study guard on removeChunk / removePoem.
    final noStudy = SearchCubit(s.poetry, debounce: Duration.zero);
    addTearDown(noStudy.close);
    expect(await noStudy.removeChunk(1), isFalse);
    await noStudy.removePoem('en:alpha');

    final cubit = SearchCubit(
      s.poetry,
      study: s.study,
      debounce: Duration.zero,
    );
    addTearDown(cubit.close);

    // Mistakes queue + pausedCount + sync check.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(status: PoemStatusFilter.mistakes),
      immediate: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final mistakes = cubit.state as SearchLoaded;
    expect(mistakes.pausedCount, 1);
    expect(mistakes.chunks, isNotEmpty);

    // Unlearned queue after flipping status.
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(status: Value('unlearned')));
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(status: PoemStatusFilter.unlearned),
      immediate: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect((cubit.state as SearchLoaded).chunks, isNotEmpty);

    // Source = library excludes custom user poems.
    cubit.load(
      query: 'Ode',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        source: PoemSourceFilter.library,
      ),
      immediate: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      (cubit.state as SearchLoaded).poems.any(
        (p) => p.poemKey == custom.poemKey,
      ),
      isFalse,
    );

    // loadMore increments page size and reloads.
    cubit.loadMore();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(cubit.state, isA<SearchLoaded>());

    // removeChunk and removePoem reload state.
    final firstChunkId = (await s.study.studyChunks(limit: 1)).first.id;
    expect(await cubit.removeChunk(firstChunkId), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await cubit.removePoem(custom.poemKey);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(await s.study.isStudyingPoem(custom.poemKey), isFalse);
  });

  testWidgets('AuthorLinks renders plain text without callback and clickable '
      'multi-author links with callback', (tester) async {
    final tapped = <String>[];
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: Column(
            children: [
              const AuthorLinks(authorNames: 'Alice Poet, Bob Bard'),
              AuthorLinks(
                authorNames: 'Alice Poet, Bob Bard',
                keyPrefix: 'multi-author',
                onAuthorTap: tapped.add,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Alice Poet, Bob Bard'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('multi-author-1')));
    expect(tapped, ['Bob Bard']);
  });

  testWidgets('GitHubFilterBar covers all pickers, empty author search, and '
      'All authors clear', (tester) async {
    var current = const PoemFilterState(
      status: PoemStatusFilter.inStudy,
      source: PoemSourceFilter.library,
      language: 'en',
      sort: PoemSortOrder.yearAsc,
      author: 'Alice Poet',
    );

    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => GitHubFilterBar(
              filters: current,
              defaultFilters: const PoemFilterState(),
              activeLanguages: const ['ru', 'en'],
              studiedCountByAuthor: const {'Alice Poet': 2},
              loadAuthors: () async => const [
                AuthorListItem(
                  author: Author(id: 1, name: 'Alice Poet', poemCount: 2),
                  language: 'en',
                ),
                AuthorListItem(
                  author: Author(id: 2, name: 'Bob Bard', poemCount: 1),
                  language: 'en',
                ),
              ],
              onChanged: (next) => setState(() => current = next),
            ),
          ),
        ),
      ),
    );

    // Language -> All.
    final langChip = find.byKey(const ValueKey('filter-chip-language'));
    await tester.ensureVisible(langChip);
    await tester.tap(langChip);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-lang-all')));
    await tester.pumpAndSettle();
    expect(current.language, isNull);

    // Sort -> studyProgress.
    final sortChip = find.byKey(const ValueKey('filter-chip-sort'));
    await tester.ensureVisible(sortChip);
    await tester.tap(sortChip);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-sort-progress')));
    await tester.pumpAndSettle();
    expect(current.sort, PoemSortOrder.studyProgress);

    // Author picker -> search unmatched -> empty message -> All authors.
    final authorChip = find.byKey(const ValueKey('filter-chip-author'));
    await tester.ensureVisible(authorChip);
    await tester.tap(authorChip);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('author-picker-search')),
      'zzzzzz',
    );
    await tester.pumpAndSettle();
    expect(find.text('No authors found'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('author-picker-all')));
    await tester.pumpAndSettle();
    expect(current.author, isNull);
  });

  testWidgets('PoemListTile & StudyPoemGroupTile cover badges and menus', (
    tester,
  ) async {
    final poem = Poem(
      id: 1,
      title: 'Beta Dusk',
      authorNames: 'Alice Poet',
      body: 'Body',
      year: '1902',
      poemKey: 'user:123',
      language: 'en',
      contentHash: '1' * 64,
      bodyDownloaded: false,
    );
    const mistakeChunk = StudyChunkItem(
      chunkId: 10,
      poemId: 1,
      poemKey: 'user:123',
      poemTitle: 'Beta Dusk',
      authorNames: 'Alice Poet',
      language: 'en',
      poemBody: 'Body',
      chunkIndex: 0,
      startToken: 0,
      endToken: 1,
      startLine: 0,
      endLine: 0,
      excerpt: 'Mistake line',
      status: StudyChunkStatus.mistake,
      wrongWordsCount: 1,
      totalWordsCount: 2,
      lastScore: 0.5,
      mistakes: [],
    );
    const group = StudyPoemGroup(
      poemKey: 'user:123',
      poemId: 1,
      title: 'Beta Dusk',
      authorNames: 'Alice Poet',
      language: 'en',
      chunks: [mistakeChunk],
    );
    var openedPoem = false;
    var removedChunk = false;
    var removedPoem = false;

    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: ListView(
            children: [
              PoemListTile(
                poem: poem,
                inStudy: true,
                showLangBadge: true,
                selected: true,
                onTap: () {},
              ),
              StudyPoemGroupTile(
                group: group,
                statusFilter: PoemStatusFilter.mistakes,
                expanded: true,
                showLangBadge: true,
                onToggleExpanded: () {},
                onChunkTap: (_, _) {},
                onPoemTap: () => openedPoem = true,
                onPracticePoem: () {},
                onRemoveChunk: (_) => removedChunk = true,
                onRemovePoem: () => removedPoem = true,
              ),
              StudyPoemGroupTile(
                group: group,
                statusFilter: PoemStatusFilter.unlearned,
                expanded: false,
                onToggleExpanded: () {},
                onChunkTap: (_, _) {},
                onPoemTap: () {},
                onPracticePoem: () {},
                onRemovePoem: () {},
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('1 · 1 mistake'), findsOneWidget);
    expect(find.text('1 unlearned'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('poem-card-menu-user:123')).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full poem'));
    await tester.pumpAndSettle();
    expect(openedPoem, isTrue);

    await tester.tap(find.byKey(const ValueKey('chunk-card-menu-10')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove chunk from study'));
    await tester.pumpAndSettle();
    expect(removedChunk, isTrue);

    await tester.tap(find.byKey(const ValueKey('chunk-card-menu-10')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove poem from study'));
    await tester.pumpAndSettle();
    expect(removedPoem, isTrue);
  });

  testWidgets('ReaderPage, ChunkReviewPage, and RecitationPage author links '
      'stop listening and open AuthorPage', (tester) async {
    final s = await _seedFull();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // 1) ReaderPage standalone default fallback opens AuthorPage.
    await tester.pumpWidget(
      _wrap(
        const ReaderPage(poemId: 1, poemKey: 'en:alpha', language: 'en'),
        poetry: s.poetry,
        study: s.study,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-author-link')));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorPage), findsOneWidget);

    // 2) ChunkReviewPage author tap stops driver & pushes AuthorPage.
    final chunkRows = await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    final chunkItem = StudyChunkItem(
      chunkId: chunkRows.first.id,
      poemId: 1,
      poemKey: 'en:alpha',
      poemTitle: 'Alpha Dawn',
      authorNames: 'Alice Poet',
      language: 'en',
      poemBody: 'First stanza line\n\nSecond stanza line',
      chunkIndex: 0,
      startToken: 0,
      endToken: 3,
      startLine: 0,
      endLine: 0,
      excerpt: 'First stanza line',
      status: StudyChunkStatus.unlearned,
      wrongWordsCount: 0,
      totalWordsCount: 3,
      lastScore: 0,
      mistakes: const [],
    );
    final driver = _FakeDriver();
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('chunk-review-default'),
        child: _wrap(
          ChunkReviewPage(
            chunks: [chunkItem],
            recitationDriver: driver,
            recordingPlayer: _FakePlayer(),
          ),
          poetry: s.poetry,
          study: s.study,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chunk-voice-search-button')));
    await tester.pumpAndSettle();
    expect(driver.isListening, isTrue);
    await tester.tap(find.byKey(const ValueKey('chunk-author-link')));
    await tester.pumpAndSettle();
    expect(driver.stopped, isTrue);
    expect(find.byType(AuthorPage), findsOneWidget);

    // 2b) ChunkReviewPage with custom onAuthorTap callback.
    String? chunkTapped;
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('chunk-review-cb'),
        child: _wrap(
          ChunkReviewPage(
            chunks: [chunkItem],
            recitationDriver: _FakeDriver(),
            recordingPlayer: _FakePlayer(),
            onAuthorTap: (name) => chunkTapped = name,
          ),
          poetry: s.poetry,
          study: s.study,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chunk-author-link')));
    await tester.pumpAndSettle();
    expect(chunkTapped, 'Alice Poet');

    // 3) RecitationPage target author tap stops driver & pushes AuthorPage.
    final recDriver = _FakeDriver()..listening = true;
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('recitation-default'),
        child: _wrap(
          RecitationPage(
            language: 'en',
            availableLanguages: const ['en'],
            driver: recDriver,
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
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('recitation-target-author-link')),
    );
    await tester.pumpAndSettle();
    expect(recDriver.stopped, isTrue);
    expect(find.byType(AuthorPage), findsOneWidget);

    // 3b) RecitationPage with custom onAuthorTap callback.
    String? recTapped;
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('recitation-cb'),
        child: _wrap(
          RecitationPage(
            language: 'en',
            availableLanguages: const ['en'],
            driver: _FakeDriver(),
            player: _FakePlayer(),
            autoStart: false,
            onAuthorTap: (name) => recTapped = name,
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
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('recitation-target-author-link')),
    );
    await tester.pumpAndSettle();
    expect(recTapped, 'Alice Poet');
  });

  testWidgets('StudyPage standalone author link opens AuthorPage and group '
      'toggles', (tester) async {
    final s = await _seedFull();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);
    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    await tester.pumpWidget(
      _wrap(
        const StudyPage(activeLanguages: ['en']),
        poetry: s.poetry,
        study: s.study,
      ),
    );
    await tester.pumpAndSettle();

    // Collapse then expand group.
    await tester.tap(find.byKey(const ValueKey('study-group-en:alpha')));
    await tester.pumpAndSettle();
    expect(find.text('First stanza line'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('study-group-en:alpha')));
    await tester.pumpAndSettle();
    expect(find.text('First stanza line'), findsOneWidget);

    // Tap author link on group header -> pushes AuthorPage.
    await tester.tap(find.byKey(const ValueKey('group-author-link-en:alpha')));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorPage), findsOneWidget);
  });

  testWidgets('AuthorView handles didUpdateWidget, removeChunk/Poem, '
      'co-author nav, and empty chunk queue', (tester) async {
    final s = await _seedFull();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);
    final chunks = await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    var authorName = 'Alice Poet';
    late StateSetter outerSetState;
    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) {
            outerSetState = setState;
            return Scaffold(
              body: AuthorView(
                authorName: authorName,
                activeLanguages: const ['en'],
              ),
            );
          },
        ),
        poetry: s.poetry,
        study: s.study,
      ),
    );
    await tester.pumpAndSettle();

    // Open Beta Dusk (co-authored with Bob Bard) and tap Bob Bard -> pushes
    // AuthorPage for Bob Bard; tapping Alice Poet pops back.
    await tester.tap(find.text('Beta Dusk'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-author-link-1')));
    await tester.pumpAndSettle();
    expect(find.text('Bob Bard'), findsAtLeastNWidgets(1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-author-link')));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorView), findsOneWidget);

    // Filter to Mistakes (empty chunk queue) and tap Reset button.
    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('picker-option-status-mistakes')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset').last);
    await tester.pumpAndSettle();

    // Filter to Due, remove one chunk, then remove poem.
    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-status-due')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('chunk-card-menu-${chunks.first.id}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove chunk from study'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Chunk removed from study'), findsOneWidget);
    ScaffoldMessenger.of(
      tester.element(find.byType(AuthorView)),
    ).clearSnackBars();
    await tester.pumpAndSettle();

    // Toggle group collapse/expand and open Full poem from group menu.
    await tester.tap(find.byKey(const ValueKey('study-group-en:alpha')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('study-group-en:alpha')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('poem-card-menu-en:alpha')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full poem'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('poem-card-menu-en:alpha')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from study'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Removed from study'), findsOneWidget);

    // Update authorName to trigger didUpdateWidget.
    outerSetState(() => authorName = 'Bob Bard');
    await tester.pumpAndSettle();
    expect(find.text('Gamma Night'), findsOneWidget);
  });

  testWidgets('HomePage covers loadMore, removeChunk/Poem, paused banner, and '
      'desktop RecitationPage author callback', (tester) async {
    final s = await _seedFull();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // Insert 35 poems so hasMorePoems triggers Load more.
    await s.db.batchInsertPoems([
      for (var i = 10; i < 45; i++)
        {
          'id': i,
          'title': 'Bulk Poem $i',
          'author_names': 'Bob Bard',
          'body': 'Line $i',
          'year': '19$i',
          'alt_titles': null,
          'poemKey': 'en:bulk:$i',
          'language': 'en',
          'contentHash': i.toString().padLeft(64, '0'),
        },
    ]);
    await s.study.addPoemToStudy(poemKey: 'missing:paused', poemBody: 'ghost');
    final alphaChunks = await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    await tester.pumpWidget(
      _wrap(
        const HomePage(language: 'en', languages: ['en']),
        poetry: s.poetry,
        study: s.study,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('paused'), findsOneWidget);

    // Remove chunk & poem on HomePage.
    await tester.tap(
      find.byKey(ValueKey('chunk-card-menu-${alphaChunks.first.id}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove chunk from study'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Chunk removed from study'), findsOneWidget);
    ScaffoldMessenger.of(
      tester.element(find.byType(HomePage)),
    ).clearSnackBars();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('poem-card-menu-en:alpha')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from study'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Removed from study'), findsOneWidget);
    ScaffoldMessenger.of(
      tester.element(find.byType(HomePage)),
    ).clearSnackBars();
    await tester.pumpAndSettle();

    // Switch to All -> scroll to bottom to trigger AutoLoadMoreTrigger.
    await tester.tap(find.byKey(const ValueKey('home-empty-show-all')));
    await tester.pumpAndSettle();
    final listScrollable = find
        .ancestor(
          of: find.byType(PoemListTile).first,
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(listScrollable).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byType(AutoLoadMoreTrigger), findsNothing);
  });
}
