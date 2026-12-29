import 'dart:typed_data';

import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/corpus_shard_reader.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/resource_repository.dart';

export 'package:mneme/resources/corpus_shard_types.dart';

/// Downloads, verifies, and parses L1 shard packs using [CorpusManifestClient]
/// and [ResourceRepository], deduplicating concurrent requests for the same
/// shard.
class ManifestCorpusShardLoader implements ProgressiveShardLoader {
  ManifestCorpusShardLoader({
    required this.manifestClient,
    required this.resources,
  });

  final CorpusManifestClient manifestClient;
  final ResourceRepository resources;

  final _inFlightBytes = <String, Future<({String file, Uint8List bytes})?>>{};
  CorpusManifest? _cachedManifest;
  bool _cachedManifestFromDisk = false;

  /// Clears cached manifest metadata so subsequent loads re-fetch it.
  void invalidateManifest() {
    _cachedManifest = null;
    _cachedManifestFromDisk = false;
    manifestClient.invalidateCache();
  }

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
    bool includePassages = true,
  }) async {
    final downloaded = await _downloadShardBytes(
      language: language,
      shardId: shardId,
    );
    if (downloaded == null) return null;
    return readShardPayloadBytes(
      downloaded.bytes,
      shardKey: '${language}_$shardId',
      includePassages: includePassages,
    );
  }

  @override
  Future<FastShardHandle?> openShardForPoem({
    required String language,
    required String shardId,
    required String priorityPoemKey,
    bool includePassages = true,
  }) async {
    final downloaded = await _downloadShardBytes(
      language: language,
      shardId: shardId,
    );
    if (downloaded == null) return null;
    final opened = await openShardBytesForPoem(
      downloaded.bytes,
      shardKey: '${language}_$shardId',
      priorityPoemKey: priorityPoemKey,
      includePassages: includePassages,
    );
    return FastShardHandle(
      priorityBody: opened.priorityBody,
      readRemaining: opened.readAll,
      cleanupRawCache: () => resources.uninstallModule(downloaded.file),
      dispose: opened.dispose,
    );
  }

  @override
  Future<void> cleanupShardCache({
    required String language,
    required String shardId,
  }) async {
    final knownFile =
        _cachedManifest?.packs[language]?.modules?.shards[shardId]?.file;
    if (knownFile != null) {
      await resources.uninstallModule(knownFile);
      return;
    }
    for (final candidate in shardPackCandidates(language, shardId)) {
      await resources.uninstallModule(candidate);
    }
  }

  Future<({String file, Uint8List bytes})?> _downloadShardBytes({
    required String language,
    required String shardId,
  }) {
    final key = '$language/$shardId';
    final existing = _inFlightBytes[key];
    if (existing != null) return existing;

    final future = _fetchShardBytes(language: language, shardId: shardId);
    _inFlightBytes[key] = future;
    future.whenComplete(() {
      _inFlightBytes.remove(key)?.ignore();
    }).ignore();
    return future;
  }

  Future<CorpusShardInfo?> _resolveShardInfo({
    required String language,
    required String shardId,
  }) async {
    var manifest = _cachedManifest;
    if (manifest == null) {
      manifest = await manifestClient.fetchManifestPreferCache();
      _cachedManifest = manifest;
      _cachedManifestFromDisk = manifestClient.lastManifestFromCache;
    }

    var shard = manifest.packs[language]?.modules?.shards[shardId];
    if (shard == null && _cachedManifestFromDisk) {
      manifest = await manifestClient.fetchManifest();
      _cachedManifest = manifest;
      _cachedManifestFromDisk = false;
      shard = manifest.packs[language]?.modules?.shards[shardId];
    }
    return shard;
  }

  Future<({String file, Uint8List bytes})?> _fetchShardBytes({
    required String language,
    required String shardId,
  }) async {
    final shard = await _resolveShardInfo(language: language, shardId: shardId);
    if (shard == null) return null;

    final bytes = await resources.installAndReadGunzippedModuleBytes(
      shard.file,
      manifestClient.resourceUrl(shard.file).toString(),
      shard.sha256,
      sizeBytes: shard.sizeBytes,
      fallbackUrl: manifestClient.fallbackResourceUrl(shard.file)?.toString(),
    );
    if (bytes == null) return null;
    return (file: shard.file, bytes: bytes);
  }
}
