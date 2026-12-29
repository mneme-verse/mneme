import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mneme/resources/corpus_archive_codec.dart';

export 'package:mneme/search/semantic_search_service.dart'
    show defaultEmbeddingModelId;

/// Persistent key-value storage backing [CorpusManifestClient]'s optional
/// manifest cache.
abstract class CorpusManifestCache {
  Future<String?> read(String key);

  Future<void> write(String key, String value);
}

/// Base URL of the published corpus release. The trailing slash keeps
/// [Uri.resolve] inside the tag directory instead of replacing it.
Uri corpusReleaseBase(String tag) =>
    Uri.parse('https://github.com/mneme-verse/mneme/releases/download/$tag/');

/// Bundled fallback corpus data version written by `tool/builder.dart`
/// (`generateManifest`) and published by `tool/publish_data.dart` as release
/// `data-v<version>`. At runtime [CorpusManifestClient] prefers `latest.json`
/// when configured and falls back to this version when offline or unavailable.
const corpusDataVersion = '1.0+17';

/// Highest corpus database schema version accepted by this app binary.
/// Kept in sync with `corpusSchemaVersion` in `lib/db/database.dart`.
const maxSupportedCorpusSchemaVersion = 8;

/// Release tag for a corpus data version, e.g. `data-v1.0+17`. App releases
/// and corpus data tags stay separate, so bumping this never touches app
/// versioning.
String corpusReleaseTagFor(String version) => 'data-v$version';

/// Bundled fallback corpus release tag, derived from [corpusDataVersion].
const corpusReleaseTag = 'data-v$corpusDataVersion';

/// Fallback compressed pack sizes in bytes for [corpusDataVersion], used for
/// upfront download estimates before `manifest.json` loads or when offline.
const Map<String, int> fallbackCorpusPackBytes = {
  'ru': 9342688,
  'en': 9187056,
};

/// Fallback compressed L0 catalog pack sizes in bytes for upfront Fast Start
/// estimates before `manifest.json` loads or when offline.
const Map<String, int> fallbackCatalogPackBytes = {
  'ru': 9342688,
  'en': 9187056,
};

/// Fallback compressed L2 FTS index pack sizes in bytes for
/// [corpusDataVersion], used for upfront download estimates before
/// `manifest.json` loads.
const Map<String, int> fallbackFtsPackBytes = {
  'ru': 76212647,
  'en': 132311854,
};

/// Fallback compressed L4 vector index pack sizes in bytes for
/// [corpusDataVersion], used for upfront download estimates before
/// `manifest.json` loads.
const Map<String, int> fallbackVectorPackBytes = {
  'ru': 21002663,
  'en': 22350844,
};

/// Fallback compressed shared L3 embedding model size in bytes for
/// [corpusDataVersion], used for upfront download estimates before
/// `manifest.json` loads.
const int fallbackEmbeddingModelBytes = 29722739;

/// Fallback compressed pack size in bytes for languages not listed in
/// [fallbackCorpusPackBytes].
const int defaultFallbackCorpusPackBytes = 120 * 1024 * 1024;

final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
final _safeFilePattern = RegExp(r'^[A-Za-z0-9._-]+$');
final _corpusVersionPattern = RegExp(r'^(\d+)\.(\d+)\+(\d+)$');
final _safeVersionPattern = RegExp(r'^[0-9A-Za-z.+-]+$');
final _safeTagPattern = RegExp(r'^data-v[0-9A-Za-z.+-]+$');

/// Compares two corpus data version strings (e.g. `1.0+9` vs `1.0+13`).
///
/// Parses `major.minor+build` numerically so multi-digit build numbers sort
/// properly; falls back to lexicographical comparison for other formats.
int compareCorpusVersions(String a, String b) {
  final matchA = _corpusVersionPattern.firstMatch(a);
  final matchB = _corpusVersionPattern.firstMatch(b);
  if (matchA != null && matchB != null) {
    final majorCmp = int.parse(matchA.group(1)!)
        .compareTo(int.parse(matchB.group(1)!));
    if (majorCmp != 0) return majorCmp;
    final minorCmp = int.parse(matchA.group(2)!)
        .compareTo(int.parse(matchB.group(2)!));
    if (minorCmp != 0) return minorCmp;
    return int.parse(matchA.group(3)!).compareTo(int.parse(matchB.group(3)!));
  }
  return a.compareTo(b);
}

