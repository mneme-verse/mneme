import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_shard_types.dart';

class _MapShardLoader implements CorpusShardLoader {
  _MapShardLoader(this.payloads);

  final Map<String, ShardPayload> payloads;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async => payloads['$language/$shardId'];
}

Widget _wrap(
  Widget child, {
  required PoetryRepository poetry,
  StudyRepository? study,
}) {
  return MultiRepositoryProvider(
    providers: [
      RepositoryProvider<PoetryRepository>.value(value: poetry),
      if (study != null)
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

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  testWidgets(
    'AuthorPage shows profile stats, downloads shards, filters, and opens '
    'reader',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(studyDb.close);
      final study = StudyRepository(studyDb);

      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Александр Пушкин', 'poem_count': 2},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Зимнее утро',
          'author_names': 'Александр Пушкин',
          'body': 'Мороз и солнце\n\nДень чудесный',
          'year': '1829',
          'alt_titles': null,
          'poemKey': 'ru:winter',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': null,
          'body_downloaded': 1,
        },
        {
          'id': 2,
          'title': 'Пророк',
          'author_names': 'Александр Пушкин',
          'body': '',
          'year': '1826',
          'alt_titles': null,
          'poemKey': 'ru:prophet',
          'language': 'ru',
          'contentHash': '2' * 64,
          'shard_id': 'p1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
        {'poem_id': 2, 'author_id': 1},
      ]);

      await study.addPoemToStudy(
        poemKey: 'ru:winter',
        poemBody: 'Мороз и солнце\n\nДень чудесный',
      );
      await studyDb
          .update(studyDb.studyChunks)
          .write(const StudyChunksCompanion(dueMillis: Value(0)));

      final poetry = PoetryRepository(
        db,
        shardLoader: _MapShardLoader({
          'ru/p1': const ShardPayload(
            poemBodies: [
              (poemKey: 'ru:prophet', body: 'Духовной жаждою томим'),
            ],
            passages: [],
          ),
        }),
      );

      await tester.pumpWidget(
        _wrap(
          const AuthorPage(
            authorName: 'Александр Пушкин',
            activeLanguages: ['ru'],
          ),
          poetry: poetry,
          study: study,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Offline: 1 / 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('author-download-all')), findsOneWidget);
      expect(find.textContaining('1 in study'), findsOneWidget);
      expect(find.text('Зимнее утро'), findsOneWidget);
      expect(find.text('Пророк'), findsOneWidget);

      // Download all missing offline shards.
      await tester.tap(find.byKey(const ValueKey('author-download-all')));
      await tester.pumpAndSettle();
      expect(find.text('Offline: 2 / 2'), findsOneWidget);
      expect(find.text('Offline ready'), findsOneWidget);

      // Filter by Due -> collapsible study group appears.
      await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('picker-option-status-due')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('study-group-ru:winter')),
        findsOneWidget,
      );

      // Tap poem practice play button -> opens ChunkReviewPage.
      await tester.tap(find.byKey(const ValueKey('group-practice-ru:winter')));
      await tester.pumpAndSettle();
      expect(find.byType(ChunkReviewPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Switch back to All via search & open ReaderPage.
      await tester.tap(find.byKey(const ValueKey('filter-chip-reset')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('author-search-input')),
        'Пророк',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(PoemListTile),
          matching: find.text('Пророк'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(PoemListTile),
          matching: find.text('Пророк'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsOneWidget);
    },
  );

  testWidgets('AuthorView embedded mode fires onBack and onSelectPoem', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.batchInsertAuthors([
      {'id': 1, 'name': 'Edgar Allan Poe', 'poem_count': 1},
    ]);
    await db.batchInsertPoems([
      {
        'id': 1,
        'title': 'The Raven',
        'author_names': 'Edgar Allan Poe',
        'body': 'Once upon a midnight dreary',
        'year': '1845',
        'alt_titles': null,
        'poemKey': 'en:raven',
        'language': 'en',
        'contentHash': '3' * 64,
      },
    ]);
    await db.batchInsertPoemAuthors([
      {'poem_id': 1, 'author_id': 1},
    ]);
    final poetry = PoetryRepository(db, language: 'en');
    var backed = false;
    Poem? selected;

    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: SizedBox(
            width: 396,
            child: AuthorView(
              authorName: 'Edgar Allan Poe',
              activeLanguages: const ['en'],
              embedded: true,
              onBack: () => backed = true,
              onSelectPoem: (poem) => selected = poem,
            ),
          ),
        ),
        poetry: poetry,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('The Raven'));
    await tester.pumpAndSettle();
    expect(selected?.poemKey, 'en:raven');

    await tester.tap(find.byKey(const ValueKey('author-back-button')));
    await tester.pumpAndSettle();
    expect(backed, isTrue);
  });
}
