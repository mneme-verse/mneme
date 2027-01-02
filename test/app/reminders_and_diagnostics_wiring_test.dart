import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide Column, isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/diagnostics/diagnostic_error_hooks.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/features/diagnostics/diagnostics_launcher.dart';
import 'package:mneme/features/diagnostics/view/diagnostics_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/study_reminder_planner.dart';
import 'package:mneme/features/reminders/study_reminder_service.dart';
import 'package:mneme/features/reminders/widgets/reminder_opt_in_card.dart';
import 'package:mneme/features/search/models/filter_preset.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/features/search/voice/voice_search_dock.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/audio/background_recitation_service.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryStorage implements DiagnosticLogStorage {
  @override
  Future<void> clear() async {}

  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String contents) async {}
}

class _FakeBackend implements StudyReminderBackend {
  void Function(String? payload)? onTap;
  String? launchPayload;
  bool permissionGranted = true;
  bool notificationsEnabled = true;
  bool exactAlarmsAllowed = false;
  int pendingCount = 0;
  int scheduleCount = 0;
  int cancelCount = 0;
  int initCount = 0;
  int testNotificationCount = 0;
  Error? testNotificationError;

  @override
  Future<void> initialize(void Function(String? payload) onTap) async {
    initCount++;
    this.onTap = onTap;
  }

  @override
  Future<bool> requestPermission() async => permissionGranted;

  @override
  Future<bool> areNotificationsEnabled() async => notificationsEnabled;

  @override
  Future<bool> canScheduleExactAlarms() async => exactAlarmsAllowed;

  @override
  Future<bool> requestExactAlarmsPermission() async {
    exactAlarmsAllowed = true;
    return true;
  }

  @override
  Future<int> pendingNotificationCount() async => pendingCount;

  @override
  Future<String?> consumeLaunchPayload() async => launchPayload;

  @override
  Future<void> cancelIds(List<int> ids) async {
    cancelCount++;
  }

  @override
  Future<void> schedule(
    PlannedStudyReminder reminder, {
    required String channelName,
    required String channelDescription,
    String? timeZoneId,
  }) async {
    scheduleCount++;
  }

  @override
  Future<void> showTestNotification({
    required String title,
    required String body,
    required String channelName,
    required String channelDescription,
  }) async {
    final error = testNotificationError;
    if (error != null) throw error;
    testNotificationCount++;
  }
}

String _testBodyWithPoem(int count, String title) => '$count due ($title)';
String _testBodyNeutral(int count) => '$count due';

class _OneChunkDataSource implements StudyReminderDataSource {
  _OneChunkDataSource(this.dueAt);

  final DateTime dueAt;

  @override
  Future<List<StudyChunk>> loadChunks() async => <StudyChunk>[
    StudyChunk(
      id: 1,
      poemKey: 'poetree:en:1',
      chunkIndex: 0,
      startToken: 0,
      endToken: 4,
      startLine: 0,
      endLine: 0,
      excerpt: 'Line',
      status: 'mastered',
      wrongWordsCount: 0,
      totalWordsCount: 4,
      lastScore: 1,
      state: 1,
      dueMillis: dueAt.millisecondsSinceEpoch,
      lastReviewMillis: 1,
      updatedAtMillis: dueAt.millisecondsSinceEpoch,
    ),
  ];

  @override
  Future<List<StudyCard>> loadCards() async => const <StudyCard>[];

  @override
  Future<int> loadNewLearnedToday(DateTime now) async => 0;

  @override
  Future<String?> loadCorpusPoemTitle(String poemKey) async => 'Winter';
}

class _DummyCubit extends Cubit<int> {
  _DummyCubit() : super(0);
}

class _StreamingAudio implements AudioInput {
  final controller = StreamController<Uint8List>.broadcast();
  Object? startError;

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<Stream<Uint8List>> startPcm16() {
    final err = startError;
    if (err != null) return Future<Stream<Uint8List>>.error(err);
    return Future<Stream<Uint8List>>.value(controller.stream);
  }

  @override
  Future<void> stop() async {}

