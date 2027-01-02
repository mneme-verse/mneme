import 'dart:io';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/features/diagnostics/diagnostics_launcher.dart';
import 'package:mneme/features/diagnostics/view/diagnostics_page.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/gen/app_localizations_en.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';

class _MemoryStorage implements DiagnosticLogStorage {
  @override
  Future<void> clear() async {}

  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String contents) async {}
}

void main() {
  test('diagnosticsStringsFromL10n maps localized copy', () {
    final l10n = AppLocalizationsEn();
    final strings = diagnosticsStringsFromL10n(l10n);
    expect(strings.pageTitle, l10n.diagnosticsPageTitle);
    expect(strings.privacyBanner, l10n.diagnosticsPrivacyBanner);
    expect(strings.emailButton, l10n.diagnosticsEmailButton);
    expect(strings.openSettingsButton, l10n.openAppSettings);
  });

  testWidgets('maybeReadDiagnosticLogStore returns store or null', (
    tester,
  ) async {
    DiagnosticLogStore? absent;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            absent = maybeReadDiagnosticLogStore(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(absent, isNull);

    final store = DiagnosticLogStore(storage: _MemoryStorage());
    addTearDown(store.dispose);
    DiagnosticLogStore? present;
    await tester.pumpWidget(
      RepositoryProvider<DiagnosticLogStoreRef>.value(
        value: DiagnosticLogStoreRef(store),
        child: MaterialApp(
          home: Builder(
            builder: (context) {
              present = maybeReadDiagnosticLogStore(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    expect(present, same(store));
  });

  testWidgets('buildDiagnosticsRoute works without optional providers', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () {
              Navigator.of(context).push(
                buildDiagnosticsRoute(
                  context,
                  activeLanguages: const ['en'],
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(DiagnosticsPage), findsOneWidget);
  });

  testWidgets(
    'buildDiagnosticsRoute resolves installed model and VAD paths on IO and '
    'web',
    (tester) async {
      final tmpDir = Directory.systemTemp.createTempSync('mneme_diag_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final modelDir = Directory('${tmpDir.path}/models')..createSync();
      final corpusDir = Directory('${tmpDir.path}/corpora')..createSync();
      final model = speechModelForLanguage('ru');
      File('${modelDir.path}/${model.id}').writeAsStringSync('m');

      final resources = ResourceRepository(
        modelDir: modelDir,
        corpusDir: corpusDir,
      );
      final selected = SelectedSpeechModel(model.id, {'ru': model.id});
      final store = DiagnosticLogStore(storage: _MemoryStorage());
      addTearDown(store.dispose);

      DiagnosticsPage? ioPage;
      DiagnosticsPage? webPage;
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<ResourceRepository>.value(value: resources),
            RepositoryProvider<SelectedSpeechModel>.value(value: selected),
            RepositoryProvider<DiagnosticLogStoreRef>.value(
              value: DiagnosticLogStoreRef(store),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) {
                final ioRoute = buildDiagnosticsRoute(
                  context,
                  activeLanguages: const ['ru'],
                  isWeb: false,
                ) as MaterialPageRoute<void>;
                ioPage = ioRoute.builder(context) as DiagnosticsPage;

                final webRoute = buildDiagnosticsRoute(
                  context,
                  activeLanguages: const ['ru'],
                  isWeb: true,
                ) as MaterialPageRoute<void>;
                webPage = webRoute.builder(context) as DiagnosticsPage;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(ioPage?.activeModelPath, '${modelDir.path}/${model.id}');
      expect(ioPage?.activeVadModelPath, isNull);
      expect(webPage?.activeModelPath, model.id);
      expect(webPage?.activeVadModelPath, isNull);
      expect(ioPage?.logStore, same(store));
      expect(ioPage?.audioRunner, isNull);

      DiagnosticsPage? fallbackPage;
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<ResourceRepository>.value(value: resources),
            RepositoryProvider<SelectedSpeechModel>.value(
              value: SelectedSpeechModel(model.id, const <String, String>{}),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) {
                final route = buildDiagnosticsRoute(
                  context,
                  isWeb: false,
                ) as MaterialPageRoute<void>;
                fallbackPage = route.builder(context) as DiagnosticsPage;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(fallbackPage?.activeModelPath, '${modelDir.path}/${model.id}');
    },
  );
}
