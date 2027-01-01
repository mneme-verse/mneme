import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/import/share_intent_service.dart';
import 'package:mneme/features/import/text_file_picker_types.dart';
import 'package:mneme/features/import/url_importer.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';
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

    testWidgets(
      'edit mode shows reset warning dialog (cancel then confirm) and updates',
      (tester) async {
        const originalBody = 'First stanza words\n\nSecond stanza words';
        final created = await study.createUserPoem(
          title: 'Editable Work',
          body: originalBody,
          language: 'en',
        );
        final normalized = normalizeRecitationText(originalBody);
        await study.recordRecitation(
          poemKey: created.poemKey,
          normalizedText: normalized,
          feedback: [
            for (var i = 0; i < normalized.tokens.length; i++)
              (
                tokenIndex: i,
                verdict: WordVerdict.correct,
                heard: normalized.tokens[i].key,
              ),
          ],
          now: DateTime.utc(2026),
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
                      ImportPoemPage.route(editingPoem: created),
                    );
                  },
                  child: const Text('Edit'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Edit'));
        await tester.pumpAndSettle();

        // Edit mode opens in Blocks mode with FSRS progress badges.
        expect(
          find.byKey(const ValueKey('import-block-card-0')),
          findsOneWidget,
        );
        expect(find.text('Mastered'), findsNWidgets(2));

        await tester.enterText(
          find.byKey(const ValueKey('import-year-field')),
          '1830',
        );
        await tester.enterText(
          find.byKey(const ValueKey('import-block-input-0')),
          'Completely changed first',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        expect(find.text('Cancel'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(result, isNull);

        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('import-confirm-edit-reset')),
        );
        await tester.pumpAndSettle();

        expect(result, isA<ImportPoemSaved>());
        expect((result! as ImportPoemSaved).isEdit, isTrue);
        expect(result!.poem.year, '1830');
      },
    );

    testWidgets(
      'auto-loads initialUrl with loading indicator and handles URL errors',
      (tester) async {
        final completer = Completer<ImportedWorkDraft>();
        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: ImportPoemPage(
              initialUrl: 'https://example.com/auto',
              urlFetcher: (_) => completer.future,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        completer.complete(
          const ImportedWorkDraft(
            title: 'Auto Loaded',
            body: 'Auto loaded stanza',
            language: 'en',
            sourceUrl: 'https://example.com/auto',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(TextFormField, 'Auto Loaded'),
          findsOneWidget,
        );

        // CORS error
        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: ImportPoemPage(
              key: const ValueKey('cors'),
              isWeb: true,
              urlFetcher: (_) async => throw const UrlImportCorsException(),
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey('import-url-button')));
        await tester.pumpAndSettle();
        // Web CORS note shown inside URL dialog.
        expect(find.textContaining('CORS'), findsOneWidget);
        // Invalid URL via keyboard submit triggers inline error.
        await tester.enterText(
          find.byKey(const ValueKey('import-url-dialog-input')),
          'not-a-url',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(find.textContaining('http'), findsWidgets);
        // Cancel dismisses dialog.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Trigger CORS error snackbar.
        await tester.tap(find.byKey(const ValueKey('import-url-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-url-dialog-input')),
          'https://example.com/cors',
        );
        await tester.tap(find.byKey(const ValueKey('import-url-dialog-fetch')));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);

        // Generic URL error snackbar.
        ScaffoldMessenger.of(
          tester.element(find.byType(ImportPoemPage)),
        ).clearSnackBars();
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: ImportPoemPage(
              key: const ValueKey('generic-err'),
              urlFetcher: (_) async => throw const UrlImportException('boom'),
              filePicker: () async => throw Exception('bad file'),
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey('import-url-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-url-dialog-input')),
          'https://example.com/fail',
        );
        await tester.tap(find.byKey(const ValueKey('import-url-dialog-fetch')));
        await tester.pumpAndSettle();
        expect(find.textContaining('boom'), findsOneWidget);

        ScaffoldMessenger.of(
          tester.element(find.byType(ImportPoemPage)),
        ).clearSnackBars();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('import-file-button')));
        await tester.pumpAndSettle();
        expect(find.textContaining('bad file'), findsOneWidget);
      },
    );

    testWidgets(
      'handles clipboard paste (empty, URL, plain text) and form controls',
      (tester) async {
        String? clipboardText;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(SystemChannels.platform, (
                call,
              ) async {
                if (call.method == 'Clipboard.getData') {
                  return <String, Object?>{'text': clipboardText};
                }
                return null;
              });
        addTearDown(() {
          messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: ImportPoemPage(
              urlFetcher: (url) async => ImportedWorkDraft(
                title: 'From Clipboard URL',
                body: 'Clip URL body',
                language: 'en',
                sourceUrl: url,
              ),
            ),
          ),
        );

        // Empty clipboard
        clipboardText = '   ';
        await tester.tap(find.byKey(const ValueKey('import-paste-button')));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);

        // URL clipboard
        clipboardText = 'https://example.com/from-clip';
        await tester.tap(find.byKey(const ValueKey('import-paste-button')));
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(TextFormField, 'From Clipboard URL'),
          findsOneWidget,
        );

        // Plain text clipboard switches to Blocks mode.
        clipboardText = 'Я помню чудное мгновенье';
        await tester.tap(find.byKey(const ValueKey('import-paste-button')));
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(TextField, 'Я помню чудное мгновенье'),
          findsOneWidget,
        );

        // Switch to Text mode to exercise plain body field & validation.
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('import-mode-text')),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const ValueKey('import-mode-text')));
        await tester.pumpAndSettle();

        // Language segmented button override
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('import-language-selector')),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('English'));
        await tester.pump();

        // Pasting Cyrillic after manual override preserves English selection.
        clipboardText = 'Снова кириллица';
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('import-paste-button')),
          -100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const ValueKey('import-paste-button')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SegmentedButton<String>>(
                find.byKey(const ValueKey('import-language-selector')),
              )
              .selected,
          {'en'},
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('import-mode-text')),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const ValueKey('import-mode-text')));
        await tester.pumpAndSettle();

        // Punctuation-only body validation
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('import-body-field')),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(
          find.byKey(const ValueKey('import-body-field')),
          '!!! ---',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pump();
        expect(
          find.text('Enter some text containing at least one word'),
          findsOneWidget,
        );

        // Toggle add-to-study checkbox
        final addToStudy = find.byKey(const ValueKey('import-add-to-study'));
        await tester.scrollUntilVisible(
          addToStudy,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(addToStudy);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: addToStudy, matching: find.byType(Checkbox)),
        );
        await tester.pump();
        expect(
          tester.widget<CheckboxListTile>(addToStudy).value,
          isFalse,
        );
      },
    );

    testWidgets(
      'duplicate fallback without PoetryRepository supports cancel and copy',
      (tester) async {
        await study.createUserPoem(
          title: 'Existing Solo',
          body: 'Repeated duplicate text',
          language: 'en',
        );
        ImportPoemResult? result;
        await tester.pumpWidget(
          RepositoryProvider<StudyRepository>.value(
            value: study,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Builder(
                builder: (context) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () async {
                      result = await Navigator.of(context).push(
                        ImportPoemPage.route(
                          initialDraft: const ImportedWorkDraft(
                            title: 'Copy Solo',
                            body: 'Repeated duplicate text',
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
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(result, isNull);

        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('import-duplicate-save-copy')),
        );
        await tester.pumpAndSettle();

        expect(result, isA<ImportPoemSaved>());
        expect(result!.poem.title, 'Copy Solo');
      },
    );

    testWidgets(
      'block editor supports split, delete+undo, merge, trim+undo, add, '
      'validation, and 360px mobile layout without overflow',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: const ImportPoemPage(
              initialDraft: ImportedWorkDraft(
                title: 'Block Poem',
                body: 'Line A\nLine B\n\nStanza Two\n\nStanza Three',
                language: 'en',
                hiddenBlocks: [
                  HiddenImportBlock(
                    text: 'Top epigraph',
                    placement: HiddenBlockPlacement.top,
                  ),
                  HiddenImportBlock(
                    text: 'Bottom note',
                    placement: HiddenBlockPlacement.bottom,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Check zero overflow on 360px mobile screen & default Blocks mode.
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('import-block-card-2')),
          findsOneWidget,
        );

        // Split block 0 into two blocks.
        await tester.ensureVisible(
          find.byKey(const ValueKey('import-block-split-0')),
        );
        await tester.tap(find.byKey(const ValueKey('import-block-split-0')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-3')),
          findsOneWidget,
        );

        // Delete block 0 and undo via SnackBar.
        await tester.tap(find.byKey(const ValueKey('import-block-delete-0')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-3')),
          findsNothing,
        );
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-3')),
          findsOneWidget,
        );

        // Merge block 0 with next.
        await tester.tap(find.byKey(const ValueKey('import-block-menu-0')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Merge with next'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-3')),
          findsNothing,
        );

        // Merge block 1 with previous.
        await tester.ensureVisible(
          find.byKey(const ValueKey('import-block-menu-1')),
        );
        await tester.tap(find.byKey(const ValueKey('import-block-menu-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Merge with previous'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-2')),
          findsNothing,
        );

        // Add block between 0 and 1.
        await tester.ensureVisible(
          find.byKey(const ValueKey('import-block-add-between-0')),
        );
        await tester.tap(
          find.byKey(const ValueKey('import-block-add-between-0')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-2')),
          findsOneWidget,
        );

        // Trim above block 1 and undo.
        await tester.ensureVisible(
          find.byKey(const ValueKey('import-block-menu-1')),
        );
        await tester.tap(find.byKey(const ValueKey('import-block-menu-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove everything above'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-2')),
          findsNothing,
        );
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-2')),
          findsOneWidget,
        );

        // Trim below block 1 and undo.
        await tester.ensureVisible(
          find.byKey(const ValueKey('import-block-menu-1')),
        );
        await tester.tap(find.byKey(const ValueKey('import-block-menu-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove everything below'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-2')),
          findsNothing,
        );
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-2')),
          findsOneWidget,
        );

        // Add block at bottom.
        final addBottom = find.byKey(const ValueKey('import-block-add-bottom'));
        await tester.scrollUntilVisible(
          addBottom,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(addBottom);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-3')),
          findsOneWidget,
        );

        // Toggle hidden blocks drawer and restore both top & bottom blocks.
        final toggle = find.byKey(
          const ValueKey('import-hidden-blocks-toggle'),
        );
        await tester.scrollUntilVisible(
          toggle,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.text('Filtered from top'), findsOneWidget);
        expect(find.text('Filtered from bottom'), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(const ValueKey('import-hidden-block-restore-0')),
        );
        await tester.tap(
          find.byKey(const ValueKey('import-hidden-block-restore-0')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('import-hidden-block-restore-0')),
        );
        await tester.tap(
          find.byKey(const ValueKey('import-hidden-block-restore-0')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-hidden-blocks-toggle')),
          findsNothing,
        );
        expect(find.text('Top epigraph'), findsOneWidget);
        expect(find.text('Bottom note'), findsOneWidget);
      },
    );

    testWidgets(
      'blocks mode shows inline error when empty and URL dialog shows '
      'personal-use notice',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: const ImportPoemPage(),
          ),
        );

        // Verify URL dialog shows personal-use compliance note.
        await tester.tap(find.byKey(const ValueKey('import-url-button')));
        await tester.pumpAndSettle();
        expect(find.textContaining('personal study'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Switch empty manual entry into Blocks mode and validate error.
        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Empty Blocks',
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('import-mode-blocks')),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const ValueKey('import-mode-blocks')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pump();
        expect(
          find.text('Enter some text containing at least one word'),
          findsOneWidget,
        );

        // Add a block, type English text (auto-switches language ru -> en),
        // then split at a collapsed cursor selection.
        await tester.tap(find.byKey(const ValueKey('import-block-add-bottom')));
        await tester.pumpAndSettle();
        final blockInput = find.byKey(const ValueKey('import-block-input-0'));
        await tester.enterText(blockInput, 'Alpha Beta');
        await tester.pumpAndSettle();
        tester.widget<TextField>(blockInput).controller!.selection =
            const TextSelection.collapsed(offset: 5);
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('import-block-split-0')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('import-block-card-1')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<SegmentedButton<String>>(
                find.byKey(const ValueKey('import-language-selector')),
              )
              .selected,
          {'en'},
        );
      },
    );

    testWidgets(
      'edit mode renders mistake and learning FSRS badges on blocks',
      (tester) async {
        const body = 'First line\n\nSecond line\n\nThird line';
        final created = await study.createUserPoem(
          title: 'Badge Work',
          body: body,
          language: 'en',
        );
        final chunks = await study.chunksForPoem(created.poemKey);
        final nowMillis = DateTime.utc(2026).millisecondsSinceEpoch;
        await (studyDb.update(
          studyDb.studyChunks,
        )..where((t) => t.id.equals(chunks[0].id))).write(
          StudyChunksCompanion(
            status: const Value('mistake'),
            lastReviewMillis: Value(nowMillis),
          ),
        );
        await (studyDb.update(
          studyDb.studyChunks,
        )..where((t) => t.id.equals(chunks[1].id))).write(
          StudyChunksCompanion(
            status: const Value('unlearned'),
            lastReviewMillis: Value(nowMillis),
          ),
        );

        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: ImportPoemPage(editingPoem: created),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Needs review'), findsOneWidget);
        expect(find.text('In progress'), findsOneWidget);
      },
    );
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
      await tester.tap(find.byKey(const ValueKey('filter-chip-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('picker-option-status-all')));
      await tester.pumpAndSettle();
      final sourceChip = find.byKey(const ValueKey('filter-chip-source'));
      await tester.ensureVisible(sourceChip);
      await tester.tap(sourceChip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('picker-option-source-my')));
      await tester.pumpAndSettle();

      expect(find.text('My Custom Ode'), findsOneWidget);
      expect(find.byIcon(Icons.edit_note), findsOneWidget);
      expect(
        find.byKey(ValueKey('poem-tile-menu-${created.poemKey}')),
        findsOneWidget,
      );
    });

    testWidgets(
      'HomePage mobile supports empty import, + import, delete, '
      'and My filter',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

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

        // StudyView empty state import button
        await tester.tap(
          find.byKey(const ValueKey('study-empty-import-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ImportPoemPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Mobile app bar '+' import button -> save -> opens ReaderPage
        await tester.tap(find.byKey(const ValueKey('home-import-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Mobile Imported',
        );
        await tester.enterText(
          find.byKey(const ValueKey('import-body-field')),
          'Mobile stanza line',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);

        // Delete from mobile ReaderPage -> triggers onPoemDeleted
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-confirm-delete')));
        await tester.pumpAndSettle();
        expect(find.byType(HomePage), findsOneWidget);

        // Search mode 'My' filter via Source picker
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'query',
        );
        await tester.pumpAndSettle();
        final searchSourceChip = find.byKey(
          const ValueKey('filter-chip-source'),
        );
        await tester.ensureVisible(searchSourceChip);
        await tester.tap(searchSourceChip);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('picker-option-source-my')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'HomePage desktop supports + import, inline delete, '
      'and pendingShare variants',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var consumed = 0;
        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: HomePage(
              language: 'en',
              languages: const ['ru', 'en'],
              pendingShare: const SharedText(
                text: 'Shared plain poem text',
                subject: 'Shared Title',
              ),
              onPendingShareConsumed: () => consumed++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(consumed, 1);
        expect(find.byType(ImportPoemPage), findsOneWidget);
        expect(
          find.widgetWithText(TextFormField, 'Shared Title'),
          findsOneWidget,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Update with SharedFile via didUpdateWidget
        final fileShare = SharedFile(
          fileName: 'shared.txt',
          bytes: Uint8List.fromList(utf8.encode('Shared file body')),
        );
        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: HomePage(
              language: 'en',
              languages: const ['ru', 'en'],
              pendingShare: fileShare,
              onPendingShareConsumed: () => consumed++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(consumed, 2);
        expect(find.byType(ImportPoemPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Update with URL SharedText via didUpdateWidget
        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: HomePage(
              language: 'en',
              languages: const ['ru', 'en'],
              pendingShare: const SharedText(text: 'https://example.com/share'),
              onPendingShareConsumed: () => consumed++,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump();
        expect(consumed, 3);
        expect(find.byType(ImportPoemPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(ImportPoemPage))).pop();
        await tester.pumpAndSettle();

        // Desktop '+' import button -> saves and selects poem inline
        await tester.tap(find.byKey(const ValueKey('home-import-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Desktop Imported',
        );
        await tester.enterText(
          find.byKey(const ValueKey('import-body-field')),
          'Desktop stanza line',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-overflow-menu')),
          findsOneWidget,
        );

        // Delete inline poem on desktop
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-confirm-delete')));
        await tester.pumpAndSettle();

        // Import another poem on desktop so _selectedSearchPoem is set, then
        // resize to mobile, open via search result, and delete to clear it.
        await tester.tap(find.byKey(const ValueKey('home-import-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Resize Delete',
        );
        await tester.enterText(
          find.byKey(const ValueKey('import-body-field')),
          'Resize stanza line',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();

        tester.view.physicalSize = const Size(400, 800);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Resize Delete').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-confirm-delete')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'ReaderPage supports editing, cancel delete, '
      'and deleting without StudyRepository',
      (tester) async {
        final created = await study.createUserPoem(
          title: 'Temporary Verse',
          body: 'Soon to be removed',
          language: 'en',
        );
        var editedCallbackCount = 0;
        var studyCallbackCount = 0;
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
                        onPoemChanged: () => editedCallbackCount++,
                        onStudyChanged: () => studyCallbackCount++,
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

        expect(
          find.byKey(const ValueKey('reader-my-work-chip')),
          findsOneWidget,
        );

        // Edit custom poem via overflow menu
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-edit')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-title-field')),
          'Edited Verse',
        );
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        expect(editedCallbackCount, 1);
        expect(studyCallbackCount, 1);

        // Open delete dialog and cancel
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(deletedCallbackCount, 0);

        // Confirm delete
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-confirm-delete')));
        await tester.pumpAndSettle();

        expect(deletedCallbackCount, 1);
        expect(await poetry.getPoemByKey(created.poemKey), isNull);

        // Delete without StudyRepository in provider tree safely no-ops.
        final solo = await study.createUserPoem(
          title: 'Solo Reader',
          body: 'Line without study repo',
          language: 'en',
        );
        await tester.pumpWidget(
          RepositoryProvider<PoetryRepository>.value(
            value: poetry,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ReaderPage(
                poemId: solo.id,
                poemKey: solo.poemKey,
                language: solo.language,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-overflow-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-menu-delete')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-confirm-delete')),
          findsNothing,
        );
      },
    );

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

    testWidgets(
      'editing text in block mode triggers discard dialog on back',
      (tester) async {
        final created = await study.createUserPoem(
          title: 'Block Dirty Test',
          body: 'First line here\nSecond line here',
          language: 'en',
        );
        await tester.pumpWidget(
          _wrap(
            poetry: poetry,
            study: study,
            child: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      ImportPoemPage.route(editingPoem: created),
                    );
                  },
                  child: const Text('Open Edit'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Edit'));
        await tester.pumpAndSettle();

        // Edit text directly inside the first block without adding/removing.
        await tester.enterText(
          find.byKey(const ValueKey('import-block-input-0')),
          'First line modified\nSecond line here',
        );
        await tester.pumpAndSettle();

        // Attempt to pop via back button -> Discard dialog must appear.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Discard'), findsOneWidget);
      },
    );
  });
}
