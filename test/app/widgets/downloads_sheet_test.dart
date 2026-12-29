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
  });
}
