// CLI helper uses print for status and warnings.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Abstraction for caching raw corpus archives (for example in private R2).
abstract interface class CorpusArchiveCache {
  /// Downloads [key] to [destination].
  ///
  /// Returns `true` on cache hit, `false` on miss (404).
  /// Throws on unexpected network or HTTP errors.
  Future<bool> download(String key, File destination);

  /// Uploads [source] to [key].
  Future<void> upload(String key, File source);

  /// Returns `true` if [key] already exists in the cache, `false` on 404.
  Future<bool> exists(String key);

  /// Releases underlying HTTP resources.
  void close();
}

/// Short-lived S3-compatible credentials minted by Cloudflare R2.
class R2TempCredentials {
  const R2TempCredentials({
    required this.accessKeyId,
    required this.secretAccessKey,
    required this.sessionToken,
    required this.expiresAt,
  });

  final String accessKeyId;
  final String secretAccessKey;
  final String sessionToken;
  final DateTime expiresAt;
}

/// Signs an S3 request using AWS Signature Version 4 (`AWS4-HMAC-SHA256`).
///
/// Returns the exact headers that must be sent on the request, including
/// `host`, `x-amz-date`, `x-amz-content-sha256`, `x-amz-security-token`,
/// optional `content-type`, and `authorization`.
Map<String, String> signAwsSigV4({
  required String method,
  required Uri uri,
  required String accessKeyId,
  required String secretAccessKey,
  required String sessionToken,
  required DateTime timestamp,
  String region = 'auto',
  String service = 's3',
  String? contentType,
  String payloadHash = 'UNSIGNED-PAYLOAD',
}) {
  final utc = timestamp.toUtc();
  final amzDate = _formatAmzDate(utc);
  final dateStamp = amzDate.substring(0, 8);
  final host = _hostHeader(uri);

  final canonicalHeadersMap = <String, String>{
    'host': host,
    'x-amz-content-sha256': payloadHash,
    'x-amz-date': amzDate,
    'x-amz-security-token': sessionToken,
    if (contentType != null && contentType.isNotEmpty)
      'content-type': contentType.trim(),
  };

  final sortedHeaderNames = canonicalHeadersMap.keys.toList()..sort();
  final canonicalHeaders = sortedHeaderNames
      .map((name) => '$name:${canonicalHeadersMap[name]!}\n')
      .join();
  final signedHeaders = sortedHeaderNames.join(';');

  final canonicalUri = _canonicalUri(uri);
  final canonicalQueryString = _canonicalQueryString(uri);

  final canonicalRequest = [
    method.toUpperCase(),
    canonicalUri,
    canonicalQueryString,
    canonicalHeaders,
    signedHeaders,
    payloadHash,
  ].join('\n');

  final credentialScope = '$dateStamp/$region/$service/aws4_request';
  final canonicalRequestHash = sha256
      .convert(utf8.encode(canonicalRequest))
      .toString();

  final stringToSign = [
    'AWS4-HMAC-SHA256',
    amzDate,
    credentialScope,
    canonicalRequestHash,
  ].join('\n');

  final kDate = _hmacSha256(utf8.encode('AWS4$secretAccessKey'), dateStamp);
  final kRegion = _hmacSha256(kDate, region);
  final kService = _hmacSha256(kRegion, service);
  final kSigning = _hmacSha256(kService, 'aws4_request');
  final signature = _hmacSha256Hex(kSigning, stringToSign);

  final authorization =
      'AWS4-HMAC-SHA256 '
      'Credential=$accessKeyId/$credentialScope, '
      'SignedHeaders=$signedHeaders, '
      'Signature=$signature';

  return <String, String>{
    ...canonicalHeadersMap,
    'authorization': authorization,
  };
}

