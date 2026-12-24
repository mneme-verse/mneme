import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/import/text_file_picker_types.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

Widget _wrap({
  required Widget child,
  required PoetryRepository poetry,
  required StudyRepository study,
}) {
  return MultiRepositoryProvider(
    providers: [
      RepositoryProvider<PoetryRepository>.value(value: poetry),
      RepositoryProvider<StudyRepository>.value(value: study),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    ),
  );
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  group('ImportPoemPage', () {
    late StudyDatabase studyDb;
    late StudyRepository study;
    late PoetryRepository poetry;

    setUp(() {
      studyDb = StudyDatabase(NativeDatabase.memory());
      study = StudyRepository(studyDb);
      poetry = PoetryRepository.multi(
        const <String, AppDatabase>{},
        userPoemsDb: studyDb,
      );
    });

    tearDown(() async {
      await studyDb.close();
    });

    testWidgets('validates required fields, previews chunks, and saves work', (
      tester,
    ) async {
      ImportPoemResult? result;
      await tester.pumpWidget(
        _wrap(
          poetry: poetry,
          study: study,
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await Navigator.of(context).push(
                    ImportPoemPage.route(),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('import-save-button')));
      await tester.pump();
      expect(find.text('Enter a title'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('import-title-field')),
        'Test English Poem',
      );
      await tester.enterText(
        find.byKey(const ValueKey('import-body-field')),
        'Stanza one line\n\nStanza two line',
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('import-chunk-preview')),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(
        find.text('2 chunks (separated by blank lines)'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('import-save-button')));
      await tester.pumpAndSettle();

      expect(result, isA<ImportPoemSaved>());
      expect(result!.poem.language, 'en');
      expect(isUserPoemKey(result!.poem.poemKey), isTrue);
      expect(await study.isStudyingPoem(result!.poem.poemKey), isTrue);
    });

    testWidgets('imports draft from file picker and URL fetcher', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          poetry: poetry,
          study: study,
          child: ImportPoemPage(
            filePicker: () async => PickedTextFile(
              fileName: 'poem.md',
              bytes: Uint8List.fromList(
                utf8.encode('# From File\n\nFirst stanza\n\nSecond stanza'),
              ),
            ),
            urlFetcher: (url) async => const ImportedWorkDraft(
              title: 'From URL',
              author: 'Web Author',
              body: 'Fetched line one\nFetched line two',
              language: 'en',
              sourceUrl: 'https://example.com/poem',
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('import-file-button')));
      await tester.pumpAndSettle();
      expect(find.text('From File'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('import-url-button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('import-url-dialog-input')),
        'https://example.com/poem',
      );
      await tester.tap(find.byKey(const ValueKey('import-url-dialog-fetch')));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(TextFormField, 'From URL'),
        findsOneWidget,
      );
      expect(find.text('Web Author'), findsOneWidget);
    });

    testWidgets('shows duplicate warning with Open existing option', (
      tester,
    ) async {
      final existing = await study.createUserPoem(
        title: 'Original Poem',
        body: 'Same words repeated here',
        language: 'en',
      );
      ImportPoemResult? result;
      await tester.pumpWidget(
        _wrap(
          poetry: poetry,
          study: study,
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await Navigator.of(context).push(
                    ImportPoemPage.route(
                      initialDraft: const ImportedWorkDraft(
                        title: 'Copy Attempt',
                        body: 'Same words repeated here',
                        language: 'en',
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('import-save-button')));
      await tester.pumpAndSettle();

      expect(find.text('Similar text already exists'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('import-duplicate-open')));
      await tester.pumpAndSettle();

      expect(result, isA<ImportPoemOpenExisting>());
      expect(result!.poem.poemKey, existing.poemKey);
    });
  });

  group('HomePage, ReaderPage & Onboarding integration', () {
    late StudyDatabase studyDb;
    late StudyRepository study;
    late PoetryRepository poetry;

    setUp(() {
      studyDb = StudyDatabase(NativeDatabase.memory());
      study = StudyRepository(studyDb);
      poetry = PoetryRepository.multi(
        const <String, AppDatabase>{},
        userPoemsDb: studyDb,
      );
    });

    tearDown(() async {
      await studyDb.close();
    });

    testWidgets('HomePage My filter shows all custom works with empty query', (
      tester,
    ) async {
      final created = await study.createUserPoem(
        title: 'My Custom Ode',
        authorNames: 'Me',
        body: 'Lines written by the learner',
        language: 'en',
        addToStudy: false,
      );

      await tester.pumpWidget(
        _wrap(
          poetry: poetry,
          study: study,
          child: const HomePage(
            language: 'en',
            languages: ['ru', 'en'],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('home-import-button')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('study-filter-my')));
      await tester.pumpAndSettle();

      expect(find.text('My Custom Ode'), findsOneWidget);
      expect(
        find.byKey(ValueKey('poem-my-badge-${created.poemKey}')),
        findsOneWidget,
      );
    });

    testWidgets('ReaderPage supports deleting a user-imported work', (
      tester,
    ) async {
      final created = await study.createUserPoem(
        title: 'Temporary Verse',
        body: 'Soon to be removed',
        language: 'en',
      );
      var deletedCallbackCount = 0;

      await tester.pumpWidget(
        _wrap(
          poetry: poetry,
          study: study,
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    ReaderPage.route(
                      poemId: created.id,
                      poemKey: created.poemKey,
                      language: created.language,
                      onPoemDeleted: () => deletedCallbackCount++,
                    ),
                  );
                },
                child: const Text('Read'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Read'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('reader-my-work-chip')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader-menu-delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader-confirm-delete')));
      await tester.pumpAndSettle();

      expect(deletedCallbackCount, 1);
      expect(await poetry.getPoemByKey(created.poemKey), isNull);
    });

    testWidgets('Onboarding Skip completes with empty corpus languages', (
      tester,
    ) async {
      final resources = _MockResourceRepository();
      final manifest = _MockCorpusManifestClient();
      when(() => manifest.fetchManifest(retry: false))
          .thenThrow(Exception('offline'));
      List<String>? completedLanguages;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: OnboardingPage(
            resources: resources,
            manifestClient: manifest,
            onLanguagesCompleted: (langs) => completedLanguages = langs,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final skipButton = find.byKey(const ValueKey('onboarding-skip-button'));
      await tester.ensureVisible(skipButton);
      await tester.pumpAndSettle();
      await tester.tap(skipButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(completedLanguages, isNotNull);
      expect(completedLanguages, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('onboarding_completed'), isTrue);
      expect(prefs.getBool('corpus_skipped'), isTrue);
    });
  });
}
