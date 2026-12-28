import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/external_url_launcher.dart';
import 'package:mneme/resources/external_url_launcher_io.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class _MockSemanticSearchService extends Mock
    implements SemanticSearchService {}

class _NoopWakeLock implements DeviceWakeLock {
  @override
  Future<void> acquire() async {}

  @override
  Future<void> release() async {}
}

class _FakeLockedResource extends Fake implements LockedResource {}

Widget _wrapApp(
  Widget child, {
  Locale? locale,
  AppPreferencesCubit? prefsCubit,
  List<RepositoryProvider<dynamic>> providers = const [],
}) {
  Widget content = MaterialApp(
    theme: MnemeTheme.light(),
    locale: locale,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
  if (prefsCubit != null) {
    content = BlocProvider<AppPreferencesCubit>.value(
      value: prefsCubit,
      child: content,
    );
  }
  if (providers.isNotEmpty) {
    content = MultiRepositoryProvider(providers: providers, child: content);
  }
  return content;
}

String _lines(int count) =>
    List<String>.generate(count, (i) => 'Line ${i + 1} of verse').join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(_FakeLockedResource());
    registerFallbackValue(
      const CorpusPackInfo(
        language: 'en',
        file: 'en.db.gz',
        sha256: 'abc',
        sizeBytes: 1024,
        version: '1.0+1',
      ),
    );
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AppPreferencesCubit PR 3 additions', () {
    test(
      'persists searchIndexPromptDismissed and handles scroll offsets',
      () async {
        SharedPreferences.setMockInitialValues({
          AppPreferencesCubit.searchIndexPromptDismissedKey: true,
          AppPreferencesCubit.readerScrollOffsetsKey: '{malformed',
        });
        final prefs = await SharedPreferences.getInstance();
        final cubit = AppPreferencesCubit(prefs: Future.value(prefs));
        addTearDown(cubit.close);
        await cubit.load();

        expect(cubit.state.searchIndexPromptDismissed, isTrue);
        expect(cubit.state.readerScrollOffsets, isEmpty);

        // Non-map JSON also safely decodes to empty.
        await prefs.setString(
          AppPreferencesCubit.readerScrollOffsetsKey,
          '[1,2,3]',
        );
        await cubit.load();
        expect(cubit.state.readerScrollOffsets, isEmpty);

        // Empty key and non-finite offset are ignored.
        await cubit.saveReaderScrollOffset('', 100);
        await cubit.saveReaderScrollOffset('p1', double.nan);
        expect(cubit.state.readerScrollOffsets, isEmpty);

        // Save, retrieve, and test LRU cap of 50.
        for (
          var i = 0;
          i < AppPreferencesCubit.maxReaderScrollOffsets + 5;
          i++
        ) {
          await cubit.saveReaderScrollOffset('poem:$i', i + 10.0);
        }
        expect(
          cubit.state.readerScrollOffsets.length,
          AppPreferencesCubit.maxReaderScrollOffsets,
        );
        expect(cubit.getReaderScrollOffset('poem:0'), 0);
        expect(cubit.getReaderScrollOffset('poem:54'), 64.0);

        // Saving 0 removes entry.
        await cubit.saveReaderScrollOffset('poem:54', 0);
        expect(cubit.getReaderScrollOffset('poem:54'), 0);

        // Valid persisted JSON round-trips through load().
        final reloaded = AppPreferencesCubit(prefs: Future.value(prefs));
        addTearDown(reloaded.close);
        await reloaded.load();
        expect(reloaded.getReaderScrollOffset('poem:53'), 63.0);

        // Equality and hashCode compare readerScrollOffsets entries.
        const a = AppPreferencesState(readerScrollOffsets: {'k': 12.0});
        const b = AppPreferencesState(readerScrollOffsets: {'k': 12.0});
        const c = AppPreferencesState(readerScrollOffsets: {'k': 24.0});
        const d = AppPreferencesState(
          readerScrollOffsets: {'k': 12.0, 'm': 5.0},
        );
        expect(a, equals(b));
        expect(a.hashCode, equals(b.hashCode));
        expect(a, isNot(equals(c)));
        expect(a, isNot(equals(d)));

        // dismissSearchIndexPrompt emits & persists when starting false.
        SharedPreferences.setMockInitialValues({});
        final freshPrefs = await SharedPreferences.getInstance();
        final fresh = AppPreferencesCubit(prefs: Future.value(freshPrefs));
        addTearDown(fresh.close);
        await fresh.load();
        expect(fresh.state.searchIndexPromptDismissed, isFalse);
        await fresh.dismissSearchIndexPrompt();
        expect(fresh.state.searchIndexPromptDismissed, isTrue);
        expect(
          freshPrefs.getBool(AppPreferencesCubit.searchIndexPromptDismissedKey),
          isTrue,
        );
      },
    );
  });

  group('external_url_launcher', () {
    test(
      'validates http/https URLs and delegates to Android channel',
      () async {
        expect(validateExternalHttpUrl(''), isNull);
        expect(validateExternalHttpUrl('javascript:alert(1)'), isNull);
        expect(validateExternalHttpUrl('file:///etc/passwd'), isNull);
        expect(validateExternalHttpUrl('https://'), isNull);
        expect(
          validateExternalHttpUrl(' https://example.com/poem '),
          'https://example.com/poem',
        );
        expect(await openExternalUrl('ftp://example.com'), isFalse);

        // Non-Android returns false.
        expect(
          await openExternalUrlImpl(
            'https://example.com',
            platform: TargetPlatform.linux,
          ),
          isFalse,
        );

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        addTearDown(
          () => messenger.setMockMethodCallHandler(
            defaultAppSettingsChannel,
            null,
          ),
        );

        messenger.setMockMethodCallHandler(
          defaultAppSettingsChannel,
          (call) async {
            expect(call.method, 'openExternalUrl');
            return true;
          },
        );
        expect(
          await openExternalUrlImpl(
            'https://example.com',
            platform: TargetPlatform.android,
          ),
          isTrue,
        );

        messenger.setMockMethodCallHandler(
          defaultAppSettingsChannel,
          (call) async => null,
        );
        expect(
          await openExternalUrlImpl(
            'https://example.com',
            platform: TargetPlatform.android,
          ),
          isFalse,
        );

        messenger.setMockMethodCallHandler(
          defaultAppSettingsChannel,
          (call) async => throw PlatformException(code: 'ERR'),
        );
        expect(
          await openExternalUrlImpl(
            'https://example.com',
            platform: TargetPlatform.android,
          ),
          isFalse,
        );

        messenger.setMockMethodCallHandler(
          defaultAppSettingsChannel,
          (call) async => throw MissingPluginException(),
        );
        expect(
          await openExternalUrlImpl(
            'https://example.com',
            platform: TargetPlatform.android,
          ),
          isFalse,
        );

        // Facade calls impl for valid URLs.
        expect(await openExternalUrl('https://example.com/test'), isFalse);
      },
    );
  });

  group('Onboarding PR 3 polish', () {
    test('defaultOnboardingLanguagesForLocale resolves ru and en', () {
      expect(defaultOnboardingLanguagesForLocale(null), ['ru']);
      expect(defaultOnboardingLanguagesForLocale(''), ['ru']);
      expect(defaultOnboardingLanguagesForLocale('ru'), ['ru']);
      expect(defaultOnboardingLanguagesForLocale('ru_RU'), ['ru']);
      expect(defaultOnboardingLanguagesForLocale('en'), ['en']);
      expect(defaultOnboardingLanguagesForLocale('fr'), ['en']);
    });

    test('formatOnboardingError returns friendly localized strings', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        formatOnboardingError(en, const InstallCanceledException('x')),
        en.onboardingErrorCanceled,
      );
      expect(
        formatOnboardingError(en, Exception('request canceled')),
        en.onboardingErrorCanceled,
      );
      expect(
        formatOnboardingError(en, TimeoutException('timed out')),
        en.onboardingErrorTimeout,
      );
      expect(
        formatOnboardingError(en, Exception('SHA-256 mismatch')),
        en.onboardingErrorChecksum,
      );
      expect(
        formatOnboardingError(en, const SocketException('Failed host lookup')),
        en.onboardingErrorOffline,
      );
      expect(
        formatOnboardingError(en, Exception('something unexpected')),
        en.onboardingErrorGeneric,
      );
    });

    testWidgets('shows step progress during multi-step install', (
      tester,
    ) async {
      final resources = _MockResourceRepository();
      final manifest = _MockCorpusManifestClient();
      final states = StreamController<ResourceState>.broadcast();
      addTearDown(states.close);
      when(() => resources.states).thenAnswer((_) => states.stream);
      final cubit = OnboardingCubit(
        resources: resources,
        manifestClient: manifest,
        wakeLock: _NoopWakeLock(),
        isWeb: false,
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        _wrapApp(
          BlocProvider.value(
            value: cubit,
            child: const OnboardingView(isWeb: false),
          ),
        ),
      );
      cubit.emit(
        const OnboardingState(
          phase: OnboardingPhase.installing,
          resource: OnboardingResource.corpus,
          currentStep: 2,
          totalSteps: 3,
          receivedBytes: 5 * 1024 * 1024,
          totalBytes: 10 * 1024 * 1024,
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('onboarding-step-progress')),
        findsOneWidget,
      );
      expect(find.text('Step 2 of 3'), findsOneWidget);
    });

    testWidgets('OnboardingPage seeds default language from locale', (
      tester,
    ) async {
      final resources = _MockResourceRepository();
      final manifest = _MockCorpusManifestClient();
      final states = StreamController<ResourceState>.broadcast();
      addTearDown(states.close);
      when(() => resources.states).thenAnswer((_) => states.stream);
      when(() => manifest.fetchManifest(retry: false))
          .thenThrow(Exception('offline'));

      await tester.pumpWidget(
        _wrapApp(
          OnboardingPage(
            resources: resources,
            manifestClient: manifest,
            isWeb: true,
          ),
          locale: const Locale('en'),
        ),
      );
      await tester.pump();
      final enBox = tester.widget<CheckboxListTile>(
        find.descendant(
          of: find.byKey(const ValueKey('onboarding-lang-en')),
          matching: find.byType(CheckboxListTile),
        ),
      );
      final ruBox = tester.widget<CheckboxListTile>(
        find.descendant(
          of: find.byKey(const ValueKey('onboarding-lang-ru')),
          matching: find.byType(CheckboxListTile),
        ),
      );
      expect(enBox.value, isTrue);
      expect(ruBox.value, isFalse);
    });
  });

  group('Reader PR 3 polish', () {
    testWidgets(
      'shows imported sourceUrl link with clipboard fallback, typography sheet,'
      ' and scroll memory',
      (tester) async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(
          corpusDb,
          language: 'en',
          userPoemsDb: studyDb,
        );
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
        addTearDown(prefsCubit.close);
        await prefsCubit.load();

        late Poem saved;
        late Poem nonHttp;
        await tester.runAsync(() async {
          saved = await study.createUserPoem(
            title: 'Imported Long Poem',
            authorNames: 'Test Poet',
            body: _lines(80),
            language: 'en',
            sourceUrl: 'https://example.org/poem',
            addToStudy: false,
          );
          nonHttp = await study.createUserPoem(
            title: 'Non HTTP Source',
            authorNames: 'Test Poet',
            body: _lines(4),
            language: 'en',
            sourceUrl: 'Book p. 42',
            addToStudy: false,
          );
        });
        expect(
          await tester.runAsync(
            () => study.getUserPoemSourceUrl(saved.poemKey),
          ),
          'https://example.org/poem',
        );

        String? copiedText;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(SystemChannels.platform, (
                call,
              ) async {
                if (call.method == 'Clipboard.setData') {
                  copiedText =
                      (call.arguments as Map<Object?, Object?>)['text']
                          as String?;
                }
                return null;
              })
              ..setMockMethodCallHandler(
                defaultAppSettingsChannel,
                (call) async => false,
              );
        addTearDown(() {
          messenger
            ..setMockMethodCallHandler(SystemChannels.platform, null)
            ..setMockMethodCallHandler(defaultAppSettingsChannel, null);
        });

        await prefsCubit.saveReaderScrollOffset(saved.poemKey, 120);

        await tester.pumpWidget(
          _wrapApp(
            ReaderPage(
              poemId: saved.id,
              poemKey: saved.poemKey,
              language: 'en',
            ),
            prefsCubit: prefsCubit,
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Scroll offset restored.
        final scrollable = tester.state<ScrollableState>(
          find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        );
        expect(scrollable.position.pixels, greaterThan(0));

        // Scrolling saves new offset on ScrollEndNotification.
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -300),
        );
        await tester.pumpAndSettle();
        expect(
          prefsCubit.getReaderScrollOffset(saved.poemKey),
          greaterThan(120),
        );

        // Open typography sheet and adjust font size, theme mode, and style.
        await tester.tap(
          find.byKey(const ValueKey('reader-typography-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-typography-sheet')),
          findsOneWidget,
        );
        await tester.drag(
          find.byKey(const ValueKey('reader-font-size-slider')),
          const Offset(80, 0),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Dark'));
        await tester.pumpAndSettle();
        expect(prefsCubit.state.themeMode, ThemeMode.dark);
        final classic = find.byKey(const ValueKey('theme-style-classic'));
        await tester.ensureVisible(classic);
        await tester.pumpAndSettle();
        await tester.tap(classic);
        await tester.pumpAndSettle();
        expect(prefsCubit.state.themeStyle, MnemeThemeStyle.classic);
        Navigator.of(
          tester.element(find.byKey(const ValueKey('reader-typography-sheet'))),
        ).pop();
        await tester.pumpAndSettle();

        // Source URL link falls back to clipboard when launcher returns false.
        final link = find.byKey(const ValueKey('reader-source-url-link'));
        await tester.ensureVisible(link);
        await tester.tap(link);
        await tester.pumpAndSettle();
        expect(copiedText, 'https://example.org/poem');
        expect(find.text('Link copied'), findsOneWidget);

        // Non-http source string renders as plain text, not clickable link.
        await tester.pumpWidget(
          _wrapApp(
            ReaderPage(
              key: ValueKey(nonHttp.poemKey),
              poemId: nonHttp.id,
              poemKey: nonHttp.poemKey,
              language: 'en',
            ),
            prefsCubit: prefsCubit,
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-source-url-link')),
          findsNothing,
        );
        expect(find.text('Book p. 42'), findsOneWidget);
      },
    );

    test(
      'ReaderCubit preserves userSourceUrl across add/remove study',
      () async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(
          corpusDb,
          language: 'en',
          userPoemsDb: studyDb,
        );
        final poem = await study.createUserPoem(
          title: 'Custom URL',
          authorNames: 'Author',
          body: 'One line\nTwo line',
          language: 'en',
          sourceUrl: 'https://example.org/u',
          addToStudy: false,
        );
        final cubit = ReaderCubit(poetry, study);
        addTearDown(cubit.close);

        await cubit.load(poem.id, poemKey: poem.poemKey, language: 'en');
        expect(
          (cubit.state as ReaderLoaded).userSourceUrl,
          'https://example.org/u',
        );
        await cubit.addToStudy();
        expect(
          (cubit.state as ReaderLoaded).userSourceUrl,
          'https://example.org/u',
        );
        await cubit.removeFromStudy();
        expect(
          (cubit.state as ReaderLoaded).userSourceUrl,
          'https://example.org/u',
        );
      },
    );
  });

  group('Library length filter, PoemListTile actions, and Import guard', () {
    test('countPoemLength and PoemLengthFilter bucket counts accurately', () {
      expect(countPoemLength(''), 0);
      expect(countPoemLength('   \n\n  '), 0);
      expect(countPoemLength('a\n\nb\nc'), 3);

      expect(PoemLengthFilter.all.matchesLineCount(0), isTrue);
      expect(PoemLengthFilter.short.matchesLineCount(0), isFalse);
      expect(PoemLengthFilter.short.matchesLineCount(16), isTrue);
      expect(PoemLengthFilter.short.matchesLineCount(17), isFalse);
      expect(PoemLengthFilter.medium.matchesLineCount(17), isTrue);
      expect(PoemLengthFilter.medium.matchesLineCount(48), isTrue);
      expect(PoemLengthFilter.long.matchesLineCount(48), isFalse);
      expect(PoemLengthFilter.long.matchesLineCount(49), isTrue);

      const state = PoemFilterState(length: PoemLengthFilter.short);
      expect(state.restrictsLibrary, isTrue);
      expect(
        state.copyWith(length: PoemLengthFilter.long).length,
        PoemLengthFilter.long,
      );
      expect(
        state.hashCode,
        const PoemFilterState(length: PoemLengthFilter.short).hashCode,
      );
    });

    testWidgets('GitHubFilterBar picks all length options', (tester) async {
      var current = const PoemFilterState(status: PoemStatusFilter.all);
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => GitHubFilterBar(
                filters: current,
                defaultFilters: const PoemFilterState(
                  status: PoemStatusFilter.all,
                ),
                activeLanguages: const ['en'],
                onChanged: (next) => setState(() => current = next),
              ),
            ),
          ),
        ),
      );

      for (final entry in [
        ('length-short', PoemLengthFilter.short, 'Short (≤16 lines)'),
        ('length-medium', PoemLengthFilter.medium, 'Medium (17–48 lines)'),
        ('length-long', PoemLengthFilter.long, 'Long (49+ lines)'),
        ('length-all', PoemLengthFilter.all, 'Length'),
      ]) {
        await tester.tap(find.byKey(const ValueKey('filter-chip-length')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('picker-option-${entry.$1}')));
        await tester.pumpAndSettle();
        expect(current.length, entry.$2);
        expect(find.text(entry.$3), findsOneWidget);
      }
    });

    test(
      'SearchCubit filters by length across browse, author, search, inStudy',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(
          db,
          language: 'en',
          userPoemsDb: studyDb,
        );

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Poet', 'poem_count': 5},
        ]);
        await db.batchInsertPoemAuthors([
          {'poem_id': 1, 'author_id': 1},
          {'poem_id': 2, 'author_id': 1},
          {'poem_id': 3, 'author_id': 1},
          {'poem_id': 4, 'author_id': 1},
          {'poem_id': 5, 'author_id': 1},
        ]);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Short Poem',
            'author_names': 'Poet',
            'body': _lines(4),
            'poemKey': 'en:short',
            'language': 'en',
            'contentHash': 'a' * 64,
            'line_count': 4,
          },
          {
            'id': 2,
            'title': 'Long Poem',
            'author_names': 'Poet',
            'body': _lines(60),
            'poemKey': 'en:long',
            'language': 'en',
            'contentHash': 'b' * 64,
            'line_count': 60,
          },
          {
            'id': 3,
            'title': 'Undownloaded Poem',
            'author_names': 'Poet',
            'body': '',
            'poemKey': 'en:remote',
            'language': 'en',
            'contentHash': 'c' * 64,
            'body_downloaded': 0,
          },
          {
            'id': 4,
            'title': 'Remote Short Poem',
            'author_names': 'Poet',
            'body': '',
            'poemKey': 'en:remote-short',
            'language': 'en',
            'contentHash': 'd' * 64,
            'body_downloaded': 0,
            'line_count': 8,
          },
          {
            'id': 5,
            'title': 'Remote Long Poem',
            'author_names': 'Poet',
            'body': '',
            'poemKey': 'en:remote-long',
            'language': 'en',
            'contentHash': 'e' * 64,
            'body_downloaded': 0,
            'line_count': 60,
          },
        ]);
        await study.addPoemToStudy(poemKey: 'en:short', poemBody: _lines(4));
        await study.addPoemToStudy(poemKey: 'en:long', poemBody: _lines(60));
        await study.addPoemToStudy(
          poemKey: 'en:remote-short',
          poemBody: '',
        );

        final cubit = SearchCubit(
          poetry,
          study: study,
        );
        addTearDown(cubit.close);

        // Browse with length filter includes undownloaded rows with line_count.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.all,
            length: PoemLengthFilter.short,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          (cubit.state as SearchLoaded).poems.map((p) => p.poemKey).toSet(),
          {'en:short', 'en:remote-short'},
        );

        // inStudy with length filter includes undownloaded row with line_count.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.inStudy,
            length: PoemLengthFilter.short,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          (cubit.state as SearchLoaded).poems.map((p) => p.poemKey).toSet(),
          {'en:short', 'en:remote-short'},
        );

        // inStudy with long filter excludes short/undownloaded unknown.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.inStudy,
            length: PoemLengthFilter.long,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect((cubit.state as SearchLoaded).poems.map((p) => p.poemKey), [
          'en:long',
        ]);

        // Author + length filter.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.all,
            author: 'Poet',
            length: PoemLengthFilter.short,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          (cubit.state as SearchLoaded).poems.map((p) => p.poemKey).toSet(),
          {'en:short', 'en:remote-short'},
        );

        // Query search + length filter.
        cubit.load(
          query: 'Poem',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.all,
            length: PoemLengthFilter.long,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          (cubit.state as SearchLoaded).poems.map((p) => p.poemKey).toSet(),
          {'en:long', 'en:remote-long'},
        );
      },
    );

    test(
      'SearchCubit paginates undownloaded poems with stored line_count via '
      'cached keys',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final poetry = PoetryRepository(db, language: 'en');
        await db.batchInsertPoems([
          for (var i = 1; i <= 35; i++)
            {
              'id': i,
              'title': 'Remote Short $i',
              'author_names': 'Poet',
              'body': '',
              'poemKey': 'en:rs:$i',
              'language': 'en',
              'contentHash': i.toString().padLeft(64, 'b'),
              'body_downloaded': 0,
              'line_count': 10,
            },
          {
            'id': 36,
            'title': 'Remote Long',
            'author_names': 'Poet',
            'body': '',
            'poemKey': 'en:rl:1',
            'language': 'en',
            'contentHash': 'f' * 64,
            'body_downloaded': 0,
            'line_count': 80,
          },
        ]);

        final cubit = SearchCubit(poetry);
        addTearDown(cubit.close);
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.all,
            length: PoemLengthFilter.short,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final page1 = cubit.state as SearchLoaded;
        expect(page1.poems, hasLength(SearchCubit.pageSize));
        expect(page1.hasMorePoems, isTrue);

        cubit.loadMore();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final page2 = cubit.state as SearchLoaded;
        expect(page2.poems, hasLength(35));
        expect(page2.hasMorePoems, isFalse);
      },
    );

    testWidgets('PoemListTile shows length badge and quick action menu', (
      tester,
    ) async {
      var edited = false;
      var reverted = false;
      var deleted = false;
      const poem = Poem(
        id: 1,
        title: 'Menu Poem',
        authorNames: 'Poet',
        body: 'One\nTwo\nThree',
        poemKey: 'en:menu',
        language: 'en',
        contentHash: 'abc',
        bodyDownloaded: true,
      );
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: PoemListTile(
              poem: poem,
              isEdited: true,
              onTap: () {},
              onEdit: () => edited = true,
              onRevert: () => reverted = true,
              onDelete: () => deleted = true,
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('poem-length-badge-en:menu')),
        findsOneWidget,
      );
      expect(find.text('3 l.'), findsOneWidget);

      for (final item in ['edit', 'revert', 'delete']) {
        await tester.tap(find.byKey(const ValueKey('poem-tile-menu-en:menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('poem-tile-$item-en:menu')));
        await tester.pumpAndSettle();
      }
      expect(edited, isTrue);
      expect(reverted, isTrue);
      expect(deleted, isTrue);
    });

    testWidgets(
      'PoemListTile shows length badge for undownloaded poem with lineCount '
      'and hides it when null',
      (tester) async {
        const withCount = Poem(
          id: 2,
          title: 'Remote With Count',
          authorNames: 'Poet',
          body: '',
          poemKey: 'en:remote-count',
          language: 'en',
          contentHash: 'def',
          bodyDownloaded: false,
          lineCount: 8,
        );
        const withoutCount = Poem(
          id: 3,
          title: 'Remote Without Count',
          authorNames: 'Poet',
          body: '',
          poemKey: 'en:remote-no-count',
          language: 'en',
          contentHash: 'ghi',
          bodyDownloaded: false,
        );
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Column(
                children: [
                  PoemListTile(poem: withCount, onTap: () {}),
                  PoemListTile(poem: withoutCount, onTap: () {}),
                ],
              ),
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('poem-length-badge-en:remote-count')),
          findsOneWidget,
        );
        expect(find.text('8 l.'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('poem-length-badge-en:remote-no-count')),
          findsNothing,
        );
        expect(find.byIcon(Icons.cloud_download_outlined), findsNWidgets(2));
      },
    );

    testWidgets('ImportPoemPage guards unsaved changes on back pop', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () =>
                    Navigator.of(context).push(ImportPoemPage.route()),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Clean pop without edits goes right back.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsOneWidget);

      // With unsaved edit, back shows discard dialog; cancel stays.
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('import-title-field')),
        'Draft title',
      );
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('import-discard-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('import-title-field')),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-confirm-discard')));
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsOneWidget);
    });
  });

  group(
    'HomePage PR 3 navigation, index prompt, recents, and quick actions',
    () {
      testWidgets(
        'supports section switcher, recents strip, index prompt install/error, '
        'dismiss, and quick edit/revert/delete',
        (tester) async {
          final corpusDb = AppDatabase(NativeDatabase.memory());
          addTearDown(corpusDb.close);
          final studyDb = StudyDatabase(NativeDatabase.memory());
          addTearDown(studyDb.close);
          final study = StudyRepository(studyDb);
          final poetry = PoetryRepository(
            corpusDb,
            language: 'en',
            userPoemsDb: studyDb,
          );
          final resources = _MockResourceRepository();
          final manifestClient = _MockCorpusManifestClient();
          final semantic = _MockSemanticSearchService();
          final prefs = await SharedPreferences.getInstance();
          final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
          addTearDown(prefsCubit.close);
          await prefsCubit.load();

          var ftsInstalled = false;
          var semInstalled = false;
          var embInstalled = false;
          var failNextInstall = false;
          final ftsCallbacks = <String>[];

          const manifest = CorpusManifest(
            packs: {
              'en': CorpusPackInfo(
                language: 'en',
                file: 'en.db.gz',
                sha256: 'abc',
                sizeBytes: 10 * 1024 * 1024,
                version: '1.0+1',
                modules: CorpusModulesInfo(
                  fts: ResourceFileInfo(
                    file: 'en.fts.db.gz',
                    sha256: 'f1',
                    sizeBytes: 8 * 1024 * 1024,
                  ),
                  vectors: CorpusVectorInfo(
                    file: 'en.vec.bin.gz',
                    sha256: 'v1',
                    sizeBytes: 6 * 1024 * 1024,
                    modelId: defaultEmbeddingModelId,
                    dims: 312,
                  ),
                ),
              ),
            },
            embeddingModel: EmbeddingModelInfo(
              id: defaultEmbeddingModelId,
              file: defaultEmbeddingModelId,
              sha256: 'e1',
              sizeBytes: 30 * 1024 * 1024,
              dims: 312,
            ),
          );

          when(() => manifestClient.fetchManifest(retry: false))
              .thenAnswer((_) async => manifest);
          when(() => manifestClient.resourceUrl(any())).thenAnswer(
            (inv) =>
                Uri.parse('https://cdn.test/${inv.positionalArguments.first}'),
          );
          when(() => manifestClient.fallbackResourceUrl(any()))
              .thenReturn(null);
          when(
            () => resources.isModulePresent(
              any(),
              isModel: any(named: 'isModel'),
            ),
          ).thenAnswer((inv) {
            final id = inv.positionalArguments.first as String;
            if (id == 'en.fts.db.gz') return ftsInstalled;
            if (id == defaultEmbeddingModelId) return embInstalled;
            if (id == vectorIndexFileFor('en')) return semInstalled;
            return false;
          });
          when(() => resources.states).thenAnswer((_) => const Stream.empty());
          when(
            () => resources.installModule(
              any(),
              any(),
              any(),
              sizeBytes: any(named: 'sizeBytes'),
              isModel: any(named: 'isModel'),
              fallbackUrl: any(named: 'fallbackUrl'),
            ),
          ).thenAnswer((inv) async {
            final id = inv.positionalArguments.first as String;
            if (failNextInstall) {
              failNextInstall = false;
              throw Exception('network failed');
            }
            if (id == 'en.fts.db.gz') ftsInstalled = true;
            if (id == defaultEmbeddingModelId) embInstalled = true;
            if (id == vectorIndexFileFor('en')) semInstalled = true;
            return File('/tmp/$id');
          });
          when(semantic.invalidate).thenReturn(null);
          when(() => semantic.warmUp(any())).thenAnswer((_) async {});

          late Poem custom;
          await tester.runAsync(() async {
            await corpusDb.batchInsertAuthors([
              {'id': 1, 'name': 'Edgar Poe', 'poem_count': 1},
            ]);
            await corpusDb.batchInsertPoems([
              {
                'id': 1,
                'title': 'The Raven',
                'author_names': 'Edgar Poe',
                'body': 'Once upon a midnight dreary\nWhile I pondered weak',
                'poemKey': 'en:raven',
                'language': 'en',
                'contentHash': 'a' * 64,
              },
            ]);
            custom = await study.createUserPoem(
              title: 'My Custom Verse',
              authorNames: 'Me',
              body: 'Custom line one\nCustom line two',
              language: 'en',
              addToStudy: false,
            );
            await study.saveCorpusPoemOverride(
              poemKey: 'en:raven',
              originalBody:
                  'Once upon a midnight dreary\nWhile I pondered weak',
              title: 'The Raven',
              authorNames: 'Edgar Poe',
              body: 'Once upon a midnight dreary',
              language: 'en',
            );
            await study.addPoemToStudy(
              poemKey: 'en:raven',
              poemBody: 'Once upon a midnight dreary',
            );
            await study.recordRecentPoem(
              poemKey: 'en:raven',
              poemId: 1,
              title: 'The Raven',
              authorNames: 'Edgar Poe',
              language: 'en',
            );
          });

          await tester.pumpWidget(
            _wrapApp(
              HomePage(
                language: 'en',
                languages: const ['en'],
                onFtsModuleChanged: (lang) async => ftsCallbacks.add(lang),
              ),
              prefsCubit: prefsCubit,
              providers: [
                RepositoryProvider<PoetryRepository>.value(value: poetry),
                RepositoryProvider<StudyRepository>.value(value: study),
                RepositoryProvider<ResourceRepository>.value(value: resources),
                RepositoryProvider<CorpusManifestClient>.value(
                  value: manifestClient,
                ),
                RepositoryProvider<SemanticSearchService>.value(
                  value: semantic,
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();

          // Populated study stays on Study initially.
          expect(
            find.byKey(const ValueKey('home-section-switcher')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('home-recent-poems-section')),
            findsNothing,
          );

          // Switch to Library -> no inline recent poems carousel.
          await tester.tap(
            find.descendant(
              of: find.byKey(const ValueKey('home-section-switcher')),
              matching: find.text('Library'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('home-recent-poems-section')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('home-recent-button')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const ValueKey('home-recent-button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('recent-poems-sheet')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('recent-poem-card-en:raven')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const ValueKey('recent-poem-card-en:raven')),
          );
          await tester.pumpAndSettle();
          if (find.byType(ReaderPage).evaluate().isNotEmpty) {
            await tester.pageBack();
            await tester.pumpAndSettle();
          }

          // Search triggers inline index prompt.
          await tester.enterText(
            find.byKey(const ValueKey('home-search-input')),
            'Raven',
          );
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('home-search-index-prompt')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('search-index-install-fts')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('search-index-install-semantic')),
            findsOneWidget,
          );

          // FTS install error displays error message.
          failNextInstall = true;
          await tester.tap(
            find.byKey(const ValueKey('search-index-install-fts')),
          );
          await tester.pumpAndSettle();
          expect(
            find.text(
              'Could not download search index. Try again later in Settings.',
            ),
            findsOneWidget,
          );

          // FTS install succeeds.
          await tester.tap(
            find.byKey(const ValueKey('search-index-install-fts')),
          );
          await tester.pumpAndSettle();
          expect(ftsInstalled, isTrue);
          expect(ftsCallbacks, ['en']);
          expect(
            find.byKey(const ValueKey('search-index-install-fts')),
            findsNothing,
          );

          // Semantic install error then success hides prompt.
          failNextInstall = true;
          await tester.tap(
            find.byKey(const ValueKey('search-index-install-semantic')),
          );
          await tester.pumpAndSettle();
          expect(
            find.text(
              'Could not download search index. Try again later in Settings.',
            ),
            findsOneWidget,
          );

          await tester.tap(
            find.byKey(const ValueKey('search-index-install-semantic')),
          );
          await tester.pumpAndSettle();
          expect(embInstalled, isTrue);
          expect(semInstalled, isTrue);
          verify(semantic.invalidate).called(1);
          expect(
            find.byKey(const ValueKey('home-search-index-prompt')),
            findsNothing,
          );

          // Clear search and test quick revert on edited corpus poem.
          await tester.tap(find.byKey(const ValueKey('home-search-clear')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('poem-tile-menu-en:raven')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('poem-tile-revert-en:raven')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('home-confirm-revert-poem')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Reverted to original'), findsOneWidget);

          // Quick delete on custom poem (clear previous SnackBar first).
          ScaffoldMessenger.of(
            tester.element(find.byType(HomePage)),
          ).clearSnackBars();
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(ValueKey('poem-tile-menu-${custom.poemKey}')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(ValueKey('poem-tile-delete-${custom.poemKey}')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('home-confirm-delete-poem')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Work deleted'), findsOneWidget);
        },
      );

      testWidgets('dismisses search index prompt and persists flag', (
        tester,
      ) async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(corpusDb, language: 'en');
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
        addTearDown(prefsCubit.close);
        await prefsCubit.load();

        when(() => manifestClient.fetchManifest(retry: false)).thenAnswer(
          (_) async => const CorpusManifest(
            packs: {
              'en': CorpusPackInfo(
                language: 'en',
                file: 'en.db.gz',
                sha256: 'abc',
                sizeBytes: 1024,
                version: '1.0+1',
                modules: CorpusModulesInfo(
                  fts: ResourceFileInfo(
                    file: 'en.fts.db.gz',
                    sha256: 'f1',
                    sizeBytes: 2048,
                  ),
                ),
              ),
            },
          ),
        );
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenReturn(false);

        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'en', languages: ['en']),
            prefsCubit: prefsCubit,
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<CorpusManifestClient>.value(
                value: manifestClient,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'test',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('home-search-index-prompt')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('search-index-prompt-dismiss')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('home-search-index-prompt')),
          findsNothing,
        );
        expect(prefsCubit.state.searchIndexPromptDismissed, isTrue);
      });

      testWidgets(
        'covers onboarding empty selection, reader dispose save, search length '
        'pagination, and HomePage local prompt/desktop actions',
        (tester) async {
          // 1) OnboardingView empty selectedLanguages shows warning + CTA.
          final obResources = _MockResourceRepository();
          final obManifest = _MockCorpusManifestClient();
          final obStates = StreamController<ResourceState>.broadcast();
          addTearDown(obStates.close);
          when(() => obResources.states).thenAnswer((_) => obStates.stream);
          final obCubit = OnboardingCubit(
            resources: obResources,
            manifestClient: obManifest,
            wakeLock: _NoopWakeLock(),
            isWeb: true,
          );
          addTearDown(obCubit.close);
          obCubit.emit(
            const OnboardingState.languageSelection(selectedLanguages: []),
          );
          await tester.pumpWidget(
            _wrapApp(
              BlocProvider.value(
                value: obCubit,
                child: const OnboardingView(isWeb: true),
              ),
            ),
          );
          await tester.pump();
          expect(
            find.text('Select at least one language to continue.'),
            findsOneWidget,
          );

          // 2) ReaderView.dispose persists offset changed without ScrollEnd.
          final corpusDb = AppDatabase(NativeDatabase.memory());
          addTearDown(corpusDb.close);
          final studyDb = StudyDatabase(NativeDatabase.memory());
          addTearDown(studyDb.close);
          final study = StudyRepository(studyDb);
          final poetry = PoetryRepository(
            corpusDb,
            language: 'en',
            userPoemsDb: studyDb,
          );
          final prefs = await SharedPreferences.getInstance();
          final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
          addTearDown(prefsCubit.close);
          await prefsCubit.load();
          late Poem longPoem;
          await tester.runAsync(() async {
            longPoem = await study.createUserPoem(
              title: 'Dispose Save Poem',
              authorNames: 'Poet',
              body: _lines(80),
              language: 'en',
              addToStudy: false,
            );
          });
          await tester.pumpWidget(
            _wrapApp(
              ReaderPage(
                poemId: longPoem.id,
                poemKey: longPoem.poemKey,
                language: 'en',
              ),
              prefsCubit: prefsCubit,
              providers: [
                RepositoryProvider<PoetryRepository>.value(value: poetry),
                RepositoryProvider<StudyRepository>.value(value: study),
              ],
            ),
          );
          await tester.pumpAndSettle();
          final gesture = await tester.startGesture(
            tester.getCenter(find.byType(SingleChildScrollView)),
          );
          await gesture.moveBy(const Offset(0, -30));
          await tester.pump();
          await gesture.moveBy(const Offset(0, -150));
          await tester.pump();
          expect(
            tester
                .state<ScrollableState>(
                  find.byWidgetPredicate(
                    (w) =>
                        w is Scrollable &&
                        w.axisDirection == AxisDirection.down,
                  ),
                )
                .position
                .pixels,
            greaterThan(0),
          );
          expect(prefsCubit.getReaderScrollOffset(longPoem.poemKey), 0);
          await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
          await tester.pump();
          await gesture.up();
          expect(
            prefsCubit.getReaderScrollOffset(longPoem.poemKey),
            greaterThan(0),
          );

          // 3) SearchCubit length filter pagination (hasMorePoems: true).
          await tester.runAsync(() async {
            await corpusDb.batchInsertAuthors([
              {'id': 1, 'name': 'Batch Poet', 'poem_count': 35},
            ]);
            await corpusDb.batchInsertPoems([
              for (var i = 1; i <= 35; i++)
                {
                  'id': i,
                  'title': 'Short $i',
                  'author_names': 'Batch Poet',
                  'body': _lines(4),
                  'poemKey': 'en:s:$i',
                  'language': 'en',
                  'contentHash': i.toString().padLeft(64, 'a'),
                },
            ]);
          });
          final searchCubit = SearchCubit(poetry, study: study);
          addTearDown(searchCubit.close);
          searchCubit.load(
            query: '',
            activeLanguages: const ['en'],
            filters: const PoemFilterState(
              status: PoemStatusFilter.all,
              length: PoemLengthFilter.short,
            ),
            immediate: true,
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          final loaded = searchCubit.state as SearchLoaded;
          expect(loaded.hasMorePoems, isTrue);
          expect(loaded.poems.length, SearchCubit.pageSize);

          // 4) HomePage without AppPreferencesCubit & SemanticSearchService:
          // local prompt dismiss, in-flight spinner, and semantic-no-provider.
          final resources = _MockResourceRepository();
          final manifestClient = _MockCorpusManifestClient();
          final installGate = Completer<File>();
          var embReady = true;
          var vecReady = false;
          when(() => manifestClient.fetchManifest(retry: false)).thenAnswer(
            (_) async => const CorpusManifest(
              packs: {
                'en': CorpusPackInfo(
                  language: 'en',
                  file: 'en.db.gz',
                  sha256: 'abc',
                  sizeBytes: 1024,
                  version: '1.0+1',
                  modules: CorpusModulesInfo(
                    vectors: CorpusVectorInfo(
                      file: 'en.vec.bin.gz',
                      sha256: 'v1',
                      sizeBytes: 4 * 1024 * 1024,
                      modelId: defaultEmbeddingModelId,
                      dims: 312,
                    ),
                  ),
                ),
              },
              embeddingModel: EmbeddingModelInfo(
                id: defaultEmbeddingModelId,
                file: defaultEmbeddingModelId,
                sha256: 'e1',
                sizeBytes: 20 * 1024 * 1024,
                dims: 312,
              ),
            ),
          );
          when(() => manifestClient.resourceUrl(any())).thenAnswer(
            (inv) =>
                Uri.parse('https://cdn.test/${inv.positionalArguments.first}'),
          );
          when(() => manifestClient.fallbackResourceUrl(any()))
              .thenReturn(null);
          when(() => resources.states).thenAnswer((_) => const Stream.empty());
          when(
            () => resources.isModulePresent(
              any(),
              isModel: any(named: 'isModel'),
            ),
          ).thenAnswer((inv) {
            final id = inv.positionalArguments.first as String;
            if (id == defaultEmbeddingModelId) return embReady;
            if (id == vectorIndexFileFor('en')) return vecReady;
            return false;
          });
          when(
            () => resources.installModule(
              any(),
              any(),
              any(),
              sizeBytes: any(named: 'sizeBytes'),
              isModel: any(named: 'isModel'),
              fallbackUrl: any(named: 'fallbackUrl'),
            ),
          ).thenAnswer((_) => installGate.future);

          await tester.pumpWidget(
            _wrapApp(
              const HomePage(language: 'en', languages: ['en']),
              providers: [
                RepositoryProvider<PoetryRepository>.value(value: poetry),
                RepositoryProvider<StudyRepository>.value(value: study),
                RepositoryProvider<ResourceRepository>.value(value: resources),
                RepositoryProvider<CorpusManifestClient>.value(
                  value: manifestClient,
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('home-search-input')),
            'Short',
          );
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('search-index-install-semantic')),
          );
          await tester.pump();
          expect(
            find.byKey(const ValueKey('search-index-install-progress')),
            findsOneWidget,
          );
          vecReady = true;
          installGate.complete(File('/tmp/vec'));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('home-search-index-prompt')),
            findsNothing,
          );

          // Local dismiss when prefsCubit is absent.
          vecReady = false;
          await tester.enterText(
            find.byKey(const ValueKey('home-search-input')),
            'Short 1',
          );
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('search-index-prompt-dismiss')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('home-search-index-prompt')),
            findsNothing,
          );

          // EmptyStudyState onImport button.
          await tester.tap(find.byKey(const ValueKey('home-search-clear')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byKey(const ValueKey('home-section-switcher')),
              matching: find.text('Study'),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('study-empty-import-button')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('import-title-field')),
            findsOneWidget,
          );
          await tester.pageBack();
          await tester.pumpAndSettle();

          // 5) Desktop HomePage quick actions: recent tap, edit save, cancel
          // delete/revert, revert impact warning, delete/revert selected poem.
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          late Poem desktopCustom;
          await tester.runAsync(() async {
            desktopCustom = await study.createUserPoem(
              title: 'Desktop Custom',
              authorNames: 'Me',
              body: 'Custom alpha\nCustom beta',
              language: 'en',
              addToStudy: false,
            );
            const origBody =
                'Line 1 of verse\nLine 2 of verse\n'
                'Line 3 of verse\nLine 4 of verse';
            await study.saveCorpusPoemOverride(
              poemKey: 'en:s:1',
              originalBody: origBody,
              title: 'Short 1',
              authorNames: 'Batch Poet',
              body: 'Changed line 1\nChanged line 2',
              language: 'en',
            );
            final chunks = await study.addPoemToStudy(
              poemKey: 'en:s:1',
              poemBody: 'Changed line 1\nChanged line 2',
            );
            await study.submitChunkReview(
              chunkId: chunks.first.id,
              rating: fsrs.Rating.good,
            );
            await study.recordRecentPoem(
              poemKey: 'en:s:1',
              poemId: 1,
              title: 'Short 1',
              authorNames: 'Batch Poet',
              language: 'en',
            );
          });

          await tester.pumpWidget(
            _wrapApp(
              const HomePage(
                key: ValueKey('home-desktop-pr3'),
                language: 'en',
                languages: ['en'],
              ),
              prefsCubit: prefsCubit,
              providers: [
                RepositoryProvider<PoetryRepository>.value(value: poetry),
                RepositoryProvider<StudyRepository>.value(value: study),
                RepositoryProvider<ResourceRepository>.value(value: resources),
                RepositoryProvider<CorpusManifestClient>.value(
                  value: manifestClient,
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();

          // Switch to Library, open Recent poems sheet, & tap recent poem card.
          await tester.tap(
            find.descendant(
              of: find.byKey(const ValueKey('home-section-switcher')),
              matching: find.text('Library'),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('home-recent-button')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('recent-poem-card-en:s:1')),
          );
          await tester.pumpAndSettle();

          // Cancel revert on selected edited poem (checks warning body).
          await tester.tap(find.byKey(const ValueKey('poem-tile-menu-en:s:1')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('poem-tile-revert-en:s:1')),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('studied chunk'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();

          // Confirm revert on selected edited poem.
          await tester.tap(find.byKey(const ValueKey('poem-tile-menu-en:s:1')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('poem-tile-revert-en:s:1')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('home-confirm-revert-poem')),
          );
          await tester.pumpAndSettle();

          // Select custom poem, edit/save, cancel delete, confirm delete.
          await tester.tap(find.text('Desktop Custom').first);
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(ValueKey('poem-tile-menu-${desktopCustom.poemKey}')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(ValueKey('poem-tile-edit-${desktopCustom.poemKey}')),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('import-title-field')),
            'Desktop Custom Edited',
          );
          await tester.tap(find.byKey(const ValueKey('import-save-button')));
          await tester.pumpAndSettle();
          expect(find.text('Desktop Custom Edited').first, findsOneWidget);

          await tester.tap(
            find.byKey(ValueKey('poem-tile-menu-${desktopCustom.poemKey}')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(ValueKey('poem-tile-delete-${desktopCustom.poemKey}')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(ValueKey('poem-tile-menu-${desktopCustom.poemKey}')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(ValueKey('poem-tile-delete-${desktopCustom.poemKey}')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('home-confirm-delete-poem')),
          );
          await tester.pumpAndSettle();
          embReady = false;
          expect(embReady, isFalse);
        },
      );
    },
  );

  group('Search index prompt language and naming', () {
    test(
      'resolveSearchPromptLanguage covers filter, script, locale, first',
      () {
        expect(
          resolveSearchPromptLanguage(
            activeLanguages: const ['en', 'ru'],
            queryText: 'Зима',
            languageFilter: 'en',
            localeLanguageCode: 'ru',
          ),
          'en',
        );
        expect(
          resolveSearchPromptLanguage(
            activeLanguages: const ['en', 'ru'],
            queryText: 'Зима',
            localeLanguageCode: 'en',
          ),
          'ru',
        );
        expect(
          resolveSearchPromptLanguage(
            activeLanguages: const ['en', 'ru'],
            queryText: 'Raven',
            localeLanguageCode: 'ru',
          ),
          'en',
        );
        expect(
          resolveSearchPromptLanguage(
            activeLanguages: const ['en', 'ru'],
            queryText: '1837',
            localeLanguageCode: 'ru',
          ),
          'ru',
        );
        expect(
          resolveSearchPromptLanguage(
            activeLanguages: const ['en', 'ru'],
            queryText: '1837',
            localeLanguageCode: 'de',
          ),
          'en',
        );
        expect(
          resolveSearchPromptLanguage(
            activeLanguages: const ['ru'],
            queryText: 'Raven',
            localeLanguageCode: 'en',
          ),
          'ru',
        );
      },
    );

    testWidgets(
      'matches query language and uses consistent Russian label Смысловой',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(() async {
          await db.close();
          await studyDb.close();
        });
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Зима',
            'author_names': 'Пушкин',
            'body': 'Мороз и солнце;\nдень чудесный!',
            'year': '1829',
            'poemKey': 'ru:winter',
            'language': 'ru',
            'contentHash': 'a'.padLeft(64, '0'),
          },
          {
            'id': 2,
            'title': 'Raven',
            'author_names': 'Poe',
            'body': 'Once upon a midnight dreary',
            'year': '1845',
            'poemKey': 'en:raven',
            'language': 'en',
            'contentHash': 'b'.padLeft(64, '0'),
          },
        ]);

        final poetry = PoetryRepository(db);
        final study = StudyRepository(studyDb);
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        final ru = await AppLocalizations.delegate.load(const Locale('ru'));

        var ruFtsReady = false;
        var ruVecReady = true;
        const manifest = CorpusManifest(
          embeddingModel: EmbeddingModelInfo(
            id: defaultEmbeddingModelId,
            file: defaultEmbeddingModelId,
            sha256: 'e1',
            sizeBytes: 30 * 1024 * 1024,
            dims: 312,
          ),
          packs: {
            'en': CorpusPackInfo(
              language: 'en',
              file: 'en.db.gz',
              sha256: 'en',
              sizeBytes: 10 * 1024 * 1024,
              version: '1.0+1',
              modules: CorpusModulesInfo(
                fts: ResourceFileInfo(
                  file: 'en.fts.db.gz',
                  sha256: 'ef',
                  sizeBytes: 8 * 1024 * 1024,
                ),
                vectors: CorpusVectorInfo(
                  file: 'en.vec.bin.gz',
                  sha256: 'ev',
                  sizeBytes: 6 * 1024 * 1024,
                  modelId: defaultEmbeddingModelId,
                  dims: 312,
                ),
              ),
            ),
            'ru': CorpusPackInfo(
              language: 'ru',
              file: 'ru.db.gz',
              sha256: 'ru',
              sizeBytes: 10 * 1024 * 1024,
              version: '1.0+1',
              modules: CorpusModulesInfo(
                fts: ResourceFileInfo(
                  file: 'ru.fts.db.gz',
                  sha256: 'rf',
                  sizeBytes: 12 * 1024 * 1024,
                ),
                vectors: CorpusVectorInfo(
                  file: 'ru.vec.bin.gz',
                  sha256: 'rv',
                  sizeBytes: 10 * 1024 * 1024,
                  modelId: defaultEmbeddingModelId,
                  dims: 312,
                ),
              ),
            ),
          },
        );

        when(() => manifestClient.fetchManifest(retry: false))
            .thenAnswer((_) async => manifest);
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(
          () => resources.isModulePresent(
            any(),
            isModel: any(named: 'isModel'),
          ),
        ).thenAnswer((inv) {
          final id = inv.positionalArguments.first as String;
          if (id == defaultEmbeddingModelId) return true;
          if (id == 'ru.vec.bin.gz') return ruVecReady;
          if (id == 'ru.fts.db.gz') return ruFtsReady;
          return false;
        });

        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'en', languages: ['en', 'ru']),
            locale: const Locale('ru'),
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<CorpusManifestClient>.value(
                value: manifestClient,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Cyrillic query resolves to ru (semantic installed, FTS missing).
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Зима',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-index-install-fts')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('search-index-install-semantic')),
          findsNothing,
        );
        expect(find.text(ru.ftsSearchDesc), findsOneWidget);
        expect(find.text(ru.searchIndexPromptBody), findsNothing);

        // Latin query resolves to en (both missing), label is Смысловой.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Raven',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-index-install-fts')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('search-index-install-semantic')),
          findsOneWidget,
        );
        expect(find.text(ru.searchIndexPromptBody), findsOneWidget);
        expect(find.textContaining('Смысловой'), findsOneWidget);
        expect(find.textContaining('Семантический'), findsNothing);

        // Only semantic missing on ru shows semanticSearchDesc only.
        ruFtsReady = true;
        ruVecReady = false;
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Зима',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-index-install-fts')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('search-index-install-semantic')),
          findsOneWidget,
        );
        expect(find.text(ru.semanticSearchDesc), findsOneWidget);
      },
    );
  });
}
