// CLI tool uses print for output and simple error handling
// ignore_for_file: avoid_print, avoid_catches_without_on_clauses
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:args/args.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:http/http.dart' as http;
import 'package:mneme/db/database.dart';
import 'package:mneme/db/poem_first_line.dart';
import 'package:mneme/db/poem_length.dart';
import 'package:mneme/recitation/passage_builder.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/fts_database.dart'
    show ftsModulePassagesFtsDdl, ftsModulePoemsFtsDdl;
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

import 'author_names.dart';
import 'r2_cache.dart';
import 'typography.dart';

export 'package:mneme/recitation/passage_builder.dart'
    show passageStrideTokens, passageWindowTokens;

export 'r2_cache.dart' show CorpusArchiveCache;

const _availableCorpora = ['cs', 'de', 'en', 'hu', 'no', 'pt', 'ru', 'sl'];
const zenodoRecordId = '17414036';
const zenodoBaseUrl = 'https://zenodo.org/records/$zenodoRecordId/files';

/// Object key for a cached PoeTree corpus archive in private R2 storage.
String poetreeCacheKey(String lang) => 'poetree/$zenodoRecordId/$lang.zip';

/// Languages with a Wikisource overlay archive in private R2 storage.
const wikisourceSupportedLanguages = {'ru', 'en'};

/// Display name used in database license metadata and manifest attribution.
String? wikisourceDisplayName(String lang) => switch (lang) {
  'ru' => 'Russian Wikisource',
  'en' => 'English Wikisource',
  _ => null,
};

/// Object key for a cached Wikisource overlay archive in private R2 storage.
String wikisourceCacheKey(String lang) => 'wikisource/latest/$lang.zip';

const _filesPerHarvestIsolate = 500;
const _dbInsertBatchSize = 2500;

const _languageNames = {
  'cs': 'Čeština',
  'de': 'Deutsch',
  'en': 'English',
  'hu': 'Magyar',
  'no': 'Norsk',
  'pt': 'Português',
  'ru': 'Русский',
  'sl': 'Slovenščina',
};

/// PoeTree corpus ETL script that downloads and converts PoeTree JSON files
/// to SQLite database.
void main(List<String> args) async {
  final parser = _buildArgParser();

  try {
    final results = parser.parse(args);

    // Handle --help flag
    if (results['help'] as bool) {
      _printHelp(parser);
      return;
    }

    final cleanBefore = (results['clean-before'] as List<String>).toSet();
    final cleanAfter = (results['clean-after'] as List<String>).toSet();

    // Parse languages
    var selectedLanguages = _availableCorpora;

    if (results.wasParsed('languages')) {
      selectedLanguages = results['languages'] as List<String>;
    }

    print('🌳 PoeTree ETL Script');
    print('=' * 60);
    if (selectedLanguages.length < _availableCorpora.length) {
      print('📋 Selected languages: ${selectedLanguages.join(", ")}');
    }

    final noR2Cache = results['no-r2-cache'] as bool;
    final archiveCache = noR2Cache
        ? null
        : R2CacheClient.fromEnvironment(
            Platform.environment,
            bucketOverride: results['r2-cache-bucket'] as String?,
          );

    final builder = PoeTreeBuilder(
      popularityDir: results['popularity-dir'] as String,
      archiveCache: archiveCache,
    );

    try {
      // Clean specified targets before starting
      if (cleanBefore.isNotEmpty) {
        await builder.cleanFiles(cleanBefore, selectedLanguages);
      }

      final tempDir = Directory('.poetree');

      if (results['warm-r2-cache'] as bool) {
        if (archiveCache == null) {
          stderr.writeln(
            'Error: --warm-r2-cache requires CLOUDFLARE_R2_CACHE_BUCKET '
            '(or --r2-cache-bucket), CLOUDFLARE_ACCOUNT_ID, and '
            'CLOUDFLARE_API_TOKEN (and cannot be combined with --no-r2-cache).',
          );
          exit(1);
        }
        await builder.warmR2Cache(
          tempDir,
          selectedLanguages,
          cleanZipAfter: cleanAfter.contains('poetree'),
        );
        if (cleanAfter.contains('poetree') && tempDir.existsSync()) {
          await builder.cleanFilesAfter({'poetree'}, tempDir);
        }
        print('\n✅ Private R2 cache warming complete.');
        return;
      }

      final manifestOnly = results['manifest-only'] as bool;
      final modularOnly = results['modular-only'] as bool;
      final majorAuthorThreshold = int.parse(
        results['major-author-threshold'] as String,
      );
      final bucketTargetPoems = int.parse(
        results['bucket-target-poems'] as String,
      );

      if (manifestOnly) {
        print('\n📜 Generating manifest...');
        await builder.generateManifest();
        print('\n✅ Complete! Manifest updated in ${builder.dbOutputDir}/');
        return;
      }

      if (modularOnly) {
        print('\n📦 Preparing existing databases for modular build...');
        final dbDir = Directory(builder.dbOutputDir);
        for (final lang in selectedLanguages) {
          final rawDb = File(path.join(dbDir.path, '$lang.db'));
          final zstDb = File(path.join(dbDir.path, '$lang.db.zst'));
          final gzDb = File(path.join(dbDir.path, '$lang.db.gz'));
          if (!rawDb.existsSync() && zstDb.existsSync()) {
            print('  ↳ Decompressing ${path.basename(zstDb.path)}...');
            final compressed = await zstDb.readAsBytes();
            final decoded = ZstdDecoder().decodeBytes(compressed);
            await rawDb.writeAsBytes(decoded);
          } else if (!rawDb.existsSync() && gzDb.existsSync()) {
            print('  ↳ Decompressing ${path.basename(gzDb.path)}...');
            final compressed = await gzDb.readAsBytes();
            final decoded = GZipCodec().decode(compressed);
            await rawDb.writeAsBytes(decoded);
          }
        }
        print('\n🧩 Building modular catalog, shard, and FTS packs...');
        await builder.buildModularArtifacts(
          selectedLanguages,
          majorAuthorThreshold: majorAuthorThreshold,
          bucketTargetPoems: bucketTargetPoems,
        );
      } else {
        // Smart download: automatically detects and skips existing files
        await builder.downloadCorpora(tempDir, selectedLanguages);

        print('\n🗄️  Building databases...');
        await builder.buildDatabase(tempDir, selectedLanguages, cleanBefore);

        if (results['compress'] as bool) {
          print('\n🗜️  Compressing databases...');
          await builder.compressDatabases(selectedLanguages);
        }

        if (results['modular'] as bool) {
          print('\n🧩 Building modular catalog, shard, and FTS packs...');
          await builder.buildModularArtifacts(
            selectedLanguages,
            majorAuthorThreshold: majorAuthorThreshold,
            bucketTargetPoems: bucketTargetPoems,
          );
        }
      }

      print('\n📜 Generating manifest...');
      await builder.generateManifest();

      print('\n✅ Complete! Databases generated in ${builder.dbOutputDir}/');

      // Clean up files after processing if requested
      if (cleanAfter.isNotEmpty) {
        await builder.cleanFilesAfter(cleanAfter, tempDir);
      } else if (tempDir.existsSync()) {
        print(
          '\nℹ️  Kept files in .poetree/ (use --clean-after=poetree to remove)',
        );
      }
    } finally {
      archiveCache?.close();
    }
  } on ArgParserException catch (e) {
    stderr.writeln('Error: ${e.message}\n');
    _printHelp(parser);
    exit(1);
  }
}

/// Build argument parser
ArgParser _buildArgParser() {
  return ArgParser()
    ..addFlag(
      'help',
      abbr: 'h',
      negatable: false,
      help: 'Show this help message',
    )
    ..addFlag(
      'manifest-only',
      negatable: false,
      help: 'Only regenerate manifest.json from existing artifacts.',
    )
    ..addFlag(
      'compress',
      defaultsTo: true,
      help: 'Compress built .db files to .db.zst (disable with --no-compress).',
    )
    ..addFlag(
      'modular',
      negatable: false,
      help:
          'Generate L0 catalog, L1 body-only shards, and L2 FTS index '
          'packs.',
    )
    ..addFlag(
      'modular-only',
      negatable: false,
      help:
          'Skip PoeTree download/build; decompress existing <lang>.db.{zst,gz} '
          'if needed, build modular artifacts, and regenerate manifest.json.',
    )
    ..addOption(
      'major-author-threshold',
      defaultsTo: '200',
      help: 'Minimum poem count for a dedicated author shard.',
    )
    ..addOption(
      'bucket-target-poems',
      defaultsTo: '500',
      help: 'Target poem count for grouped bucket shards.',
    )
    ..addOption(
      'popularity-dir',
      defaultsTo: 'tool/popularity',
      help: 'Directory containing optional <lang>.json popularity snapshots.',
    )
    ..addMultiOption(
      'clean-before',
      allowed: ['poetree', 'db', 'gz', 'zst'],
      help:
          'Clean specific files BEFORE processing.\n'
          'poetree: Remove .poetree/ directory (ZIP + JSON)\n'
          'db: Remove uncompressed .db files\n'
          'gz/zst: Remove compressed .db.gz and .db.zst files',
    )
    ..addMultiOption(
      'clean-after',
      allowed: ['poetree', 'db'],
      help:
          'Clean specific files AFTER processing.\n'
          'poetree: Remove .poetree/ directory (save space)\n'
          'db: Remove uncompressed .db files (keep only .gz)',
    )
    ..addOption(
      'r2-cache-bucket',
      help:
          'Private Cloudflare R2 bucket used to cache raw PoeTree ZIP '
          'archives (overrides CLOUDFLARE_R2_CACHE_BUCKET).',
    )
    ..addFlag(
      'no-r2-cache',
      negatable: false,
      help:
          'Disable private Cloudflare R2 archive caching even when '
          'CLOUDFLARE_R2_CACHE_BUCKET is configured.',
    )
    ..addFlag(
      'warm-r2-cache',
      negatable: false,
      help:
          'Populate missing PoeTree ZIP archives in the private R2 bucket '
          'from Zenodo without building SQLite databases.',
    )
    ..addMultiOption(
      'languages',
      abbr: 'l',
      allowed: _availableCorpora,
      help: 'Download only specified languages',
      defaultsTo: _availableCorpora,
    );
}

