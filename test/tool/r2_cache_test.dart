import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../../tool/r2_cache.dart';

void main() {
  group('signAwsSigV4', () {
    test('produces deterministic canonical headers and signature', () {
      final timestamp = DateTime.utc(2026, 12, 25, 6, 30);
      final uri = Uri.parse(
        'https://acct123.r2.cloudflarestorage.com/'
        'mneme-cache/poetree/17414036/en.zip',
      );

      final headers = signAwsSigV4(
        method: 'PUT',
        uri: uri,
        accessKeyId: 'AKIA_TEST',
        secretAccessKey: 'SECRET_TEST',
        sessionToken: 'SESSION_TEST',
        timestamp: timestamp,
        contentType: 'application/zip',
      );

      expect(headers['host'], 'acct123.r2.cloudflarestorage.com');
      expect(headers['x-amz-date'], '20261225T063000Z');
      expect(headers['x-amz-content-sha256'], 'UNSIGNED-PAYLOAD');
      expect(headers['x-amz-security-token'], 'SESSION_TEST');
      expect(headers['content-type'], 'application/zip');

      const signedHeaders =
          'content-type;host;x-amz-content-sha256;'
          'x-amz-date;x-amz-security-token';
      const canonicalRequest =
          'PUT\n'
          '/mneme-cache/poetree/17414036/en.zip\n'
          '\n'
          'content-type:application/zip\n'
          'host:acct123.r2.cloudflarestorage.com\n'
          'x-amz-content-sha256:UNSIGNED-PAYLOAD\n'
          'x-amz-date:20261225T063000Z\n'
          'x-amz-security-token:SESSION_TEST\n'
          '\n'
          '$signedHeaders\n'
          'UNSIGNED-PAYLOAD';
      final requestHash = sha256
          .convert(utf8.encode(canonicalRequest))
          .toString();
      final stringToSign =
          'AWS4-HMAC-SHA256\n'
          '20261225T063000Z\n'
          '20261225/auto/s3/aws4_request\n'
          '$requestHash';

      List<int> hmac(List<int> key, String msg) =>
          Hmac(sha256, key).convert(utf8.encode(msg)).bytes;

      final kDate = hmac(utf8.encode('AWS4SECRET_TEST'), '20261225');
      final kRegion = hmac(kDate, 'auto');
      final kService = hmac(kRegion, 's3');
      final kSigning = hmac(kService, 'aws4_request');
      final expectedSig = Hmac(
        sha256,
        kSigning,
      ).convert(utf8.encode(stringToSign)).toString();

      expect(
        headers['authorization'],
        'AWS4-HMAC-SHA256 '
        'Credential=AKIA_TEST/20261225/auto/s3/aws4_request, '
        'SignedHeaders=$signedHeaders, '
        'Signature=$expectedSig',
      );
    });

    test(
      'omits content-type when not provided and preserves non-default port',
      () {
        final timestamp = DateTime.utc(2026, 12, 25, 1, 2, 3);
        final uri = Uri.parse(
          'http://127.0.0.1:9000/mneme-cache/poetree/17414036/no.zip',
        );

        final headers = signAwsSigV4(
          method: 'GET',
          uri: uri,
          accessKeyId: 'AKIA',
          secretAccessKey: 'SEC',
          sessionToken: 'TOK',
          timestamp: timestamp,
        );

        expect(headers.containsKey('content-type'), isFalse);
        expect(headers['host'], '127.0.0.1:9000');
        expect(
          headers['authorization'],
          contains(
            'SignedHeaders=host;x-amz-content-sha256;'
            'x-amz-date;x-amz-security-token',
          ),
        );
      },
    );
  });

  group('R2CacheClient.fromEnvironment', () {
    test('returns null when bucket is unset or empty', () {
      expect(
        R2CacheClient.fromEnvironment({
          'CLOUDFLARE_ACCOUNT_ID': 'acct',
          'CLOUDFLARE_API_TOKEN': 'tok',
        }),
        isNull,
      );
      expect(
        R2CacheClient.fromEnvironment({
          'CLOUDFLARE_R2_CACHE_BUCKET': '   ',
          'CLOUDFLARE_ACCOUNT_ID': 'acct',
          'CLOUDFLARE_API_TOKEN': 'tok',
        }),
        isNull,
      );
    });

    test('returns null when credentials are missing', () {
      expect(
        R2CacheClient.fromEnvironment({
          'CLOUDFLARE_R2_CACHE_BUCKET': 'mneme-cache',
          'CLOUDFLARE_ACCOUNT_ID': 'acct',
        }),
        isNull,
      );
      expect(
        R2CacheClient.fromEnvironment({
          'CLOUDFLARE_R2_CACHE_BUCKET': 'mneme-cache',
          'CLOUDFLARE_API_TOKEN': 'tok',
        }),
        isNull,
      );
    });

    test('returns configured client and respects bucketOverride', () {
      final client = R2CacheClient.fromEnvironment(
        {
          'CLOUDFLARE_R2_CACHE_BUCKET': 'env-bucket',
          'CLOUDFLARE_ACCOUNT_ID': 'acct-1',
          'CLOUDFLARE_API_TOKEN': 'tok-1',
        },
        bucketOverride: 'override-bucket',
      );
      expect(client, isNotNull);
      expect(client!.bucket, 'override-bucket');
      expect(client.accountId, 'acct-1');
      client.close();
    });
  });

  group('R2CacheClient HTTP integration', () {
    late HttpServer server;
    late Directory tempDir;
    late Uri baseUri;
    late Map<String, List<int>> objects;
    late List<String> apiRequests;
    late List<({String method, String path, HttpHeaders headers})> s3Requests;
    late bool failAccountVerify;
    late int transientFailuresRemaining;
    late Map<String, dynamic>? lastMintBody;

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('r2_cache_test_');
      objects = <String, List<int>>{};
      apiRequests = <String>[];
      s3Requests = <({String method, String path, HttpHeaders headers})>[];
      failAccountVerify = false;
      transientFailuresRemaining = 0;
      lastMintBody = null;

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUri = Uri.parse('http://127.0.0.1:${server.port}');

      server.listen((req) async {
        final path = req.uri.path;
        if (path.startsWith('/api/')) {
          apiRequests.add('${req.method} $path');
          if (path == '/api/accounts/acct-1/tokens/verify') {
            if (failAccountVerify) {
              req.response
                ..statusCode = HttpStatus.unauthorized
                ..write(jsonEncode({'success': false, 'errors': <Object?>[]}));
            } else {
              req.response
                ..statusCode = HttpStatus.ok
                ..write(
                  jsonEncode({
                    'success': true,
                    'result': {'id': 'parent-acct-token-id'},
                  }),
                );
            }
            await req.response.close();
            return;
          }
          if (path == '/api/user/tokens/verify') {
            req.response
              ..statusCode = HttpStatus.ok
              ..write(
                jsonEncode({
                  'success': true,
                  'result': {'id': 'parent-user-token-id'},
                }),
              );
            await req.response.close();
            return;
          }
          if (path == '/api/accounts/acct-1/r2/temp-access-credentials') {
            final bodyText = await utf8.decoder.bind(req).join();
            lastMintBody = jsonDecode(bodyText) as Map<String, dynamic>;
            req.response
              ..statusCode = HttpStatus.ok
              ..write(
                jsonEncode({
                  'success': true,
                  'result': {
                    'accessKeyId': 'temp-ak',
                    'secretAccessKey': 'temp-sk',
                    'sessionToken': 'temp-st',
                  },
                }),
              );
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }

        // Mock S3 endpoint.
        s3Requests.add((
          method: req.method,
          path: path,
          headers: req.headers,
        ));

        if (transientFailuresRemaining > 0) {
          transientFailuresRemaining--;
          await req.drain<void>();
          req.response
            ..statusCode = HttpStatus.serviceUnavailable
            ..write('retry later');
          await req.response.close();
          return;
        }

        final key = path.startsWith('/s3/') ? path.substring(4) : path;
        if (req.method == 'HEAD') {
          if (objects.containsKey(key)) {
            req.response.statusCode = HttpStatus.ok;
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
          return;
        }
        if (req.method == 'PUT') {
          final data = <int>[];
          await req.forEach(data.addAll);
          objects[key] = data;
          req.response.statusCode = HttpStatus.ok;
          await req.response.close();
          return;
        }
        if (req.method == 'GET') {
          final data = objects[key];
          if (data == null) {
            req.response.statusCode = HttpStatus.notFound;
          } else {
            req.response
              ..statusCode = HttpStatus.ok
              ..contentLength = data.length
              ..add(data);
          }
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.methodNotAllowed;
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'supports PUT, HEAD, GET, Content-Length, and credential caching',
      () async {
        var now = DateTime.utc(2026, 12, 25, 6);
        final client = R2CacheClient(
          accountId: 'acct-1',
          apiToken: 'secret-token',
          bucket: 'mneme-cache',
          cfApiBaseUri: baseUri.replace(path: '/api'),
          s3EndpointUri: baseUri.replace(path: '/s3'),
          clock: () => now,
          waitForRetry: (_) async {},
        );
        addTearDown(client.close);

        const key = 'poetree/17414036/no.zip';
        expect(await client.exists(key), isFalse);

        final src = File('${tempDir.path}/no.zip')
          ..writeAsBytesSync(utf8.encode('archive-bytes-12345'));
        await client.upload(key, src);

        expect(await client.exists(key), isTrue);

        final dst = File('${tempDir.path}/downloaded.zip');
        expect(await client.download(key, dst), isTrue);
        expect(dst.readAsStringSync(), 'archive-bytes-12345');

        final missingDst = File('${tempDir.path}/missing.zip');
        expect(
          await client.download('poetree/17414036/missing.zip', missingDst),
          isFalse,
        );
        expect(missingDst.existsSync(), isFalse);

        // Token verification and temp credential minting cached across calls.
        expect(
          apiRequests,
          [
            'GET /api/accounts/acct-1/tokens/verify',
            'POST /api/accounts/acct-1/r2/temp-access-credentials',
          ],
        );
        expect(lastMintBody, {
          'bucket': 'mneme-cache',
          'parentAccessKeyId': 'parent-acct-token-id',
          'permission': 'object-read-write',
          'ttlSeconds': 3600,
          'prefixes': ['poetree/', 'wikisource/'],
        });

        final putReq = s3Requests.firstWhere((r) => r.method == 'PUT');
        expect(putReq.path, '/s3/mneme-cache/poetree/17414036/no.zip');
        expect(putReq.headers.value('content-length'), '19');
        expect(putReq.headers.value('content-type'), 'application/zip');
        expect(
          putReq.headers.value('x-amz-content-sha256'),
          'UNSIGNED-PAYLOAD',
        );
        expect(putReq.headers.value('x-amz-security-token'), 'temp-st');
        expect(
          putReq.headers.value('authorization'),
          startsWith(
            'AWS4-HMAC-SHA256 Credential=temp-ak/20261225/auto/s3/aws4_request',
          ),
        );

        // Advance clock past refresh margin -> credentials are refreshed.
        now = now.add(const Duration(seconds: 3550));
        expect(await client.exists(key), isTrue);
        expect(
          apiRequests.where(
            (r) => r == 'POST /api/accounts/acct-1/r2/temp-access-credentials',
          ),
          hasLength(2),
        );
      },
    );

    test(
      'falls back to /user/tokens/verify when account verify fails',
      () async {
        failAccountVerify = true;
        final client = R2CacheClient(
          accountId: 'acct-1',
          apiToken: 'user-token',
          bucket: 'mneme-cache',
          cfApiBaseUri: baseUri.replace(path: '/api'),
          s3EndpointUri: baseUri.replace(path: '/s3'),
          waitForRetry: (_) async {},
        );
        addTearDown(client.close);

        expect(await client.exists('poetree/17414036/en.zip'), isFalse);
        expect(apiRequests, [
          'GET /api/accounts/acct-1/tokens/verify',
          'GET /api/user/tokens/verify',
          'POST /api/accounts/acct-1/r2/temp-access-credentials',
        ]);
        expect(lastMintBody?['parentAccessKeyId'], 'parent-user-token-id');
      },
    );

    test('retries transient 503 responses', () async {
      transientFailuresRemaining = 1;
      final waits = <Duration>[];
      final client = R2CacheClient(
        accountId: 'acct-1',
        apiToken: 'secret-token',
        bucket: 'mneme-cache',
        cfApiBaseUri: baseUri.replace(path: '/api'),
        s3EndpointUri: baseUri.replace(path: '/s3'),
        waitForRetry: (d) async => waits.add(d),
      );
      addTearDown(client.close);

      expect(await client.exists('poetree/17414036/ru.zip'), isFalse);
      expect(s3Requests, hasLength(2));
      expect(waits, [const Duration(seconds: 2)]);
    });
  });
}
