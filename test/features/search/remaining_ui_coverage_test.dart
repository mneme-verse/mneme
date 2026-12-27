import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide Column, isNotNull, isNull;
import 'package:drift/native.dart';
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
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _DelayedShardLoader implements CorpusShardLoader {
  _DelayedShardLoader(this.completer, this.payload);

  final Completer<void> completer;
  final ShardPayload payload;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async {
    await completer.future;
    return payload;
  }
}

class _FailingSearchPoetryRepository extends PoetryRepository {
  _FailingSearchPoetryRepository(super.db) : super(language: 'en');

  @override
  Future<List<Poem>> searchPoems(
    String query,
    List<String> languages, {
    int limit = 20,
    int offset = 0,
    bool customOnly = false,
  }) async {
    throw StateError('boom search error');
  }

  @override
  Future<List<Poem>> searchPoemsByAuthor(
    String authorName,
    String query,
    List<String> activeLanguages, {
    int limit = 30,
  }) async {
    throw StateError('boom search error');
  }

  @override
  Future<({int downloaded, int total})> authorDownloadStats(
    String authorName, {
    String? language,
  }) async => (downloaded: 0, total: 0);

  @override
  Future<List<Poem>> getPoemsByAuthor(
    String authorName, {
    String? language,
  }) async {
    throw StateError('boom search error');
  }

  @override
  Future<List<PoemSortEntry>> getPoemSortEntries(
    List<String> activeLanguages, {
    bool includeLibrary = true,
    bool includeUser = true,
  }) async {
    throw StateError('boom search error');
  }

  @override
  Future<({List<String> keys, bool hasMore})> getDefaultBrowseKeys(
    List<String> activeLanguages, {
    required int limit,
    bool includeLibrary = true,
    bool includeUser = true,
    Set<String> excludeKeys = const <String>{},
  }) async {
    throw StateError('boom search error');
  }
}

Widget _wrap(
  Widget child, {
  PoetryRepository? poetry,
  StudyRepository? study,
  ResourceRepository? resources,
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
  })
>
_seedBase({CorpusShardLoader? shardLoader}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final studyDb = StudyDatabase(NativeDatabase.memory());
  final study = StudyRepository(studyDb);
  final poetry = PoetryRepository(
    db,
    language: 'en',
    userPoemsDb: studyDb,
    shardLoader: shardLoader,
  );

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
  return (db: db, studyDb: studyDb, study: study, poetry: poetry);
}

