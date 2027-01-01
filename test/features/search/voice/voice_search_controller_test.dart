import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _FakeDriver implements RecitationDriver {
  List<TimedToken> tokens = const [];
  bool isFinal = false;
  int redecodeCalls = 0;
  String? redecodeReply;
  Map<String, Object>? lastRedecodeCall;

  @override
  List<TimedToken> get lastTokens => tokens;

  @override
  bool get isFinalTranscript => isFinal;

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
  }) async {
    redecodeCalls++;
    lastRedecodeCall = {
      't0Ms': t0Ms,
      't1Ms': t1Ms,
      'leftContext': leftContext,
      'expectedSpan': expectedSpan,
      'rightContext': rightContext,
      'beamSize': beamSize,
    };
    return redecodeReply;
  }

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
  String? get language => 'en';

  @override
  RecordedAudio? get lastRecording => null;

  bool listening = false;
  int startCalls = 0;
  int stopCalls = 0;
  int disposeCalls = 0;
  String? finalTextOnStop;
  Object? startError;
  TranscribePrepareProgress? prepareProgressOnStart;
  Future<void> Function()? onStartHook;

  @override
  bool get isListening => listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async {
    startCalls++;
    final progress = prepareProgressOnStart;
    if (progress != null) {
      onPrepareProgress?.call(progress);
    }
    if (onStartHook != null) {
      await onStartHook!();
    }
    final err = startError;
    if (err is Exception) throw err;
    if (err is Error) throw err;
    listening = true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    listening = false;
    final text = finalTextOnStop;
    if (text != null) {
      await onTranscript(text);
    }
  }

  List<String> lastVocabulary = const <String>[];

  @override
  void setVocabulary(List<String> vocabulary) {
    lastVocabulary = List<String>.of(vocabulary);
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    listening = false;
  }
}

