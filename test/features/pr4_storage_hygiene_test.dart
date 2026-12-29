import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/connection/flutter_connection.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/resource_installer_io.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> _seedCorpusDb(File file, String title) async {
  final db = AppDatabase(NativeDatabase(file));
  await db
      .into(db.poems)
      .insert(
        PoemsCompanion.insert(
          title: title,
          authorNames: 'Test Author',
          body: 'Test body',
          poemKey: 'en:$title',
          language: 'en',
          contentHash: 'a' * 64,
        ),
      );
  await db.close();
}

List<int> _buildFtsDbGzBytes() {
  final temp = Directory.systemTemp.createTempSync('mneme-fts-seed');
  try {
    final dbFile = File(p.join(temp.path, 'fts.db'));
    sqlite3.open(dbFile.path)
      ..execute('CREATE TABLE meta (k TEXT PRIMARY KEY, v TEXT);')
      ..execute("INSERT INTO meta (k, v) VALUES ('ok', '1');")
      ..close();
    return GZipCodec().encode(dbFile.readAsBytesSync());
  } finally {
    temp.deleteSync(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory docsDir;
  late Directory supportDir;
  late Directory modelDir;
  late Directory corpusDir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('mneme-pr4-');
    docsDir = Directory(p.join(tempDir.path, 'docs'))..createSync();
    supportDir = Directory(p.join(tempDir.path, 'support'))..createSync();
    modelDir = Directory(p.join(supportDir.path, 'models'))..createSync();
    corpusDir = Directory(p.join(supportDir.path, 'corpora'))..createSync();
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  group('ResourceInstaller .sha256 sidecars', () {
    test(
      'exists, isInstalled, uninstall, and fresh install honor .sha256 markers',
      () async {
        final payload = utf8.encode('verified archive payload');
        final expectedSha = sha256.convert(payload).toString();
        final staleSha = '0' * 64;

        final client = MockClient(
          (_) async => http.Response.bytes(payload, 200),
        );
        final installer = ResourceInstaller(
          client: client,
          destinationDir: corpusDir,
        );

        // Neither archive nor marker present.
        expect(installer.exists('en.db.gz'), isFalse);
        expect(await installer.isInstalled('en.db.gz', expectedSha), isFalse);

        // Marker-only state after archive deletion.
        final marker = File(p.join(corpusDir.path, 'en.db.gz.sha256'))
          ..writeAsStringSync(staleSha);
        expect(installer.exists('en.db.gz'), isTrue);
        expect(await installer.isInstalled('en.db.gz', staleSha), isTrue);
        expect(await installer.isInstalled('en.db.gz', expectedSha), isFalse);

        // Fresh install renames archive into place and drops stale .sha256.
        final installed = await installer.install(
          'en.db.gz',
          Uri.parse('https://example.com/en.db.gz'),
          expectedSha,
          expectedSize: payload.length,
        );
        expect(installed.existsSync(), isTrue);
        expect(marker.existsSync(), isFalse);
        expect(await installer.isInstalled('en.db.gz', expectedSha), isTrue);

        // Uninstall deletes both archive and sidecar marker.
        marker.writeAsStringSync(expectedSha);
        await installer.uninstall('en.db.gz');
        expect(installed.existsSync(), isFalse);
        expect(marker.existsSync(), isFalse);
        expect(installer.exists('en.db.gz'), isFalse);
      },
    );
  });

  group('Corpus and FTS archive cleanup after unpack', () {
    test(
      'openCorpusConnection deletes .db.gz after unpack and writes .sha256',
      () async {
        final seed = File(p.join(tempDir.path, 'seed.db'));
        await _seedCorpusDb(seed, 'Unpacked Poem');
        final gzBytes = GZipCodec().encode(await seed.readAsBytes());
        final expectedSha = sha256.convert(gzBytes).toString();
        final pack = File(p.join(corpusDir.path, 'en.db.gz'))
          ..writeAsBytesSync(gzBytes);

        final db = AppDatabase(
          openCorpusConnection(
            name: 'en',
            supportDir: supportDir,
            documentsDir: docsDir,
          ),
        );
        final rows = await db.select(db.poems).get();
        await db.close();

        expect(rows.single.title, 'Unpacked Poem');
        expect(pack.existsSync(), isFalse);
        final shaFile = File('${pack.path}.sha256');
        expect(shaFile.existsSync(), isTrue);
        expect(shaFile.readAsStringSync().trim(), expectedSha);
      },
    );

    test(
      'openCorpusConnection upgrade path hashes and deletes leftover .db.gz',
      () async {
        final seed = File(p.join(tempDir.path, 'seed2.db'));
        await _seedCorpusDb(seed, 'Existing Poem');
        final dbBytes = await seed.readAsBytes();
        final gzBytes = GZipCodec().encode(dbBytes);
        final expectedSha = sha256.convert(gzBytes).toString();

        final dbFile = File(p.join(docsDir.path, 'en.db'))
          ..writeAsBytesSync(dbBytes);
        final pack = File(p.join(corpusDir.path, 'en.db.gz'))
          ..writeAsBytesSync(gzBytes);
        final stat = pack.statSync();
        File('${dbFile.path}.pack').writeAsStringSync(
          'en.db.gz:${stat.modified.millisecondsSinceEpoch}:${stat.size}',
        );
        final firstWrite = dbFile.lastModifiedSync();

        final db = AppDatabase(
          openCorpusConnection(
            name: 'en',
            supportDir: supportDir,
            documentsDir: docsDir,
          ),
        );
        final rows = await db.select(db.poems).get();
        await db.close();

        expect(rows.single.title, 'Existing Poem');
        expect(dbFile.lastModifiedSync(), firstWrite);
        expect(pack.existsSync(), isFalse);
        expect(
          File('${pack.path}.sha256').readAsStringSync().trim(),
          expectedSha,
        );
      },
    );

    test(
      'openFtsConnection deletes .fts.db.gz, upgrades, and cleans orphans',
      () async {
        final gzBytes = _buildFtsDbGzBytes();
        final expectedSha = sha256.convert(gzBytes).toString();
        final pack = File(p.join(corpusDir.path, 'en.fts.db.gz'))
          ..writeAsBytesSync(gzBytes);
        final ftsFile = File(p.join(docsDir.path, 'en.fts.db'));

        // Fresh unpack writes .sha256 and deletes .fts.db.gz.
        final first = await openFtsConnection(
          name: 'en',
          supportDir: supportDir,
          documentsDir: docsDir,
        );
        expect(first, isNotNull);
        await first!.close();
        expect(pack.existsSync(), isFalse);
        final shaFile = File('${pack.path}.sha256');
        expect(shaFile.readAsStringSync().trim(), expectedSha);

        // Subsequent open reuses unpacked db via .sha256 sidecar.
        final second = await openFtsConnection(
          name: 'en',
          supportDir: supportDir,
          documentsDir: docsDir,
        );
        expect(second, isNotNull);
        await second!.close();

        // Upgrade path: pre-existing db + matching .pack + leftover .fts.db.gz.
        pack.writeAsBytesSync(gzBytes);
        final stat = pack.statSync();
        File('${ftsFile.path}.pack').writeAsStringSync(
          'en.fts.db.gz:${stat.modified.millisecondsSinceEpoch}:${stat.size}',
        );
        shaFile.deleteSync();
        final upgraded = await openFtsConnection(
          name: 'en',
          supportDir: supportDir,
          documentsDir: docsDir,
        );
        expect(upgraded, isNotNull);
        await upgraded!.close();
        expect(pack.existsSync(), isFalse);
        expect(shaFile.readAsStringSync().trim(), expectedSha);

        // Uninstall deletes .sha256; next openFtsConnection cleans orphan DB.
        final resources = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
        );
        await resources.uninstallModule('en.fts.db.gz');
        final wal = File('${ftsFile.path}-wal')..writeAsStringSync('wal');
        final shm = File('${ftsFile.path}-shm')..writeAsStringSync('shm');
        final afterRemove = await openFtsConnection(
          name: 'en',
          supportDir: supportDir,
          documentsDir: docsDir,
        );
        expect(afterRemove, isNull);
        expect(ftsFile.existsSync(), isFalse);
        expect(File('${ftsFile.path}.pack').existsSync(), isFalse);
        expect(wal.existsSync(), isFalse);
        expect(shm.existsSync(), isFalse);
        await resources.dispose();
      },
    );
  });

  group('Speech model deletion in SettingsCubit and SettingsPage', () {
    test(
      'deleteModel removes unused model and companion Silero VAD with guards',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final resources = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
          client: MockClient((_) {
            final completer = Completer<http.Response>();
            return completer.future;
          }),
        );
        addTearDown(resources.dispose);

        File(p.join(modelDir.path, defaultSpeechModelId)).writeAsBytesSync([1]);
        File(p.join(modelDir.path, russianSpeechModelId)).writeAsBytesSync([2]);
        File(p.join(modelDir.path, sileroVadModelId)).writeAsBytesSync([3]);

        // Web cubit ignores deleteModel.
        final webCubit = SettingsCubit(
          language: 'en',
          languages: const ['en'],
          resources: resources,
          prefs: prefs,
          isWeb: true,
        );
        addTearDown(webCubit.close);
        await webCubit.deleteModel(russianSpeechModelId);
        expect(resources.isModelPresent(russianSpeechModelId), isTrue);

        final cubit = SettingsCubit(
          language: 'en',
          languages: const ['en'],
          initialModelId: defaultSpeechModelId,
          initialModelsByLanguage: const {'en': defaultSpeechModelId},
          resources: resources,
          prefs: prefs,
          isWeb: false,
        );
        addTearDown(cubit.close);

        // Refuses selected model, unknown model, and missing model.
        await cubit.deleteModel(defaultSpeechModelId);
        expect(resources.isModelPresent(defaultSpeechModelId), isTrue);
        await cubit.deleteModel('unknown-model');
        // Remove GigaAM; Silero VAD is no longer a companion of GigaAM-v4.
        await cubit.deleteModel(russianSpeechModelId);
        expect(resources.isModelPresent(russianSpeechModelId), isFalse);
        expect(resources.isModelPresent(sileroVadModelId), isTrue);
        // Deleting again (not present) is a no-op.
        await cubit.deleteModel(russianSpeechModelId);
        expect(
          cubit.state
              .optionsFor('en')
              .firstWhere((o) => o.resource.id == russianSpeechModelId)
              .isInstalled,
          isFalse,
        );
      },
    );

    testWidgets(
      'SettingsPage shows delete button only for installed unused models',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          selectedSpeechModelPrefKey: defaultSpeechModelId,
        });
        final prefs = await SharedPreferences.getInstance();
        final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
        addTearDown(prefsCubit.close);
        await prefsCubit.load();

        final resources = ResourceRepository(
          modelDir: modelDir,
          corpusDir: corpusDir,
        );
        addTearDown(resources.dispose);

        File(p.join(modelDir.path, defaultSpeechModelId)).writeAsBytesSync([1]);
        File(p.join(modelDir.path, russianSpeechModelId)).writeAsBytesSync([2]);
        File(p.join(modelDir.path, sileroVadModelId)).writeAsBytesSync([3]);

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                theme: MnemeTheme.light(),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SettingsPage(
                  language: 'en',
                  languages: const ['en'],
                  initialModelId: defaultSpeechModelId,
                  initialModelsByLanguage: const {'en': defaultSpeechModelId},
                  prefs: prefs,
                  isWeb: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Selected model must not expose a delete button.
        expect(
          find.byKey(
            const ValueKey('speech-model-delete-$defaultSpeechModelId'),
          ),
          findsNothing,
        );
        final deleteBtn = find.byKey(
          const ValueKey('speech-model-delete-$russianSpeechModelId'),
        );
        await tester.scrollUntilVisible(
          deleteBtn,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(deleteBtn, findsOneWidget);

        await tester.tap(deleteBtn);
        await tester.pumpAndSettle();

        expect(resources.isModelPresent(russianSpeechModelId), isFalse);
        expect(resources.isModelPresent(sileroVadModelId), isTrue);
        expect(deleteBtn, findsNothing);
      },
    );
  });
}
