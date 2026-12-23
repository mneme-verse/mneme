import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/home/bloc/home_cubit.dart';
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

class MockPoetryRepository extends Mock implements PoetryRepository {}

class MockHomeCubit extends MockCubit<HomeState> implements HomeCubit {}

void main() {
  late MockResourceRepository resources;
  late StreamController<ResourceState> statesController;

  setUpAll(() {
    registerFallbackValue(tinyAsrEnRuUkModel);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    resources = MockResourceRepository();
    statesController = StreamController<ResourceState>.broadcast(sync: true);
    when(() => resources.states).thenAnswer((_) => statesController.stream);
    when(() => resources.isModelPresent(any())).thenReturn(false);
    when(
      () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
    ).thenReturn(false);
    when(() => resources.cancel(any())).thenReturn(null);
  });

  tearDown(() async {
    await statesController.close();
  });

  group('SelectedSpeechModel', () {
    test('stores mutable value and works with RepositoryProvider.value', () {
      final holder = SelectedSpeechModel(russianSpeechModelId);
      expect(holder.value, russianSpeechModelId);
      holder.value = tinyAsrEnRuUkModelId;
      expect(holder.value, tinyAsrEnRuUkModelId);
    });
  });

  group('resolveSelectedSpeechModelId', () {
    test(
      'defaults to language primary model and validates stored value',
      () async {
        final prefs = await SharedPreferences.getInstance();
        expect(resolveSelectedSpeechModelId(prefs, 'ru'), russianSpeechModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'en'), defaultSpeechModelId);

        await prefs.setString(selectedSpeechModelPrefKey, tinyAsrEnRuUkModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'ru'), tinyAsrEnRuUkModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'en'), tinyAsrEnRuUkModelId);
        expect(resolveSelectedSpeechModelId(prefs, 'fr'), defaultSpeechModelId);

        await prefs.setString(selectedSpeechModelPrefKey, 'unknown-model');
        expect(resolveSelectedSpeechModelId(prefs, 'ru'), russianSpeechModelId);
      },
    );
  });

  group('SettingsCubit', () {
    test(
      'switches immediately when target model and VAD are installed',
      () async {
        when(
          () => resources.isModelPresent(russianSpeechModelId),
        ).thenReturn(true);
        when(() => resources.isModelPresent(sileroVadModelId)).thenReturn(true);
        when(
          () => resources.isModelPresent(tinyAsrEnRuUkModelId),
        ).thenReturn(true);
        when(
          () => resources.isModelPresent(tinyAsrVadModelId),
        ).thenReturn(true);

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

        await cubit.selectModel(tinyAsrEnRuUkModelId);

        expect(cubit.state.selectedModelId, tinyAsrEnRuUkModelId);
        expect(changedTo, tinyAsrEnRuUkModelId);
        expect(
          prefs.getString(selectedSpeechModelPrefKey),
          tinyAsrEnRuUkModelId,
        );
        expect(prefs.getString('installed_model_id'), tinyAsrEnRuUkModelId);
        verifyNever(() => resources.installSpeechModel(any()));
        await cubit.close();
      },
    );

    test('downloads model and companion VAD when not installed', () async {
      when(
        () => resources.isModelPresent(russianSpeechModelId),
      ).thenReturn(true);
      when(() => resources.isModelPresent(sileroVadModelId)).thenReturn(true);
      when(
        () => resources.installSpeechModel(tinyAsrEnRuUkModel),
      ).thenAnswer((_) async {
        statesController.add(
          const ResourceState(
            id: tinyAsrEnRuUkModelId,
            phase: ResourcePhase.downloading,
            receivedBytes: 1000,
            totalBytes: 2000,
          ),
        );
        return File('/tmp/$tinyAsrEnRuUkModelId');
      });
      when(
        () => resources.installSpeechModel(tinyAsrVadModel),
      ).thenAnswer((_) async => File('/tmp/$tinyAsrVadModelId'));

      final prefs = await SharedPreferences.getInstance();
      String? changedTo;
      final cubit = SettingsCubit(
        language: 'ru',
        resources: resources,
        prefs: prefs,
        onModelChanged: (id) => changedTo = id,
      );

      await cubit.selectModel(tinyAsrEnRuUkModelId);

      expect(cubit.state.selectedModelId, tinyAsrEnRuUkModelId);
      expect(cubit.state.isDownloading, isFalse);
      expect(changedTo, tinyAsrEnRuUkModelId);
      verify(() => resources.installSpeechModel(tinyAsrEnRuUkModel)).called(1);
      verify(() => resources.installSpeechModel(tinyAsrVadModel)).called(1);
      await cubit.close();
    });

    test('cancelDownload cancels active model and VAD', () async {
      final completer = Completer<File>();
      when(
        () => resources.installSpeechModel(tinyAsrEnRuUkModel),
      ).thenAnswer((_) => completer.future);

      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(
        language: 'ru',
        resources: resources,
        prefs: prefs,
      );

      final future = cubit.selectModel(tinyAsrEnRuUkModelId);
      expect(cubit.state.downloadingModelId, tinyAsrEnRuUkModelId);

      cubit.cancelDownload();
      verify(() => resources.cancel(tinyAsrEnRuUkModelId)).called(1);
      verify(() => resources.cancel(tinyAsrVadModelId)).called(1);

      completer.completeError(
        const InstallCanceledException(tinyAsrEnRuUkModelId),
      );
      await future;

      expect(cubit.state.isDownloading, isFalse);
      expect(cubit.state.selectedModelId, russianSpeechModelId);
      expect(cubit.state.error, isNull);
      await cubit.close();
    });

    test('surfaces error when model download fails', () async {
      when(
        () => resources.installSpeechModel(tinyAsrEnRuUkModel),
      ).thenThrow(StateError('network offline'));

      final prefs = await SharedPreferences.getInstance();
      final cubit = SettingsCubit(
        language: 'ru',
        resources: resources,
        prefs: prefs,
      );

      await cubit.selectModel(tinyAsrEnRuUkModelId);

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
      'on web switches selection without downloading or touching gate prefs',
      () async {
        SharedPreferences.setMockInitialValues({
          'installed_model_id': 'sherpa-onnx-wasm-streaming',
          'installed_model_sha256': '0' * 64,
        });
        final prefs = await SharedPreferences.getInstance();
        String? changedTo;
        final cubit = SettingsCubit(
          language: 'ru',
          resources: resources,
          prefs: prefs,
          isWeb: true,
          onModelChanged: (id) => changedTo = id,
        );

        await cubit.load();
        expect(cubit.state.isWeb, isTrue);
        expect(cubit.state.selectedModelId, russianSpeechModelId);
        expect(cubit.state.models.every((m) => m.isInstalled), isTrue);

        await cubit.selectModel(tinyAsrEnRuUkModelId);

        expect(cubit.state.selectedModelId, tinyAsrEnRuUkModelId);
        expect(changedTo, tinyAsrEnRuUkModelId);
        expect(
          prefs.getString(selectedSpeechModelPrefKey),
          tinyAsrEnRuUkModelId,
        );
        expect(
          prefs.getString('installed_model_id'),
          'sherpa-onnx-wasm-streaming',
        );
        expect(
          prefs.getString('installed_model_sha256'),
          '0' * 64,
        );
        verifyNever(() => resources.installSpeechModel(any()));
        await cubit.close();
      },
    );
  });

  group('SettingsPage', () {
    testWidgets('renders available models and switches on tap', (tester) async {
      when(
        () => resources.isModelPresent(russianSpeechModelId),
      ).thenReturn(true);
      when(() => resources.isModelPresent(sileroVadModelId)).thenReturn(true);
      when(
        () => resources.isModelPresent(tinyAsrEnRuUkModelId),
      ).thenReturn(true);
      when(() => resources.isModelPresent(tinyAsrVadModelId)).thenReturn(true);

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
      expect(find.text('tinyasr (Zipformer)'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('speech-model-$tinyAsrEnRuUkModelId')),
      );
      await tester.pumpAndSettle();

      expect(changedTo, tinyAsrEnRuUkModelId);
    });

    testWidgets('shows download progress, cancel button, and error banner', (
      tester,
    ) async {
      final completer = Completer<File>();
      when(
        () => resources.isModelPresent(defaultSpeechModelId),
      ).thenReturn(true);
      when(
        () => resources.installSpeechModel(tinyAsrEnRuUkModel),
      ).thenAnswer((_) => completer.future);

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
        find.byKey(const ValueKey('speech-model-$tinyAsrEnRuUkModelId')),
      );
      await tester.pump();
      statesController.add(
        const ResourceState(
          id: tinyAsrEnRuUkModelId,
          phase: ResourcePhase.downloading,
        ),
      );
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      statesController.add(
        const ResourceState(
          id: tinyAsrEnRuUkModelId,
          phase: ResourcePhase.downloading,
          receivedBytes: 10 * 1024 * 1024,
          totalBytes: 32 * 1024 * 1024,
        ),
      );
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('10 of 32 MB'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      verify(() => resources.cancel(tinyAsrEnRuUkModelId)).called(1);

      completer.completeError(
        const InstallCanceledException(tinyAsrEnRuUkModelId),
      );
      await tester.pumpAndSettle();

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.textContaining('Download failed'), findsNothing);
    });

    testWidgets('shows error banner when download fails', (tester) async {
      when(
        () => resources.isModelPresent(defaultSpeechModelId),
      ).thenReturn(true);
      when(
        () => resources.installSpeechModel(tinyAsrEnRuUkModel),
      ).thenThrow(StateError('boom'));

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
        find.byKey(const ValueKey('speech-model-$tinyAsrEnRuUkModelId')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Download failed'), findsOneWidget);
    });

    testWidgets('HomeView settings button opens SettingsPage', (tester) async {
      final poetryRepo = MockPoetryRepository();
      final homeCubit = MockHomeCubit();
      when(
        () => homeCubit.state,
      ).thenReturn(HomeLoaded([], hasReachedMax: true));
      when(
        () => resources.isModelPresent(defaultSpeechModelId),
      ).thenReturn(true);

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<PoetryRepository>.value(value: poetryRepo),
            RepositoryProvider<ResourceRepository>.value(value: resources),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BlocProvider<HomeCubit>.value(
              value: homeCubit,
              child: const HomeView(language: 'en'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-settings-button')));
      await tester.pumpAndSettle();

      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('on web allows switching models and shows WebAssembly labels', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      String? changedTo;

      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(
              language: 'ru',
              prefs: prefs,
              isWeb: true,
              onModelChanged: (id) => changedTo = id,
            ),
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
      expect(find.text('WebAssembly'), findsNWidgets(2));

      await tester.tap(
        find.byKey(const ValueKey('speech-model-$tinyAsrEnRuUkModelId')),
      );
      await tester.pumpAndSettle();

      expect(changedTo, tinyAsrEnRuUkModelId);
      verifyNever(() => resources.installSpeechModel(any()));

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

      expect(find.text('Zipformer EN (sherpa-onnx)'), findsOneWidget);
      expect(
        find.text('Streaming English model (WebAssembly)'),
        findsOneWidget,
      );
    });
  });
}
