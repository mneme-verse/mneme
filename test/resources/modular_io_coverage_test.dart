import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mneme/db/connection/flutter_connection_io.dart';
import 'package:mneme/recitation/passage_builder.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/corpus_shard_loader.dart';
import 'package:mneme/resources/corpus_shard_reader_io.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/resources/resource_repository_io.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Uint8List _buildShardDbBytes({
  required String poemKey,
  required String body,
}) {
  final dir = Directory.systemTemp.createTempSync('mneme-shard-build-');
  try {
    final dbPath = p.join(dir.path, 's.db');
    sqlite3.open(dbPath)
      ..execute(
        'CREATE TABLE shard_poems '
        '(poem_key TEXT PRIMARY KEY, body TEXT NOT NULL)',
      )
      ..execute(
        'CREATE TABLE shard_passages '
        '(poem_key TEXT NOT NULL, '
        'start_token INTEGER NOT NULL, '
        'end_token INTEGER NOT NULL, '
        'search_text TEXT NOT NULL)',
      )
      ..execute(
        'INSERT INTO shard_poems (poem_key, body) VALUES (?, ?)',
        [poemKey, body],
      )
      ..execute(
        'INSERT INTO shard_passages '
        '(poem_key, start_token, end_token, search_text) '
        'VALUES (?, ?, ?, ?)',
        [poemKey, 0, 2, 'legacy passage'],
      )
      ..close();
    return Uint8List.fromList(File(dbPath).readAsBytesSync());
  } finally {
    dir.deleteSync(recursive: true);
  }
}

