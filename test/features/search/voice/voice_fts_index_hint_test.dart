import 'dart:async';
import 'dart:io';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/features/search/voice/voice_fts_index_hint.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _MockCorpusManifestClient extends Mock implements CorpusManifestClient {}

const _manifest = CorpusManifest(
  packs: {
    'ru': CorpusPackInfo(
      language: 'ru',
      file: 'ru.db.gz',
      sha256: 'abc',
      sizeBytes: 10 * 1024 * 1024,
      version: '1.0+1',
      modules: CorpusModulesInfo(
        fts: ResourceFileInfo(
          file: 'ru.fts.db.gz',
          sha256: 'f1',
          sizeBytes: 4 * 1024 * 1024,
        ),
      ),
    ),
  },
);

const Key _hint = ValueKey('voice-search-fts-hint');
const Key _install = ValueKey('voice-search-install-fts');
const Key _progress = ValueKey('voice-search-fts-progress');
const Key _cancel = ValueKey('voice-search-fts-cancel');
const _failedText =
    'No internet connection. Check your connection and try again.';

void main() {
  late _MockResourceRepository resources;
  late _MockCorpusManifestClient client;
  late StreamController<ResourceState> states;
  late bool installed;

  setUp(() {
    resources = _MockResourceRepository();
    client = _MockCorpusManifestClient();
    states = StreamController<ResourceState>.broadcast();
    installed = false;
    when(
      () => client.fetchManifest(retry: false),
    ).thenAnswer((_) async => _manifest);
    when(() => client.resourceUrl(any())).thenAnswer(
      (inv) => Uri.parse('https://cdn.test/${inv.positionalArguments.first}'),
    );
    when(() => client.fallbackResourceUrl(any())).thenReturn(null);
    when(
      () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
    ).thenAnswer((_) => installed);
    when(() => resources.states).thenAnswer((_) => states.stream);
  });

  tearDown(() => states.close());

  void stubInstall(Future<File> Function() body) {
    when(
      () => resources.installModule(
        any(),
        any(),
        any(),
        sizeBytes: any(named: 'sizeBytes'),
        isModel: any(named: 'isModel'),
        fallbackUrl: any(named: 'fallbackUrl'),
      ),
    ).thenAnswer((_) => body());
  }

  Widget wrap(
    Widget child, {
    bool withClient = true,
    bool withResources = true,
    FtsModuleReloader? reloader,
  }) {
    return MultiRepositoryProvider(
      providers: [
        if (withResources)
          RepositoryProvider<ResourceRepository>.value(value: resources),
        if (withClient)
          RepositoryProvider<CorpusManifestClient>.value(value: client),
        if (reloader != null)
          RepositoryProvider<FtsModuleReloader>.value(value: reloader),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child),
      ),
    );
  }

  testWidgets('renders nothing without a manifest client or resources', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(const VoiceFtsIndexHint(language: 'ru'), withClient: false),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(_hint), findsNothing);

    await tester.pumpWidget(
      wrap(
        const VoiceFtsIndexHint(key: ValueKey('b'), language: 'ru'),
        withResources: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(_hint), findsNothing);
  });

  testWidgets('renders nothing when the manifest fails to load', (
    tester,
  ) async {
    when(
      () => client.fetchManifest(retry: false),
    ).thenAnswer((_) async => throw Exception('offline'));
    await tester.pumpWidget(wrap(const VoiceFtsIndexHint(language: 'ru')));
    await tester.pumpAndSettle();
    expect(find.byKey(_hint), findsNothing);
  });

  testWidgets('renders nothing for a language without an FTS module', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(const VoiceFtsIndexHint(language: 'en')));
    await tester.pumpAndSettle();
    expect(find.byKey(_hint), findsNothing);
  });

  testWidgets('renders nothing when the module is already installed', (
    tester,
  ) async {
    installed = true;
    await tester.pumpWidget(wrap(const VoiceFtsIndexHint(language: 'ru')));
    await tester.pumpAndSettle();
    expect(find.byKey(_hint), findsNothing);
  });

  testWidgets(
    'shows progress, installs, and reloads FTS through the provided reloader',
    (tester) async {
      final reloaded = <String>[];
      final pending = Completer<File>();
      stubInstall(() async {
        final file = await pending.future;
        installed = true;
        return file;
      });
      await tester.pumpWidget(
        wrap(
          const VoiceFtsIndexHint(language: 'ru'),
          reloader: FtsModuleReloader((lang) async => reloaded.add(lang)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_hint), findsOneWidget);
      expect(find.text('Download (4 MB)'), findsOneWidget);

      await tester.tap(find.byKey(_install));
      await tester.pump();
      expect(find.byKey(_progress), findsOneWidget);

      // Progress events for other ids or phases are ignored.
      states
        ..add(
          const ResourceState(
            id: 'other',
            phase: ResourcePhase.downloading,
            receivedBytes: 1,
          ),
        )
        ..add(
          const ResourceState(
            id: 'ru.fts.db.gz',
            phase: ResourcePhase.downloading,
            receivedBytes: 2 * 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
          ),
        );
      await tester.pump();
      final bar = tester.widget<DownloadProgressBar>(find.byKey(_progress));
      expect(bar.receivedBytes, 2 * 1024 * 1024);

      pending.complete(File('/tmp/ru.fts.db.gz'));
      await tester.pumpAndSettle();
      expect(reloaded, ['ru']);
      expect(find.byKey(_hint), findsNothing);
    },
  );

  testWidgets('shows an error when the download fails and allows retrying', (
    tester,
  ) async {
    stubInstall(() async => throw Exception('network'));
    final installedLangs = <String>[];
    await tester.pumpWidget(
      wrap(
        VoiceFtsIndexHint(
          language: 'ru',
          onInstalled: (lang) async => installedLangs.add(lang),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_install));
    await tester.pumpAndSettle();
    expect(find.text(_failedText), findsOneWidget);
    expect(find.byKey(_install), findsOneWidget);

    stubInstall(() async {
      installed = true;
      return File('/tmp/ru.fts.db.gz');
    });
    await tester.tap(find.byKey(_install));
    await tester.pumpAndSettle();
    expect(installedLangs, ['ru']);
    expect(find.byKey(_hint), findsNothing);
  });

  testWidgets('cancel returns to the download button without an error', (
    tester,
  ) async {
    final pending = Completer<File>();
    stubInstall(() => pending.future);
    when(() => resources.cancel(any())).thenAnswer((inv) {
      pending.completeError(
        InstallCanceledException(inv.positionalArguments.first as String),
      );
    });
    await tester.pumpWidget(wrap(const VoiceFtsIndexHint(language: 'ru')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_install));
    await tester.pump();
    await tester.tap(find.byKey(_cancel));
    await tester.pumpAndSettle();
    verify(() => resources.cancel('ru.fts.db.gz')).called(1);
    expect(find.byKey(_install), findsOneWidget);
    expect(find.text(_failedText), findsNothing);
  });

  testWidgets(
    'a canceled download that still finishes or fails is not reported',
    (tester) async {
      final reloaded = <String>[];
      var pending = Completer<File>();
      stubInstall(() => pending.future);
      when(() => resources.cancel(any())).thenReturn(null);
      await tester.pumpWidget(
        wrap(
          const VoiceFtsIndexHint(language: 'ru'),
          reloader: FtsModuleReloader((lang) async => reloaded.add(lang)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(_install));
      await tester.pump();
      await tester.tap(find.byKey(_cancel));
      pending.complete(File('/tmp/ru.fts.db.gz'));
      await tester.pumpAndSettle();
      expect(reloaded, isEmpty);
      expect(find.text(_failedText), findsNothing);

      pending = Completer<File>();
      await tester.tap(find.byKey(_install));
      await tester.pump();
      await tester.tap(find.byKey(_cancel));
      pending.completeError(Exception('aborted'));
      await tester.pumpAndSettle();
      expect(find.text(_failedText), findsNothing);
      expect(find.byKey(_install), findsOneWidget);
    },
  );

  testWidgets('disposing mid-download is safe', (tester) async {
    final pending = Completer<File>();
    stubInstall(() => pending.future);
    await tester.pumpWidget(wrap(const VoiceFtsIndexHint(language: 'ru')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_install));
    await tester.pump();
    await tester.pumpWidget(wrap(const SizedBox()));
    pending.complete(File('/tmp/ru.fts.db.gz'));
    await tester.pumpAndSettle();
    expect(find.byKey(_hint), findsNothing);
  });

  testWidgets(
    'renders extracting and preparing phases from repository stream',
    (
      tester,
    ) async {
      final pending = Completer<File>();
      final states = StreamController<ResourceState>.broadcast(sync: true);
      addTearDown(states.close);
      when(() => resources.states).thenAnswer((_) => states.stream);
      stubInstall(() => pending.future);

      await tester.pumpWidget(
        wrap(
          VoiceFtsIndexHint(
            language: 'ru',
            onInstalled: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_install));
      await tester.pump();

      states.add(
        const ResourceState(
          id: 'ru.fts.db.gz',
          phase: ResourcePhase.extracting,
          receivedBytes: 40,
          totalBytes: 100,
        ),
      );
      await tester.pump();
      expect(find.text('Extracting…'), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      expect(find.text('Downloading search index…'), findsNothing);

      states.add(
        const ResourceState(
          id: 'ru.fts.db.gz',
          phase: ResourcePhase.extracting,
        ),
      );
      await tester.pump();
      expect(find.text('Extracting…'), findsOneWidget);

      states.add(
        const ResourceState(
          id: 'ru.fts.db.gz',
          phase: ResourcePhase.preparing,
        ),
      );
      await tester.pump();
      expect(find.text('Preparing…'), findsOneWidget);

      pending.complete(File('/tmp/ru.fts.db.gz'));
      await tester.pumpAndSettle();
    },
  );
}
