import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show TargetPlatform;
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/recitation/audio/recorded_audio.dart';
import 'package:mneme/recitation/engine/transcribe_progress.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingShardLoader implements CorpusShardLoader {
  _TrackingShardLoader(this.payloads);

  final Map<String, ShardPayload?> payloads;
  final List<String> requested = <String>[];

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) async {
    final key = '$language/$shardId';
    requested.add(key);
    return payloads[key];
  }
}

class _FakeRecitationDriver implements RecitationDriver {
  @override
  List<TimedToken> get lastTokens => const [];

  @override
  bool get isFinalTranscript => false;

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
  String get modelPath => 'fake';

  @override
  String? get vadModelPath => null;

  @override
  String? get language => 'ru';

  @override
  RecordedAudio? get lastRecording => null;

  bool _listening = false;

  @override
  bool get isListening => _listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async {
    _listening = true;
  }

  @override
  Future<void> stop() async {
    _listening = false;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> dispose() async {
    _listening = false;
  }

  void emitTranscript(String text) {
    unawaited(Future.value(onTranscript(text)));
  }
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'RecitationCubit + VoiceSearchController auto-downloads undownloaded '
    'passages_fts match, re-aligns transcript, and escalates',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Зимнее утро',
          'author_names': 'Александр Пушкин',
          'body': '',
          'year': '1829',
          'poemKey': 'ru:winter',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPassages([
        {
          'poem_id': 1,
          'start_token': 0,
          'end_token': 12,
          'search_text':
              'мороз и солнце день чудесный еще ты дремлешь друг прелестный',
        },
      ]);
      await db.customStatement(
        'INSERT INTO passages_fts (rowid, search_text) VALUES (1, ?)',
        ['мороз и солнце день чудесный еще ты дремлешь друг прелестный'],
      );

      final loader = _TrackingShardLoader({
        'ru/s1': const ShardPayload(
          poemBodies: [
            (
              poemKey: 'ru:winter',
              body:
                  'Мороз и солнце; день чудесный!\n'
                  'Еще ты дремлешь, друг прелестный',
            ),
          ],
          passages: [
            (
              poemKey: 'ru:winter',
              startToken: 0,
              endToken: 12,
              searchText:
                  'мороз и солнце день чудесный '
                  'еще ты дремлешь друг прелестный',
            ),
          ],
        ),
      });
      final poetry = PoetryRepository(db, shardLoader: loader);
      final guard = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );

      final escalated = Completer<RecitationHandoff>();
      late _FakeRecitationDriver fakeDriver;
      final controller = VoiceSearchController(
        poetryRepository: poetry,
        autoDownloadGuard: guard,
        driverFactory: ({required language, modelId}) =>
            fakeDriver = _FakeRecitationDriver(),
        onTranscriptChanged: (_) {},
        onClearQuery: () {},
        onEscalate: (handoff) {
          if (!escalated.isCompleted) escalated.complete(handoff);
        },
      );
      addTearDown(controller.dispose);

      await controller.start(
        language: 'ru',
        availableLanguages: const ['ru'],
        confirmDownload: (_, _) async => true,
        notificationText: 'Listening',
        permissionDeniedMessage: 'Denied',
      );

      fakeDriver.emitTranscript(
        'мороз и солнце день чудесный еще ты дремлешь друг прелестный',
      );

