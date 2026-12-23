import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mneme/resources/corpus_manifest.dart';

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
}
