import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bloc_test/bloc_test.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/resources/background_download_service.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Blocks the first acquire on a gate; optionally throwing releases
/// prove every balance attempt is best-effort.
class _GatedWakeLock implements DeviceWakeLock {
  _GatedWakeLock(this._gate, {this.releaseThrows = false});

  final Future<void> Function() _gate;

  /// Whether release throws instead of succeeding.
  final bool releaseThrows;

  /// Acquire call count.
  int acquires = 0;

  /// Release call count.
  int releases = 0;

  @override
  Future<void> acquire() async {
    acquires++;
    await _gate();
  }

  @override
  Future<void> release() async {
    releases++;
    if (releaseThrows) throw Exception('wakelock gone');
  }
}

class FakeWakeLock implements DeviceWakeLock {
  /// Acquire call count.
  int acquires = 0;

  /// Release call count.
  int releases = 0;

  /// When true, release throws to simulate a broken plugin.
  bool releaseThrows = false;

  @override
  Future<void> acquire() async {
    acquires++;
  }

  @override
  Future<void> release() async {
    releases++;
    if (releaseThrows) throw Exception('wakelock gone');
  }
}

void main() {
  late Uri manifestUrl;
  late Uint8List corpusBytes;
  late Uint8List modelBytes;
  late LockedResource fakeSpeechModel;
  late String corpusSha256;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    manifestUrl = Uri.parse('https://example.test/data-v1/manifest.json');
    corpusBytes = Uint8List.fromList(List<int>.generate(4096, (i) => i % 7));
    modelBytes = Uint8List.fromList(List<int>.generate(2048, (i) => i % 13));
    corpusSha256 = sha256.convert(corpusBytes).toString();
    fakeSpeechModel = LockedResource(
      id: 'tiny-model.gguf',
      url: 'https://example.test/models/tiny-model.gguf',
      sha256: sha256.convert(modelBytes).toString(),
      sizeBytes: modelBytes.length,
    );
  });

  http.Client fakeClient({int manifestStatus = 200}) {
    return MockClient((request) async {
      if (request.url.toString() == manifestUrl.toString()) {
        if (manifestStatus != 200) {
          return http.Response('gone', manifestStatus);
        }
        return http.Response.bytes(
          utf8.encode(
            json.encode({
              'ru': {
                'file': 'ru.db.gz',
                'name': 'Русский',
                'size': corpusBytes.length,
                'sha256': corpusSha256,
                'version': '1.0+2',
                'schema_version': 2,
              },
            }),
          ),
          200,
        );
      }
      final segment = request.url.pathSegments.last;
      if (segment == 'ru.db.gz') {
        return http.Response.bytes(corpusBytes, 200);
      }
      if (request.url.toString() ==
          'https://example.test/models/'
              'tiny-model.gguf') {
        return http.Response.bytes(modelBytes, 200);
      }
      return http.Response('not found', 404);
    });
  }

  // Tests default to a fake lock: unit tests run without a platform
  // binding, and the production lock is best-effort anyway.
  OnboardingCubit buildCubit(http.Client client, {DeviceWakeLock? wakeLock}) {
    return OnboardingCubit(
      resources: ResourceRepository(
        modelDir: _tempDir('models'),
        corpusDir: _tempDir('corpora'),
        client: client,
      ),
      manifestClient: CorpusManifestClient(
        client: client,
        manifestUrl: manifestUrl,
        retryDelay: (_) => Duration.zero,
      ),
      speechModel: fakeSpeechModel,
      wakeLock: wakeLock ?? FakeWakeLock(),
    );
  }

  group('WakeLock', () {
    test('a successful install acquires once and releases once', () async {
      final wakeLock = FakeWakeLock();
      final cubit = buildCubit(fakeClient(), wakeLock: wakeLock);
      addTearDown(cubit.close);
      await cubit.selectLanguage('ru');
      expect(wakeLock.acquires, 1);
      expect(wakeLock.releases, 1);
    });

    test('a superseding run balances the previous lock', () async {
      final requested = Completer<void>();
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final manifestBody = utf8.encode(
        json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'name': 'Русский',
            'size': corpusBytes.length,
            'sha256': corpusSha256,
            'version': '1.0+2',
            'schema_version': 2,
          },
        }),
      );
      final client = MockClient((request) async {
        if (request.url.toString() == manifestUrl.toString()) {
          if (!requested.isCompleted) requested.complete();
          await gate.future;
          return http.Response.bytes(manifestBody, 200);
        }
        if (request.url.toString() == fakeSpeechModel.url) {
          return http.Response.bytes(modelBytes, 200);
        }
        return http.Response.bytes(corpusBytes, 200);
      });
      final wakeLock = FakeWakeLock();
      final cubit = buildCubit(client, wakeLock: wakeLock);
      addTearDown(cubit.close);
      final first = cubit.selectLanguage('ru');
      await requested.future;
      final second = cubit.selectLanguage('ru');
      gate.complete();
      await expectLater(first, throwsA(isA<InstallCanceledException>()));
      await second;
      expect(wakeLock.acquires, 2);
      expect(wakeLock.releases, 2);
    });

    test('the default lock degrades gracefully without channels', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final cubit = OnboardingCubit(
        resources: ResourceRepository(
          modelDir: _tempDir('models'),
          corpusDir: _tempDir('corpora'),
          client: fakeClient(),
        ),
        manifestClient: CorpusManifestClient(
          client: fakeClient(),
          manifestUrl: manifestUrl,
          retryDelay: (_) => Duration.zero,
        ),
        speechModel: fakeSpeechModel,
      );
      addTearDown(cubit.close);
      await cubit.selectLanguage('ru');
      expect(cubit.state.phase, OnboardingPhase.completed);
    });

    test('a throwing release never breaks onboarding', () async {
      final wakeLock = FakeWakeLock()..releaseThrows = true;
      final cubit = buildCubit(fakeClient(), wakeLock: wakeLock);
      addTearDown(cubit.close);
      await cubit.selectLanguage('ru');
      expect(cubit.state.phase, OnboardingPhase.completed);
    });

    test('close releases a held lock', () async {
      final manifestGate = Completer<void>();
      addTearDown(() {
        if (!manifestGate.isCompleted) manifestGate.complete();
      });
      final manifestBody = utf8.encode(
        json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'name': 'Русский',
            'size': corpusBytes.length,
            'sha256': corpusSha256,
            'version': '1.0+2',
            'schema_version': 2,
          },
        }),
      );
      var manifestRequested = false;
      final client = MockClient((request) async {
        if (request.url.toString() == manifestUrl.toString()) {
          manifestRequested = true;
          await manifestGate.future;
          return http.Response.bytes(manifestBody, 200);
        }
        if (request.url.toString() == fakeSpeechModel.url) {
          return http.Response.bytes(modelBytes, 200);
        }
        return http.Response.bytes(corpusBytes, 200);
      });
      final wakeLock = FakeWakeLock()..releaseThrows = true;
      final cubit = buildCubit(client, wakeLock: wakeLock);
      final pending = cubit.selectLanguage('ru');
      addTearDown(() async {
        await pending.catchError((_) {});
        if (!cubit.isClosed) await cubit.close();
      });
      while (!manifestRequested) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await cubit.close();
      expect(wakeLock.releases, 1);
      manifestGate.complete();
    });

    test('close during a pending acquire leaves the toggle off', () async {
      // The run parks inside acquire, then the cubit closes: the run is
      // cleared synchronously, so the late enable resumes stale (dead
      // token, no ownership) and undoes itself instead of resurrecting
      // the lock past disposal. Teardown release + compensation = 2.
      final acquireGate = Completer<void>();
      addTearDown(() {
        if (!acquireGate.isCompleted) acquireGate.complete();
      });
      final wakeLock = _GatedWakeLock(
        () => acquireGate.future,
        releaseThrows: true,
      );
      final cubit = buildCubit(fakeClient(), wakeLock: wakeLock);
      final pending = cubit.selectLanguage('ru');
      addTearDown(() async {
        await pending.catchError((_) {});
      });
      while (wakeLock.acquires < 1) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await cubit.close();
      expect(wakeLock.releases, 1);
      acquireGate.complete();
      await expectLater(pending, throwsA(isA<InstallCanceledException>()));
      expect(wakeLock.acquires, 1);
      expect(wakeLock.releases, 2);
    });

    test(
      'a stale acquisition subsumed by the replacement keeps its lock',
      () async {
        // Two gates pin the race: run1 blocks inside its first acquire
        // while run2 parks at the manifest fetch (proving run2 owns the
        // run slot AND completed its own acquisition). Releasing the acquire
        // gate then lands run1's late enable on top of run2's: compensating
        // with a release would disable the replacement's active lock: the
        // OS toggle is process-wide, not reference-counted, so run1 must
        // skip it. run2's own settle balances the toggle. Throwing
        // releases prove every balance attempt is best-effort.
        final acquireGate = Completer<void>();
        final manifestGate = Completer<void>();
        addTearDown(() {
          if (!acquireGate.isCompleted) acquireGate.complete();
          if (!manifestGate.isCompleted) manifestGate.complete();
        });
        final manifestBody = utf8.encode(
          json.encode({
            'ru': {
              'file': 'ru.db.gz',
              'name': 'Русский',
              'size': corpusBytes.length,
              'sha256': corpusSha256,
              'version': '1.0+2',
              'schema_version': 2,
            },
          }),
        );
        var manifestRequested = false;
        final client = MockClient((request) async {
          if (request.url.toString() == manifestUrl.toString()) {
            manifestRequested = true;
            await manifestGate.future;
            return http.Response.bytes(manifestBody, 200);
          }
          if (request.url.toString() == fakeSpeechModel.url) {
            return http.Response.bytes(modelBytes, 200);
          }
          return http.Response.bytes(corpusBytes, 200);
        });
        var acquires = 0;
        final wakeLock = _GatedWakeLock(() async {
          acquires++;
          if (acquires == 1) await acquireGate.future;
        }, releaseThrows: true);
        final cubit = buildCubit(client, wakeLock: wakeLock);
        addTearDown(cubit.close);
        final first = cubit.selectLanguage('ru');
        while (wakeLock.acquires < 1) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final second = cubit.selectLanguage('ru');
        while (!manifestRequested) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        // run2's acquisition completed before the gate opens (its acquire
        // precedes the manifest fetch in program order), so run1's late
        // enable is subsumed: balance + settle only, no compensation.
        expect(wakeLock.acquires, 2);
        acquireGate.complete();
        manifestGate.complete();
        await expectLater(first, throwsA(isA<InstallCanceledException>()));
        await second;
        expect(wakeLock.acquires, 2);
        expect(wakeLock.releases, 2);
      },
    );

    test(
      'a superseded acquire still compensates before any replacement',
      () async {
        // run2 is parked inside its own acquire (before the manifest fetch),
        // so no replacement enable subsumes run1's late acquisition: run1
        // must give it back. Balance + compensation + settle = 3.
        final firstGate = Completer<void>();
        final secondGate = Completer<void>();
        final manifestGate = Completer<void>();
        addTearDown(() {
          if (!firstGate.isCompleted) firstGate.complete();
          if (!secondGate.isCompleted) secondGate.complete();
          if (!manifestGate.isCompleted) manifestGate.complete();
        });
        final manifestBody = utf8.encode(
          json.encode({
            'ru': {
              'file': 'ru.db.gz',
              'name': 'Русский',
              'size': corpusBytes.length,
              'sha256': corpusSha256,
              'version': '1.0+2',
              'schema_version': 2,
            },
          }),
        );
        var manifestRequested = false;
        final client = MockClient((request) async {
          if (request.url.toString() == manifestUrl.toString()) {
            manifestRequested = true;
            await manifestGate.future;
            return http.Response.bytes(manifestBody, 200);
          }
          if (request.url.toString() == fakeSpeechModel.url) {
            return http.Response.bytes(modelBytes, 200);
          }
          return http.Response.bytes(corpusBytes, 200);
        });
        var acquires = 0;
        final wakeLock = _GatedWakeLock(() async {
          // Snapshot per call: a resumed call must not re-read the counter
          // after its await, or a later call's increment parks it again.
          final call = ++acquires;
          if (call == 1) await firstGate.future;
          if (call == 2) await secondGate.future;
        }, releaseThrows: true);
        final cubit = buildCubit(client, wakeLock: wakeLock);
        addTearDown(cubit.close);
        final first = cubit.selectLanguage('ru');
        while (wakeLock.acquires < 1) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final second = cubit.selectLanguage('ru');
        while (wakeLock.acquires < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        // run2 owns the slot but has not acquired yet: run1 compensates.
        firstGate.complete();
        while (wakeLock.releases < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        secondGate.complete();
        while (!manifestRequested) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        manifestGate.complete();
        await expectLater(first, throwsA(isA<InstallCanceledException>()));
        await second;
        expect(wakeLock.acquires, 2);
        expect(wakeLock.releases, 3);
      },
    );

    test(
      'a stale acquisition landing after the replacement settled compensates',
      () async {
        // run1 parks inside its first acquire while run2 runs the full
        // install to completion (releasing the toggle at settle). run1's
        // late enable then lands on a toggle nobody holds, so run1 must
        // undo it instead of leaking the lock. Balance + settle +
        // compensation = 3.
        final acquireGate = Completer<void>();
        addTearDown(() {
          if (!acquireGate.isCompleted) acquireGate.complete();
        });
        var acquires = 0;
        final wakeLock = _GatedWakeLock(() async {
          final call = ++acquires;
          if (call == 1) await acquireGate.future;
        }, releaseThrows: true);
        final cubit = buildCubit(fakeClient(), wakeLock: wakeLock);
        addTearDown(cubit.close);
        final first = cubit.selectLanguage('ru');
        while (wakeLock.acquires < 1) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final second = cubit.selectLanguage('ru');
        await second;
        expect(wakeLock.acquires, 2);
        expect(wakeLock.releases, 2);
        acquireGate.complete();
        await expectLater(first, throwsA(isA<InstallCanceledException>()));
        expect(wakeLock.acquires, 2);
        expect(wakeLock.releases, 3);
      },
    );

    test('a failed install still releases the lock', () async {
      final wakeLock = FakeWakeLock();
      final cubit = buildCubit(
        fakeClient(manifestStatus: 500),
        wakeLock: wakeLock,
      );
      addTearDown(cubit.close);
      await expectLater(cubit.selectLanguage('ru'), throwsA(isA<Exception>()));
      expect(wakeLock.acquires, 1);
      expect(wakeLock.releases, 1);
    });
  });

  group('OnboardingCubit', () {
    test('initial state is language selection', () {
      expect(
        buildCubit(fakeClient()).state.phase,
        OnboardingPhase.languageSelection,
      );
    });

    blocTest<OnboardingCubit, OnboardingState>(
      'installs corpus pack and speech model, then persists the language',
      build: () =>
          buildCubit(fakeClient())..toggleDeferSpeechModel(value: false),
      act: (cubit) => cubit.selectLanguage('ru'),
      expect: () => [
        isA<OnboardingState>()
            .having((s) => s.phase, 'phase', OnboardingPhase.installing)
            .having((s) => s.resource, 'resource', OnboardingResource.corpus),
        isA<OnboardingState>()
            .having((s) => s.resource, 'resource', OnboardingResource.corpus)
            .having((s) => s.totalBytes, 'totalBytes', corpusBytes.length),
        // Mirrored repository progress: download start, full bytes,
        // then the installed marker for the corpus pack.
        isA<OnboardingState>()
            .having((s) => s.resource, 'resource', OnboardingResource.corpus)
            .having((s) => s.receivedBytes, 'receivedBytes', 0),
        isA<OnboardingState>()
            .having((s) => s.resource, 'resource', OnboardingResource.corpus)
            .having(
              (s) => s.receivedBytes,
              'receivedBytes',
              corpusBytes.length,
            ),
        isA<OnboardingState>().having(
          (s) => s.resource,
          'resource',
          OnboardingResource.corpus,
        ),
        // Same mirrored progress for the speech model.
        isA<OnboardingState>().having(
          (s) => s.resource,
          'resource',
          OnboardingResource.speechModel,
        ),
        isA<OnboardingState>()
            .having(
              (s) => s.resource,
              'resource',
              OnboardingResource.speechModel,
            )
            .having((s) => s.receivedBytes, 'receivedBytes', 0),
        isA<OnboardingState>()
            .having(
              (s) => s.resource,
              'resource',
              OnboardingResource.speechModel,
            )
            .having((s) => s.receivedBytes, 'receivedBytes', modelBytes.length),
        isA<OnboardingState>().having(
          (s) => s.resource,
          'resource',
          OnboardingResource.speechModel,
        ),
        isA<OnboardingState>().having(
          (s) => s.phase,
          'phase',
          OnboardingPhase.completed,
        ),
      ],
      verify: (_) async {
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('selected_language'), 'ru');
        expect(prefs.getBool('onboarding_completed'), true);
        expect(prefs.getString('installed_corpus_version'), '1.0+2');
        expect(prefs.getString('installed_model_id'), fakeSpeechModel.id);
        expect(
          prefs.getString('installed_model_sha256'),
          fakeSpeechModel.sha256,
        );
      },
    );
    blocTest<OnboardingCubit, OnboardingState>(
      'manifest fetch failure emits failed state with the error',
      build: () => buildCubit(fakeClient(manifestStatus: 500)),
      act: (cubit) => cubit.selectLanguage('ru'),
      errors: () => [isA<CorpusManifestException>()],
      expect: () => [
        isA<OnboardingState>().having(
          (s) => s.phase,
          'phase',
          OnboardingPhase.installing,
        ),
        isA<OnboardingState>()
            .having((s) => s.phase, 'phase', OnboardingPhase.failed)
            .having((s) => s.error, 'error', isA<CorpusManifestException>()),
      ],
      verify: (_) async {
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('selected_language'), isNull);
        expect(prefs.getBool('onboarding_completed'), isNull);
      },
    );

    test('resetToLanguageSelection returns to the initial phase', () async {
      final cubit = buildCubit(fakeClient(manifestStatus: 500));
      await cubit.selectLanguage('ru').catchError((_) {});
      cubit.resetToLanguageSelection();
      expect(cubit.state.phase, OnboardingPhase.languageSelection);
      expect(cubit.state.error, isNull);
    });

    test('cancel during install emits failed state', () async {
      final half = corpusBytes.length ~/ 2;
      final resume = Completer<void>();
      final manifestBody = utf8.encode(
        json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'name': 'Русский',
            'size': corpusBytes.length,
            'sha256': corpusSha256,
            'version': '1.0+2',
            'schema_version': 2,
          },
        }),
      );
      final client = _ScriptedClient((request) async {
        if (request.url.path == '/manifest.json') {
          return http.StreamedResponse(
            Stream.value(manifestBody),
            200,
            contentLength: manifestBody.length,
          );
        }
        // Two chunks with a gate between them: the test cancels while the
        // first half sits in the partial file, so the failure cannot race
        // the download.
        return http.StreamedResponse(
          (() async* {
            yield corpusBytes.sublist(0, half);
            await resume.future;
            yield corpusBytes.sublist(half);
          })(),
          200,
          contentLength: corpusBytes.length,
        );
      });
      final corpusDir = _tempDir('corpora');
      final cubit = OnboardingCubit(
        resources: ResourceRepository(
          modelDir: _tempDir('models'),
          corpusDir: corpusDir,
          client: client,
        ),
        manifestClient: CorpusManifestClient(
          client: client,
          manifestUrl: Uri.parse('https://example.test/manifest.json'),
          retryDelay: (_) => Duration.zero,
        ),
        speechModel: fakeSpeechModel,
        wakeLock: FakeWakeLock(),
      );
      final pending = cubit.selectLanguage('ru');
      addTearDown(() async {
        if (!resume.isCompleted) resume.complete();
        await pending.catchError((_) {});
        if (!cubit.isClosed) await cubit.close();
      });
      final part = File('${corpusDir.path}/ru.db.gz.part');
      for (var i = 0; i < 500; i++) {
        if (part.existsSync() && part.lengthSync() >= half) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      cubit.cancel();
      resume.complete();
      await expectLater(pending, throwsA(isA<InstallCanceledException>()));
      expect(cubit.state.phase, OnboardingPhase.failed);
    });

    test('a newer run supersedes the manifest fetch', () async {
      final requested = Completer<void>();
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final manifestBody = utf8.encode(
        json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'name': 'Русский',
            'size': corpusBytes.length,
            'sha256': corpusSha256,
            'version': '1.0+2',
            'schema_version': 2,
          },
        }),
      );
      final client = MockClient((request) async {
        if (request.url.toString() == manifestUrl.toString()) {
          if (!requested.isCompleted) requested.complete();
          await gate.future;
          return http.Response.bytes(manifestBody, 200);
        }
        if (request.url.toString() == fakeSpeechModel.url) {
          return http.Response.bytes(modelBytes, 200);
        }
        return http.Response.bytes(corpusBytes, 200);
      });
      final cubit = buildCubit(client);
      addTearDown(cubit.close);
      final first = cubit.selectLanguage('ru');
      await requested.future;
      // The second run cancels the first while it still awaits the
      // manifest; the first must fail without touching the new run.
      final second = cubit.selectLanguage('ru');
      gate.complete();
      await expectLater(first, throwsA(isA<InstallCanceledException>()));
      await second;
      expect(cubit.state.phase, OnboardingPhase.completed);
    });

    test(
      'selects GigaAM-v4 for Russian and Nemotron for English by default',
      () async {
        final requestedUrls = <String>[];
        final manifestBody = utf8.encode(
          json.encode({
            'ru': {
              'file': 'ru.db.gz',
              'name': 'Русский',
              'size': corpusBytes.length,
              'sha256': corpusSha256,
              'version': '1.0+2',
              'schema_version': 2,
            },
            'en': {
              'file': 'en.db.gz',
              'name': 'English',
              'size': corpusBytes.length,
              'sha256': corpusSha256,
              'version': '1.0+2',
              'schema_version': 2,
            },
          }),
        );
        final client = MockClient((request) async {
          final url = request.url.toString();
          requestedUrls.add(url);
          if (url == manifestUrl.toString()) {
            return http.Response.bytes(manifestBody, 200);
          }
          if (url.endsWith('.db.gz')) {
            return http.Response.bytes(corpusBytes, 200);
          }
          // Stop after capturing the requested speech model URL without
          // allocating hundreds of megabytes in memory.
          return http.Response('stop', 404);
        });
        final cubit = OnboardingCubit(
          resources: ResourceRepository(
            modelDir: _tempDir('models'),
            corpusDir: _tempDir('corpora'),
            client: client,
          ),
          manifestClient: CorpusManifestClient(
            client: client,
            manifestUrl: manifestUrl,
            retryDelay: (_) => Duration.zero,
          ),
          wakeLock: FakeWakeLock(),
        );
        addTearDown(cubit.close);
        cubit.toggleDeferSpeechModel(value: false);

        await expectLater(
          cubit.selectLanguage('ru'),
          throwsA(isA<Exception>()),
        );
        expect(requestedUrls.last, speechModelForLanguage('ru').url);

        await expectLater(
          cubit.selectLanguage('en'),
          throwsA(isA<Exception>()),
        );
        expect(requestedUrls.last, speechModelForLanguage('en').url);
      },
    );

    test(
      'Russian onboarding also installs Silero VAD v6.2 and honors cancel',
      () async {
        final ruModelBytes = Uint8List.fromList([1, 2, 3, 4]);
        final ruModelHash = sha256.convert(ruModelBytes).toString();
        final fakeRuModel = LockedResource(
          id: russianSpeechModelId,
          url: 'https://example.invalid/gigaam.gguf',
          sha256: ruModelHash,
          sizeBytes: ruModelBytes.length,
        );
        final vadBytes = Uint8List.fromList([5, 6, 7, 8]);
        final vadHash = sha256.convert(vadBytes).toString();
        final fakeVadModel = LockedResource(
          id: sileroVadModelId,
          url: 'https://example.invalid/silero-vad.gguf',
          sha256: vadHash,
          sizeBytes: vadBytes.length,
        );
        final manifestBody = utf8.encode(
          json.encode({
            'ru': {
              'file': 'ru.db.gz',
              'name': 'Русский',
              'size': corpusBytes.length,
              'sha256': corpusSha256,
              'version': '1.0+2',
              'schema_version': 2,
            },
          }),
        );
        final vadRequested = <String>[];
        late OnboardingCubit cubit;

        final client = MockClient((request) async {
          final url = request.url.toString();
          if (url == manifestUrl.toString()) {
            return http.Response.bytes(manifestBody, 200);
          }
          if (url.endsWith('.db.gz')) {
            return http.Response.bytes(corpusBytes, 200);
          }
          if (url == fakeRuModel.url) {
            return http.Response.bytes(ruModelBytes, 200);
          }
          if (url == fakeVadModel.url) {
            vadRequested.add(url);
            return http.Response.bytes(vadBytes, 200);
          }
          return http.Response('unexpected', 404);
        });

        final modelDir = _tempDir('ru-vad-models');
        final resources = ResourceRepository(
          modelDir: modelDir,
          corpusDir: _tempDir('ru-vad-corpora'),
          client: client,
        );
        cubit = OnboardingCubit(
          resources: resources,
          manifestClient: CorpusManifestClient(
            client: client,
            manifestUrl: manifestUrl,
            retryDelay: (_) => Duration.zero,
          ),
          speechModel: fakeRuModel,
          vadModel: fakeVadModel,
          prefs: await SharedPreferences.getInstance(),
          wakeLock: FakeWakeLock(),
        );
        addTearDown(cubit.close);
        cubit.toggleDeferSpeechModel(value: false);

        await cubit.selectLanguage('ru');
        expect(cubit.state.phase, OnboardingPhase.completed);
        expect(vadRequested, [fakeVadModel.url]);
        expect(resources.modelFile(sileroVadModelId).existsSync(), isTrue);

        // Cancel landing right after VAD install completes must still win.
        resources.modelFile(sileroVadModelId).deleteSync();
        final cancelSub = resources.states.listen((update) {
          if (update.id == sileroVadModelId &&
              update.phase == ResourcePhase.installed) {
            cubit.cancel();
          }
        });
        addTearDown(cancelSub.cancel);
        await expectLater(
          cubit.selectLanguage('ru'),
          throwsA(isA<InstallCanceledException>()),
        );
      },
    );

    test(
      'starts background download service, reports progress, and stops it',
      () async {
        final service = _FakeBackgroundDownloadService();
        final resources = ResourceRepository(
          modelDir: _tempDir('bg-models'),
          corpusDir: _tempDir('bg-corpora'),
          client: fakeClient(),
        );
        final cubit = OnboardingCubit(
          resources: resources,
          manifestClient: CorpusManifestClient(
            client: fakeClient(),
            manifestUrl: manifestUrl,
            retryDelay: (_) => Duration.zero,
          ),
          speechModel: fakeSpeechModel,
          prefs: await SharedPreferences.getInstance(),
          wakeLock: FakeWakeLock(),
          backgroundDownloadService: service,
        );
        addTearDown(cubit.close);

        await cubit.selectLanguage('ru');

        expect(cubit.state.phase, OnboardingPhase.completed);
        expect(service.starts, 1);
        expect(service.updates, greaterThan(0));
        expect(service.stops, 1);
      },
    );

    test('stops background download service when installation fails', () async {
      final service = _FakeBackgroundDownloadService();
      final resources = ResourceRepository(
        modelDir: _tempDir('bg-fail-models'),
        corpusDir: _tempDir('bg-fail-corpora'),
        client: fakeClient(manifestStatus: 404),
      );
      final cubit = OnboardingCubit(
        resources: resources,
        manifestClient: CorpusManifestClient(
          client: fakeClient(manifestStatus: 404),
          manifestUrl: manifestUrl,
          retryDelay: (_) => Duration.zero,
        ),
        speechModel: fakeSpeechModel,
        prefs: await SharedPreferences.getInstance(),
        wakeLock: FakeWakeLock(),
        backgroundDownloadService: service,
      );
      addTearDown(cubit.close);

      await expectLater(
        cubit.selectLanguage('ru'),
        throwsA(isA<CorpusManifestException>()),
      );

      expect(cubit.state.phase, OnboardingPhase.failed);
      expect(service.starts, 1);
      expect(service.stops, 1);
    });

    test(
      'throwing background download service never breaks onboarding',
      () async {
        final service = _FakeBackgroundDownloadService(
          startThrows: true,
          updateThrows: true,
          stopThrows: true,
        );
        final resources = ResourceRepository(
          modelDir: _tempDir('bg-throw-models'),
          corpusDir: _tempDir('bg-throw-corpora'),
          client: fakeClient(),
        );
        final cubit = OnboardingCubit(
          resources: resources,
          manifestClient: CorpusManifestClient(
            client: fakeClient(),
            manifestUrl: manifestUrl,
            retryDelay: (_) => Duration.zero,
          ),
          speechModel: fakeSpeechModel,
          prefs: await SharedPreferences.getInstance(),
          wakeLock: FakeWakeLock(),
          backgroundDownloadService: service,
        );

        await cubit.selectLanguage('ru');
        expect(cubit.state.phase, OnboardingPhase.completed);
        await cubit.close();
        expect(service.starts, 1);
        expect(service.updates, greaterThan(0));
        expect(service.stops, greaterThanOrEqualTo(1));
      },
    );

    test(
      'close during pending background service start stops the service',
      () async {
        final gate = Completer<void>();
        final service = _FakeBackgroundDownloadService(
          startGate: () => gate.future,
        );
        final resources = ResourceRepository(
          modelDir: _tempDir('bg-close-models'),
          corpusDir: _tempDir('bg-close-corpora'),
          client: fakeClient(),
        );
        final cubit = OnboardingCubit(
          resources: resources,
          manifestClient: CorpusManifestClient(
            client: fakeClient(),
            manifestUrl: manifestUrl,
            retryDelay: (_) => Duration.zero,
          ),
          speechModel: fakeSpeechModel,
          prefs: await SharedPreferences.getInstance(),
          wakeLock: FakeWakeLock(),
          backgroundDownloadService: service,
        );

        final pending = cubit.selectLanguage('ru');
        await Future<void>.delayed(Duration.zero);
        await cubit.close();
        gate.complete();
        await expectLater(pending, throwsA(isA<InstallCanceledException>()));
        expect(service.stops, greaterThanOrEqualTo(2));
      },
    );

    test('estimatedCorpusPackMbFor prefers live sizes and falls back', () {
      expect(
        estimatedCorpusPackMbFor('ru'),
        (fallbackCorpusPackBytes['ru']! / (1024 * 1024)).round(),
      );
      expect(
        estimatedCorpusPackMbFor('en'),
        (fallbackCorpusPackBytes['en']! / (1024 * 1024)).round(),
      );
      expect(estimatedCorpusPackMbFor('fr'), 120);
      expect(
        estimatedCorpusPackMbFor(
          'ru',
          corpusPackBytes: const {'ru': 100 * 1024 * 1024},
        ),
        100,
      );
    });

    test(
      'loadCorpusSizes updates state from manifest and preserves on reset',
      () async {
        final manifestBody = utf8.encode(
          json.encode({
            'ru': {
              'file': 'ru.db.gz',
              'name': 'Русский',
              'size': 114134356,
              'sha256': corpusSha256,
              'version': corpusDataVersion,
              'schema_version': 2,
            },
            'en': {
              'file': 'en.db.gz',
              'name': 'English',
              'size': 149180066,
              'sha256': corpusSha256,
              'version': corpusDataVersion,
              'schema_version': 2,
            },
          }),
        );
        final client = MockClient((request) async {
          if (request.url == manifestUrl) {
            return http.Response.bytes(manifestBody, 200);
          }
          return http.Response('not found', 404);
        });
        final cubit = buildCubit(client);
        addTearDown(cubit.close);

        await cubit.loadCorpusSizes();
        expect(cubit.state.corpusPackBytes, {'ru': 114134356, 'en': 149180066});

        await expectLater(
          cubit.selectLanguage('ru'),
          throwsA(isA<Exception>()),
        );
        expect(cubit.state.phase, OnboardingPhase.failed);
        expect(cubit.state.corpusPackBytes, {'ru': 114134356, 'en': 149180066});

        cubit.resetToLanguageSelection();
        expect(cubit.state.phase, OnboardingPhase.languageSelection);
        expect(cubit.state.corpusPackBytes, {'ru': 114134356, 'en': 149180066});
      },
    );

    test(
      'loadCorpusSizes ignores empty, failed, installing, and closed states',
      () async {
        final emptyClient = MockClient(
          (_) async => http.Response(json.encode(<String, Object>{}), 200),
        );
        final emptyCubit = buildCubit(emptyClient);
        addTearDown(emptyCubit.close);
        await emptyCubit.loadCorpusSizes();
        expect(emptyCubit.state.corpusPackBytes, isEmpty);

        final failClient = MockClient((_) async => http.Response('nope', 503));
        final failCubit = buildCubit(failClient);
        addTearDown(failCubit.close);
        await failCubit.loadCorpusSizes();
        expect(failCubit.state.corpusPackBytes, isEmpty);

        final gate = Completer<void>();
        final slowClient = MockClient((_) async {
          await gate.future;
          return http.Response(
            json.encode({
              'ru': {
                'file': 'ru.db.gz',
                'size': 123456,
                'sha256': corpusSha256,
                'version': corpusDataVersion,
                'schema_version': 2,
              },
            }),
            200,
          );
        });
        final closedCubit = buildCubit(slowClient);
        final pending = closedCubit.loadCorpusSizes();
        await closedCubit.close();
        gate.complete();
        await pending;
        expect(closedCubit.state.corpusPackBytes, isEmpty);
      },
    );

    test(
      'loadCorpusSizes restores saved selected_languages unless touched',
      () async {
        SharedPreferences.setMockInitialValues({
          selectedLanguagesPrefKey: ['ru', 'en'],
        });
        final client = MockClient(
          (_) async => http.Response(json.encode(<String, Object>{}), 200),
        );
        final restoredCubit = buildCubit(client);
        addTearDown(restoredCubit.close);
        await restoredCubit.loadCorpusSizes();
        expect(restoredCubit.state.selectedLanguages, ['ru', 'en']);

        final touchedCubit = buildCubit(client);
        addTearDown(touchedCubit.close);
        touchedCubit.toggleLanguage('en');
        await touchedCubit.loadCorpusSizes();
        expect(touchedCubit.state.selectedLanguages, ['ru', 'en']);

        final removedCubit = buildCubit(client);
        addTearDown(removedCubit.close);
        removedCubit.toggleLanguage('ru');
        await removedCubit.loadCorpusSizes();
        expect(removedCubit.state.selectedLanguages, isEmpty);
      },
    );

    test(
      'forces fastStart and sets fullPackAvailable false for catalog-primary '
      'releases',
      () async {
        final sha = 'c' * 64;
        final client = MockClient(
          (_) async => http.Response(
            jsonEncode({
              'ru': {
                'file': 'ru.catalog.db.zst',
                'size': 9000000,
                'sha256': sha,
                'version': '1.0+17',
                'schema_version': 8,
                'modules': {
                  'catalog': {
                    'file': 'ru.catalog.db.zst',
                    'size': 9000000,
                    'sha256': sha,
                  },
                },
              },
            }),
            200,
          ),
        );
        final resources = ResourceRepository(
          modelDir: _tempDir('cat-only-models'),
          corpusDir: _tempDir('cat-only-corpora'),
          client: client,
        );
        final cubit = OnboardingCubit(
          resources: resources,
          manifestClient: CorpusManifestClient(
            client: client,
            manifestUrl: manifestUrl,
            retryDelay: (_) => Duration.zero,
          ),
          speechModel: fakeSpeechModel,
          prefs: await SharedPreferences.getInstance(),
          wakeLock: FakeWakeLock(),
        );
        addTearDown(cubit.close);
        cubit.toggleFastStart(value: false);

        await cubit.loadCorpusSizes();
        expect(cubit.state.fullPackAvailable, isFalse);
        expect(cubit.state.fastStart, isTrue);

        cubit.resetToLanguageSelection();
        expect(cubit.state.fullPackAvailable, isFalse);
      },
    );
  });
}

