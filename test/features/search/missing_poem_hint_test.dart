import 'dart:async';
import 'dart:io';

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
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _FakeVoiceDriver implements RecitationDriver {
  _FakeVoiceDriver({this.language = 'ru'});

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
  final String? language;

  @override
  RecordedAudio? get lastRecording => null;

  bool listening = false;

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
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> dispose() async {
    listening = false;
  }
}

Future<void> _seedPoem(
  AppDatabase db, {
  required int id,
  required int authorId,
  required String title,
  required String author,
  required String body,
  required String language,
}) async {
  await db.batchInsertAuthors([
    {'id': authorId, 'name': author, 'poem_count': 1},
  ]);
  await db.batchInsertPoems([
    {
      'id': id,
      'title': title,
      'author_names': author,
      'body': body,
      'year': '1829',
      'alt_titles': null,
      'poemKey': '$language:poem:$id',
      'language': language,
      'contentHash': id.toString().padLeft(64, '0'),
      'shard_id': null,
      'body_downloaded': 1,
    },
  ]);
  await db.batchInsertPoemAuthors([
    {'poem_id': id, 'author_id': authorId},
  ]);
}

Widget _wrapApp(
  Widget child, {
  required PoetryRepository poetry,
  StudyRepository? study,
  AppPreferencesCubit? prefs,
  ResourceRepository? resources,
  Locale locale = const Locale('en'),
}) {
  Widget app = MaterialApp(
    locale: locale,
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
      if (resources != null)
        RepositoryProvider<ResourceRepository>.value(value: resources),
    ],
    child: app,
  );
}