  @override
  void dispose() {
    unawaited(controller.close());
  }
}

class _NoopEngine implements TranscribeEngine {
  @override
  void Function(String text)? onText;

  @override
  void Function(Object error)? onError;

  @override
  String get version => 'fake';

  @override
  Future<void> prepare({
    void Function(TranscribePrepareProgress progress)? onProgress,
  }) async {}

  @override
  void begin() {}

  @override
  void feed(Float32List pcm) {}

  @override
  String text() => '';

  @override
  Future<String> finalize() async => '';

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  List<TimedToken> get lastTokens => const [];

  @override
  Future<AcousticRescoreResult?> rescoreSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async => null;

  @override
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async => null;

  @override
  void dispose() {}
}

class _NoopWakeLock implements DeviceWakeLock {
  @override
  Future<void> acquire() async {}

  @override
  Future<void> release() async {}
}

class _NoopBgRecitation implements BackgroundRecitationService {
  @override
  Future<void> start({required String title, required String text}) async {}

  @override
  Future<void> stop() async {}
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  group('AppPreferencesCubit studyReminders', () {
    test('loads, saves, dismisses prompt, and updates equality/hash', () async {
      final cubit = AppPreferencesCubit();
      await cubit.load();
      expect(cubit.state.studyReminders, const StudyReminderConfig());

      const custom = StudyReminderConfig(
        enabled: true,
        hour: 9,
        minute: 30,
        weekdays: {DateTime.monday, DateTime.friday},
      );
      final before = cubit.state;
      await cubit.setStudyReminders(custom);
      expect(cubit.state.studyReminders, custom);
      expect(cubit.state == before, isFalse);
      expect(cubit.state.hashCode, isNot(before.hashCode));

      await cubit.dismissReminderPrompt();
      expect(cubit.state.studyReminders.promptDismissed, isTrue);

      final reloaded = AppPreferencesCubit();
      await reloaded.load();
      expect(reloaded.state.studyReminders, cubit.state.studyReminders);
    });
  });

  group('AppBlocObserver and error hooks', () {
    test('records bloc errors into DiagnosticLogStore', () {
      final store = DiagnosticLogStore(storage: _MemoryStorage());
      addTearDown(store.dispose);
      final observer = AppBlocObserver(logStore: store);
      final cubit = _DummyCubit();
      addTearDown(cubit.close);

      observer
        ..onChange(cubit, const Change<int>(currentState: 0, nextState: 1))
        ..onError(cubit, StateError('boom'), StackTrace.current);

      expect(store.entries, hasLength(1));
      expect(store.entries.single.category, DiagnosticCategory.bloc);
      expect(store.entries.single.code, '_DummyCubit:StateError');
    });

    test(
      'installDiagnosticErrorHandlers captures Flutter and platform errors',
      () {
        final originalFlutterError = FlutterError.onError;
        final originalPlatformError =
            TestWidgetsFlutterBinding.instance.platformDispatcher.onError;
        final originalObserver = Bloc.observer;
        addTearDown(() {
          FlutterError.onError = originalFlutterError;
          TestWidgetsFlutterBinding.instance.platformDispatcher.onError =
              originalPlatformError;
          Bloc.observer = originalObserver;
        });

        final store = DiagnosticLogStore(storage: _MemoryStorage());
        addTearDown(store.dispose);
        installDiagnosticErrorHandlers(store);

        expect(Bloc.observer, isA<AppBlocObserver>());
        FlutterError.onError?.call(
          FlutterErrorDetails(
            exception: StateError('flutter boom'),
            stack: StackTrace.current,
          ),
        );
        final handled = TestWidgetsFlutterBinding
            .instance
            .platformDispatcher
            .onError
            ?.call(StateError('platform boom'), StackTrace.current);

        expect(handled, isFalse);
        expect(
          store.entries.any((e) => e.code == 'flutter_error:StateError'),
          isTrue,
        );
        expect(
          store.entries.any((e) => e.code == 'platform_error:StateError'),
          isTrue,
        );
      },
    );
  });

