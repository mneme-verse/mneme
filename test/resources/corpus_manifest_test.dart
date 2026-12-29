import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/shared_preferences_manifest_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const sha =
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

  Map<String, Object> entry({required String file}) => {
    'file': file,
    'sha256': sha,
    'size': 42,
    'version': corpusDataVersion,
    'schema_version': 2,
  };

  CorpusManifestClient clientFor(Map<String, Object> manifest) {
    return CorpusManifestClient(
      client: MockClient((request) async {
        return http.Response(jsonEncode(manifest), 200);
      }),
    );
  }

  test('release tag derives from the shared corpus version', () {
    expect(corpusReleaseTag, corpusReleaseTagFor(corpusDataVersion));
    expect(corpusReleaseTag, 'data-v$corpusDataVersion');
  });

  test('pack URL stays inside the manifest release directory', () async {
    final client = clientFor({'ru': entry(file: 'ru.db.gz')});
    final pack = await client.packFor('ru');

    expect(pack.file, 'ru.db.gz');
    final url = client.packUrl(pack);
    expect(url.toString(), '${corpusReleaseBase(corpusReleaseTag)}ru.db.gz');
  });

  test('manifest-controlled file names cannot traverse directories', () async {
    for (final file in [
      '../../outside.db.gz',
      'sub/ru.db.gz',
      r'sub\ru.db.gz',
      '/abs.db.gz',
      // Well-formed but not the language-keyed pack the connection opens.
      'other.db.gz',
    ]) {
      await expectLater(
        clientFor({'ru': entry(file: file)}).packFor('ru'),
        throwsA(isA<CorpusManifestException>()),
        reason: 'file "$file" must be rejected',
      );
    }
  });

  test('malformed manifests fail with a typed exception', () async {
    final badManifests = <String, Object>{
      'not JSON': 'this is not json',
      'JSON array': '[1, 2]',
      'JSON number': '42',
      'missing entry': jsonEncode({'en': entry(file: 'en.db.gz')}),
      'bad schema': jsonEncode({
        'ru': {...entry(file: 'ru.db.gz'), 'schema_version': 1},
      }),
      'bad hash': jsonEncode({
        'ru': {...entry(file: 'ru.db.gz'), 'sha256': 'xyz'},
      }),
      'bad size': jsonEncode({
        'ru': {...entry(file: 'ru.db.gz'), 'size': 0},
      }),
    };
    for (final body in badManifests.values) {
      final client = CorpusManifestClient(
        client: MockClient((_) async => http.Response(body.toString(), 200)),
      );
      await expectLater(
        client.packFor('ru'),
        throwsA(isA<CorpusManifestException>()),
      );
    }
  });

  test('manifest exception describes the problem', () {
    expect(const CorpusManifestException('gone').toString(), contains('gone'));
  });

  test('retries transient network and 503 errors before succeeding', () async {
    var attempts = 0;
    final client = CorpusManifestClient(
      client: MockClient((request) async {
        attempts++;
        if (attempts == 1) {
          throw http.ClientException('Connection closed while receiving data');
        }
        if (attempts == 2) {
          return http.Response('unavailable', 503);
        }
        return http.Response(jsonEncode({'ru': entry(file: 'ru.db.gz')}), 200);
      }),
      retryDelay: (_) => Duration.zero,
    );

    final pack = await client.packFor('ru');
    expect(pack.file, 'ru.db.gz');
    expect(attempts, 3);
  });

  test('does not retry permanent 404 responses', () async {
    var attempts = 0;
    final client = CorpusManifestClient(
      client: MockClient((request) async {
        attempts++;
        return http.Response('not found', 404);
      }),
      retryDelay: (_) => Duration.zero,
    );

    await expectLater(
      client.packFor('ru'),
      throwsA(isA<CorpusManifestException>()),
    );
    expect(attempts, 1);
  });

  test('retries TimeoutException and rethrows after maxRetries', () async {
    var attempts = 0;
    final client = CorpusManifestClient(
      client: MockClient((request) async {
        attempts++;
        await Future<void>.delayed(const Duration(milliseconds: 80));
        return http.Response(jsonEncode({'ru': entry(file: 'ru.db.gz')}), 200);
      }),
      maxRetries: 1,
      retryDelay: (_) => Duration.zero,
      requestTimeout: const Duration(milliseconds: 20),
    );

    await expectLater(client.packFor('ru'), throwsA(isA<TimeoutException>()));
    expect(attempts, 2);
  });

  test('defaultRetryDelay backs off exponentially and caps at 8s', () {
    expect(
      CorpusManifestClient.defaultRetryDelay(0),
      const Duration(seconds: 1),
    );
    expect(
      CorpusManifestClient.defaultRetryDelay(2),
      const Duration(seconds: 4),
    );
    expect(
      CorpusManifestClient.defaultRetryDelay(10),
      const Duration(seconds: 8),
    );
  });

  test('waits for positive retryDelay before retrying', () async {
    var attempts = 0;
    final delays = <Duration>[];
    final client = CorpusManifestClient(
      client: MockClient((request) async {
        attempts++;
        if (attempts == 1) return http.Response('unavailable', 503);
        return http.Response(jsonEncode({'ru': entry(file: 'ru.db.gz')}), 200);
      }),
      retryDelay: (attempt) {
        final delay = const Duration(milliseconds: 1) * (attempt + 1);
        delays.add(delay);
        return delay;
      },
    );

    final pack = await client.packFor('ru');
    expect(pack.file, 'ru.db.gz');
    expect(attempts, 2);
    expect(delays, [const Duration(milliseconds: 1)]);
  });

  test('fetchAllPacks returns valid entries and skips invalid ones', () async {
    final client = clientFor({
      'ru': {...entry(file: 'ru.db.gz'), 'size': 114134356},
      'en': {...entry(file: 'en.db.gz'), 'size': 149180066},
      'license': {'text': 'CC BY-SA 4.0'},
      'de': {...entry(file: 'de.db.gz'), 'schema_version': 1},
    });

    final packs = await client.fetchAllPacks();
    expect(packs.keys, unorderedEquals(['ru', 'en']));
    expect(packs['ru']!.sizeBytes, 114134356);
    expect(packs['en']!.sizeBytes, 149180066);
  });

  test(
    'fetchAllPacks with retry: false makes a single attempt on 503',
    () async {
      var attempts = 0;
      final client = CorpusManifestClient(
        client: MockClient((request) async {
          attempts++;
          return http.Response('unavailable', 503);
        }),
        retryDelay: (_) => Duration.zero,
      );

      await expectLater(
        client.fetchAllPacks(retry: false),
        throwsA(isA<CorpusManifestException>()),
      );
      expect(attempts, 1);
    },
  );

  group('schema_version 3 modular manifest', () {
    test('parses catalog, shards, fts, vectors, and embedding_model', () async {
      final hash = 'b' * 64;
      final client = clientFor({
        'embedding_model': {
          'id': defaultEmbeddingModelId,
          'file': defaultEmbeddingModelId,
          'sha256': hash,
          'size': 2048,
          'dims': 256,
          'version': '1.0',
          'license': 'MIT',
        },
        'ru': {
          'file': 'ru.catalog.db.gz',
          'sha256': hash,
          'size': 4096,
          'version': '1.0+5',
          'schema_version': 3,
          'modules': {
            'catalog': {
              'file': 'ru.catalog.db.gz',
              'sha256': hash,
              'size': 4096,
            },
            'shards': {
              'a1': {
                'file': 'ru.shard.a1.db.gz',
                'sha256': hash,
                'size': 1024,
                'poem_count': 42,
                'author_ids': [1],
              },
            },
            'fts': {
              'file': 'ru.fts.db.gz',
              'sha256': hash,
              'size': 8192,
            },
            'vectors': {
              'file': 'ru.vec.bin.gz',
              'sha256': hash,
              'size': 16384,
              'model_id': defaultEmbeddingModelId,
              'dims': 256,
              'count': 500,
              'has_int8_rescore': true,
            },
          },
        },
      });

      final manifest = await client.fetchManifest();
      expect(manifest.embeddingModel, isNotNull);
      expect(manifest.embeddingModel!.dims, 256);

      final ru = manifest.packs['ru']!;
      expect(ru.schemaVersion, 3);
      expect(ru.isModular, isTrue);
      expect(ru.modules!.catalog!.file, 'ru.catalog.db.gz');
      expect(ru.modules!.shards['a1']!.poemCount, 42);
      expect(ru.modules!.shards['a1']!.authorIds, [1]);
      expect(ru.modules!.fts!.file, 'ru.fts.db.gz');
      expect(ru.modules!.vectors!.count, 500);
      expect(
        client.resourceUrl('ru.shard.a1.db.gz').toString(),
        endsWith('/ru.shard.a1.db.gz'),
      );
    });

    test('rejects invalid shard IDs and path traversal in modules', () async {
      final hash = 'c' * 64;
      final badShard = clientFor({
        'ru': {
          'file': 'ru.db.gz',
          'sha256': hash,
          'size': 1024,
          'schema_version': 3,
          'modules': {
            'shards': {
              '../evil': {
                'file': 'ru.shard.../evil.db.gz',
                'sha256': hash,
                'size': 512,
              },
            },
          },
        },
      });
      await expectLater(
        badShard.packFor('ru'),
        throwsA(isA<CorpusManifestException>()),
      );

      final badFtsName = clientFor({
        'ru': {
          'file': 'ru.db.gz',
          'sha256': hash,
          'size': 1024,
          'schema_version': 3,
          'modules': {
            'fts': {
              'file': '../outside.fts.db.gz',
              'sha256': hash,
              'size': 512,
            },
          },
        },
      });
      await expectLater(
        badFtsName.packFor('ru'),
        throwsA(isA<CorpusManifestException>()),
      );
    });

    test(
      'accepts schema_version 4 through 8 and rejects schema_version 9',
      () async {
        expect(maxSupportedCorpusSchemaVersion, corpusSchemaVersion);
        final hash = 'd' * 64;
        for (final version in [4, 5, 6, 7, 8]) {
          final client = clientFor({
            'ru': {
              'file': version >= 8 ? 'ru.catalog.db.zst' : 'ru.catalog.db.gz',
              'sha256': hash,
              'size': 2048,
              'version': corpusDataVersion,
              'schema_version': version,
              'modules': {
                'catalog': {
                  'file': version >= 8
                      ? 'ru.catalog.db.zst'
                      : 'ru.catalog.db.gz',
                  'sha256': hash,
                  'size': 2048,
                },
                if (version >= 8) ...{
                  'fts': {
                    'file': 'ru.fts.db.zst',
                    'sha256': hash,
                    'size': 4096,
                  },
                  'shards': {
                    'a11': {
                      'file': 'ru.shard.a11.db.zst',
                      'sha256': hash,
                      'size': 1024,
                    },
                  },
                },
              },
            },
          });
          final pack = await client.packFor('ru');
          expect(pack.schemaVersion, version);
          expect(pack.isModular, isTrue);
          expect(pack.hasFullPack, isFalse);
        }

        final fullClient = clientFor({
          'ru': {
            'file': 'ru.db.zst',
            'sha256': hash,
            'size': 4096,
            'version': corpusDataVersion,
            'schema_version': 8,
            'modules': {
              'catalog': {
                'file': 'ru.catalog.db.zst',
                'sha256': hash,
                'size': 2048,
              },
            },
          },
        });
        expect((await fullClient.packFor('ru')).hasFullPack, isTrue);

        final v9Client = clientFor({
          'ru': {
            'file': 'ru.db.zst',
            'sha256': hash,
            'size': 2048,
            'version': corpusDataVersion,
            'schema_version': 9,
          },
        });
        await expectLater(
          v9Client.packFor('ru'),
          throwsA(isA<CorpusManifestException>()),
        );
      },
    );

    test(
      'fetchManifestPreferCache reuses persisted manifest and validates '
      'version and url',
      () async {
        final store = <String, String>{};
        final cache = _MemoryManifestCache(store);
        final manifestUrl = Uri.parse('https://example.com/data/manifest.json');
        final hash = 'e' * 64;
        var networkCalls = 0;

        CorpusManifestClient buildClient({Uri? url}) {
          return CorpusManifestClient(
            manifestUrl: url ?? manifestUrl,
            manifestCache: cache,
            client: MockClient((_) async {
              networkCalls++;
              return http.Response(
                jsonEncode({
                  'ru': {
                    'file': 'ru.catalog.db.gz',
                    'sha256': hash,
                    'size': 2048,
                    'version': corpusDataVersion,
                    'schema_version': 5,
                    'modules': {
                      'catalog': {
                        'file': 'ru.catalog.db.gz',
                        'sha256': hash,
                        'size': 2048,
                      },
                      'shards': {
                        'a75': {
                          'file': 'ru.shard.a75.db.gz',
                          'sha256': hash,
                          'size': 512,
                        },
                      },
                    },
                  },
                }),
                200,
              );
            }),
          );
        }

        // First client populates persistent cache via a real fetch.
        final first = buildClient();
        await first.fetchManifest();
        expect(networkCalls, 1);
        expect(first.lastManifestFromCache, isFalse);

        // Fresh client reads from persistent cache with 0 HTTP requests.
        final second = buildClient();
        final cached = await second.fetchManifestPreferCache();
        expect(networkCalls, 1);
        expect(second.lastManifestFromCache, isTrue);
        expect(cached.packs['ru']?.modules?.shards.containsKey('a75'), isTrue);

        // Different manifest URL ignores cached entry.
        final otherUrl = buildClient(
          url: Uri.parse('https://other.example.com/manifest.json'),
        );
        await otherUrl.fetchManifestPreferCache();
        expect(networkCalls, 2);
        expect(otherUrl.lastManifestFromCache, isFalse);

        // Version mismatch ignores cached entry.
        final key = store.keys.single;
        final envelope = jsonDecode(store[key]!) as Map<String, dynamic>;
        envelope['version'] = '0.0+0';
        store[key] = jsonEncode(envelope);
        final stale = buildClient();
        await stale.fetchManifestPreferCache();
        expect(networkCalls, 3);
        expect(stale.lastManifestFromCache, isFalse);

        // Corrupt entry falls back cleanly to network.
        store[key] = '{not valid json';
        final corrupt = buildClient();
        await corrupt.fetchManifestPreferCache();
        expect(networkCalls, 4);
        expect(corrupt.lastManifestFromCache, isFalse);
      },
    );

    test('SharedPreferencesManifestCache reads and writes values', () async {
      SharedPreferences.setMockInitialValues({});
      // ignore: prefer_const_constructors -- cover runtime constructor
      final cache = SharedPreferencesManifestCache();
      expect(await cache.read('k'), isNull);
      await cache.write('k', '{"ok":true}');
      expect(await cache.read('k'), '{"ok":true}');
    });

    test('compareCorpusVersions orders numeric segments properly', () {
      expect(compareCorpusVersions('1.0+9', '1.0+13'), lessThan(0));
      expect(compareCorpusVersions('1.0+13', '1.0+13'), 0);
      expect(compareCorpusVersions('1.1+0', '1.0+99'), greaterThan(0));
      expect(compareCorpusVersions('2.0+0', '1.9+99'), greaterThan(0));
      expect(compareCorpusVersions('alpha', 'beta'), lessThan(0));
    });

    test('CorpusManifest.version returns first non-empty pack version', () {
      const empty = CorpusManifest(packs: {});
      expect(empty.version, isNull);
      const withEmpty = CorpusManifest(
        packs: {
          'ru': CorpusPackInfo(
            language: 'ru',
            file: 'ru.db.gz',
            sha256: sha,
            sizeBytes: 1,
            version: '',
          ),
          'en': CorpusPackInfo(
            language: 'en',
            file: 'en.db.gz',
            sha256: sha,
            sizeBytes: 1,
            version: '1.0+42',
          ),
        },
      );
      expect(withEmpty.version, '1.0+42');
    });

    test(
      'resolves latest.json dynamically, updates URLs and fallback, and caches',
      () async {
        final store = <String, String>{};
        final cache = _MemoryManifestCache(store);
        final latestUrl = Uri.parse('https://r2.example.com/latest.json');
        final requestedUrls = <String>[];
        final manifestJson = jsonEncode({
          'ru': {
            'file': 'ru.db.gz',
            'sha256': sha,
            'size': 42,
            'version': '1.0+99',
            'schema_version': 6,
          },
        });
        final client = CorpusManifestClient(
          manifestUrl: Uri.parse(
            'https://r2.example.com/$corpusReleaseTag/manifest.json',
          ),
          latestUrl: latestUrl,
          fallbackManifestUrl: corpusReleaseBase(
            corpusReleaseTag,
          ).resolve('manifest.json'),
          fallbackManifestUrlForTag: (tag) =>
              corpusReleaseBase(tag).resolve('manifest.json'),
          manifestCache: cache,
          retryDelay: (_) => Duration.zero,
          client: MockClient((request) async {
            requestedUrls.add(request.url.toString());
            if (request.url == latestUrl) {
              return http.Response(
                jsonEncode({
                  'version': '1.0+99',
                  'tag': 'data-v1.0+99',
                  'schema_version': 6,
                }),
                200,
              );
            }
            if (request.url.path == '/data-v1.0+99/manifest.json') {
              return http.Response(manifestJson, 200);
            }
            return http.Response('not found', 404);
          }),
        );

        expect(client.hasDynamicVersionSource, isTrue);
        final manifest = await client.fetchManifest();
        expect(client.activeVersion, '1.0+99');
        expect(manifest.version, '1.0+99');
        expect(
          requestedUrls,
          [
            'https://r2.example.com/latest.json',
            'https://r2.example.com/data-v1.0+99/manifest.json',
          ],
        );
        expect(
          client.packUrl(manifest.packs['ru']!).toString(),
          'https://r2.example.com/data-v1.0+99/ru.db.gz',
        );
        expect(
          client.fallbackResourceUrl('ru.db.gz').toString(),
          'https://github.com/mneme-verse/mneme/releases/download/data-v1.0+99/ru.db.gz',
        );

        // Fresh client can read cached manifest directly using latestUrl key.
        final offlineClient = CorpusManifestClient(
          manifestUrl: Uri.parse(
            'https://r2.example.com/$corpusReleaseTag/manifest.json',
          ),
          latestUrl: latestUrl,
          fallbackManifestUrlForTag: (tag) =>
              corpusReleaseBase(tag).resolve('manifest.json'),
          manifestCache: cache,
          client: MockClient((_) async => http.Response('offline', 503)),
        );
        final cached = await offlineClient.fetchManifestPreferCache();
        expect(offlineClient.lastManifestFromCache, isTrue);
        expect(offlineClient.activeVersion, '1.0+99');
        expect(cached.packs['ru']?.version, '1.0+99');

        // When offline, resolveTargetVersion uses cached latest (> bundled).
        final offlinePointer = CorpusManifestClient(
          manifestUrl: Uri.parse(
            'https://r2.example.com/$corpusReleaseTag/manifest.json',
          ),
          latestUrl: latestUrl,
          manifestCache: cache,
          client: MockClient((_) async => throw http.ClientException('down')),
        );
        expect(await offlinePointer.resolveTargetVersion(), '1.0+99');
        expect(
          offlinePointer.resourceUrl('ru.db.gz').toString(),
          'https://r2.example.com/data-v1.0+99/ru.db.gz',
        );

        // Repeated call without forceRefresh skips extra HTTP request.
        expect(await offlinePointer.resolveTargetVersion(), '1.0+99');
        offlinePointer.invalidateCache();
        expect(await offlinePointer.resolveTargetVersion(), '1.0+99');
      },
    );

    test(
      'latest.json selects newest compatible schema and rejects invalid data',
      () async {
        final latestUrl = Uri.parse('https://r2.example.com/latest.json');
        CorpusManifestClient clientReturning(
          Future<http.Response> Function(http.Request) handler, {
          CorpusManifestCache? cache,
        }) {
          return CorpusManifestClient(
            manifestUrl: Uri.parse(
              'https://r2.example.com/$corpusReleaseTag/manifest.json',
            ),
            latestUrl: latestUrl,
            manifestCache: cache,
            latestTimeout: const Duration(milliseconds: 50),
            client: MockClient(handler),
          );
        }

        // Picks older compatible schema 8 when top entry is future schema 9.
        final compat = clientReturning(
          (_) async => http.Response(
            jsonEncode({
              'version': '2.0+0',
              'schema_version': 9,
              'releases': [
                'not-a-map',
                {'version': '2.0+0', 'schema_version': 9},
                {
                  'version': '1.0+42',
                  'tag': 'data-v1.0+42',
                  'schema_version': 8,
                },
              ],
            }),
            200,
          ),
        );
        expect(await compat.resolveTargetVersion(), '1.0+42');

        // Falls back to bundled version if all entries are incompatible.
        final noneCompat = clientReturning(
          (_) async => http.Response(
            jsonEncode({
              'version': '2.0+0',
              'schema_version': 9,
              'releases': [
                {'version': '2.0+0', 'schema_version': 9},
              ],
            }),
            200,
          ),
        );
        expect(await noneCompat.resolveTargetVersion(), corpusDataVersion);

        // Falls back on invalid JSON, array root, unsafe version, bad tag, 404.
        for (final body in [
          '{broken',
          '[]',
          jsonEncode({'version': '..'}),
          jsonEncode({'version': '1.0+2', 'tag': 'bad-tag'}),
        ]) {
          final invalid = clientReturning(
            (_) async => http.Response(body, 200),
          );
          expect(await invalid.resolveTargetVersion(), corpusDataVersion);
        }

        // Cached latest with wrong URL, corrupt JSON, or older version ignored.
        final store = <String, String>{
          'corpus_latest_release_v1': '{bad',
          'corpus_manifest_cache_v1': jsonEncode({
            'latestUrl': 'https://other.example.com/latest.json',
            'version': '1.0+50',
            'body': '{}',
          }),
        };
        final badCache = _MemoryManifestCache(store);
        final notFound = clientReturning(
          (_) async => http.Response('missing', 404),
          cache: badCache,
        );
        expect(await notFound.resolveTargetVersion(), corpusDataVersion);

        store['corpus_latest_release_v1'] = '[]';
        expect(
          await clientReturning(
            (_) async => http.Response('missing', 404),
            cache: badCache,
          ).resolveTargetVersion(),
          corpusDataVersion,
        );

        store['corpus_latest_release_v1'] = jsonEncode({
          'latestUrl': 'https://other.example.com/latest.json',
          'version': '1.0+99',
        });
        expect(
          await clientReturning(
            (_) async => http.Response('missing', 404),
            cache: badCache,
          ).resolveTargetVersion(),
          corpusDataVersion,
        );

        store['corpus_manifest_cache_v1'] = jsonEncode({
          'latestUrl': latestUrl.toString(),
          'version': '0.0+1',
          'body': '{}',
        });
        final staleManifestCache = clientReturning(
          (req) async => req.url == latestUrl
              ? http.Response('missing', 404)
              : http.Response('{}', 200),
          cache: badCache,
        );
        expect(
          await staleManifestCache.fetchManifestPreferCache(),
          isA<CorpusManifest>(),
        );
        expect(staleManifestCache.lastManifestFromCache, isFalse);
      },
    );

    test(
      'latest.json skips manifest fetch retry and respects shorter timeout',
      () async {
        final latestUrl = Uri.parse('https://r2.example.com/latest.json');
        final client = CorpusManifestClient(
          manifestUrl: Uri.parse(
            'https://r2.example.com/$corpusReleaseTag/manifest.json',
          ),
          latestUrl: latestUrl,
          latestTimeout: const Duration(milliseconds: 20),
          requestTimeout: const Duration(seconds: 5),
          client: MockClient((_) async {
            await Future<void>.delayed(const Duration(milliseconds: 80));
            return http.Response('{}', 200);
          }),
        );
        expect(await client.resolveTargetVersion(), corpusDataVersion);
      },
    );

    test('packFor updates activeVersion from manifest payload', () async {
      final client = clientFor({
        'ru': {
          'file': 'ru.db.gz',
          'sha256': sha,
          'size': 42,
          'version': '1.0+77',
          'schema_version': 6,
        },
      });
      await client.packFor('ru');
      expect(client.activeVersion, '1.0+77');
    });

    test(
      'resolveTargetVersion without latestUrl returns activeVersion',
      () async {
        final client = clientFor({'ru': entry(file: 'ru.db.gz')});
        expect(client.hasDynamicVersionSource, isFalse);
        expect(await client.resolveTargetVersion(), corpusDataVersion);
      },
    );

    test('readCachedLatestRelease swallows cache read errors', () async {
      final client = CorpusManifestClient(
        manifestUrl: Uri.parse('https://r2.example.com/manifest.json'),
        latestUrl: Uri.parse('https://r2.example.com/latest.json'),
        latestTimeout: const Duration(seconds: 10),
        requestTimeout: const Duration(seconds: 2),
        manifestCache: _ThrowingManifestCache(),
        client: MockClient((_) async => http.Response('not found', 404)),
      );
      expect(await client.resolveTargetVersion(), corpusDataVersion);
    });

    test(
      'fetchManifestPreferCache with latestUrl uses fallbackManifestUrl when '
      'fallbackManifestUrlForTag is omitted',
      () async {
        final latestUrl = Uri.parse('https://r2.example.com/latest.json');
        final fallbackUrl = Uri.parse(
          'https://gh.example.com/data-v1.0+13/manifest.json',
        );
        final cache = _MemoryManifestCache({
          'corpus_manifest_cache_v1': jsonEncode({
            'latestUrl': latestUrl.toString(),
            'version': corpusDataVersion,
            'activeManifestUrl':
                'https://r2.example.com/data-v1.0+13/manifest.json',
            'body': jsonEncode({
              'ru': entry(file: 'ru.db.gz'),
            }),
          }),
        });
        final client = CorpusManifestClient(
          manifestUrl: Uri.parse(
            'https://r2.example.com/data-v1.0+13/manifest.json',
          ),
          latestUrl: latestUrl,
          fallbackManifestUrl: fallbackUrl,
          manifestCache: cache,
          client: MockClient((_) async => http.Response('offline', 503)),
        );
        await client.fetchManifestPreferCache();
        expect(
          client.fallbackResourceUrl('ru.db.gz').toString(),
          'https://gh.example.com/data-v1.0+13/ru.db.gz',
        );
      },
    );
  });
}

class _ThrowingManifestCache implements CorpusManifestCache {
  @override
  Future<String?> read(String key) => Future.error(StateError('boom'));

  @override
  Future<void> write(String key, String value) async {}
}

class _MemoryManifestCache implements CorpusManifestCache {
  _MemoryManifestCache(this.store);

  final Map<String, String> store;

  @override
  Future<String?> read(String key) async => store[key];

  @override
  Future<void> write(String key, String value) async {
    store[key] = value;
  }
}
