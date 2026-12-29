import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('App', () {
    testWidgets('renders onboarding when nothing is installed', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final harness = _AppHarness();

      await tester.pumpWidget(harness.build());
      await tester.pumpAndSettle();

      expect(find.text('Select Language'), findsOneWidget);
      expect(
        harness.openedLanguages,
        isEmpty,
        reason: 'no database may open before onboarding completes',
      );
    });

    testWidgets('opens the stored language database on relaunch', (
      tester,
    ) async {
      final model = speechModelForLanguage('en');
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'en',
        'installed_corpus_version': corpusDataVersion,
        'installed_model_id': model.id,
        'installed_model_sha256': model.sha256,
      });
      final harness = _AppHarness()..installGateFiles(language: 'en');

      await tester.pumpWidget(harness.build());
      await tester.pumpAndSettle();

      expect(harness.openedLanguages, ['en']);
      expect(find.text('Select Language'), findsNothing);
    });

    testWidgets('returns to onboarding when resources are missing', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'en',
      });
      final harness = _AppHarness();

      await tester.pumpWidget(harness.build());
      await tester.pumpAndSettle();

      expect(find.text('Select Language'), findsOneWidget);
      expect(
        harness.openedLanguages,
        isEmpty,
        reason: 'missing resources must not open a database',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('onboarding_completed'), isFalse);
    });

    testWidgets('returns to onboarding after a corpus bump', (
      tester,
    ) async {
      final client = MockClient(
        (_) async => http.Response(
          json.encode({
            'version': corpusDataVersion,
            'packs': <String, Object?>{},
          }),
          200,
        ),
      );
      final model = speechModelForLanguage('en');
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'en',
        'installed_corpus_version': '0.0+0',
        'installed_model_id': model.id,
        'installed_model_sha256': model.sha256,
      });
      final harness = _AppHarness()..installGateFiles(language: 'en');

      await tester.pumpWidget(harness.build(client: client));
      await tester.pumpAndSettle();

      expect(find.text('Select Language'), findsOneWidget);
      expect(harness.openedLanguages, isEmpty);
    });

    testWidgets('opens Russian database when GigaAM-v4 is installed', (
      tester,
    ) async {
      final model = speechModelForLanguage('ru');
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'ru',
        'installed_corpus_version': corpusDataVersion,
        'installed_model_id': model.id,
        'installed_model_sha256': model.sha256,
      });
      final harness = _AppHarness()
        ..installGateFiles(language: 'ru', modelId: model.id);

      await tester.pumpWidget(harness.build());
      await tester.pumpAndSettle();

      expect(harness.openedLanguages, ['ru']);
      expect(find.text('Select Language'), findsNothing);
    });

    testWidgets('returns Russian user to onboarding when old model installed', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'ru',
        'installed_corpus_version': corpusDataVersion,
        'installed_model_id': 'legacy-speech-model',
        'installed_model_sha256': '0' * 64,
      });
      final harness = _AppHarness()
        ..installGateFiles(language: 'ru', modelId: russianSpeechModelId);

      await tester.pumpWidget(harness.build());
      await tester.pumpAndSettle();

      expect(find.text('Select Language'), findsOneWidget);
      expect(harness.openedLanguages, isEmpty);
    });

    testWidgets('passes speechModel override id through to HomePage', (
      tester,
    ) async {
      final overrideModel = speechModelForLanguage('en');
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'ru',
        'installed_corpus_version': corpusDataVersion,
        'installed_model_id': overrideModel.id,
        'installed_model_sha256': overrideModel.sha256,
      });
      final harness = _AppHarness()
        ..installGateFiles(language: 'ru', modelId: overrideModel.id);

      await tester.pumpWidget(harness.build(speechModel: overrideModel));
      await tester.pumpAndSettle();

      expect(harness.openedLanguages, ['ru']);
      final home = tester.widget<HomePage>(find.byType(HomePage));
      expect(home.speechModelId, overrideModel.id);
    });

    testWidgets(
      'opens selected alternative model and switches back in settings',
      (
        tester,
      ) async {
        final altModel = speechModelById(defaultSpeechModelId)!;
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'ru',
          'installed_corpus_version': corpusDataVersion,
          'installed_model_id': altModel.id,
          'installed_model_sha256': altModel.sha256,
          'selected_model_id': altModel.id,
        });
        final harness = _AppHarness()
          ..installGateFiles(language: 'ru', modelId: altModel.id);

        await tester.pumpWidget(harness.build());
        await tester.pumpAndSettle();

        expect(harness.openedLanguages, ['ru']);
        final home = tester.widget<HomePage>(find.byType(HomePage));
        expect(home.speechModelId, altModel.id);

        // Switch back to GigaAM v4 via SettingsPage to cover
        // _onSpeechModelChanged.
        File(
          '${harness.modelDir.path}/$russianSpeechModelId',
        ).writeAsStringSync('gate');
        File(
          '${harness.modelDir.path}/$sileroVadModelId',
        ).writeAsStringSync('gate');
        await tester.tap(find.byKey(const ValueKey('home-settings-button')));
        await tester.pumpAndSettle();
        final modelTile = find.byKey(
          const ValueKey('speech-model-$russianSpeechModelId'),
        );
        await tester.scrollUntilVisible(
          modelTile,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(modelTile);
        await tester.pumpAndSettle();
        await tester.tap(modelTile);
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();

        final updatedHome = tester.widget<HomePage>(find.byType(HomePage));
        expect(updatedHome.speechModelId, russianSpeechModelId);
      },
    );

    testWidgets('installs resources and opens the database on completion', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final packBytes = Uint8List.fromList(
        List<int>.generate(512, (i) => i % 251),
      );
      final modelBytes = Uint8List.fromList(
        List<int>.generate(256, (i) => 255 - (i % 251)),
      );
      final model = LockedResource(
        id: 'fake-model.gguf',
        url: 'https://example.test/fake-model.gguf',
        sha256: sha256.convert(modelBytes).toString(),
        sizeBytes: modelBytes.length,
      );
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == 'https://example.test/manifest.json') {
          return http.Response(
            jsonEncode({
              'en': {
                'file': 'en.db.gz',
                'sha256': sha256.convert(packBytes).toString(),
                'size': packBytes.length,
                'version': '1.0+2',
                'schema_version': 2,
              },
            }),
            200,
          );
        }
        if (url == 'https://example.test/en.db.gz') {
          return http.Response.bytes(packBytes, 200);
        }
        if (url == model.url) {
          return http.Response.bytes(modelBytes, 200);
        }
        return http.Response('not found', 404);
      });
      final harness = _AppHarness();

      await tester.pumpWidget(
        harness.build(speechModel: model, client: client),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('onboarding-continue-button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('onboarding-continue-button')),
      );
      // Installs use real filesystem I/O, which needs real time between
      // frames inside widget tests.
      for (var i = 0; i < 30 && harness.openedLanguages.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(harness.openedLanguages, ['en']);
      expect(find.text('Select Language'), findsNothing);
    });

    testWidgets(
      'restores selected speech model on web gate relaunch',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'ru',
          'installed_corpus_version': corpusDataVersion,
          'installed_model_id': webSpeechModelResource.id,
          'installed_model_sha256': webSpeechModelResource.sha256,
          selectedSpeechModelPrefKey: defaultSpeechModelId,
        });
        final harness = _AppHarness()
          ..installGateFiles(
            language: 'ru',
            modelId: webSpeechModelResource.id,
          );

        await tester.pumpWidget(
          harness.build(speechModel: webSpeechModelResource),
        );
        await tester.pumpAndSettle();

        expect(harness.openedLanguages, ['ru']);
        expect(find.text('Select Language'), findsNothing);
        final home = tester.widget<HomePage>(find.byType(HomePage));
        expect(home.speechModelId, defaultSpeechModelId);
      },
    );

    testWidgets(
      'stays past onboarding on web relaunch without speech gate file',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          'selected_languages': ['en'],
          'installed_corpus_version': corpusDataVersion,
          'speech_model_deferred': true,
        });
        final harness = _AppHarness();
        File('${harness.corpusDir.path}/en.db.gz').writeAsStringSync('gate');

        await tester.pumpWidget(
          harness.build(speechModel: webSpeechModelResource),
        );
        await tester.pumpAndSettle();

        expect(harness.openedLanguages, ['en']);
        expect(find.text('Select Language'), findsNothing);
      },
    );

    testWidgets(
      'web onboarding opens with language default model instead of gate id',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final packBytes = Uint8List.fromList(
          List<int>.generate(256, (i) => i % 251),
        );
        final client = MockClient((request) async {
          final url = request.url.toString();
          if (url == 'https://example.test/manifest.json') {
            return http.Response(
              jsonEncode({
                'en': {
                  'file': 'en.db.gz',
                  'sha256': sha256.convert(packBytes).toString(),
                  'size': packBytes.length,
                  'version': '1.0+2',
                  'schema_version': 2,
                },
              }),
              200,
            );
          }
          if (url == 'https://example.test/en.db.gz') {
            return http.Response.bytes(packBytes, 200);
          }
          if (url == webSpeechModelResource.url) {
            return http.Response.bytes(Uint8List(1), 200);
          }
          return http.Response('not found', 404);
        });
        final harness = _AppHarness();
        await tester.pumpWidget(
          harness.buildWithResources(
            resources: _WebGateResourceRepository(
              modelDir: harness.modelDir,
              corpusDir: harness.corpusDir,
              client: client,
            ),
            speechModel: webSpeechModelResource,
            client: client,
          ),
        );
        await tester.pumpAndSettle();
        final continueBtn = find.byKey(
          const ValueKey('onboarding-continue-button'),
        );
        await tester.ensureVisible(continueBtn);
        await tester.tap(continueBtn);
        for (var i = 0; i < 30 && harness.openedLanguages.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(harness.openedLanguages, ['en']);
        final home = tester.widget<HomePage>(find.byType(HomePage));
        expect(home.speechModelId, speechModelIdForLanguage('en'));
      },
    );

    testWidgets('shows SnackBar when a background download completes', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ftsBytes = Uint8List.fromList(List<int>.generate(64, (i) => i));
      final ftsSha = sha256.convert(ftsBytes).toString();
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'ru',
        'selected_languages': ['ru'],
        'installed_corpus_version': corpusDataVersion,
        'installed_corpus_version_ru': corpusDataVersion,
        'speech_model_deferred': true,
      });
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url.endsWith('manifest.json')) {
          return http.Response(
            jsonEncode({
              'ru': {
                'file': 'ru.db.gz',
                'sha256': ftsSha,
                'size': 64,
                'version': corpusDataVersion,
                'schema_version': 8,
                'modules': {
                  'fts': {
                    'file': 'ru.fts.db.gz',
                    'sha256': ftsSha,
                    'size': ftsBytes.length,
                  },
                },
              },
            }),
            200,
          );
        }
        if (url.endsWith('ru.fts.db.gz')) {
          return http.Response.bytes(ftsBytes, 200);
        }
        return http.Response('not found', 404);
      });
      final harness = _AppHarness()..installGateFiles(language: 'ru');
      final resources = ResourceRepository(
        modelDir: harness.modelDir,
        corpusDir: harness.corpusDir,
        client: client,
      );
      await tester.pumpWidget(
        harness.buildWithResources(resources: resources, client: client),
      );
      await tester.pumpAndSettle();

      final homeCtx = tester.element(find.byType(HomePage));
      final manager = homeCtx.read<DownloadManagerCubit>();
      final ok = await tester.runAsync(() => manager.enqueueFts('ru'));
      expect(ok, isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final snackFinder = find.byType(SnackBar);
      expect(snackFinder, findsOneWidget);
      final snackBar = tester.widget<SnackBar>(snackFinder);
      expect(snackBar.behavior, SnackBarBehavior.floating);
      expect(snackBar.width, 480);

      final theme = Theme.of(homeCtx);
      final material = tester.widget<Material>(
        find.descendant(of: snackFinder, matching: find.byType(Material)).first,
      );
      expect(material.color, theme.colorScheme.surfaceContainerHigh);

      final icon = tester.widget<Icon>(
        find.descendant(
          of: snackFinder,
          matching: find.byIcon(Icons.check_circle_outline),
        ),
      );
      expect(icon.color, MnemeSemanticColors.of(homeCtx).success);
      expect(
        find.descendant(
          of: snackFinder,
          matching: find.text('Ready: Full-text search (Русский)'),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      'styles completion SnackBar on narrow mobile Classic Dark viewport',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ftsBytes = Uint8List.fromList(List<int>.generate(64, (i) => i));
        final ftsSha = sha256.convert(ftsBytes).toString();
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'ru',
          'selected_languages': ['ru'],
          'installed_corpus_version': corpusDataVersion,
          'installed_corpus_version_ru': corpusDataVersion,
          'speech_model_deferred': true,
          'theme_mode': 'dark',
          'theme_style': 'classic',
        });
        final client = MockClient((request) async {
          final url = request.url.toString();
          if (url.endsWith('manifest.json')) {
            return http.Response(
              jsonEncode({
                'ru': {
                  'file': 'ru.db.gz',
                  'sha256': ftsSha,
                  'size': 64,
                  'version': corpusDataVersion,
                  'schema_version': 8,
                  'modules': {
                    'fts': {
                      'file': 'ru.fts.db.gz',
                      'sha256': ftsSha,
                      'size': ftsBytes.length,
                    },
                  },
                },
              }),
              200,
            );
          }
          if (url.endsWith('ru.fts.db.gz')) {
            return http.Response.bytes(ftsBytes, 200);
          }
          return http.Response('not found', 404);
        });
        final harness = _AppHarness()..installGateFiles(language: 'ru');
        final resources = ResourceRepository(
          modelDir: harness.modelDir,
          corpusDir: harness.corpusDir,
          client: client,
        );
        await tester.pumpWidget(
          harness.buildWithResources(resources: resources, client: client),
        );
        await tester.pumpAndSettle();

        final homeCtx = tester.element(find.byType(HomePage));
        final manager = homeCtx.read<DownloadManagerCubit>();
        final ok = await tester.runAsync(() => manager.enqueueFts('ru'));
        expect(ok, isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final snackFinder = find.byType(SnackBar);
        expect(snackFinder, findsOneWidget);
        final snackBar = tester.widget<SnackBar>(snackFinder);
        expect(snackBar.behavior, SnackBarBehavior.floating);
        expect(snackBar.width, isNull);

        final material = tester.widget<Material>(
          find
              .descendant(of: snackFinder, matching: find.byType(Material))
              .first,
        );
        expect(material.color, const Color(0xFF332A22));

        final icon = tester.widget<Icon>(
          find.descendant(
            of: snackFinder,
            matching: find.byIcon(Icons.check_circle_outline),
          ),
        );
        expect(icon.color, const Color(0xFF8CC99E));
        expect(
          find.descendant(
            of: snackFinder,
            matching: find.text('Ready: Full-text search (Русский)'),
          ),
          findsOneWidget,
        );
      },
    );
    testWidgets('opens default study connection when no opener is supplied', (
      tester,
    ) async {
      final docs = Directory.systemTemp.createTempSync('mneme-app-study');
      addTearDown(() => docs.deleteSync(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => docs.path,
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              null,
            ),
      );
      final model = speechModelForLanguage('en');
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'en',
        'installed_corpus_version': corpusDataVersion,
        'installed_model_id': model.id,
        'installed_model_sha256': model.sha256,
      });
      final harness = _AppHarness()..installGateFiles(language: 'en');
      await tester.pumpWidget(harness.build(useDefaultStudyOpener: true));
      await tester.pump();
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(HomePage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
    });

    testWidgets(
      'prepares, exposes, and disposes Phonemizer from phonemizerOpener',
      (tester) async {
        final model = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          'installed_corpus_version': corpusDataVersion,
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });
        final phonemizer = _FakePhonemizer();
        final harness = _AppHarness()..installGateFiles(language: 'en');

        await tester.pumpWidget(
          harness.build(phonemizerOpener: () => phonemizer),
        );
        await tester.pumpAndSettle();

        expect(phonemizer.prepareCalls, 1);
        final homeContext = tester.element(find.byType(HomePage));
        expect(homeContext.read<Phonemizer>(), same(phonemizer));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(phonemizer.disposeCalls, 1);
      },
    );

    testWidgets(
      'restores corpus-free mode and delivers/clears initial share payload',
      (tester) async {
        const importChannel = MethodChannel(
          'io.github.mneme_verse.mneme/import',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(importChannel, (call) async {
                if (call.method == 'getInitialShare') {
                  return <String, Object?>{
                    'kind': 'text',
                    'text': 'Shared verse text',
                    'subject': 'Shared Subject',
                  };
                }
                return null;
              });
        addTearDown(() {
          messenger.setMockMethodCallHandler(importChannel, null);
        });

        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'corpus_skipped': true,
        });
        final harness = _AppHarness();

        await tester.pumpWidget(harness.build());
        await tester.pumpAndSettle();

        expect(harness.openedLanguages, isEmpty);
        expect(find.byType(HomePage, skipOffstage: false), findsOneWidget);
        expect(
          find.widgetWithText(TextFormField, 'Shared Subject'),
          findsOneWidget,
        );
        Navigator.of(
          tester.element(find.widgetWithText(TextFormField, 'Shared Subject')),
        ).pop();
        await tester.pumpAndSettle();
        expect(find.byType(HomePage), findsOneWidget);
      },
    );

    testWidgets(
      'skipping onboarding initializes speech models for corpus-free mode',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final harness = _AppHarness();

        await tester.pumpWidget(harness.build());
        await tester.pumpAndSettle();

        final skipButton = find.byKey(const ValueKey('onboarding-skip-button'));
        await tester.ensureVisible(skipButton);
        await tester.pumpAndSettle();
        await tester.tap(skipButton);
        await tester.pumpAndSettle();

        expect(harness.openedLanguages, isEmpty);
        expect(find.byType(HomePage), findsOneWidget);
      },
    );

    testWidgets(
      'enabling a second language in settings resolves its default model id',
      (tester) async {
        final model = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          'installed_corpus_version': corpusDataVersion,
          installedCorpusVersionPrefKeyForLanguage('en'): corpusDataVersion,
          installedCorpusVersionPrefKeyForLanguage('ru'): corpusDataVersion,
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });
        final harness = _AppHarness()
          ..installGateFiles(language: 'en')
          ..installGateFiles(
            language: 'ru',
            modelId: russianSpeechModelId,
          );

        await tester.pumpWidget(harness.build());
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('home-settings-button')));
        await tester.pumpAndSettle();
        final ruCheckbox = find.byKey(const ValueKey('settings-lang-check-ru'));
        await tester.scrollUntilVisible(
          ruCheckbox,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(ruCheckbox);
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();

        final home = tester.widget<HomePage>(find.byType(HomePage));
        expect(home.languages, containsAll(['en', 'ru']));
      },
    );

    testWidgets(
      'corpus bump purges stale packs and modules and restores selected '
      'languages in onboarding',
      (tester) async {
        final model = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          selectedLanguagesPrefKey: ['en'],
          'installed_corpus_version': '0.0+0',
          installedCorpusVersionPrefKeyForLanguage('en'): '0.0+0',
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });
        final harness = _AppHarness()..installGateFiles(language: 'en');
        final staleCatalog = File('${harness.corpusDir.path}/en.catalog.db.gz')
          ..writeAsStringSync('stale-catalog');
        final staleFts = File('${harness.corpusDir.path}/en.fts.db.gz')
          ..writeAsStringSync('stale-fts');
        final staleVec = File('${harness.corpusDir.path}/en.vec.bin.gz')
          ..writeAsStringSync('stale-vec');
        final staleFull = File('${harness.corpusDir.path}/en.db.gz');

        final client = MockClient(
          (_) async => http.Response(
            json.encode({
              'version': corpusDataVersion,
              'packs': <String, Object?>{},
            }),
            200,
          ),
        );
        await tester.pumpWidget(harness.build(client: client));
        await tester.pumpAndSettle();

        expect(find.text('Select Language'), findsOneWidget);
        expect(staleFull.existsSync(), isFalse);
        expect(staleCatalog.existsSync(), isFalse);
        expect(staleFts.existsSync(), isFalse);
        expect(staleVec.existsSync(), isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('en')),
          isNull,
        );
        expect(find.text('Continue (1)'), findsOneWidget);
      },
    );

    testWidgets(
      'corpus bump keeps packs and modules unchanged in the new release '
      'and removes only changed ones',
      (tester) async {
        final model = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          selectedLanguagesPrefKey: ['en'],
          'installed_corpus_version': '0.0+0',
          installedCorpusVersionPrefKeyForLanguage('en'): '0.0+0',
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });
        final catalogBytes = utf8.encode('en-catalog-unchanged');
        final ftsBytes = utf8.encode('en-fts-unchanged');
        final newVecBytes = utf8.encode('en-vec-new');
        final harness = _AppHarness()..installGateFiles(language: 'en');
        // Catalog-based install: only the catalog pack is present.
        File('${harness.corpusDir.path}/en.db.gz').deleteSync();
        final catalog = File('${harness.corpusDir.path}/en.catalog.db.gz')
          ..writeAsBytesSync(catalogBytes);
        final fts = File('${harness.corpusDir.path}/en.fts.db.gz')
          ..writeAsBytesSync(ftsBytes);
        final staleVec = File('${harness.corpusDir.path}/en.vec.bin.gz')
          ..writeAsStringSync('en-vec-old');
        final manifestJson = json.encode({
          'en': {
            'file': 'en.db.gz',
            'size': 1,
            'sha256': sha256.convert(utf8.encode('en-full')).toString(),
            'version': corpusDataVersion,
            'schema_version': 3,
            'modules': {
              'catalog': {
                'file': 'en.catalog.db.gz',
                'size': catalogBytes.length,
                'sha256': sha256.convert(catalogBytes).toString(),
              },
              'fts': {
                'file': 'en.fts.db.gz',
                'size': ftsBytes.length,
                'sha256': sha256.convert(ftsBytes).toString(),
              },
              'vectors': {
                'file': 'en.vec.bin.gz',
                'size': newVecBytes.length,
                'sha256': sha256.convert(newVecBytes).toString(),
                'model_id': defaultEmbeddingModelId,
                'dims': 32,
              },
            },
          },
        });
        final requested = <String>[];
        final client = MockClient((req) async {
          requested.add(req.url.path);
          if (req.url.path.endsWith('manifest.json')) {
            return http.Response(manifestJson, 200);
          }
          return http.Response('not found', 404);
        });

        await tester.pumpWidget(harness.build(client: client));
        await _pumpWithIoUntil(
          tester,
          () => find.byType(HomePage).evaluate().isNotEmpty,
        );

        expect(find.text('Select Language'), findsNothing);
        expect(find.byType(HomePage), findsOneWidget);
        expect(catalog.existsSync(), isTrue);
        expect(fts.existsSync(), isTrue);
        expect(staleVec.existsSync(), isFalse);
        expect(
          requested.where((path) => !path.endsWith('manifest.json')),
          isEmpty,
        );
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('installed_corpus_version'), corpusDataVersion);
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('en')),
          corpusDataVersion,
        );
      },
    );

    testWidgets(
      'self-heals mismatched packs and modules against manifest when '
      'per-language version is missing',
      (tester) async {
        final ruCatalogBytes = utf8.encode('ru-v12-catalog');
        final enCatalogBytes = utf8.encode('en-v12-catalog');
        final ruFullBytes = utf8.encode('ru-v12-full');
        final enFullBytes = utf8.encode('en-v12-full');
        final ruFtsBytes = utf8.encode('ru-v12-fts');
        final ruVecBytes = utf8.encode('ru-v12-vec');
        final manifestJson = json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'size': ruFullBytes.length,
            'sha256': sha256.convert(ruFullBytes).toString(),
            'version': corpusDataVersion,
            'schema_version': 3,
            'modules': {
              'catalog': {
                'file': 'ru.catalog.db.gz',
                'size': ruCatalogBytes.length,
                'sha256': sha256.convert(ruCatalogBytes).toString(),
              },
              'fts': {
                'file': 'ru.fts.db.gz',
                'size': ruFtsBytes.length,
                'sha256': sha256.convert(ruFtsBytes).toString(),
              },
              'vectors': {
                'file': 'ru.vec.bin.gz',
                'size': ruVecBytes.length,
                'sha256': sha256.convert(ruVecBytes).toString(),
                'model_id': defaultEmbeddingModelId,
                'dims': 32,
              },
            },
          },
          'en': {
            'file': 'en.db.gz',
            'size': enFullBytes.length,
            'sha256': sha256.convert(enFullBytes).toString(),
            'version': corpusDataVersion,
            'schema_version': 3,
            'modules': {
              'catalog': {
                'file': 'en.catalog.db.gz',
                'size': enCatalogBytes.length,
                'sha256': sha256.convert(enCatalogBytes).toString(),
              },
            },
          },
        });
        final client = MockClient((req) async {
          if (req.url.path.endsWith('manifest.json')) {
            return http.Response(manifestJson, 200);
          }
          if (req.url.path.endsWith('en.catalog.db.gz')) {
            return http.Response.bytes(enCatalogBytes, 200);
          }
          return http.Response('not found', 404);
        });

        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'ru',
          selectedLanguagesPrefKey: ['ru', 'en'],
          'installed_corpus_version': corpusDataVersion,
          'speech_model_deferred': true,
        });
        final harness = _AppHarness();
        final ruCatalog = File('${harness.corpusDir.path}/ru.catalog.db.gz')
          ..writeAsBytesSync(ruCatalogBytes);
        final staleRuFull = File('${harness.corpusDir.path}/ru.db.gz')
          ..writeAsStringSync('stale-ru-full');
        final staleEnCatalog = File(
          '${harness.corpusDir.path}/en.catalog.db.gz',
        )..writeAsStringSync('stale-en-catalog');
        final staleRuFts = File('${harness.corpusDir.path}/ru.fts.db.gz')
          ..writeAsStringSync('stale-ru-fts');
        final staleRuVec = File('${harness.corpusDir.path}/ru.vec.bin.gz')
          ..writeAsStringSync('stale-ru-vec');
        final staleEnFts = File('${harness.corpusDir.path}/en.fts.db.gz')
          ..writeAsStringSync('stale-en-fts');
        final staleEnVec = File('${harness.corpusDir.path}/en.vec.bin.gz')
          ..writeAsStringSync('stale-en-vec');

        await tester.pumpWidget(harness.build(client: client));
        for (
          var i = 0;
          i < 40 && find.text('Select Language').evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.text('Select Language'), findsOneWidget);
        expect(ruCatalog.existsSync(), isTrue);
        expect(staleRuFull.existsSync(), isFalse);
        expect(staleEnCatalog.existsSync(), isFalse);
        expect(staleRuFts.existsSync(), isFalse);
        expect(staleRuVec.existsSync(), isFalse);
        expect(staleEnFts.existsSync(), isFalse);
        expect(staleEnVec.existsSync(), isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('ru')),
          corpusDataVersion,
        );
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('en')),
          isNull,
        );
      },
    );

    testWidgets(
      'toggleLanguage reinstalls stale pack, removes alternate pack, and '
      'stamps per-language version',
      (tester) async {
        final enCatalogBytes = utf8.encode('en-v12-catalog');
        final enFullBytes = utf8.encode('en-v12-full');
        final ruFullBytes = utf8.encode('ru-v12-full');
        final manifestJson = json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'size': ruFullBytes.length,
            'sha256': sha256.convert(ruFullBytes).toString(),
            'version': corpusDataVersion,
            'schema_version': 3,
          },
          'en': {
            'file': 'en.db.gz',
            'size': enFullBytes.length,
            'sha256': sha256.convert(enFullBytes).toString(),
            'version': corpusDataVersion,
            'schema_version': 3,
            'modules': {
              'catalog': {
                'file': 'en.catalog.db.gz',
                'size': enCatalogBytes.length,
                'sha256': sha256.convert(enCatalogBytes).toString(),
              },
            },
          },
        });
        final client = MockClient((req) async {
          if (req.url.path.endsWith('manifest.json')) {
            return http.Response(manifestJson, 200);
          }
          if (req.url.path.endsWith('en.catalog.db.gz')) {
            return http.Response.bytes(enCatalogBytes, 200);
          }
          return http.Response('not found', 404);
        });

        final ruModel = speechModelForLanguage('ru');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'ru',
          selectedLanguagesPrefKey: ['ru'],
          'installed_corpus_version': corpusDataVersion,
          installedCorpusVersionPrefKeyForLanguage('ru'): corpusDataVersion,
          'installed_model_id': ruModel.id,
          'installed_model_sha256': ruModel.sha256,
        });
        final harness = _AppHarness()
          ..installGateFiles(language: 'ru', modelId: ruModel.id);
        final staleEnFull = File('${harness.corpusDir.path}/en.db.gz')
          ..writeAsStringSync('stale-en-full');
        final enCatalog = File('${harness.corpusDir.path}/en.catalog.db.gz')
          ..writeAsStringSync('stale-en-catalog');

        await tester.pumpWidget(harness.build(client: client));
        await tester.pumpAndSettle();
        final home = tester.widget<HomePage>(find.byType(HomePage));
        await tester.runAsync(
          () => home.onToggleLanguage!('en', enabled: true),
        );
        await tester.pumpAndSettle();

        expect(enCatalog.readAsBytesSync(), enCatalogBytes);
        expect(staleEnFull.existsSync(), isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('en')),
          corpusDataVersion,
        );
      },
    );

    testWidgets(
      'keeps active app open when manifest verification fails offline',
      (tester) async {
        final client = MockClient((_) async => http.Response('offline', 503));
        final model = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          'installed_corpus_version': corpusDataVersion,
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });
        final harness = _AppHarness()..installGateFiles(language: 'en');

        await tester.pumpWidget(harness.build(client: client));
        await tester.pumpAndSettle();

        expect(find.byType(HomePage), findsOneWidget);
        expect(harness.openedLanguages, ['en']);
      },
    );

    testWidgets(
      'keeps installed corpus open when corpus version bumped while offline',
      (tester) async {
        final client = MockClient((_) async => http.Response('offline', 503));
        final model = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          'installed_corpus_version': '0.0+0',
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });
        final harness = _AppHarness()..installGateFiles(language: 'en');

        await tester.pumpWidget(harness.build(client: client));
        await tester.pumpAndSettle();

        expect(find.byType(HomePage), findsOneWidget);
        expect(harness.openedLanguages, ['en']);
        expect(
          File('${harness.corpusDir.path}/en.db.gz').existsSync(),
          isTrue,
        );
      },
    );

    testWidgets(
      'purges leftover modules on offline corpus bump with nothing installed',
      (tester) async {
        final client = MockClient((_) async => http.Response('offline', 503));
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          selectedLanguagesPrefKey: ['en'],
          'installed_corpus_version': '0.0+0',
          installedCorpusVersionPrefKeyForLanguage('en'): '0.0+0',
        });
        final harness = _AppHarness();
        final staleFts = File('${harness.corpusDir.path}/en.fts.db.gz')
          ..writeAsStringSync('stale-fts');

        await tester.pumpWidget(harness.build(client: client));
        await tester.pumpAndSettle();

        expect(find.text('Select Language'), findsOneWidget);
        expect(staleFts.existsSync(), isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('en')),
          isNull,
        );
      },
    );

    testWidgets(
      'opens home when installed version matches dynamically discovered latest',
      (tester) async {
        final client = MockClient((req) async {
          if (req.url.path == '/latest.json') {
            return http.Response(
              json.encode({
                'version': '1.0+99',
                'tag': 'data-v1.0+99',
                'schema_version': 6,
              }),
              200,
            );
          }
          return http.Response('not found', 404);
        });
        final model = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          'installed_corpus_version': '1.0+99',
          installedCorpusVersionPrefKeyForLanguage('en'): '1.0+99',
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });
        final harness = _AppHarness()..installGateFiles(language: 'en');

        await tester.pumpWidget(
          harness.build(
            client: client,
            manifestUrl: 'https://example.test/$corpusReleaseTag/manifest.json',
            latestUrl: 'https://example.test/latest.json',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(HomePage), findsOneWidget);
        expect(harness.openedLanguages, ['en']);
      },
    );

    testWidgets(
      'returns to onboarding when latest.json advances and manifest reachable',
      (tester) async {
        final enBytes = utf8.encode('en-v99');
        final client = MockClient((req) async {
          if (req.url.path == '/latest.json') {
            return http.Response(
              json.encode({
                'version': '1.0+99',
                'tag': 'data-v1.0+99',
                'schema_version': 6,
              }),
              200,
            );
          }
          if (req.url.path == '/data-v1.0+99/manifest.json') {
            return http.Response(
              json.encode({
                'en': {
                  'file': 'en.db.gz',
                  'size': enBytes.length,
                  'sha256': sha256.convert(enBytes).toString(),
                  'version': '1.0+99',
                  'schema_version': 6,
                },
              }),
              200,
            );
          }
          return http.Response('not found', 404);
        });
        final model = speechModelForLanguage('en');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          'installed_corpus_version': corpusDataVersion,
          installedCorpusVersionPrefKeyForLanguage('en'): corpusDataVersion,
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });
        final harness = _AppHarness()..installGateFiles(language: 'en');

        await tester.pumpWidget(
          harness.build(
            client: client,
            manifestUrl: 'https://example.test/$corpusReleaseTag/manifest.json',
            latestUrl: 'https://example.test/latest.json',
          ),
        );
        await _pumpWithIoUntil(
          tester,
          () => find.text('Select Language').evaluate().isNotEmpty,
        );

        expect(find.text('Select Language'), findsOneWidget);
        expect(harness.openedLanguages, isEmpty);
      },
    );

    testWidgets(
      'toggleLanguage stamps dynamically discovered corpus version',
      (tester) async {
        final enBytes = utf8.encode('en-dynamic-99');
        final ruBytes = utf8.encode('ru-dynamic-99');
        final manifestJson = json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'size': ruBytes.length,
            'sha256': sha256.convert(ruBytes).toString(),
            'version': '1.0+99',
            'schema_version': 6,
          },
          'en': {
            'file': 'en.db.gz',
            'size': enBytes.length,
            'sha256': sha256.convert(enBytes).toString(),
            'version': '1.0+99',
            'schema_version': 6,
          },
        });
        final client = MockClient((req) async {
          if (req.url.path == '/latest.json') {
            return http.Response(
              json.encode({
                'version': '1.0+99',
                'tag': 'data-v1.0+99',
                'schema_version': 6,
              }),
              200,
            );
          }
          if (req.url.path == '/data-v1.0+99/manifest.json') {
            return http.Response(manifestJson, 200);
          }
          if (req.url.path == '/data-v1.0+99/en.db.gz') {
            return http.Response.bytes(enBytes, 200);
          }
          return http.Response('not found', 404);
        });
        final ruModel = speechModelForLanguage('ru');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'ru',
          selectedLanguagesPrefKey: ['ru'],
          'installed_corpus_version': '1.0+99',
          installedCorpusVersionPrefKeyForLanguage('ru'): '1.0+99',
          'installed_model_id': ruModel.id,
          'installed_model_sha256': ruModel.sha256,
        });
        final harness = _AppHarness()
          ..installGateFiles(language: 'ru', modelId: ruModel.id);

        await tester.pumpWidget(
          harness.build(
            client: client,
            manifestUrl: 'https://example.test/$corpusReleaseTag/manifest.json',
            latestUrl: 'https://example.test/latest.json',
          ),
        );
        await tester.pumpAndSettle();
        final home = tester.widget<HomePage>(find.byType(HomePage));
        await tester.runAsync(
          () => home.onToggleLanguage!('en', enabled: true),
        );
        await tester.pumpAndSettle();

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('installed_corpus_version'), '1.0+99');
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('en')),
          '1.0+99',
        );
      },
    );

    testWidgets(
      'falls back to manifestClient.activeVersion when pack version is empty',
      (tester) async {
        final enBytes = utf8.encode('en-no-ver');
        final ruBytes = utf8.encode('ru-no-ver');
        final manifestJson = json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'size': ruBytes.length,
            'sha256': sha256.convert(ruBytes).toString(),
            'schema_version': 6,
          },
          'en': {
            'file': 'en.db.gz',
            'size': enBytes.length,
            'sha256': sha256.convert(enBytes).toString(),
            'schema_version': 6,
          },
        });
        final client = MockClient((req) async {
          if (req.url.path.endsWith('manifest.json')) {
            return http.Response(manifestJson, 200);
          }
          if (req.url.path.endsWith('en.db.gz')) {
            return http.Response.bytes(enBytes, 200);
          }
          return http.Response('not found', 404);
        });
        final ruModel = speechModelForLanguage('ru');
        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'ru',
          selectedLanguagesPrefKey: ['ru'],
          'installed_corpus_version': corpusDataVersion,
          'installed_model_id': ruModel.id,
          'installed_model_sha256': ruModel.sha256,
        });
        final harness = _AppHarness()
          ..installGateFiles(language: 'ru', modelId: ruModel.id);
        File('${harness.corpusDir.path}/ru.db.gz').writeAsBytesSync(ruBytes);

        await tester.pumpWidget(harness.build(client: client));
        for (
          var i = 0;
          i < 40 && find.byType(HomePage).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('ru')),
          corpusDataVersion,
        );

        final home = tester.widget<HomePage>(find.byType(HomePage));
        await tester.runAsync(
          () => home.onToggleLanguage!('en', enabled: true),
        );
        await tester.pumpAndSettle();
        expect(
          prefs.getString(installedCorpusVersionPrefKeyForLanguage('en')),
          corpusDataVersion,
        );
      },
    );
  });
}