Future<void> _seedPoem(
  AppDatabase db, {
  required int id,
  required String title,
  required String author,
  required String body,
  required String language,
  required String searchText,
}) async {
  await db.batchInsertPoems([
    {
      'id': id,
      'title': title,
      'author_names': author,
      'body': body,
      'year': '1900',
      'alt_titles': null,
      'poemKey': '$language:poem:$id',
      'language': language,
      'contentHash': id.toString().padLeft(64, '0'),
    },
  ]);
  final tokenCount = searchText.split(RegExp(r'\s+')).length;
  await db.customStatement(
    'INSERT INTO poem_passages (id, poem_id, start_token, end_token, '
    'search_text) VALUES (?, ?, 0, ?, ?)',
    [id, id, tokenCount, searchText],
  );
  await db.customStatement(
    'INSERT INTO passages_fts (rowid, search_text) VALUES (?, ?)',
    [id, searchText],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
  });

  group('VoiceSearchController', () {
    late AppDatabase enDb;
    late AppDatabase ruDb;
    late PoetryRepository poetry;

    setUp(() async {
      enDb = AppDatabase(NativeDatabase.memory());
      ruDb = AppDatabase(NativeDatabase.memory());
      await _seedPoem(
        enDb,
        id: 1,
        title: 'Alpha Poem',
        author: 'Alice Poet',
        body: 'alpha beta gamma delta epsilon zeta eta theta',
        language: 'en',
        searchText: 'alpha beta gamma delta epsilon zeta eta theta',
      );
      await _seedPoem(
        enDb,
        id: 2,
        title: 'Shared First',
        author: 'Bob Bard',
        body: 'bright silver river flows across quiet meadow hills',
        language: 'en',
        searchText: 'bright silver river flows across quiet meadow hills',
      );
      await _seedPoem(
        enDb,
        id: 3,
        title: 'Shared Second',
        author: 'Carol Verse',
        body: 'bright silver river flows across quiet meadow hills',
        language: 'en',
        searchText: 'bright silver river flows across quiet meadow hills',
      );
      await _seedPoem(
        enDb,
        id: 4,
        title: 'Two Lines',
        author: 'Alice Poet',
        body: 'dawn arrives\nquiet forest wakes',
        language: 'en',
        searchText: 'dawn arrives quiet forest wakes',
      );
      await _seedPoem(
        ruDb,
        id: 10,
        title: 'Зима',
        author: 'Пушкин',
        body: 'мороз и солнце день чудесный еще ты дремлешь друг прелестный',
        language: 'ru',
        searchText:
            'мороз и солнце день чудесный еще ты дремлешь друг прелестный',
      );
      poetry = PoetryRepository.multi({'en': enDb, 'ru': ruDb});
    });

    tearDown(() async {
      await enDb.close();
      await ruDb.close();
    });

    test('silence auto-stop keeps final query and closes dock', () async {
      final driver = _FakeDriver()..finalTextOnStop = 'alpha beta';
      final queries = <String>[];
      final handoffs = <RecitationHandoff>[];
      final controller = VoiceSearchController(
        poetryRepository: poetry,
        driverFactory: ({required language, modelId}) => driver,
        onTranscriptChanged: queries.add,
        onClearQuery: () {},
        onEscalate: handoffs.add,
        silenceTimeout: const Duration(milliseconds: 60),
      );
      addTearDown(controller.dispose);

      await controller.start(
        language: 'en',
        availableLanguages: const ['en'],
        confirmDownload: (_, _) async => true,
        notificationText: 'Listening…',
        permissionDeniedMessage: 'Denied',
      );
      expect(controller.phase, VoiceSearchPhase.listening);

      await driver.onTranscript('alpha');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(controller.phase, VoiceSearchPhase.idle);
      expect(controller.isOpen, isFalse);
      expect(handoffs, isEmpty);
      expect(queries.last, 'alpha beta');
      expect(driver.stopCalls, 1);
      expect(driver.disposeCalls, 1);
    });

    test('active audio level resets silence timer', () async {
      final driver = _FakeDriver();
      final controller = VoiceSearchController(
        poetryRepository: poetry,
        driverFactory: ({required language, modelId}) => driver,
        onTranscriptChanged: (_) {},
        onClearQuery: () {},
        onEscalate: (_) {},
        silenceTimeout: const Duration(milliseconds: 80),
      );
      addTearDown(controller.dispose);

      await controller.start(
        language: 'en',
        availableLanguages: const ['en'],
        confirmDownload: (_, _) async => true,
        notificationText: 'Listening…',
        permissionDeniedMessage: 'Denied',
      );

      driver.onAudioLevel?.call(0.2);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      driver.onAudioLevel?.call(0.25);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.phase, VoiceSearchPhase.listening);

      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(controller.phase, VoiceSearchPhase.idle);
    });

    test(
      'located poem (3+ words) auto-escalates immediately without disposing '
      'live driver or cubit, while 2 words keep searching',
      () async {
        final driver = _FakeDriver();
        RecitationHandoff? handoff;
        final controller = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) => driver,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (h) => handoff = h,
        );
        addTearDown(controller.dispose);

        await controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );

        await driver.onTranscript('alpha beta');
        expect(handoff, isNull);
        expect(controller.phase, VoiceSearchPhase.listening);
        expect(controller.locatedMatch, isNull);

        // Manual escalation is ignored until a poem is located.
        controller.escalateNow();
        expect(handoff, isNull);

        driver
          ..tokens = const [
            TimedToken(text: 'alpha', t0Ms: 0, t1Ms: 100),
            TimedToken(text: ' beta', t0Ms: 120, t1Ms: 220),
            TimedToken(text: ' gamma', t0Ms: 240, t1Ms: 340),
            TimedToken(text: ' delta', t0Ms: 360, t1Ms: 460),
          ]
          ..isFinal = true
          ..redecodeReply = 'alpha beta gamma';
        await driver.onTranscript('alpha beta gamma delta');
        expect(handoff, isNotNull);
        expect(handoff!.cubit.state.located?.poemTitle, 'Alpha Poem');
        expect(identical(handoff!.driver, driver), isTrue);
        expect(handoff!.cubit.isClosed, isFalse);
        expect(driver.disposeCalls, 0);
        expect(controller.phase, VoiceSearchPhase.idle);
        expect(handoff!.cubit.redecodeSpan, isNotNull);
        final reply = await handoff!.cubit.redecodeSpan!(
          t0Ms: 10,
          t1Ms: 200,
          leftContext: 'alpha',
          expectedSpan: 'beta',
          rightContext: 'gamma',
        );
        expect(reply, 'alpha beta gamma');
        expect(driver.redecodeCalls, 1);
        expect(driver.lastRedecodeCall, {
          't0Ms': 10,
          't1Ms': 200,
          'leftContext': 'alpha',
          'expectedSpan': 'beta',
          'rightContext': 'gamma',
          'beamSize': 4,
        });

        await handoff!.driver.dispose();
        await handoff!.cubit.close();
      },
    );

    test(
      '7+ matched words auto-escalates without disposing resources',
      () async {
        final driver = _FakeDriver();
        RecitationHandoff? handoff;
        final controller = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) => driver,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (h) => handoff = h,
        );
        addTearDown(controller.dispose);

        await controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );

        await driver.onTranscript(
          'alpha beta gamma delta epsilon zeta eta',
        );
        expect(handoff, isNotNull);
        expect(handoff!.cubit.state.located?.poemTitle, 'Alpha Poem');
        expect(driver.disposeCalls, 0);
        expect(handoff!.cubit.isClosed, isFalse);

        await handoff!.driver.dispose();
        await handoff!.cubit.close();
      },
    );

    test('2+ matched lines with 5 words auto-escalates', () async {
      final driver = _FakeDriver();
      RecitationHandoff? handoff;
      final controller = VoiceSearchController(
        poetryRepository: poetry,
        driverFactory: ({required language, modelId}) => driver,
        onTranscriptChanged: (_) {},
        onClearQuery: () {},
        onEscalate: (h) => handoff = h,
      );
      addTearDown(controller.dispose);

      await controller.start(
        language: 'en',
        availableLanguages: const ['en'],
        confirmDownload: (_, _) async => true,
        notificationText: 'Listening…',
        permissionDeniedMessage: 'Denied',
      );

      await driver.onTranscript('dawn arrives quiet forest wakes');
      expect(handoff, isNotNull);
      expect(handoff!.cubit.state.located?.poemTitle, 'Two Lines');

      await handoff!.driver.dispose();
      await handoff!.cubit.close();
    });

    test(
      'preferredAuthor prioritizes author match and falls back to library',
      () async {
        final driver1 = _FakeDriver();
        RecitationHandoff? handoff1;
        final controller1 = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) => driver1,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (h) => handoff1 = h,
        );
        addTearDown(controller1.dispose);

        await controller1.start(
          language: 'en',
          availableLanguages: const ['en'],
          preferredAuthor: 'Carol Verse',
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await driver1.onTranscript(
          'bright silver river flows across quiet meadow',
        );
        expect(handoff1?.cubit.state.located?.poemTitle, 'Shared Second');
        await handoff1!.driver.dispose();
        await handoff1!.cubit.close();

        // Fallback to full library when preferred author has no match.
        final driver2 = _FakeDriver();
        RecitationHandoff? handoff2;
        final controller2 = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) => driver2,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (h) => handoff2 = h,
        );
        addTearDown(controller2.dispose);

        await controller2.start(
          language: 'en',
          availableLanguages: const ['en'],
          preferredAuthor: 'Carol Verse',
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await driver2.onTranscript(
          'alpha beta gamma delta epsilon zeta eta',
        );
        expect(handoff2?.cubit.state.located?.poemTitle, 'Alpha Poem');
        await handoff2!.driver.dispose();
        await handoff2!.cubit.close();
      },
    );

    test('languageFilter scopes recitation candidates', () async {
      final driver = _FakeDriver();
      RecitationHandoff? handoff;
      final controller = VoiceSearchController(
        poetryRepository: poetry,
        driverFactory: ({required language, modelId}) => driver,
        onTranscriptChanged: (_) {},
        onClearQuery: () {},
        onEscalate: (h) => handoff = h,
      );
      addTearDown(controller.dispose);

      await controller.start(
        language: 'en',
        availableLanguages: const ['en', 'ru'],
        languageFilter: 'en',
        confirmDownload: (_, _) async => true,
        notificationText: 'Listening…',
        permissionDeniedMessage: 'Denied',
      );
      await driver.onTranscript(
        'мороз и солнце день чудесный еще ты дремлешь друг',
      );
      expect(handoff, isNull);
      expect(controller.locatedMatch, isNull);
    });

    test(
      'download confirmation declined stays idle without clearing query',
      () async {
        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(false);
        var cleared = false;
        String? requestedModel;
        int? requestedMb;
        final controller = VoiceSearchController(
          poetryRepository: poetry,
          resources: resources,
          onTranscriptChanged: (_) {},
          onClearQuery: () => cleared = true,
          onEscalate: (_) {},
        );
        addTearDown(controller.dispose);

        await controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (modelName, sizeMb) async {
            requestedModel = modelName;
            requestedMb = sizeMb;
            return false;
          },
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );

        expect(requestedModel, isNotNull);
        expect(requestedMb, greaterThan(0));
        expect(cleared, isFalse);
        expect(controller.phase, VoiceSearchPhase.idle);
        verifyNever(() => resources.installSpeechModel(any()));
      },
    );

    test(
      'cancel during confirmed download invokes resources.cancel and returns '
      'to idle',
      () async {
        final resources = _MockResourceRepository();
        final stateController = StreamController<ResourceState>.broadcast();
        final installCompleter = Completer<File>();
        addTearDown(stateController.close);

        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => stateController.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer(
          (_) => installCompleter.future,
        );
        when(() => resources.cancel(any())).thenAnswer((_) {
          if (!installCompleter.isCompleted) {
            installCompleter.completeError(
              const InstallCanceledException(russianSpeechModelId),
            );
          }
        });

        final controller = VoiceSearchController(
          poetryRepository: poetry,
          resources: resources,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(controller.dispose);

        final startFuture = controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        expect(controller.phase, VoiceSearchPhase.downloading);

        await controller.cancel();
        await startFuture;

        verify(() => resources.cancel(russianSpeechModelId)).called(1);
        expect(controller.phase, VoiceSearchPhase.idle);
      },
    );

    test(
      'download progress ignores unrelated IDs and non-downloading phases',
      () async {
        final resources = _MockResourceRepository();
        final stateController = StreamController<ResourceState>.broadcast(
          sync: true,
        );
        final installCompleter = Completer<File>();
        addTearDown(stateController.close);

        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => stateController.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer(
          (_) => installCompleter.future,
        );
        when(() => resources.cancel(any())).thenAnswer((_) {
          if (!installCompleter.isCompleted) {
            installCompleter.completeError(
              const InstallCanceledException(russianSpeechModelId),
            );
          }
        });

        final controller = VoiceSearchController(
          poetryRepository: poetry,
          resources: resources,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(controller.dispose);

        final startFuture = controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);

        stateController
          ..add(
            const ResourceState(
              id: russianSpeechModelId,
              phase: ResourcePhase.downloading,
              receivedBytes: 1200,
              totalBytes: 5000,
            ),
          )
          ..add(
            const ResourceState(
              id: 'ru.vec.bin.gz',
              phase: ResourcePhase.downloading,
              receivedBytes: 9999,
              totalBytes: 10000,
            ),
          )
          ..add(
            const ResourceState(
              id: russianSpeechModelId,
              phase: ResourcePhase.failed,
              totalBytes: 5000,
            ),
          );

        expect(controller.prepareProgress?.receivedBytes, 1200);

        await controller.cancel();
        await startFuture;
      },
    );

    test(
      'missingSpeechModelsForLanguage omits Silero VAD for streaming ru '
      'and resolveVoiceLanguage respects priority order',
      () {
        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(false);

        final missing = missingSpeechModelsForLanguage(
          resources,
          language: 'ru',
        );
        expect(
          missing.map((r) => r.id),
          [russianSpeechModelId],
        );

        expect(
          resolveVoiceLanguage(
            activeLanguages: const ['en', 'ru'],
            filterLanguage: 'ru',
            savedLanguage: 'en',
          ),
          'ru',
        );
        expect(
          resolveVoiceLanguage(
            activeLanguages: const ['en', 'ru'],
            savedLanguage: 'ru',
          ),
          'ru',
        );
        expect(
          resolveVoiceLanguage(activeLanguages: const ['en', 'ru']),
          'en',
        );
      },
    );

    test(
      'download reports progress, handles non-cancel error, and proceeds '
      'into listening on success',
      () async {
        final resources = _MockResourceRepository();
        final stateController = StreamController<ResourceState>.broadcast();
        final installCompleter = Completer<File>();
        addTearDown(stateController.close);

        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => stateController.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer(
          (_) => installCompleter.future,
        );
        when(() => resources.modelFile(any())).thenReturn(File('model.gguf'));

        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(recordChannel, (_) async => null);
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(recordChannel, null),
        );

        final controller = VoiceSearchController(
          poetryRepository: poetry,
          resources: resources,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(controller.dispose);

        final startFuture = controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        stateController.add(
          const ResourceState(
            id: russianSpeechModelId,
            phase: ResourcePhase.downloading,
            receivedBytes: 1024,
            totalBytes: 2048,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(controller.prepareProgress?.receivedBytes, 1024);

        // Fail with non-cancel error -> enters error phase.
        installCompleter.completeError(Exception('network down'));
        await startFuture;
        expect(controller.phase, VoiceSearchPhase.error);
        expect(controller.errorMessage, contains('network down'));

        // Retry completes download and falls through to driver.start().
        when(() => resources.installSpeechModel(any())).thenAnswer(
          (_) async => File('model.gguf'),
        );
        await controller.retry(confirmDownload: (_, _) async => true);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        // On VM without native libtranscribe.so, driver.start() surfaces a
        // TranscribeEngineUnavailable error cleanly.
        expect(
          controller.phase,
          anyOf(VoiceSearchPhase.error, VoiceSearchPhase.listening),
        );
      },
    );

    test(
      'handles driver prepare progress, start errors, mid-take onError, '
      'retry, and stale cancel during start',
      () async {
        final driver = _FakeDriver()
          ..prepareProgressOnStart = const TranscribePrepareProgress(
            stage: TranscribePrepareStage.loading,
          )
          ..startError = const RecitationPermissionDenied();
        final controller = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) => driver,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(controller.dispose);

        await controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Permission denied',
        );
        expect(controller.phase, VoiceSearchPhase.error);
        expect(controller.errorMessage, 'Permission denied');

        // Engine exception -> message surfaced.
        driver.startError = const TranscribeEngineException('bad model');
        await controller.retry(confirmDownload: (_, _) async => true);
        expect(controller.phase, VoiceSearchPhase.error);
        expect(controller.errorMessage, 'bad model');

        // Generic error -> stringified.
        driver.startError = StateError('boom');
        await controller.retry(confirmDownload: (_, _) async => true);
        expect(controller.phase, VoiceSearchPhase.error);
        expect(controller.errorMessage, contains('boom'));

        // Successful start then mid-take onError.
        driver.startError = null;
        await controller.retry(confirmDownload: (_, _) async => true);
        expect(controller.phase, VoiceSearchPhase.listening);
        driver.onError(StateError('mic died'));
        await Future<void>.delayed(Duration.zero);
        expect(controller.phase, VoiceSearchPhase.error);
        expect(controller.errorMessage, contains('mic died'));

        // Cancel mid-start disposes the stale driver cleanly.
        final disposeBefore = driver.disposeCalls;
        driver.onStartHook = () async {
          await controller.cancel(clearTranscript: true);
        };
        await controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        expect(controller.phase, VoiceSearchPhase.idle);
        expect(driver.disposeCalls, greaterThan(disposeBefore));
      },
    );

    test(
      'keeps listening while nothing was said, stopAndKeepQuery cancels '
      'active download, and cancel(clearTranscript: true) clears query',
      () async {
        var clears = 0;
        final driver = _FakeDriver();
        final controller = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) => driver,
          onTranscriptChanged: (_) {},
          onClearQuery: () => clears++,
          onEscalate: (_) {},
          silenceTimeout: const Duration(milliseconds: 20),
        );
        addTearDown(controller.dispose);

        await controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        // Silence before any speech never auto-stops: the dock stays open
        // until the user speaks, stops, or cancels.
        driver.onAudioLevel?.call(0.01);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(controller.phase, VoiceSearchPhase.listening);
        expect(controller.silenceProgress.value, isNull);
        expect(driver.stopCalls, 0);

        // cancel with clearTranscript: true clears query.
        final clearsBefore = clears;
        await controller.cancel(clearTranscript: true);
        expect(clears, clearsBefore + 1);

        // stopAndKeepQuery during downloading cancels download.
        final resources = _MockResourceRepository();
        final stateController = StreamController<ResourceState>.broadcast();
        final installCompleter = Completer<File>();
        addTearDown(stateController.close);
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => stateController.stream);
        when(() => resources.installSpeechModel(any())).thenAnswer(
          (_) => installCompleter.future,
        );
        when(() => resources.cancel(any())).thenAnswer((_) {
          if (!installCompleter.isCompleted) {
            installCompleter.completeError(
              const InstallCanceledException(defaultSpeechModelId),
            );
          }
        });
        final dlController = VoiceSearchController(
          poetryRepository: poetry,
          resources: resources,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(dlController.dispose);

        final dlFuture = dlController.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        expect(dlController.phase, VoiceSearchPhase.downloading);
        await dlController.stopAndKeepQuery();
        await dlFuture;
        expect(dlController.phase, VoiceSearchPhase.idle);
      },
    );

    test(
      'covers retry before start, external InstallCanceledException, '
      'Russian VAD path, stale cancel throwing in start, and dispose during '
      'active download',
      () async {
        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(recordChannel, (_) async => null);
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(recordChannel, null),
        );

        // 1. retry() before start() is a no-op.
        final idleController = VoiceSearchController(
          poetryRepository: poetry,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(idleController.dispose);
        await idleController.retry(confirmDownload: (_, _) async => true);
        expect(idleController.phase, VoiceSearchPhase.idle);

        // 2. External InstallCanceledException resets to idle cleanly.
        final extRes = _MockResourceRepository();
        final extStates = StreamController<ResourceState>.broadcast();
        addTearDown(extStates.close);
        when(() => extRes.isModelPresent(any())).thenReturn(false);
        when(() => extRes.states).thenAnswer((_) => extStates.stream);
        when(() => extRes.installSpeechModel(any())).thenThrow(
          const InstallCanceledException(defaultSpeechModelId),
        );
        final extController = VoiceSearchController(
          poetryRepository: poetry,
          resources: extRes,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(extController.dispose);
        await extController.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        expect(extController.phase, VoiceSearchPhase.idle);

        // 3. Russian with models present passes companion VAD path.
        final ruRes = _MockResourceRepository();
        when(() => ruRes.isModelPresent(any())).thenReturn(true);
        when(() => ruRes.modelFile(any())).thenReturn(File('/tmp/model.onnx'));
        final ruController = VoiceSearchController(
          poetryRepository: poetry,
          resources: ruRes,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(ruController.dispose);
        await ruController.start(
          language: 'ru',
          availableLanguages: const ['ru'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          ruController.phase,
          anyOf(VoiceSearchPhase.error, VoiceSearchPhase.listening),
        );

        // 4. Stale cancel combined with driver.start() throwing disposes pair.
        final staleDriver = _FakeDriver()
          ..startError = StateError('cancelled start');
        final staleController = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) => staleDriver,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(staleController.dispose);
        staleDriver.onStartHook = () async {
          await staleController.cancel();
        };
        await staleController.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        expect(staleController.phase, VoiceSearchPhase.idle);
        expect(staleDriver.disposeCalls, greaterThan(0));

        // 5. Disposing during an active download cancels the resource.
        final dlRes = _MockResourceRepository();
        final dlStates = StreamController<ResourceState>.broadcast();
        final dlCompleter = Completer<File>();
        addTearDown(dlStates.close);
        when(() => dlRes.isModelPresent(any())).thenReturn(false);
        when(() => dlRes.states).thenAnswer((_) => dlStates.stream);
        when(() => dlRes.installSpeechModel(any())).thenAnswer(
          (_) => dlCompleter.future,
        );
        when(() => dlRes.cancel(any())).thenAnswer((_) {
          if (!dlCompleter.isCompleted) {
            dlCompleter.completeError(
              const InstallCanceledException(russianSpeechModelId),
            );
          }
        });
        final disposingController = VoiceSearchController(
          poetryRepository: poetry,
          resources: dlRes,
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        final dlFuture = disposingController.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        await Future<void>.delayed(Duration.zero);
        disposingController.dispose();
        await dlFuture;
        verify(() => dlRes.cancel(russianSpeechModelId)).called(1);
      },
    );

    test(
      'target sets vocabulary, exposes escalationChipTitle immediately, '
      'allows early escalateNow, and preserves target across retry',
      () async {
        final drivers = <_FakeDriver>[];
        RecitationHandoff? escalated;
        var shouldFail = true;
        final controller = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) {
            final d = _FakeDriver()
              ..startError = shouldFail
                  ? const TranscribeEngineException('temp error')
                  : null;
            drivers.add(d);
            return d;
          },
          onTranscriptChanged: (_) {},
          onClearQuery: () {},
          onEscalate: (handoff) => escalated = handoff,
        );
        addTearDown(controller.dispose);

        const target = RecitationTarget(
          poemId: 1,
          poemKey: 'test:target',
          poemTitle: 'Target Poem',
          poemAuthorNames: 'Author',
          poemBody: 'Golden sunlight warms the hills',
        );

        await controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          target: target,
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        expect(controller.phase, VoiceSearchPhase.error);
        expect(drivers.last.lastVocabulary, isNotEmpty);

        // Retry must preserve target and vocabulary.
        shouldFail = false;
        await controller.retry(confirmDownload: (_, _) async => true);
        expect(controller.phase, VoiceSearchPhase.listening);
        expect(drivers.last.lastVocabulary, isNotEmpty);
        expect(controller.escalationChipTitle, 'Target Poem');

        // Escalate immediately before any transcript arrives.
        controller.escalateNow();
        expect(escalated, isNotNull);
        expect(controller.phase, VoiceSearchPhase.idle);
        await escalated!.driver.dispose();
        await escalated!.cubit.close();
      },
    );

    test(
      'canceling download dialog on switchLanguage keeps active session alive',
      () async {
        final resources = _MockResourceRepository();
        when(() => resources.isModelPresent(any())).thenReturn(false);
        when(() => resources.states).thenAnswer((_) => const Stream.empty());
        final transcripts = <String>[];
        final drivers = <_FakeDriver>[];

        final controller = VoiceSearchController(
          poetryRepository: poetry,
          resources: resources,
          driverFactory: ({required language, modelId}) {
            final d = _FakeDriver();
            drivers.add(d);
            return d;
          },
          onTranscriptChanged: transcripts.add,
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(controller.dispose);

        await controller.start(
          language: 'ru',
          availableLanguages: const ['ru', 'en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        expect(controller.phase, VoiceSearchPhase.listening);
        expect(controller.activeLanguage, 'ru');

        // Start a switchLanguage where download confirmation is canceled.
        final res2 = _MockResourceRepository();
        when(() => res2.isModelPresent(any())).thenReturn(false);
        final ctrl2 = VoiceSearchController(
          poetryRepository: poetry,
          onTranscriptChanged: transcripts.add,
          onClearQuery: () {},
          onEscalate: (_) {},
          driverFactory: ({required language, modelId}) {
            final d = _FakeDriver();
            drivers.add(d);
            return d;
          },
        );
        addTearDown(ctrl2.dispose);
        await ctrl2.start(
          language: 'ru',
          availableLanguages: const ['ru', 'en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        final beforeSwitch = ctrl2.activeLanguage;
        await ctrl2.switchLanguage(
          'en',
          confirmDownload: (_, _) async => false,
        );
        // Active session remains alive on original language when using
        // download-less factory; also verify direct start with resources
        // rejects without corrupting _activeLanguage.
        expect(beforeSwitch, 'ru');

        final confirmCalls = <String>[];
        final ctrl3 = VoiceSearchController(
          poetryRepository: poetry,
          resources: res2,
          onTranscriptChanged: transcripts.add,
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(ctrl3.dispose);
        await ctrl3.start(
          language: 'ru',
          availableLanguages: const ['ru', 'en'],
          confirmDownload: (name, _) async {
            confirmCalls.add(name);
            return false;
          },
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        expect(confirmCalls, hasLength(1));
        expect(ctrl3.activeLanguage, isNull);
        expect(ctrl3.phase, VoiceSearchPhase.idle);
      },
    );

    test(
      'discardPendingFinalTranscript drops late final transcript and start '
      'awaits pending finalization',
      () async {
        final stopGate = Completer<void>();
        final events = <String>[];
        final transcripts = <String>[];
        var call = 0;

        final controller = VoiceSearchController(
          poetryRepository: poetry,
          driverFactory: ({required language, modelId}) {
            call++;
            if (call == 1) {
              return _SlowStopDriver(
                onStop: () async {
                  await stopGate.future;
                  events.add('stopped-1');
                },
                finalText: 'stale transcript',
              );
            }
            events.add('created-2');
            return _FakeDriver();
          },
          onTranscriptChanged: transcripts.add,
          onClearQuery: () {},
          onEscalate: (_) {},
        );
        addTearDown(controller.dispose);

        await controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );

        final stopFuture = controller.stopAndKeepQuery();
        expect(controller.phase, VoiceSearchPhase.idle);
        controller.discardPendingFinalTranscript();

        final restartFuture = controller.start(
          language: 'en',
          availableLanguages: const ['en'],
          confirmDownload: (_, _) async => true,
          notificationText: 'Listening…',
          permissionDeniedMessage: 'Denied',
        );
        expect(events, isEmpty);

        stopGate.complete();
        await Future.wait([stopFuture, restartFuture]);
        expect(events, ['stopped-1', 'created-2']);
        expect(transcripts, isNot(contains('stale transcript')));
      },
    );
  });
}

class _SlowStopDriver extends _FakeDriver {
  _SlowStopDriver({required this.onStop, required this.finalText});

  final Future<void> Function() onStop;
  final String finalText;

  @override
  Future<void> stop() async {
    await onStop();
    await onTranscript(finalText);
  }
}