Uint8List _buildFtsDbGzBytes() {
  final dir = Directory.systemTemp.createTempSync('mneme-fts-build-');
  try {
    final dbPath = p.join(dir.path, 'en.fts.db');
    sqlite3.open(dbPath)
      ..execute('CREATE TABLE meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)')
      ..execute('INSERT INTO meta (k, v) VALUES (?, ?)', ['ok', '1'])
      ..close();
    return Uint8List.fromList(
      GZipCodec().encode(File(dbPath).readAsBytesSync()),
    );
  } finally {
    dir.deleteSync(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final validSha = 'a' * 64;

  group('CorpusManifestClient error branches', () {
    CorpusManifestClient clientFor(Map<String, dynamic> body) {
      return CorpusManifestClient(
        manifestUrl: Uri.parse('https://example.com/manifest.json'),
        client: MockClient(
          (_) async => http.Response(json.encode(body), 200),
        ),
      );
    }

    test(
      'rejects invalid modular filenames, shapes, and vector metadata',
      () async {
        // Allows catalog primary, rejects wrong file name.
        await expectLater(
          clientFor({
            'ru': {
              'file': 'other.db.gz',
              'size': 10,
              'sha256': validSha,
              'schema_version': 3,
              'modules': {
                'catalog': {
                  'file': 'ru.catalog.db.gz',
                  'size': 5,
                  'sha256': validSha,
                },
              },
            },
          }).packFor('ru'),
          throwsA(isA<CorpusManifestException>()),
        );

        // Non-map modules.
        await expectLater(
          clientFor({
            'ru': {
              'file': 'ru.db.gz',
              'size': 10,
              'sha256': validSha,
              'schema_version': 3,
              'modules': 'bad',
            },
          }).packFor('ru'),
          throwsA(isA<CorpusManifestException>()),
        );

        // Non-map shards.
        await expectLater(
          clientFor({
            'ru': {
              'file': 'ru.db.gz',
              'size': 10,
              'sha256': validSha,
              'schema_version': 3,
              'modules': {'shards': 'bad'},
            },
          }).packFor('ru'),
          throwsA(isA<CorpusManifestException>()),
        );

        // Invalid vectors model_id.
        await expectLater(
          clientFor({
            'ru': {
              'file': 'ru.db.gz',
              'size': 10,
              'sha256': validSha,
              'schema_version': 3,
              'modules': {
                'vectors': {
                  'file': 'ru.vec.bin.gz',
                  'size': 10,
                  'sha256': validSha,
                  'model_id': '../evil',
                  'dims': 256,
                },
              },
            },
          }).packFor('ru'),
          throwsA(isA<CorpusManifestException>()),
        );

        // Non-positive vectors dims.
        await expectLater(
          clientFor({
            'ru': {
              'file': 'ru.db.gz',
              'size': 10,
              'sha256': validSha,
              'schema_version': 3,
              'modules': {
                'vectors': {
                  'file': 'ru.vec.bin.gz',
                  'size': 10,
                  'sha256': validSha,
                  'model_id': 'emb.bin.gz',
                  'dims': 0,
                },
              },
            },
          }).packFor('ru'),
          throwsA(isA<CorpusManifestException>()),
        );

        // Non-map file info.
        await expectLater(
          clientFor({
            'ru': {
              'file': 'ru.db.gz',
              'size': 10,
              'sha256': validSha,
              'schema_version': 3,
              'modules': {'catalog': 'bad'},
            },
          }).packFor('ru'),
          throwsA(isA<CorpusManifestException>()),
        );

        // Wrong expectedFile.
        await expectLater(
          clientFor({
            'ru': {
              'file': 'ru.db.gz',
              'size': 10,
              'sha256': validSha,
              'schema_version': 3,
              'modules': {
                'catalog': {
                  'file': 'en.catalog.db.gz',
                  'size': 10,
                  'sha256': validSha,
                },
              },
            },
          }).packFor('ru'),
          throwsA(isA<CorpusManifestException>()),
        );
      },
    );

    test(
      'embedding_model falls back id to file and ignores malformed entries',
      () async {
        final manifest = await clientFor({
          'embedding_model': {
            'id': '../bad',
            'file': 'emb.bin.gz',
            'size': 10,
            'sha256': validSha,
            'dims': 256,
          },
          'ru': {
            'file': 'ru.db.gz',
            'size': 10,
            'sha256': validSha,
            'schema_version': 2,
          },
        }).fetchManifest();
        expect(manifest.embeddingModel?.id, 'emb.bin.gz');

        final bad = await clientFor({
          'embedding_model': {
            'file': '../bad',
            'size': 10,
            'sha256': validSha,
            'dims': 256,
          },
          'ru': {
            'file': 'ru.db.gz',
            'size': 10,
            'sha256': validSha,
            'schema_version': 2,
          },
        }).fetchManifest();
        expect(bad.embeddingModel, isNull);
      },
    );
  });

  group('ExecutorFtsDatabase', () {
    test('lazily opens executor, executes selects, and closes', () async {
      final executor = NativeDatabase.memory();
      final fts = ExecutorFtsDatabase(executor);
      addTearDown(fts.close);

      final rows1 = await fts.select('SELECT 1 AS v');
      final rows2 = await fts.select('SELECT 2 AS v');
      expect(rows1.single['v'], 1);
      expect(rows2.single['v'], 2);
    });
  });

  group('ResourceRepository IO modules and ManifestCorpusShardLoader', () {
    late Directory tempDir;
    late Directory docsDir;
    late Directory modelDir;
    late Directory corpusDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('mneme-res-io-');
      docsDir = Directory.systemTemp.createTempSync('mneme-docs-io-');
      modelDir = Directory(p.join(tempDir.path, 'models'));
      corpusDir = Directory(p.join(tempDir.path, 'corpora'));
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
      docsDir.deleteSync(recursive: true);
    });

    test('manages catalog presence, uninstall, and gunzipped reads', () async {
      final plainBytes = Uint8List.fromList([1, 2, 3, 4]);
      final gzBytes = Uint8List.fromList(GZipCodec().encode(plainBytes));
      final repo = ResourceRepository(
        modelDir: modelDir,
        corpusDir: corpusDir,
        client: MockClient((request) async {
          if (request.url.path.endsWith('plain.bin')) {
            return http.Response.bytes(plainBytes, 200);
          }
          return http.Response.bytes(gzBytes, 200);
        }),
      );

      expect(repo.isLanguageInstalled('ru'), isFalse);
      expect(await repo.readGunzippedModuleBytes('missing.bin.gz'), isNull);

      await repo.installModule(
        'ru.catalog.db.gz',
        'https://example.com/ru.catalog.db.gz',
        sha256.convert(gzBytes).toString(),
        sizeBytes: gzBytes.length,
      );
      expect(repo.isLanguageInstalled('ru'), isTrue);
      expect(
        await repo.readGunzippedModuleBytes('ru.catalog.db.gz'),
        plainBytes,
      );

      await repo.installModule(
        'plain.bin',
        'https://example.com/plain.bin',
        sha256.convert(plainBytes).toString(),
        sizeBytes: plainBytes.length,
      );
      expect(await repo.readGunzippedModuleBytes('plain.bin'), plainBytes);

      await repo.uninstallCorpusPack('ru.catalog.db.gz');
      expect(repo.isLanguageInstalled('ru'), isFalse);
    });

    test(
      'ManifestCorpusShardLoader deduplicates, caches, and handles missing',
      () async {
        final rawShard = _buildShardDbBytes(
          poemKey: 'en:1',
          body: 'Loaded from shard',
        );
        final gzShard = Uint8List.fromList(GZipCodec().encode(rawShard));
        final shardSha = sha256.convert(gzShard).toString();
        var manifestFetches = 0;

        final manifestClient = CorpusManifestClient(
          manifestUrl: Uri.parse('https://example.com/manifest.json'),
          client: MockClient((_) async {
            manifestFetches++;
            return http.Response(
              json.encode({
                'en': {
                  'file': 'en.catalog.db.gz',
                  'size': 10,
                  'sha256': validSha,
                  'schema_version': 3,
                  'modules': {
                    'catalog': {
                      'file': 'en.catalog.db.gz',
                      'size': 10,
                      'sha256': validSha,
                    },
                    'shards': {
                      'a1': {
                        'file': 'en.shard.a1.db.gz',
                        'size': gzShard.length,
                        'sha256': shardSha,
                      },
                    },
                  },
                },
              }),
              200,
            );
          }),
        );

        final repo = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
          client: MockClient((_) async => http.Response.bytes(gzShard, 200)),
        );
        final loader = ManifestCorpusShardLoader(
          manifestClient: manifestClient,
          resources: repo,
        );

        // Concurrent load deduplication.
        final results = await Future.wait([
          loader.loadShard(language: 'en', shardId: 'a1'),
          loader.loadShard(language: 'en', shardId: 'a1'),
        ]);
        expect(results[0]?.poemBodies.single.body, 'Loaded from shard');
        expect(results[1]?.poemBodies.single.body, 'Loaded from shard');
        expect(manifestFetches, 1);

        // Missing shard returns null using cached manifest.
        expect(
          await loader.loadShard(language: 'en', shardId: 'missing'),
          isNull,
        );
        expect(manifestFetches, 1);

        // invalidateManifest forces re-fetch.
        loader.invalidateManifest();
        expect(
          await loader.loadShard(language: 'en', shardId: 'missing'),
          isNull,
        );
        expect(manifestFetches, 2);

        // openShardForPoem returns priorityBody and cleanupRawCache deletes gz.
        final handle = await loader.openShardForPoem(
          language: 'en',
          shardId: 'a1',
          priorityPoemKey: 'en:1',
        );
        expect(handle, isNotNull);
        expect(handle!.priorityBody, 'Loaded from shard');
        expect(repo.isModulePresent('en.shard.a1.db.gz'), isTrue);
        final payload = await handle.readRemaining();
        expect(payload.poemBodies.single.body, 'Loaded from shard');
        await handle.dispose();
        await handle.cleanupRawCache();
        expect(repo.isModulePresent('en.shard.a1.db.gz'), isFalse);

        await repo.installModule(
          'en.shard.a1.db.gz',
          'https://example.com/en.shard.a1.db.gz',
          shardSha,
          sizeBytes: gzShard.length,
        );
        await loader.cleanupShardCache(language: 'en', shardId: 'a1');
        expect(repo.isModulePresent('en.shard.a1.db.gz'), isFalse);
        await loader.cleanupShardCache(language: 'en', shardId: 'missing');
      },
    );

    test(
      'ManifestCorpusShardLoader refreshes cached manifest when shard missing',
      () async {
        final rawShard = _buildShardDbBytes(
          poemKey: 'en:1',
          body: 'Loaded from shard',
        );
        final gzShard = Uint8List.fromList(GZipCodec().encode(rawShard));
        final shardSha = sha256.convert(gzShard).toString();
        final validSha = 'a' * 64;
        final cacheStore = <String, String>{};
        final cache = _InMemoryManifestCache(cacheStore);
        var fetches = 0;

        CorpusManifestClient buildClient() {
          return CorpusManifestClient(
            manifestUrl: Uri.parse('https://example.com/manifest.json'),
            manifestCache: cache,
            client: MockClient((_) async {
              fetches++;
              final shards = fetches == 1
                  ? <String, Object>{}
                  : {
                      'a1': {
                        'file': 'en.shard.a1.db.gz',
                        'size': gzShard.length,
                        'sha256': shardSha,
                      },
                    };
              return http.Response(
                json.encode({
                  'en': {
                    'file': 'en.catalog.db.gz',
                    'size': 10,
                    'sha256': validSha,
                    'schema_version': 5,
                    'modules': {
                      'catalog': {
                        'file': 'en.catalog.db.gz',
                        'size': 10,
                        'sha256': validSha,
                      },
                      'shards': shards,
                    },
                  },
                }),
                200,
              );
            }),
          );
        }

        // Prime persistent cache without shard 'a1'.
        await buildClient().fetchManifest();
        expect(fetches, 1);

        final repo = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
          client: MockClient((_) async => http.Response.bytes(gzShard, 200)),
        );
        final loader = ManifestCorpusShardLoader(
          manifestClient: buildClient(),
          resources: repo,
        );

        // Miss on disk-cached manifest triggers one live refresh and succeeds.
        final payload = await loader.loadShard(language: 'en', shardId: 'a1');
        expect(fetches, 2);
        expect(payload?.poemBodies.single.body, 'Loaded from shard');
      },
    );

    test(
      'openFtsConnection decompresses once, reuses db, and resolves docs dir',
      () async {
        expect(
          await openFtsConnection(
            name: 'en',
            supportDir: tempDir,
            documentsDir: docsDir,
          ),
          isNull,
        );

        final corporaDir = Directory(p.join(tempDir.path, 'corpora'))
          ..createSync(recursive: true);
        final pack = File(p.join(corporaDir.path, 'en.fts.db.gz'));
        await pack.writeAsBytes(_buildFtsDbGzBytes());

        final first = await openFtsConnection(
          name: 'en',
          supportDir: tempDir,
          documentsDir: docsDir,
        );
        expect(first, isNotNull);
        final rows = await first!.select(
          'SELECT v FROM meta WHERE k = ?',
          ['ok'],
        );
        expect(rows.single['v'], '1');
        await first.close();

        // Second open hits already-installed marker path.
        final second = await openFtsConnection(
          name: 'en',
          supportDir: tempDir,
          documentsDir: docsDir,
        );
        expect(second, isNotNull);
        await second!.close();

        // Omitting documentsDir resolves via path_provider.
        const channel = MethodChannel('plugins.flutter.io/path_provider');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'getApplicationDocumentsDirectory') {
                return docsDir.path;
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );

        final third = await openFtsConnection(
          name: 'en',
          supportDir: tempDir,
        );
        expect(third, isNotNull);
        await third!.close();
      },
    );

    test(
      'CorpusManifestClient falls back to fallbackManifestUrl on error/non-200',
      () async {
        final primary = Uri.parse('https://r2.example.com/v1/manifest.json');
        final fallback = Uri.parse('https://gh.example.com/v1/manifest.json');
        final body = json.encode({
          'ru': {
            'file': 'ru.db.gz',
            'size': 10,
            'sha256': validSha,
            'schema_version': 2,
          },
        });

        // Non-200 on primary triggers fallback and switches active URL.
        final non200Client = CorpusManifestClient(
          manifestUrl: primary,
          fallbackManifestUrl: fallback,
          retryDelay: (_) => Duration.zero,
          client: MockClient((request) async {
            if (request.url == primary) return http.Response('missing', 404);
            return http.Response(body, 200);
          }),
        );
        final pack = await non200Client.packFor('ru');
        expect(
          non200Client.packUrl(pack).toString(),
          'https://gh.example.com/v1/ru.db.gz',
        );
        expect(non200Client.fallbackResourceUrl('ru.db.gz'), isNull);

        // Exception on primary triggers fallback.
        final errorClient = CorpusManifestClient(
          manifestUrl: primary,
          fallbackManifestUrl: fallback,
          retryDelay: (_) => Duration.zero,
          client: MockClient((request) async {
            if (request.url == primary) {
              throw const SocketException('dns failure');
            }
            return http.Response(body, 200);
          }),
        );
        final manifest = await errorClient.fetchManifest(retry: false);
        expect(manifest.packs.containsKey('ru'), isTrue);
        expect(
          errorClient.resourceUrl('ru.vec.bin.gz').toString(),
          'https://gh.example.com/v1/ru.vec.bin.gz',
        );

        // When primary succeeds, fallbackResourceUrl points to fallback host.
        final okClient = CorpusManifestClient(
          manifestUrl: primary,
          fallbackManifestUrl: fallback,
          client: MockClient((_) async => http.Response(body, 200)),
        );
        await okClient.fetchManifest(retry: false);
        expect(
          okClient.fallbackResourceUrl('ru.vec.bin.gz').toString(),
          'https://gh.example.com/v1/ru.vec.bin.gz',
        );
      },
    );

    test(
      'ResourceRepository falls back to fallbackUrl and skips on cancel',
      () async {
        final payload = Uint8List.fromList([7, 8, 9]);
        final digest = sha256.convert(payload).toString();
        final requested = <String>[];
        late ResourceRepository repo;
        var cancelOnPrimary = false;

        repo = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
          client: MockClient((request) async {
            requested.add(request.url.toString());
            if (request.url.host == 'primary.example.com') {
              if (cancelOnPrimary) {
                repo.cancel('mod.bin');
              }
              return http.Response('not found', 404);
            }
            return http.Response.bytes(payload, 200);
          }),
        );
        addTearDown(repo.dispose);

        await repo.installModule(
          'mod.bin',
          'https://primary.example.com/mod.bin',
          digest,
          sizeBytes: payload.length,
          fallbackUrl: 'https://fallback.example.com/mod.bin',
        );
        expect(requested, [
          'https://primary.example.com/mod.bin',
          'https://fallback.example.com/mod.bin',
        ]);
        expect(repo.isModulePresent('mod.bin'), isTrue);

        await repo.uninstallModule('mod.bin');
        requested.clear();
        cancelOnPrimary = true;
        await expectLater(
          repo.installModule(
            'mod.bin',
            'https://primary.example.com/mod.bin',
            digest,
            sizeBytes: payload.length,
            fallbackUrl: 'https://fallback.example.com/mod.bin',
          ),
          throwsA(isA<InstallCanceledException>()),
        );
        expect(requested, ['https://primary.example.com/mod.bin']);
      },
    );

    test(
      'isCorpusPackInstalled and isModuleInstalled verify SHA-256 digests',
      () async {
        final payload = Uint8List.fromList([1, 2, 3, 4]);
        final goodSha = sha256.convert(payload).toString();
        final badSha = '0' * 64;
        final repo = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
          client: MockClient((_) async => http.Response.bytes(payload, 200)),
        );
        addTearDown(repo.dispose);

        await repo.installCorpusPack(
          'en.catalog.db.gz',
          'https://example.com/en.catalog.db.gz',
          goodSha,
          sizeBytes: payload.length,
        );
        expect(
          await repo.isCorpusPackInstalled('en.catalog.db.gz', goodSha),
          isTrue,
        );
        expect(
          await repo.isCorpusPackInstalled('en.catalog.db.gz', badSha),
          isFalse,
        );

        await repo.installModule(
          'en.fts.db.gz',
          'https://example.com/en.fts.db.gz',
          goodSha,
          sizeBytes: payload.length,
        );
        expect(
          await repo.isModuleInstalled('en.fts.db.gz', goodSha),
          isTrue,
        );
        expect(
          await repo.isModuleInstalled('en.fts.db.gz', badSha),
          isFalse,
        );

        await repo.installModule(
          'emb.bin.gz',
          'https://example.com/emb.bin.gz',
          goodSha,
          sizeBytes: payload.length,
          isModel: true,
        );
        expect(
          await repo.isModuleInstalled('emb.bin.gz', goodSha, isModel: true),
          isTrue,
        );
        expect(
          await repo.isModuleInstalled('emb.bin.gz', badSha, isModel: true),
          isFalse,
        );
      },
    );

    test(
      'reads .zst module bytes, derives passages for body-only shards, and '
      'cleans up unknown-manifest shard candidates',
      () async {
        final dir = Directory.systemTemp.createTempSync('mneme-zst-shard-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final dbPath = p.join(dir.path, 's.db');
        sqlite3.open(dbPath)
          ..execute(
            'CREATE TABLE shard_poems '
            '(poem_key TEXT PRIMARY KEY, body TEXT NOT NULL)',
          )
          ..execute(
            'INSERT INTO shard_poems (poem_key, body) VALUES (?, ?)',
            ['en:1', 'Ocean waves roll softly'],
          )
          ..close();
        final rawShard = File(dbPath).readAsBytesSync();
        final zstShard = ZstdEncoder().encodeBytes(rawShard);
        final zstSha = sha256.convert(zstShard).toString();

        final corpusDir = Directory(p.join(dir.path, 'corpora'));
        final modelDir = Directory(p.join(dir.path, 'models'));
        final repo = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
          client: MockClient(
            (_) async => http.Response.bytes(zstShard, 200),
          ),
        );
        addTearDown(repo.dispose);

        final decoded = await repo.installAndReadGunzippedModuleBytes(
          'en.shard.a1.db.zst',
          'https://example.com/en.shard.a1.db.zst',
          zstSha,
          sizeBytes: zstShard.length,
        );
        expect(decoded, rawShard);

        final payload = await readShardPayloadBytes(
          decoded!,
          shardKey: 'en_a1',
        );
        expect(payload.poemBodies.single.poemKey, 'en:1');
        expect(
          payload.passages,
          buildPassagesForPoems(payload.poemBodies),
        );

        final loader = ManifestCorpusShardLoader(
          manifestClient: CorpusManifestClient(
            manifestUrl: Uri.parse('https://example.com/manifest.json'),
            client: MockClient((_) async => http.Response('{}', 200)),
          ),
          resources: repo,
        );
        await loader.cleanupShardCache(language: 'en', shardId: 'a1');
        expect(repo.isModulePresent('en.shard.a1.db.zst'), isFalse);
      },
    );
  });
}

class _InMemoryManifestCache implements CorpusManifestCache {
  _InMemoryManifestCache(this.store);

  final Map<String, String> store;

  @override
  Future<String?> read(String key) async => store[key];

  @override
  Future<void> write(String key, String value) async {
    store[key] = value;
  }
}