  group('App reminders & diagnostics wiring', () {
    testWidgets(
      'initializes reminders, handles launch & live openDue, lifecycle, prefs, '
      'and logs download failures',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync('mneme_app_wire_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));
        final modelDir = Directory('${tmpDir.path}/models')..createSync();
        final corpusDir = Directory('${tmpDir.path}/corpora')..createSync();
        final model = speechModelForLanguage('en');
        File('${modelDir.path}/${model.id}').writeAsStringSync('m');
        File('${corpusDir.path}/en.db.gz').writeAsStringSync('c');

        SharedPreferences.setMockInitialValues({
          'onboarding_completed': true,
          'selected_language': 'en',
          'installed_corpus_version': corpusDataVersion,
          'installed_corpus_version_en': corpusDataVersion,
          'installed_model_id': model.id,
          'installed_model_sha256': model.sha256,
        });

        final backend = _FakeBackend()..launchPayload = 'open_due';
        final logStore = DiagnosticLogStore(storage: _MemoryStorage());
        final reminderService = StudyReminderService(
          backend: backend,
          isSupported: () => true,
          timeZoneResolver: () async => 'UTC',
          onDiagnosticError: (code, error, stack) => logStore.record(
            category: DiagnosticCategory.reminder,
            code: code,
            summary: '$error',
          ),
        );
        addTearDown(logStore.dispose);
        addTearDown(reminderService.dispose);

        final resources = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
          client: MockClient((_) async => http.Response('err', 500)),
        );
        final manifestClient = CorpusManifestClient(
          client: MockClient((_) async => http.Response('err', 500)),
          manifestUrl: Uri.parse('https://example.test/manifest.json'),
          retryDelay: (_) => Duration.zero,
        );

        await tester.pumpWidget(
          App(
            databaseOpener: (_) => AppDatabase(NativeDatabase.memory()),
            studyDatabaseOpener: () => StudyDatabase(NativeDatabase.memory()),
            resources: resources,
            manifestClient: manifestClient,
            prefs: SharedPreferences.getInstance(),
            diagnosticLogStore: logStore,
            reminderService: reminderService,
          ),
        );
        await tester.pumpAndSettle();

        expect(backend.initCount, 1);

        // Live reminder tap sets pendingOpenDue and clears cleanly.
        backend.onTap?.call('open_due');
        await tester.pumpAndSettle();

        // Lifecycle transitions trigger reminder sync.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        // Prefs change triggers reminder sync.
        final homeContext = tester.element(find.byType(HomePage));
        await homeContext.read<AppPreferencesCubit>().setStudyReminders(
          const StudyReminderConfig(enabled: true),
        );
        await tester.pumpAndSettle();

        // Trigger download failure to verify diagnostic logging.
        final dlManager = homeContext.read<DownloadManagerCubit>();
        await dlManager.enqueueFts('en');
        await tester.pumpAndSettle();

        expect(
          logStore.entries.any(
            (e) => e.category == DiagnosticCategory.download,
          ),
          isTrue,
        );
      },
    );
  });

  group('HomePage reminders integration', () {
    testWidgets(
      'shows opt-in card in Due and In study, handles denied/granted/dismiss, '
      'and honors pendingOpenDue',
      (tester) async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        addTearDown(studyDb.close);

        await corpusDb
            .into(corpusDb.poems)
            .insert(
              PoemsCompanion.insert(
                poemKey: 'poetree:en:p1',
                title: 'Poem One',
                body: 'Line one\nLine two',
                authorNames: 'Author One',
                language: 'en',
                contentHash: '0' * 64,
              ),
            );
        final study = StudyRepository(studyDb);
        await study.addPoemToStudy(
          poemKey: 'poetree:en:p1',
          poemBody: 'Line one\nLine two',
        );
        final poetry = PoetryRepository(corpusDb, userPoemsDb: studyDb);

        final backend = _FakeBackend()..permissionGranted = false;
        final reminderService = StudyReminderService(
          backend: backend,
          isSupported: () => true,
        );
        addTearDown(reminderService.dispose);
        var syncCalls = 0;
        var openDueConsumed = 0;

        final prefsCubit = AppPreferencesCubit();
        await prefsCubit.load();
        addTearDown(prefsCubit.close);

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(defaultAppSettingsChannel, (call) async {
              if (call.method == 'openAppSettings') return true;
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(defaultAppSettingsChannel, null);
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<StudyReminderService>.value(
                value: reminderService,
              ),
              RepositoryProvider<StudyReminderSyncTrigger>.value(
                value: StudyReminderSyncTrigger(() => syncCalls++),
              ),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: HomePage(
                  language: 'en',
                  platform: TargetPlatform.android,
                  pendingOpenDue: true,
                  onPendingOpenDueConsumed: () => openDueConsumed++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(openDueConsumed, 1);
        expect(find.byType(ReminderOptInCard), findsOneWidget);

        // Permission denied shows snackbar with Open settings action.
        await tester.tap(find.byKey(const ValueKey('reminder-opt-in-enable')));
        await tester.pumpAndSettle();
        expect(find.text('Open settings'), findsOneWidget);
        await tester.tap(find.text('Open settings'));
        await tester.pumpAndSettle();

        // Grant permission and enable from opt-in card.
        backend.permissionGranted = true;
        await tester.tap(find.byKey(const ValueKey('reminder-opt-in-enable')));
        await tester.pumpAndSettle();
        expect(prefsCubit.state.studyReminders.enabled, isTrue);
        expect(prefsCubit.state.studyReminders.promptDismissed, isTrue);
        expect(find.byType(ReminderOptInCard), findsNothing);
        expect(syncCalls, greaterThan(0));

        // Reset to test Dismiss and In study header.
        await prefsCubit.setStudyReminders(const StudyReminderConfig());
        await tester.tap(find.text('In study'));
        await tester.pumpAndSettle();
        expect(find.byType(ReminderOptInCard), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('reminder-opt-in-dismiss')));
        await tester.pumpAndSettle();
        expect(prefsCubit.state.studyReminders.promptDismissed, isTrue);
        expect(find.byType(ReminderOptInCard), findsNothing);
      },
    );

    testWidgets('hides opt-in card on non-Android and handles missing preset', (
      tester,
    ) async {
      final corpusDb = AppDatabase(NativeDatabase.memory());
      final studyDb = StudyDatabase(NativeDatabase.memory());
      addTearDown(corpusDb.close);
      addTearDown(studyDb.close);
      final study = StudyRepository(studyDb);
      final poetry = PoetryRepository(corpusDb, userPoemsDb: studyDb);
      final prefsCubit = AppPreferencesCubit();
      await prefsCubit.load();
      await prefsCubit.setFilterPresetHidden(
        BuiltInFilterPreset.due.id,
        hidden: true,
      );
      addTearDown(prefsCubit.close);

      var openDueConsumed = 0;
      var pending = false;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Column(
                  children: [
                    TextButton(
                      onPressed: () => setState(() => pending = true),
                      child: const Text('Trigger'),
                    ),
                    Expanded(
                      child: HomePage(
                        language: 'en',
                        platform: TargetPlatform.linux,
                        pendingOpenDue: pending,
                        onPendingOpenDueConsumed: () => openDueConsumed++,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReminderOptInCard), findsNothing);

      // Update widget with pendingOpenDue=true after startup.
      await tester.tap(find.text('Trigger'));
      await tester.pumpAndSettle();
      expect(openDueConsumed, 1);
    });
  });

  group('SettingsPage reminders & diagnostics integration', () {
    testWidgets(
      'supports toggling reminders, time picker, weekdays, and opening '
      'DiagnosticsPage from Speech and About sections',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final tmpDir = Directory.systemTemp.createTempSync('mneme_set_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));
        final modelDir = Directory('${tmpDir.path}/models')..createSync();
        final corpusDir = Directory('${tmpDir.path}/corpora')..createSync();
        File('${modelDir.path}/$defaultEmbeddingModelId')
            .writeAsStringSync('emb');
        File('${corpusDir.path}/${vectorIndexFileFor('en')}')
            .writeAsStringSync('vec');
        final resources = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
        );
        final backend = _FakeBackend()
          ..permissionGranted = false
          ..notificationsEnabled = false;
        final reminderService = StudyReminderService(
          backend: backend,
          isSupported: () => true,
        );
        addTearDown(reminderService.dispose);
        final logStore = DiagnosticLogStore(storage: _MemoryStorage());
        addTearDown(logStore.dispose);
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
        await prefsCubit.load();
        await prefsCubit.setStudyReminders(
          const StudyReminderConfig(enabled: true),
        );
        addTearDown(prefsCubit.close);

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(defaultAppSettingsChannel, (call) async {
              if (call.method == 'openAppSettings') return true;
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(defaultAppSettingsChannel, null);
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<StudyReminderService>.value(
                value: reminderService,
              ),
              RepositoryProvider<StudyReminderSyncTrigger>.value(
                value: StudyReminderSyncTrigger(() {}),
              ),
              RepositoryProvider<DiagnosticLogStoreRef>.value(
                value: DiagnosticLogStoreRef(logStore),
              ),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SettingsPage(
                  language: 'en',
                  languages: const ['en'],
                  prefs: prefs,
                  isWeb: false,
                  platform: TargetPlatform.android,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listScrollable = find.byType(Scrollable).first;
        Future<void> tapVisible(
          Finder target, {
          bool scrollDown = false,
        }) async {
          if (scrollDown) {
            await tester.scrollUntilVisible(
              target,
              200,
              scrollable: listScrollable,
            );
          }
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        // Permission banner shows when notificationsEnabled is false while
        // reminders are enabled.
        final openSettingsButton = find.byKey(
          const ValueKey('settings-reminders-open-settings'),
        );
        await tester.scrollUntilVisible(
          openSettingsButton,
          200,
          scrollable: listScrollable,
        );
        await tester.ensureVisible(openSettingsButton);
        await tester.pumpAndSettle();
        expect(openSettingsButton, findsOneWidget);
        await tester.tap(openSettingsButton);
        await tester.pumpAndSettle();

        // Toggle weekday off & back on, including last-day guard.
        for (final day in [1, 2, 3, 4, 5, 6]) {
          await tapVisible(find.byKey(ValueKey('settings-reminders-day-$day')));
        }
        expect(prefsCubit.state.studyReminders.weekdays, {7});
        await tapVisible(
          find.byKey(const ValueKey('settings-reminders-day-7')),
        );
        expect(prefsCubit.state.studyReminders.weekdays, {7});
        await tapVisible(
          find.byKey(const ValueKey('settings-reminders-day-1')),
        );
        expect(prefsCubit.state.studyReminders.weekdays, {1, 7});

        // Open time picker and confirm.
        await tapVisible(find.byKey(const ValueKey('settings-reminders-time')));
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        // Toggle off.
        final toggle = find.byKey(const ValueKey('settings-reminders-toggle'));
        await tapVisible(toggle);
        expect(prefsCubit.state.studyReminders.enabled, isFalse);

        // Toggle on while denied -> snackbar with Open settings.
        await tapVisible(toggle);
        final snackOpenSettings = find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('Open settings'),
        );
        expect(snackOpenSettings, findsOneWidget);
        await tester.tap(snackOpenSettings);
        await tester.pumpAndSettle();

        // Toggle on while granted.
        backend.permissionGranted = true;
        await tapVisible(toggle);
        expect(prefsCubit.state.studyReminders.enabled, isTrue);

        // Sync with no due items -> shows none-due status line.
        await reminderService.cancelAll();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-reminders-status')),
          findsOneWidget,
        );

        // Sync with a future chunk -> shows formatted next reminder time.
        final now = DateTime.now();
        await reminderService.sync(
          config: prefsCubit.state.studyReminders,
          dataSource: _OneChunkDataSource(
            now.subtract(const Duration(days: 1)),
          ),
          dailyNewChunkLimit: 3,
          strings: const StudyReminderStrings(
            channelName: 'Study',
            channelDescription: 'Desc',
            title: 'Mneme',
            bodyWithPoem: _testBodyWithPoem,
            bodyNeutral: _testBodyNeutral,
          ),
          now: now,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Next reminder:'), findsOneWidget);

        // Test notification while OS notifications denied -> failure snackbar.
        backend
          ..notificationsEnabled = false
          ..permissionGranted = false;
        await tapVisible(find.byKey(const ValueKey('settings-reminders-test')));
        expect(
          find.textContaining('Could not send test notification'),
          findsOneWidget,
        );

        // Resume refreshes permissions; test notification succeeds when
        // granted.
        backend.notificationsEnabled = true;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        backend.testNotificationError = StateError('boom');
        await tapVisible(find.byKey(const ValueKey('settings-reminders-test')));
        expect(backend.testNotificationCount, 0);
        expect(
          find.textContaining('Could not send test notification'),
          findsOneWidget,
        );

        backend.testNotificationError = null;
        await tapVisible(find.byKey(const ValueKey('settings-reminders-test')));
        expect(backend.testNotificationCount, 1);
        expect(find.text('Test notification sent'), findsOneWidget);

        // Exact alarm opt-in button grants exact alarms and triggers sync.
        await tapVisible(
          find.byKey(const ValueKey('settings-reminders-allow-exact')),
        );
        expect(backend.exactAlarmsAllowed, isTrue);

        // Speech section no longer duplicates the Diagnostics entry.
        expect(
          find.byKey(const ValueKey('settings-diagnostics-speech')),
          findsNothing,
        );

        // Open unified Diagnostics & feedback from About section.
        await tapVisible(
          find.byKey(const ValueKey('settings-report-problem')),
          scrollDown: true,
        );
        expect(find.byType(DiagnosticsPage), findsOneWidget);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('- Exact alarms allowed: true'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'exact-alarm opt-in works without StudyReminderSyncTrigger provider',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
        await prefsCubit.load();
        addTearDown(prefsCubit.close);
        await prefsCubit.setStudyReminders(
          const StudyReminderConfig(enabled: true),
        );

        final backend = _FakeBackend();
        final reminderService = StudyReminderService(
          backend: backend,
          isSupported: () => true,
        );
        addTearDown(reminderService.dispose);

        final tempDir = Directory.systemTemp.createTempSync(
          'mneme_reminders_nosync_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final resources = ResourceRepository(
          modelDir: Directory('${tempDir.path}/models')..createSync(),
          corpusDir: Directory('${tempDir.path}/corpus')..createSync(),
        );

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<ResourceRepository>.value(value: resources),
              RepositoryProvider<StudyReminderService>.value(
                value: reminderService,
              ),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SettingsPage(
                  language: 'en',
                  languages: const ['en'],
                  prefs: prefs,
                  isWeb: false,
                  platform: TargetPlatform.android,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final button = find.byKey(
          const ValueKey('settings-reminders-allow-exact'),
        );
        await tester.scrollUntilVisible(
          button,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();

        expect(backend.exactAlarmsAllowed, isTrue);
      },
    );
  });

  group('Recitation, ChunkReview & VoiceDock diagnostics integration', () {
    testWidgets(
      'VoiceDockPanel renders Diagnostics button when onOpenDiagnostics set',
      (tester) async {
        var tapped = false;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: VoiceDockPanel(
                isOpen: true,
                phase: VoiceSearchPhase.error,
                statusLabel: 'Error',
                onCancel: () {},
                onRetry: () {},
                onOpenDiagnostics: () => tapped = true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('voice-search-open-diagnostics')),
        );
        expect(tapped, isTrue);
      },
    );

    testWidgets(
      'RecitationPage logs start/engine/stream errors and opens DiagnosticsPage',
      (tester) async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        final poetry = PoetryRepository(corpusDb);
        final store = DiagnosticLogStore(storage: _MemoryStorage());
        addTearDown(store.dispose);

        final streamAudio = _StreamingAudio();
        final driver = RecitationDriver(
          modelPath: 'fake',
          audio: streamAudio,
          openEngine: (_) => _NoopEngine(),
          wakeLock: _NoopWakeLock(),
          backgroundService: _NoopBgRecitation(),
        );
        addTearDown(driver.dispose);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<DiagnosticLogStoreRef>.value(
                value: DiagnosticLogStoreRef(store),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RecitationPage(
                language: 'en',
                driver: driver,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Mid-take stream error.
        streamAudio.controller.addError(StateError('mic dropped'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(
          store.entries.any((e) => e.code.startsWith('recitation_stream:')),
          isTrue,
        );

        // 2) Engine start error.
        streamAudio.startError = const TranscribeEngineException('engine bad');
        await tester.tap(find.byKey(const ValueKey('recitation-voice-button')));
        await tester.pumpAndSettle();
        expect(
          store.entries.any((e) => e.code.startsWith('recitation_engine:')),
          isTrue,
        );

        // 3) Unexpected start error.
        streamAudio.startError = StateError('mic broken');
        await tester.tap(find.byKey(const ValueKey('recitation-voice-button')));
        await tester.pumpAndSettle();
        expect(
          store.entries.any((e) => e.code.startsWith('recitation_start:')),
          isTrue,
        );
        expect(
          find.byKey(const ValueKey('recitation-open-diagnostics')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('recitation-open-diagnostics')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DiagnosticsPage), findsOneWidget);
      },
    );

    testWidgets(
      'ChunkReviewPage logs engine/start/stream errors and opens DiagnosticsPage',
      (tester) async {
        final corpusDb = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(corpusDb.close);
        addTearDown(studyDb.close);
        final study = StudyRepository(studyDb);
        final poetry = PoetryRepository(corpusDb, userPoemsDb: studyDb);
        final store = DiagnosticLogStore(storage: _MemoryStorage());
        addTearDown(store.dispose);

        await study.addPoemToStudy(
          poemKey: 'poetree:en:test',
          poemBody: 'Alpha beta gamma delta',
        );
        final row = (await study.studyChunks()).single;
        final item = StudyChunkItem(
          chunkId: row.id,
          poemId: 1,
          poemKey: row.poemKey,
          poemTitle: 'Test',
          authorNames: 'Author',
          language: 'en',
          poemBody: 'Alpha beta gamma delta',
          chunkIndex: 0,
          startToken: row.startToken,
          endToken: row.endToken,
          startLine: row.startLine,
          endLine: row.endLine,
          excerpt: row.excerpt,
          status: StudyChunkStatus.unlearned,
          wrongWordsCount: 0,
          totalWordsCount: row.totalWordsCount,
          lastScore: 0,
          mistakes: const [],
        );

        final streamAudio = _StreamingAudio();
        final driver = RecitationDriver(
          modelPath: 'fake',
          audio: streamAudio,
          openEngine: (_) => _NoopEngine(),
          wakeLock: _NoopWakeLock(),
          backgroundService: _NoopBgRecitation(),
        );
        addTearDown(driver.dispose);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<DiagnosticLogStoreRef>.value(
                value: DiagnosticLogStoreRef(store),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ChunkReviewPage(
                chunks: [item],
                recitationDriver: driver,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final voiceButton = find.byKey(
          const ValueKey('chunk-voice-search-button'),
        );

        // 1) Engine error.
        streamAudio.startError = const TranscribeEngineException('engine bad');
        await tester.tap(voiceButton);
        await tester.pumpAndSettle();
        expect(
          store.entries.any((e) => e.code.startsWith('chunk_engine:')),
          isTrue,
        );

        // 2) Generic start error.
        streamAudio.startError = StateError('mic broken');
        await tester.tap(voiceButton);
        await tester.pumpAndSettle();
        expect(
          store.entries.any((e) => e.code.startsWith('chunk_start:')),
          isTrue,
        );

        // 3) Mid-take stream error.
        streamAudio.startError = null;
        await tester.tap(voiceButton);
        await tester.pumpAndSettle();
        streamAudio.controller.addError(StateError('stream died'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(
          store.entries.any((e) => e.code.startsWith('chunk_stream:')),
          isTrue,
        );

        await tester.tap(
          find.byKey(const ValueKey('voice-search-open-diagnostics')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DiagnosticsPage), findsOneWidget);
      },
    );
  });
}
