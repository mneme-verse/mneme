import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

class _DelayedPoetryRepository extends PoetryRepository {
  _DelayedPoetryRepository(super.db, {super.userPoemsDb})
    : super(language: 'en');

  Completer<void>? nextGate;

  @override
  Future<List<Poem>> searchPoems(
    String query,
    List<String> languages, {
    int limit = 20,
    int offset = 0,
    bool customOnly = false,
  }) async {
    final gate = nextGate;
    if (gate != null) {
      await gate.future;
    }
    return super.searchPoems(
      query,
      languages,
      limit: limit,
      offset: offset,
      customOnly: customOnly,
    );
  }

  @override
  Future<List<Poem>> getPoemsByKeysOrdered(
    List<String> poemKeys,
    List<String> activeLanguages,
  ) async {
    final gate = nextGate;
    if (gate != null) {
      await gate.future;
    }
    return super.getPoemsByKeysOrdered(poemKeys, activeLanguages);
  }

  @override
  Future<List<Poem>> getPoemsByAuthor(
    String authorName, {
    String? language,
  }) async {
    final gate = nextGate;
    if (gate != null) {
      await gate.future;
    }
    return super.getPoemsByAuthor(authorName, language: language);
  }
}

Widget _wrap(
  Widget child, {
  PoetryRepository? poetry,
  StudyRepository? study,
}) {
  final app = MaterialApp(
    theme: MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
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

/// Seeds [count] poems in REVERSE database order (`Sonnet count` down to
/// `Sonnet 1`) so sorting after slicing would blatantly fail.
Future<
  ({
    AppDatabase db,
    StudyDatabase studyDb,
    StudyRepository study,
    _DelayedPoetryRepository poetry,
  })
>
_seedReversedPoems({int count = 45}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final studyDb = StudyDatabase(NativeDatabase.memory());
  final study = StudyRepository(studyDb);
  final poetry = _DelayedPoetryRepository(db, userPoemsDb: studyDb);

  await db.batchInsertAuthors([
    {'id': 1, 'name': 'Author 10', 'poem_count': count},
    {'id': 2, 'name': 'Author 2', 'poem_count': 0},
  ]);
  await db.batchInsertPoems([
    for (var id = 1; id <= count; id++)
      () {
        final num = count + 1 - id;
        return {
          'id': id,
          'title': 'Sonnet $num',
          'author_names': 'Author 10',
          'body': 'Verse line $num',
          'year': '${1900 - num}',
          'alt_titles': null,
          'poemKey': 'en:sonnet:$num',
          'language': 'en',
          'contentHash': id.toString().padLeft(64, '0'),
        };
      }(),
  ]);
  await db.batchInsertPoemAuthors([
    for (var id = 1; id <= count; id++) {'poem_id': id, 'author_id': 1},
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

  test('PoetryRepository getPoemSortEntries and getPoemsByKeysOrdered merge '
      'user and corpus rows preserving order', () async {
    final s = await _seedReversedPoems(count: 5);
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    final custom = await s.study.createUserPoem(
      title: 'Sonnet 0',
      authorNames: 'Author 10',
      body: 'Custom line',
      language: 'en',
      addToStudy: false,
    );

    expect(
      await s.poetry.getPoemsByKeysOrdered(const [], const ['en']),
      isEmpty,
    );

    final allEntries = await s.poetry.getPoemSortEntries(const ['en']);
    expect(allEntries, hasLength(6));
    final libOnly = await s.poetry.getPoemSortEntries(
      const ['en'],
      includeUser: false,
    );
    expect(libOnly, hasLength(5));
    final userOnly = await s.poetry.getPoemSortEntries(
      const ['en'],
      includeLibrary: false,
    );
    expect(userOnly.map((e) => e.poemKey), [custom.poemKey]);

    final ordered = await s.poetry.getPoemsByKeysOrdered(
      ['en:sonnet:2', custom.poemKey, 'en:sonnet:5', 'missing:key'],
      const ['en'],
    );
    expect(ordered.map((p) => p.poemKey), [
      'en:sonnet:2',
      custom.poemKey,
      'en:sonnet:5',
    ]);
  });

  test('SearchCubit sorts entire library before paging across title, year, '
      'progress, notStarted, and search without inserting mid-list', () async {
    final s = await _seedReversedPoems();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // Custom poem sorts FIRST alphabetically even though it is in user_poems.
    final custom0 = await s.study.createUserPoem(
      title: 'Sonnet 0',
      authorNames: 'Author 10',
      body: 'Custom sonnet line',
      language: 'en',
      year: '1800',
      addToStudy: false,
    );

    // Enroll Sonnet 44 (near start of reversed DB) and master its chunk so
    // studyProgress puts it FIRST on page 1.
    final chunks = await s.study.addPoemToStudy(
      poemKey: 'en:sonnet:44',
      poemBody: 'Verse line 44',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(status: Value('mastered')));
    expect(chunks, isNotEmpty);

    final cubit = SearchCubit(
      s.poetry,
      study: s.study,
      debounce: Duration.zero,
    );
    addTearDown(cubit.close);

    // 1) Global browse with titleAsc sorts ALL 46 items BEFORE slicing.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        sort: PoemSortOrder.titleAsc,
      ),
      immediate: true,
    );
    final p1 = await _waitLoaded(cubit);
    expect(p1.poems, hasLength(30));
    expect(p1.hasMorePoems, isTrue);
    expect(p1.poems.first.poemKey, custom0.poemKey);
    expect(p1.poems.map((p) => p.title).toList(), [
      for (var i = 0; i < 30; i++) 'Sonnet $i',
    ]);

    // Fast-path loadMore hydrates keys 30..45 and appends strictly at the end.
    final gate = Completer<void>();
    s.poetry.nextGate = gate;
    final emitted = <SearchState>[];
    final sub = cubit.stream.listen(emitted.add);
    addTearDown(sub.cancel);
    await Future<void>.delayed(Duration.zero);
    emitted.clear();

    cubit
      ..loadMore()
      ..loadMore();
    await Future<void>.delayed(Duration.zero);
    expect(emitted, hasLength(1));
    expect((emitted.single as SearchLoaded).isLoadingMore, isTrue);
    expect(emitted.whereType<SearchLoading>(), isEmpty);

    gate.complete();
    s.poetry.nextGate = null;
    final p2 = await _waitLoaded(cubit);
    expect(p2.isLoadingMore, isFalse);
    expect(p2.hasMorePoems, isFalse);
    expect(
      p2.poems.take(30).map((p) => p.poemKey),
      p1.poems.map((p) => p.poemKey),
    );
    expect(p2.poems.map((p) => p.title).toList(), [
      for (var i = 0; i <= 45; i++) 'Sonnet $i',
    ]);

    // Calling loadMore when hasMorePoems == false is a no-op.
    emitted.clear();
    cubit.loadMore();
    await Future<void>.delayed(Duration.zero);
    expect(emitted, isEmpty);

    // 2) Global browse with studyProgress puts Sonnet 44 FIRST on page 1.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        sort: PoemSortOrder.studyProgress,
      ),
      immediate: true,
    );
    final progState = await _waitLoaded(cubit);
    expect(progState.poems.first.poemKey, 'en:sonnet:44');

    // 3) Global browse with yearAsc puts Sonnet 0 (1800) first, then 45 (1855).
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        sort: PoemSortOrder.yearAsc,
      ),
      immediate: true,
    );
    final yearState = await _waitLoaded(cubit);
    expect(yearState.poems.take(2).map((p) => p.title), [
      'Sonnet 0',
      'Sonnet 45',
    ]);

    // 4) Not started with titleAsc skips studied Sonnet 44 across full sort.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.notStarted,
        sort: PoemSortOrder.titleAsc,
      ),
      immediate: true,
    );
    final ns1 = await _waitLoaded(cubit);
    expect(ns1.poems.map((p) => p.title).toList(), [
      for (var i = 0; i < 30; i++) 'Sonnet $i',
    ]);
    cubit.loadMore();
    final ns2 = await _waitLoaded(cubit);
    expect(ns2.poems.any((p) => p.poemKey == 'en:sonnet:44'), isFalse);
    expect(ns2.poems, hasLength(45));

    // 5) Sorted text search caches all matches and appends from cache
    //    (including a middle page where hasMore == true).
    final extra = [
      for (var i = 46; i <= 65; i++)
        {
          'id': i,
          'title': 'Sonnet $i',
          'author_names': 'Author 10',
          'body': 'Verse line $i',
          'year': '${1900 + i}',
          'alt_titles': null,
          'poemKey': 'en:sonnet:$i',
          'language': 'en',
          'contentHash': i.toString().padLeft(64, '0'),
        },
    ];
    await s.db.batchInsertPoems(extra);
    await s.db.batchInsertPoemAuthors([
      for (var i = 46; i <= 65; i++) {'poem_id': i, 'author_id': 1},
    ]);

    cubit.load(
      query: 'Sonnet',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        sort: PoemSortOrder.titleAsc,
      ),
      immediate: true,
    );
    final s1 = await _waitLoaded(cubit);
    expect(s1.poems.map((p) => p.title).toList(), [
      for (var i = 0; i < 30; i++) 'Sonnet $i',
    ]);
    cubit.loadMore();
    final s2 = await _waitLoaded(cubit);
    expect(s2.poems, hasLength(60));
    expect(s2.hasMorePoems, isTrue);
    cubit.loadMore();
    final s3 = await _waitLoaded(cubit);
    expect(s3.poems.map((p) => p.title).toList(), [
      for (var i = 0; i <= 65; i++) 'Sonnet $i',
    ]);
    expect(s3.hasMorePoems, isFalse);

    // 5b) Due studyGroups reorder to match non-default sort.
    await s.study.addPoemToStudy(
      poemKey: 'en:sonnet:10',
      poemBody: 'Verse line 10',
    );
    await s.study.addPoemToStudy(
      poemKey: 'en:sonnet:2',
      poemBody: 'Verse line 2',
    );
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(sort: PoemSortOrder.titleAsc),
      immediate: true,
    );
    final dueSorted = await _waitLoaded(cubit);
    expect(dueSorted.studyGroups.map((g) => g.title), [
      'Sonnet 2',
      'Sonnet 10',
      'Sonnet 44',
    ]);

    // 6) reload() preserves SearchLoaded without emitting SearchLoading.
    await Future<void>.delayed(Duration.zero);
    emitted.clear();
    cubit.reload();
    await _waitLoaded(cubit);
    expect(emitted.whereType<SearchLoading>(), isEmpty);
  });

  test('default browse puts user poems first and sorts naturally '
      'across global, author, inStudy, and My search', () async {
    final s = await _seedReversedPoems();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    final user10 = await s.study.createUserPoem(
      title: 'Zebra 10',
      authorNames: 'Author 10',
      body: 'Custom zebra ten',
      language: 'en',
    );
    final user2 = await s.study.createUserPoem(
      title: 'Zebra 2',
      authorNames: 'Author 10',
      body: 'Custom zebra two',
      language: 'en',
      addToStudy: false,
    );
    await s.study.addPoemToStudy(
      poemKey: 'en:sonnet:10',
      poemBody: 'Verse line 10',
    );
    await s.study.addPoemToStudy(
      poemKey: 'en:sonnet:2',
      poemBody: 'Verse line 2',
    );

    final cubit = SearchCubit(
      s.poetry,
      study: s.study,
      debounce: Duration.zero,
    );
    addTearDown(cubit.close);

    // Global browse with defaultOrder: user poems first (natural), then corpus.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(status: PoemStatusFilter.all),
      immediate: true,
    );
    final g1 = await _waitLoaded(cubit);
    expect(g1.poems, hasLength(30));
    expect(g1.hasMorePoems, isTrue);
    expect(g1.poems.take(5).map((p) => p.poemKey), [
      user2.poemKey,
      user10.poemKey,
      'en:sonnet:1',
      'en:sonnet:2',
      'en:sonnet:3',
    ]);
    cubit.loadMore();
    final g2 = await _waitLoaded(cubit);
    expect(g2.hasMorePoems, isFalse);
    expect(g2.poems.map((p) => p.title), [
      'Zebra 2',
      'Zebra 10',
      for (var i = 1; i <= 45; i++) 'Sonnet $i',
    ]);

    // Author browse with defaultOrder: user poems first (natural), then corpus.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        author: 'Author 10',
      ),
      immediate: true,
    );
    final a1 = await _waitLoaded(cubit);
    expect(a1.poems, hasLength(30));
    expect(a1.hasMorePoems, isTrue);
    expect(a1.poems.take(4).map((p) => p.title), [
      'Zebra 2',
      'Zebra 10',
      'Sonnet 1',
      'Sonnet 2',
    ]);
    cubit.loadMore();
    final a2 = await _waitLoaded(cubit);
    expect(a2.poems.map((p) => p.title), [
      'Zebra 2',
      'Zebra 10',
      for (var i = 1; i <= 45; i++) 'Sonnet $i',
    ]);

    // inStudy with defaultOrder: studied user poem first, then natural corpus.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(status: PoemStatusFilter.inStudy),
      immediate: true,
    );
    final st = await _waitLoaded(cubit);
    expect(st.poems.map((p) => p.title), [
      'Zebra 10',
      'Sonnet 2',
      'Sonnet 10',
    ]);

    // Source=My with non-empty query and author filter.
    cubit.load(
      query: 'Zebra',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        source: PoemSourceFilter.my,
        author: 'Author 10',
      ),
      immediate: true,
    );
    final mySearch = await _waitLoaded(cubit);
    expect(
      mySearch.poems.map((p) => p.title),
      unorderedEquals(['Zebra 2', 'Zebra 10']),
    );
  });

  testWidgets('HomePage auto-loads on scroll and preserves scroll offset '
      'in both browse and search modes', (tester) async {
    final s = await _seedReversedPoems();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    await tester.pumpWidget(
      _wrap(
        const HomePage(language: 'en', languages: ['en']),
        poetry: s.poetry,
      ),
    );
    await tester.pumpAndSettle();

    final listScrollable = find
        .ancestor(
          of: find.byType(PoemListTile).first,
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(listScrollable).position;

    final gate = Completer<void>();
    s.poetry.nextGate = gate;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    await tester.pump();

    final beforeOffset = position.pixels;
    expect(beforeOffset, greaterThan(0));
    expect(find.byType(AutoLoadMoreTrigger), findsOneWidget);

    gate.complete();
    s.poetry.nextGate = null;
    await tester.pumpAndSettle();

    expect(position.pixels, closeTo(beforeOffset, 32));
    expect(find.byType(AutoLoadMoreTrigger), findsNothing);

    // Search mode with restricting Source=Library renders banner header AND
    // auto-loads without tapping a button.
    await tester.tap(find.byKey(const ValueKey('filter-chip-source')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('picker-option-source-library')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('home-search-input')),
      'Sonnet',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('search-tab-poems')));
    await tester.pumpAndSettle();
    expect(find.text('Search everywhere'), findsOneWidget);

    final searchScrollable = find
        .ancestor(
          of: find.byType(PoemListTile).first,
          matching: find.byType(Scrollable),
        )
        .first;
    final searchPos = tester.state<ScrollableState>(searchScrollable).position;
    searchPos.jumpTo(searchPos.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byType(AutoLoadMoreTrigger), findsNothing);
  });

  testWidgets('AuthorView auto-loads on scroll and preserves scroll offset', (
    tester,
  ) async {
    final s = await _seedReversedPoems();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    await tester.pumpWidget(
      _wrap(
        const Scaffold(
          body: AuthorView(authorName: 'Author 10', activeLanguages: ['en']),
        ),
        poetry: s.poetry,
        study: s.study,
      ),
    );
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

    expect(position.pixels, greaterThan(0));
    expect(find.byType(AutoLoadMoreTrigger), findsNothing);
  });

  testWidgets('GitHubFilterBar tie-breaks studied authors naturally', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: GitHubFilterBar(
            filters: const PoemFilterState(),
            defaultFilters: const PoemFilterState(),
            activeLanguages: const ['en'],
            studiedCountByAuthor: const {'Author 10': 2, 'Author 2': 2},
            loadAuthors: () async => const [
              AuthorListItem(
                author: Author(id: 1, name: 'Author 10', poemCount: 10),
                language: 'en',
              ),
              AuthorListItem(
                author: Author(id: 2, name: 'Author 2', poemCount: 10),
                language: 'en',
              ),
            ],
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('filter-chip-author')));
    await tester.pumpAndSettle();

    final author2Y = tester.getTopLeft(find.text('Author 2')).dy;
    final author10Y = tester.getTopLeft(find.text('Author 10')).dy;
    expect(author2Y, lessThan(author10Y));
  });

  test('popularity ranks poems in default browse and authors across '
      'single and multiple languages', () async {
    final enDb = AppDatabase(NativeDatabase.memory());
    final ruDb = AppDatabase(NativeDatabase.memory());
    final studyDb = StudyDatabase(NativeDatabase.memory());
    addTearDown(enDb.close);
    addTearDown(ruDb.close);
    addTearDown(studyDb.close);

    await enDb.batchInsertAuthors([
      {'id': 1, 'name': 'Prolific En', 'poem_count': 50, 'popularity': 10},
      {'id': 2, 'name': 'Famous En', 'poem_count': 5, 'popularity': 900},
      {'id': 3, 'name': 'Tied Low En', 'poem_count': 2, 'popularity': 10},
    ]);
    await ruDb.batchInsertAuthors([
      {'id': 1, 'name': 'Famous Ru', 'poem_count': 10, 'popularity': 500},
      {'id': 2, 'name': 'Tied High Ru', 'poem_count': 100, 'popularity': 10},
    ]);
    await enDb.batchInsertPoems([
      {
        'id': 1,
        'title': 'Alpha Poem',
        'author_names': 'Prolific En',
        'body': 'a',
        'year': '1800',
        'alt_titles': null,
        'poemKey': 'en:alpha',
        'language': 'en',
        'contentHash': '1'.padLeft(64, '0'),
        'popularity': null,
      },
      {
        'id': 2,
        'title': 'Zeta Famous',
        'author_names': 'Famous En',
        'body': 'b',
        'year': '1850',
        'alt_titles': null,
        'poemKey': 'en:zeta',
        'language': 'en',
        'contentHash': '2'.padLeft(64, '0'),
        'popularity': 1200,
      },
    ]);
    await ruDb.batchInsertPoems([
      {
        'id': 1,
        'title': 'Бета',
        'author_names': 'Famous Ru',
        'body': 'в',
        'year': '1830',
        'alt_titles': null,
        'poemKey': 'ru:beta',
        'language': 'ru',
        'contentHash': '3'.padLeft(64, '0'),
        'popularity': 400,
      },
    ]);

    final repo = PoetryRepository.multi(
      {'en': enDb, 'ru': ruDb},
      userPoemsDb: studyDb,
    );
    final study = StudyRepository(studyDb);
    final userPoem = await study.createUserPoem(
      title: 'Zzz User',
      authorNames: 'Me',
      body: 'mine',
      language: 'en',
      addToStudy: false,
    );

    final sortEntries = await repo.getPoemSortEntries(const ['en', 'ru']);
    expect(
      sortEntries.firstWhere((e) => e.poemKey == 'en:zeta').popularity,
      1200,
    );
    expect(
      sortEntries.firstWhere((e) => e.poemKey == 'en:alpha').popularity,
      0,
    );
    expect(
      sortEntries.firstWhere((e) => e.poemKey == userPoem.poemKey).popularity,
      0,
    );

    // Single-language authors: Famous En (900) before Prolific En (10, 50).
    final enAuthors = await repo.getAuthorItems(languages: const ['en']);
    expect(enAuthors.map((a) => a.author.name), [
      'Famous En',
      'Prolific En',
      'Tied Low En',
    ]);

    // Multi-language authors: popularity desc, then poemCount desc tie-break.
    final allAuthors = await repo.getAllAuthorItems(const ['en', 'ru']);
    expect(allAuthors.map((a) => a.author.name), [
      'Famous En',
      'Famous Ru',
      'Tied High Ru',
      'Prolific En',
      'Tied Low En',
      'Me',
    ]);

    final cubit = SearchCubit(repo, study: study, debounce: Duration.zero);
    addTearDown(cubit.close);
    cubit.load(
      query: '',
      activeLanguages: const ['en', 'ru'],
      filters: const PoemFilterState(status: PoemStatusFilter.all),
      immediate: true,
    );
    final loaded = await _waitLoaded(cubit);
    expect(loaded.poems.map((p) => p.poemKey), [
      userPoem.poemKey,
      'en:zeta',
      'ru:beta',
      'en:alpha',
    ]);
  });
}
