import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/resources/corpus_manifest.dart';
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
      final model = lockedSpeechModels.firstWhere(
        (m) => m.id == defaultSpeechModelId,
      );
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
      final model = speechModelForLanguage('en');
      SharedPreferences.setMockInitialValues({
        'onboarding_completed': true,
        'selected_language': 'en',
        'installed_corpus_version': '0.0+0',
        'installed_model_id': model.id,
        'installed_model_sha256': model.sha256,
      });
      final harness = _AppHarness()..installGateFiles(language: 'en');

      await tester.pumpWidget(harness.build());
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
        final altModel = speechModelForLanguage('en');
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
          scrollable: find.byType(Scrollable).last,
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
      await tester.tap(find.text('Русский'));
      await tester.pump();
      await tester.tap(find.text('English'));
      await tester.pump();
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
        await tester.tap(find.text('Русский'));
        await tester.pump();
        await tester.tap(find.text('English'));
        await tester.pump();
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
        expect(home.speechModelId, defaultSpeechModelId);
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
        const importChannel = MethodChannel('com.mnemeverse.mneme/import');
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
        final ruCheckbox = find.byKey(const ValueKey('settings-lang-ru'));
        await tester.scrollUntilVisible(ruCheckbox, 200);
        await tester.pumpAndSettle();
        await tester.tap(ruCheckbox);
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();

        final home = tester.widget<HomePage>(find.byType(HomePage));
        expect(home.languages, containsAll(['en', 'ru']));
      },
    );
  });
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
      useDefaultStudyOpener: useDefaultStudyOpener,
      phonemizerOpener: phonemizerOpener,
    );
  }

  Widget buildWithResources({
    required ResourceRepository resources,
    LockedResource? speechModel,
    http.Client? client,
    String manifestUrl = 'https://example.test/manifest.json',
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
      '${modelDir.path}/${modelId ?? defaultSpeechModelId}',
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
