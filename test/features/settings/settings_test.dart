import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MockResourceRepository extends Mock implements ResourceRepository {}

class MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class MockPoetryRepository extends Mock implements PoetryRepository {
  @override
  Stream<Set<String>> get onPoemsDownloaded =>
      const Stream<Set<String>>.empty();
}

void main() {
  late MockResourceRepository resources;
  late StreamController<ResourceState> statesController;
  final defaultModel = speechModelForLanguage('fr');
  final russianModel = speechModelForLanguage('ru');

  setUpAll(() {
    registerFallbackValue(defaultModel);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    resources = MockResourceRepository();
    statesController = StreamController<ResourceState>.broadcast(sync: true);
    when(() => resources.states).thenAnswer((_) => statesController.stream);
    when(() => resources.isModelPresent(any())).thenReturn(false);
    when(() => resources.isLanguageInstalled(any())).thenReturn(false);
    when(() => resources.isModulePresent(any(), isModel: any(named: 'isModel')))
        .thenReturn(false);
    when(() => resources.cancel(any())).thenReturn(null);
  });

  tearDown(() async {
    await statesController.close();
  });

  group('SelectedSpeechModel', () {
    test('stores mutable value and works with RepositoryProvider.value', () {
      final holder = SelectedSpeechModel(russianSpeechModelId);
      expect(holder.value, russianSpeechModelId);
      holder.value = defaultSpeechModelId;
      expect(holder.value, defaultSpeechModelId);
    });
  });

  group('resolveSelectedSpeechModelId', () {
    test(
      'defaults to language primary model and validates stored value',
      () async {
        final prefs = await SharedPreferences.getInstance();
        expect(resolveSelectedSpeechModelId(prefs, 'ru'), russianSpeechModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'en'), russianSpeechModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'fr'), defaultSpeechModelId);

        await prefs.setString(selectedSpeechModelPrefKey, russianSpeechModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'ru'), russianSpeechModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'en'), russianSpeechModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'fr'), defaultSpeechModelId);

        await prefs.setString(selectedSpeechModelPrefKey, defaultSpeechModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'ru'), defaultSpeechModelId);

        await prefs.setString(selectedSpeechModelPrefKey, 'unknown-model');
        expect(resolveSelectedSpeechModelId(prefs, 'ru'), russianSpeechModelId);
      },
    );
  });

  group('SettingsCubit', () {
    test('switches immediately when target model is installed', () async {
      when(() => resources.isModelPresent(russianSpeechModelId))
          .thenReturn(true);
      when(() => resources.isModelPresent(sileroVadModelId)).thenReturn(true);
      when(() => resources.isModelPresent(defaultSpeechModelId))
          .thenReturn(true);

      final prefs = await SharedPreferences.getInstance();
      String? changedTo;
      final cubit = SettingsCubit(
        language: 'ru',
        resources: resources,
        prefs: prefs,
        onModelChanged: (id) => changedTo = id,
      );

      await cubit.load();
      expect(cubit.state.selectedModelId, russianSpeechModelId);

      // Re-selecting the already active installed model is a no-op.
      await cubit.selectModel(russianSpeechModelId);
      expect(changedTo, isNull);

      await cubit.selectModel(defaultSpeechModelId);

      expect(cubit.state.selectedModelId, defaultSpeechModelId);
      expect(changedTo, defaultSpeechModelId);
      expect(prefs.getString(selectedSpeechModelPrefKey), defaultSpeechModelId);
      expect(prefs.getString('installed_model_id'), defaultSpeechModelId);
      verifyNever(() => resources.installSpeechModel(any()));
      await cubit.close();
    });

    test('downloads model without companion VAD when not installed', () async {
      when(() => resources.isModelPresent(defaultSpeechModelId))
          .thenReturn(true);
      when(() => resources.installSpeechModel(russianModel))
          .thenAnswer((_) async {
            statesController.add(
              const ResourceState(
                id: russianSpeechModelId,
                phase: ResourcePhase.downloading,
                receivedBytes: 1000,
                totalBytes: 2000,
              ),
            );
            return File('/tmp/$russianSpeechModelId');
          });

      SharedPreferences.setMockInitialValues({
        selectedSpeechModelPrefKey: defaultSpeechModelId,
      });
      final prefs = await SharedPreferences.getInstance();
      String? changedTo;
      final cubit = SettingsCubit(
        language: 'en',
        resources: resources,
        prefs: prefs,
        onModelChanged: (id) => changedTo = id,
      );

      await cubit.selectModel(russianSpeechModelId);

      expect(cubit.state.selectedModelId, russianSpeechModelId);
      expect(cubit.state.isDownloading, isFalse);
      expect(changedTo, russianSpeechModelId);
      verify(() => resources.installSpeechModel(russianModel)).called(1);
      verifyNever(() => resources.installSpeechModel(sileroVadModel));
      await cubit.close();
    });

    test('cancelDownload cancels active model', () async {
      final completer = Completer<File>();
      when(() => resources.installSpeechModel(russianModel))
          .thenAnswer((_) => completer.future);

      SharedPreferences.setMockInitialValues({
        selectedSpeechModelPrefKey: defaultSpeechModelId,
      });
      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(
        language: 'en',
        resources: resources,
        prefs: prefs,
        initialModelId: defaultSpeechModelId,
      );

      final future = cubit.selectModel(russianSpeechModelId);
      expect(cubit.state.downloadingModelId, russianSpeechModelId);

      cubit.cancelDownload();
      verify(() => resources.cancel(russianSpeechModelId)).called(1);
      verifyNever(() => resources.cancel(sileroVadModelId));

      completer.completeError(
        const InstallCanceledException(russianSpeechModelId),
      );
      await future;

      expect(cubit.state.isDownloading, isFalse);
      expect(cubit.state.selectedModelId, defaultSpeechModelId);
      expect(cubit.state.error, isNull);
      await cubit.close();
    });

    test('surfaces error when model download fails', () async {
      when(() => resources.installSpeechModel(defaultModel))
          .thenThrow(StateError('network offline'));

      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(
        language: 'ru',
        resources: resources,
        prefs: prefs,
      );

      await cubit.selectModel(defaultSpeechModelId);

      expect(cubit.state.isDownloading, isFalse);
      expect(cubit.state.error, isA<StateError>());
      await cubit.close();
    });

    test('ignores unknown model IDs', () async {
      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(
        language: 'ru',
        resources: resources,
        prefs: prefs,
      );

      await cubit.selectModel('non-existent-model');
      expect(cubit.state.selectedModelId, russianSpeechModelId);
      await cubit.close();
    });

    test(
      'on web offers only bilingual GigaAM v4 without downloading',
      () async {
        SharedPreferences.setMockInitialValues({
          'installed_model_id': 'sherpa-onnx-wasm-streaming',
          'installed_model_sha256': '0' * 64,
        });
        final prefs = await SharedPreferences.getInstance();
        String? changedTo;
        final cubit = SettingsCubit(
          language: 'en',
          resources: resources,
          prefs: prefs,
          isWeb: true,
          onModelChanged: (id) => changedTo = id,
        );

        await cubit.load();
        expect(cubit.state.isWeb, isTrue);
        expect(cubit.state.selectedModelId, russianSpeechModelId);
        expect(cubit.state.models.map((m) => m.resource.id), [
          russianSpeechModelId,
        ]);
        expect(cubit.state.models.every((m) => m.isInstalled), isTrue);

        // Selecting an unavailable native model on web is a no-op.
        await cubit.selectModel(defaultSpeechModelId);
        expect(cubit.state.selectedModelId, russianSpeechModelId);
        expect(changedTo, isNull);
        expect(
          prefs.getString('installed_model_id'),
          'sherpa-onnx-wasm-streaming',
        );
        expect(prefs.getString('installed_model_sha256'), '0' * 64);
        verifyNever(() => resources.installSpeechModel(any()));
        await cubit.close();
      },
    );
  });

  group('SettingsPage', () {
    testWidgets('renders available models and switches on tap', (tester) async {
      when(() => resources.isModelPresent(russianSpeechModelId))
          .thenReturn(true);
      when(() => resources.isModelPresent(sileroVadModelId)).thenReturn(true);
      when(() => resources.isModelPresent(defaultSpeechModelId))
          .thenReturn(true);

      final prefs = await SharedPreferences.getInstance();
      String? changedTo;

      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  SettingsPage.route(
                    language: 'ru',
                    prefs: prefs,
                    onModelChanged: (id) => changedTo = id,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('GigaAM v4'), findsOneWidget);
      expect(find.text('Nemotron 3.5'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('speech-model-$defaultSpeechModelId')),
      );
      await tester.pumpAndSettle();

      expect(changedTo, defaultSpeechModelId);
    });

    testWidgets('shows download progress, cancel button, and error banner', (
      tester,
    ) async {
      final completer = Completer<File>();
      when(() => resources.isModelPresent(defaultSpeechModelId))
          .thenReturn(true);
      when(() => resources.installSpeechModel(russianModel))
          .thenAnswer((_) => completer.future);

      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(language: 'en', prefs: prefs),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Nemotron 3.5'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('speech-model-$russianSpeechModelId')),
      );
      await tester.pump();
      statesController.add(
        const ResourceState(
          id: russianSpeechModelId,
          phase: ResourcePhase.downloading,
        ),
      );
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      statesController.add(
        const ResourceState(
          id: russianSpeechModelId,
          phase: ResourcePhase.downloading,
          receivedBytes: 10 * 1024 * 1024,
          totalBytes: 32 * 1024 * 1024,
        ),
      );
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('10 of 32 MB'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      verify(() => resources.cancel(russianSpeechModelId)).called(1);

      completer.completeError(
        const InstallCanceledException(russianSpeechModelId),
      );
      await tester.pumpAndSettle();

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.textContaining('Download failed'), findsNothing);
    });

    testWidgets('shows error banner when download fails', (tester) async {
      when(() => resources.isModelPresent(defaultSpeechModelId))
          .thenReturn(true);
      when(() => resources.installSpeechModel(russianModel))
          .thenThrow(StateError('boom'));

      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(language: 'en', prefs: prefs),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('speech-model-$russianSpeechModelId')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Download failed'), findsOneWidget);
      expect(
        find.text(
          'Download failed. Please check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-speech-error')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      expect(find.textContaining('boom'), findsNothing);
    });

    testWidgets(
      'shows friendly offline message for SocketException host lookup failure',
      (tester) async {
        when(() => resources.isModelPresent(defaultSpeechModelId))
            .thenReturn(true);
        when(() => resources.installSpeechModel(russianModel)).thenThrow(
          Exception(
            'ClientException with SocketException: Failed host lookup: '
            "'huggingface.co' (OS Error: No address associated with hostname)",
          ),
        );

        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          RepositoryProvider<ResourceRepository>.value(
            value: resources,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SettingsPage(language: 'en', prefs: prefs),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('speech-model-$russianSpeechModelId')),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.wifi_off_outlined), findsOneWidget);
        expect(
          find.text(
            'No internet connection. Check your connection and try again.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('huggingface.co'), findsNothing);
        expect(find.textContaining('SocketException'), findsNothing);
      },
    );

    testWidgets('shows friendly snackbar when language toggle download fails', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(
              language: 'en',
              prefs: prefs,
              onToggleLanguage: (_, {required enabled}) async {
                throw const SocketException('Failed host lookup');
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('settings-lang-install-ru')));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'No internet connection. Check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('SocketException'), findsNothing);
    });

    testWidgets('HomeView settings button opens SettingsPage', (tester) async {
      final poetryRepo = MockPoetryRepository();
      when(() => resources.isModelPresent(defaultSpeechModelId))
          .thenReturn(true);

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetryRepo),
            RepositoryProvider<ResourceRepository>.value(value: resources),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: HomePage(language: 'en'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('home-settings-button')));
      await tester.pumpAndSettle();

      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('on web shows bilingual GigaAM v4 with WebAssembly label', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(language: 'ru', prefs: prefs, isWeb: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Models are downloaded and cached in your browser on first use.',
        ),
        findsOneWidget,
      );
      expect(find.text('GigaAM v4'), findsOneWidget);
      expect(
        find.text('High accuracy Russian & English (WebAssembly)'),
        findsOneWidget,
      );
      expect(find.text('WebAssembly'), findsOneWidget);

      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(
              key: const ValueKey('web-settings-en'),
              language: 'en',
              prefs: prefs,
              isWeb: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('GigaAM v4'), findsOneWidget);
      expect(
        find.text('High accuracy Russian & English (WebAssembly)'),
        findsOneWidget,
      );
      expect(find.text('WebAssembly'), findsOneWidget);
    });

    testWidgets('displays data sources & attribution section', (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(language: 'en', prefs: prefs),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final card = find.byKey(const ValueKey('settings-data-sources'));
      await tester.scrollUntilVisible(
        card,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(card, findsOneWidget);
      expect(find.text('Data sources & attribution'), findsOneWidget);
      expect(
        find.text(
          'PoeTree corpus (Plecháč et al., 2025) — CC BY-SA 4.0 · '
          'https://doi.org/10.5281/zenodo.17414036',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Russian Wikisource contributors — CC BY-SA 4.0 / Public Domain · '
          'https://ru.wikisource.org (accessed via Wikimedia Enterprise)',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'English Wikisource contributors — CC BY-SA 4.0 / Public Domain · '
          'https://en.wikisource.org (accessed via Wikimedia Enterprise)',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Texts are adapted and indexed for offline study. License: '
          'https://creativecommons.org/licenses/by-sa/4.0/',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Mneme is an independent project and is not affiliated with or '
          'endorsed by the Wikimedia Foundation or the PoeTree team.',
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      'auto-download policy shows 3 options on mobile and persists selection',
      (tester) async {
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(
          prefs: Future.value(prefs),
          isWeb: false,
          targetPlatform: TargetPlatform.android,
        );
        addTearDown(prefsCubit.close);
        await prefsCubit.load();

        await tester.pumpWidget(
          RepositoryProvider<ResourceRepository>.value(
            value: resources,
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SettingsPage(
                  language: 'ru',
                  prefs: prefs,
                  isWeb: false,
                  platform: TargetPlatform.android,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final control = find.byKey(
          const ValueKey('settings-auto-download-policy'),
        );
        await tester.scrollUntilVisible(
          control,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(control, findsOneWidget);
        expect(find.text('Always'), findsOneWidget);
        expect(find.text('Wi-Fi only'), findsOneWidget);
        expect(find.text('Off'), findsOneWidget);
        expect(
          prefsCubit.state.autoDownloadPolicy,
          AutoDownloadPolicy.wifiOnly,
        );

        await tester.ensureVisible(find.text('Always'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Always'));
        await tester.pumpAndSettle();
        expect(prefsCubit.state.autoDownloadPolicy, AutoDownloadPolicy.always);
        expect(
          prefs.getString(AppPreferencesCubit.autoDownloadPolicyKey),
          'always',
        );
      },
    );

    testWidgets(
      'auto-download policy shows 2 options on desktop',
      (tester) async {
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(
          prefs: Future.value(prefs),
          isWeb: false,
          targetPlatform: TargetPlatform.linux,
        );
        addTearDown(prefsCubit.close);
        await prefsCubit.load();

        await tester.pumpWidget(
          RepositoryProvider<ResourceRepository>.value(
            value: resources,
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SettingsPage(
                  language: 'ru',
                  prefs: prefs,
                  isWeb: false,
                  platform: TargetPlatform.linux,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final control = find.byKey(
          const ValueKey('settings-auto-download-policy'),
        );
        await tester.scrollUntilVisible(
          control,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(control, findsOneWidget);
        expect(find.text('Always'), findsOneWidget);
        expect(find.text('Wi-Fi only'), findsNothing);
        expect(find.text('Off'), findsOneWidget);
        expect(prefsCubit.state.autoDownloadPolicy, AutoDownloadPolicy.always);
      },
    );

    testWidgets(
      'auto-download policy is hidden on web',
      (tester) async {
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(
          prefs: Future.value(prefs),
          isWeb: true,
        );
        addTearDown(prefsCubit.close);
        await prefsCubit.load();

        await tester.pumpWidget(
          RepositoryProvider<ResourceRepository>.value(
            value: resources,
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SettingsPage(
                  language: 'ru',
                  prefs: prefs,
                  isWeb: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('settings-auto-download-policy')),
          findsNothing,
        );
        expect(find.text('Auto-download poems'), findsNothing);
      },
    );
  });

  group('Concurrent downloads & progress isolation', () {
    CorpusManifest buildManifest() => const CorpusManifest(
      embeddingModel: EmbeddingModelInfo(
        id: defaultEmbeddingModelId,
        file: defaultEmbeddingModelId,
        sha256: 'e',
        sizeBytes: 30,
        dims: 32,
      ),
      packs: {
        'ru': CorpusPackInfo(
          language: 'ru',
          file: 'ru.db.gz',
          sha256: 'r',
          sizeBytes: 100,
          version: '1.0+1',
          schemaVersion: 3,
          modules: CorpusModulesInfo(
            vectors: CorpusVectorInfo(
              file: 'ru.vec.bin.gz',
              sha256: 'rv',
              sizeBytes: 20,
              modelId: defaultEmbeddingModelId,
              dims: 32,
            ),
            fts: ResourceFileInfo(
              file: 'ru.fts.db.gz',
              sha256: 'rf',
              sizeBytes: 50,
            ),
          ),
        ),
        'en': CorpusPackInfo(
          language: 'en',
          file: 'en.db.gz',
          sha256: 'n',
          sizeBytes: 100,
          version: '1.0+1',
          schemaVersion: 3,
          modules: CorpusModulesInfo(
            vectors: CorpusVectorInfo(
              file: 'en.vec.bin.gz',
              sha256: 'ev',
              sizeBytes: 25,
              modelId: defaultEmbeddingModelId,
              dims: 32,
            ),
            fts: ResourceFileInfo(
              file: 'en.fts.db.gz',
              sha256: 'ef',
              sizeBytes: 60,
            ),
          ),
        ),
      },
    );

    MockCorpusManifestClient buildManifestClient(CorpusManifest manifest) {
      final client = MockCorpusManifestClient();
      when(
        () => client.fetchManifest(retry: any(named: 'retry')),
      ).thenAnswer((_) async => manifest);
      when(() => client.resourceUrl(any())).thenAnswer(
        (inv) =>
            Uri.parse('https://example.com/${inv.positionalArguments.first}'),
      );
      when(() => client.fallbackResourceUrl(any())).thenReturn(null);
      return client;
    }

    test(
      'isolates speech model progress from concurrent search index progress',
      () async {
        final manifest = buildManifest();
        final manifestClient = buildManifestClient(manifest);
        final speechCompleter = Completer<File>();
        final vadCompleter = Completer<File>();
        final embCompleter = Completer<File>();
        final vecCompleter = Completer<File>();

        when(
          () => resources.installSpeechModel(russianModel),
        ).thenAnswer((_) => speechCompleter.future);
        when(
          () => resources.installSpeechModel(sileroVadModel),
        ).thenAnswer((_) => vadCompleter.future);
        when(
          () => resources.installModule(
            defaultEmbeddingModelId,
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => embCompleter.future);
        when(
          () => resources.installModule(
            'ru.vec.bin.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => vecCompleter.future);
        when(
          () => resources.isModuleInstalled(
            any(),
            any(),
            isModel: any(named: 'isModel'),
          ),
        ).thenAnswer((_) async => true);

        final cubit = SettingsCubit(
          language: 'ru',
          languages: const ['ru', 'en'],
          resources: resources,
          manifestClient: manifestClient,
        );
        addTearDown(cubit.close);
        await cubit.load();

        final speechFuture = cubit.selectModel(russianSpeechModelId);
        final semanticFuture = cubit.installSemanticSearch('ru');

        // Speech model updates do not affect semantic index progress.
        statesController.add(
          const ResourceState(
            id: russianSpeechModelId,
            phase: ResourcePhase.downloading,
            receivedBytes: 32,
            totalBytes: 243,
          ),
        );
        expect(cubit.state.receivedBytes, 32);
        expect(cubit.state.totalBytes, 243);
        expect(cubit.state.activeModules['semantic:ru']?.receivedBytes, 0);
        expect(cubit.state.activeModules['semantic:ru']?.totalBytes, 50);

        // Semantic index updates do not affect speech model progress.
        statesController.add(
          const ResourceState(
            id: defaultEmbeddingModelId,
            phase: ResourcePhase.downloading,
            receivedBytes: 12,
            totalBytes: 30,
          ),
        );
        expect(cubit.state.receivedBytes, 32);
        expect(cubit.state.totalBytes, 243);
        expect(cubit.state.activeModules['semantic:ru']?.receivedBytes, 12);

        // Non-downloading events are ignored by both listeners.
        statesController
          ..add(
            const ResourceState(
              id: russianSpeechModelId,
              phase: ResourcePhase.failed,
              totalBytes: 243,
            ),
          )
          ..add(
            const ResourceState(
              id: defaultEmbeddingModelId,
              phase: ResourcePhase.installed,
              receivedBytes: 30,
              totalBytes: 30,
            ),
          );
        expect(cubit.state.receivedBytes, 32);
        expect(cubit.state.activeModules['semantic:ru']?.receivedBytes, 12);

        speechCompleter.complete(File('/tmp/ru'));
        vadCompleter.complete(File('/tmp/vad'));
        embCompleter.complete(File('/tmp/emb'));
        vecCompleter.complete(File('/tmp/vec'));
        await Future.wait([speechFuture, semanticFuture]);
      },
    );

    test(
      'supports concurrent index downloads, targeted cancel, and errors',
      () async {
        final manifest = buildManifest();
        final manifestClient = buildManifestClient(manifest);
        final embCompleter = Completer<File>();
        final vecCompleter = Completer<File>();
        final ftsCompleter = Completer<File>();
        final installed = <String>{};

        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenAnswer(
          (inv) => installed.contains(inv.positionalArguments.first),
        );
        when(
          () => resources.isModuleInstalled(
            any(),
            any(),
            isModel: any(named: 'isModel'),
          ),
        ).thenAnswer((_) async => true);
        when(
          () => resources.installModule(
            defaultEmbeddingModelId,
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async {
          final file = await embCompleter.future;
          installed.add(defaultEmbeddingModelId);
          return file;
        });
        when(
          () => resources.installModule(
            'ru.vec.bin.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async {
          final file = await vecCompleter.future;
          installed.add('ru.vec.bin.gz');
          return file;
        });
        when(
          () => resources.installModule(
            'ru.fts.db.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => ftsCompleter.future);

        final cubit = SettingsCubit(
          language: 'ru',
          languages: const ['ru', 'en'],
          resources: resources,
          manifestClient: manifestClient,
        );
        addTearDown(cubit.close);
        await cubit.load();

        final semFuture = cubit.installSemanticSearch('ru');
        final ftsFuture = cubit.installFtsModule('ru');

        expect(
          cubit.state.activeModules.keys,
          containsAll(['semantic:ru', 'ru.fts.db.gz']),
        );

        statesController
          ..add(
            const ResourceState(
              id: defaultEmbeddingModelId,
              phase: ResourcePhase.downloading,
              receivedBytes: 10,
              totalBytes: 30,
            ),
          )
          ..add(
            const ResourceState(
              id: 'ru.fts.db.gz',
              phase: ResourcePhase.downloading,
              receivedBytes: 25,
              totalBytes: 50,
            ),
          );
        expect(cubit.state.activeModules['semantic:ru']?.receivedBytes, 10);
        expect(cubit.state.activeModules['ru.fts.db.gz']?.receivedBytes, 25);

        // Failing FTS keeps semantic:ru running and preserves the FTS error.
        ftsCompleter.completeError(const SocketException('Failed host lookup'));
        await ftsFuture;
        expect(cubit.state.activeModules.containsKey('ru.fts.db.gz'), isFalse);
        expect(cubit.state.activeModules.containsKey('semantic:ru'), isTrue);
        expect(
          cubit.state.moduleErrors['ru.fts.db.gz'],
          isA<SocketException>(),
        );
        expect(cubit.state.moduleError, isA<SocketException>());

        // Completing semantic:ru clears its entry while retaining FTS error.
        embCompleter.complete(File('/tmp/emb'));
        vecCompleter.complete(File('/tmp/vec'));
        await semFuture;
        expect(cubit.state.vectorsInstalledByLanguage['ru'], isTrue);
        expect(cubit.state.activeModules, isEmpty);
        expect(
          cubit.state.moduleErrors['ru.fts.db.gz'],
          isA<SocketException>(),
        );

        // External InstallCanceledException clears active module without error.
        when(
          () => resources.installModule(
            'en.fts.db.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenThrow(const InstallCanceledException('en.fts.db.gz'));
        await cubit.installFtsModule('en');
        expect(cubit.state.activeModules, isEmpty);
        expect(cubit.state.moduleErrors.containsKey('en.fts.db.gz'), isFalse);

        // Targeted cancel removes only the canceled module.
        final ruFtsCompleter = Completer<File>();
        final enFtsCompleter = Completer<File>();
        when(
          () => resources.installModule(
            'ru.fts.db.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => ruFtsCompleter.future);
        when(
          () => resources.installModule(
            'en.fts.db.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => enFtsCompleter.future);
        final ruFtsFuture = cubit.installFtsModule('ru');
        final enFtsFuture = cubit.installFtsModule('en');
        cubit.cancelModuleDownload('ru.fts.db.gz');
        verify(() => resources.cancel('ru.fts.db.gz')).called(1);
        verifyNever(() => resources.cancel('en.fts.db.gz'));
        expect(cubit.state.activeModules.containsKey('ru.fts.db.gz'), isFalse);
        expect(cubit.state.activeModules.containsKey('en.fts.db.gz'), isTrue);
        ruFtsCompleter.complete(File('/tmp/ru.fts'));
        enFtsCompleter.complete(File('/tmp/en.fts'));
        await Future.wait([ruFtsFuture, enFtsFuture]);
      },
    );

    test(
      'preserves shared embedding model when canceling or removing sibling',
      () async {
        final manifest = buildManifest();
        final manifestClient = buildManifestClient(manifest);
        final embCompleter = Completer<File>();
        final ruVecCompleter = Completer<File>();
        final enVecCompleter = Completer<File>();
        final installed = <String>{};

        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenAnswer(
          (inv) => installed.contains(inv.positionalArguments.first),
        );
        when(
          () => resources.isModuleInstalled(
            any(),
            any(),
            isModel: any(named: 'isModel'),
          ),
        ).thenAnswer((_) async => true);
        when(
          () =>
              resources.uninstallModule(any(), isModel: any(named: 'isModel')),
        ).thenAnswer((inv) async {
          installed.remove(inv.positionalArguments.first);
        });
        when(
          () => resources.installModule(
            defaultEmbeddingModelId,
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async {
          final file = await embCompleter.future;
          installed.add(defaultEmbeddingModelId);
          return file;
        });
        when(
          () => resources.installModule(
            'ru.vec.bin.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async {
          final file = await ruVecCompleter.future;
          installed.add('ru.vec.bin.gz');
          return file;
        });
        when(
          () => resources.installModule(
            'en.vec.bin.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async {
          final file = await enVecCompleter.future;
          installed.add('en.vec.bin.gz');
          return file;
        });

        final cubit = SettingsCubit(
          language: 'ru',
          languages: const ['ru', 'en'],
          resources: resources,
          manifestClient: manifestClient,
        );
        addTearDown(cubit.close);
        await cubit.load();

        final ruFuture = cubit.installSemanticSearch('ru');
        final enFuture = cubit.installSemanticSearch('en');

        // Canceling ru while embedding model is shared cancels only ru vectors.
        cubit.cancelModuleDownload('semantic:ru');
        verify(() => resources.cancel('ru.vec.bin.gz')).called(1);
        verifyNever(() => resources.cancel(defaultEmbeddingModelId));
        expect(cubit.state.activeModules.containsKey('semantic:ru'), isFalse);
        expect(cubit.state.activeModules.containsKey('semantic:en'), isTrue);

        // Removing en while en download is active keeps the embedding model.
        embCompleter.complete(File('/tmp/emb'));
        ruVecCompleter.complete(File('/tmp/ru.vec'));
        await ruFuture;
        await cubit.removeSemanticSearch('en');
        expect(installed.contains(defaultEmbeddingModelId), isTrue);

        enVecCompleter.complete(File('/tmp/en.vec'));
        await enFuture;
        expect(cubit.state.vectorsInstalledByLanguage['en'], isTrue);
        expect(cubit.state.embeddingModelInstalled, isTrue);
      },
    );

    testWidgets(
      'SettingsPage starts a second search index while another downloads',
      (tester) async {
        final manifest = buildManifest();
        final manifestClient = buildManifestClient(manifest);
        final ruFtsCompleter = Completer<File>();
        final enFtsCompleter = Completer<File>();

        when(
          () => resources.installModule(
            'ru.fts.db.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => ruFtsCompleter.future);
        when(
          () => resources.installModule(
            'en.fts.db.gz',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => enFtsCompleter.future);

        tester.view.physicalSize = const Size(1200, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<CorpusManifestClient>.value(
                value: manifestClient,
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SettingsPage(
                language: 'ru',
                languages: const ['ru', 'en'],
                prefs: prefs,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final expandRu = find.byKey(const ValueKey('settings-lang-expand-ru'));
        await tester.ensureVisible(expandRu);
        await tester.tap(expandRu);
        await tester.pumpAndSettle();

        final expandEn = find.byKey(const ValueKey('settings-lang-expand-en'));
        await tester.ensureVisible(expandEn);
        await tester.tap(expandEn);
        await tester.pumpAndSettle();

        final ruInstall = find.descendant(
          of: find.byKey(const ValueKey('settings-module-fts-ru')),
          matching: find.byType(FilledButton),
        );
        final enInstall = find.descendant(
          of: find.byKey(const ValueKey('settings-module-fts-en')),
          matching: find.byType(FilledButton),
        );

        await tester.ensureVisible(ruInstall);
        await tester.tap(ruInstall);
        await tester.pump();
        expect(tester.widget<FilledButton>(enInstall).onPressed, isNotNull);

        await tester.ensureVisible(enInstall);
        await tester.tap(enInstall);
        await tester.pump();

        expect(
          find.byKey(const ValueKey('settings-module-cancel-fts-ru')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-module-cancel-fts-en')),
          findsOneWidget,
        );
        expect(find.byType(LinearProgressIndicator), findsNWidgets(2));

        ruFtsCompleter.complete(File('/tmp/ru.fts'));
        enFtsCompleter.complete(File('/tmp/en.fts'));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'About section displays Website and Privacy Policy links, supports '
      'search filtering, opens URLs, and falls back to copying',
      (tester) async {
        final openedUrls = <String>[];
        String? copiedText;
        var shouldOpen = true;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<Object?, Object?>?;
                copiedText = args?['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        tester.view.physicalSize = const Size(1200, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final prefs = await SharedPreferences.getInstance();

        await tester.pumpWidget(
          RepositoryProvider<ResourceRepository>.value(
            value: resources,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SettingsPage(
                language: 'en',
                prefs: prefs,
                onOpenExternalUrl: (url) async {
                  openedUrls.add(url);
                  return shouldOpen;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final searchField = find.byKey(const ValueKey('settings-search-field'));
        await tester.enterText(searchField, 'website');
        await tester.pumpAndSettle();
        final websiteTile = find.byKey(const ValueKey('settings-website-link'));
        expect(websiteTile, findsOneWidget);
        expect(
          find.byKey(const ValueKey('settings-privacy-policy-link')),
          findsNothing,
        );
        await tester.tap(websiteTile);
        await tester.pumpAndSettle();
        expect(openedUrls, [mnemeWebsiteUrl]);

        await tester.enterText(searchField, 'privacy');
        await tester.pumpAndSettle();
        final privacyTile = find.byKey(
          const ValueKey('settings-privacy-policy-link'),
        );
        expect(privacyTile, findsOneWidget);
        expect(websiteTile, findsNothing);

        shouldOpen = false;
        await tester.tap(privacyTile);
        await tester.pumpAndSettle();
        expect(openedUrls, [mnemeWebsiteUrl, mnemePrivacyPolicyUrl]);
        expect(copiedText, mnemePrivacyPolicyUrl);
        expect(find.text('Link copied'), findsOneWidget);

        // Verify clearing search restores data-sources card alongside links.
        await tester.tap(find.byKey(const ValueKey('settings-search-clear')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-data-sources')),
          findsOneWidget,
        );
      },
    );

    test(
      'SettingsCubit tracks extracting and preparing phases for language and '
      'modules',
      () async {
        final manifestClient = MockCorpusManifestClient();
        when(() => manifestClient.fetchManifest(retry: false)).thenAnswer(
          (_) async => const CorpusManifest(
            packs: {
              'ru': CorpusPackInfo(
                language: 'ru',
                file: 'ru.catalog.db.zst',
                sha256: 'cat',
                sizeBytes: 1000,
                version: '1.0+16',
                modules: CorpusModulesInfo(
                  fts: ResourceFileInfo(
                    file: 'ru.fts.db.zst',
                    sha256: 'fts',
                    sizeBytes: 2000,
                  ),
                ),
              ),
              'en': CorpusPackInfo(
                language: 'en',
                file: 'en.catalog.db.zst',
                sha256: 'cat-en',
                sizeBytes: 1000,
                version: '1.0+16',
              ),
            },
          ),
        );
        when(() => manifestClient.resourceUrl(any())).thenAnswer(
          (inv) =>
              Uri.parse('https://example.test/${inv.positionalArguments[0]}'),
        );
        when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

        final langGate = Completer<void>();
        final modGate = Completer<File>();
        when(
          () => resources.installModule(
            'ru.fts.db.zst',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => modGate.future);

        final prefs = await SharedPreferences.getInstance();
        final cubit = SettingsCubit(
          language: 'ru',
          languages: const ['ru'],
          resources: resources,
          prefs: prefs,
          manifestClient: manifestClient,
        );
        addTearDown(cubit.close);
        await cubit.load();

        // Language install extracting & preparing.
        final langFuture = cubit.toggleLanguage(
          'en',
          enabled: true,
          onToggleLanguage: (lang, {required enabled}) => langGate.future,
        );
        statesController.add(
          const ResourceState(
            id: 'en.catalog.db.zst',
            phase: ResourcePhase.extracting,
            receivedBytes: 300,
            totalBytes: 1000,
          ),
        );
        expect(cubit.state.languagePhase, ResourcePhase.extracting);
        expect(cubit.state.languageReceivedBytes, 300);
        expect(cubit.state.languageTotalBytes, 1000);

        statesController.add(
          const ResourceState(
            id: 'en.catalog.db.zst',
            phase: ResourcePhase.preparing,
          ),
        );
        expect(cubit.state.languagePhase, ResourcePhase.preparing);
        expect(cubit.state.languageReceivedBytes, 0);
        expect(cubit.state.languageTotalBytes, 0);

        langGate.complete();
        await langFuture;
        expect(cubit.state.languagePhase, ResourcePhase.downloading);

        // Module install extracting & preparing.
        final modFuture = cubit.installFtsModule('ru');
        statesController.add(
          const ResourceState(
            id: 'ru.fts.db.zst',
            phase: ResourcePhase.extracting,
            receivedBytes: 500,
            totalBytes: 2000,
          ),
        );
        expect(
          cubit.state.activeModules['ru.fts.db.zst']?.phase,
          ResourcePhase.extracting,
        );
        expect(
          cubit.state.activeModules['ru.fts.db.zst']?.receivedBytes,
          500,
        );

        statesController.add(
          const ResourceState(
            id: 'ru.fts.db.zst',
            phase: ResourcePhase.preparing,
          ),
        );
        expect(
          cubit.state.activeModules['ru.fts.db.zst']?.phase,
          ResourcePhase.preparing,
        );

        modGate.complete(File('/tmp/ru.fts.db.zst'));
        await modFuture;
      },
    );

    test(
      'direct speech model failure records lastFailedSpeechModelLanguage and '
      'cancelLanguageInstall targets explicit language',
      () async {
        when(() => resources.installSpeechModel(defaultModel))
            .thenThrow(StateError('boom'));

        final prefs = await SharedPreferences.getInstance();
        final cubit = SettingsCubit(
          language: 'ru',
          languages: const ['ru', 'en'],
          resources: resources,
          prefs: prefs,
        );
        addTearDown(cubit.close);

        await cubit.selectModel(defaultSpeechModelId, language: 'fr');
        expect(cubit.lastFailedSpeechModelId, defaultSpeechModelId);
        expect(cubit.lastFailedSpeechModelLanguage, 'fr');

        cubit.cancelLanguageInstall('en');
        verify(() => resources.cancel(any(that: contains('en'))))
            .called(greaterThanOrEqualTo(1));
      },
    );

    test(
      'managed DownloadManager populates selectedModelIdsByLanguage, records '
      'failed speech language, and cancels explicit catalog language',
      () async {
        final manifestClient = MockCorpusManifestClient();
        when(() => manifestClient.fetchManifestPreferCache(retry: false))
            .thenAnswer(
              (_) async => const CorpusManifest(
                packs: {
                  'en': CorpusPackInfo(
                    language: 'en',
                    file: 'en.catalog.db.zst',
                    sha256: 'cat-en',
                    sizeBytes: 1000,
                    version: '1.0+16',
                  ),
                },
              ),
            );
        when(() => manifestClient.resourceUrl(any())).thenAnswer(
          (inv) =>
              Uri.parse('https://example.test/${inv.positionalArguments[0]}'),
        );
        when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

        final installed = <String>{'ru'};
        when(() => resources.isLanguageInstalled(any())).thenAnswer(
          (inv) => installed.contains(inv.positionalArguments[0] as String),
        );
        when(() => resources.installSpeechModel(defaultModel))
            .thenThrow(StateError('speech failed'));

        final dlManager = DownloadManagerCubit(
          resources: resources,
          manifestClient: manifestClient,
          isWeb: false,
        );
        addTearDown(dlManager.close);

        final prefs = await SharedPreferences.getInstance();
        final cubit = SettingsCubit(
          language: 'ru',
          languages: const ['ru'],
          resources: resources,
          prefs: prefs,
          manifestClient: manifestClient,
          downloadManager: dlManager,
          isWeb: false,
        );
        addTearDown(cubit.close);
        await cubit.load();

        // Install 'en' via manager -> populates selectedModelIdsByLanguage.
        await cubit.toggleLanguage(
          'en',
          enabled: true,
          onToggleLanguage: (lang, {required enabled}) async {
            if (enabled) installed.add(lang);
          },
        );
        expect(
          cubit.state.selectedModelIdsByLanguage['en'],
          speechModelIdForLanguage('en'),
        );

        // Cancel explicit language via manager even when installingLanguage
        // is null.
        final cancelGate = Completer<void>();
        when(() => resources.isLanguageInstalled('fr')).thenReturn(false);
        when(() => manifestClient.fetchManifestPreferCache(retry: false))
            .thenAnswer(
              (_) async => const CorpusManifest(
                packs: {
                  'fr': CorpusPackInfo(
                    language: 'fr',
                    file: 'fr.catalog.db.zst',
                    sha256: 'cat-fr',
                    sizeBytes: 1000,
                    version: '1.0+16',
                  ),
                },
              ),
            );
        final frFuture = dlManager.enqueueLanguageCatalog(
          'fr',
          onToggleLanguage: (lang, {required enabled}) => cancelGate.future,
        );
        await Future<void>.delayed(Duration.zero);
        cubit.cancelLanguageInstall('fr');
        cancelGate.complete();
        expect(await frFuture, isFalse);

        // Managed speech model failure records both ID and language.
        await cubit.selectModel(defaultSpeechModelId, language: 'fr');
        await Future<void>.delayed(Duration.zero);
        expect(cubit.lastFailedSpeechModelId, defaultSpeechModelId);
        expect(cubit.lastFailedSpeechModelLanguage, 'fr');
      },
    );

    testWidgets(
      'SettingsPage renders semantic extracting/preparing states and retries '
      'failed speech model with its recorded language',
      (tester) async {
        final manifestClient = MockCorpusManifestClient();
        when(() => manifestClient.fetchManifest(retry: false)).thenAnswer(
          (_) async => const CorpusManifest(
            packs: {
              'ru': CorpusPackInfo(
                language: 'ru',
                file: 'ru.catalog.db.zst',
                sha256: 'cat-ru',
                sizeBytes: 1000,
                version: '1.0+16',
                modules: CorpusModulesInfo(
                  vectors: CorpusVectorInfo(
                    file: 'ru.vectors.bin.zst',
                    sha256: 'vec-ru',
                    sizeBytes: 2000,
                    modelId: 'emb-v1',
                    dims: 384,
                  ),
                ),
              ),
            },
          ),
        );
        when(() => manifestClient.fetchManifestPreferCache(retry: false))
            .thenAnswer(
              (_) async => const CorpusManifest(
                packs: {
                  'ru': CorpusPackInfo(
                    language: 'ru',
                    file: 'ru.catalog.db.zst',
                    sha256: 'cat-ru',
                    sizeBytes: 1000,
                    version: '1.0+16',
                    modules: CorpusModulesInfo(
                      vectors: CorpusVectorInfo(
                        file: 'ru.vectors.bin.zst',
                        sha256: 'vec-ru',
                        sizeBytes: 2000,
                        modelId: 'emb-v1',
                        dims: 384,
                      ),
                    ),
                  ),
                },
              ),
            );
        when(() => manifestClient.resourceUrl(any())).thenAnswer(
          (inv) =>
              Uri.parse('https://example.test/${inv.positionalArguments[0]}'),
        );
        when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);
        when(() => resources.isLanguageInstalled('ru')).thenReturn(true);
        when(
          () => resources.isModulePresent(
            defaultEmbeddingModelId,
            isModel: true,
          ),
        ).thenReturn(true);

        final semGate = Completer<File>();
        when(
          () => resources.installModule(
            'ru.vectors.bin.zst',
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => semGate.future);

        final speechFailGate = Completer<File>();
        var speechAttempts = 0;
        when(() => resources.installSpeechModel(defaultModel)).thenAnswer((_) {
          speechAttempts++;
          if (speechAttempts == 1) {
            return Future<File>.error(StateError('first attempt failed'));
          }
          return speechFailGate.future;
        });

        tester.view.physicalSize = const Size(1200, 2200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final prefs = await SharedPreferences.getInstance();

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<CorpusManifestClient>.value(
                value: manifestClient,
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SettingsPage(
                language: 'ru',
                languages: const ['ru', 'fr'],
                prefs: prefs,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Expand Russian language card so semantic search row is visible.
        final expandRu = find.byKey(const ValueKey('settings-lang-expand-ru'));
        await tester.ensureVisible(expandRu);
        await tester.tap(expandRu);
        await tester.pumpAndSettle();

        final cubit = tester
            .element(find.byType(SettingsView))
            .read<SettingsCubit>();

        // Trigger semantic install via the module button.
        final semInstall = find.descendant(
          of: find.byKey(const ValueKey('settings-module-semantic-ru')),
          matching: find.byType(FilledButton),
        );
        await tester.ensureVisible(semInstall);
        await tester.tap(semInstall);
        await tester.pump();

        statesController.add(
          const ResourceState(
            id: 'ru.vectors.bin.zst',
            phase: ResourcePhase.extracting,
            receivedBytes: 500,
            totalBytes: 2000,
          ),
        );
        await tester.pump();
        expect(find.textContaining('Extracting'), findsOneWidget);

        statesController.add(
          const ResourceState(
            id: 'ru.vectors.bin.zst',
            phase: ResourcePhase.preparing,
          ),
        );
        await tester.pump();
        expect(find.textContaining('Preparing'), findsOneWidget);

        semGate.complete(File('/tmp/ru.vectors.bin.zst'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(cubit.state.activeModules, isEmpty);

        // Trigger speech failure for 'fr' and verify retry passes language
        // 'fr'.
        unawaited(cubit.selectModel(defaultSpeechModelId, language: 'fr'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(cubit.lastFailedSpeechModelLanguage, 'fr');

        final retryBtn = find.byKey(const ValueKey('settings-speech-retry'));
        expect(retryBtn, findsOneWidget);
        await tester.ensureVisible(retryBtn);
        await tester.tap(retryBtn);
        await tester.pump();
        expect(speechAttempts, 2);
        expect(cubit.state.downloadingModelId, defaultSpeechModelId);

        speechFailGate.complete(File('/tmp/default.model'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(cubit.state.isDownloading, isFalse);
      },
    );
  });
}
