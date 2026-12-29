import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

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
  });
}
