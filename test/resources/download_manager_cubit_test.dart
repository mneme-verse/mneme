import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

class _MockPoetryRepository extends Mock implements PoetryRepository {}

class _MockSemanticSearchService extends Mock
    implements SemanticSearchService {}

void main() {
  setUpAll(() {
    registerFallbackValue(speechModelForLanguage('ru'));
  });

  group('DownloadManagerCubit', () {
    late _MockResourceRepository resources;
    late _MockCorpusManifestClient manifestClient;
    late StreamController<ResourceState> states;
    late DownloadManagerCubit cubit;

    const manifest = CorpusManifest(
      embeddingModel: EmbeddingModelInfo(
        id: 'rubert-mini-frida',
        file: defaultEmbeddingModelId,
        sha256: 'emb',
        sizeBytes: 28 * 1024 * 1024,
        dims: 312,
      ),
      packs: {
        'ru': CorpusPackInfo(
          language: 'ru',
          file: 'ru.catalog.db.gz',
          sha256: 'cat',
          sizeBytes: 11 * 1024 * 1024,
          version: '1.0+16',
          modules: CorpusModulesInfo(
            fts: ResourceFileInfo(
              file: 'ru.fts.db.gz',
              sha256: 'fts',
              sizeBytes: 73 * 1024 * 1024,
            ),
            vectors: CorpusVectorInfo(
              file: 'ru.vec.bin.gz',
              sha256: 'vec',
              sizeBytes: 20 * 1024 * 1024,
              modelId: 'rubert-mini-frida',
              dims: 312,
            ),
          ),
        ),
      },
    );

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      resources = _MockResourceRepository();
      manifestClient = _MockCorpusManifestClient();
      states = StreamController<ResourceState>.broadcast();
      when(() => resources.states).thenAnswer((_) => states.stream);
      when(() => resources.cancel(any())).thenReturn(null);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);
      when(() => resources.isModelPresent(any())).thenReturn(false);
      when(() => resources.isCorpusPackPresent(any())).thenReturn(false);
      when(() => manifestClient.fetchManifestPreferCache(retry: false))
          .thenAnswer((_) async => manifest);
      when(() => manifestClient.resourceUrl(any())).thenAnswer(
        (inv) =>
            Uri.parse('https://example.test/${inv.positionalArguments[0]}'),
      );
      when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

      cubit = DownloadManagerCubit(
        resources: resources,
        manifestClient: manifestClient,
        resolvePrefs: SharedPreferences.getInstance,
        isWeb: false,
      );
    });

    tearDown(() async {
      await cubit.close();
      await states.close();
    });

    test('orders sequential background queue by priority', () async {
      final started = <String>[];
      final gates = <String, Completer<File>>{};
      when(
        () => resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((inv) {
        final id = inv.positionalArguments[0] as String;
        started.add(id);
        final c = Completer<File>();
        gates[id] = c;
        return c.future;
      });
      when(() => resources.installSpeechModel(any())).thenAnswer((inv) {
        final r = inv.positionalArguments[0] as LockedResource;
        started.add(r.id);
        final c = Completer<File>();
        gates[r.id] = c;
        return c.future;
      });

      final semFuture = cubit.enqueueSemantic('ru');
      await Future<void>.delayed(Duration.zero);
      // Semantic starts immediately as first background slot.
      expect(started, [defaultEmbeddingModelId]);

      final speechFuture = cubit.enqueueSpeechModel(
        language: 'ru',
        modelId: russianSpeechModelId,
      );
      final ftsFuture = cubit.enqueueFts('ru');
      await Future<void>.delayed(Duration.zero);
      // Still only semantic running; FTS & speech are queued.
      expect(started, [defaultEmbeddingModelId]);
      expect(
        cubit.state.taskFor(DownloadManagerCubit.ftsTaskId('ru'))?.isQueued,
        isTrue,
      );
      expect(
        cubit.state
            .taskFor(
              DownloadManagerCubit.speechModelTaskId(russianSpeechModelId),
            )
            ?.isQueued,
        isTrue,
      );

      gates[defaultEmbeddingModelId]!.complete(File('/tmp/emb'));
      await Future<void>.delayed(Duration.zero);
      gates['ru.vec.bin.gz']!.complete(File('/tmp/vec'));
      await semFuture;
      await Future<void>.delayed(Duration.zero);

      // FTS must run BEFORE speechModel despite being enqueued later.
      expect(started.last, 'ru.fts.db.gz');
      gates['ru.fts.db.gz']!.complete(File('/tmp/fts'));
      await ftsFuture;
      await Future<void>.delayed(Duration.zero);

      expect(started.last, russianSpeechModelId);
      gates[russianSpeechModelId]!.complete(File('/tmp/model'));
      await Future<void>.delayed(Duration.zero);
      final vad = requiredVadModelFor(russianSpeechModelId);
      if (vad != null) {
        gates[vad.id]!.complete(File('/tmp/vad'));
      }
      await speechFuture;
    });

    test(
      'urgent task starts immediately without waiting behind background slot',
      () async {
        final ftsGate = Completer<File>();
        final speechGate = Completer<File>();
        final started = <String>[];
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((inv) {
          started.add(inv.positionalArguments[0] as String);
          return ftsGate.future;
        });
        when(() => resources.installSpeechModel(any())).thenAnswer((inv) {
          final r = inv.positionalArguments[0] as LockedResource;
          started.add(r.id);
          return speechGate.future;
        });

        final ftsFuture = cubit.enqueueFts('ru');
        await Future<void>.delayed(Duration.zero);
        expect(started, ['ru.fts.db.gz']);

        final urgentFuture = cubit.enqueueSpeechModel(
          language: 'ru',
          modelId: russianSpeechModelId,
          priority: DownloadPriority.urgent,
        );
        await Future<void>.delayed(Duration.zero);
        expect(started, containsAll(['ru.fts.db.gz', russianSpeechModelId]));

        ftsGate.complete(File('/tmp/fts'));
        speechGate.complete(File('/tmp/speech'));
        await Future<void>.delayed(Duration.zero);
        expect(await ftsFuture, isTrue);
        expect(await urgentFuture, isTrue);
      },
    );

    test(
      'deduplicates active task and upgrades queued task to urgent',
      () async {
        final embGate = Completer<File>();
        final speechGate = Completer<File>();
        var speechCalls = 0;
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((inv) {
          final id = inv.positionalArguments[0] as String;
          if (id == defaultEmbeddingModelId) return embGate.future;
          return Future<File>.value(File('/tmp/vec'));
        });
        when(() => resources.installSpeechModel(any())).thenAnswer((_) {
          speechCalls++;
          return speechGate.future;
        });

        final semFuture = cubit.enqueueSemantic('ru');
        await Future<void>.delayed(Duration.zero);

        final first = cubit.enqueueSpeechModel(
          language: 'ru',
          modelId: russianSpeechModelId,
        );
        final second = cubit.enqueueSpeechModel(
          language: 'ru',
          modelId: russianSpeechModelId,
          priority: DownloadPriority.urgent,
        );
        await Future<void>.delayed(Duration.zero);

        expect(speechCalls, 1);
        expect(
          cubit.state
              .taskFor(
                DownloadManagerCubit.speechModelTaskId(russianSpeechModelId),
              )
              ?.isDownloading,
          isTrue,
        );

        embGate.complete(File('/tmp/emb'));
        speechGate.complete(File('/tmp/speech'));
        await Future<void>.delayed(Duration.zero);
        expect(await first, isTrue);
        expect(await second, isTrue);
        expect(await semFuture, isTrue);
      },
    );

    test(
      'cancelTask aborts without marking failed and emits canceled event',
      () async {
        final gate = Completer<File>();
        final events = <DownloadCompletionEvent>[];
        final sub = cubit.events.listen(events.add);
        addTearDown(sub.cancel);

        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) => gate.future);
        when(() => resources.cancel('ru.fts.db.gz')).thenAnswer((_) {
          if (!gate.isCompleted) {
            gate.completeError(const InstallCanceledException('ru.fts.db.gz'));
          }
        });

        final future = cubit.enqueueFts('ru');
        await Future<void>.delayed(Duration.zero);
        cubit.cancelTask(DownloadManagerCubit.ftsTaskId('ru'));

        expect(await future, isFalse);
        await Future<void>.delayed(Duration.zero);
        expect(
          cubit.state.taskFor(DownloadManagerCubit.ftsTaskId('ru')),
          isNull,
        );
        expect(cubit.state.hasFailedDownloads, isFalse);
        expect(events.single.canceled, isTrue);
        expect(events.single.notifyUser, isFalse);
      },
    );

    test('retryTask re-enqueues a failed task and recovers', () async {
      var attempt = 0;
      when(
        () => resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) async {
        attempt++;
        if (attempt == 1) throw const SocketException('offline');
        return File('/tmp/fts');
      });

      final firstOk = await cubit.enqueueFts('ru');
      expect(firstOk, isFalse);
      expect(
        cubit.state.taskFor(DownloadManagerCubit.ftsTaskId('ru'))?.isFailed,
        isTrue,
      );

      final retryOk = await cubit.retryTask(
        DownloadManagerCubit.ftsTaskId('ru'),
      );
      expect(retryOk, isTrue);
      expect(cubit.state.hasFailedDownloads, isFalse);
    });

    test(
      'setForegroundWaiting suppresses completion SnackBar notification',
      () async {
        final events = <DownloadCompletionEvent>[];
        final sub = cubit.events.listen(events.add);
        addTearDown(sub.cancel);

        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async => File('/tmp/fts'));

        final id = DownloadManagerCubit.ftsTaskId('ru');
        cubit.setForegroundWaiting(id, waiting: true);
        expect(await cubit.enqueueFts('ru'), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(events.last.succeeded, isTrue);
        expect(events.last.notifyUser, isFalse);

        cubit.setForegroundWaiting(id, waiting: false);
        expect(await cubit.enqueueFts('ru'), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(events.last.succeeded, isTrue);
        expect(events.last.notifyUser, isTrue);
      },
    );

    test(
      'LanguageDownloadSelection copyWith, equality, hashCode, and '
      'DownloadTask.progress',
      () {
        const a = LanguageDownloadSelection(enabled: true, fts: true);
        final b = a.copyWith(semantic: true, speechModel: true);
        final c = b.copyWith();
        expect(b == c, isTrue);
        expect(b.hashCode, c.hashCode);
        expect(a == b, isFalse);

        final authorTask = DownloadTask(
          id: DownloadManagerCubit.authorTaskId('Pushkin', language: 'ru'),
          kind: DownloadTaskKind.authorPoems,
          language: 'ru',
          authorName: 'Pushkin',
          status: DownloadTaskStatus.downloading,
          priority: DownloadPriority.authorPoems,
          completedCount: 3,
          totalCount: 6,
          createdAt: DateTime(2026),
        );
        expect(authorTask.progress, 0.5);

        final byteTask = DownloadTask(
          id: 't1',
          kind: DownloadTaskKind.fts,
          language: 'ru',
          status: DownloadTaskStatus.downloading,
          priority: DownloadPriority.fts,
          receivedBytes: 25,
          totalBytes: 100,
          createdAt: DateTime(2026),
        );
        expect(byteTask.progress, 0.25);

        final indetTask = byteTask.copyWith(receivedBytes: 0, totalBytes: 0);
        expect(indetTask.progress, isNull);

        // State sorting & aggregate progress combining bytes and author counts.
        final state = DownloadManagerState(
          tasks: {
            'q2': byteTask.copyWith(
              status: DownloadTaskStatus.queued,
              receivedBytes: 0,
              totalBytes: 0,
            ),
            'q1': DownloadTask(
              id: 'q1',
              kind: DownloadTaskKind.fts,
              language: 'en',
              status: DownloadTaskStatus.queued,
              priority: DownloadPriority.fts,
              createdAt: DateTime(2025),
            ),
            'd1': authorTask,
          },
        );
        expect(state.activeTasks.map((t) => t.id).toList(), [
          authorTask.id,
          'q1',
          't1',
        ]);
        expect(state.aggregateProgress, 0.5);
      },
    );

    test(
      'setForegroundWaiting reference counting, enqueueSpeechModel fast path, '
      'dismissTask, clearFinished, and retryTask edge cases',
      () async {
        final id = DownloadManagerCubit.ftsTaskId('ru');
        cubit
          ..setForegroundWaiting(id, waiting: true)
          ..setForegroundWaiting(id, waiting: true)
          ..setForegroundWaiting(id, waiting: false)
          ..setForegroundWaiting(id, waiting: false);

        // retryTask on unknown id returns false.
        expect(await cubit.retryTask('unknown'), isFalse);

        // enqueueSpeechModel when already present persists and notifies.
        String? notifiedModel;
        final notifiedCubit = DownloadManagerCubit(
          resources: resources,
          manifestClient: manifestClient,
          resolvePrefs: SharedPreferences.getInstance,
          onSpeechModelInstalled: (modelId, {language}) {
            notifiedModel = '$language:$modelId';
          },
          isWeb: false,
        );
        addTearDown(notifiedCubit.close);
        when(() => resources.isModelPresent(russianSpeechModelId))
            .thenReturn(true);
        expect(
          await notifiedCubit.enqueueSpeechModel(
            language: 'ru',
            modelId: russianSpeechModelId,
          ),
          isTrue,
        );
        expect(notifiedModel, 'ru:$russianSpeechModelId');

        // dismissTask and clearFinished keep active tasks and drop failed ones.
        final gate = Completer<File>();
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((inv) {
          final resId = inv.positionalArguments[0] as String;
          if (resId == 'ru.fts.db.gz') {
            return Future<File>.error(const SocketException('offline'));
          }
          return gate.future;
        });

        await cubit.enqueueFts('ru');
        final activeFuture = cubit.enqueueSemantic('ru');
        await Future<void>.delayed(Duration.zero);

        // retryTask on an active task returns the existing future.
        final retryActive = cubit.retryTask(
          DownloadManagerCubit.semanticTaskId('ru'),
        );
        expect(cubit.state.taskFor('ru.fts.db.gz')?.isFailed, isTrue);

        // dismissTask ignores active tasks and removes failed tasks.
        cubit.dismissTask(DownloadManagerCubit.semanticTaskId('ru'));
        expect(
          cubit.state.taskFor(DownloadManagerCubit.semanticTaskId('ru')),
          isNotNull,
        );
        cubit.dismissTask('ru.fts.db.gz');
        expect(cubit.state.taskFor('ru.fts.db.gz'), isNull);

        // Re-fail FTS and call clearFinished while semantic is still active.
        await cubit.enqueueFts('ru', priority: DownloadPriority.urgent);
        cubit.clearFinished();
        expect(cubit.state.taskFor('ru.fts.db.gz'), isNull);
        expect(
          cubit.state.taskFor(DownloadManagerCubit.semanticTaskId('ru')),
          isNotNull,
        );

        // Trigger resource progress stream inside _runResourceBatch.
        states.add(
          const ResourceState(
            id: defaultEmbeddingModelId,
            phase: ResourcePhase.downloading,
            receivedBytes: 1024,
            totalBytes: 2048,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          cubit.state
              .taskFor(DownloadManagerCubit.semanticTaskId('ru'))
              ?.receivedBytes,
          1024,
        );

        cubit.cancelTask(DownloadManagerCubit.semanticTaskId('ru'));
        gate.completeError(
          const InstallCanceledException(defaultEmbeddingModelId),
        );
        expect(await activeFuture, isFalse);
        expect(await retryActive, isFalse);
        // retryTask on a canceled task returns false.
        expect(
          await cubit.retryTask(DownloadManagerCubit.semanticTaskId('ru')),
          isFalse,
        );
      },
    );

    test(
      'enqueueLanguageCatalog, enqueueAuthorPoems, enqueueOnboardingModules, '
      'shared resource cancel guard, and skipped manifest modules',
      () async {
        final semanticService = _MockSemanticSearchService();
        when(semanticService.invalidate).thenReturn(null);
        when(() => semanticService.warmUp(any())).thenAnswer((_) async {});
        var semanticCallbackCalled = false;
        String? speechCallbackModel;
        final managedCubit = DownloadManagerCubit(
          resources: resources,
          manifestClient: manifestClient,
          semanticSearch: semanticService,
          onSemanticInstalled: (_) async {
            semanticCallbackCalled = true;
          },
          onSpeechModelInstalled: (modelId, {language}) {
            speechCallbackModel = modelId;
          },
          resolvePrefs: SharedPreferences.getInstance,
          isWeb: false,
        );
        addTearDown(managedCubit.close);

        // 1. enqueueLanguageCatalog streams catalog progress events.
        final catGate = Completer<void>();
        final catFuture = managedCubit.enqueueLanguageCatalog(
          'ru',
          onToggleLanguage: (lang, {required enabled}) async {
            states
              ..add(
                const ResourceState(
                  id: 'other.file',
                  phase: ResourcePhase.downloading,
                  receivedBytes: 10,
                  totalBytes: 100,
                ),
              )
              ..add(
                const ResourceState(
                  id: 'ru.catalog.db.gz',
                  phase: ResourcePhase.downloading,
                  receivedBytes: 512,
                ),
              )
              ..add(
                const ResourceState(
                  id: 'ru.catalog.db.gz',
                  phase: ResourcePhase.downloading,
                  receivedBytes: 1024,
                  totalBytes: 2048,
                ),
              );
            await catGate.future;
          },
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          managedCubit.state
              .taskFor(DownloadManagerCubit.catalogTaskId('ru'))
              ?.receivedBytes,
          1024,
        );
        catGate.complete();
        expect(await catFuture, isTrue);

        // 2. enqueueAuthorPoems forwards progress and cancellation callback.
        final poetry = _MockPoetryRepository();
        when(
          () => poetry.downloadAuthorPoems(
            any(),
            language: any(named: 'language'),
            languages: any(named: 'languages'),
            isCancelled: any(named: 'isCancelled'),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer((inv) async {
          final isCancelled =
              inv.namedArguments[#isCancelled] as bool Function()?;
          final onProgress =
              inv.namedArguments[#onProgress] as void Function(int, int)?;
          expect(isCancelled?.call(), isFalse);
          onProgress?.call(2, 4);
          return 4;
        });
        expect(
          await managedCubit.enqueueAuthorPoems(
            authorName: 'Pushkin',
            poetry: poetry,
            language: 'ru',
            priority: DownloadPriority.urgent,
          ),
          isTrue,
        );

        // 3. Shared resource cancel guard (_isResourceNeededByOtherActive).
        const dualManifest = CorpusManifest(
          embeddingModel: EmbeddingModelInfo(
            id: 'rubert-mini-frida',
            file: defaultEmbeddingModelId,
            sha256: 'emb',
            sizeBytes: 1000,
            dims: 312,
          ),
          packs: {
            'ru': CorpusPackInfo(
              language: 'ru',
              file: 'ru.catalog.db.gz',
              sha256: 'cat',
              sizeBytes: 100,
              version: '1.0+16',
              modules: CorpusModulesInfo(
                vectors: CorpusVectorInfo(
                  file: 'ru.vec.bin.gz',
                  sha256: 'vru',
                  sizeBytes: 100,
                  modelId: 'rubert-mini-frida',
                  dims: 312,
                ),
              ),
            ),
            'en': CorpusPackInfo(
              language: 'en',
              file: 'en.catalog.db.gz',
              sha256: 'cat',
              sizeBytes: 100,
              version: '1.0+16',
              modules: CorpusModulesInfo(
                vectors: CorpusVectorInfo(
                  file: 'en.vec.bin.gz',
                  sha256: 'ven',
                  sizeBytes: 100,
                  modelId: 'rubert-mini-frida',
                  dims: 312,
                ),
              ),
            ),
          },
        );
        when(() => manifestClient.fetchManifestPreferCache(retry: false))
            .thenAnswer((_) async => dualManifest);
        final embGate = Completer<File>();
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((inv) {
          if (inv.positionalArguments[0] == defaultEmbeddingModelId) {
            return embGate.future;
          }
          return Future<File>.value(File('/tmp/vec'));
        });
        final ruSem = managedCubit.enqueueSemantic('ru');
        final enSem = managedCubit.enqueueSemantic('en');
        await Future<void>.delayed(Duration.zero);
        managedCubit.cancelTask(DownloadManagerCubit.semanticTaskId('ru'));
        // Because enSem still needs defaultEmbeddingModelId, cancel is skipped.
        verifyNever(() => resources.cancel(defaultEmbeddingModelId));
        embGate.complete(File('/tmp/emb'));
        expect(await ruSem, isFalse);
        expect(await enSem, isTrue);
        expect(semanticCallbackCalled, isTrue);

        // 4. enqueueOnboardingModules + speechModel download callback.
        when(() => resources.installSpeechModel(any()))
            .thenAnswer((_) async => File('/tmp/model'));
        when(() => manifestClient.fetchManifestPreferCache(retry: false))
            .thenAnswer((_) async => manifest);
        managedCubit.enqueueOnboardingModules(
          const {
            'ru': LanguageDownloadSelection(
              enabled: true,
              fts: true,
              semantic: true,
              speechModel: true,
            ),
          },
          isWeb: false,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(speechCallbackModel, russianSpeechModelId);

        // 5. Missing FTS/vectors in manifest sets skipped and suppresses notify.
        final events = <DownloadCompletionEvent>[];
        final sub = managedCubit.events.listen(events.add);
        addTearDown(sub.cancel);
        when(() => manifestClient.fetchManifestPreferCache(retry: false))
            .thenAnswer((_) async => const CorpusManifest(packs: {}));
        expect(await managedCubit.enqueueFts('en'), isTrue);
        expect(await managedCubit.enqueueSemantic('en'), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(events.every((e) => !e.notifyUser), isTrue);
      },
    );

    test(
      'tracks extracting and preparing phases for catalog and FTS tasks',
      () async {
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        final states = StreamController<ResourceState>.broadcast(sync: true);
        addTearDown(states.close);
        when(() => resources.states).thenAnswer((_) => states.stream);
        when(() => resources.cancel(any())).thenReturn(null);
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenReturn(false);
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((_) async => File('/tmp/fts'));
        when(() => manifestClient.fetchManifestPreferCache(retry: false))
            .thenAnswer(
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
                },
              ),
            );
        when(() => manifestClient.resourceUrl(any())).thenAnswer(
          (inv) =>
              Uri.parse('https://example.test/${inv.positionalArguments[0]}'),
        );
        when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

        final ftsGate = Completer<void>();
        final cubit = DownloadManagerCubit(
          resources: resources,
          manifestClient: manifestClient,
          onFtsInstalled: (lang) async {
            states.add(
              const ResourceState(
                id: 'ru.fts.db.zst',
                phase: ResourcePhase.extracting,
                receivedBytes: 500,
                totalBytes: 2000,
              ),
            );
            await ftsGate.future;
          },
          isWeb: false,
        );
        addTearDown(cubit.close);

        final ftsFuture = cubit.enqueueFts('ru');
        await Future<void>.delayed(Duration.zero);
        var task = cubit.state.taskFor(DownloadManagerCubit.ftsTaskId('ru'))!;
        expect(task.status, DownloadTaskStatus.extracting);
        expect(task.isExtracting, isTrue);
        expect(task.progress, 0.25);
        expect(cubit.state.hasExtractingTasks, isTrue);
        expect(cubit.state.aggregateProgress, 0.25);

        states.add(
          const ResourceState(
            id: 'ru.fts.db.zst',
            phase: ResourcePhase.preparing,
          ),
        );
        task = cubit.state.taskFor(DownloadManagerCubit.ftsTaskId('ru'))!;
        expect(task.status, DownloadTaskStatus.preparing);
        expect(task.isPreparing, isTrue);
        expect(task.progress, isNull);
        expect(cubit.state.aggregateProgress, isNull);
        expect(cubit.state.activeTasks.first.id, task.id);

        states.add(
          const ResourceState(
            id: 'ru.fts.db.zst',
            phase: ResourcePhase.extracting,
          ),
        );
        task = cubit.state.taskFor(DownloadManagerCubit.ftsTaskId('ru'))!;
        expect(task.progress, isNull);

        ftsGate.complete();
        expect(await ftsFuture, isTrue);

        // Catalog task extracting & preparing transitions.
        final catGate = Completer<void>();
        final catFuture = cubit.enqueueLanguageCatalog(
          'ru',
          onToggleLanguage: (lang, {required enabled}) async {
            states
              ..add(
                const ResourceState(
                  id: 'ru.catalog.db.zst',
                  phase: ResourcePhase.extracting,
                  receivedBytes: 250,
                  totalBytes: 1000,
                ),
              )
              ..add(
                const ResourceState(
                  id: 'ru.catalog.db.zst',
                  phase: ResourcePhase.preparing,
                ),
              );
            await catGate.future;
          },
        );
        await Future<void>.delayed(Duration.zero);
        final catTask = cubit.state.taskFor(
          DownloadManagerCubit.catalogTaskId('ru'),
        )!;
        expect(catTask.isPreparing, isTrue);
        expect(cubit.state.hasExtractingTasks, isTrue);
        catGate.complete();
        expect(await catFuture, isTrue);
      },
    );

    test(
      'cancel followed by immediate re-enqueue preserves single background '
      'slot',
      () async {
        final resources = _MockResourceRepository();
        final manifestClient = _MockCorpusManifestClient();
        final states = StreamController<ResourceState>.broadcast(sync: true);
        addTearDown(states.close);
        when(() => resources.states).thenAnswer((_) => states.stream);
        when(() => resources.cancel(any())).thenReturn(null);
        when(
          () =>
              resources.isModulePresent(any(), isModel: any(named: 'isModel')),
        ).thenReturn(false);
        when(() => manifestClient.fetchManifestPreferCache(retry: false))
            .thenAnswer(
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
                      vectors: CorpusVectorInfo(
                        file: 'ru.vectors.bin.zst',
                        sha256: 'vec',
                        sizeBytes: 3000,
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

        final gate1 = Completer<void>();
        final gate2 = Completer<void>();
        final gate3 = Completer<void>();
        var ftsRuns = 0;
        var semRuns = 0;
        when(
          () => resources.installModule(
            any(),
            any(),
            any(),
            sizeBytes: any(named: 'sizeBytes'),
            isModel: any(named: 'isModel'),
            fallbackUrl: any(named: 'fallbackUrl'),
          ),
        ).thenAnswer((inv) async {
          final id = inv.positionalArguments[0] as String;
          if (id == 'ru.fts.db.zst') {
            ftsRuns++;
            final run = ftsRuns;
            if (run == 1) {
              await gate1.future;
            } else {
              await gate2.future;
            }
            return File('/tmp/fts');
          }
          if (id == 'ru.vectors.bin.zst') {
            semRuns++;
            await gate3.future;
            return File('/tmp/vec');
          }
          return File('/tmp/$id');
        });

        final cubit = DownloadManagerCubit(
          resources: resources,
          manifestClient: manifestClient,
          isWeb: false,
        );
        addTearDown(cubit.close);

        final f1 = cubit.enqueueFts('ru');
        await Future<void>.delayed(Duration.zero);
        expect(ftsRuns, 1);

        // Cancel f1 while gate1 is still suspended, then immediately re-enqueue
        // the same FTS task AND a queued semantic task.
        cubit.cancelTask(DownloadManagerCubit.ftsTaskId('ru'));
        final f2 = cubit.enqueueFts('ru');
        final sem = cubit.enqueueSemantic('ru');
        await Future<void>.delayed(Duration.zero);
        expect(ftsRuns, 2);
        expect(semRuns, 0);
        expect(
          cubit.state
              .taskFor(DownloadManagerCubit.semanticTaskId('ru'))!
              .isQueued,
          isTrue,
        );

        // Unwinding f1 must NOT clear f2's active background slot or launch sem
        // concurrently with f2.
        gate1.complete();
        await f1;
        await Future<void>.delayed(Duration.zero);
        expect(semRuns, 0);
        expect(
          cubit.state
              .taskFor(DownloadManagerCubit.semanticTaskId('ru'))!
              .isQueued,
          isTrue,
        );

        gate2.complete();
        await f2;
        await Future<void>.delayed(Duration.zero);
        expect(semRuns, 1);
        gate3.complete();
        expect(await sem, isTrue);
      },
    );
  });
}
