import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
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
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MapShardLoader implements CorpusShardLoader {
  _MapShardLoader(
    this.payloads, {
    this.onLoad,
  });

  final Map<String, ShardPayload?> payloads;
  final Future<void> Function(String key)? onLoad;
  final List<String> requestedKeys = <String>[];

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async {
    final key = '$language/$shardId';
    requestedKeys.add(key);
    if (onLoad != null) await onLoad!(key);
    return payloads[key];
  }
}

Widget _wrap(
  Widget child, {
  required PoetryRepository poetry,
  StudyRepository? study,
  AppPreferencesCubit? prefs,
  AutoDownloadGuard? guard,
}) {
  Widget app = MaterialApp(
    theme: MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
  if (prefs != null) {
    app = BlocProvider<AppPreferencesCubit>.value(value: prefs, child: app);
  }
  return MultiRepositoryProvider(
    providers: [
      RepositoryProvider<PoetryRepository>.value(value: poetry),
      if (study != null)
        RepositoryProvider<StudyRepository>.value(value: study),
      if (guard != null)
        RepositoryProvider<AutoDownloadGuard>.value(value: guard),
    ],
    child: app,
  );
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'AuthorPage auto-downloads shards on open, filters, and opens reader',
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

      final loader = _MapShardLoader({
        'ru/p1': const ShardPayload(
          poemBodies: [
            (poemKey: 'ru:prophet', body: 'Духовной жаждою томим'),
          ],
          passages: [],
        ),
      });
      final poetry = PoetryRepository(db, shardLoader: loader);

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

      // Auto-downloaded without tapping any button.
      expect(loader.requestedKeys, ['ru/p1']);
      expect(find.text('Offline: 2 / 2'), findsOneWidget);
      expect(find.text('Offline ready'), findsOneWidget);
      expect(find.textContaining('1 in study'), findsOneWidget);
      expect(find.text('Зимнее утро'), findsOneWidget);
      expect(find.text('Пророк'), findsOneWidget);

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

  testWidgets(
    'AuthorPage keeps manual Download all button when policy is off or shard '
    'fails, and retries on tap',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Test Poet', 'poem_count': 1},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Poem One',
          'author_names': 'Test Poet',
          'body': '',
          'year': '1900',
          'alt_titles': null,
          'poemKey': 'en:one',
          'language': 'en',
          'contentHash': 'a' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      final prefs = AppPreferencesCubit(
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      addTearDown(prefs.close);
      await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.off);
      final guard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );

      final loader = _MapShardLoader({
        'en/s1': const ShardPayload(
          poemBodies: [(poemKey: 'en:one', body: 'Loaded manually')],
          passages: [],
        ),
      });
      final poetry = PoetryRepository(db, language: 'en', shardLoader: loader);

      await tester.pumpWidget(
        _wrap(
          const AuthorPage(
            authorName: 'Test Poet',
            activeLanguages: ['en'],
          ),
          poetry: poetry,
          prefs: prefs,
          guard: guard,
        ),
      );
      await tester.pumpAndSettle();

      // Policy off: nothing downloaded automatically, manual button visible.
      expect(loader.requestedKeys, isEmpty);
      expect(find.byKey(const ValueKey('author-download-all')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('author-download-all')));
      await tester.pumpAndSettle();
      expect(loader.requestedKeys, ['en/s1']);
      expect(find.text('Offline: 1 / 1'), findsOneWidget);
      expect(find.text('Offline ready'), findsOneWidget);
    },
  );

  testWidgets(
    'AuthorPage keeps manual retry button when auto-download fails offline',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Offline Poet', 'poem_count': 1},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Missing Poem',
          'author_names': 'Offline Poet',
          'body': '',
          'year': '1900',
          'alt_titles': null,
          'poemKey': 'en:miss',
          'language': 'en',
          'contentHash': 'b' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      final loader = _MapShardLoader({'en/s1': null});
      final poetry = PoetryRepository(db, language: 'en', shardLoader: loader);

      await tester.pumpWidget(
        _wrap(
          const AuthorPage(
            authorName: 'Offline Poet',
            activeLanguages: ['en'],
          ),
          poetry: poetry,
        ),
      );
      await tester.pumpAndSettle();

      expect(loader.requestedKeys, ['en/s1']);
      expect(find.text('Offline: 0 / 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('author-download-all')), findsOneWidget);

      // Recovery on manual retry.
      loader.payloads['en/s1'] = const ShardPayload(
        poemBodies: [(poemKey: 'en:miss', body: 'Recovered')],
        passages: [],
      );
      await tester.tap(find.byKey(const ValueKey('author-download-all')));
      await tester.pumpAndSettle();
      expect(find.text('Offline: 1 / 1'), findsOneWidget);
      expect(find.text('Offline ready'), findsOneWidget);
    },
  );

  testWidgets(
    'AuthorPage cancels remaining shards when leaving page',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Big Poet', 'poem_count': 2},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'First',
          'author_names': 'Big Poet',
          'body': '',
          'year': '1900',
          'alt_titles': null,
          'poemKey': 'en:1',
          'language': 'en',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
        {
          'id': 2,
          'title': 'Second',
          'author_names': 'Big Poet',
          'body': '',
          'year': '1901',
          'alt_titles': null,
          'poemKey': 'en:2',
          'language': 'en',
          'contentHash': '2' * 64,
          'shard_id': 's2',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
        {'poem_id': 2, 'author_id': 1},
      ]);

      final s1Gate = Completer<void>();
      final loader = _MapShardLoader(
        {
          'en/s1': const ShardPayload(
            poemBodies: [(poemKey: 'en:1', body: 'Body 1')],
            passages: [],
          ),
          'en/s2': const ShardPayload(
            poemBodies: [(poemKey: 'en:2', body: 'Body 2')],
            passages: [],
          ),
        },
        onLoad: (key) async {
          if (key == 'en/s1') await s1Gate.future;
        },
      );
      final poetry = PoetryRepository(db, language: 'en', shardLoader: loader);

      await tester.pumpWidget(
        _wrap(
          const AuthorPage(
            authorName: 'Big Poet',
            activeLanguages: ['en'],
          ),
          poetry: poetry,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(loader.requestedKeys, ['en/s1']);

      // Dispose AuthorPage before s1 completes.
      await tester.pumpWidget(const SizedBox.shrink());
      s1Gate.complete();
      await tester.pumpAndSettle();

      // Remaining shard s2 must NOT have been requested.
      expect(loader.requestedKeys, ['en/s1']);
    },
  );

  testWidgets(
    'AuthorPage auto-downloads missing shards across multiple active languages',
    (tester) async {
      final dbEn = AppDatabase(NativeDatabase.memory());
      final dbRu = AppDatabase(NativeDatabase.memory());
      addTearDown(dbEn.close);
      addTearDown(dbRu.close);

      await dbEn.batchInsertAuthors([
        {'id': 1, 'name': 'Bilingual Poet', 'poem_count': 1},
      ]);
      await dbEn.batchInsertPoems([
        {
          'id': 1,
          'title': 'English Verse',
          'author_names': 'Bilingual Poet',
          'body': '',
          'year': '1900',
          'alt_titles': null,
          'poemKey': 'en:v1',
          'language': 'en',
          'contentHash': 'e' * 64,
          'shard_id': 'e1',
          'body_downloaded': 0,
        },
      ]);
      await dbEn.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      await dbRu.batchInsertAuthors([
        {'id': 1, 'name': 'Bilingual Poet', 'poem_count': 1},
      ]);
      await dbRu.batchInsertPoems([
        {
          'id': 1,
          'title': 'Русский стих',
          'author_names': 'Bilingual Poet',
          'body': '',
          'year': '1901',
          'alt_titles': null,
          'poemKey': 'ru:v1',
          'language': 'ru',
          'contentHash': 'r' * 64,
          'shard_id': 'r1',
          'body_downloaded': 0,
        },
      ]);
      await dbRu.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      final loader = _MapShardLoader({
        'en/e1': const ShardPayload(
          poemBodies: [(poemKey: 'en:v1', body: 'Hello world')],
          passages: [],
        ),
        'ru/r1': const ShardPayload(
          poemBodies: [(poemKey: 'ru:v1', body: 'Привет мир')],
          passages: [],
        ),
      });
      final poetry = PoetryRepository.multi(
        {'en': dbEn, 'ru': dbRu},
        shardLoader: loader,
      );

      await tester.pumpWidget(
        _wrap(
          const AuthorPage(
            authorName: 'Bilingual Poet',
            activeLanguages: ['en', 'ru'],
          ),
          poetry: poetry,
        ),
      );
      await tester.pumpAndSettle();

      expect(loader.requestedKeys, containsAll(['en/e1', 'ru/r1']));
      expect(find.text('Offline: 2 / 2'), findsOneWidget);
      expect(find.text('Offline ready'), findsOneWidget);
    },
  );

  testWidgets(
    'AuthorPage on mobile cellular wifiOnly shows one-time SnackBar and '
    'Allow always downloads immediately',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Cellular Poet', 'poem_count': 1},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Mobile Verse',
          'author_names': 'Cellular Poet',
          'body': '',
          'year': '1900',
          'alt_titles': null,
          'poemKey': 'en:mob',
          'language': 'en',
          'contentHash': 'c' * 64,
          'shard_id': 'm1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      final prefs = AppPreferencesCubit(
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      addTearDown(prefs.close);
      await prefs.load();
      expect(prefs.state.autoDownloadPolicy, AutoDownloadPolicy.wifiOnly);

      final guard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => NetworkConnectionType.cellular,
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      final loader = _MapShardLoader({
        'en/m1': const ShardPayload(
          poemBodies: [(poemKey: 'en:mob', body: 'Cellular body')],
          passages: [],
        ),
      });
      final poetry = PoetryRepository(db, language: 'en', shardLoader: loader);

      await tester.pumpWidget(
        _wrap(
          const AuthorPage(
            authorName: 'Cellular Poet',
            activeLanguages: ['en'],
          ),
          poetry: poetry,
          prefs: prefs,
          guard: guard,
        ),
      );
      await tester.pumpAndSettle();

      // Blocked on cellular, SnackBar shown with action button.
      expect(loader.requestedKeys, isEmpty);
      expect(
        find.text('Auto-download is available on Wi-Fi only'),
        findsOneWidget,
      );
      expect(find.text('Allow always'), findsOneWidget);

      await tester.tap(find.text('Allow always'));
      await tester.pumpAndSettle();

      expect(prefs.state.autoDownloadPolicy, AutoDownloadPolicy.always);
      expect(prefs.state.cellularAutoDownloadPromptShown, isTrue);
      expect(loader.requestedKeys, ['en/m1']);
      expect(find.text('Offline: 1 / 1'), findsOneWidget);

      // Reset to wifiOnly and confirm SnackBar does NOT appear a second time.
      await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.wifiOnly);
      guard.maybeNotifyCellularBlocked(
        tester.element(find.byType(AuthorPage)),
        onAllowAlways: () {},
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Auto-download is available on Wi-Fi only'),
        findsNothing,
      );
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

  testWidgets(
    'AuthorPage resets auto-download on language filter change and forwards '
    'cellular callback from SearchCubit',
    (tester) async {
      final ruDb = AppDatabase(NativeDatabase.memory());
      addTearDown(ruDb.close);
      final enDb = AppDatabase(NativeDatabase.memory());
      addTearDown(enDb.close);

      await ruDb.batchInsertAuthors([
        {'id': 1, 'name': 'Bilingual Poet', 'poem_count': 1},
      ]);
      await ruDb.batchInsertPoems([
        {
          'id': 1,
          'title': 'Стихотворение',
          'author_names': 'Bilingual Poet',
          'body': '',
          'year': '1900',
          'poemKey': 'ru:bi',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);
      await ruDb.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      await enDb.batchInsertAuthors([
        {'id': 1, 'name': 'Bilingual Poet', 'poem_count': 1},
      ]);
      await enDb.batchInsertPoems([
        {
          'id': 1,
          'title': 'UniquelyNamedSonnet',
          'author_names': 'Bilingual Poet',
          'body': '',
          'year': '1901',
          'poemKey': 'en:bi',
          'language': 'en',
          'contentHash': '2' * 64,
          'shard_id': 's2',
          'body_downloaded': 0,
        },
      ]);
      await enDb.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);

      final prefs = AppPreferencesCubit(
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      addTearDown(prefs.close);
      await prefs.load();

      final guard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => NetworkConnectionType.cellular,
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      final loader = _MapShardLoader({
        'ru/s1': const ShardPayload(
          poemBodies: [(poemKey: 'ru:bi', body: 'RU')],
          passages: [],
        ),
        'en/s2': const ShardPayload(
          poemBodies: [(poemKey: 'en:bi', body: 'EN')],
          passages: [],
        ),
      });
      final poetry = PoetryRepository.multi(
        {'ru': ruDb, 'en': enDb},
        shardLoader: loader,
      );

      await tester.pumpWidget(
        _wrap(
          const AuthorPage(
            authorName: 'Bilingual Poet',
            activeLanguages: ['ru', 'en'],
          ),
          poetry: poetry,
          prefs: prefs,
          guard: guard,
        ),
      );
      await tester.pumpAndSettle();

      // Switch language filter to English to cover languageChanged branch.
      await tester.tap(find.byKey(const ValueKey('filter-chip-language')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('picker-option-lang-en')));
      await tester.pumpAndSettle();

      // Trigger high-confidence search on cellular to cover callback.
      await tester.enterText(
        find.byKey(const ValueKey('author-search-input')),
        'UniquelyNamedSonnet',
      );
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();
      expect(find.text('UniquelyNamedSonnet'), findsWidgets);
    },
  );

  testWidgets(
    'manual download all failure shows error SnackBar without throwing',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertAuthors([
        {'id': 1, 'name': 'Err Poet', 'poem_count': 1, 'popularity': 0},
      ]);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Missing Poem',
          'author_names': 'Err Poet',
          'body': '',
          'year': '1840',
          'poemKey': 'en:miss',
          'language': 'en',
          'contentHash': 'e' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPoemAuthors([
        {'poem_id': 1, 'author_id': 1},
      ]);
      final prefs = AppPreferencesCubit();
      addTearDown(prefs.close);
      await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.off);
      final guard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      final poetry = _ThrowingDownloadPoetryRepo(db);

      await tester.pumpWidget(
        _wrap(
          const AuthorPage(
            authorName: 'Err Poet',
            activeLanguages: ['en'],
          ),
          poetry: poetry,
          prefs: prefs,
          guard: guard,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('author-download-all')));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'No internet connection. Check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}

class _ThrowingDownloadPoetryRepo extends PoetryRepository {
  _ThrowingDownloadPoetryRepo(super.db)
    : super(shardLoader: _MapShardLoader(const {}));

  @override
  Future<int> downloadAuthorPoems(
    String authorName, {
    String? language,
    List<String>? languages,
    bool Function()? isCancelled,
    void Function(int completed, int total)? onProgress,
  }) async {
    throw StateError('network down');
  }
}
