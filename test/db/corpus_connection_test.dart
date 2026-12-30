import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/connection/flutter_connection.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/resources/resource_types.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory docsDir;
  late Directory supportDir;

  setUp(() {
    docsDir = Directory.systemTemp.createTempSync('mneme-conn-docs');
    supportDir = Directory.systemTemp.createTempSync('mneme-conn-support');
  });

  tearDown(() {
    docsDir.deleteSync(recursive: true);
    supportDir.deleteSync(recursive: true);
  });

  Future<void> insertPoem(File file, String title) async {
    final db = AppDatabase(NativeDatabase(file));
    await db
        .into(db.poems)
        .insert(
          PoemsCompanion.insert(
            title: title,
            authorNames: 'Test Author',
            body: 'Test body',
            poemKey: 'key-$title',
            language: 'en',
            contentHash: 'a' * 64,
          ),
        );
    await db.close();
  }

  Future<List<String>> readTitles(String name) async {
    final db = AppDatabase(
      openCorpusConnection(
        name: name,
        supportDir: supportDir,
        documentsDir: docsDir,
      ),
    );
    addTearDown(db.close);
    final rows = await (db.select(
      db.poems,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
    return [for (final row in rows) row.title];
  }

  test('opens the prepared db file instead of a fresh database', () async {
    await insertPoem(File(p.join(docsDir.path, 'en.db')), 'Prepared poem');

    expect(await readTitles('en'), ['Prepared poem']);
  });

  test('decompressed pack takes precedence over the previous db', () async {
    final source = File(p.join(supportDir.path, 'source.db'));
    await insertPoem(source, 'Pack poem');
    final packDir = Directory(p.join(supportDir.path, 'corpora'))..createSync();
    await File(
      p.join(packDir.path, 'ru.db.gz'),
    ).writeAsBytes(GZipCodec().encode(await source.readAsBytes()));

    await insertPoem(File(p.join(docsDir.path, 'ru.db')), 'Stale poem');

    final titles = await readTitles('ru');
    expect(titles, contains('Pack poem'));
    expect(titles, isNot(contains('Stale poem')));
  });

  test('stale schema files are replaced by the installed pack', () async {
    final stale = File(p.join(docsDir.path, 'ru.db'));
    sqlite3.open(stale.path)
      ..execute('PRAGMA user_version = 1;')
      ..close();

    final source = File(p.join(supportDir.path, 'source.db'));
    await insertPoem(source, 'Pack poem');
    final packDir = Directory(p.join(supportDir.path, 'corpora'))..createSync();
    await File(
      p.join(packDir.path, 'ru.db.gz'),
    ).writeAsBytes(GZipCodec().encode(await source.readAsBytes()));

    expect(await readTitles('ru'), ['Pack poem']);
  });

  test('reopening with the same pack skips decompression', () async {
    final source = File(p.join(supportDir.path, 'source.db'));
    await insertPoem(source, 'Pack poem');
    final packDir = Directory(p.join(supportDir.path, 'corpora'))..createSync();
    await File(
      p.join(packDir.path, 'ru.db.gz'),
    ).writeAsBytes(GZipCodec().encode(await source.readAsBytes()));
    await insertPoem(File(p.join(docsDir.path, 'ru.db')), 'Stale poem');

    expect(await readTitles('ru'), ['Pack poem']);
    final dbFile = File(p.join(docsDir.path, 'ru.db'));
    final firstWrite = dbFile.lastModifiedSync();
    expect(File('${dbFile.path}.pack').existsSync(), isTrue);

    expect(await readTitles('ru'), ['Pack poem']);
    expect(dbFile.lastModifiedSync(), firstWrite);
  });

  test('current schema files are kept as is', () async {
    final file = File(p.join(docsDir.path, 'en.db'));
    await insertPoem(file, 'Kept poem');

    await invalidateStaleCorpusSchema(file);

    expect(file.existsSync(), isTrue);
    expect(await readTitles('en'), ['Kept poem']);
  });

  test('future schema files are left for drift to report', () async {
    final file = File(p.join(docsDir.path, 'en.db'));
    sqlite3.open(file.path)
      ..execute('PRAGMA user_version = 99;')
      ..close();

    await invalidateStaleCorpusSchema(file);

    expect(file.existsSync(), isTrue);
  });

  test('v1 databases are rebuilt on open', () async {
    final file = File(p.join(docsDir.path, 'en.db'));
    sqlite3.open(file.path)
      ..execute('CREATE TABLE poems (id INTEGER PRIMARY KEY, title TEXT);')
      ..execute('PRAGMA user_version = 1;')
      ..close();

    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    expect(await db.select(db.poems).get(), isEmpty);

    await db
        .into(db.poems)
        .insert(
          PoemsCompanion.insert(
            title: 'Fresh poem',
            authorNames: 'Test Author',
            body: 'Test body',
            poemKey: 'fresh',
            language: 'en',
            contentHash: 'b' * 64,
          ),
        );
    expect(
      (await db.select(db.poems).get()).single.title,
      'Fresh poem',
    );
  });

  test('new catalog pack keeps unchanged downloaded bodies', () async {
    Future<void> insert(
      File file, {
      required String key,
      required String body,
      required bool downloaded,
      String hash = 'c',
    }) async {
      final db = AppDatabase(NativeDatabase(file));
      await db
          .into(db.poems)
          .insert(
            PoemsCompanion.insert(
              title: key,
              authorNames: 'Test Author',
              body: body,
              poemKey: key,
              language: 'en',
              contentHash: hash * 64,
              bodyDownloaded: Value(downloaded),
            ),
          );
      await db.close();
    }

    final previous = File(p.join(docsDir.path, 'en.db'));
    await insert(previous, key: 'same', body: 'Kept body', downloaded: true);
    await insert(
      previous,
      key: 'edited',
      body: 'Old body',
      downloaded: true,
    );

    final source = File(p.join(supportDir.path, 'source.db'));
    await insert(source, key: 'same', body: '', downloaded: false);
    await insert(
      source,
      key: 'edited',
      body: '',
      downloaded: false,
      hash: 'd',
    );
    final packDir = Directory(p.join(supportDir.path, 'corpora'))..createSync();
    await File(
      p.join(packDir.path, 'en.catalog.db.gz'),
    ).writeAsBytes(GZipCodec().encode(await source.readAsBytes()));

    final db = AppDatabase(
      openCorpusConnection(
        name: 'en',
        supportDir: supportDir,
        documentsDir: docsDir,
      ),
    );
    addTearDown(db.close);
    final rows = {
      for (final row in await db.select(db.poems).get()) row.poemKey: row,
    };
    expect(rows['same']!.body, 'Kept body');
    expect(rows['same']!.bodyDownloaded, isTrue);
    expect(rows['edited']!.body, isEmpty);
    expect(rows['edited']!.bodyDownloaded, isFalse);
  });

  test(
    'unpacks .catalog.db.zst packs and preserves unchanged bodies',
    () async {
      Future<void> insert(
        File file, {
        required String key,
        required String body,
        required bool downloaded,
        String hash = 'e',
      }) async {
        final db = AppDatabase(NativeDatabase(file));
        await db
            .into(db.poems)
            .insert(
              PoemsCompanion.insert(
                title: key,
                authorNames: 'Test Author',
                body: body,
                poemKey: key,
                language: 'en',
                contentHash: hash * 64,
                bodyDownloaded: Value(downloaded),
              ),
            );
        await db.close();
      }

      final previous = File(p.join(docsDir.path, 'en.db'));
      await insert(previous, key: 'kept', body: 'Zstd body', downloaded: true);

      final source = File(p.join(supportDir.path, 'source_zst.db'));
      await insert(source, key: 'kept', body: '', downloaded: false);
      final packDir = Directory(p.join(supportDir.path, 'corpora'))
        ..createSync();
      await File(
        p.join(packDir.path, 'en.catalog.db.zst'),
      ).writeAsBytes(ZstdEncoder().encodeBytes(await source.readAsBytes()));

      final db = AppDatabase(
        openCorpusConnection(
          name: 'en',
          supportDir: supportDir,
          documentsDir: docsDir,
        ),
      );
      addTearDown(db.close);
      final poem = (await db.select(db.poems).get()).single;
      expect(poem.body, 'Zstd body');
      expect(poem.bodyDownloaded, isTrue);
    },
  );

  group('bundled asset fallback', () {
    late Uint8List assetBytes;

    setUp(() async {
      final source = File(p.join(supportDir.path, 'source.db'));
      await insertPoem(source, 'Asset poem');
      assetBytes = await source.readAsBytes();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => docsDir.path,
          );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', null);
    });

    Future<List<String>> readTitlesWithoutDir(String name) async {
      final db = AppDatabase(
        openCorpusConnection(name: name, supportDir: supportDir),
      );
      addTearDown(db.close);
      final rows = await (db.select(
        db.poems,
      )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
      return [for (final row in rows) row.title];
    }

    test('copies the bundled asset when nothing is installed', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(
            'flutter/assets',
            (message) async => ByteData.view(assetBytes.buffer),
          );
      expect(await readTitlesWithoutDir('en'), ['Asset poem']);
    });

    test('missing assets open an empty database', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) async => null);
      expect(await readTitlesWithoutDir('en'), isEmpty);
    });
  });

  group('extraction progress and cancellation', () {
    test(
      'findPendingCorpusPackId and findPendingFtsPackId detect pending packs',
      () async {
        expect(
          await findPendingCorpusPackId(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
            demoMode: true,
          ),
          isNull,
        );
        expect(
          await findPendingCorpusPackId(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
          ),
          isNull,
        );
        expect(
          await findPendingFtsPackId(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
            demoMode: true,
          ),
          isNull,
        );
        expect(
          await findPendingFtsPackId(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
          ),
          isNull,
        );

        final source = File(p.join(supportDir.path, 'src.db'));
        await insertPoem(source, 'Pending poem');
        final packDir = Directory(p.join(supportDir.path, 'corpora'))
          ..createSync();
        File(
          p.join(packDir.path, 'ru.catalog.db.zst'),
        ).writeAsBytesSync(ZstdEncoder().encodeBytes(source.readAsBytesSync()));
        File(
          p.join(packDir.path, 'ru.fts.db.gz'),
        ).writeAsBytesSync(GZipCodec().encode(source.readAsBytesSync()));

        expect(
          await findPendingCorpusPackId(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
          ),
          'ru.catalog.db.zst',
        );
        expect(
          await findPendingFtsPackId(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
          ),
          'ru.fts.db.gz',
        );
      },
    );

    test(
      'prepareCorpusDatabase reports extracting/preparing and handles demoMode',
      () async {
        await prepareCorpusDatabase(
          name: 'ru',
          supportDir: supportDir,
          documentsDir: docsDir,
          demoMode: true,
        );

        final source = File(p.join(supportDir.path, 'src_prog.db'));
        await insertPoem(source, 'Progress poem');
        final packDir = Directory(p.join(supportDir.path, 'corpora'))
          ..createSync();
        final pack = File(p.join(packDir.path, 'ru.catalog.db.zst'))
          ..writeAsBytesSync(
            ZstdEncoder().encodeBytes(source.readAsBytesSync()),
          );

        final events = <ExtractionProgress>[];
        await prepareCorpusDatabase(
          name: 'ru',
          supportDir: supportDir,
          documentsDir: docsDir,
          onProgress: events.add,
        );

        expect(pack.existsSync(), isFalse);
        expect(events.first.stage, ExtractionStage.extracting);
        expect(events.first.processedBytes, 0);
        expect(
          events.any(
            (e) =>
                e.stage == ExtractionStage.extracting &&
                e.totalBytes > 0 &&
                e.processedBytes == e.totalBytes,
          ),
          isTrue,
        );
        expect(events.last.stage, ExtractionStage.preparing);
        expect(await readTitles('ru'), ['Progress poem']);
      },
    );

    test(
      'cancellation deletes .tmp and stashes archive to .part for retry',
      () async {
        final source = File(p.join(supportDir.path, 'src_cancel.db'));
        await insertPoem(source, 'Cancel poem');
        final packDir = Directory(p.join(supportDir.path, 'corpora'))
          ..createSync();
        final pack = File(p.join(packDir.path, 'ru.catalog.db.gz'))
          ..writeAsBytesSync(GZipCodec().encode(source.readAsBytesSync()));
        final archiveBytes = pack.readAsBytesSync();
        File('${pack.path}.part').writeAsStringSync('stale');

        // Pre-canceled token fails before spawning worker.
        final preCanceled = InstallCancelToken()..cancel();
        await expectLater(
          () => prepareCorpusDatabase(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
            cancelToken: preCanceled,
          ),
          throwsA(isA<InstallCanceledException>()),
        );
        expect(File('${pack.path}.part').readAsBytesSync(), archiveBytes);
        expect(pack.existsSync(), isFalse);
        expect(File(p.join(docsDir.path, 'ru.db.tmp')).existsSync(), isFalse);

        // Restore archive and cancel cooperatively mid-extraction (random bytes
        // stay multi-chunk after gzip so the worker observes cancellation).
        File('${pack.path}.part').renameSync(pack.path);
        final rng = Random(42);
        final bigPlain = Uint8List(4 * 1024 * 1024);
        for (var i = 0; i < bigPlain.length; i++) {
          bigPlain[i] = rng.nextInt(256);
        }
        final bigPack = File(p.join(packDir.path, 'ru.fts.db.gz'))
          ..writeAsBytesSync(GZipCodec().encode(bigPlain));
        final token = InstallCancelToken();
        await expectLater(
          () => openFtsConnection(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
            cancelToken: token,
            onProgress: (p) {
              if (p.stage == ExtractionStage.extracting) {
                token.cancel();
              }
            },
          ),
          throwsA(isA<InstallCanceledException>()),
        );
        expect(File('${bigPack.path}.part').existsSync(), isTrue);
        expect(bigPack.existsSync(), isFalse);
        expect(
          File(p.join(docsDir.path, 'ru.fts.db.tmp')).existsSync(),
          isFalse,
        );

        // Cancel right after final extracting chunk (after worker sends done).
        final postWorkerToken = InstallCancelToken();
        await expectLater(
          () => prepareCorpusDatabase(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
            cancelToken: postWorkerToken,
            onProgress: (p) {
              if (p.stage == ExtractionStage.extracting &&
                  p.processedBytes > 0 &&
                  p.processedBytes == p.totalBytes) {
                postWorkerToken.cancel();
              }
            },
          ),
          throwsA(isA<InstallCanceledException>()),
        );
        expect(File('${pack.path}.part').existsSync(), isTrue);
        expect(File(p.join(docsDir.path, 'ru.db.tmp')).existsSync(), isFalse);

        // Restore archive and cancel during preparing stage.
        File('${pack.path}.part').renameSync(pack.path);
        final prepToken = InstallCancelToken();
        await expectLater(
          () => prepareCorpusDatabase(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
            cancelToken: prepToken,
            onProgress: (p) {
              if (p.stage == ExtractionStage.preparing) {
                prepToken.cancel();
              }
            },
          ),
          throwsA(isA<InstallCanceledException>()),
        );
        expect(File('${pack.path}.part').existsSync(), isTrue);
        expect(File(p.join(docsDir.path, 'ru.db.tmp')).existsSync(), isFalse);
      },
    );

    test(
      'corrupt archive deletes .tmp and propagates error from worker isolate',
      () async {
        final packDir = Directory(p.join(supportDir.path, 'corpora'))
          ..createSync();
        File(
          p.join(packDir.path, 'ru.catalog.db.zst'),
        ).writeAsBytesSync([0x28, 0xB5, 0x2F, 0xFD, 0xFF, 0xFF]);

        await expectLater(
          () => prepareCorpusDatabase(
            name: 'ru',
            supportDir: supportDir,
            documentsDir: docsDir,
          ),
          throwsA(isA<Object>()),
        );
        expect(File(p.join(docsDir.path, 'ru.db.tmp')).existsSync(), isFalse);
      },
    );

    test('openFtsConnection returns null in demoMode', () async {
      expect(
        await openFtsConnection(
          name: 'ru',
          supportDir: supportDir,
          documentsDir: docsDir,
          demoMode: true,
        ),
        isNull,
      );
    });
  });
}