class _FakeBackgroundDownloadService implements BackgroundDownloadService {
  _FakeBackgroundDownloadService({
    this.startGate,
    this.startThrows = false,
    this.updateThrows = false,
    this.stopThrows = false,
  });

  final Future<void> Function()? startGate;
  final bool startThrows;
  final bool updateThrows;
  final bool stopThrows;

  int starts = 0;
  int updates = 0;
  int stops = 0;

  @override
  Future<void> start({
    required String title,
    required String text,
    int receivedBytes = 0,
    int totalBytes = 0,
  }) async {
    starts++;
    if (startGate != null) {
      await startGate!();
    }
    if (startThrows) throw Exception('start failed');
  }

  @override
  Future<void> updateProgress({
    required String title,
    required String text,
    required int receivedBytes,
    required int totalBytes,
  }) async {
    updates++;
    if (updateThrows) throw Exception('update failed');
  }

  @override
  Future<void> stop() async {
    stops++;
    if (stopThrows) throw Exception('stop failed');
  }
}

Directory _tempDir(String prefix) {
  final dir = Directory.systemTemp.createTempSync('mneme-onboarding-$prefix');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

/// Scripts HTTP responses without sockets; see the installer tests for why
/// real loopback servers are avoided here.
class _ScriptedClient extends http.BaseClient {
  _ScriptedClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest) _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _handler(request);
}