/// Pumps frames while letting real file IO (e.g. SHA-256 verification of
/// installed packs) complete, until [done] holds, then settles.
Future<void> _pumpWithIoUntil(
  WidgetTester tester,
  bool Function() done,
) async {
  for (var i = 0; i < 40 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

/// Builds the [App] with in-memory databases and no network access.
class _AppHarness {
  final openedLanguages = <String>[];
  late final Directory modelDir = Directory.systemTemp.createTempSync(
    'app-models',
  );
  late final Directory corpusDir = Directory.systemTemp.createTempSync(
    'app-corpora',
  );

  Widget build({
    LockedResource? speechModel,
    http.Client? client,
    String manifestUrl = 'https://example.test/manifest.json',
    String? latestUrl,
    bool useDefaultStudyOpener = false,
    PhonemizerOpener? phonemizerOpener,
  }) {
    return buildWithResources(
      resources: ResourceRepository(
        modelDir: modelDir,
        corpusDir: corpusDir,
        client: client,
      ),
      speechModel: speechModel,
      client: client,
      manifestUrl: manifestUrl,
      latestUrl: latestUrl,
      useDefaultStudyOpener: useDefaultStudyOpener,
      phonemizerOpener: phonemizerOpener,
    );
  }

  Widget buildWithResources({
    required ResourceRepository resources,
    LockedResource? speechModel,
    http.Client? client,
    String manifestUrl = 'https://example.test/manifest.json',
    String? latestUrl,
    bool useDefaultStudyOpener = false,
    PhonemizerOpener? phonemizerOpener,
  }) {
    return App(
      databaseOpener: (language) {
        final db = AppDatabase(NativeDatabase.memory());
        openedLanguages.add(language);
        return db;
      },
      studyDatabaseOpener: useDefaultStudyOpener
          ? null
          : () => StudyDatabase(NativeDatabase.memory()),
      resources: resources,
      manifestClient: CorpusManifestClient(
        client: client,
        manifestUrl: Uri.parse(manifestUrl),
        latestUrl: latestUrl != null ? Uri.parse(latestUrl) : null,
        retryDelay: (_) => Duration.zero,
      ),
      speechModel: speechModel,
      prefs: SharedPreferences.getInstance(),
      phonemizerOpener: phonemizerOpener,
    );
  }

  /// Writes placeholder gate files so relaunch treats resources as present.
  /// Installs still download: placeholders never match a real hash.
  void installGateFiles({required String language, String? modelId}) {
    File(
      '${modelDir.path}/${modelId ?? speechModelIdForLanguage(language)}',
    ).writeAsStringSync('gate');
    File('${corpusDir.path}/$language.db.gz').writeAsStringSync('gate');
  }
}

class _WebGateResourceRepository extends ResourceRepository {
  _WebGateResourceRepository({
    required super.modelDir,
    required super.corpusDir,
    super.client,
  });

  @override
  Future<File> installSpeechModel(LockedResource model) async {
    final file = modelFile(model.id)..writeAsStringSync('web-gate');
    return file;
  }
}

class _FakePhonemizer implements Phonemizer {
  int prepareCalls = 0;
  int disposeCalls = 0;

  @override
  bool get isAvailable => true;

  @override
  Future<void> prepare() async {
    prepareCalls++;
  }

  @override
  String? phonemize(String text, String lang) => null;

  @override
  void dispose() {
    disposeCalls++;
  }
}
