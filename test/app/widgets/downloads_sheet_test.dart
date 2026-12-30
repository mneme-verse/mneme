import 'dart:async';
import 'dart:io';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

const _testManifest = CorpusManifest(
  packs: {
    'ru': CorpusPackInfo(
      language: 'ru',
      file: 'ru.catalog.db.gz',
      sha256: 'cat',
      sizeBytes: 11 * 1024 * 1024,
      version: '1.0+16',
      modules: CorpusModulesInfo(
        fts: ResourceFileInfo(
          file: 'ru.fts.db.gz',
          sha256: 'fts',
          sizeBytes: 73 * 1024 * 1024,
        ),
      ),
    ),
  },
);

typedef _Fixture = ({
  DownloadManagerCubit manager,
  _MockResourceRepository resources,
  StreamController<ResourceState> states,
});

_Fixture _createFixture() {
  final resources = _MockResourceRepository();
  final manifestClient = _MockCorpusManifestClient();
  final states = StreamController<ResourceState>.broadcast();
  when(() => resources.states).thenAnswer((_) => states.stream);
  when(() => resources.cancel(any())).thenReturn(null);
  when(
    () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
  ).thenReturn(false);
  when(() => resources.isModelPresent(any())).thenReturn(false);
  when(() => resources.isCorpusPackPresent(any())).thenReturn(false);
  when(() => manifestClient.fetchManifestPreferCache(retry: false))
      .thenAnswer((_) async => _testManifest);
  when(() => manifestClient.resourceUrl(any())).thenAnswer(
    (inv) => Uri.parse('https://example.test/${inv.positionalArguments[0]}'),
  );
  when(() => manifestClient.fallbackResourceUrl(any())).thenReturn(null);

  final manager = DownloadManagerCubit(
    resources: resources,
    manifestClient: manifestClient,
    isWeb: false,
  );
  addTearDown(manager.close);
  addTearDown(states.close);
  return (manager: manager, resources: resources, states: states);
}

Widget _wrapApp(DownloadManagerCubit manager) {
  return BlocProvider<DownloadManagerCubit>.value(
    value: manager,
    child: MaterialApp(
      theme: MnemeTheme.light(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        appBar: AppBar(
          title: const Text('Home'),
          actions: const [DownloadsActionButton()],
        ),
        body: const SizedBox.shrink(),
      ),
    ),
  );
}