/// Print help information
void _printHelp(ArgParser parser) {
  print('''
🌳 PoeTree ETL Script - Build SQLite database from PoeTree corpus

USAGE:
    dart run tool/builder.dart [OPTIONS]

OPTIONS:
${parser.usage}

EXAMPLES:
    # Download all corpora and build database (keeps all files by default)
    dart run tool/builder.dart

    # Download only English and Russian
    dart run tool/builder.dart --languages=en,ru

    # Clean everything and rebuild from scratch
    dart run tool/builder.dart --clean-before=poetree,db,gz

    # Clean only databases before rebuilding
    dart run tool/builder.dart --clean-before=db,gz

    # Rebuild DBs using existing ZIP/JSON files (auto-detected)
    dart run tool/builder.dart --clean-before=db,gz

    # Clean up .poetree/ directory after building (save disk space)
    dart run tool/builder.dart --clean-after=poetree

    # Build and keep only compressed DBs (remove .db files after compression)
    dart run tool/builder.dart --clean-after=db

    # Populate missing PoeTree ZIP archives in private R2 cache
    dart run tool/builder.dart --warm-r2-cache --r2-cache-bucket=mneme-cache --clean-after=poetree

NOTE:
    Files are kept by default to avoid re-downloads and DB rebuilds.
    Downloads ~1.6 GB of ZIP files. Extracted content uses ~21 GB (~23 GB total).
    When CLOUDFLARE_R2_CACHE_BUCKET, CLOUDFLARE_ACCOUNT_ID, and
    CLOUDFLARE_API_TOKEN are set, raw ZIPs are read/written through private R2.
    Use --clean-before to remove files before processing starts.
    Use --clean-after to remove files after processing completes (save space).
''');
}

class PoeTreeBuilder {
  PoeTreeBuilder({
    http.Client? client,
    this.dbOutputDir = 'assets/database',
    this.authorNamesDir = defaultAuthorNamesDir,
    this.authorOverridesPath = defaultAuthorOverridesPath,
    this.popularityDir = 'tool/popularity',
    this.minPoemsForStanzaCheck = 100,
    this.resolvePoeTreeIds = true,
    this.archiveCache,
    Future<void> Function(String, String)? zipExtractor,
    Future<void> Function(String)? compressor,
  }) : client = client ?? http.Client(),
       zipExtractor = zipExtractor ?? _defaultZipExtractor,
       compressor = compressor ?? _defaultCompressor;

  final http.Client client;
  final String dbOutputDir;
  final String authorNamesDir;
  final String authorOverridesPath;
  final String popularityDir;

  /// Optional private archive cache (e.g. Cloudflare R2) for raw ZIPs.
  final CorpusArchiveCache? archiveCache;

  /// Minimum number of poems in a built corpus before requiring at least one
  /// poem with blank-line stanza breaks. Small synthetic test corpora skip the
  /// guard, while real corpora fail loudly instead of publishing flat text.
  final int minPoemsForStanzaCheck;

  /// Whether to query `poetree.org` during `buildDatabases` to resolve numeric
  /// `id_` values for direct poem links. Disabled in offline unit tests.
  final bool resolvePoeTreeIds;
  final Future<void> Function(String, String) zipExtractor;
  final Future<void> Function(String) compressor;

  ({Map<String, int> poems, Map<String, int> authors}) _loadPopularitySnapshot(
    String langCode,
  ) {
    final file = File(path.join(popularityDir, '$langCode.json'));
    if (!file.existsSync()) {
      return (poems: const <String, int>{}, authors: const <String, int>{});
    }
    final decoded = json.decode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      return (poems: const <String, int>{}, authors: const <String, int>{});
    }
    Map<String, int> readIntMap(String key) {
      final raw = decoded[key];
      if (raw is! Map) return const <String, int>{};
      return {
        for (final entry in raw.entries)
          if (entry.key is String &&
              entry.value is int &&
              (entry.value as int) > 0)
            entry.key as String: entry.value as int,
      };
    }