Future<void> _waitForDebounce(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

Future<void> _setStatusAll(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('picker-option-status-all')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
    registerFallbackValue(
      const LockedResource(
        id: 'fallback',
        url: 'https://example.com/fallback',
        sha256: '0',
        sizeBytes: 1,
      ),
    );
  });

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('AppPreferencesCubit searchCopyrightHintDismissed', () {
    test('defaults to false and persists dismissal across load', () async {
      final cubit = AppPreferencesCubit();
      addTearDown(cubit.close);

      await cubit.load();
      expect(cubit.state.searchCopyrightHintDismissed, isFalse);

      await cubit.dismissSearchCopyrightHint();
      expect(cubit.state.searchCopyrightHintDismissed, isTrue);

      final reloaded = AppPreferencesCubit();
      addTearDown(reloaded.close);
      await reloaded.load();
      expect(reloaded.state.searchCopyrightHintDismissed, isTrue);

      const base = AppPreferencesState();
      const dismissed = AppPreferencesState(searchCopyrightHintDismissed: true);
      expect(
        base.copyWith(poemFontSize: 18).searchCopyrightHintDismissed,
        isFalse,
      );
      expect(base == dismissed, isFalse);
      expect(base.hashCode == dismissed.hashCode, isFalse);
    });
  });

  group('ImportPoemPage draft language handling', () {
    testWidgets(
      'selects English when initialDraft.language is en even with empty body',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(
          db,
          userPoemsDb: studyDb,
        );

        await tester.pumpWidget(
          _wrapApp(
            const ImportPoemPage(
              initialDraft: ImportedWorkDraft(
                author: 'Robert Frost',
                language: 'en',
              ),
            ),
            poetry: poetry,
            study: study,
          ),
        );
        await tester.pumpAndSettle();

        final langSelector = tester.widget<SegmentedButton<String>>(
          find.byKey(const ValueKey('import-language-selector')),
        );
        expect(langSelector.selected, <String>{'en'});

        final modeSelector = tester.widget<SegmentedButton<Object>>(
          find.byKey(const ValueKey('import-mode-selector')),
        );
        expect(modeSelector.selected.single.toString(), contains('text'));

        final authorField = tester.widget<TextFormField>(
          find.byKey(const ValueKey('import-author-field')),
        );
        expect(authorField.controller?.text, 'Robert Frost');

        final titleField = tester.widget<TextFormField>(
          find.byKey(const ValueKey('import-title-field')),
        );
        expect(titleField.controller?.text, isEmpty);
      },
    );
  });

  group('HomePage missing poem copyright hint', () {
    late AppDatabase ruDb;
    late AppDatabase enDb;
    late StudyDatabase studyDb;
    late StudyRepository study;
    late PoetryRepository poetry;
    late AppPreferencesCubit prefs;
    late _MockResourceRepository resources;

    setUp(() async {
      ruDb = AppDatabase(NativeDatabase.memory());
      enDb = AppDatabase(NativeDatabase.memory());
      studyDb = StudyDatabase(NativeDatabase.memory());
      study = StudyRepository(studyDb);
      poetry = PoetryRepository.multi(
        {'ru': ruDb, 'en': enDb},
        userPoemsDb: studyDb,
      );
      prefs = AppPreferencesCubit();
      await prefs.load();
      resources = _MockResourceRepository();

      await _seedPoem(
        ruDb,
        id: 1,
        authorId: 1,
        title: 'Зимнее утро',
        author: 'Александр Пушкин',
        body: 'Мороз и солнце, день чудесный',
        language: 'ru',
      );
      await _seedPoem(
        enDb,
        id: 2,
        authorId: 2,
        title: 'The Raven',
        author: 'Edgar Allan Poe',
        body: 'Once upon a midnight dreary',
        language: 'en',
      );
    });

    tearDown(() async {
      await prefs.close();
      await studyDb.close();
      await ruDb.close();
      await enDb.close();
    });

    testWidgets(
      'shows footer on Poems/Authors with results, hidden in browse and '
      'Passages tab',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'ru', languages: ['ru', 'en']),
            poetry: poetry,
            study: study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();

        // Browse mode (empty query) has no footer.
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );

        await _setStatusAll(tester);

        // Search matching poem.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Зимнее',
        );
        await _waitForDebounce(tester);

        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );

        // Switch to Passages tab -> no footer and no copyright empty text.
        await tester.tap(find.byKey(const ValueKey('search-tab-passages')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('search-copyright-empty-text')),
          findsNothing,
        );

        // Search matching author -> Authors tab shows footer.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Пушкин',
        );
        await _waitForDebounce(tester);
        await tester.tap(find.byKey(const ValueKey('search-tab-authors')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'suppresses copyright hint while restrictive filter hides library '
      'matches, reveals after searching everywhere',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'ru', languages: ['ru', 'en']),
            poetry: poetry,
            study: study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();

        // Empty study auto-lands on All; switch to Due preset explicitly.
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_due')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Зимнее',
        );
        await _waitForDebounce(tester);

        expect(
          find.byKey(const ValueKey('search-fallback-library')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('search-copyright-empty-text')),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('search-fallback-library')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );

        // When nothing matches anywhere, even with default restrictive filter,
        // empty copyright hint appears.
        await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-status-due')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'НесуществующийСтих',
        );
        await _waitForDebounce(tester);

        expect(
          find.byKey(const ValueKey('search-copyright-empty-text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('search-copyright-empty-add')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'dismiss button hides footer permanently but preserves empty state hint',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'ru', languages: ['ru', 'en']),
            poetry: poetry,
            study: study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();
        await _setStatusAll(tester);

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Зимнее',
        );
        await _waitForDebounce(tester);

        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('search-copyright-footer-add')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ImportPoemPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(ImportPoemPage))).pop();
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('search-copyright-footer-dismiss')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );
        expect(prefs.state.searchCopyrightHintDismissed, isTrue);

        // Empty state still shows copyright explanation and Add button.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'НетТакогоСтиха',
        );
        await _waitForDebounce(tester);

        expect(
          find.byKey(const ValueKey('search-copyright-empty-text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('search-copyright-empty-add')),
          findsOneWidget,
        );

        // Empty Authors tab also shows the copyright explanation.
        await tester.tap(find.byKey(const ValueKey('search-tab-authors')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-copyright-empty-text')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'dismisses footer locally when AppPreferencesCubit is absent',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'ru', languages: ['ru', 'en']),
            poetry: poetry,
            study: study,
          ),
        );
        await tester.pumpAndSettle();
        await _setStatusAll(tester);

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Зимнее',
        );
        await _waitForDebounce(tester);
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('search-copyright-footer-dismiss')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'hides footer while VoiceSearchDock is open and shows it after stopping',
      (tester) async {
        when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(() => resources.isLanguageInstalled(any())).thenReturn(true);
        when(
          () => resources.isModulePresent(
            any(),
            isModel: any(named: 'isModel'),
          ),
        ).thenReturn(false);

        _FakeVoiceDriver? driver;
        await tester.pumpWidget(
          _wrapApp(
            HomePage(
              language: 'ru',
              languages: const ['ru'],
              voiceDriverFactory: ({required language, modelId}) {
                driver = _FakeVoiceDriver(language: language);
                return driver!;
              },
            ),
            poetry: poetry,
            study: study,
            prefs: prefs,
            resources: resources,
          ),
        );
        await tester.pumpAndSettle();
        await _setStatusAll(tester);

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Зимнее',
        );
        await _waitForDebounce(tester);
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );

        // Open voice search and emit a matching transcript -> footer stays
        // hidden while dock is open.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsOneWidget);
        expect(driver, isNotNull);
        await driver!.onTranscript('Зимнее');
        await _waitForDebounce(tester);
        expect(find.text('Зимнее утро'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );

        // Stop voice search keeping query -> footer returns.
        await tester.tap(
          find.byKey(const ValueKey('home-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Add prefills author filter and language without copying query, '
      'and clears query after save',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'en', languages: ['en']),
            poetry: poetry,
            study: study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();
        await _setStatusAll(tester);

        // Select author filter.
        await tester.tap(find.byKey(const ValueKey('filter-chip-author')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('author-picker-item-Edgar Allan Poe')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'MissingModernPoem',
        );
        await _waitForDebounce(tester);

        await tester.tap(
          find.byKey(const ValueKey('search-copyright-empty-add')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ImportPoemPage), findsOneWidget);
        final titleField = tester.widget<TextFormField>(
          find.byKey(const ValueKey('import-title-field')),
        );
        final authorField = tester.widget<TextFormField>(
          find.byKey(const ValueKey('import-author-field')),
        );
        final langSelector = tester.widget<SegmentedButton<String>>(
          find.byKey(const ValueKey('import-language-selector')),
        );
        expect(titleField.controller?.text, isEmpty);
        expect(authorField.controller?.text, 'Edgar Allan Poe');
        expect(langSelector.selected, <String>{'en'});

        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Annabel Lee',
        );
        await tester.enterText(
          find.byKey(const ValueKey('import-body-field')),
          'It was many and many a year ago',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();

        expect(find.byType(ReaderPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(ReaderPage))).pop();
        await tester.pumpAndSettle();

        final searchBar = tester.widget<SearchBar>(
          find.byKey(const ValueKey('home-search-input')),
        );
        expect(searchBar.controller?.text, isEmpty);
        expect(find.text('Annabel Lee'), findsOneWidget);
      },
    );
  });

  group('AuthorView missing poem copyright hint', () {
    late AppDatabase enDb;
    late StudyDatabase studyDb;
    late StudyRepository study;
    late PoetryRepository poetry;
    late AppPreferencesCubit prefs;

    setUp(() async {
      enDb = AppDatabase(NativeDatabase.memory());
      studyDb = StudyDatabase(NativeDatabase.memory());
      study = StudyRepository(studyDb);
      poetry = PoetryRepository(enDb, language: 'en', userPoemsDb: studyDb);
      prefs = AppPreferencesCubit();
      await prefs.load();

      await _seedPoem(
        enDb,
        id: 10,
        authorId: 10,
        title: 'The Raven',
        author: 'Edgar Allan Poe',
        body: 'Once upon a midnight dreary',
        language: 'en',
      );
    });

    tearDown(() async {
      await prefs.close();
      await studyDb.close();
      await enDb.close();
    });

    testWidgets(
      'shows footer with results, empty state with 0 results, hides when '
      'restrictive filter active, and prefills author on add',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            const AuthorPage(
              authorName: 'Edgar Allan Poe',
              activeLanguages: ['en'],
            ),
            poetry: poetry,
            study: study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();

        // No query -> no footer.
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );

        // Query with results -> footer visible.
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'Raven',
        );
        await _waitForDebounce(tester);
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );

        // Restrictive filter -> hint suppressed.
        await tester.tap(find.byKey(const ValueKey('filter-chip-source')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-source-my')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('search-copyright-empty-text')),
          findsNothing,
        );

        // Reset source filter to all -> hint returns.
        await tester.tap(find.byKey(const ValueKey('filter-chip-source')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-source-all')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );

        // Footer Add button opens ImportPoemPage with author prefilled.
        await tester.tap(
          find.byKey(const ValueKey('search-copyright-footer-add')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ImportPoemPage), findsOneWidget);
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('import-author-field')),
              )
              .controller
              ?.text,
          'Edgar Allan Poe',
        );
        Navigator.of(tester.element(find.byType(ImportPoemPage))).pop();
        await tester.pumpAndSettle();

        // Dismiss footer -> footer gone, empty state still explains copyright.
        await tester.tap(
          find.byKey(const ValueKey('search-copyright-footer-dismiss')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );

        // 0 results -> expanded empty state + add button.
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'EldoradoMissing',
        );
        await _waitForDebounce(tester);
        expect(
          find.byKey(const ValueKey('search-copyright-empty-text')),
          findsOneWidget,
        );
        final emptyAdd = find.byKey(
          const ValueKey('search-copyright-empty-add'),
        );
        await tester.ensureVisible(emptyAdd);
        await tester.pumpAndSettle();
        await tester.tap(emptyAdd);
        await tester.pumpAndSettle();

        expect(find.byType(ImportPoemPage), findsOneWidget);
        final titleField = tester.widget<TextFormField>(
          find.byKey(const ValueKey('import-title-field')),
        );
        final authorField = tester.widget<TextFormField>(
          find.byKey(const ValueKey('import-author-field')),
        );
        final langSelector = tester.widget<SegmentedButton<String>>(
          find.byKey(const ValueKey('import-language-selector')),
        );
        expect(titleField.controller?.text, isEmpty);
        expect(authorField.controller?.text, 'Edgar Allan Poe');
        expect(langSelector.selected, <String>{'en'});

        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Eldorado',
        );
        await tester.enterText(
          find.byKey(const ValueKey('import-body-field')),
          'Gaily bedight a gallant knight',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();

        expect(find.byType(ReaderPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(ReaderPage))).pop();
        await tester.pumpAndSettle();

        final searchBar = tester.widget<SearchBar>(
          find.byKey(const ValueKey('author-search-input')),
        );
        expect(searchBar.controller?.text, isEmpty);
        expect(find.text('Eldorado'), findsOneWidget);
      },
    );

    testWidgets(
      'dismisses footer locally when AppPreferencesCubit is absent',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            const AuthorPage(
              authorName: 'Edgar Allan Poe',
              activeLanguages: ['en'],
            ),
            poetry: poetry,
            study: study,
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'Raven',
        );
        await _waitForDebounce(tester);
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('search-copyright-footer-dismiss')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('search-copyright-footer')),
          findsNothing,
        );
      },
    );
  });
}
