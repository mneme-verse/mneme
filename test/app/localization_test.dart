import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Float32List;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/gen/app_localizations_ru.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/audio/background_recitation_service.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/background_download_service.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class _MockOnboardingCubit extends Mock implements OnboardingCubit {}

class _RecordingBackgroundDownloadService implements BackgroundDownloadService {
  final List<String> startedTexts = [];
  final List<String> updatedTexts = [];

  @override
  Future<void> start({
    required String title,
    required String text,
    int receivedBytes = 0,
    int totalBytes = 0,
  }) async {
    startedTexts.add(text);
  }

  @override
  Future<void> updateProgress({
    required String title,
    required String text,
    required int receivedBytes,
    required int totalBytes,
  }) async {
    updatedTexts.add(text);
  }

  @override
  Future<void> stop() async {}
}

class _RecordingBackgroundRecitationService
    implements BackgroundRecitationService {
  final List<String> startedTexts = [];

  @override
  Future<void> start({required String title, required String text}) async {
    startedTexts.add(text);
  }

  @override
  Future<void> stop() async {}
}

class _NoopWakeLock implements DeviceWakeLock {
  @override
  Future<void> acquire() async {}

  @override
  Future<void> release() async {}
}

class _DenyAudioInput implements AudioInput {
  const _DenyAudioInput();

  @override
  Future<bool> ensurePermission() async => false;

  @override
  Future<Stream<Uint8List>> startPcm16() =>
      throw StateError('Should not start stream without permission');

  @override
  Future<void> stop() async {}

  @override
  void dispose() {}
}

class _AllowAudioInput implements AudioInput {
  final _controller = StreamController<Uint8List>.broadcast();

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<Stream<Uint8List>> startPcm16() async => _controller.stream;

  @override
  Future<void> stop() async {}

  @override
  void dispose() {
    unawaited(_controller.close());
  }
}

class _MockTranscribeEngine extends Mock implements TranscribeEngine {}

class _NoopManifestClient extends CorpusManifestClient {
  _NoopManifestClient()
    : super(manifestUrl: Uri.parse('https://example.com/manifest.json'));

  @override
  Future<CorpusManifest> fetchManifest({bool retry = true}) async {
    return const CorpusManifest(
      packs: {
        'ru': CorpusPackInfo(
          language: 'ru',
          file: 'ru.db.gz',
          sha256: 'abc',
          sizeBytes: 10 * 1024 * 1024,
          version: corpusDataVersion,
        ),
        'en': CorpusPackInfo(
          language: 'en',
          file: 'en.db.gz',
          sha256: 'def',
          sizeBytes: 12 * 1024 * 1024,
          version: corpusDataVersion,
        ),
      },
    );
  }
}

