import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/corpus_shard_reader.dart';
import 'package:mneme/resources/corpus_shard_types.dart';
import 'package:mneme/resources/resource_repository.dart';

export 'package:mneme/resources/corpus_shard_types.dart';

/// Downloads, verifies, and parses L1 shard packs using [CorpusManifestClient]
/// and [ResourceRepository], deduplicating concurrent requests for the same
/// shard.
class ManifestCorpusShardLoader implements CorpusShardLoader {
  ManifestCorpusShardLoader({
    required this.manifestClient,
    required this.resources,
  });

  final CorpusManifestClient manifestClient;
  final ResourceRepository resources;

  final _inFlight = <String, Future<ShardPayload?>>{};
  CorpusManifest? _cachedManifest;

  /// Clears cached manifest metadata so subsequent loads re-fetch it.
  void invalidateManifest() {
    _cachedManifest = null;
  }

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) {
    final key = '$language/$shardId';
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _fetchAndParse(language: language, shardId: shardId);
    _inFlight[key] = future;
    future.whenComplete(() {
      _inFlight.remove(key)?.ignore();
    }).ignore();
    return future;
  }

  Future<ShardPayload?> _fetchAndParse({
    required String language,
    required String shardId,
  }) async {
    final manifest = _cachedManifest ??= await manifestClient.fetchManifest();
    final pack = manifest.packs[language];
    final shard = pack?.modules?.shards[shardId];
    if (shard == null) return null;

    await resources.installModule(
      shard.file,
      manifestClient.resourceUrl(shard.file).toString(),
      shard.sha256,
      sizeBytes: shard.sizeBytes,
      fallbackUrl: manifestClient.fallbackResourceUrl(shard.file)?.toString(),
    );

    final bytes = await resources.readGunzippedModuleBytes(shard.file);
    if (bytes == null) return null;
    return readShardPayloadBytes(bytes, shardKey: '${language}_$shardId');
  }
}