void main() {
  group('DownloadsActionButton and DownloadsSheet', () {
    testWidgets('button is hidden when idle and shows progress when active', (
      tester,
    ) async {
      final f = _createFixture();
      final gate = Completer<File>();
      when(
        () => f.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) => gate.future);

      await tester.pumpWidget(_wrapApp(f.manager));
      expect(
        find.byKey(const ValueKey('global-downloads-button')),
        findsNothing,
      );

      final future = f.manager.enqueueFts('ru');
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('global-downloads-button')),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('global-downloads-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byKey(const ValueKey('downloads-sheet')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-ru.fts.db.gz')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('download-cancel-ru.fts.db.gz')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      gate.completeError(const InstallCanceledException('ru.fts.db.gz'));
      await future;

      expect(find.byKey(const ValueKey('downloads-sheet')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-ru.fts.db.gz')),
        findsNothing,
      );
    });

    testWidgets('shows failed task with retry and dismiss in sheet', (
      tester,
    ) async {
      final f = _createFixture();
      var attempt = 0;
      when(
        () => f.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenAnswer((_) async {
        attempt++;
        if (attempt == 1) throw const SocketException('no internet');
        return File('/tmp/fts');
      });

      await tester.pumpWidget(_wrapApp(f.manager));
      await tester.runAsync(() => f.manager.enqueueFts('ru'));
      await tester.pump();

      expect(
        find.byKey(const ValueKey('global-downloads-button')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.download_for_offline_outlined), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('global-downloads-button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('download-retry-ru.fts.db.gz')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('download-retry-ru.fts.db.gz')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(f.manager.state.hasVisibleTasks, isFalse);
    });

    testWidgets('clear button dismisses failed entries', (tester) async {
      final f = _createFixture();
      when(
        () => f.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenThrow(const SocketException('offline'));

      await tester.pumpWidget(_wrapApp(f.manager));
      await tester.runAsync(() => f.manager.enqueueFts('ru'));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('global-downloads-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('downloads-clear-failed')));
      await tester.pumpAndSettle();

      expect(f.manager.state.hasFailedDownloads, isFalse);
    });

    testWidgets('dismiss button removes a single failed task', (tester) async {
      final f = _createFixture();
      when(
        () => f.resources.installModule(
          any(),
          any(),
          any(),
          sizeBytes: any(named: 'sizeBytes'),
          isModel: any(named: 'isModel'),
          fallbackUrl: any(named: 'fallbackUrl'),
        ),
      ).thenThrow(const SocketException('offline'));

      await tester.pumpWidget(_wrapApp(f.manager));
      await tester.runAsync(() => f.manager.enqueueFts('ru'));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('global-downloads-button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('download-dismiss-ru.fts.db.gz')),
      );
      await tester.pumpAndSettle();

      expect(f.manager.state.hasFailedDownloads, isFalse);
    });

    testWidgets(
      'renders authorPoems progress, speechModel title, and handles missing '
      'manager',
      (tester) async {
        final f = _createFixture();
        f.manager.emit(
          DownloadManagerState(
            tasks: {
              'author:ru:Pushkin': DownloadTask(
                id: 'author:ru:Pushkin',
                kind: DownloadTaskKind.authorPoems,
                language: 'ru',
                authorName: 'Pushkin',
                status: DownloadTaskStatus.downloading,
                priority: DownloadPriority.authorPoems,
                completedCount: 2,
                totalCount: 5,
                createdAt: DateTime(2026),
              ),
              'speech:sherpa-onnx-giga-am-v4-ru': DownloadTask(
                id: 'speech:sherpa-onnx-giga-am-v4-ru',
                kind: DownloadTaskKind.speechModel,
                language: 'ru',
                modelId: 'sherpa-onnx-giga-am-v4-ru',
                status: DownloadTaskStatus.queued,
                priority: DownloadPriority.speechModel,
                createdAt: DateTime(2026, 1, 2),
              ),
              'en.fts.db.gz': DownloadTask(
                id: 'en.fts.db.gz',
                kind: DownloadTaskKind.fts,
                language: 'en',
                status: DownloadTaskStatus.queued,
                priority: DownloadPriority.fts,
                createdAt: DateTime(2026, 1, 3),
              ),
            },
          ),
        );

        await tester.pumpWidget(_wrapApp(f.manager));
        await tester.tap(find.byKey(const ValueKey('global-downloads-button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.textContaining('Pushkin'), findsOneWidget);
        expect(find.textContaining('2'), findsWidgets);
        expect(find.textContaining('40%'), findsOneWidget);
        expect(find.textContaining('Speech model'), findsOneWidget);

        // showDownloadsSheet without a DownloadManagerCubit is a no-op.
        BuildContext? bareContext;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (ctx) {
                bareContext = ctx;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        await showDownloadsSheet(bareContext!);
      },
    );

    testWidgets(
      'shows unarchive icon and extracting/preparing bars in sheet',
      (tester) async {
        final f = _createFixture();
        f.manager.emit(
          DownloadManagerState(
            tasks: {
              'ru.fts.db.zst': DownloadTask(
                id: 'ru.fts.db.zst',
                kind: DownloadTaskKind.fts,
                language: 'ru',
                status: DownloadTaskStatus.extracting,
                priority: DownloadPriority.fts,
                receivedBytes: 30,
                totalBytes: 100,
                createdAt: DateTime(2026),
              ),
              'en.catalog.db.zst': DownloadTask(
                id: 'en.catalog.db.zst',
                kind: DownloadTaskKind.languageCatalog,
                language: 'en',
                status: DownloadTaskStatus.preparing,
                priority: DownloadPriority.urgent,
                createdAt: DateTime(2026, 1, 2),
              ),
            },
          ),
        );

        await tester.pumpWidget(_wrapApp(f.manager));
        expect(find.byIcon(Icons.unarchive_outlined), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('global-downloads-button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('Extracting…'), findsOneWidget);
        expect(find.text('30%'), findsOneWidget);
        expect(find.text('Preparing…'), findsOneWidget);
      },
    );
  });
}
