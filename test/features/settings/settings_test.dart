import 'dart:async';
import 'dart:io';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MockResourceRepository extends Mock implements ResourceRepository {}

class MockPoetryRepository extends Mock implements PoetryRepository {
  @override
  Stream<Set<String>> get onPoemsDownloaded =>
      const Stream<Set<String>>.empty();
}

void main() {
  late MockResourceRepository resources;
  late StreamController<ResourceState> statesController;
  final defaultModel = speechModelForLanguage('en');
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
        expect(resolveSelectedSpeechModelId(prefs, 'en'), defaultSpeechModelId);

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

    test('downloads model and companion VAD when not installed', () async {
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
      when(() => resources.installSpeechModel(sileroVadModel))
          .thenAnswer((_) async => File('/tmp/$sileroVadModelId'));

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
      verify(() => resources.installSpeechModel(sileroVadModel)).called(1);
      await cubit.close();
    });

    test('cancelDownload cancels active model and VAD', () async {
      final completer = Completer<File>();
      when(() => resources.installSpeechModel(russianModel))
          .thenAnswer((_) => completer.future);

      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(
        language: 'en',
        resources: resources,
        prefs: prefs,
      );

      final future = cubit.selectModel(russianSpeechModelId);
      expect(cubit.state.downloadingModelId, russianSpeechModelId);

      cubit.cancelDownload();
      verify(() => resources.cancel(russianSpeechModelId)).called(1);
      verify(() => resources.cancel(sileroVadModelId)).called(1);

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

      expect(find.textContaining('Download failed'), findsOneWidget);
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
}