/// Compatible corpus release pointer resolved from `latest.json`.
class CorpusLatestRelease {
  const CorpusLatestRelease({
    required this.version,
    required this.tag,
    this.schemaVersion,
  });

  final String version;
  final String tag;
  final int? schemaVersion;
}

/// Common descriptor for a downloadable manifest resource.
class ResourceFileInfo {
  const ResourceFileInfo({
    required this.file,
    required this.sha256,
    required this.sizeBytes,
  });

  final String file;
  final String sha256;
  final int sizeBytes;
}

/// One L1 author/bucket shard inside `modules.shards`.
class CorpusShardInfo extends ResourceFileInfo {
  const CorpusShardInfo({
    required this.shardId,
    required super.file,
    required super.sha256,
    required super.sizeBytes,
    this.poemCount,
    this.authorIds = const [],
  });

  final String shardId;
  final int? poemCount;
  final List<int> authorIds;
}

/// One L4 per-language vector index descriptor inside `modules.vectors`.
class CorpusVectorInfo extends ResourceFileInfo {
  const CorpusVectorInfo({
    required super.file,
    required super.sha256,
    required super.sizeBytes,
    required this.modelId,
    required this.dims,
    this.count,
    this.hasInt8Rescore = true,
  });

  final String modelId;
  final int dims;
  final int? count;
  final bool hasInt8Rescore;
}

/// Shared L3 multilingual embedding model descriptor at manifest root.
class EmbeddingModelInfo extends ResourceFileInfo {
  const EmbeddingModelInfo({
    required this.id,
    required super.file,
    required super.sha256,
    required super.sizeBytes,
    required this.dims,
    this.version = '',
    this.license = '',
  });

  final String id;
  final int dims;
  final String version;
  final String license;
}

/// Optional progressive-download modules for one language.
class CorpusModulesInfo {
  const CorpusModulesInfo({
    this.catalog,
    this.shards = const {},
    this.fts,
    this.vectors,
  });

  final ResourceFileInfo? catalog;
  final Map<String, CorpusShardInfo> shards;
  final ResourceFileInfo? fts;
  final CorpusVectorInfo? vectors;

  bool get hasCatalog => catalog != null;
}

/// One language pack from the published `manifest.json`.
class CorpusPackInfo {
  const CorpusPackInfo({
    required this.language,
    required this.file,
    required this.sha256,
    required this.sizeBytes,
    required this.version,
    this.schemaVersion = 2,
    this.modules,
  });

  final String language;
  final String file;
  final String sha256;
  final int sizeBytes;
  final String version;
  final int schemaVersion;
  final CorpusModulesInfo? modules;

  bool get isModular => modules?.hasCatalog ?? false;

  /// True when this pack includes a monolithic full database distinct from
  /// the L0 catalog. Catalog-primary releases set `file` equal to
  /// `modules.catalog.file` and omit the full pack.
  bool get hasFullPack =>
      modules?.catalog == null || file != modules!.catalog!.file;
}

/// Parsed corpus manifest including all language packs and optional shared
/// embedding model metadata.
class CorpusManifest {
  const CorpusManifest({
    required this.packs,
    this.embeddingModel,
  });

  final Map<String, CorpusPackInfo> packs;
  final EmbeddingModelInfo? embeddingModel;

  /// First non-empty corpus version reported by the packs in this manifest.
  String? get version {
    for (final pack in packs.values) {
      if (pack.version.isNotEmpty) return pack.version;
    }
    return null;
  }
}

/// Thrown when the published manifest does not satisfy the schema-two through
/// schema-eight contract.
class CorpusManifestException implements Exception {
  const CorpusManifestException(this.message);

  final String message;

  @override
  String toString() => 'CorpusManifestException($message)';
}

/// Fetches and validates the corpus manifest, then resolves pack URLs.
class CorpusManifestClient {
  CorpusManifestClient({
    http.Client? client,
    Uri? manifestUrl,
    this.latestUrl,
    this.fallbackManifestUrl,
    this.fallbackManifestUrlForTag,
    this.manifestCache,
    this.maxRetries = 3,
    this.retryDelay = defaultRetryDelay,
    this.requestTimeout = const Duration(seconds: 15),
    this.latestTimeout = const Duration(seconds: 5),
    this.maxSupportedSchemaVersion = maxSupportedCorpusSchemaVersion,
  }) : _client = client ?? http.Client(),
       manifestUrl =
           manifestUrl ??
           corpusReleaseBase(corpusReleaseTag).resolve('manifest.json') {
    _activeManifestUrl = this.manifestUrl;
    _activeFallbackManifestUrl = fallbackManifestUrl;
  }