      final handoff = await escalated.future.timeout(
        const Duration(seconds: 3),
      );
      expect(loader.requested, ['ru/s1']);
      expect(handoff.cubit.state.located?.poemKey, 'ru:winter');
      await handoff.driver.dispose();
      await handoff.cubit.close();
      await poetry.waitForPendingShardMerges();
    },
  );

  test(
    'RecitationCubit respects AutoDownloadPolicy.off',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Зимнее утро',
          'author_names': 'Александр Пушкин',
          'body': '',
          'year': '1829',
          'poemKey': 'ru:winter',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPassages([
        {
          'poem_id': 1,
          'start_token': 0,
          'end_token': 12,
          'search_text':
              'мороз и солнце день чудесный еще ты дремлешь друг прелестный',
        },
      ]);
      await db.customStatement(
        'INSERT INTO passages_fts (rowid, search_text) VALUES (1, ?)',
        ['мороз и солнце день чудесный еще ты дремлешь друг прелестный'],
      );

      final prefs = AppPreferencesCubit(
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      addTearDown(prefs.close);
      await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.off);

      final loader = _TrackingShardLoader({
        'ru/s1': const ShardPayload(
          poemBodies: [
            (poemKey: 'ru:winter', body: 'Мороз и солнце день чудесный'),
          ],
          passages: [],
        ),
      });
      final poetry = PoetryRepository(db, shardLoader: loader);
      final guard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      final cubit = RecitationCubit(
        poetryRepository: poetry,
        autoDownloadGuard: guard,
      );
      addTearDown(cubit.close);

      cubit.start();
      await cubit.onTranscript(
        'мороз и солнце день чудесный еще ты дремлешь друг прелестный',
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(loader.requested, isEmpty);
      expect(cubit.state.located, isNull);
    },
  );

  test(
    'RecitationCubit prefetch handles preferred author, rank lead/tie, '
    'cellular retry, failure, and already-downloaded paths',
    () async {
      final base = AppDatabase(NativeDatabase.memory());
      addTearDown(base.close);
      await base.batchInsertPoems([
        {
          'id': 1,
          'title': 'Poem A',
          'author_names': 'Preferred Poet',
          'body': '',
          'year': '1830',
          'poemKey': 'en:a',
          'language': 'en',
          'contentHash': 'a' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
        {
          'id': 2,
          'title': 'Poem B',
          'author_names': 'Other Poet',
          'body': '',
          'year': '1831',
          'poemKey': 'en:b',
          'language': 'en',
          'contentHash': 'b' * 64,
          'shard_id': 's2',
          'body_downloaded': 0,
        },
      ]);

      RecitationCandidate makeCandidate({
        required int poemId,
        required String poemKey,
        required String author,
        required String shardId,
        double? ftsRank,
      }) => RecitationCandidate(
        passageId: poemId,
        poemId: poemId,
        poemKey: poemKey,
        poemTitle: poemKey,
        poemAuthorNames: author,
        poemBody: '',
        startToken: 0,
        endToken: 10,
        language: 'en',
        shardId: shardId,
        bodyDownloaded: false,
        ftsRank: ftsRank,
        isStrongPassageMatch: true,
      );

      final allPoems = await base.select(base.poems).get();
      final poemA = allPoems.firstWhere((p) => p.poemKey == 'en:a');
      final poemB = allPoems.firstWhere((p) => p.poemKey == 'en:b');

      // 1) Preferred author selects preferred candidate even behind another.
      final repo1 = _StubRecitationRepo(
        db: AppDatabase(NativeDatabase.memory()),
        candidates: [
          makeCandidate(
            poemId: 2,
            poemKey: 'en:b',
            author: 'Other Poet',
            shardId: 's2',
            ftsRank: -20,
          ),
          makeCandidate(
            poemId: 1,
            poemKey: 'en:a',
            author: 'Preferred Poet',
            shardId: 's1',
            ftsRank: -10,
          ),
        ],
        poemsByKey: {'en:a': poemA},
        loadBehavior: (poem) async => poem.copyWith(
          body: 'alpha beta gamma delta epsilon',
          bodyDownloaded: true,
        ),
      );
      addTearDown(repo1.closeDb);
      final guard1 = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      final cubit1 = RecitationCubit(
        poetryRepository: repo1,
        preferredAuthor: 'Preferred Poet',
        autoDownloadGuard: guard1,
      );
      addTearDown(cubit1.close);
      cubit1.start();
      await cubit1.onTranscript('alpha beta gamma delta epsilon');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(repo1.loadedKeys, ['en:a']);

      // 2) Multiple strong poems with clear rank lead downloads winner;
      //    duplicate poem with better rank updates bestRankByPoem.
      final repo2 = _StubRecitationRepo(
        db: AppDatabase(NativeDatabase.memory()),
        candidates: [
          makeCandidate(
            poemId: 1,
            poemKey: 'en:a',
            author: 'Preferred Poet',
            shardId: 's1',
            ftsRank: -12,
          ),
          makeCandidate(
            poemId: 1,
            poemKey: 'en:a',
            author: 'Preferred Poet',
            shardId: 's1',
            ftsRank: -18,
          ),
          makeCandidate(
            poemId: 2,
            poemKey: 'en:b',
            author: 'Other Poet',
            shardId: 's2',
            ftsRank: -5,
          ),
          makeCandidate(
            poemId: 2,
            poemKey: 'en:b',
            author: 'Other Poet',
            shardId: 's2',
            ftsRank: -6,
          ),
          makeCandidate(
            poemId: 3,
            poemKey: 'en:c',
            author: 'Third Poet',
            shardId: 's3',
            ftsRank: -7,
          ),
        ],
        poemsByKey: {'en:a': poemA, 'en:b': poemB},
        // Returns null -> marks shard failed.
        loadBehavior: (_) async => null,
      );
      final guard2 = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      addTearDown(repo2.closeDb);
      final cubit2 = RecitationCubit(
        poetryRepository: repo2,
        autoDownloadGuard: guard2,
      );
      addTearDown(cubit2.close);
      cubit2.start();
      await cubit2.onTranscript('alpha beta gamma delta epsilon');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(repo2.loadedKeys, ['en:a']);
      expect(guard2.isShardFailed('en/s1'), isTrue);

      // 3) Cellular blocked invokes callback; allow retry runs & handles throw.
      final prefs = AppPreferencesCubit(
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      addTearDown(prefs.close);
      await prefs.load();
      var network = NetworkConnectionType.cellular;
      final guard3 = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => network,
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      final repo3 = _StubRecitationRepo(
        db: AppDatabase(NativeDatabase.memory()),
        candidates: [
          makeCandidate(
            poemId: 1,
            poemKey: 'en:a',
            author: 'Preferred Poet',
            shardId: 's1',
            ftsRank: -15,
          ),
        ],
        poemsByKey: {'en:a': poemA},
        loadBehavior: (_) async => throw StateError('boom'),
      );
      addTearDown(repo3.closeDb);
      void Function()? retry;
      final cubit3 = RecitationCubit(
        poetryRepository: repo3,
        autoDownloadGuard: guard3,
        onCellularAutoDownloadBlocked: (cb) => retry = cb,
      );
      addTearDown(cubit3.close);
      cubit3.start();
      await cubit3.onTranscript('alpha beta gamma delta epsilon');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(retry, isNotNull);
      expect(repo3.loadedKeys, isEmpty);

      network = NetworkConnectionType.unmetered;
      retry!();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(repo3.loadedKeys, ['en:a']);
      expect(guard3.isShardFailed('en/s1'), isTrue);

      // 4) Already downloaded poem on refetch triggers loadedOk without calling
      //    ensurePoemBodyLoaded.
      final repo4 = _StubRecitationRepo(
        db: AppDatabase(NativeDatabase.memory()),
        candidates: [
          makeCandidate(
            poemId: 1,
            poemKey: 'en:a',
            author: 'Preferred Poet',
            shardId: 's1',
            ftsRank: -15,
          ),
        ],
        poemsByKey: {
          'en:a': poemA.copyWith(
            body: 'alpha beta gamma delta epsilon',
            bodyDownloaded: true,
          ),
        },
        loadBehavior: (_) async => throw StateError('should not load'),
      );
      addTearDown(repo4.closeDb);
      final guard4 = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      final cubit4 = RecitationCubit(
        poetryRepository: repo4,
        autoDownloadGuard: guard4,
      );
      addTearDown(cubit4.close);
      cubit4.start();
      await cubit4.onTranscript('alpha beta gamma delta epsilon');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(repo4.loadedKeys, isEmpty);
      expect(guard4.isShardFailed('en/s1'), isFalse);
    },
  );

  test(
    'RecitationCubit re-aligns and escalates when external shard download '
    'finishes while speculative slot is busy',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Зимнее утро',
          'author_names': 'Александр Пушкин',
          'body': '',
          'year': '1829',
          'poemKey': 'ru:winter',
          'language': 'ru',
          'contentHash': '1' * 64,
          'shard_id': 's1',
          'body_downloaded': 0,
        },
      ]);
      await db.batchInsertPassages([
        {
          'poem_id': 1,
          'start_token': 0,
          'end_token': 12,
          'search_text':
              'мороз и солнце день чудесный еще ты дремлешь друг прелестный',
        },
      ]);
      await db.customStatement(
        'INSERT INTO passages_fts (rowid, search_text) VALUES (1, ?)',
        ['мороз и солнце день чудесный еще ты дремлешь друг прелестный'],
      );

      final loader = _TrackingShardLoader({
        'ru/s1': const ShardPayload(
          poemBodies: [
            (
              poemKey: 'ru:winter',
              body:
                  'Мороз и солнце; день чудесный!\n'
                  'Еще ты дремлешь, друг прелестный',
            ),
          ],
          passages: [],
        ),
      });
      final poetry = PoetryRepository(db, shardLoader: loader);
      final guard = AutoDownloadGuard(
        checkNetwork: () async => NetworkConnectionType.unmetered,
        isWeb: false,
      );
      // Simulate SearchCubit holding the single speculative slot.
      expect(guard.tryAcquireSpeculativeSlot(), isTrue);

      final escalated = Completer<RecitationHandoff>();
      late _FakeRecitationDriver fakeDriver;
      final controller = VoiceSearchController(
        poetryRepository: poetry,
        autoDownloadGuard: guard,
        driverFactory: ({required language, modelId}) =>
            fakeDriver = _FakeRecitationDriver(),
        onTranscriptChanged: (_) {},
        onClearQuery: () {},
        onEscalate: (handoff) {
          if (!escalated.isCompleted) escalated.complete(handoff);
        },
      );
      addTearDown(controller.dispose);

      await controller.start(
        language: 'ru',
        availableLanguages: const ['ru'],
        confirmDownload: (_, _) async => true,
        notificationText: 'Listening',
        permissionDeniedMessage: 'Denied',
      );

      fakeDriver.emitTranscript(
        'мороз и солнце день чудесный еще ты дремлешь друг прелестный',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(escalated.isCompleted, isFalse);
      expect(loader.requested, isEmpty);

      // External caller (e.g. SearchCubit) downloads the shard and emits
      // onPoemsDownloaded.
      final catalogPoem = (await poetry.getPoemByKey(
        'ru:winter',
        language: 'ru',
      ))!;
      final hydrated = await poetry.ensurePoemBodyLoaded(
        catalogPoem,
        language: 'ru',
      );
      expect(hydrated?.bodyDownloaded, isTrue);
      guard.releaseSpeculativeSlot();

      final handoff = await escalated.future.timeout(
        const Duration(seconds: 3),
      );
      expect(handoff.cubit.state.located?.poemKey, 'ru:winter');
      await handoff.driver.dispose();
      await handoff.cubit.close();
      await poetry.waitForPendingShardMerges();
    },
  );
}

class _StubRecitationRepo extends PoetryRepository {
  _StubRecitationRepo({
    required this.db,
    required this.candidates,
    required this.poemsByKey,
    required this.loadBehavior,
  }) : super(db, shardLoader: _TrackingShardLoader(const {}));

  final AppDatabase db;
  final List<RecitationCandidate> candidates;
  final Map<String, Poem> poemsByKey;
  final Future<Poem?> Function(Poem poem) loadBehavior;
  final List<String> loadedKeys = <String>[];

  Future<void> closeDb() => db.close();

  @override
  Future<List<RecitationCandidate>> findCandidatePassages(
    List<String> termKeys, {
    int limit = 5,
    String? language,
  }) async => candidates;

  @override
  Future<Poem?> getPoemByKey(String poemKey, {String? language}) async =>
      poemsByKey[poemKey];

  @override
  Future<Poem?> ensurePoemBodyLoaded(
    Poem poem, {
    String? language,
    bool awaitMerge = false,
  }) async {
    loadedKeys.add(poem.poemKey);
    return loadBehavior(poem);
  }
}