/// Cloudflare R2 S3-compatible cache client authenticated via short-lived
/// temporary credentials derived from a Cloudflare API token.
class R2CacheClient implements CorpusArchiveCache {
  R2CacheClient({
    required this.accountId,
    required this._apiToken,
    required this.bucket,
    this.keyPrefixes = const ['poetree/', 'wikisource/'],
    Uri? cfApiBaseUri,
    Uri? s3EndpointUri,
    http.Client? apiClient,
    HttpClient? s3HttpClient,
    DateTime Function()? clock,
    Future<void> Function(Duration)? waitForRetry,
  }) : _cfApiBaseUri =
           cfApiBaseUri ?? Uri.parse('https://api.cloudflare.com/client/v4'),
       _s3EndpointUri =
           s3EndpointUri ??
           Uri.parse('https://$accountId.r2.cloudflarestorage.com'),
       _apiClient = apiClient ?? http.Client(),
       _ownsApiClient = apiClient == null,
       _s3HttpClient = s3HttpClient ?? HttpClient(),
       _ownsS3HttpClient = s3HttpClient == null,
       _clock = clock ?? DateTime.now,
       _waitForRetry = waitForRetry ?? Future<void>.delayed;

  static const int _maxAttempts = 3;
  static const int _credentialTtlSeconds = 3600;
  static const Duration _refreshMargin = Duration(seconds: 60);

  final String accountId;
  final String _apiToken;
  final String bucket;
  final List<String> keyPrefixes;
  final Uri _cfApiBaseUri;
  final Uri _s3EndpointUri;
  final http.Client _apiClient;
  final bool _ownsApiClient;
  final HttpClient _s3HttpClient;
  final bool _ownsS3HttpClient;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _waitForRetry;

  String? _parentTokenId;
  R2TempCredentials? _credentials;

  /// Builds an [R2CacheClient] from environment variables.
  ///
  /// Returns `null` when no cache bucket is configured or required credentials
  /// are missing.
  static R2CacheClient? fromEnvironment(
    Map<String, String> env, {
    String? bucketOverride,
  }) {
    final override = bucketOverride?.trim() ?? '';
    final bucket = override.isNotEmpty
        ? override
        : (env['CLOUDFLARE_R2_CACHE_BUCKET']?.trim() ?? '');
    if (bucket.isEmpty) {
      return null;
    }

    final accountId = env['CLOUDFLARE_ACCOUNT_ID']?.trim() ?? '';
    final apiToken = env['CLOUDFLARE_API_TOKEN']?.trim() ?? '';
    if (accountId.isEmpty || apiToken.isEmpty) {
      print(
        '⚠️  Private R2 cache bucket "$bucket" configured, but '
        'CLOUDFLARE_ACCOUNT_ID or CLOUDFLARE_API_TOKEN is missing; '
        'disabling R2 cache.',
      );
      return null;
    }

    return R2CacheClient(
      accountId: accountId,
      apiToken: apiToken,
      bucket: bucket,
    );
  }

  Uri _objectUri(String key) {
    final cleanKey = key.startsWith('/') ? key.substring(1) : key;
    final keySegments = cleanKey.split('/').where((s) => s.isNotEmpty).toList();
    final baseSegments = _s3EndpointUri.pathSegments
        .where((s) => s.isNotEmpty)
        .toList();
    return _s3EndpointUri.replace(
      pathSegments: [...baseSegments, bucket, ...keySegments],
      query: '',
    );
  }

  Uri _apiUri(List<String> segments) {
    final baseSegments = _cfApiBaseUri.pathSegments
        .where((s) => s.isNotEmpty)
        .toList();
    return _cfApiBaseUri.replace(
      pathSegments: [...baseSegments, ...segments],
    );
  }

  Future<String> _resolveParentTokenId() async {
    final cached = _parentTokenId;
    if (cached != null) return cached;

    final headers = <String, String>{
      'Authorization': 'Bearer $_apiToken',
    };

    final accountVerifyUri = _apiUri([
      'accounts',
      accountId,
      'tokens',
      'verify',
    ]);
    final accountIdToken = await _tryVerifyToken(accountVerifyUri, headers);
    if (accountIdToken != null) {
      _parentTokenId = accountIdToken;
      return accountIdToken;
    }

    final userVerifyUri = _apiUri(['user', 'tokens', 'verify']);
    final userIdToken = await _tryVerifyToken(userVerifyUri, headers);
    if (userIdToken != null) {
      _parentTokenId = userIdToken;
      return userIdToken;
    }

    throw const HttpException(
      'Failed to verify Cloudflare API token ID for R2 temporary credentials.',
    );
  }