  static const _cacheStorageKey = 'corpus_manifest_cache_v1';
  static const _latestCacheStorageKey = 'corpus_latest_release_v1';

  final http.Client _client;
  final Uri manifestUrl;

  /// Optional pointer URL (e.g. `https://<r2-host>/latest.json`) advertising
  /// the latest published corpus release without rebuilding the app binary.
  final Uri? latestUrl;

  /// Optional secondary manifest URL (e.g. GitHub Releases) used when
  /// [manifestUrl] (e.g. Cloudflare R2) is unreachable or fails.
  final Uri? fallbackManifestUrl;

  /// Optional builder returning a secondary manifest URL for a dynamically
  /// resolved release tag (e.g. `data-v1.0+14`).
  final Uri Function(String tag)? fallbackManifestUrlForTag;

  /// Optional persistent cache populated after live HTTP 200 manifest fetches.
  final CorpusManifestCache? manifestCache;

  /// Highest corpus schema version this client can install from `latest.json`.
  final int maxSupportedSchemaVersion;

  /// Timeout applied when probing [latestUrl].
  final Duration latestTimeout;

  Uri? _resolvedManifestUrl;
  late Uri _activeManifestUrl;
  Uri? _activeFallbackManifestUrl;
  String _activeVersion = corpusDataVersion;
  bool _latestResolutionAttempted = false;
  CorpusManifest? _cachedManifest;
  bool _lastManifestFromCache = false;

  /// Active corpus version (dynamically resolved from [latestUrl] when
  /// available, otherwise [corpusDataVersion]).
  String get activeVersion => _activeVersion;

  /// Whether this client is configured to discover releases via [latestUrl].
  bool get hasDynamicVersionSource => latestUrl != null;

  /// Whether the most recently returned manifest was loaded from
  /// [manifestCache] instead of a live network fetch.
  bool get lastManifestFromCache => _lastManifestFromCache;

  /// Clears any in-memory cached manifest and resets `latest.json` resolution
  /// so the next fetch reads fresh metadata.
  void invalidateCache() {
    _cachedManifest = null;
    _lastManifestFromCache = false;
    _latestResolutionAttempted = false;
  }

  /// Maximum retries for transient network or 5xx/408/429 responses.
  final int maxRetries;

  /// Backoff delay before retry `attempt` (0-indexed).
  final Duration Function(int attempt) retryDelay;

  /// Timeout for each manifest HTTP GET attempt.
  final Duration requestTimeout;

  /// Exponential backoff: 1s, 2s, 4s.
  static Duration defaultRetryDelay(int attempt) =>
      Duration(seconds: 1 << attempt.clamp(0, 3));

  /// Resolves the target compatible corpus release from [latestUrl], falling
  /// back cleanly to the cached pointer (when newer than [corpusDataVersion])
  /// or [corpusDataVersion] when offline, 404, or incompatible.
  Future<String> resolveTargetVersion({
    bool retry = false,
    bool forceRefresh = false,
  }) async {
    final pointerUrl = latestUrl;
    if (pointerUrl == null) return _activeVersion;
    if (_latestResolutionAttempted && !forceRefresh) return _activeVersion;
    _latestResolutionAttempted = true;

    final timeout = latestTimeout < requestTimeout
        ? latestTimeout
        : requestTimeout;
    CorpusLatestRelease? resolved;
    try {
      final response = await _fetchFromUrl(
        pointerUrl,
        retry: retry,
        timeout: timeout,
      );
      if (response.statusCode == 200) {
        resolved = _parseLatestBody(utf8.decode(response.bodyBytes));
      }
    } on Object {
      resolved = null;
    }

    if (resolved != null) {
      _applyResolvedRelease(pointerUrl, resolved);
      final cache = manifestCache;
      if (cache != null) {
        await cache.write(
          _latestCacheStorageKey,
          json.encode({
            'latestUrl': pointerUrl.toString(),
            'version': resolved.version,
            'tag': resolved.tag,
          }),
        );
      }
      return _activeVersion;
    }

    final cache = manifestCache;
    if (cache != null) {
      final cached = await _readCachedLatestRelease(cache, pointerUrl);
      if (cached != null &&
          compareCorpusVersions(cached.version, corpusDataVersion) > 0) {
        _applyResolvedRelease(pointerUrl, cached);
        return _activeVersion;
      }
    }

    _activeVersion = corpusDataVersion;
    _resolvedManifestUrl = null;
    _activeManifestUrl = manifestUrl;
    _activeFallbackManifestUrl = fallbackManifestUrl;
    return _activeVersion;
  }

