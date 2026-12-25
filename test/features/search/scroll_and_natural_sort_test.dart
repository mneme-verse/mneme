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

Future<
  ({
    AppDatabase db,
    StudyDatabase studyDb,
    StudyRepository study,
    _DelayedPoetryRepository poetry,
  })
>
_seedNumberedPoems({int count = 45}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final studyDb = StudyDatabase(NativeDatabase.memory());
  final study = StudyRepository(studyDb);
  final poetry = _DelayedPoetryRepository(db, userPoemsDb: studyDb);

  await db.batchInsertAuthors([
    {'id': 1, 'name': 'Author 10', 'poem_count': count},
    {'id': 2, 'name': 'Author 2', 'poem_count': 0},
  ]);
  await db.batchInsertPoems([
    for (var i = 1; i <= count; i++)
      {
        'id': i,
        'title': 'Sonnet $i',
        'author_names': 'Author 10',
        'body': 'Verse line $i',
        'year': '${1800 + i}',
        'alt_titles': null,
        'poemKey': 'en:sonnet:$i',
        'language': 'en',
        'contentHash': i.toString().padLeft(64, '0'),
      },
  ]);
  await db.batchInsertPoemAuthors([
    for (var i = 1; i <= count; i++) {'poem_id': i, 'author_id': 1},
  ]);

  return (db: db, studyDb: studyDb, study: study, poetry: poetry);
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  test('SearchCubit preserves state on loadMore/reload, ignores duplicate '
      'loadMore, sorts author poems before slicing, and sorts due '
      'groups', () async {
    final s = await _seedNumberedPoems(count: 35);
    addTearDown(s.db.close);
    addTearDown(s.studyDb.close);

    // Seed two due poems out of natural order to test group reordering.
    await s.study.addPoemToStudy(poemKey: 'en:sonnet:10', poemBody: 'Line 10');
    await s.study.addPoemToStudy(poemKey: 'en:sonnet:2', poemBody: 'Line 2');
    await s.studyDb
        .update(s.studyDb.studyChunks)
        .write(const StudyChunksCompanion(dueMillis: Value(0)));

    final cubit = SearchCubit(
      s.poetry,
      study: s.study,
      debounce: Duration.zero,
    );
    addTearDown(cubit.close);

    final emitted = <SearchState>[];
    final sub = cubit.stream.listen(emitted.add);
    addTearDown(sub.cancel);

    // reload() from SearchInitial emits SearchLoading.
    cubit.reload();
    expect(cubit.state, isA<SearchLoading>());

    // Load Due sorted naturally by titleAsc -> Sonnet 2 before Sonnet 10.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(sort: PoemSortOrder.titleAsc),
      immediate: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final dueState = cubit.state as SearchLoaded;
    expect(dueState.studyGroups.map((g) => g.title), ['Sonnet 2', 'Sonnet 10']);

    // Load Author 10 with titleAsc: sorts all 35 BEFORE slicing 30.
    cubit.load(
      query: '',
      activeLanguages: const ['en'],
      filters: const PoemFilterState(
        status: PoemStatusFilter.all,
        author: 'Author 10',
        sort: PoemSortOrder.titleAsc,
      ),
      immediate: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final page1 = cubit.state as SearchLoaded;
    expect(page1.poems, hasLength(30));
    expect(page1.hasMorePoems, isTrue);
    expect(page1.poems.take(3).map((p) => p.title), [
      'Sonnet 1',
      'Sonnet 2',
      'Sonnet 3',
    ]);
    expect(page1.poems.last.title, 'Sonnet 30');

    // loadMore() emits SearchLoaded(isLoadingMore: true), never SearchLoading,
    // and ignores a second concurrent call.
    await Future<void>.delayed(Duration.zero);
    emitted.clear();
    final gate = Completer<void>();
    s.poetry.nextGate = gate;
    cubit
      ..loadMore()
      ..loadMore();
    await Future<void>.delayed(Duration.zero);
    expect(emitted, hasLength(1));
    expect((emitted.single as SearchLoaded).isLoadingMore, isTrue);
    expect(emitted.whereType<SearchLoading>(), isEmpty);

    gate.complete();
    s.poetry.nextGate = null;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final page2 = cubit.state as SearchLoaded;
    expect(page2.isLoadingMore, isFalse);
    expect(page2.poems, hasLength(35));
    expect(page2.hasMorePoems, isFalse);
    expect(page2.poems.last.title, 'Sonnet 35');

    // reload() while SearchLoaded keeps current state without SearchLoading.
    emitted.clear();
    cubit.reload();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(emitted.whereType<SearchLoading>(), isEmpty);
    expect((cubit.state as SearchLoaded).poems, hasLength(35));
  });

  testWidgets('HomePage preserves scroll offset and shows inline spinner '
      'during loadMore', (tester) async {
    final s = await _seedNumberedPoems();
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
    final loadMore = find.byKey(const ValueKey('home-load-more'));
    await tester.scrollUntilVisible(loadMore, 400, scrollable: listScrollable);
    await tester.pumpAndSettle();

    final position = tester.state<ScrollableState>(listScrollable).position;
    final beforeOffset = position.pixels;
    expect(beforeOffset, greaterThan(0));

    final gate = Completer<void>();
    s.poetry.nextGate = gate;
    await tester.tap(loadMore);
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(LoadMoreButton),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(position.pixels, beforeOffset);

    gate.complete();
    s.poetry.nextGate = null;
    await tester.pumpAndSettle();

    expect(position.pixels, beforeOffset);
    expect(find.byKey(const ValueKey('home-load-more')), findsNothing);
  });

  testWidgets('AuthorView preserves scroll offset and shows inline spinner '
      'during loadMore', (tester) async {
    final s = await _seedNumberedPoems();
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
    final loadMore = find.byKey(const ValueKey('author-load-more'));
    await tester.scrollUntilVisible(loadMore, 400, scrollable: listScrollable);
    await tester.pumpAndSettle();

    final position = tester.state<ScrollableState>(listScrollable).position;
    final beforeOffset = position.pixels;
    expect(beforeOffset, greaterThan(0));

    final gate = Completer<void>();
    s.poetry.nextGate = gate;
    await tester.tap(loadMore);
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(LoadMoreButton),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(position.pixels, beforeOffset);

    gate.complete();
    s.poetry.nextGate = null;
    await tester.pumpAndSettle();

    expect(position.pixels, beforeOffset);
    expect(find.byKey(const ValueKey('author-load-more')), findsNothing);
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
}
