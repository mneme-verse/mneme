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
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

Widget _wrap(
  Widget child, {
  required PoetryRepository poetry,
  required StudyRepository study,
}) {
  return MultiRepositoryProvider(
    providers: [
      RepositoryProvider<PoetryRepository>.value(value: poetry),
      RepositoryProvider<StudyRepository>.value(value: study),
    ],
    child: MaterialApp(
      theme: MnemeTheme.light(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    ),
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
_seed({int extraCount = 0}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final studyDb = StudyDatabase(NativeDatabase.memory());
  final study = StudyRepository(studyDb);
  final poetry = PoetryRepository(db, language: 'en', userPoemsDb: studyDb);

  await db.batchInsertAuthors([
    {'id': 1, 'name': 'Alice Poet', 'poem_count': 2 + extraCount},
    {'id': 2, 'name': 'Bob Bard', 'poem_count': 1},
  ]);
  await db.batchInsertPoems([
    {
      'id': 1,
      'title': 'Alpha Studied',
      'author_names': 'Alice Poet',
      'body': 'Morning light verse',
      'year': '1901',
      'alt_titles': null,
      'poemKey': 'en:alpha',
      'language': 'en',
      'contentHash': 'a' * 64,
    },
    {
      'id': 2,
      'title': 'Beta Unstudied',
      'author_names': 'Alice Poet',
      'body': 'Evening star verse',
      'year': '1902',
      'alt_titles': null,
      'poemKey': 'en:beta',
      'language': 'en',
      'contentHash': 'b' * 64,
    },
    {
      'id': 3,
      'title': 'Gamma Other',
      'author_names': 'Bob Bard',
      'body': 'Quiet night verse',
      'year': '1903',
      'alt_titles': null,
      'poemKey': 'en:gamma',
      'language': 'en',
      'contentHash': 'c' * 64,
    },
    for (var i = 0; i < extraCount; i++)
      {
        'id': 10 + i,
        'title': 'Extra Verse $i',
        'author_names': 'Alice Poet',
        'body': 'Extra body $i',
        'year': '1920',
        'alt_titles': null,
        'poemKey': 'en:extra:$i',
        'language': 'en',
        'contentHash': (10 + i).toString().padLeft(64, '0'),
      },
  ]);
  await db.batchInsertPoemAuthors([
    {'poem_id': 1, 'author_id': 1},
    {'poem_id': 2, 'author_id': 1},
    {'poem_id': 3, 'author_id': 2},
    for (var i = 0; i < extraCount; i++) {'poem_id': 10 + i, 'author_id': 1},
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

  test('SearchCubit notStarted excludes studied poems across all query modes '
      'and keeps full pagination', () async {
    final s = await _seed(extraCount: 35);
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // Enroll 5 corpus poems + 1 custom poem, leaving 1 custom poem unstudied.
    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'Morning light verse',
    );
    for (var i = 0; i < 4; i++) {
      await s.study.addPoemToStudy(
        poemKey: 'en:extra:$i',
        poemBody: 'Extra body $i',
      );
    }
    final customStudied = await s.study.createUserPoem(
      title: 'My Studied Verse',
      authorNames: 'Alice Poet',
      body: 'Studied custom line',
      language: 'en',
    );
    await s.study.createUserPoem(
      title: 'My Fresh Verse',
      authorNames: 'Alice Poet',
      body: 'Fresh custom line',
      language: 'en',
      addToStudy: false,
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

    // 1) Global browse fills full pageSize (30) with hasMorePoems == true and
    //    excludes all studied works.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(status: PoemStatusFilter.notStarted),
      immediate: true,
    );
    final browse = await _waitLoaded(cubit);
    expect(browse.poems, hasLength(SearchCubit.pageSize));
    expect(browse.hasMorePoems, isTrue);
    expect(browse.poems.any((p) => p.poemKey == 'en:alpha'), isFalse);
    expect(
      browse.poems.any((p) => p.poemKey == customStudied.poemKey),
      isFalse,
    );
    expect(browse.poems.any((p) => p.title == 'My Fresh Verse'), isTrue);

    // 2) Source == My returns only unstudied custom poem.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.notStarted,
        source: PoemSourceFilter.my,
      ),
      immediate: true,
    );
    final myState = await _waitLoaded(cubit);
    expect(myState.poems.map((p) => p.title), ['My Fresh Verse']);

    // 3) Author filter with empty query excludes studied poems.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.notStarted,
        author: 'Alice Poet',
      ),
      immediate: true,
    );
    final authorEmpty = await _waitLoaded(cubit);
    expect(authorEmpty.poems.any((p) => p.poemKey == 'en:alpha'), isFalse);
    expect(authorEmpty.poems.any((p) => p.poemKey == 'en:beta'), isTrue);

    // 4) Author filter with text query excludes studied poems and chunks.
    cubit.load(
      query: 'verse',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.notStarted,
        author: 'Alice Poet',
      ),
      poemLimit: 50,
      immediate: true,
    );
    final authorQuery = await _waitLoaded(cubit);
    expect(authorQuery.studyGroups, isEmpty);
    expect(authorQuery.chunks, isEmpty);
    expect(authorQuery.poems.any((p) => p.poemKey == 'en:alpha'), isFalse);
    expect(authorQuery.poems.any((p) => p.poemKey == 'en:beta'), isTrue);

    // 5) Global search excludes studied poems, keeps chunks empty, and exposes
    //    wholeLibraryCounts for the Search everywhere banner.
    cubit.load(
      query: 'Morning',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(status: PoemStatusFilter.notStarted),
      immediate: true,
    );
    final globalSearch = await _waitLoaded(cubit);
    expect(globalSearch.poems, isEmpty);
    expect(globalSearch.chunks, isEmpty);
    expect(globalSearch.studyGroups, isEmpty);
    expect(globalSearch.wholeLibraryCounts?.poems, 1);
  });

  testWidgets('HomePage and AuthorView filter by Not started status', (
    tester,
  ) async {
    final s = await _seed();
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    await s.study.addPoemToStudy(
      poemKey: 'en:alpha',
      poemBody: 'Morning light verse',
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

    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('picker-option-status-notStarted')),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Not started'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PoemListTile),
        matching: find.text('Alpha Studied'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(PoemListTile),
        matching: find.text('Beta Unstudied'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(PoemListTile),
        matching: find.text('Gamma Other'),
      ),
      findsOneWidget,
    );

    // AuthorView also supports Not started.
    await tester.pumpWidget(
      KeyedSubtree(
        key: const ValueKey('author-not-started'),
        child: _wrap(
          const Scaffold(
            body: AuthorView(authorName: 'Alice Poet', activeLanguages: ['en']),
          ),
          poetry: s.poetry,
          study: s.study,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('picker-option-status-notStarted')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Alpha Studied'), findsNothing);
    expect(find.text('Beta Unstudied'), findsOneWidget);
  });
}