  /// Returns the pack entry for [language].
  ///
  /// Throws [CorpusManifestException] for missing entries or entries that
  /// violate the schema-two through schema-seven contract.
  Future<CorpusPackInfo> packFor(String language) async {
    final response = await _fetchManifest();
    final body = utf8.decode(response.bodyBytes);
    final raw = _decodeManifest(response, decodedBody: body);
    final pack = _parsePack(language, raw[language]);
    final parsed = _parseManifestMap(raw);
    _cachedManifest = parsed;
    _lastManifestFromCache = false;
    final manifestVersion = parsed.version;
    if (manifestVersion != null) {
      _activeVersion = manifestVersion;
    }
    await _persistRawManifest(body);
    return pack;
  }

  /// Fetches and validates all compatible packs in `manifest.json`.
  ///
  /// Non-pack or invalid entries (e.g. metadata keys) are skipped so upfront
  /// size previews do not fail on unrelated manifest entries.
  Future<Map<String, CorpusPackInfo>> fetchAllPacks({bool retry = true}) async {
    final manifest = await fetchManifest(retry: retry);
    return manifest.packs;
  }

  /// Fetches and validates the full manifest from the network, including
  /// optional `embedding_model` metadata, and updates caches on success.
  Future<CorpusManifest> fetchManifest({bool retry = true}) async {
    final response = await _fetchManifest(retry: retry);
    final body = utf8.decode(response.bodyBytes);
    final raw = _decodeManifest(response, decodedBody: body);
    final parsed = _parseManifestMap(raw);
    _cachedManifest = parsed;
    _lastManifestFromCache = false;
    final manifestVersion = parsed.version;
    if (manifestVersion != null) {
      _activeVersion = manifestVersion;
    }
    await _persistRawManifest(body);
    return parsed;
  }

  /// Returns a cached manifest when available (memory first, then
  /// [manifestCache] matching [activeVersion] and URL), falling back to a live
  /// [fetchManifest] call on miss or corrupt cache entry.
  Future<CorpusManifest> fetchManifestPreferCache({bool retry = true}) async {
    final inMemory = _cachedManifest;
    if (inMemory != null) return inMemory;

    final cache = manifestCache;
    if (cache != null) {
      final cached = await _readCachedManifest(cache);
      if (cached != null) {
        _cachedManifest = cached;
        _lastManifestFromCache = true;
        return cached;
      }
    }
    return fetchManifest(retry: retry);
  }

  /// Download URL for [pack] inside the active release directory.
  Uri packUrl(CorpusPackInfo pack) => _activeManifestUrl.resolve(pack.file);

  /// Download URL for any module [file] inside the active release directory.
  Uri resourceUrl(String file) => _activeManifestUrl.resolve(file);

  /// Secondary download URL for [file] when a fallback manifest URL is
  /// configured and distinct from the currently active manifest host.
  Uri? fallbackResourceUrl(String file) {
    final fallback = _activeFallbackManifestUrl;
    if (fallback == null || _activeManifestUrl == fallback) return null;
    return fallback.resolve(file);
  }

  void _applyResolvedRelease(Uri pointerUrl, CorpusLatestRelease release) {
    _activeVersion = release.version;
    final resolvedUrl = pointerUrl.resolve('${release.tag}/manifest.json');
    _resolvedManifestUrl = resolvedUrl;
    _activeManifestUrl = resolvedUrl;
    _activeFallbackManifestUrl =
        fallbackManifestUrlForTag?.call(release.tag) ?? fallbackManifestUrl;
  }

  CorpusLatestRelease? _parseLatestBody(String body) {
    try {
      final decoded = json.decode(body);
      if (decoded is! Map<String, dynamic>) return null;
      return _parseLatestRelease(decoded);
    } on FormatException {
      return null;
    }
  }

  CorpusLatestRelease? _parseLatestRelease(Map<String, dynamic> decoded) {
    final releases = decoded['releases'];
    if (releases is List && releases.isNotEmpty) {
      for (final entry in releases) {
        if (entry is! Map<String, dynamic>) continue;
        final parsed = _parseSingleLatestEntry(entry);
        if (parsed != null) return parsed;
      }
      return null;
    }
    return _parseSingleLatestEntry(decoded);
  }

