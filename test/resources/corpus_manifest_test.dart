import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
      'accepts schema_version 4 and 5 and rejects schema_version 6',
      () async {
        final hash = 'd' * 64;
        for (final version in [4, 5]) {
          final client = clientFor({
            'ru': {
              'file': 'ru.catalog.db.gz',
              'sha256': hash,
              'size': 2048,
              'version': corpusDataVersion,
              'schema_version': version,
              'modules': {
                'catalog': {
                  'file': 'ru.catalog.db.gz',
                  'sha256': hash,
                  'size': 2048,
                },
              },
            },
          });
          final pack = await client.packFor('ru');
          expect(pack.schemaVersion, version);
          expect(pack.isModular, isTrue);
        }

        final v6Client = clientFor({
          'ru': {
            'file': 'ru.db.gz',
            'sha256': hash,
            'size': 2048,
            'version': corpusDataVersion,
            'schema_version': 6,
          },
        });
        await expectLater(
          v6Client.packFor('ru'),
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
  });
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