    return (poems: readIntMap('poems'), authors: readIntMap('authors'));
  }

  static Future<void> _defaultCompressor(String path) {
    return Isolate.run(() => compressFile(path));
  }

  /// Clean existing database and temp files based on specified targets
  Future<void> cleanFiles(
    Set<String> cleanTargets,
    List<String> selectedLanguages,
  ) async {
    print('\n🧹 Cleaning files...');

    final dbDir = Directory(dbOutputDir);

    // Clean database files (.db, .db.gz, .db.zst, and modular archives)
    final cleanCompressed =
        cleanTargets.contains('gz') || cleanTargets.contains('zst');
    if (cleanTargets.contains('db') || cleanCompressed) {
      if (dbDir.existsSync()) {
        final entities = dbDir.listSync();
        for (final entity in entities) {
          final filename = path.basename(entity.path);

          // Check if it's a database file for a selected language
          var lang = '';
          var shouldDelete = false;

          if (cleanCompressed &&
              (filename.endsWith('.db.gz') || filename.endsWith('.db.zst'))) {
            lang = filename.split('.').first;
            shouldDelete = selectedLanguages.contains(lang);
          }
          // Handle .db files (not .db.gz/.db.zst)
          else if (cleanTargets.contains('db') && filename.endsWith('.db')) {
            lang = filename.substring(0, filename.length - 3);
            shouldDelete = selectedLanguages.contains(lang);
          }

          if (shouldDelete) {
            entity.deleteSync();
            print('  ✓ Deleted $filename');
          }
        }
      }
    }

    // Clean poetree directory (ZIP + JSON files)
    if (cleanTargets.contains('poetree')) {
      final tempDir = Directory('.poetree');
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
        print('  ✓ Deleted .poetree directory');
      }
    }
  }

  /// Clean files after processing completes
  Future<void> cleanFilesAfter(
    Set<String> cleanTargets,
    Directory tempDir,
  ) async {
    print('\n🧹 Cleaning up files after processing...');

    // Clean poetree directory (ZIP + JSON files)
    if (cleanTargets.contains('poetree') && tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
      print('  ✓ Deleted .poetree directory');
    }

    // Clean uncompressed DB files (keep only .gz)
    if (cleanTargets.contains('db')) {
      final dbDir = Directory(dbOutputDir);
      if (dbDir.existsSync()) {
        final dbFiles = dbDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.db'))
            .toList();

        for (final file in dbFiles) {
          file.deleteSync();
          print('  ✓ Deleted ${path.basename(file.path)} (kept .gz)');
        }
      }
    }
  }

  /// Download CC-BY-SA 4.0 licensed corpora from private R2 cache or Zenodo.
  Future<void> downloadCorpora(
    Directory tempDir,
    List<String> languages,
  ) async {
    print('\n📥 Downloading corpora...');

    // Use selected languages
    final corpora = languages;

    if (!tempDir.existsSync()) {
      tempDir.createSync(recursive: true);
    }

    print('     ℹ️  Downloading ${corpora.length} corpora in parallel...');

    await Future.wait<void>(
      corpora.map(
        (lang) => downloadAndExtractCorpus(lang, zenodoBaseUrl, tempDir),
      ),
    );
  }

  /// Download and extract a single corpus.
  ///
  /// [waitForRetry] backs off between transient failures; tests inject an
  /// immediate future to avoid real delays.
  Future<void> downloadAndExtractCorpus(
    String lang,
    String baseUrl,
    Directory tempDir, {
    Future<void> Function(Duration)? waitForRetry,
  }) async {
    await _downloadAndExtractPoeTree(
      lang,
      baseUrl,
      tempDir,
      waitForRetry: waitForRetry,
    );
    await _downloadAndExtractWikisourceOverlay(lang, tempDir);
  }

  Future<void> _downloadAndExtractPoeTree(
    String lang,
    String baseUrl,
    Directory tempDir, {
    Future<void> Function(Duration)? waitForRetry,
  }) async {
    final langDir = Directory(path.join(tempDir.path, lang));
    final zipFile = File(path.join(tempDir.path, '$lang.zip'));

    // Check if already extracted with JSON files
    if (langDir.existsSync()) {
      final hasJsonFiles = langDir
          .listSync(recursive: true)
          .whereType<File>()
          .any((f) => f.path.endsWith('.json'));

      if (hasJsonFiles) {
        print('  ✓ Using existing $lang corpus');
        return;
      }
    }

    // Check if ZIP exists but not extracted
    if (zipFile.existsSync()) {
      print('  📦 Extracting existing $lang.zip...');
      try {
        await zipExtractor(zipFile.path, tempDir.path);
        print('     ✓ [$lang] Extracted');
        return;
      } catch (e) {
        print('     ❌ Extraction failed: $e');
        // Fall through to cache / re-download
        zipFile.deleteSync();
      }
    }

    // Check private R2 cache before hitting Zenodo.
    final cache = archiveCache;
    final cacheKey = poetreeCacheKey(lang);
    if (cache != null) {
      print('  ☁️  [$lang] Checking private R2 cache ($cacheKey)...');
      try {
        final hit = await cache.download(cacheKey, zipFile);
        if (hit) {
          print('     📦 [$lang] Extracting cached archive...');
          try {
            await zipExtractor(zipFile.path, tempDir.path);
            print('     ✓ [$lang] Restored from private R2 cache');
            return;
          } catch (e) {
            print(
              '     ⚠️  [$lang] Cached archive extraction failed ($e); '
              'falling back to Zenodo...',
            );
            if (zipFile.existsSync()) {
              zipFile.deleteSync();
            }
          }
        } else {
          print(
            '     ℹ️  [$lang] Private R2 cache miss; '
            'downloading from Zenodo...',
          );
        }
      } catch (e) {
        print(
          '     ⚠️  [$lang] Private R2 cache read failed ($e); '
          'falling back to Zenodo...',
        );
        if (zipFile.existsSync()) {
          zipFile.deleteSync();
        }
      }
    }

    // Download and extract, retrying transient failures (Zenodo
    // occasionally answers large files with 504). A missing archive
    // (404) fails fast instead of burning the retry budget.
    final zipUrl = '$baseUrl/$lang.zip';
    print('  ⬇️  Downloading $lang.zip...');

    // Zenodo intermittently answers multi-gigabyte files with 504;
    // eight attempts ride out a bad quarter-hour.
    const maxAttempts = 8;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final response = await client.get(Uri.parse(zipUrl));
        if (response.statusCode == 200) {
          await zipFile.writeAsBytes(response.bodyBytes);
          final sizeMB = response.bodyBytes.length / 1024 / 1024;
          print('     ✓ [$lang] Downloaded ${sizeMB.toStringAsFixed(1)} MB');

          // Extract zip file
          print('     📦 [$lang] Extracting...');
          await zipExtractor(zipFile.path, tempDir.path);
          print('     ✓ [$lang] Extracted');

          // Write through to private R2 cache if configured (non-fatal).
          if (cache != null) {
            try {
              print('     ☁️  [$lang] Uploading to private R2 cache...');
              await cache.upload(cacheKey, zipFile);
              print('     ☁️  [$lang] Cached in private R2');
            } catch (e) {
              print('     ⚠️  [$lang] Failed to populate private R2 cache: $e');
            }
          }

          // Keep zip file for future use
          return;
        }
        if (response.statusCode == 404 || attempt == maxAttempts) {
          print('     ❌ [$lang] Failed: HTTP ${response.statusCode}');
          return;
        }
        print(
          '     ⚠️  [$lang] HTTP ${response.statusCode}, '
          'retrying ($attempt/$maxAttempts)...',
        );
      } catch (e) {
        if (attempt == maxAttempts) {
          print('     ❌ [$lang] Error: $e');
          return;
        }
        print('     ⚠️  [$lang] Error: $e ($attempt/$maxAttempts)...');
      }
      await (waitForRetry ?? Future.delayed)(Duration(seconds: 30 * attempt));
    }
  }

  /// Overlays the cached Wikisource archive (`wikisource/latest/<lang>.zip`)
  /// into `<tempDir>/<lang>/` when present locally or in the private R2 cache.
  ///
  /// Missing archives or cache read errors are non-fatal so PoeTree-only builds
  /// keep working offline and without Wikisource credentials.
  Future<void> _downloadAndExtractWikisourceOverlay(
    String lang,
    Directory tempDir,
  ) async {
    if (!wikisourceSupportedLanguages.contains(lang)) return;
    final langDir = Directory(path.join(tempDir.path, lang));
    if (langDir.existsSync()) {
      final hasWsJson = langDir
          .listSync(recursive: true)
          .whereType<File>()
          .any(
            (f) =>
                path.basename(f.path).startsWith('ws_') &&
                f.path.endsWith('.json'),
          );
      if (hasWsJson) {
        print('  ✓ [$lang] Using existing Wikisource overlay');
        return;
      }
    }

    final wsZip = File(path.join(tempDir.path, 'wikisource_$lang.zip'));
    if (wsZip.existsSync()) {
      print('  📦 [$lang] Extracting existing Wikisource overlay...');
      try {
        await zipExtractor(wsZip.path, tempDir.path);
        print('     ✓ [$lang] Wikisource overlay extracted');
        return;
      } catch (e) {
        print('     ⚠️  [$lang] Existing Wikisource overlay failed ($e)');
        wsZip.deleteSync();
      }
    }

    final cache = archiveCache;
    if (cache == null) return;
    final cacheKey = wikisourceCacheKey(lang);
    print('  ☁️  [$lang] Checking Wikisource R2 cache ($cacheKey)...');
    try {
      final hit = await cache.download(cacheKey, wsZip);
      if (!hit) {
        print('     ℹ️  [$lang] No Wikisource overlay in R2 cache');
        return;
      }
      print('     📦 [$lang] Extracting Wikisource overlay...');
      try {
        await zipExtractor(wsZip.path, tempDir.path);
        print('     ✓ [$lang] Wikisource overlay restored from private R2');
      } catch (e) {
        print('     ⚠️  [$lang] Wikisource overlay extraction failed ($e)');
        if (wsZip.existsSync()) {
          wsZip.deleteSync();
        }
      }
    } catch (e) {
      print('     ⚠️  [$lang] Wikisource R2 cache read failed ($e)');
      if (wsZip.existsSync()) {
        wsZip.deleteSync();
      }
    }
  }

  /// Populates missing raw PoeTree ZIP archives in the private R2 cache
  /// without extracting 21 GB of JSON or building SQLite databases.
  ///
  /// Processes languages sequentially to stay gentle on Zenodo and keep peak
  /// disk usage to one archive at a time when [cleanZipAfter] is `true`.
  Future<void> warmR2Cache(
    Directory tempDir,
    List<String> languages, {
    bool cleanZipAfter = false,
    Future<void> Function(Duration)? waitForRetry,
    Future<bool> Function(String url, File destination)? archiveDownloader,
    bool Function(File zipFile)? zipValidator,
  }) async {
    final cache = archiveCache;
    if (cache == null) {
      throw StateError('warmR2Cache requires a configured archiveCache.');
    }

    if (!tempDir.existsSync()) {
      tempDir.createSync(recursive: true);
    }

    final downloader = archiveDownloader ?? _streamDownloadToFile;
    final validator = zipValidator ?? _isValidCorpusZip;
    final failed = <String>[];

    print('\n☁️  Warming private R2 cache (${languages.length} languages)...');

    for (final lang in languages) {
      final cacheKey = poetreeCacheKey(lang);
      final zipFile = File(path.join(tempDir.path, '$lang.zip'));

      try {
        if (await cache.exists(cacheKey)) {
          print('  ✓ [$lang] Already cached in private R2 ($cacheKey)');
          continue;
        }

        if (zipFile.existsSync() && !validator(zipFile)) {
          print(
            '  ⚠️  [$lang] Existing local $lang.zip is invalid; removing...',
          );
          zipFile.deleteSync();
        }

        if (!zipFile.existsSync()) {
          final zipUrl = '$zenodoBaseUrl/$lang.zip';
          print('  ⬇️  [$lang] Downloading from Zenodo...');
          final downloaded = await _downloadArchiveWithRetry(
            lang: lang,
            zipUrl: zipUrl,
            destination: zipFile,
            downloader: downloader,
            validator: validator,
            waitForRetry: waitForRetry,
          );
          if (!downloaded) {
            failed.add(lang);
            continue;
          }
        } else {
          print('  📦 [$lang] Reusing valid local $lang.zip');
        }

        final sizeMB = zipFile.lengthSync() / 1024 / 1024;
        print(
          '  ☁️  [$lang] Uploading ${sizeMB.toStringAsFixed(1)} MB to '
          '$cacheKey...',
        );
        await cache.upload(cacheKey, zipFile);
        print('  ✓ [$lang] Cached in private R2');

        if (cleanZipAfter && zipFile.existsSync()) {
          zipFile.deleteSync();
        }
      } catch (e) {
        print('  ❌ [$lang] Failed: $e');
        failed.add(lang);
        if (cleanZipAfter && zipFile.existsSync()) {
          zipFile.deleteSync();
        }
      }
    }

    if (failed.isNotEmpty) {
      throw Exception(
        'Failed to warm private R2 cache for: ${failed.join(', ')}',
      );
    }
  }

  Future<bool> _downloadArchiveWithRetry({
    required String lang,
    required String zipUrl,
    required File destination,
    required Future<bool> Function(String url, File destination) downloader,
    required bool Function(File zipFile) validator,
    Future<void> Function(Duration)? waitForRetry,
  }) async {
    const maxAttempts = 8;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final ok = await downloader(zipUrl, destination);
        if (!ok) {
          print('     ❌ [$lang] Not found on Zenodo (HTTP 404)');
          return false;
        }
        if (!validator(destination)) {
          if (destination.existsSync()) {
            destination.deleteSync();
          }
          throw const FormatException('Downloaded ZIP contains no JSON files');
        }
        final sizeMB = destination.lengthSync() / 1024 / 1024;
        print('     ✓ [$lang] Downloaded ${sizeMB.toStringAsFixed(1)} MB');
        return true;
      } catch (e) {
        if (attempt == maxAttempts) {
          print(
            '     ❌ [$lang] Download failed after $maxAttempts attempts: $e',
          );
          return false;
        }
        print('     ⚠️  [$lang] Download error ($attempt/$maxAttempts): $e');
      }
      await (waitForRetry ?? Future.delayed)(Duration(seconds: 30 * attempt));
    }
    return false;
  }

  static Future<bool> _streamDownloadToFile(
    String url,
    File destination,
  ) async {
    final httpClient = HttpClient();
    final partFile = File('${destination.path}.part');
    try {
      final request = await httpClient.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode == HttpStatus.notFound) {
        await response.drain<void>();
        return false;
      }
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('HTTP ${response.statusCode}');
      }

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
    } catch (_) {
      if (partFile.existsSync()) {
        partFile.deleteSync();
      }
      rethrow;
    } finally {
      httpClient.close(force: true);
    }
  }

  static bool _isValidCorpusZip(File zipFile) {
    InputFileStream? input;
    try {
      input = InputFileStream(zipFile.path);
      final archive = ZipDecoder().decodeStream(input);
      return archive.files.any((f) => f.name.endsWith('.json'));
    } catch (_) {
      return false;
    } finally {
      input?.closeSync();
    }
  }

  /// Build SQLite database from PoeTree JSON files
  Future<void> buildDatabase(
    Directory tempDir,
    List<String> selectedLanguages,
    Set<String> cleanTargets,
  ) async {
    // Ensure the temp directory exists
    if (!tempDir.existsSync()) {
      throw Exception(
        'The .poetree/ directory does not exist. '
        'Please verify that the corpus files were downloaded correctly.',
      );
    }

    // Ensure output directory exists
    final dbDir = Directory(dbOutputDir);
    if (!dbDir.existsSync()) {
      dbDir.createSync(recursive: true);
    }

    var totalPoems = 0;
    var skippedPoems = 0;
    var processedFiles = 0;

    // Process each language directory
    final langDirs = tempDir.listSync().whereType<Directory>().where(
      (d) =>
          !path.basename(d.path).startsWith('.') &&
          selectedLanguages.contains(path.basename(d.path)),
    );

    for (final langDir in langDirs) {
      final langCode = path.basename(langDir.path);
      print('\n  📖 Processing $langCode corpus...');

      final dbPath = path.join(dbDir.path, '$langCode.db');
      final dbFile = File(dbPath);

      // Reuse an existing database only when it carries the current
      // build marker: user_version alone cannot prove the build finished
      // (triggers, poems, passages, FTS rows, metadata). The app applies
      // the same freshness rule on open.
      if (dbFile.existsSync() && !cleanTargets.contains('db')) {
        if (readCorpusBuildMarker(dbFile) == corpusDataVersion) {
          print('  ⏭️  Skipping $langCode (database already exists)');
          continue;
        }
        print('  ♻️  Rebuilding $langCode (missing or stale build marker)');
      }

      // Delete existing database for this language if cleaning
      if (dbFile.existsSync()) {
        dbFile.deleteSync();
      }

      print('  Opening database at $dbPath...');
      final db = AppDatabase(NativeDatabase(dbFile));

      // Optimization: Drop FTS triggers to speed up insertion
      await _dropFtsTriggers(db);

      // Find all JSON files recursively
      final jsonFiles = langDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList();

      // Phase 1: Harvest duplicate titles
      print('     🔍 Harvesting duplicates...');
      final harvestResult = await harvestDuplicates(jsonFiles);
      final altTitlesMap = harvestResult.altTitles;
      print('     ✓ Found alternates for ${altTitlesMap.length} poems');
      print(
        '     ✓ Identified ${harvestResult.duplicatePaths.length} duplicates '
        'to skip',
      );

      processedFiles += jsonFiles.length;

      // Filter out duplicates from processing list
      final uniqueJsonFiles = jsonFiles
          .where((f) => !harvestResult.duplicatePaths.contains(f.path))
          .toList();

      // Author Registry state
      final authorResolver = AuthorNameResolver.load(
        langCode: langCode,
        snapshotDir: authorNamesDir,
        overridesPath: authorOverridesPath,
      );
      final popularitySnapshot = _loadPopularitySnapshot(langCode);
      final poetreeIds = resolvePoeTreeIds
          ? await fetchPoeTreePoemIds(langCode, client: client)
          : const <String, int>{};
      final authorNameToId = <String, int>{};
      final authorIdToCount = <int, int>{};
      var nextAuthorId = 1;
      var nextPoemId = 1;
      // poemKeys already inserted for this language: exact duplicates
      // share a key and would violate its UNIQUE constraint.
      final seenPoemKeys = <String>{};
      // Batch queues
      final poemsBatch = <Map<String, dynamic>>[];
      final poemAuthorsBatch = <Map<String, dynamic>>[];
      // We don't batch authors incrementally because we update counts.
      // We insert them all at the end.

      // Phase 2: Process files and build database
      // Chunk files into batches for efficient bulk insert
      var langPoems = 0; // Initialize counter for this language
      var langStanzaPoems = 0;
      var hasWikisourcePoems = false;
      final batches = <List<File>>[];
      for (var i = 0; i < uniqueJsonFiles.length; i += _dbInsertBatchSize) {
        batches.add(uniqueJsonFiles.skip(i).take(_dbInsertBatchSize).toList());
      }

      print(
        '     ℹ️  Processing ${batches.length} batches using '
        '${Platform.numberOfProcessors} workers',
      );

      // Worker queue: Spawns N workers, each processes batches from the shared
      // list
      final workers = List.generate(Platform.numberOfProcessors, (_) async {
        while (batches.isNotEmpty) {
          final batch = batches.removeLast();

          // Prepare data for Isolate
          final filePaths = batch.map((f) => f.path).toList();

          // Run CPU-intensive parsing in a separate isolate
          final poemsData = await runBatchInIsolate(
            filePaths,
            langCode,
            altTitlesMap,
          );

          if (poemsData.isNotEmpty) {
            // Process the batch result on main thread to assign IDs
            // and manage relations.
            for (final p in poemsData) {
              final poemKey = p['poemKey'] as String;
              if (!seenPoemKeys.add(poemKey)) {
                skippedPoems++;
                continue;
              }
              if (poemKey.startsWith('wikisource:')) {
                hasWikisourcePoems = true;
              }
              final poemId = nextPoemId++;
              p['id'] = poemId; // Assign manual ID
              final poemPop = popularitySnapshot.poems[poemKey];
              if (poemPop != null) {
                p['popularity'] = poemPop;
              }
              final prefix = 'poetree:$langCode:';
              if (p['poetree_id'] == null && poemKey.startsWith(prefix)) {
                final mappedId = poetreeIds[poemKey.substring(prefix.length)];
                if (mappedId != null) {
                  p['poetree_id'] = mappedId;
                }
              }

              final rawAuthors = p['raw_authors'] as List<String>;
              final resolvedAuthors = <String>[];
              final seenResolvedAuthors = <String>{};
              for (final rawName in rawAuthors) {
                final resolved = authorResolver.resolve(rawName);
                if (seenResolvedAuthors.add(resolved)) {
                  resolvedAuthors.add(resolved);
                }
              }
              // Denormalize resolved author names for FTS (comma separated)
              p['author_names'] = resolvedAuthors.join(', ');

              // We remove 'raw_authors' before insert to avoid SQL error?
              // Only if we pass the map directly. batchInsertPoems extracts
              // specific fields, so it's fine to keep extra fields in the map.

              for (final authorName in resolvedAuthors) {
                var authorId = authorNameToId[authorName];
                if (authorId == null) {
                  authorId = nextAuthorId++;
                  authorNameToId[authorName] = authorId;
                  authorIdToCount[authorId] = 0;
                }

                authorIdToCount[authorId] = authorIdToCount[authorId]! + 1;

                poemAuthorsBatch.add({
                  'poem_id': poemId,
                  'author_id': authorId,
                });
              }

              if ((p['body'] as String).contains('\n\n')) {
                langStanzaPoems++;
              }
              poemsBatch.add(p);
            }

            // Flush batches if they get too big
            if (poemsBatch.length >= _dbInsertBatchSize) {
              await db.batchInsertPoems(poemsBatch);
              await db.batchInsertPoemAuthors(poemAuthorsBatch);

              langPoems += poemsBatch.length;
              totalPoems += poemsBatch.length;
              print('     ... $totalPoems poems processed');

              poemsBatch.clear();
              poemAuthorsBatch.clear();
            }
          }

          skippedPoems += batch.length - poemsData.length;
        }
      });

      await Future.wait(workers);

      // Flush remaining items
      if (poemsBatch.isNotEmpty) {
        await db.batchInsertPoems(poemsBatch);
        await db.batchInsertPoemAuthors(poemAuthorsBatch);
        langPoems += poemsBatch.length;
        totalPoems += poemsBatch.length;
      }

      print('\n  👥 Inserting ${authorNameToId.length} authors...');
      // Prepare authors for batch insert
      final authorsList = authorNameToId.entries.map((entry) {
        final authorPop = popularitySnapshot.authors[entry.key];
        return {
          'id': entry.value,
          'name': entry.key,
          'poem_count': authorIdToCount[entry.value] ?? 0,
          'popularity': ?authorPop,
        };
      }).toList();

      // Insert authors in batches
      for (var i = 0; i < authorsList.length; i += _dbInsertBatchSize) {
        final end = (i + _dbInsertBatchSize < authorsList.length)
            ? i + _dbInsertBatchSize
            : authorsList.length;
        await db.batchInsertAuthors(authorsList.sublist(i, end));
      }

      // Rebuild FTS
      print('\n  🏗️  Building FTS index...');
      await db.customStatement(
        'INSERT INTO poems_fts '
        '(rowid, title, author_names, body, alt_titles, first_line) '
        'SELECT id, title, author_names, body, alt_titles, first_line '
        'FROM poems',
      );

      // Restore triggers
      print('  🔄 Restoring FTS triggers...');
      await db.createFtsTriggers();

      // Build recitation passages and their FTS index
      print('  🔎 Building recitation passages...');
      final passageCount = await buildPassages(db);
      await db.customStatement(
        'INSERT INTO passages_fts (rowid, search_text) '
        'SELECT id, search_text FROM poem_passages',
      );
      print('     ✓ $passageCount passages indexed');

      if (langPoems >= minPoemsForStanzaCheck && langStanzaPoems == 0) {
        await db.close();
        if (dbFile.existsSync()) dbFile.deleteSync();
        throw StateError(
          'Corpus "$langCode" produced $langPoems poems with 0 stanza breaks; '
          'check PoeTree stanza_id extraction.',
        );
      }

      print('  🧹 Vacuuming database...');
      await db.customStatement('VACUUM;');

      // Insert Metadata
      print('  📝 Inserting metadata...');
      final wsName = wikisourceDisplayName(langCode) ?? 'Wikisource';
      final licenseMetadata = hasWikisourcePoems
          ? 'CC BY-SA 4.0 / PoeTree & $wsName'
          : 'CC BY-SA 4.0 / PoeTree';
      await db
          .into(db.metadata)
          .insert(
            MetadataCompanion.insert(key: 'license', value: licenseMetadata),
          );
      // Completion marker: reuse checks require it, so an interrupted
      // build below this point is rebuilt instead of published partial.
      await db
          .into(db.metadata)
          .insert(
            MetadataCompanion.insert(
              key: 'builder_complete',
              value: corpusDataVersion,
            ),
          );

      await db.close();
      print(
        '     ✓ $langPoems poems from $langCode '
        '($langStanzaPoems with stanzas)',
      );
    }

    print('\n  📊 Summary:');
    print('     • Total poems: $totalPoems');
    print('     • Skipped: $skippedPoems');
    print('     • Files processed: $processedFiles');
  }

  /// Reads the builder completion marker without opening drift.
  ///
  /// Returns null for missing files, missing tables, or builds that never
  /// finished: only a completed build of [corpusDataVersion] is reusable.
  static String? readCorpusBuildMarker(File dbFile) {
    if (!dbFile.existsSync()) return null;
    final probe = sqlite3.open(dbFile.path);
    try {
      final rows = probe.select(
        "SELECT value FROM metadata WHERE key = 'builder_complete'",
      );
      if (rows.isEmpty) return null;
      return rows.single['value'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Reads the `license` metadata value from a corpus database without drift.
  ///
  /// Returns `null` when [dbFile] is missing, unreadable, or lacks a license
  /// entry.
  static String? readCorpusLicense(File dbFile) {
    if (!dbFile.existsSync()) return null;
    final probe = sqlite3.open(dbFile.path);
    try {
      final rows = probe.select(
        "SELECT value FROM metadata WHERE key = 'license'",
      );
      if (rows.isEmpty) return null;
      return rows.single['value'] as String?;
    } catch (_) {
      return null;
    } finally {
      probe.close();
    }
  }

  /// Compress all generated .db files to .gz using Isolates
  Future<void> compressDatabases(List<String> selectedLanguages) async {
    final dbDir = Directory(dbOutputDir);
    if (!dbDir.existsSync()) return;

    final dbFiles = dbDir.listSync().whereType<File>().where((f) {
      if (!f.path.endsWith('.db')) return false;

      // Extract language code from filename (e.g., "en.db" -> "en")
      final filename = path.basename(f.path);
      if (filename.contains('.catalog.') ||
          filename.contains('.shard.') ||
          filename.contains('.fts.')) {
        return false;
      }
      final lang = filename.substring(0, filename.length - 3);

      if (!selectedLanguages.contains(lang)) return false;

      // Recompress when the database is newer than its archive, so a
      // rebuilt database never ships behind a stale pack.
      final zstFile = File(path.setExtension(f.path, '.db.zst'));
      if (zstFile.existsSync() &&
          !f.lastModifiedSync().isAfter(zstFile.lastModifiedSync())) {
        print('     ⏭️  Skipping $lang compression (already compressed)');
        return false;
      }

      return true;
    }).toList();

    if (dbFiles.isEmpty) {
      print('No databases found to compress.');
      return;
    }

    print('     ℹ️  Compressing ${dbFiles.length} databases in parallel...');

    // Note: We don't delete during compression
    // Deletion happens in _cleanFilesAfter if --clean-after=db is specified
    await Future.wait(dbFiles.map((file) => compressor(file.path)));
  }

  /// Generates modular progressive-download artifacts for each language in
  /// [selectedLanguages] whose full `<lang>.db` exists in [dbOutputDir]:
  /// - `<lang>.catalog.db(.gz)` (L0 metadata, authors, poem headers, no body)
  /// - `<lang>.shard.<shardId>.db(.gz)` (L1 poem bodies & recitation passages)
  /// - `<lang>.fts.db(.gz)` (L2 standalone full-text & passage index)
  Future<void> buildModularArtifacts(
    List<String> selectedLanguages, {
    int majorAuthorThreshold = 200,
    int bucketTargetPoems = 500,
  }) async {
    final dbDir = Directory(dbOutputDir);
    if (!dbDir.existsSync()) return;

    for (final lang in selectedLanguages) {
      final sourceFile = File(path.join(dbDir.path, '$lang.db'));
      if (!sourceFile.existsSync()) continue;

      final source = sqlite3.open(sourceFile.path, mode: OpenMode.readOnly);
      try {
        // Determine primary author per poem (highest poem_count first).
        final authorCounts = <int, int>{};
        for (final row in source.select(
          'SELECT id, poem_count FROM authors '
          'ORDER BY poem_count DESC, id ASC',
        )) {
          authorCounts[row['id'] as int] = row['poem_count'] as int;
        }

        final primaryAuthorByPoem = <int, int>{};
        for (final row in source.select(
          'SELECT poem_id, author_id FROM poem_authors '
          'ORDER BY poem_id, author_id',
        )) {
          final poemId = row['poem_id'] as int;
          final authorId = row['author_id'] as int;
          final existing = primaryAuthorByPoem[poemId];
          if (existing == null ||
              (authorCounts[authorId] ?? 0) > (authorCounts[existing] ?? 0)) {
            primaryAuthorByPoem[poemId] = authorId;
          }
        }

        // Assign shard IDs: prolific authors get dedicated shards `a<id>`;
        // smaller authors are grouped into deterministic buckets `b001`, ...
        final authorToShard = <int, String>{};
        var bucketIndex = 1;
        var bucketCount = 0;
        for (final entry in authorCounts.entries) {
          final authorId = entry.key;
          final count = entry.value;
          if (count >= majorAuthorThreshold) {
            authorToShard[authorId] = 'a$authorId';
          } else {
            if (bucketCount > 0 && bucketCount + count > bucketTargetPoems) {
              bucketIndex++;
              bucketCount = 0;
            }
            authorToShard[authorId] =
                'b${bucketIndex.toString().padLeft(3, '0')}';
            bucketCount += count;
          }
        }

        const defaultShardId = 'b001';
        final shardByPoemId = <int, String>{};
        final shardAuthors = <String, Set<int>>{};

        final poemCols = {
          for (final r in source.select('PRAGMA table_info(poems)'))
            r['name'] as String,
        };
        final hasPoemPop = poemCols.contains('popularity');
        final hasPoemPoeTreeId = poemCols.contains('poetree_id');
        final hasPoemLineCount = poemCols.contains('line_count');
        final poemRows = source.select(
          'SELECT id, title, author_names, body, year, alt_titles, '
          'poem_key, language, content_hash, first_line'
          '${hasPoemPop ? ', popularity' : ''}'
          '${hasPoemPoeTreeId ? ', poetree_id' : ''}'
          '${hasPoemLineCount ? ', line_count' : ''} '
          'FROM poems ORDER BY id ASC',
        );

        for (final row in poemRows) {
          final id = row['id'] as int;
          final primaryAuthor = primaryAuthorByPoem[id];
          final shardId = primaryAuthor == null
              ? defaultShardId
              : (authorToShard[primaryAuthor] ?? defaultShardId);
          shardByPoemId[id] = shardId;
          shardAuthors.putIfAbsent(shardId, () => <int>{});
          if (primaryAuthor != null) {
            shardAuthors[shardId]!.add(primaryAuthor);
          }
        }

        // Remove stale shard files for this language before writing new ones.
        final shardPrefix = '$lang.shard.';
        for (final existing in dbDir.listSync().whereType<File>()) {
          final name = path.basename(existing.path);
          if (name.startsWith(shardPrefix) &&
              (name.endsWith('.db') ||
                  name.endsWith('.db.gz') ||
                  name.endsWith('.db.zst'))) {
            existing.deleteSync();
          }
        }

        // 1. Build L0 catalog database (schema v7 via AppDatabase).
        final catalogFile = File(path.join(dbDir.path, '$lang.catalog.db'));
        if (catalogFile.existsSync()) catalogFile.deleteSync();
        final catalogDb = AppDatabase(NativeDatabase(catalogFile));
        try {
          await catalogDb.customStatement('SELECT 1'); // Ensure schema created.
          await _dropFtsTriggers(catalogDb);

          final authorCols = {
            for (final r in source.select('PRAGMA table_info(authors)'))
              r['name'] as String,
          };
          final hasAuthorPop = authorCols.contains('popularity');
          final authors = source.select(
            'SELECT id, name, poem_count'
            '${hasAuthorPop ? ', popularity' : ''} '
            'FROM authors ORDER BY id ASC',
          );
          await catalogDb.batchInsertAuthors([
            for (final r in authors)
              {
                'id': r['id'],
                'name': r['name'],
                'poem_count': r['poem_count'],
                if (hasAuthorPop) 'popularity': r['popularity'],
              },
          ]);

          final poemAuthors = source.select(
            'SELECT poem_id, author_id FROM poem_authors',
          );
          await catalogDb.batchInsertPoemAuthors([
            for (final r in poemAuthors)
              {'poem_id': r['poem_id'], 'author_id': r['author_id']},
          ]);

          final metadata = source.select('SELECT key, value FROM metadata');
          for (final r in metadata) {
            await catalogDb.customStatement(
              'INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?)',
              [r['key'], r['value']],
            );
          }

          final catalogPoems = [
            for (final r in poemRows)
              {
                'id': r['id'],
                'title': r['title'],
                'author_names': r['author_names'],
                'body': '',
                'year': r['year'],
                'alt_titles': r['alt_titles'],
                'poemKey': r['poem_key'],
                'language': r['language'],
                'contentHash': r['content_hash'],
                'shard_id': shardByPoemId[r['id'] as int],
                'body_downloaded': 0,
                'first_line': r['first_line'],
                if (hasPoemPop) 'popularity': r['popularity'],
                if (hasPoemPoeTreeId) 'poetree_id': r['poetree_id'],
                'line_count':
                    (hasPoemLineCount ? r['line_count'] as int? : null) ??
                    countPoemLength((r['body'] as String?) ?? ''),
              },
          ];
          for (var i = 0; i < catalogPoems.length; i += _dbInsertBatchSize) {
            final end = math.min(i + _dbInsertBatchSize, catalogPoems.length);
            await catalogDb.batchInsertPoems(catalogPoems.sublist(i, end));
          }

          await catalogDb.customStatement(
            "INSERT INTO poems_fts(poems_fts) VALUES('rebuild')",
          );
          await catalogDb.createFtsTriggers();
          await catalogDb.customStatement('VACUUM');
        } finally {
          await catalogDb.close();
        }
        await compressor(catalogFile.path);

        // 2. Build L1 shards (bodies only; clients derive recitation passages
        // locally when the L2 FTS module is not installed).
        final poemsByShard = <String, List<Row>>{};
        for (final r in poemRows) {
          final id = r['id'] as int;
          final shardId = shardByPoemId[id]!;
          poemsByShard.putIfAbsent(shardId, () => <Row>[]).add(r);
        }

        final shardDbPaths = <String>[];
        for (final entry in poemsByShard.entries) {
          final shardId = entry.key;
          final shardFile = File(
            path.join(dbDir.path, '$lang.shard.$shardId.db'),
          );
          if (shardFile.existsSync()) shardFile.deleteSync();
          final shardDb = sqlite3.open(shardFile.path);
          try {
            shardDb
              ..execute('''
                CREATE TABLE shard_poems (
                  poem_key TEXT PRIMARY KEY,
                  body TEXT NOT NULL
                )
              ''')
              ..execute('BEGIN');

            final insertPoem = shardDb.prepare(
              'INSERT INTO shard_poems (poem_key, body) VALUES (?, ?)',
            );
            for (final r in entry.value) {
              insertPoem.execute([r['poem_key'], r['body']]);
            }
            insertPoem.close();

            shardDb
              ..execute('COMMIT')
              ..execute('VACUUM');
          } finally {
            shardDb.close();
          }
          shardDbPaths.add(shardFile.path);
        }
        await Future.wait(shardDbPaths.map(compressor));

        // 3. Build L2 standalone FTS database.
        //
        // Both FTS5 tables are contentless (`content=''`): the client only
        // reads `rowid`, `bm25()`/`rank` and the passage token ranges, and
        // phrase/column queries only need the positional index. Storing the
        // indexed text again (poem bodies plus overlapping passage windows)
        // used to make up ~2/3 of the pack. Only 2-character prefixes are
        // indexed: 3+ character prefix scans are already fast without one.
        final ftsFile = File(path.join(dbDir.path, '$lang.fts.db'));
        if (ftsFile.existsSync()) ftsFile.deleteSync();
        final ftsDb = sqlite3.open(ftsFile.path);
        try {
          ftsDb
            ..execute('''
              CREATE TABLE poems_index (
                poem_id INTEGER PRIMARY KEY,
                poem_key TEXT NOT NULL,
                title TEXT NOT NULL,
                author_names TEXT NOT NULL,
                year INTEGER,
                alt_titles TEXT,
                shard_id TEXT,
                content_hash TEXT NOT NULL,
                first_line TEXT
              )
            ''')
            ..execute(ftsModulePoemsFtsDdl)
            ..execute('''
              CREATE TABLE poem_passages (
                id INTEGER PRIMARY KEY,
                poem_id INTEGER NOT NULL,
                poem_key TEXT NOT NULL,
                start_token INTEGER NOT NULL,
                end_token INTEGER NOT NULL
              )
            ''')
            ..execute(ftsModulePassagesFtsDdl)
            ..execute('BEGIN');

          final insertIdx = ftsDb.prepare(
            'INSERT INTO poems_index '
            '(poem_id, poem_key, title, author_names, year, alt_titles, '
            'shard_id, content_hash, first_line) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
          );
          final insertFts = ftsDb.prepare(
            'INSERT INTO poems_fts '
            '(rowid, title, author_names, body, alt_titles, first_line) '
            'VALUES (?, ?, ?, ?, ?, ?)',
          );
          for (final r in poemRows) {
            final id = r['id'] as int;
            insertIdx.execute([
              id,
              r['poem_key'],
              r['title'],
              r['author_names'],
              r['year'],
              r['alt_titles'],
              shardByPoemId[id],
              r['content_hash'],
              r['first_line'],
            ]);
            insertFts.execute([
              id,
              r['title'],
              r['author_names'],
              r['body'],
              r['alt_titles'],
              r['first_line'],
            ]);
          }
          insertIdx.close();
          insertFts.close();

          final poemKeyById = <int, String>{
            for (final r in poemRows) r['id'] as int: r['poem_key'] as String,
          };
          final insertPass = ftsDb.prepare(
            'INSERT INTO poem_passages '
            '(id, poem_id, poem_key, start_token, end_token) '
            'VALUES (?, ?, ?, ?, ?)',
          );
          final insertPassFts = ftsDb.prepare(
            'INSERT INTO passages_fts (rowid, search_text) VALUES (?, ?)',
          );
          for (final r in source.select(
            'SELECT id, poem_id, start_token, end_token, search_text '
            'FROM poem_passages ORDER BY id ASC',
          )) {
            final poemKey = poemKeyById[r['poem_id'] as int];
            if (poemKey == null) continue;
            insertPass.execute([
              r['id'],
              r['poem_id'],
              poemKey,
              r['start_token'],
              r['end_token'],
            ]);
            insertPassFts.execute([r['id'], r['search_text']]);
          }
          insertPass.close();
          insertPassFts.close();

          ftsDb
            ..execute("INSERT INTO poems_fts(poems_fts) VALUES('optimize')")
            ..execute(
              "INSERT INTO passages_fts(passages_fts) VALUES('optimize')",
            )
            ..execute('COMMIT')
            ..execute('VACUUM');
        } finally {
          ftsDb.close();
        }
        await compressor(ftsFile.path);

        print(
          '     ✓ Modular $lang: catalog + ${poemsByShard.length} shards + fts',
        );
      } finally {
        source.close();
      }
    }
  }

  /// Generate manifest.json for all `.db.zst`/`.db.gz` full or catalog-primary
  /// packs (and optional modular / vector / embedding model artifacts).
  Future<void> generateManifest() async {
    final dbDir = Directory(dbOutputDir);
    if (!dbDir.existsSync()) return;

    final allFiles = dbDir.listSync().whereType<File>().toList();
    final fullPackByLang = <String, File>{};
    final catalogPackByLang = <String, File>{};
    for (final f in allFiles) {
      final name = path.basename(f.path);
      if (name.contains('.shard.') || name.contains('.fts.')) continue;
      if (name.contains('.catalog.')) {
        if (name.endsWith('.catalog.db.zst')) {
          final lang = name.substring(
            0,
            name.length - '.catalog.db.zst'.length,
          );
          catalogPackByLang[lang] = f;
        } else if (name.endsWith('.catalog.db.gz')) {
          final lang = name.substring(
            0,
            name.length - '.catalog.db.gz'.length,
          );
          catalogPackByLang.putIfAbsent(lang, () => f);
        }
        continue;
      }
      if (name.endsWith('.db.zst')) {
        final lang = name.substring(0, name.length - '.db.zst'.length);
        fullPackByLang[lang] = f;
      } else if (name.endsWith('.db.gz')) {
        final lang = name.substring(0, name.length - '.db.gz'.length);
        fullPackByLang.putIfAbsent(lang, () => f);
      }
    }
    final languages = <String>{
      ...fullPackByLang.keys,
      ...catalogPackByLang.keys,
    }.toList()..sort();

    final manifest = <String, dynamic>{};

    // PoeTree attribution text (default when no Wikisource entries exist).
    const poeTreeLicenseText =
        'This dataset is adapted from the PoeTree corpus (Plecháč et al., '
        '2025; https://doi.org/10.5281/zenodo.17414036) under CC BY-SA 4.0. '
        'Mneme is not affiliated with the PoeTree team. '
        'See README for full attribution.';
    Map<String, String> combinedWikisourceLicenseObj(String lang) {
      final wsName = wikisourceDisplayName(lang) ?? 'Wikisource';
      return {
        'text':
            'This dataset is adapted from the PoeTree corpus (Plecháč et al., '
            '2025; https://doi.org/10.5281/zenodo.17414036) under CC BY-SA 4.0 '
            'and $wsName (CC BY-SA 4.0 / Public Domain, accessed via '
            'Wikimedia Enterprise). Mneme is not affiliated with the Wikimedia '
            'Foundation or the PoeTree team. See README for full attribution.',
        'url': 'https://creativecommons.org/licenses/by-sa/4.0/',
      };
    }

    const poeTreeLicenseObj = {
      'text': poeTreeLicenseText,
      'url': 'https://creativecommons.org/licenses/by-sa/4.0/',
    };

    // Single source of truth with the client default release tag; bump
    // corpusDataVersion in lib/resources/corpus_manifest.dart to cut a
    // new corpus release.
    const versionObj = corpusDataVersion;

    // Optional top-level shared embedding model (emb-*.bin.gz).
    File? embeddingModelFile;
    for (final f in allFiles) {
      final name = path.basename(f.path);
      if (name == defaultEmbeddingModelId) {
        embeddingModelFile = f;
        break;
      }
      if (embeddingModelFile == null &&
          name.startsWith('emb-') &&
          name.endsWith('.bin.gz')) {
        embeddingModelFile = f;
      }
    }
    if (embeddingModelFile != null) {
      final modelBytes = await embeddingModelFile.readAsBytes();
      final modelHeader = _readMne1Header(modelBytes);
      if (modelHeader != null) {
        manifest['embedding_model'] = {
          'id': path.basename(embeddingModelFile.path),
          'file': path.basename(embeddingModelFile.path),
          'size': modelBytes.length,
          'sha256': sha256.convert(modelBytes).toString(),
          'dims': modelHeader.dims,
          'version': '1.0',
          'license': 'MIT',
        };
      }
    }

    for (final lang in languages) {
      final primaryFile = fullPackByLang[lang] ?? catalogPackByLang[lang]!;
      final filename = path.basename(primaryFile.path);

      final bytes = await primaryFile.readAsBytes();
      final size = bytes.length;
      final sha256Hash = sha256.convert(bytes).toString();

      // Uncompressed size & license, preferring sibling raw .db when present
      // and falling back to sibling .catalog.db for catalog-primary releases.
      final siblingRaw = File(path.withoutExtension(primaryFile.path));
      final fullRaw = File(path.join(dbDir.path, '$lang.db'));
      final catalogRaw = File(path.join(dbDir.path, '$lang.catalog.db'));
      final licenseSource = fullRaw.existsSync()
          ? fullRaw
          : (catalogRaw.existsSync() ? catalogRaw : siblingRaw);
      final uncompressedSize = siblingRaw.existsSync()
          ? siblingRaw.lengthSync()
          : size;
      final corpusLicense = readCorpusLicense(licenseSource);
      final licenseObj =
          corpusLicense != null && corpusLicense.contains('Wikisource')
          ? combinedWikisourceLicenseObj(lang)
          : poeTreeLicenseObj;

      final modules = await _buildModulesManifestEntry(
        dbDir,
        allFiles,
        lang,
        modelId: embeddingModelFile == null
            ? defaultEmbeddingModelId
            : path.basename(embeddingModelFile.path),
      );

      final entry = <String, dynamic>{
        'file': filename,
        'name': _languageNames[lang] ?? lang,
        'size': size,
        'sha256': sha256Hash,
        'uncompressed_size': uncompressedSize,
        'version': versionObj,
        'schema_version': corpusSchemaVersion,
        'license': licenseObj,
      };
      if (modules != null) {
        entry['modules'] = modules;
      }
      manifest[lang] = entry;
    }

    final manifestFile = File(path.join(dbDir.path, 'manifest.json'));
    const encoder = JsonEncoder.withIndent('  ');
    await manifestFile.writeAsString(encoder.convert(manifest));

    print('     ✓ Manifest generated with ${manifest.length} entries');
  }

  File? _preferZstOrGz(Directory dbDir, String stem) {
    final zst = File(path.join(dbDir.path, '$stem.zst'));
    if (zst.existsSync()) return zst;
    final gz = File(path.join(dbDir.path, '$stem.gz'));
    if (gz.existsSync()) return gz;
    return null;
  }

  Future<Map<String, dynamic>?> _buildModulesManifestEntry(
    Directory dbDir,
    List<File> allFiles,
    String lang, {
    required String modelId,
  }) async {
    final catalogArchive = _preferZstOrGz(dbDir, '$lang.catalog.db');
    final ftsArchive = _preferZstOrGz(dbDir, '$lang.fts.db');
    final vecGz = File(path.join(dbDir.path, '$lang.vec.bin.gz'));
    final shardPrefix = '$lang.shard.';
    final shardById = <String, File>{};
    for (final f in allFiles) {
      final name = path.basename(f.path);
      if (!name.startsWith(shardPrefix)) continue;
      if (name.endsWith('.db.zst')) {
        final shardId = name.substring(
          shardPrefix.length,
          name.length - '.db.zst'.length,
        );
        shardById[shardId] = f;
      } else if (name.endsWith('.db.gz')) {
        final shardId = name.substring(
          shardPrefix.length,
          name.length - '.db.gz'.length,
        );
        shardById.putIfAbsent(shardId, () => f);
      }
    }
    final sortedShardIds = shardById.keys.toList()..sort();

    if (catalogArchive == null &&
        ftsArchive == null &&
        !vecGz.existsSync() &&
        sortedShardIds.isEmpty) {
      return null;
    }

    final modules = <String, dynamic>{};

    if (catalogArchive != null) {
      final bytes = await catalogArchive.readAsBytes();
      modules['catalog'] = {
        'file': path.basename(catalogArchive.path),
        'size': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      };
    }

    if (sortedShardIds.isNotEmpty) {
      final shards = <String, dynamic>{};
      final catalogRaw = File(path.join(dbDir.path, '$lang.catalog.db'));
      final authorIdsByShard = <String, List<int>>{};
      final poemCountsByShard = <String, int>{};
      if (catalogRaw.existsSync()) {
        final probe = sqlite3.open(catalogRaw.path, mode: OpenMode.readOnly);
        try {
          for (final r in probe.select(
            'SELECT shard_id, COUNT(*) AS cnt FROM poems '
            'WHERE shard_id IS NOT NULL GROUP BY shard_id',
          )) {
            poemCountsByShard[r['shard_id'] as String] = r['cnt'] as int;
          }
          for (final r in probe.select(
            'SELECT DISTINCT p.shard_id, pa.author_id '
            'FROM poems p JOIN poem_authors pa ON pa.poem_id = p.id '
            'WHERE p.shard_id IS NOT NULL ORDER BY pa.author_id',
          )) {
            final shardId = r['shard_id'] as String;
            authorIdsByShard
                .putIfAbsent(shardId, () => <int>[])
                .add(r['author_id'] as int);
          }
        } finally {
          probe.close();
        }
      }

      for (final shardId in sortedShardIds) {
        final sf = shardById[shardId]!;
        final name = path.basename(sf.path);
        final bytes = await sf.readAsBytes();
        shards[shardId] = {
          'file': name,
          'size': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
          if (poemCountsByShard[shardId] != null)
            'poem_count': poemCountsByShard[shardId],
          if (authorIdsByShard[shardId] != null)
            'author_ids': authorIdsByShard[shardId],
        };
      }
      modules['shards'] = shards;
    }

    if (ftsArchive != null) {
      final bytes = await ftsArchive.readAsBytes();
      modules['fts'] = {
        'file': path.basename(ftsArchive.path),
        'size': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      };
    }

    if (vecGz.existsSync()) {
      final bytes = await vecGz.readAsBytes();
      final header = _readMnv1Header(bytes);
      if (header != null) {
        modules['vectors'] = {
          'file': path.basename(vecGz.path),
          'size': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
          'model_id': modelId,
          'dims': header.dims,
          'count': header.count,
          'has_int8_rescore': header.hasInt8Rescore,
        };
      }
    }

    return modules.isEmpty ? null : modules;
  }

  ({int dims})? _readMne1Header(Uint8List gzBytes) {
    try {
      final raw = GZipCodec().decode(gzBytes);
      if (raw.length < 24) return null;
      final header = Uint8List.fromList(raw.sublist(0, 24));
      if (ascii.decode(header.sublist(0, 4)) != 'MNE1') return null;
      final view = ByteData.sublistView(header);
      return (dims: view.getUint32(12, Endian.little));
    } catch (_) {
      return null;
    }
  }

  ({int count, int dims, bool hasInt8Rescore})? _readMnv1Header(
    Uint8List gzBytes,
  ) {
    try {
      final raw = GZipCodec().decode(gzBytes);
      if (raw.length < 32) return null;
      final header = Uint8List.fromList(raw.sublist(0, 32));
      if (ascii.decode(header.sublist(0, 4)) != 'MNV1') return null;
      final view = ByteData.sublistView(header);
      final count = view.getUint32(8, Endian.little);
      final dims = view.getUint32(12, Endian.little);
      final flags = view.getUint32(16, Endian.little);
      return (count: count, dims: dims, hasInt8Rescore: (flags & 1) != 0);
    } catch (_) {
      return null;
    }
  }

  /// Drop FTS triggers to speed up insertion
  Future<void> _dropFtsTriggers(AppDatabase db) async {
    print('  ⚡ Disabling FTS triggers for bulk insert...');
    await db.customStatement('DROP TRIGGER IF EXISTS poems_ai');
    await db.customStatement('DROP TRIGGER IF EXISTS poems_ad');
    await db.customStatement('DROP TRIGGER IF EXISTS poems_au');
  }
}

Object? _readStanzaId(Map<String, dynamic> line) {
  final raw = line['stanza_id'] ?? line['id_stanza'];
  if (raw == null || raw == false) return null;
  return raw;
}

const _anonymousAuthorNames = {
  'anonymous',
  '[anonymous]',
  'unknown',
  'unknown author',
  'various',
  'various authors',
  'неизвестный автор',
  'неизвестен',
  'народная',
  'без автора',
};

final _leadingYearPattern = RegExp(r'^\s*(\d{3,4})\b');

int? _parseAuthorYear(Object? raw) {
  if (raw is int) return raw;
  if (raw is String) {
    final match = _leadingYearPattern.firstMatch(raw);
    if (match != null) return int.tryParse(match.group(1)!);
  }
  return null;
}

({int? minBorn, int? maxDied}) _extractAuthorLifespan(Object? authorData) {
  final List<Object?> items;
  if (authorData is List) {
    items = authorData;
  } else if (authorData is Map<String, dynamic>) {
    items = [authorData];
  } else {
    return (minBorn: null, maxDied: null);
  }

  final borns = <int>[];
  final dieds = <int>[];
  var nonAnonCount = 0;

  for (final item in items) {
    if (item is! Map<String, dynamic>) continue;
    final rawName = (item['name'] as String?) ?? '';
    final normName = rawName.trim().toLowerCase().replaceAll('ё', 'е');
    if (normName.isEmpty || _anonymousAuthorNames.contains(normName)) continue;
    nonAnonCount++;
    var born = _parseAuthorYear(item['born']);
    var died = _parseAuthorYear(item['died']);
    if (born != null && died != null && born > died) {
      born = null;
      died = null;
    }
    if (born != null) borns.add(born);
    if (died != null) dieds.add(died);
  }

  if (nonAnonCount == 0) return (minBorn: null, maxDied: null);
  final minBorn = borns.length == nonAnonCount ? borns.reduce(math.min) : null;
  final maxDied = dieds.length == nonAnonCount ? dieds.reduce(math.max) : null;
  return (minBorn: minBorn, maxDied: maxDied);
}

bool _isPlausiblePoemYear(int year, {int? minBorn, int? maxDied}) {
  if (maxDied != null && year > maxDied) return false;
  if (minBorn != null && year < minBorn + 5) return false;
  return true;
}

bool _isPlausiblePoemYearRange(
  List<int> years, {
  int? minBorn,
  int? maxDied,
}) {
  final lo = years.reduce(math.min);
  final hi = years.reduce(math.max);
  if (maxDied != null && lo > maxDied) return false;
  if (minBorn != null && hi < minBorn + 5) return false;
  return true;
}

/// Extract and map PoeTree JSON to Map structure for JSON insert.
///
/// Identity uses the upstream poem id when present and falls back to a
/// SHA-256 of the title and UTF-8 body, so keys stay stable across corpus
/// rebuilds while distinct id-less variants keep distinct keys.
Map<String, dynamic>? extractPoemData(
  Map<String, dynamic> data,
  String langCode, [
  List<String>? altTitles,
]) {
  try {
    final rawTitle = data['title'] as String?;
    if (rawTitle == null || rawTitle.isEmpty) return null;
    final title = normalizePoemTypography(rawTitle, langCode: langCode);
    if (title.isEmpty) return null;

    final authorData = data['author'];
    final List<String> authors;
    if (authorData is List) {
      authors = authorData
          .cast<Map<String, dynamic>>()
          .map((a) => a['name'] as String?)
          .where((n) => n != null && n.isNotEmpty)
          .cast<String>()
          .toList();
      if (authors.isEmpty) return null;
    } else if (authorData is Map<String, dynamic>) {
      final authorName = authorData['name'] as String? ?? '';
      if (authorName.isEmpty) return null;
      authors = [authorName];
    } else {
      return null;
    }

    final mergedAltTitles = <String>[];
    final seenAltTitles = <String>{};
    void addAltTitle(Object? raw) {
      if (raw is! String) return;
      final normalized = normalizePoemTypography(
        raw.trim(),
        langCode: langCode,
      );
      if (normalized.isNotEmpty && seenAltTitles.add(normalized)) {
        mergedAltTitles.add(normalized);
      }
    }

    final inlineAltTitles = data['alt_titles'];
    if (inlineAltTitles is List) {
      inlineAltTitles.forEach(addAltTitle);
    }
    if (altTitles != null) {
      altTitles.forEach(addAltTitle);
    }
    final altTitlesJson = mergedAltTitles.isNotEmpty
        ? json.encode(mergedAltTitles)
        : null;

    final bodyData = data['body'] as List<dynamic>?;
    if (bodyData == null || bodyData.isEmpty) return null;

    // Preserve every original line and insert blank lines between consecutive
    // PoeTree stanzas (`stanza_id` in Zenodo JSON archives, with `id_stanza`
    // fallback for REST API payloads) so stanza boundaries survive into
    // display and memorization chunking.
    final lines = <String>[];
    Object? previousStanzaId;
    var hasPreviousStanzaId = false;
    for (final line in bodyData) {
      if (line is! Map<String, dynamic>) continue;
      final rawText = line['text'] as String?;
      if (rawText == null) continue;
      final text = normalizePoemTypography(rawText, langCode: langCode);
      final stanzaId = _readStanzaId(line);
      if (hasPreviousStanzaId &&
          stanzaId != null &&
          stanzaId != previousStanzaId &&
          lines.isNotEmpty &&
          lines.last.trim().isNotEmpty &&
          text.trim().isNotEmpty) {
        lines.add('');
      }
      lines.add(text);
      if (stanzaId != null) {
        previousStanzaId = stanzaId;
        hasPreviousStanzaId = true;
      }
    }
    if (lines.isEmpty) return null;

    final body = lines.join('\n');
    final cleaned = cleanPoemTitleAndFirstLine(rawTitle: title, body: body);

    final lifespan = _extractAuthorLifespan(authorData);
    String? year;
    final yearCreated = data['year_created'];
    if (yearCreated is int) {
      if (_isPlausiblePoemYear(
        yearCreated,
        minBorn: lifespan.minBorn,
        maxDied: lifespan.maxDied,
      )) {
        year = yearCreated.toString();
      }
    } else if (yearCreated is List && yearCreated.isNotEmpty) {
      final intYears = yearCreated.whereType<int>().toList();
      if (intYears.isEmpty ||
          _isPlausiblePoemYearRange(
            intYears,
            minBorn: lifespan.minBorn,
            maxDied: lifespan.maxDied,
          )) {
        year = json.encode(yearCreated);
      }
    } else if (yearCreated == null) {
      final source = data['source'] as Map<String, dynamic>?;
      final yearPub = source?['year_published'];
      if (yearPub is int &&
          _isPlausiblePoemYear(
            yearPub,
            minBorn: lifespan.minBorn,
            maxDied: lifespan.maxDied,
          )) {
        year = yearPub.toString();
      }
    }

    final contentHash = sha256.convert(utf8.encode(body)).toString();
    final sourceId = data['id']?.toString();
    // Id-less records fall back to a title+body hash so distinct variants
    // keep distinct keys; byte-identical duplicates still share a key and
    // are dropped as duplicates before insert instead of failing the build.
    final identity = sourceId == null || sourceId.isEmpty
        ? sha256.convert(utf8.encode('${cleaned.title}\n$body')).toString()
        : sourceId;

    final sourceCorpus = (data['source_corpus'] as String?)?.trim();
    final keyPrefix = sourceCorpus != null && sourceCorpus.isNotEmpty
        ? sourceCorpus
        : 'poetree';
    final rawDbId = data['id_'];
    final poetreeId = rawDbId is int && rawDbId > 0 ? rawDbId : null;

    return {
      'title': cleaned.title,
      'raw_authors': authors,
      'body': body,
      'year': year,
      'alt_titles': altTitlesJson,
      'poemKey': '$keyPrefix:$langCode:$identity',
      'language': langCode,
      'contentHash': contentHash,
      'first_line': cleaned.firstLine,
      'poetree_id': ?poetreeId,
      'line_count': countPoemLength(body),
    };
  } catch (_) {
    // Skip malformed poems
    return null;
  }
}

/// Fetches the mapping from PoeTree JSON string `id` to numeric database `id_`
/// for [langCode] via `poetree.org` so the Reader can link directly to
/// `https://poetree.org/browser/poem?corpus=<lang>&id=<id_>`.
///
/// Returns an empty map on any network/HTTP error so offline builds keep going.
Future<Map<String, int>> fetchPoeTreePoemIds(
  String langCode, {
  http.Client? client,
  int batchSize = 8,
}) async {
  final ownsClient = client == null;
  final httpClient = client ?? http.Client();
  final result = <String, int>{};
  try {
    final sourcesUri = Uri.https('poetree.org', '/api/sources', {
      'corpus': langCode,
    });
    final sourcesResp = await httpClient
        .get(sourcesUri)
        .timeout(const Duration(seconds: 20));
    if (sourcesResp.statusCode != 200) return const <String, int>{};
    final sourcesJson = json.decode(sourcesResp.body);
    if (sourcesJson is! List) return const <String, int>{};
    final sourceIds = <int>[
      for (final item in sourcesJson)
        if (item is Map && item['id_'] is int) item['id_'] as int,
    ];
    for (var i = 0; i < sourceIds.length; i += batchSize) {
      final batch = sourceIds.skip(i).take(batchSize).toList();
      await Future.wait([
        for (final sourceId in batch)
          () async {
            final uri = Uri.https('poetree.org', '/api/poems', {
              'corpus': langCode,
              'id_source': '$sourceId',
            });
            final resp = await httpClient
                .get(uri)
                .timeout(const Duration(seconds: 20));
            if (resp.statusCode != 200) return;
            final decoded = json.decode(resp.body);
            if (decoded is! List) return;
            for (final poem in decoded) {
              if (poem is! Map) continue;
              final stringId = poem['id']?.toString();
              final numericId = poem['id_'];
              if (stringId != null &&
                  stringId.isNotEmpty &&
                  numericId is int &&
                  numericId > 0) {
                result[stringId] = numericId;
              }
            }
          }(),
      ]);
    }
    if (result.isNotEmpty) {
      print(
        '     ℹ️  Resolved ${result.length} PoeTree numeric poem IDs '
        'for $langCode',
      );
    }
    return result;
  } catch (_) {
    return const <String, int>{};
  } finally {
    if (ownsClient) httpClient.close();
  }
}

/// Generate bounded recitation passages for every poem in [db].
///
/// Each passage stores the normalized keys of one token window so live
/// transcription prefixes can be matched with FTS5 before detailed
/// alignment. Windows advance by [passageStrideTokens], guaranteeing any
/// recitation start position is covered by at least one passage.
Future<int> buildPassages(AppDatabase db) async {
  final rows = await db
      .customSelect(
        'SELECT id, body FROM poems ORDER BY id',
        readsFrom: {db.poems},
      )
      .get();

  final plainRows = [
    for (final row in rows) (row.read<int>('id'), row.read<String>('body')),
  ];
  if (plainRows.isEmpty) return 0;

  const poemsPerChunk = 1000;
  final chunks = <List<(int, String)>>[];
  for (var i = 0; i < plainRows.length; i += poemsPerChunk) {
    final end = math.min(i + poemsPerChunk, plainRows.length);
    chunks.add(plainRows.sublist(i, end));
  }

  final maxWorkers = math.max(1, Platform.numberOfProcessors);
  var count = 0;
  var batch = <Map<String, dynamic>>[];
  for (var i = 0; i < chunks.length; i += maxWorkers) {
    final end = math.min(i + maxWorkers, chunks.length);
    final chunkResults = await Future.wait([
      for (final chunk in chunks.sublist(i, end))
        Isolate.run(() => _buildPassageChunk(chunk)),
    ]);
    for (final passages in chunkResults) {
      for (final item in passages) {
        batch.add(item);
        if (batch.length >= _dbInsertBatchSize) {
          await db.batchInsertPassages(batch);
          count += batch.length;
          batch = <Map<String, dynamic>>[];
        }
      }
    }
  }
  if (batch.isNotEmpty) {
    await db.batchInsertPassages(batch);
    count += batch.length;
  }
  return count;
}

List<Map<String, dynamic>> _buildPassageChunk(List<(int, String)> rows) {
  final out = <Map<String, dynamic>>[];
  for (final (poemId, body) in rows) {
    for (final passage in buildPassagesForPoem(poemKey: '', body: body)) {
      out.add({
        'poem_id': poemId,
        'start_token': passage.startToken,
        'end_token': passage.endToken,
        'search_text': passage.searchText,
      });
    }
  }
  return out;
}

class DuplicateHarvestResult {
  DuplicateHarvestResult(this.altTitles, this.duplicatePaths);

  final Map<String, List<String>> altTitles;
  final Set<String> duplicatePaths;
}

/// Harvest alternative titles from duplicate poems
Future<DuplicateHarvestResult> harvestDuplicates(List<File> files) async {
  final filePaths = files.map((f) => f.path).toList();
  final cpuCount = Platform.numberOfProcessors;
  // Use fewer isolates for small batches to avoid overhead
  final isolateCount = (filePaths.length / _filesPerHarvestIsolate)
      .ceil()
      .clamp(1, cpuCount);

  if (filePaths.isEmpty) {
    return DuplicateHarvestResult({}, {});
  }

  print('     ℹ️  Spawning $isolateCount isolates for harvesting...');

  final chunkSize = (filePaths.length / isolateCount).ceil();
  final futures = <Future<DuplicateHarvestResult>>[];

  for (var i = 0; i < isolateCount; i++) {
    final start = i * chunkSize;
    if (start >= filePaths.length) break;
    final end = (start + chunkSize < filePaths.length)
        ? start + chunkSize
        : filePaths.length;

    final chunk = filePaths.sublist(start, end);

    futures.add(Isolate.run(() => harvestChunk(chunk)));
  }

  final results = await Future.wait(futures);

  // Merge results
  final mergedAltTitles = <String, List<String>>{};
  final mergedDuplicatePaths = <String>{};

  for (final result in results) {
    mergedDuplicatePaths.addAll(result.duplicatePaths);

    result.altTitles.forEach((key, values) {
      if (!mergedAltTitles.containsKey(key)) {
        mergedAltTitles[key] = [];
      }
      mergedAltTitles[key]!.addAll(values);
    });
  }

  return DuplicateHarvestResult(mergedAltTitles, mergedDuplicatePaths);
}

/// Isolate entry point for processing a chunk of files
Future<DuplicateHarvestResult> harvestChunk(List<String> filePaths) async {
  final altTitles = <String, List<String>>{};
  final duplicatePaths = <String>{};

  for (final filePath in filePaths) {
    try {
      final file = File(filePath);
      final content = await file.readAsString();
      final data = json.decode(content) as Map<String, dynamic>;

      final duplicateOf = data['duplicate'];
      final title = data['title'] as String?;

      if (duplicateOf != null && duplicateOf != false) {
        duplicatePaths.add(filePath);
        if (title != null) {
          final dupId = duplicateOf.toString();
          if (!altTitles.containsKey(dupId)) {
            altTitles[dupId] = [];
          }
          altTitles[dupId]!.add(title);
        }
      }
    } catch (_) {
      // Ignore errors
    }
  }

  return DuplicateHarvestResult(altTitles, duplicatePaths);
}

/// Process a batch of files in an isolate
Future<List<Map<String, dynamic>>> processBatch(
  List<String> filePaths,
  String langCode,
  Map<String, List<String>> altTitlesMap,
) async {
  final currentBatch = <Map<String, dynamic>>[];

  for (final filePath in filePaths) {
    try {
      final file = File(filePath);
      final content = await file.readAsString();
      final data = json.decode(content) as Map<String, dynamic>;

      // Note: We already filtered known duplicates, but we keep this check
      // just in case data inconsistencies or if we want to be safe.
      if (data['duplicate'] != null && data['duplicate'] != false) {
        continue;
      }

      // Get alternative titles if any
      final id = data['id'].toString();
      final altTitles = altTitlesMap[id];

      final poem = extractPoemData(data, langCode, altTitles);
      if (poem != null) {
        currentBatch.add(poem);
      }
    } catch (e) {
      continue;
    }
  }
  return currentBatch;
}

Future<List<Map<String, dynamic>>> runBatchInIsolate(
  List<String> filePaths,
  String langCode,
  Map<String, List<String>> altTitlesMap,
) {
  return Isolate.run(() => processBatch(filePaths, langCode, altTitlesMap));
}

Future<void> _defaultZipExtractor(String zipPath, String outputDir) async {
  Directory(outputDir).createSync(recursive: true);
  try {
    final result = await Process.run('unzip', [
      '-qq',
      '-o',
      zipPath,
      '-d',
      outputDir,
    ]);
    if (result.exitCode == 0) return;
  } on ProcessException {
    // Fall back to pure-Dart extraction when `unzip` is unavailable.
  }
  await extractFileToDisk(zipPath, outputDir);
}

/// Compress a single file to `.zst` using multi-threaded `zstd` when available,
/// falling back to pure-Dart [ZstdEncoder].
///
/// The client decodes Zstandard with pure-Dart `ZstdDecoder` (package:archive)
/// on every platform (native mobile, desktop, and web).
Future<void> compressFile(String filePath) async {
  final output = File('$filePath.zst');
  try {
    final result = await Process.run('zstd', [
      '-k',
      '-f',
      '-15',
      '-T0',
      '-q',
      filePath,
    ]);
    if (result.exitCode == 0 && output.existsSync()) return;
  } on ProcessException {
    // Fall back to pure-Dart Zstd when `zstd` is unavailable.
  }
  final input = File(filePath);
  final bytes = await input.readAsBytes();
  final compressed = ZstdEncoder(level: 9).encodeBytes(bytes);
  await output.writeAsBytes(compressed);
}