  CorpusLatestRelease? _parseSingleLatestEntry(Map<String, dynamic> entry) {
    final version = entry['version'];
    if (version is! String ||
        version == '.' ||
        version == '..' ||
        !_safeVersionPattern.hasMatch(version)) {
      return null;
    }
    final rawTag = entry['tag'];
    final tag = rawTag == null
        ? corpusReleaseTagFor(version)
        : (rawTag is String && _safeTagPattern.hasMatch(rawTag)
              ? rawTag
              : null);
    if (tag == null) return null;

    final rawSchema = entry['schema_version'];
    int? schemaVersion;
    if (rawSchema != null) {
      if (rawSchema is! int ||
          rawSchema < 2 ||
          rawSchema > maxSupportedSchemaVersion) {
        return null;
      }
      schemaVersion = rawSchema;
    }
    return CorpusLatestRelease(
      version: version,
      tag: tag,
      schemaVersion: schemaVersion,
    );
  }

  Future<CorpusLatestRelease?> _readCachedLatestRelease(
    CorpusManifestCache cache,
    Uri pointerUrl,
  ) async {
    try {
      final raw = await cache.read(_latestCacheStorageKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = json.decode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['latestUrl'] != pointerUrl.toString()) return null;
      return _parseSingleLatestEntry(decoded);
    } on Object {
      return null;
    }
  }

  Future<void> _persistRawManifest(String body) async {
    final cache = manifestCache;
    if (cache == null) return;
    final envelope = json.encode({
      'version': _activeVersion,
      'manifestUrl': manifestUrl.toString(),
      if (latestUrl != null) 'latestUrl': latestUrl.toString(),
      'activeManifestUrl': _activeManifestUrl.toString(),
      'body': body,
    });
    await cache.write(_cacheStorageKey, envelope);
  }

  Future<CorpusManifest?> _readCachedManifest(CorpusManifestCache cache) async {
    try {
      final envelopeRaw = await cache.read(_cacheStorageKey);
      if (envelopeRaw == null || envelopeRaw.isEmpty) return null;
      final envelope = json.decode(envelopeRaw);
      if (envelope is! Map<String, dynamic>) return null;
      final pointerUrl = latestUrl;
      if (pointerUrl != null) {
        if (envelope['latestUrl'] != pointerUrl.toString()) return null;
        final cachedVersion = envelope['version'];
        if (cachedVersion is! String ||
            cachedVersion.isEmpty ||
            compareCorpusVersions(cachedVersion, corpusDataVersion) < 0) {
          return null;
        }
        _activeVersion = cachedVersion;
        _activeFallbackManifestUrl =
            fallbackManifestUrlForTag?.call(
              corpusReleaseTagFor(cachedVersion),
            ) ??
            fallbackManifestUrl;
      } else {
        if (envelope['version'] != corpusDataVersion) return null;
        if (envelope['manifestUrl'] != manifestUrl.toString()) return null;
      }
      final body = envelope['body'];
      if (body is! String || body.isEmpty) return null;
      final activeRaw = envelope['activeManifestUrl'];
      if (activeRaw is String && activeRaw.isNotEmpty) {
        _activeManifestUrl = Uri.parse(activeRaw);
      }
      final raw = _decodeManifestBody(body);
      return _parseManifestMap(raw);
    } on Object {
      return null;
    }
  }

  CorpusManifest _parseManifestMap(Map<String, dynamic> raw) {
    final packs = <String, CorpusPackInfo>{};
    EmbeddingModelInfo? embeddingModel;
    for (final entry in raw.entries) {
      if (entry.key == 'embedding_model') {
        embeddingModel = _tryParseEmbeddingModel(entry.value);
        continue;
      }
      try {
        packs[entry.key] = _parsePack(entry.key, entry.value);
      } on CorpusManifestException {
        // Skip metadata or entries for other schema versions.
      }
    }
    return CorpusManifest(packs: packs, embeddingModel: embeddingModel);
  }

  Map<String, dynamic> _decodeManifest(
    http.Response response, {
    String? decodedBody,
  }) {
    if (response.statusCode != 200) {
      throw CorpusManifestException(
        'manifest fetch failed: HTTP ${response.statusCode}',
      );
    }
    return _decodeManifestBody(decodedBody ?? utf8.decode(response.bodyBytes));
  }