  Future<String?> _tryVerifyToken(Uri uri, Map<String, String> headers) async {
    final response = await _apiClient.get(uri, headers: headers);
    if (response.statusCode != 200) {
      return null;
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic> || decoded['success'] != true) {
      return null;
    }
    final result = decoded['result'];
    if (result is Map<String, dynamic>) {
      final id = result['id'];
      if (id is String && id.isNotEmpty) {
        return id;
      }
    }
    return null;
  }

  Future<R2TempCredentials> _getCredentials() async {
    final now = _clock().toUtc();
    final current = _credentials;
    if (current != null && current.expiresAt.isAfter(now.add(_refreshMargin))) {
      return current;
    }

    final parentAccessKeyId = await _resolveParentTokenId();
    final uri = _apiUri([
      'accounts',
      accountId,
      'r2',
      'temp-access-credentials',
    ]);
    final response = await _apiClient.post(
      uri,
      headers: <String, String>{
        'Authorization': 'Bearer $_apiToken',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(<String, dynamic>{
        'bucket': bucket,
        'parentAccessKeyId': parentAccessKeyId,
        'permission': 'object-read-write',
        'ttlSeconds': _credentialTtlSeconds,
        'prefixes': keyPrefixes,
      }),
    );

    if (response.statusCode != 200) {
      throw HttpException(
        'Failed to mint R2 temporary credentials '
        '(HTTP ${response.statusCode}).',
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic> || decoded['success'] != true) {
      throw const HttpException(
        'Cloudflare returned unsuccessful response when minting '
        'R2 temporary credentials.',
      );
    }

    final result = decoded['result'];
    if (result is! Map<String, dynamic>) {
      throw const FormatException(
        'Unexpected R2 temporary credentials payload.',
      );
    }

    final accessKeyId = result['accessKeyId'];
    final secretAccessKey = result['secretAccessKey'];
    final sessionToken = result['sessionToken'];
    if (accessKeyId is! String ||
        accessKeyId.isEmpty ||
        secretAccessKey is! String ||
        secretAccessKey.isEmpty ||
        sessionToken is! String ||
        sessionToken.isEmpty) {
      throw const FormatException(
        'Missing required fields in R2 temporary credentials response.',
      );
    }

    final creds = R2TempCredentials(
      accessKeyId: accessKeyId,
      secretAccessKey: secretAccessKey,
      sessionToken: sessionToken,
      expiresAt: now.add(const Duration(seconds: _credentialTtlSeconds)),
    );
    _credentials = creds;
    return creds;
  }

  void _applyHeaders(HttpClientRequest request, Map<String, String> headers) {
    headers.forEach((name, value) {
      request.headers.set(name, value);
    });
  }

  Future<T> _withRetries<T>(
    String operation,
    Future<T> Function() action,
  ) async {
    for (var attempt = 1; attempt <= _maxAttempts; attempt++) {
      try {
        return await action();
      } on _RetryableHttpException catch (e) {
        if (attempt == _maxAttempts) {
          throw HttpException(
            'R2 $operation failed after $_maxAttempts attempts: ${e.message}',
          );
        }
        await _waitForRetry(Duration(seconds: 2 * attempt));
      } on SocketException catch (e) {
        if (attempt == _maxAttempts) {
          throw SocketException(
            'R2 $operation failed after $_maxAttempts attempts: ${e.message}',
          );
        }
        await _waitForRetry(Duration(seconds: 2 * attempt));
      } on HttpException catch (e) {
        // Non-retryable client errors bubble up immediately.
        if (!e.message.startsWith('Transient')) {
          rethrow;
        }
        if (attempt == _maxAttempts) {
          rethrow;
        }
        await _waitForRetry(Duration(seconds: 2 * attempt));
      }
    }
    throw StateError('Unreachable retry state for R2 $operation');
  }

  @override
  Future<bool> exists(String key) {
    return _withRetries('HEAD $key', () async {
      final creds = await _getCredentials();
      final uri = _objectUri(key);
      final headers = signAwsSigV4(
        method: 'HEAD',
        uri: uri,
        accessKeyId: creds.accessKeyId,
        secretAccessKey: creds.secretAccessKey,
        sessionToken: creds.sessionToken,
        timestamp: _clock(),
      );

      final request = await _s3HttpClient.openUrl('HEAD', uri);
      request.followRedirects = false;
      _applyHeaders(request, headers);
      final response = await request.close();
      await response.drain<void>();

      if (response.statusCode == HttpStatus.ok) {
        return true;
      }
      if (response.statusCode == HttpStatus.notFound) {
        return false;
      }
      if (response.statusCode >= 500) {
        throw _RetryableHttpException('HTTP ${response.statusCode}');
      }
      throw HttpException(
        'R2 HEAD $key failed with HTTP ${response.statusCode}',
      );
    });
  }

  @override
  Future<bool> download(String key, File destination) {
    return _withRetries('GET $key', () async {
      final creds = await _getCredentials();
      final uri = _objectUri(key);
      final headers = signAwsSigV4(
        method: 'GET',
        uri: uri,
        accessKeyId: creds.accessKeyId,
        secretAccessKey: creds.secretAccessKey,
        sessionToken: creds.sessionToken,
        timestamp: _clock(),
      );

      final request = await _s3HttpClient.openUrl('GET', uri);
      request.followRedirects = false;
      _applyHeaders(request, headers);
      final response = await request.close();

      if (response.statusCode == HttpStatus.notFound) {
        await response.drain<void>();
        return false;
      }
      if (response.statusCode >= 500) {
        await response.drain<void>();
        throw _RetryableHttpException('HTTP ${response.statusCode}');
      }
      if (response.statusCode != HttpStatus.ok) {
        final detail = await _readSanitizedErrorSnippet(response);
        throw HttpException(
          'R2 GET $key failed with HTTP ${response.statusCode}$detail',
        );
      }

      final partFile = File('${destination.path}.part');
      final parentDir = destination.parent;
      if (!parentDir.existsSync()) {
        parentDir.createSync(recursive: true);
      }

      try {
        final sink = partFile.openWrite();
        try {
          await response.pipe(sink);
        } finally {
          await sink.close();
        }
        if (destination.existsSync()) {
          destination.deleteSync();
        }
        await partFile.rename(destination.path);
        return true;
      } catch (e) {
        if (partFile.existsSync()) {
          partFile.deleteSync();
        }
        if (e is SocketException || e is HttpException) {
          throw _RetryableHttpException('stream interrupted: ${e.runtimeType}');
        }
        rethrow;
      }
    });
  }

  @override
  Future<void> upload(String key, File source) {
    return _withRetries('PUT $key', () async {
      if (!source.existsSync()) {
        throw FileSystemException(
          'Cannot upload missing file to R2 cache',
          source.path,
        );
      }

      final fileLength = await source.length();
      final creds = await _getCredentials();
      final uri = _objectUri(key);
      const contentType = 'application/zip';
      final headers = signAwsSigV4(
        method: 'PUT',
        uri: uri,
        accessKeyId: creds.accessKeyId,
        secretAccessKey: creds.secretAccessKey,
        sessionToken: creds.sessionToken,
        timestamp: _clock(),
        contentType: contentType,
      );

      final request = await _s3HttpClient.openUrl('PUT', uri);
      request
        ..followRedirects = false
        ..contentLength = fileLength;
      _applyHeaders(request, headers);

      await request.addStream(source.openRead());
      final response = await request.close();

      if (response.statusCode == HttpStatus.ok ||
          response.statusCode == HttpStatus.created ||
          response.statusCode == HttpStatus.noContent) {
        await response.drain<void>();
        return;
      }
      if (response.statusCode >= 500) {
        await response.drain<void>();
        throw _RetryableHttpException('HTTP ${response.statusCode}');
      }
      final detail = await _readSanitizedErrorSnippet(response);
      throw HttpException(
        'R2 PUT $key failed with HTTP ${response.statusCode}$detail',
      );
    });
  }

  Future<String> _readSanitizedErrorSnippet(
    HttpClientResponse response,
  ) async {
    try {
      final bytes = await response.fold<List<int>>(
        <int>[],
        (acc, chunk) {
          if (acc.length < 512) {
            final remaining = 512 - acc.length;
            acc.addAll(
              chunk.length <= remaining ? chunk : chunk.sublist(0, remaining),
            );
          }
          return acc;
        },
      );
      final text = utf8.decode(bytes, allowMalformed: true).trim();
      if (text.isEmpty) return '';
      final codeMatch = RegExp('<Code>([^<]+)</Code>').firstMatch(text);
      final msgMatch = RegExp('<Message>([^<]+)</Message>').firstMatch(text);
      if (codeMatch != null || msgMatch != null) {
        final code = codeMatch?.group(1) ?? '';
        final msg = msgMatch?.group(1) ?? '';
        return ' ($code${code.isNotEmpty && msg.isNotEmpty ? ': ' : ''}$msg)';
      }
      return '';
    } on Object {
      return '';
    }
  }

  @override
  void close() {
    if (_ownsApiClient) {
      _apiClient.close();
    }
    if (_ownsS3HttpClient) {
      _s3HttpClient.close(force: true);
    }
  }
}

class _RetryableHttpException implements Exception {
  const _RetryableHttpException(this.message);

  final String message;

  @override
  String toString() => message;
}

String _formatAmzDate(DateTime utc) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${utc.year.toString().padLeft(4, '0')}'
      '${two(utc.month)}'
      '${two(utc.day)}'
      'T'
      '${two(utc.hour)}'
      '${two(utc.minute)}'
      '${two(utc.second)}'
      'Z';
}

String _hostHeader(Uri uri) {
  final isDefaultPort =
      !uri.hasPort ||
      (uri.scheme == 'https' && uri.port == 443) ||
      (uri.scheme == 'http' && uri.port == 80);
  if (isDefaultPort) {
    return uri.host;
  }
  return '${uri.host}:${uri.port}';
}

String _canonicalUri(Uri uri) {
  final rawPath = uri.path.isEmpty ? '/' : uri.path;
  final segments = rawPath.split('/');
  final encoded = segments.map(_awsPercentEncode).join('/');
  return encoded.startsWith('/') ? encoded : '/$encoded';
}

String _canonicalQueryString(Uri uri) {
  if (uri.queryParametersAll.isEmpty) {
    return '';
  }
  final pairs = <String>[];
  uri.queryParametersAll.forEach((key, values) {
    final encodedKey = _awsPercentEncode(key);
    for (final value in values) {
      pairs.add('$encodedKey=${_awsPercentEncode(value)}');
    }
  });
  pairs.sort();
  return pairs.join('&');
}

String _awsPercentEncode(String input) {
  final bytes = utf8.encode(input);
  final buffer = StringBuffer();
  for (final byte in bytes) {
    final isUnreserved =
        (byte >= 0x41 && byte <= 0x5A) || // A-Z
        (byte >= 0x61 && byte <= 0x7A) || // a-z
        (byte >= 0x30 && byte <= 0x39) || // 0-9
        byte == 0x2D || // -
        byte == 0x2E || // .
        byte == 0x5F || // _
        byte == 0x7E; // ~
    if (isUnreserved) {
      buffer.writeCharCode(byte);
    } else {
      buffer
        ..write('%')
        ..write(byte.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
  }
  return buffer.toString();
}

List<int> _hmacSha256(List<int> key, String message) {
  return Hmac(sha256, key).convert(utf8.encode(message)).bytes;
}

String _hmacSha256Hex(List<int> key, String message) {
  return Hmac(sha256, key).convert(utf8.encode(message)).toString();
}
