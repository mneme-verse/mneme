import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_shard_loader.dart';

class _ControlledShardLoader implements CorpusShardLoader {
  _ControlledShardLoader(this._handler);

  final Future<ShardPayload?> Function(String language, String shardId)
  _handler;

  @override
  Future<ShardPayload?> loadShard({
    required String language,
    required String shardId,
  }) => _handler(language, shardId);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets(
    'ReaderDownloading uses DownloadProgressBar and ReaderError retries',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.batchInsertPoems([
        {
          'id': 1,
          'title': 'Winter Evening',
          'author_names': 'Alexander Pushkin',
          'body': '',
          'first_line': 'The storm covers the sky with darkness',
          'poemKey': 'poetree:en:1',
          'language': 'en',
          'contentHash': 'a' * 64,
          'body_downloaded': 0,
          'shard_id': 's0',
        },
      ]);

      final firstGate = Completer<ShardPayload?>();
      var attempts = 0;
      final loader = _ControlledShardLoader((lang, shardId) {
        attempts++;
        if (attempts == 1) return firstGate.future;
        return Future<ShardPayload?>.value(
          const ShardPayload(
            poemBodies: [
              (
                poemKey: 'poetree:en:1',
                body: 'The storm covers the sky with darkness.',
              ),
            ],
            passages: [],
          ),
        );
      });
      final poetry = PoetryRepository(
        db,
        language: 'en',
        shardLoader: loader,
      );

      await tester.pumpWidget(
        RepositoryProvider<PoetryRepository>.value(
          value: poetry,
          child: MaterialApp(
            theme: MnemeTheme.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: const ReaderPage(
              poemId: 1,
              poemKey: 'poetree:en:1',
              language: 'en',
            ),
          ),
        ),
      );

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('reader-downloading-progress')),
        findsOneWidget,
      );
      expect(find.byType(DownloadProgressBar), findsOneWidget);

      firstGate.completeError(Exception('network dropped'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('reader-retry-button')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('reader-retry-button')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('The storm covers the sky with darkness.'),
        findsOneWidget,
      );
      expect(attempts, 2);
    },
  );
}