  Map<String, dynamic> _decodeManifestBody(String body) {
    final Object? decoded;
    try {
      decoded = json.decode(body);
    } on FormatException catch (error) {
      throw CorpusManifestException('manifest is not JSON: $error');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const CorpusManifestException('manifest is not a JSON object');
    }
    return decoded;
  }

  CorpusPackInfo _parsePack(String language, Object? entry) {
    if (entry is! Map<String, dynamic>) {
      throw CorpusManifestException(
        'manifest has no entry for "$language" and no fallback is allowed',
      );
    }

    final schemaVersion = entry['schema_version'];
    if (schemaVersion is! int ||
        schemaVersion < 2 ||
        schemaVersion > maxSupportedSchemaVersion) {
      throw CorpusManifestException(
        'unsupported schema_version $schemaVersion for "$language"',
      );
    }

    final sha256 = _requireSha256(entry['sha256'], 'entry "$language"');
    final size = _requirePositiveInt(entry['size'], 'entry "$language"');

    final rawModules = entry['modules'];
    final modules = rawModules == null
        ? null
        : _parseModules(language, rawModules);

    // The connection layer probes `<language>.db.{zst,gz}` (or, for modular
    // packs with a catalog descriptor, `<language>.catalog.db.{zst,gz}`).
    // Anything else would install a file the app never opens.
    final file = entry['file'];
    final allowsCatalogPrimary = modules?.hasCatalog ?? false;
    final allowedPrimary = [
      ...fullPackCandidates(language),
      if (allowsCatalogPrimary) ...catalogPackCandidates(language),
    ];
    if (file is! String || !allowedPrimary.contains(file)) {
      throw CorpusManifestException(
        'entry "$language" must name one of '
        '${allowedPrimary.map((f) => '"$f"').join(', ')}',
      );
    }

    return CorpusPackInfo(
      language: language,
      file: file,
      sha256: sha256,
      sizeBytes: size,
      version: (entry['version'] ?? '').toString(),
      schemaVersion: schemaVersion,
      modules: modules,
    );
  }

  CorpusModulesInfo _parseModules(String language, Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw CorpusManifestException(
        'entry "$language" modules must be a JSON object',
      );
    }

    final catalog = raw['catalog'] == null
        ? null
        : _parseFileInfo(
            raw['catalog'],
            context: 'entry "$language" catalog',
            allowedFiles: catalogPackCandidates(language),
          );
    final fts = raw['fts'] == null
        ? null
        : _parseFileInfo(
            raw['fts'],
            context: 'entry "$language" fts',
            allowedFiles: ftsPackCandidates(language),
          );

    final shards = <String, CorpusShardInfo>{};
    final rawShards = raw['shards'];
    if (rawShards != null) {
      if (rawShards is! Map<String, dynamic>) {
        throw CorpusManifestException(
          'entry "$language" shards must be a JSON object',
        );
      }
      for (final entry in rawShards.entries) {
        final shardId = entry.key;
        final value = entry.value;
        if (!_isSafeFileName(shardId)) {
          throw CorpusManifestException(
            'entry "$language" shard id "$shardId" is invalid',
          );
        }
        final info = _parseFileInfo(
          value,
          context: 'entry "$language" shard "$shardId"',
          allowedFiles: shardPackCandidates(language, shardId),
        );
        final map = value as Map<String, dynamic>;
        final rawAuthorIds = map['author_ids'];
        final authorIds = rawAuthorIds is List
            ? rawAuthorIds.whereType<int>().toList()
            : const <int>[];
        shards[shardId] = CorpusShardInfo(
          shardId: shardId,
          file: info.file,
          sha256: info.sha256,
          sizeBytes: info.sizeBytes,
          poemCount: map['poem_count'] is int ? map['poem_count'] as int : null,
          authorIds: authorIds,
        );
      }
    }

    CorpusVectorInfo? vectors;
    final rawVectors = raw['vectors'];
    if (rawVectors != null) {
      final info = _parseFileInfo(
        rawVectors,
        context: 'entry "$language" vectors',
        allowedFiles: ['$language.vec.bin.gz'],
      );
      final map = rawVectors as Map<String, dynamic>;
      final modelId = map['model_id'];
      final dims = map['dims'];
      if (modelId is! String || !_isSafeFileName(modelId)) {
        throw CorpusManifestException(
          'entry "$language" vectors lacks a valid model_id',
        );
      }
      if (dims is! int || dims <= 0) {
        throw CorpusManifestException(
          'entry "$language" vectors lacks positive dims',
        );
      }
      vectors = CorpusVectorInfo(
        file: info.file,
        sha256: info.sha256,
        sizeBytes: info.sizeBytes,
        modelId: modelId,
        dims: dims,
        count: map['count'] is int ? map['count'] as int : null,
        hasInt8Rescore: map['has_int8_rescore'] != false,
      );
    }