Future<SearchLoaded> _waitLoaded(SearchCubit cubit) async {
  await Future<void>.delayed(const Duration(milliseconds: 50));
  return cubit.state as SearchLoaded;
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  testWidgets('GitHubFilterBar covers unlearned label, close button, and '
      'sorting multiple studied authors', (tester) async {
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: GitHubFilterBar(
            filters: const PoemFilterState(status: PoemStatusFilter.unlearned),
            defaultFilters: const PoemFilterState(),
            activeLanguages: const ['en'],
            studiedCountByAuthor: const {'Alice Poet': 1, 'Bob Bard': 3},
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
            onChanged: (_) {},
          ),
        ),
      ),
    );
    expect(find.textContaining('Unlearned'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('filter-chip-author')));
    await tester.pumpAndSettle();
    // Bob Bard (3 studied) appears before Alice Poet (1 studied).
    final bobY = tester.getTopLeft(find.text('Bob Bard')).dy;
    final aliceY = tester.getTopLeft(find.text('Alice Poet')).dy;
    expect(bobY, lessThan(aliceY));

    // Close via Icons.close button.
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('author-picker-search')), findsNothing);
  });

  test('SearchCubit covers syncedAny, chunk mismatches, empty library query, '
      'and author-filtered author search', () async {
    final s = await _seedBase();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // Insert study poem with a different stale body so syncPoemChunks returns
    // true.
    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'Old stale body text',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    final cubit = SearchCubit(
      s.poetry,
      study: s.study,
      debounce: Duration.zero,
    );
    addTearDown(cubit.close);

    // Triggers syncedAny == true and re-fetches due chunks.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(),
      immediate: true,
    );
    final dueState = await _waitLoaded(cubit);
    expect(dueState.chunks, isNotEmpty);
    expect(dueState.chunks.first.excerpt, contains('First stanza line'));

    // Author mismatch + query mismatch inside chunk loop.
    cubit.load(
      query: 'nonexistentzz',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(author: 'Bob Bard'),
      immediate: true,
    );
    expect((await _waitLoaded(cubit)).chunks, isEmpty);

    // Source library with empty query hits fetchLimit * 2.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        source: PoemSourceFilter.library,
      ),
      immediate: true,
    );
    expect((await _waitLoaded(cubit)).poems, isNotEmpty);

    // Author filter + matching author query hits normalizedAuthor check.
    cubit.load(
      query: 'Alice',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        author: 'Alice Poet',
      ),
      immediate: true,
    );
    final aliceState = await _waitLoaded(cubit);
    expect(aliceState.authors.map((a) => a.author.name), ['Alice Poet']);
  });

  test('resolveStudySelection preserves active StudyChunkSelection', () {
    const c1 = StudyChunkItem(
      chunkId: 1,
      poemId: 1,
      poemKey: 'en:alpha',
      poemTitle: 'Alpha',
      authorNames: 'Alice Poet',
      language: 'en',
      poemBody: 'Line',
      chunkIndex: 0,
      startToken: 0,
      endToken: 1,
      startLine: 0,
      endLine: 0,
      excerpt: 'Line',
      status: StudyChunkStatus.unlearned,
      wrongWordsCount: 0,
      totalWordsCount: 1,
      lastScore: 1,
      mistakes: [],
    );
    const c2 = StudyChunkItem(
      chunkId: 2,
      poemId: 1,
      poemKey: 'en:alpha',
      poemTitle: 'Alpha',
      authorNames: 'Alice Poet',
      language: 'en',
      poemBody: 'Line 2',
      chunkIndex: 1,
      startToken: 1,
      endToken: 2,
      startLine: 1,
      endLine: 1,
      excerpt: 'Line 2',
      status: StudyChunkStatus.unlearned,
      wrongWordsCount: 0,
      totalWordsCount: 1,
      lastScore: 1,
      mistakes: [],
    );
    const state = StudyLoaded([], dueChunks: [c1, c2]);
    final resolved = resolveStudySelection(
      state,
      const StudyChunkSelection(chunks: [c2], index: 0),
    );
    expect(resolved, isA<StudyChunkSelection>());
    expect((resolved! as StudyChunkSelection).index, 1);
  });

  testWidgets('StudyView covers empty actions, desktopMasterOnly callbacks, '
      'onPracticePoem, and onAuthorTap', (tester) async {
    final s = await _seedBase();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // 1) Empty StudyView with onImport and onOpenMyWorks.
    var importTapped = false;
    var myWorksTapped = false;
    final emptyCubit = StudyCubit(
      s.study,
      s.poetry,
      activeLanguages: const ['en'],
    );
    addTearDown(emptyCubit.close);
    await emptyCubit.load();
    await tester.pumpWidget(
      _wrap(
        BlocProvider<StudyCubit>.value(
          value: emptyCubit,
          child: StudyView(
            onImport: () => importTapped = true,
            onOpenMyWorks: () => myWorksTapped = true,
          ),
        ),
        poetry: s.poetry,
        study: s.study,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('study-empty-import-button')));
    await tester.pump();
    expect(importTapped, isTrue);

    // 2) Populate due chunks for desktopMasterOnly.
    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));
    final loadedCubit = StudyCubit(
      s.study,
      s.poetry,
      activeLanguages: const ['en'],
    );
    addTearDown(loadedCubit.close);
    await loadedCubit.load();

    StudySelection? selected;
    String? authorTapped;
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('study-desktop-master'),
        child: _wrap(
          BlocProvider<StudyCubit>.value(
            value: loadedCubit,
            child: StudyView(
              desktopMasterOnly: true,
              onSelectionChanged: (sel) => selected = sel,
              onOpenMyWorks: () => myWorksTapped = true,
              onAuthorTap: (a) => authorTapped = a,
            ),
          ),
          poetry: s.poetry,
          study: s.study,
          size: const Size(1200, 800),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('study-filter-my')));
    await tester.pump();
    expect(myWorksTapped, isTrue);

    await tester.tap(find.byKey(const ValueKey('group-author-link-en:alpha')));
    await tester.pump();
    expect(authorTapped, 'Alice Poet');

    // Tap child chunk -> triggers desktopMasterOnly onSelectionChanged.
    await tester.tap(find.text('First stanza line'));
    await tester.pump();
    expect(selected, isA<StudyChunkSelection>());

    // Switch tab -> clears selection via desktopMasterOnly.
    selected = const StudyChunkSelection(chunks: [], index: 0);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('study-tab-selector')),
        matching: find.textContaining('Mistakes'),
      ),
    );
    await tester.pumpAndSettle();
    expect(selected, isNull);

    // 3) Non-desktopMasterOnly on tablet size (1000px) covers internal
    //    setState.
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('study-tablet'),
        child: _wrap(
          BlocProvider<StudyCubit>.value(
            value: loadedCubit,
            child: StudyView(onAuthorTap: (a) => authorTapped = a),
          ),
          poetry: s.poetry,
          study: s.study,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('study-tab-selector')),
        matching: find.textContaining('Due'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('First stanza line').first);
    await tester.pumpAndSettle();
    expect(find.byType(StudyDetailPane), findsOneWidget);

    // 4) Narrow screen onPracticePoem opens ChunkReviewPage, and tapping author
    //    inside pops and calls onAuthorTap.
    authorTapped = null;
    await tester.binding.setSurfaceSize(const Size(420, 800));
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('study-narrow'),
        child: _wrap(
          BlocProvider<StudyCubit>.value(
            value: loadedCubit,
            child: StudyView(onAuthorTap: (a) => authorTapped = a),
          ),
          poetry: s.poetry,
          study: s.study,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-practice-en:alpha')));
    await tester.pumpAndSettle();
    expect(find.byType(ChunkReviewPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chunk-author-link')));
    await tester.pumpAndSettle();
    expect(authorTapped, 'Alice Poet');
  });

  testWidgets('AuthorView covers downloading progress, SearchError, loadMore, '
      'onSelectChunks, and ReaderPage callbacks', (tester) async {
    final completer = Completer<void>();
    final s = await _seedBase(
      shardLoader: _DelayedShardLoader(
        completer,
        const ShardPayload(
          poemBodies: [(poemKey: 'en:missing', body: 'Downloaded body text')],
          passages: [],
        ),
      ),
    );
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // Insert missing shard poem + 35 poems for Alice Poet for loadMore.
    await s.db.batchInsertPoems([
      {
        'id': 4,
        'title': 'Missing Body Poem',
        'author_names': 'Alice Poet',
        'body': '',
        'year': '1920',
        'alt_titles': null,
        'poemKey': 'en:missing',
        'language': 'en',
        'contentHash': 'd' * 64,
        'shard_id': 's1',
        'body_downloaded': 0,
      },
      for (var i = 10; i < 45; i++)
        {
          'id': i,
          'title': 'Alice Extra $i',
          'author_names': 'Alice Poet',
          'body': 'Verse $i',
          'year': '19$i',
          'alt_titles': null,
          'poemKey': 'en:alice:$i',
          'language': 'en',
          'contentHash': i.toString().padLeft(64, '0'),
        },
    ]);
    await s.db.batchInsertPoemAuthors([
      {'poem_id': 4, 'author_id': 1},
      for (var i = 10; i < 45; i++) {'poem_id': i, 'author_id': 1},
    ]);
    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    var studyChangedCount = 0;
    List<StudyChunkItem>? pickedChunks;
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: AuthorView(
            authorName: 'Alice Poet',
            activeLanguages: const ['en'],
            onStudyChanged: () => studyChangedCount++,
            onSelectChunks: (chunks, _) => pickedChunks = chunks,
          ),
        ),
        poetry: s.poetry,
        study: s.study,
      ),
    );
    await tester.pump();
    await tester.pump();

    // Auto-download starts automatically on open and shows progress while
    // pending.
    expect(find.textContaining('Downloading 0/'), findsOneWidget);
    completer.complete();
    await tester.pumpAndSettle();

    // Scroll to bottom to trigger automatic pagination.
    final authorScrollable = find
        .ancestor(
          of: find.byType(PoemListTile).first,
          matching: find.byType(Scrollable),
        )
        .first;
    final authorPosition = tester
        .state<ScrollableState>(authorScrollable)
        .position;
    authorPosition.jumpTo(authorPosition.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byType(AutoLoadMoreTrigger), findsNothing);

    // Switch to Due, tap chunk -> hits external onSelectChunks.
    final statusChip = find.byKey(const ValueKey('filter-chip-status'));
    await tester.tap(statusChip);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-status-due')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('First stanza line'));
    await tester.pump();
    expect(pickedChunks, isNotNull);

    // Open a poem from AuthorView (without onSelectChunks/onSelectPoem) to
    // trigger ReaderPage onStudyChanged / onPoemDeleted.
    final customPoem = await s.study.createUserPoem(
      title: 'My Custom Alice',
      authorNames: 'Alice Poet',
      body: 'Custom line one',
      language: 'en',
    );
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('author-reader-callbacks'),
        child: _wrap(
          Scaffold(
            body: AuthorView(
              authorName: 'Alice Poet',
              activeLanguages: const ['en'],
              onStudyChanged: () => studyChangedCount++,
            ),
          ),
          poetry: s.poetry,
          study: s.study,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.text(customPoem.title);
    await tester.scrollUntilVisible(
      tile,
      400,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(tile);
    await tester.pumpAndSettle();
    // Remove from study inside ReaderPage -> onStudyChanged.
    await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-menu-remove-study')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(studyChangedCount, greaterThan(0));
    // Delete custom poem inside ReaderPage -> onPoemDeleted.
    await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-menu-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-confirm-delete')));
    await tester.pumpAndSettle();

    // Error state rendering in AuthorView.
    final failingPoetry = _FailingSearchPoetryRepository(s.db);
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('author-error'),
        child: _wrap(
          const Scaffold(
            body: AuthorView(
              authorName: 'Alice Poet',
              activeLanguages: ['en'],
            ),
          ),
          poetry: failingPoetry,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('boom search error'), findsOneWidget);
  });

  testWidgets('HomePage covers clearQuery, desktop callbacks, empty tabs, '
      'study-practice-all, load-more in search, and empty import button', (
    tester,
  ) async {
    final s = await _seedBase();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // Insert extra poems so search/Poems tab shows home-load-more.
    await s.db.batchInsertPoems([
      for (var i = 10; i < 45; i++)
        {
          'id': i,
          'title': 'Bulk Verse $i',
          'author_names': 'Bob Bard',
          'body': 'Bulk line $i',
          'year': '19$i',
          'alt_titles': null,
          'poemKey': 'en:bulk:$i',
          'language': 'en',
          'contentHash': i.toString().padLeft(64, '0'),
        },
    ]);
    await s.db.batchInsertPoemAuthors([
      for (var i = 10; i < 45; i++) {'poem_id': i, 'author_id': 2},
    ]);

    // 1) Empty corpus-free HomePage -> tap study-empty-import-button.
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
        key: const ValueKey('home-empty-import'),
        child: _wrap(
          const HomePage(language: 'en', languages: ['en']),
          poetry: emptyPoetry,
          study: emptyStudy,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('study-empty-import-button')));
    await tester.pumpAndSettle();
    expect(find.byType(ImportPoemPage), findsOneWidget);

    // 2) Desktop HomePage (1200x800) with studied poem.
    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'First stanza line\n\nSecond stanza line',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final resources = _MockResourceRepository();
    when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));
    when(() => resources.isModelPresent(any())).thenReturn(true);
    when(() => resources.isLanguageInstalled(any())).thenReturn(true);
    when(
      () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
    ).thenReturn(false);

    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('home-desktop-full'),
        child: _wrap(
          const HomePage(language: 'en', languages: ['en']),
          poetry: s.poetry,
          study: s.study,
          resources: resources,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tap child chunk -> selects chunk in right pane.
    await tester.tap(find.text('First stanza line').first);
    await tester.pumpAndSettle();
    expect(find.byType(ChunkReviewPage), findsOneWidget);

    // Tap group menu -> Full poem -> opens ReaderView in right pane.
    await tester.tap(find.byKey(const ValueKey('poem-card-menu-en:alpha')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full poem'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderView), findsOneWidget);

    // Tap Practice all -> opens chunk in right pane.
    await tester.tap(find.byKey(const ValueKey('study-practice-all')));
    await tester.pumpAndSettle();
    expect(find.byType(ChunkReviewPage), findsOneWidget);

    // Tap author in group header -> opens embedded AuthorView in left pane.
    await tester.tap(find.byKey(const ValueKey('group-author-link-en:alpha')));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorView), findsOneWidget);

    // Tap Beta Dusk inside AuthorView -> onSelectPoem sets right ReaderView.
    await tester.tap(find.text('Beta Dusk'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderView), findsOneWidget);

    // Back from AuthorView.
    await tester.tap(find.byKey(const ValueKey('author-back-button')));
    await tester.pumpAndSettle();

    // Open desktop voice search dock and cancel.
    await tester.tap(find.byKey(const ValueKey('home-voice-search-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
    await tester.pumpAndSettle();

    // Search unmatched query -> empty Passages & Authors tabs -> clearQuery.
    await tester.enterText(
      find.byKey(const ValueKey('home-search-input')),
      'zzzznonexistent',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('search-tab-authors')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('search-tab-passages')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-search-clear')));
    await tester.pumpAndSettle();

    // Search "Bulk" with Status = All -> tap Poems tab -> author link &
    // home-load-more.
    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-option-status-all')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('home-search-input')),
      'Bulk',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('search-tab-poems')));
    await tester.pumpAndSettle();
    final firstTileAuthor = find
        .descendant(
          of: find.byType(PoemListTile).first,
          matching: find.text('Bob Bard'),
        )
        .first;
    await tester.tap(firstTileAuthor);
    await tester.pumpAndSettle();
    expect(find.byType(AuthorView), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('author-back-button')));
    await tester.pumpAndSettle();

    final searchScrollable = find
        .ancestor(
          of: find.byType(PoemListTile).first,
          matching: find.byType(Scrollable),
        )
        .first;
    final searchPosition = tester
        .state<ScrollableState>(searchScrollable)
        .position;
    searchPosition.jumpTo(searchPosition.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byType(AutoLoadMoreTrigger), findsNothing);

    // Tap a poem row on desktop -> updates right ReaderView.
    await tester.tap(find.byKey(const ValueKey('home-search-clear')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PoemListTile).at(1));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderView), findsOneWidget);
  });
}
