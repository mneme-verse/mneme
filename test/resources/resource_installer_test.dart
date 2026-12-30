import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mneme/resources/background_download_service.dart';
import 'package:mneme/resources/resource_installer.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';

/// Scripts HTTP responses without sockets: loopback servers behave
/// differently across test runners, so download behavior is verified
/// against controlled chunk streams instead.
class _ScriptedClient extends http.BaseClient {
  _ScriptedClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest) _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _handler(request);
}

http.StreamedResponse _bytesResponse(
  List<int> bytes, {
  int status = 200,
  int? contentLength,
}) {
  return http.StreamedResponse(
    Stream.value(bytes),
    status,
    contentLength: contentLength ?? bytes.length,
  );
}

void main() {
  late Directory tempDir;
  late ResourceRepository repository;
  late int requests;
  late Future<http.StreamedResponse> Function(http.BaseRequest) handler;

  final payload = Uint8List.fromList(
    List<int>.generate(256 * 1024, (i) => i % 251),
  );

  String shaOf(List<int> bytes) => sha256.convert(bytes).toString();

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mneme-resources-');
    requests = 0;
    handler = (request) async {
      requests++;
      return _bytesResponse(payload);
    };
    repository = ResourceRepository(
      modelDir: Directory('${tempDir.path}/models'),
      corpusDir: Directory('${tempDir.path}/corpora'),
      client: _ScriptedClient((request) => handler(request)),
    );
  });

  tearDown(() async {
    await repository.dispose();
    await tempDir.delete(recursive: true);
  });

  String packUrl(String path) => 'https://example.test/$path';

  test('install succeeds and atomically renames the verified file', () async {
    final installed = await repository.installCorpusPack(
      'fixture.bin',
      packUrl('fixture.bin'),
      shaOf(payload),
    );

    expect(installed.existsSync(), isTrue);
    expect(installed.readAsBytesSync(), payload);
    expect(
      File('${installed.path}.part').existsSync(),
      isFalse,
      reason: 'no partial file may survive a successful install',
    );
    expect(repository.stateOf('fixture.bin').phase, ResourcePhase.installed);
    expect(requests, 1);
  });

  test('mismatched sha256 fails and leaves no destination file', () async {
    await expectLater(
      repository.installCorpusPack(
        'fixture.bin',
        packUrl('fixture.bin'),
        '0' * 64,
      ),
      throwsA(isA<HashMismatchException>()),
    );
    expect(
      File('${tempDir.path}/corpora/fixture.bin').existsSync(),
      isFalse,
    );
  });

  group('range resume', () {
    late Directory dir;
    late ResourceInstaller installer;

    setUp(() {
      dir = Directory('${tempDir.path}/resume')..createSync();
      installer = ResourceInstaller(
        client: _ScriptedClient((request) => handler(request)),
        destinationDir: dir,
      );
    });

    /// Serves [payload] with Range support: 206 slices, 416 past the end,
    /// 200 full bodies when the test ignores the header.
    Future<http.StreamedResponse> rangeHandler(
      http.BaseRequest request, {
      bool honorRange = true,
      int rangeSkew = 0,
    }) async {
      requests++;
      final range = request.headers['Range'];
      if (honorRange && range != null) {
        final start = int.parse(range.split('=')[1].split('-')[0]);
        if (start > payload.length) {
          return http.StreamedResponse(const Stream.empty(), 416);
        }
        return http.StreamedResponse(
          Stream.value(payload.sublist(start)),
          206,
          contentLength: payload.length - start,
          headers: {
            'content-range':
                'bytes ${start + rangeSkew}-${payload.length - 1}/${payload.length}',
          },
        );
      }
      return _bytesResponse(payload);
    }

    test('interrupted download resumes from the surviving part', () async {
      handler = rangeHandler;
      final half = payload.length ~/ 2;
      File(
        '${dir.path}/resume.bin.part',
      ).writeAsBytesSync(payload.sublist(0, half));

      final installed = await installer.install(
        'resume.bin',
        Uri.parse(packUrl('resume.bin')),
        shaOf(payload),
      );

      expect(installed.readAsBytesSync(), payload);
      expect(requests, 1);
    });

    test('a server ignoring Range restarts the transfer', () async {
      handler = (request) => rangeHandler(request, honorRange: false);
      File('${dir.path}/clean.bin.part').writeAsBytesSync([1, 2, 3]);

      final installed = await installer.install(
        'clean.bin',
        Uri.parse(packUrl('clean.bin')),
        shaOf(payload),
      );

      expect(installed.readAsBytesSync(), payload);
      expect(requests, 2);
    });

    test('a mismatched range restarts instead of corrupting', () async {
      handler = (request) => rangeHandler(request, rangeSkew: 7);
      final half = payload.length ~/ 2;
      File(
        '${dir.path}/skewed.bin.part',
      ).writeAsBytesSync(payload.sublist(0, half));

      final installed = await installer.install(
        'skewed.bin',
        Uri.parse(packUrl('skewed.bin')),
        shaOf(payload),
      );

      expect(installed.readAsBytesSync(), payload);
      expect(requests, 2);
    });

    test('a stale oversized part restarts after 416', () async {
      handler = rangeHandler;
      File('${dir.path}/stale.bin.part').writeAsBytesSync([
        ...payload,
        9,
        9,
      ]);

      final installed = await installer.install(
        'stale.bin',
        Uri.parse(packUrl('stale.bin')),
        shaOf(payload),
      );

      expect(installed.readAsBytesSync(), payload);
      expect(requests, 2);
    });

    test(
      'connection closed mid-stream automatically retries and resumes',
      () async {
        final half = payload.length ~/ 2;
        handler = (request) async {
          if (requests == 0) {
            requests++;
            return http.StreamedResponse(
              (() async* {
                yield payload.sublist(0, half);
                throw http.ClientException(
                  'Connection closed while receiving data',
                  request.url,
                );
              })(),
              200,
              contentLength: payload.length,
            );
          }
          return rangeHandler(request);
        };
        final retryingInstaller = ResourceInstaller(
          client: _ScriptedClient((request) => handler(request)),
          destinationDir: dir,
          retryDelay: (_) => Duration.zero,
        );

        final installed = await retryingInstaller.install(
          'app-switch.bin',
          Uri.parse(packUrl('app-switch.bin')),
          shaOf(payload),
          expectedSize: payload.length,
        );

        expect(installed.readAsBytesSync(), payload);
        expect(requests, 2);
        expect(File('${dir.path}/app-switch.bin.part').existsSync(), isFalse);
      },
    );

    test(
      'forward progress resets retry budget across multiple drops',
      () async {
        final chunkSize = payload.length ~/ 4;
        handler = (request) async {
          requests++;
          final range = request.headers['Range'];
          final start = range == null
              ? 0
              : int.parse(range.split('=')[1].split('-')[0]);
          final end = (start + chunkSize).clamp(0, payload.length);
          final isLast = end >= payload.length;
          return http.StreamedResponse(
            (() async* {
              yield payload.sublist(start, end);
              if (!isLast) {
                throw const SocketException('Connection reset by peer');
              }
            })(),
            start == 0 ? 200 : 206,
            contentLength: payload.length - start,
            headers: start == 0
                ? const {}
                : {
                    'content-range':
                        'bytes $start-${payload.length - 1}/${payload.length}',
                  },
          );
        };
        final retryingInstaller = ResourceInstaller(
          client: _ScriptedClient((request) => handler(request)),
          destinationDir: dir,
          maxRetries: 1,
          retryDelay: (_) => Duration.zero,
        );

        final installed = await retryingInstaller.install(
          'multi-drop.bin',
          Uri.parse(packUrl('multi-drop.bin')),
          shaOf(payload),
          expectedSize: payload.length,
        );

        expect(installed.readAsBytesSync(), payload);
        expect(requests, 4);
      },
    );

    test('transient 503 and chunk timeout retry and succeed', () async {
      handler = (request) async {
        requests++;
        if (requests == 1) {
          return _bytesResponse([], status: 503, contentLength: 0);
        }
        if (requests == 2) {
          return http.StreamedResponse(
            (() async* {
              await Future<void>.delayed(const Duration(milliseconds: 200));
              yield payload;
            })(),
            200,
            contentLength: payload.length,
          );
        }
        return _bytesResponse(payload);
      };
      final retryingInstaller = ResourceInstaller(
        client: _ScriptedClient((request) => handler(request)),
        destinationDir: dir,
        retryDelay: (_) => Duration.zero,
        chunkTimeout: const Duration(milliseconds: 50),
      );

      final installed = await retryingInstaller.install(
        'flaky-503.bin',
        Uri.parse(packUrl('flaky-503.bin')),
        shaOf(payload),
      );

      expect(installed.readAsBytesSync(), payload);
      expect(requests, 3);
    });

    test(
      'fails after maxRetries consecutive failures without progress',
      () async {
        handler = (request) async {
          requests++;
          throw http.ClientException('Connection closed while receiving data');
        };
        final retryingInstaller = ResourceInstaller(
          client: _ScriptedClient((request) => handler(request)),
          destinationDir: dir,
          maxRetries: 2,
          retryDelay: (_) => Duration.zero,
        );

        await expectLater(
          retryingInstaller.install(
            'dead.bin',
            Uri.parse(packUrl('dead.bin')),
            shaOf(payload),
          ),
          throwsA(isA<http.ClientException>()),
        );
        expect(requests, 3);
      },
    );

    test('cancel during retry backoff aborts immediately', () async {
      handler = (request) async {
        requests++;
        throw http.ClientException('Connection closed while receiving data');
      };
      final token = InstallCancelToken();
      final retryingInstaller = ResourceInstaller(
        client: _ScriptedClient((request) => handler(request)),
        destinationDir: dir,
        retryDelay: (_) => const Duration(seconds: 5),
      );

      final pending = retryingInstaller.install(
        'cancel-backoff.bin',
        Uri.parse(packUrl('cancel-backoff.bin')),
        shaOf(payload),
        cancelToken: token,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      token.cancel();

      await expectLater(
        pending,
        throwsA(isA<InstallCanceledException>()),
      );
      expect(requests, 1);
    });

    test('defaultRetryDelay backs off exponentially and caps at 16s', () {
      expect(
        ResourceInstaller.defaultRetryDelay(0),
        const Duration(seconds: 1),
      );
      expect(
        ResourceInstaller.defaultRetryDelay(2),
        const Duration(seconds: 4),
      );
      expect(
        ResourceInstaller.defaultRetryDelay(10),
        const Duration(seconds: 16),
      );
    });

    test('already-canceled token aborts before sending a request', () async {
      final token = InstallCancelToken()..cancel();
      await expectLater(
        installer.install(
          'pre-canceled.bin',
          Uri.parse(packUrl('pre-canceled.bin')),
          shaOf(payload),
          cancelToken: token,
        ),
        throwsA(isA<InstallCanceledException>()),
      );
      expect(requests, 0);
    });

    test('repeated invalid range responses fail instead of looping', () async {
      handler = (request) async {
        requests++;
        return http.StreamedResponse(
          Stream.value(payload),
          206,
          contentLength: payload.length,
          headers: const {'content-range': 'bytes 999-1000/2000'},
        );
      };
      File('${dir.path}/bad-range.bin.part').writeAsBytesSync([1, 2, 3]);

      await expectLater(
        installer.install(
          'bad-range.bin',
          Uri.parse(packUrl('bad-range.bin')),
          shaOf(payload),
        ),
        throwsA(isA<HttpException>()),
      );
      expect(requests, 2);
    });
  });
  test(
    'cancellation keeps the partial download for resume',
    () async {
      final gate = Completer<void>();
      handler = (request) async {
        requests++;
        return http.StreamedResponse(
          (() async* {
            yield payload.sublist(0, 1024);
            await gate.future;
            yield payload.sublist(1024);
          })(),
          200,
          contentLength: payload.length,
        );
      };
      final pending = repository.installCorpusPack(
        'slow.bin',
        packUrl('slow.bin'),
        shaOf(payload),
      );
      // The phase flips to downloading before the request is sent; cancel
      // only once the first chunk is on disk so there is a prefix to keep.
      final partFile = File('${tempDir.path}/corpora/slow.bin.part');
      while (repository.stateOf('slow.bin').phase !=
              ResourcePhase.downloading ||
          !partFile.existsSync() ||
          partFile.lengthSync() < 1024) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      repository.cancel('slow.bin');
      gate.complete();

      await expectLater(
        pending,
        throwsA(isA<InstallCanceledException>()),
      );
      expect(repository.stateOf('slow.bin').phase, ResourcePhase.notInstalled);
      expect(
        File('${tempDir.path}/corpora/slow.bin').existsSync(),
        isFalse,
      );
      expect(
        File('${tempDir.path}/corpora/slow.bin.part').existsSync(),
        isTrue,
        reason: 'a canceled transfer resumes instead of restarting',
      );
    },
  );

  test('non-200 responses fail without creating files', () async {
    handler = (request) async {
      requests++;
      return _bytesResponse([], status: 404, contentLength: 0);
    };
    await expectLater(
      repository.installCorpusPack(
        'missing.bin',
        packUrl('missing.bin'),
        shaOf(payload),
      ),
      throwsA(isA<Exception>()),
    );
    expect(repository.stateOf('missing.bin').phase, ResourcePhase.failed);
  });

  test(
    'already-installed resource short-circuits without redownload',
    () async {
      final first = await repository.installCorpusPack(
        'once.bin',
        packUrl('once.bin'),
        shaOf(payload),
      );
      expect(requests, 1);

      final second = await repository.installCorpusPack(
        'once.bin',
        packUrl('once.bin'),
        shaOf(payload),
      );
      expect(second.path, first.path);
      expect(first.readAsBytesSync(), payload);
      expect(requests, 1, reason: 'no second download may start');
    },
  );

  test('states stream exposes download progress', () async {
    final received = <ResourceState>[];
    final sub = repository.states.listen(received.add);
    addTearDown(sub.cancel);

    await repository.installCorpusPack(
      'progress.bin',
      packUrl('progress.bin'),
      shaOf(payload),
    );

    final downloading = received
        .where((s) => s.phase == ResourcePhase.downloading)
        .toList();
    expect(
      downloading.last.receivedBytes,
      payload.length,
      reason: 'final download update must cover all bytes',
    );
  });

  test('manifest-controlled ids cannot escape the destination', () async {
    for (final id in ['../evil.bin', r'..\evil.bin', '', '.', '..']) {
      await expectLater(
        repository.installCorpusPack(id, packUrl('x'), shaOf(payload)),
        throwsArgumentError,
        reason: 'id "$id" must be rejected before any download',
      );
    }
    expect(requests, 0, reason: 'rejected ids must never hit the network');
    expect(
      File('${tempDir.path}/evil.bin').existsSync(),
      isFalse,
      reason: 'rejected ids must not create files outside the corpus dir',
    );
  });

  test('reinstall replaces the file and removes the backup', () async {
    final first = await repository.installCorpusPack(
      'fixture.bin',
      packUrl('fixture.bin'),
      shaOf(payload),
    );
    final replacement = Uint8List.fromList(
      List<int>.generate(1024, (i) => 255 - (i % 251)),
    );
    handler = (request) async {
      requests++;
      return _bytesResponse(replacement);
    };
    final second = await repository.installCorpusPack(
      'fixture.bin',
      packUrl('fixture.bin'),
      shaOf(replacement),
    );

    expect(second.path, first.path);
    expect(second.readAsBytesSync(), replacement);
    expect(File('${second.path}.bak').existsSync(), isFalse);
    expect(File('${second.path}.part').existsSync(), isFalse);
  });

  test('exceptions describe the failed resource', () {
    expect(
      const InstallCanceledException('ru.db.gz').toString(),
      contains('ru.db.gz'),
    );
    expect(
      const HashMismatchException('ru.db.gz', 'abc').toString(),
      contains('ru.db.gz'),
    );
  });

  test('size mismatch fails without installing', () async {
    await expectLater(
      repository.installCorpusPack(
        'fixture.bin',
        packUrl('fixture.bin'),
        shaOf(payload),
        sizeBytes: payload.length + 1,
      ),
      throwsA(isA<HashMismatchException>()),
    );
    expect(
      File('${tempDir.path}/corpora/fixture.bin').existsSync(),
      isFalse,
    );
  });

  test('stale backup files are removed on install', () async {
    final backup = File('${tempDir.path}/corpora/fixture.bin.bak')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
    await repository.installCorpusPack(
      'fixture.bin',
      packUrl('fixture.bin'),
      shaOf(payload),
    );
    expect(backup.existsSync(), isFalse);
  });

  test('uninstall removes destination and leftovers', () async {
    final dir = Directory('${tempDir.path}/solo')..createSync();
    final installer = ResourceInstaller(
      client: _ScriptedClient((request) async => _bytesResponse([])),
      destinationDir: dir,
    );
    addTearDown(() => installer.uninstall('x.bin'));
    final destination = File('${dir.path}/x.bin')..writeAsStringSync('old');
    File('${dir.path}/x.bin.part').writeAsStringSync('partial');
    File('${dir.path}/x.bin.bak').writeAsStringSync('backup');

    await installer.uninstall('x.bin');

    expect(destination.existsSync(), isFalse);
    expect(File('${dir.path}/x.bin.part').existsSync(), isFalse);
    expect(File('${dir.path}/x.bin.bak').existsSync(), isFalse);
    await installer.uninstall('x.bin');
  });

  test('dispose cancels in-flight installs', () async {
    final local = ResourceRepository(
      modelDir: Directory('${tempDir.path}/models2')..createSync(),
      corpusDir: Directory('${tempDir.path}/corpora2')..createSync(),
      client: _ScriptedClient((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        return _bytesResponse(payload);
      }),
    );
    final pending = local.installCorpusPack(
      'slow.bin',
      packUrl('slow.bin'),
      shaOf(payload),
    );
    for (var i = 0; i < 100; i++) {
      if (local.stateOf('slow.bin').phase == ResourcePhase.downloading) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await local.dispose();
    await expectLater(
      pending,
      throwsA(isA<InstallCanceledException>()),
    );
  });

  test('speech model install state is reported', () async {
    final model = LockedResource(
      id: 'fake-model.gguf',
      url: packUrl('fake-model.gguf'),
      sha256: shaOf(payload),
      sizeBytes: payload.length,
    );
    expect(await repository.isSpeechModelInstalled(model), isFalse);
    await repository.installSpeechModel(model);
    expect(await repository.isSpeechModelInstalled(model), isTrue);
    expect(
      const ResourceState(
        id: 'x',
        phase: ResourcePhase.downloading,
      ).copyWith(receivedBytes: 3).phase,
      ResourcePhase.downloading,
    );
  });

  test('concurrent installs of one resource share a download', () async {
    handler = (request) async {
      requests++;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return _bytesResponse(payload);
    };
    const url = 'https://example.test/shared.bin';
    final files = await Future.wait([
      repository.installCorpusPack('shared.bin', url, shaOf(payload)),
      repository.installCorpusPack('shared.bin', url, shaOf(payload)),
    ]);

    expect(files[0].path, files[1].path);
    expect(requests, 1);
  });

  test('conflicting bytes wait out the in-flight install', () async {
    final other = Uint8List.fromList(
      List<int>.generate(128, (i) => 255 - (i % 251)),
    );
    handler = (request) async {
      requests++;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final url = request.url.toString();
      return _bytesResponse(url.contains('v2') ? other : payload);
    };
    const id = 'contended.bin';
    final first = repository.installCorpusPack(
      id,
      packUrl('contended.bin'),
      shaOf(payload),
      sizeBytes: payload.length,
    );
    final second = repository.installCorpusPack(
      id,
      packUrl('contended.bin?v2'),
      shaOf(other),
      sizeBytes: other.length,
    );
    await Future.wait([first, second]);

    // Both downloads ran exactly once; the second install replaced the
    // first one's bytes (both handles address the same destination).
    expect(requests, 2);
    expect(File('${tempDir.path}/corpora/$id').readAsBytesSync(), other);
  });

  test('failed conflicts do not block a retry with other bytes', () async {
    const id = 'flaky.bin';
    final first = repository.installCorpusPack(
      id,
      packUrl('flaky.bin'),
      '0' * 64,
      sizeBytes: payload.length,
    );
    final second = repository.installCorpusPack(
      id,
      packUrl('flaky.bin'),
      shaOf(payload),
      sizeBytes: payload.length,
    );
    await expectLater(first, throwsA(isA<HashMismatchException>()));
    final installed = await second;
    expect(installed.readAsBytesSync(), payload);
    expect(requests, 2);
  });

  test('cancel from the final progress callback still wins', () async {
    final dir = Directory('${tempDir.path}/late')..createSync();
    final installer = ResourceInstaller(
      client: _ScriptedClient((request) async => _bytesResponse(payload)),
      destinationDir: dir,
    );
    final token = InstallCancelToken();
    await expectLater(
      installer.install(
        'late.bin',
        Uri.parse(packUrl('late.bin')),
        shaOf(payload),
        cancelToken: token,
        onProgress: (progress) {
          if (progress.receivedBytes >= payload.length) {
            token.cancel();
          }
        },
      ),
      throwsA(isA<InstallCanceledException>()),
    );
    expect(File('${dir.path}/late.bin').existsSync(), isFalse);
  });

  test('modelFile resolves the install path without I/O', () {
    final file = repository.modelFile('nemotron-test.gguf');
    expect(
      file.path,
      '${tempDir.path}${Platform.pathSeparator}models'
      '${Platform.pathSeparator}nemotron-test.gguf',
    );
    expect(file.existsSync(), isFalse);
  });

  group('BackgroundDownloadService integration', () {
    test('starts, updates progress, skips cache hit, and stops', () async {
      final service = _RecordingBackgroundDownloadService();
      final local = ResourceRepository(
        modelDir: Directory('${tempDir.path}/bg-models'),
        corpusDir: Directory('${tempDir.path}/bg-corpora'),
        backgroundDownloadService: service,
        notificationThrottle: Duration.zero,
        client: _ScriptedClient((_) async {
          final half = payload.length ~/ 2;
          return http.StreamedResponse(
            Stream.fromIterable([
              payload.sublist(0, half),
              payload.sublist(half),
            ]),
            200,
            contentLength: payload.length,
          );
        }),
      )..backgroundNotificationText = 'Загрузка…';
      addTearDown(local.dispose);

      await local.installCorpusPack(
        'bg.bin',
        packUrl('bg.bin'),
        shaOf(payload),
        sizeBytes: payload.length,
      );
      await Future<void>.delayed(Duration.zero);

      expect(service.starts, 1);
      expect(service.updates, isNotEmpty);
      expect(service.lastText, 'Загрузка…');
      expect(service.lastReceived, payload.length);
      expect(service.lastTotal, payload.length);
      expect(service.stops, 1);

      // Already-installed resource does not restart the foreground service.
      await local.installCorpusPack(
        'bg.bin',
        packUrl('bg.bin'),
        shaOf(payload),
        sizeBytes: payload.length,
      );
      expect(service.starts, 1);
      expect(service.stops, 1);
    });

    test('aggregates concurrent downloads and stops only after all', () async {
      final service = _RecordingBackgroundDownloadService();
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();
      final local = ResourceRepository(
        modelDir: Directory('${tempDir.path}/bg2-models'),
        corpusDir: Directory('${tempDir.path}/bg2-corpora'),
        backgroundDownloadService: service,
        notificationThrottle: Duration.zero,
        client: _ScriptedClient((request) async {
          final gate = request.url.path.contains('a.bin')
              ? firstGate
              : secondGate;
          return http.StreamedResponse(
            () async* {
              await gate.future;
              yield payload;
            }(),
            200,
            contentLength: payload.length,
          );
        }),
      );
      addTearDown(local.dispose);

      final first = local.installCorpusPack(
        'a.bin',
        packUrl('a.bin'),
        shaOf(payload),
        sizeBytes: payload.length,
      );
      final second = local.installCorpusPack(
        'b.bin',
        packUrl('b.bin'),
        shaOf(payload),
        sizeBytes: payload.length,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.starts, 1);
      expect(service.lastTotal, payload.length * 2);
      expect(service.stops, 0);

      firstGate.complete();
      await first;
      expect(service.stops, 0);

      secondGate.complete();
      await second;
      await Future<void>.delayed(Duration.zero);
      expect(service.stops, 1);
    });

    test('throttles updates, swallows errors, and stops on dispose', () async {
      final failing = _RecordingBackgroundDownloadService(throwOnCall: true);
      final local = ResourceRepository(
        modelDir: Directory('${tempDir.path}/bg3-models'),
        corpusDir: Directory('${tempDir.path}/bg3-corpora'),
        backgroundDownloadService: failing,
        client: _ScriptedClient((_) async {
          final controller = StreamController<List<int>>();
          final half = payload.length ~/ 2;
          unawaited(() async {
            controller.add(payload.sublist(0, half));
            await Future<void>.delayed(const Duration(milliseconds: 10));
            controller.add(payload.sublist(half));
            await controller.close();
          }());
          return http.StreamedResponse(
            controller.stream,
            200,
            contentLength: payload.length,
          );
        }),
      );

      await local.installCorpusPack(
        'err.bin',
        packUrl('err.bin'),
        shaOf(payload),
        sizeBytes: payload.length,
      );
      expect(failing.starts, 1);
      expect(failing.stops, 1);

      final pendingService = _RecordingBackgroundDownloadService();
      final pendingRepo = ResourceRepository(
        modelDir: Directory('${tempDir.path}/bg4-models'),
        corpusDir: Directory('${tempDir.path}/bg4-corpora'),
        backgroundDownloadService: pendingService,
        client: _ScriptedClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          return _bytesResponse(payload);
        }),
      );
      final pending = pendingRepo.installCorpusPack(
        'dispose.bin',
        packUrl('dispose.bin'),
        shaOf(payload),
        sizeBytes: payload.length,
      );
      for (var i = 0; i < 100; i++) {
        if (pendingRepo.stateOf('dispose.bin').phase ==
            ResourcePhase.downloading) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await pendingRepo.dispose();
      await expectLater(pending, throwsA(isA<InstallCanceledException>()));
      expect(pendingService.starts, 1);
      expect(pendingService.stops, greaterThanOrEqualTo(1));
    });

    test(
      'ResourceInstaller promotes verified complete .part without HTTP',
      () async {
        var httpCalls = 0;
        final dir = Directory('${tempDir.path}/promote-part')..createSync();
        final installer = ResourceInstaller(
          destinationDir: dir,
          client: _ScriptedClient((_) async {
            httpCalls++;
            return _bytesResponse(payload);
          }),
        );
        final partial = File('${dir.path}/cached.zst.part')
          ..writeAsBytesSync(payload);
        final bak = File('${dir.path}/cached.zst.bak')..writeAsStringSync('x');
        final shaMarker = File('${dir.path}/cached.zst.sha256')
          ..writeAsStringSync('old');

        final canceled = InstallCancelToken()..cancel();
        await expectLater(
          () => installer.install(
            'cached.zst',
            Uri.parse(packUrl('cached.zst')),
            shaOf(payload),
            expectedSize: payload.length,
            cancelToken: canceled,
          ),
          throwsA(isA<InstallCanceledException>()),
        );
        expect(partial.existsSync(), isTrue);

        final installed = await installer.install(
          'cached.zst',
          Uri.parse(packUrl('cached.zst')),
          shaOf(payload),
          expectedSize: payload.length,
        );
        expect(httpCalls, 0);
        expect(installed.readAsBytesSync(), payload);
        expect(partial.existsSync(), isFalse);
        expect(bak.existsSync(), isFalse);
        expect(shaMarker.existsSync(), isFalse);
      },
    );

    test(
      'runExtraction emits extracting/preparing/installed, updates foreground '
      'service, handles cancel and errors',
      () async {
        final service = _RecordingBackgroundDownloadService();
        final repo = ResourceRepository(
          modelDir: Directory('${tempDir.path}/ext-models'),
          corpusDir: Directory('${tempDir.path}/ext-corpora'),
          backgroundDownloadService: service,
          notificationThrottle: Duration.zero,
          client: _ScriptedClient((_) async => _bytesResponse(payload)),
        )..backgroundExtractionNotificationText = 'Распаковка…';
        addTearDown(repo.dispose);

        final phases = <ResourceState>[];
        final sub = repo.states.listen(phases.add);
        addTearDown(sub.cancel);

        final result = await repo.runExtraction<String>(
          'ru.fts.db.zst',
          (token, onProgress) async {
            onProgress(
              const ExtractionProgress(
                stage: ExtractionStage.extracting,
                processedBytes: 50,
                totalBytes: 100,
              ),
            );
            onProgress(
              const ExtractionProgress(
                stage: ExtractionStage.extracting,
                processedBytes: 100,
                totalBytes: 100,
              ),
            );
            onProgress(
              const ExtractionProgress(stage: ExtractionStage.preparing),
            );
            return 'ok';
          },
        );
        await Future<void>.delayed(Duration.zero);

        expect(result, 'ok');
        expect(
          phases.map((s) => s.phase).toList(),
          [
            ResourcePhase.extracting,
            ResourcePhase.extracting,
            ResourcePhase.extracting,
            ResourcePhase.preparing,
            ResourcePhase.installed,
          ],
        );
        expect(phases.last.totalBytes, 100);
        expect(service.starts, 1);
        expect(service.lastText, 'Распаковка…');
        expect(service.stops, 1);

        // Starting extraction while another extraction is active reuses FGS.
        final gate = Completer<void>();
        final first = repo.runExtraction<void>(
          'first.fts.db.zst',
          (token, onProgress) => gate.future,
        );
        final ext = repo.runExtraction<void>(
          'en.fts.db.zst',
          (token, onProgress) async {
            onProgress(
              const ExtractionProgress(
                stage: ExtractionStage.extracting,
                processedBytes: 10,
                totalBytes: 20,
              ),
            );
            await gate.future;
          },
        );
        gate.complete();
        await Future.wait([first, ext]);

        // Canceling via repo.cancel emits notInstalled and rethrows.
        final cancelFuture = repo.runExtraction<void>(
          'cancel.fts.db.zst',
          (token, onProgress) async {
            repo.cancel('cancel.fts.db.zst');
            if (token.isCanceled) {
              throw const InstallCanceledException('cancel.fts.db.zst');
            }
          },
        );
        await expectLater(
          cancelFuture,
          throwsA(isA<InstallCanceledException>()),
        );
        expect(
          repo.stateOf('cancel.fts.db.zst').phase,
          ResourcePhase.notInstalled,
        );

        // Errors emit failed and rethrow.
        await expectLater(
          () => repo.runExtraction<void>(
            'fail.fts.db.zst',
            (token, onProgress) async => throw const FormatException('corrupt'),
          ),
          throwsA(isA<FormatException>()),
        );
        expect(repo.stateOf('fail.fts.db.zst').phase, ResourcePhase.failed);
      },
    );
  });
}

class _RecordingBackgroundDownloadService implements BackgroundDownloadService {
  _RecordingBackgroundDownloadService({this.throwOnCall = false});

  final bool throwOnCall;
  int starts = 0;
  int stops = 0;
  final List<int> updates = <int>[];
  String? lastText;
  int lastReceived = 0;
  int lastTotal = 0;

  @override
  Future<void> start({
    required String title,
    required String text,
    int receivedBytes = 0,
    int totalBytes = 0,
  }) async {
    starts++;
    lastText = text;
    lastReceived = receivedBytes;
    lastTotal = totalBytes;
    if (throwOnCall) throw StateError('fgs start denied');
  }

  @override
  Future<void> updateProgress({
    required String title,
    required String text,
    required int receivedBytes,
    required int totalBytes,
  }) async {
    updates.add(receivedBytes);
    lastText = text;
    lastReceived = receivedBytes;
    lastTotal = totalBytes;
    if (throwOnCall) throw StateError('fgs update denied');
  }

  @override
  Future<void> stop() async {
    stops++;
    if (throwOnCall) throw StateError('fgs stop denied');
  }
}