    return CorpusModulesInfo(
      catalog: catalog,
      shards: shards,
      fts: fts,
      vectors: vectors,
    );
  }

  EmbeddingModelInfo? _tryParseEmbeddingModel(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    try {
      final info = _parseFileInfo(
        raw,
        context: 'embedding_model',
      );
      final dims = raw['dims'];
      if (dims is! int || dims <= 0) return null;
      final id = raw['id'] is String && _isSafeFileName(raw['id'] as String)
          ? raw['id'] as String
          : info.file;
      return EmbeddingModelInfo(
        id: id,
        file: info.file,
        sha256: info.sha256,
        sizeBytes: info.sizeBytes,
        dims: dims,
        version: (raw['version'] ?? '').toString(),
        license: (raw['license'] ?? '').toString(),
      );
    } on CorpusManifestException {
      return null;
    }
  }

  ResourceFileInfo _parseFileInfo(
    Object? raw, {
    required String context,
    List<String>? allowedFiles,
  }) {
    if (raw is! Map<String, dynamic>) {
      throw CorpusManifestException('$context must be a JSON object');
    }
    final file = raw['file'];
    if (file is! String || !_isSafeFileName(file)) {
      throw CorpusManifestException('$context lacks a valid file name');
    }
    if (allowedFiles != null && !allowedFiles.contains(file)) {
      throw CorpusManifestException(
        '$context must name one of '
        '${allowedFiles.map((f) => '"$f"').join(', ')}',
      );
    }
    final sha256 = _requireSha256(raw['sha256'], context);
    final size = _requirePositiveInt(raw['size'], context);
    return ResourceFileInfo(file: file, sha256: sha256, sizeBytes: size);
  }

  String _requireSha256(Object? value, String context) {
    if (value is! String || !_sha256Pattern.hasMatch(value)) {
      throw CorpusManifestException('$context lacks a valid sha256 checksum');
    }
    return value;
  }

  int _requirePositiveInt(Object? value, String context) {
    if (value is! int || value <= 0) {
      throw CorpusManifestException('$context lacks a positive size');
    }
    return value;
  }

  bool _isSafeFileName(String id) {
    if (id.isEmpty || id == '.' || id == '..') return false;
    return _safeFilePattern.hasMatch(id);
  }

  Future<http.Response> _fetchManifest({bool retry = true}) async {
    if (latestUrl != null && !_latestResolutionAttempted) {
      await resolveTargetVersion();
    }
    final primary = _resolvedManifestUrl ?? manifestUrl;
    final fallback = _activeFallbackManifestUrl;
    try {
      final response = await _fetchFromUrl(primary, retry: retry);
      if (response.statusCode == 200 || fallback == null) {
        _activeManifestUrl = primary;
        return response;
      }
    } on Object {
      if (fallback == null) rethrow;
    }
    final fallbackResponse = await _fetchFromUrl(fallback, retry: retry);
    if (fallbackResponse.statusCode == 200) {
      _activeManifestUrl = fallback;
    }
    return fallbackResponse;
  }

  Future<http.Response> _fetchFromUrl(
    Uri url, {
    required bool retry,
    Duration? timeout,
  }) async {
    final retryLimit = retry ? maxRetries : 0;
    final effectiveTimeout = timeout ?? requestTimeout;
    for (var attempt = 0; ; attempt++) {
      try {
        final response = await _client.get(url).timeout(effectiveTimeout);
        if (!_isTransientStatus(response.statusCode) || attempt >= retryLimit) {
          return response;
        }
      } on http.ClientException {
        if (attempt >= retryLimit) rethrow;
      } on TimeoutException {
        if (attempt >= retryLimit) rethrow;
      }
      final delay = retryDelay(attempt);
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
    }
  }

  bool _isTransientStatus(int statusCode) {
    return statusCode == 408 ||
        statusCode == 429 ||
        (statusCode >= 500 && statusCode < 600);
  }
}