void main() {
  setUpAll(() {
    registerFallbackValue(Float32List(0));
    registerFallbackValue(speechModelForLanguage('ru'));
    registerFallbackValue(
      const CorpusPackInfo(
        language: 'en',
        file: 'en.db.gz',
        sha256: '0',
        sizeBytes: 1,
        version: corpusDataVersion,
      ),
    );
  });

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  group('Russian plural rules', () {
    final ru = AppLocalizationsRu();

    test('formats Russian one/few/many plural forms accurately', () {
      expect(ru.poemsCount(1), '1 стихотворение');
      expect(ru.poemsCount(2), '2 стихотворения');
      expect(ru.poemsCount(5), '5 стихотворений');
      expect(ru.poemsCount(11), '11 стихотворений');
      expect(ru.poemsCount(21), '21 стихотворение');
      expect(ru.poemsCount(22), '22 стихотворения');
      expect(ru.poemsCount(25), '25 стихотворений');

      expect(ru.mistakesCount(1), '1 ошибка');
      expect(ru.mistakesCount(3), '3 ошибки');
      expect(ru.mistakesCount(5), '5 ошибок');
      expect(ru.mistakesCount(14), '14 ошибок');
      expect(ru.mistakesCount(21), '21 ошибка');

      expect(ru.savedWithMistakes(1), 'Сохранено · 1 фрагмент с ошибками');
      expect(ru.savedWithMistakes(2), 'Сохранено · 2 фрагмента с ошибками');
      expect(ru.savedWithMistakes(5), 'Сохранено · 5 фрагментов с ошибками');

      expect(ru.savedMastered(1), 'Сохранено · освоен 1 фрагмент');
      expect(ru.savedMastered(3), 'Сохранено · освоено 3 фрагмента');
      expect(ru.savedMastered(7), 'Сохранено · освоено 7 фрагментов');

      expect(ru.chunkCountPreview(0), 'Пока нет фрагментов');
      expect(
        ru.chunkCountPreview(1),
        '1 фрагмент (разделяются пустыми строками)',
      );
      expect(
        ru.chunkCountPreview(2),
        '2 фрагмента (разделяются пустыми строками)',
      );
      expect(
        ru.chunkCountPreview(5),
        '5 фрагментов (разделяются пустыми строками)',
      );

      expect(ru.blocksTrimmedMessage(1), 'Удалён 1 блок');
      expect(ru.blocksTrimmedMessage(4), 'Удалено 4 блока');
      expect(ru.blocksTrimmedMessage(11), 'Удалено 11 блоков');

      expect(
        ru.searchWholeLibraryCounts(1, 1),
        '1 автор · 1 стихотворение в библиотеке',
      );
      expect(
        ru.searchWholeLibraryCounts(2, 3),
        '2 автора · 3 стихотворения в библиотеке',
      );
      expect(
        ru.searchWholeLibraryCounts(5, 11),
        '5 авторов · 11 стихотворений в библиотеке',
      );

      expect(ru.groupMistakesCount(2, 1), '2 · 1 ошибка');
      expect(ru.groupMistakesCount(2, 4), '2 · 4 ошибки');
      expect(ru.groupMistakesCount(2, 12), '2 · 12 ошибок');

      expect(
        ru.editProgressWarningBody(1, 0),
        '1 изученный фрагмент изменён или удалён и будет сброшен. '
        'Совпадений среди неизменённых фрагментов нет.',
      );
      expect(
        ru.editProgressWarningBody(2, 1),
        '2 изученных фрагмента изменены или удалены и будут сброшены. '
        '1 неизменённый фрагмент сохранит прогресс.',
      );
      expect(
        ru.editProgressWarningBody(5, 3),
        '5 изученных фрагментов изменены или удалены и будут сброшены. '
        '3 неизменённых фрагмента сохранят прогресс.',
      );

      expect(ru.completedPoemsHeader(1), 'Прочитано 1 стихотворение');
      expect(ru.completedPoemsHeader(2), 'Прочитано 2 стихотворения');
      expect(ru.completedPoemsHeader(5), 'Прочитано 5 стихотворений');

      expect(
        ru.savedPoemsToStudy(1),
        'Сохранено 1 стихотворение в интервальное повторение',
      );
      expect(
        ru.savedPoemsToStudy(2),
        'Сохранено 2 стихотворения в интервальное повторение',
      );
      expect(
        ru.savedPoemsToStudy(5),
        'Сохранено 5 стихотворений в интервальное повторение',
      );

      expect(
        ru.savedPoemsWithMistakes(1, 2),
        'Сохранено 1 стихотворение · 2 фрагмента с ошибками',
      );
      expect(
        ru.savedPoemsMastered(2, 1),
        'Сохранено 2 стихотворения · освоен 1 фрагмент',
      );

      expect(ru.groupDueCount(3), '3 к повторению');
      expect(ru.groupUnlearnedCount(1), '1 невыученный');
      expect(ru.groupUnlearnedCount(4), '4 невыученных');
      expect(ru.sizeMegabytes('12.5'), '12.5 МБ');
    });
  });

  group('SettingsPage language selector', () {
    testWidgets(
      'switches between System, Russian, and English and fits on 360dp',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(true);
        when(() => resources.isLanguageInstalled(any())).thenReturn(false);
        when(() => resources.isLanguageInstalled('ru')).thenReturn(true);
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenReturn(false);
        when(
          () => resources.states,
        ).thenAnswer((_) => const Stream<ResourceState>.empty());
        final manifestClient = _MockCorpusManifestClient();
        when(
          () => manifestClient.fetchManifest(retry: any(named: 'retry')),
        ).thenAnswer(
          (_) async => const CorpusManifest(
            packs: {
              'ru': CorpusPackInfo(
                language: 'ru',
                file: 'ru.db.gz',
                sha256: 'abc',
                sizeBytes: 10 * 1024 * 1024,
                version: corpusDataVersion,
                modules: CorpusModulesInfo(
                  fts: ResourceFileInfo(
                    file: 'ru.fts.db.gz',
                    sha256: 'fts',
                    sizeBytes: 5 * 1024 * 1024,
                  ),
                ),
              ),
              'en': CorpusPackInfo(
                language: 'en',
                file: 'en.db.gz',
                sha256: 'def',
                sizeBytes: 12 * 1024 * 1024,
                version: corpusDataVersion,
              ),
            },
          ),
        );

        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
        await prefsCubit.load();
        addTearDown(prefsCubit.close);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<CorpusManifestClient>.value(
                value: manifestClient,
              ),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
                builder: (context, state) {
                  return MaterialApp(
                    locale: state.appLanguage.locale,
                    localizationsDelegates: appLocalizationsDelegates,
                    supportedLocales: AppLocalizations.supportedLocales,
                    home: SettingsPage(
                      language: 'ru',
                      languages: const ['ru'],
                      onToggleLanguage: (_, {required enabled}) async {},
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final switcher = find.byKey(const ValueKey('settings-app-language'));
        expect(find.text('Settings'), findsOneWidget);
        expect(find.text('App language'), findsOneWidget);
        expect(
          find.descendant(of: switcher, matching: find.text('System')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: switcher, matching: find.text('English')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: switcher, matching: find.text('Русский')),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(of: switcher, matching: find.text('Русский')),
        );
        await tester.pumpAndSettle();

        expect(prefsCubit.state.appLanguage, AppLanguage.russian);
        expect(find.text('Настройки'), findsOneWidget);
        expect(find.text('Язык приложения'), findsOneWidget);
        expect(find.text('Системный'), findsOneWidget);
        expect(find.text('Оформление'), findsOneWidget);
        expect(find.text('Размер шрифта'), findsOneWidget);
        final listScrollable = find.byType(Scrollable).first;
        final scrollableState = tester.state<ScrollableState>(listScrollable);
        for (
          var offset = 0.0;
          find.textContaining('МБ').evaluate().isEmpty &&
              offset < scrollableState.position.maxScrollExtent;
          offset += 250
        ) {
          scrollableState.position.jumpTo(
            (offset + 250).clamp(0, scrollableState.position.maxScrollExtent),
          );
          await tester.pumpAndSettle();
        }
        expect(find.textContaining('МБ'), findsWidgets);
        scrollableState.position.jumpTo(0);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.descendant(of: switcher, matching: find.text('English')),
        );
        await tester.pumpAndSettle();
        expect(prefsCubit.state.appLanguage, AppLanguage.english);
        expect(find.text('Settings'), findsOneWidget);

        await tester.tap(
          find.descendant(of: switcher, matching: find.text('System')),
        );
        await tester.pumpAndSettle();
        expect(prefsCubit.state.appLanguage, AppLanguage.system);
      },
    );
  });

  group('App root locale resolution', () {
    Widget buildRootApp(ResourceRepository resources) {
      return App(
        databaseOpener: (_) => AppDatabase(NativeDatabase.memory()),
        studyDatabaseOpener: () => StudyDatabase(NativeDatabase.memory()),
        resources: resources,
        manifestClient: _NoopManifestClient(),
        phonemizerOpener: () => null,
      );
    }

    testWidgets('follows system locale when set to system', (tester) async {
      final resources = _MockResourceRepository();
      when(
        () => resources.states,
      ).thenAnswer((_) => const Stream<ResourceState>.empty());
      when(() => resources.isLanguageInstalled(any())).thenReturn(false);
      when(() => resources.isModelPresent(any())).thenReturn(false);

      tester.platformDispatcher.localeTestValue = const Locale('ru', 'RU');
      tester.platformDispatcher.localesTestValue = const [Locale('ru', 'RU')];
      addTearDown(() {
        tester.platformDispatcher.clearLocaleTestValue();
        tester.platformDispatcher.clearLocalesTestValue();
      });

      await tester.pumpWidget(buildRootApp(resources));
      await tester.pumpAndSettle();
      expect(find.text('Выберите язык'), findsOneWidget);

      tester.platformDispatcher.localeTestValue = const Locale('de', 'DE');
      tester.platformDispatcher.localesTestValue = const [Locale('de', 'DE')];
      await tester.pumpWidget(buildRootApp(resources));
      await tester.pumpAndSettle();
      expect(find.text('Select Language'), findsOneWidget);
    });

    testWidgets('stored app_locale overrides system locale', (tester) async {
      final resources = _MockResourceRepository();
      when(
        () => resources.states,
      ).thenAnswer((_) => const Stream<ResourceState>.empty());
      when(() => resources.isLanguageInstalled(any())).thenReturn(false);
      when(() => resources.isModelPresent(any())).thenReturn(false);

      tester.platformDispatcher.localeTestValue = const Locale('en', 'US');
      tester.platformDispatcher.localesTestValue = const [Locale('en', 'US')];
      addTearDown(() {
        tester.platformDispatcher.clearLocaleTestValue();
        tester.platformDispatcher.clearLocalesTestValue();
      });
      SharedPreferences.setMockInitialValues({'app_locale': 'ru'});

      await tester.pumpWidget(buildRootApp(resources));
      await tester.pumpAndSettle();
      expect(find.text('Выберите язык'), findsOneWidget);
    });
  });

  group('Onboarding localized strings and notifications', () {
    testWidgets(
      'renders Russian tree card labels and sends catalog notification',
      (
        tester,
      ) async {
        final resources = _MockResourceRepository();
        when(
          () => resources.states,
        ).thenAnswer((_) => const Stream<ResourceState>.empty());
        final bg = _RecordingBackgroundDownloadService();
        when(
          () => resources.installCorpusPack(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async => File('/tmp/ru.db'));

        const manifest = CorpusManifest(
          packs: {
            'ru': CorpusPackInfo(
              language: 'ru',
              file: 'ru.db.gz',
              sha256: 'abc',
              sizeBytes: 100 * 1024 * 1024,
              version: corpusDataVersion,
              modules: CorpusModulesInfo(
                catalog: ResourceFileInfo(
                  file: 'ru.catalog.db.gz',
                  sha256: 'cat',
                  sizeBytes: 10 * 1024 * 1024,
                ),
                fts: ResourceFileInfo(
                  file: 'ru.fts.db.gz',
                  sha256: 'fts',
                  sizeBytes: 5 * 1024 * 1024,
                ),
              ),
            ),
            'en': CorpusPackInfo(
              language: 'en',
              file: 'en.db.gz',
              sha256: 'def',
              sizeBytes: 120 * 1024 * 1024,
              version: corpusDataVersion,
            ),
          },
        );
        final manifestClient = _MockCorpusManifestClient();
        when(
          () => manifestClient.fetchManifest(retry: any(named: 'retry')),
        ).thenAnswer((_) async => manifest);
        when(() => manifestClient.packFor(any())).thenAnswer(
          (inv) async =>
              manifest.packs[inv.positionalArguments.first as String]!,
        );
        when(
          () => manifestClient.packUrl(any()),
        ).thenReturn(Uri.parse('https://example.com/ru.db.gz'));
        when(() => manifestClient.resourceUrl(any())).thenAnswer(
          (inv) => Uri.parse(
            'https://example.com/${inv.positionalArguments.first}',
          ),
        );

        final cubit = OnboardingCubit(
          resources: resources,
          manifestClient: manifestClient,
          wakeLock: _NoopWakeLock(),
          backgroundDownloadService: bg,
          checkNetwork: () async => NetworkConnectionType.unmetered,
        );
        await cubit.loadCorpusSizes();
        addTearDown(cubit.close);

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BlocProvider<OnboardingCubit>.value(
              value: cubit,
              child: const OnboardingView(isWeb: false),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ruCard = find.byKey(const ValueKey('onboarding-lang-ru'));
        expect(
          find.descendant(
            of: ruCard,
            matching: find.textContaining('Каталог ~10 МБ'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: ruCard,
            matching: find.textContaining('в фоне'),
          ),
          findsOneWidget,
        );

        // Expand ru card and verify Russian child module labels.
        await tester.tap(find.byKey(const ValueKey('onboarding-expand-ru')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: ruCard,
            matching: find.text('Каталог авторов и названий'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: ruCard,
            matching: find.text('Распознавание речи офлайн'),
          ),
          findsOneWidget,
        );

        // Uncheck optional modules -> immediate-only summary.
        cubit.toggleModule(
          'ru',
          fts: false,
          semantic: false,
          speechModel: false,
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: ruCard,
            matching: find.text('Каталог ~10 МБ'),
          ),
          findsOneWidget,
        );

        // Tap continue -> localized notification text sent to background
        // service.
        await tester.ensureVisible(
          find.byKey(const ValueKey('onboarding-continue-button')),
        );
        await tester.tap(
          find.byKey(const ValueKey('onboarding-continue-button')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(cubit.corpusNotificationText, 'Скачивание каталога стихов');
        expect(cubit.modelNotificationText, 'Скачивание модели речи');
        expect(bg.startedTexts, contains('Скачивание каталога стихов'));
      },
    );

    testWidgets('renders Russian web catalog subtitles and cellular note', (
      tester,
    ) async {
      final resources = _MockResourceRepository();
      when(
        () => resources.states,
      ).thenAnswer((_) => const Stream<ResourceState>.empty());
      final manifestClient = _MockCorpusManifestClient();
      when(
        () => manifestClient.fetchManifest(retry: any(named: 'retry')),
      ).thenAnswer(
        (_) async => const CorpusManifest(
          packs: {
            'ru': CorpusPackInfo(
              language: 'ru',
              file: 'ru.db.gz',
              sha256: 'abc',
              sizeBytes: 100 * 1024 * 1024,
              version: corpusDataVersion,
              modules: CorpusModulesInfo(
                catalog: ResourceFileInfo(
                  file: 'ru.catalog.db.gz',
                  sha256: 'cat',
                  sizeBytes: 10 * 1024 * 1024,
                ),
              ),
            ),
          },
        ),
      );
      final webCubit = OnboardingCubit(
        resources: resources,
        manifestClient: manifestClient,
        isWeb: true,
        checkNetwork: () async => NetworkConnectionType.unmetered,
      );
      await webCubit.loadCorpusSizes();
      addTearDown(webCubit.close);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BlocProvider<OnboardingCubit>.value(
            value: webCubit,
            child: const OnboardingView(isWeb: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final ruCard = find.byKey(const ValueKey('onboarding-lang-ru'));
      expect(
        find.descendant(
          of: ruCard,
          matching: find.textContaining('Каталог ~10 МБ'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('onboarding-expand-ru')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('onboarding-mod-ru-speech')),
        findsNothing,
      );

      final cellularCubit = OnboardingCubit(
        resources: resources,
        manifestClient: manifestClient,
        isWeb: false,
        checkNetwork: () async => NetworkConnectionType.cellular,
      );
      await cellularCubit.loadCorpusSizes();
      addTearDown(cellularCubit.close);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BlocProvider<OnboardingCubit>.value(
            value: cellularCubit,
            child: const OnboardingView(isWeb: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('onboarding-cellular-note')),
        findsOneWidget,
      );
    });

    testWidgets('assigns Russian notification texts on retry', (tester) async {
      final cubit = _MockOnboardingCubit();
      final failed = OnboardingState(
        phase: OnboardingPhase.failed,
        language: 'ru',
        error: StateError('network'),
      );
      when(() => cubit.state).thenReturn(failed);
      when(() => cubit.stream).thenAnswer((_) => Stream.value(failed));
      when(() => cubit.installLanguages(any())).thenAnswer((_) async {});

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BlocProvider<OnboardingCubit>.value(
            value: cubit,
            child: const OnboardingView(isWeb: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Повторить'));
      verify(
        () => cubit.corpusNotificationText = 'Скачивание каталога стихов',
      ).called(1);
      verify(
        () => cubit.modelNotificationText = 'Скачивание модели речи',
      ).called(1);
      verify(() => cubit.installLanguages(['ru'])).called(1);
    });

    test(
      'OnboardingCubit forwards localized catalog notification text',
      () async {
        final resources = _MockResourceRepository();
        final statesController = StreamController<ResourceState>.broadcast();
        addTearDown(statesController.close);
        when(() => resources.states).thenAnswer((_) => statesController.stream);
        final bg = _RecordingBackgroundDownloadService();
        when(
          () => resources.installCorpusPack(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async {
          statesController.add(
            const ResourceState(
              id: 'ru.db.gz',
              phase: ResourcePhase.downloading,
              receivedBytes: 100,
              totalBytes: 200,
            ),
          );
          return File('/tmp/ru.db');
        });

        final manifestClient = _MockCorpusManifestClient();
        when(() => manifestClient.packFor(any())).thenAnswer(
          (_) async => const CorpusPackInfo(
            language: 'ru',
            file: 'ru.db.gz',
            sha256: 'abc',
            sizeBytes: 100 * 1024 * 1024,
            version: corpusDataVersion,
          ),
        );
        when(
          () => manifestClient.packUrl(any()),
        ).thenReturn(Uri.parse('https://example.com/ru.db.gz'));

        final cubit =
            OnboardingCubit(
                resources: resources,
                manifestClient: manifestClient,
                wakeLock: _NoopWakeLock(),
                backgroundDownloadService: bg,
                checkNetwork: () async => NetworkConnectionType.unmetered,
              )
              ..corpusNotificationText = 'Загрузка корпуса стихов'
              ..modelNotificationText = 'Загрузка модели речи';
        addTearDown(cubit.close);

        await cubit.installLanguages(const ['ru']);
        expect(bg.startedTexts, contains('Загрузка корпуса стихов'));
      },
    );
  });

  group('Recitation localized strings and notifications', () {
    TranscribeEngine makeEngine() {
      final engine = _MockTranscribeEngine();
      when(
        () => engine.prepare(onProgress: any(named: 'onProgress')),
      ).thenAnswer((_) async {});
      when(engine.begin).thenAnswer((_) async {});
      when(() => engine.setVocabulary(any())).thenReturn(null);
      when(() => engine.feed(any())).thenReturn(null);
      when(engine.finalize).thenAnswer((_) async => '');
      when(engine.dispose).thenReturn(null);
      return engine;
    }

    test('RecitationDriver sends custom notificationText', () async {
      final bg = _RecordingBackgroundRecitationService();
      final driver = RecitationDriver(
        modelPath: '/tmp/m',
        audio: _AllowAudioInput(),
        openEngine: (_) => makeEngine(),
        wakeLock: _NoopWakeLock(),
        backgroundService: bg,
        notificationText: 'Слушаю чтение вслух…',
      );
      await driver.start();
      await driver.dispose();
      expect(bg.startedTexts, ['Слушаю чтение вслух…']);
    });

    testWidgets('RecitationPage shows Russian permission denied message', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bg = _RecordingBackgroundRecitationService();
      final driver = RecitationDriver(
        modelPath: '/tmp/m',
        audio: const _DenyAudioInput(),
        openEngine: (_) => makeEngine(),
        wakeLock: _NoopWakeLock(),
        backgroundService: bg,
      );
      addTearDown(driver.dispose);

      await tester.pumpWidget(
        RepositoryProvider<PoetryRepository>(
          create: (_) => PoetryRepository(db),
          child: MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: RecitationPage(
              language: 'ru',
              modelId: russianSpeechModelId,
              driver: driver,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Наизусть').first);
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Нет доступа к микрофону.'),
        findsOneWidget,
      );
      expect(driver.notificationText, 'Слушаю чтение наизусть…');
    });

    testWidgets('ChunkReviewPage shows Russian permission denied message', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        await studyDb.close();
      });
      final study = StudyRepository(studyDb);
      final bg = _RecordingBackgroundRecitationService();
      final driver = RecitationDriver(
        modelPath: '/tmp/m',
        audio: const _DenyAudioInput(),
        openEngine: (_) => makeEngine(),
        wakeLock: _NoopWakeLock(),
        backgroundService: bg,
      );
      addTearDown(driver.dispose);

      const chunk = StudyChunkItem(
        chunkId: 1,
        poemId: 1,
        poemKey: 'ru:1',
        poemTitle: 'Зимнее утро',
        authorNames: 'Александр Пушкин',
        language: 'ru',
        poemBody: 'Мороз и солнце;\nдень чудесный!',
        chunkIndex: 0,
        startToken: 0,
        endToken: 5,
        startLine: 1,
        endLine: 2,
        excerpt: 'Мороз и солнце;\nдень чудесный!',
        status: StudyChunkStatus.unlearned,
        wrongWordsCount: 0,
        totalWordsCount: 5,
        lastScore: 0,
        mistakes: [],
      );

      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<PoetryRepository>.value(
              value: PoetryRepository(db),
            ),
            RepositoryProvider<StudyRepository>.value(value: study),
          ],
          child: MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ChunkReviewPage(
              chunks: const [chunk],
              recitationDriver: driver,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chunk-voice-search-button')));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Нет доступа к микрофону.'),
        findsOneWidget,
      );
      expect(driver.notificationText, 'Слушаю чтение наизусть…');
    });
  });
}
