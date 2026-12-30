import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/language_resource_tree.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  group('estimateLanguageSelectionBytes', () {
    test('deduplicates shared embedding model across ru and en', () {
      const selections = <String, LanguageDownloadSelection>{
        'ru': LanguageDownloadSelection(enabled: true, semantic: true),
        'en': LanguageDownloadSelection(enabled: true, semantic: true),
      };
      final estimate = estimateLanguageSelectionBytes(
        selections: selections,
        isWeb: true,
      );
      expect(
        estimate.immediateBytes,
        fallbackCatalogPackBytes['ru']! + fallbackCatalogPackBytes['en']!,
      );
      expect(
        estimate.backgroundBytes,
        fallbackVectorPackBytes['ru']! +
            fallbackVectorPackBytes['en']! +
            fallbackEmbeddingModelBytes,
      );
    });

    test('hides speech model bytes on Web', () {
      const selections = <String, LanguageDownloadSelection>{
        'ru': LanguageDownloadSelection(enabled: true, speechModel: true),
      };
      final webEst = estimateLanguageSelectionBytes(
        selections: selections,
        isWeb: true,
      );
      final nativeEst = estimateLanguageSelectionBytes(
        selections: selections,
      );
      expect(webEst.backgroundBytes, 0);
      expect(nativeEst.backgroundBytes, speechModelBytesFor('ru'));
    });
  });

  group('LanguageResourceTreeCard', () {
    testWidgets(
      'selection mode starts collapsed, expands, shows tristate and hides '
      'speech on Web',
      (tester) async {
        bool? toggledFts;
        bool? toggledSemantic;
        bool? toggledLang;
        await tester.pumpWidget(
          _wrap(
            LanguageResourceTreeCard.selection(
              language: 'ru',
              label: 'Русский',
              selection: const LanguageDownloadSelection(
                enabled: true,
                fts: true,
                speechModel: true,
              ),
              onToggleLanguage: (v) => toggledLang = v,
              onToggleModule: ({fts, semantic, speechModel}) {
                if (fts != null) toggledFts = fts;
                if (semantic != null) toggledSemantic = semantic;
              },
              catalogBytes: 11 * 1024 * 1024,
              ftsBytes: 73 * 1024 * 1024,
              semanticBytes: 48 * 1024 * 1024,
              speechBytes: 244 * 1024 * 1024,
              isWeb: true,
            ),
          ),
        );

        final checkbox = tester.widget<Checkbox>(find.byType(Checkbox).first);
        expect(checkbox.tristate, isTrue);
        expect(checkbox.value, isNull);

        await tester.tap(find.byType(Checkbox).first);
        expect(toggledLang, isFalse);
        toggledLang = null;

        await tester.tap(find.byKey(const ValueKey('onboarding-expand-ru')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('onboarding-mod-ru-fts')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('onboarding-mod-ru-speech')),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('onboarding-mod-ru-fts')));
        expect(toggledFts, isFalse);

        await tester.tap(
          find.byKey(const ValueKey('onboarding-mod-ru-semantic')),
        );
        expect(toggledSemantic, isTrue);

        await tester.tap(find.text('Русский'));
        expect(toggledLang, isFalse);
      },
    );

    testWidgets(
      'management mode shows included-in-corpus badge, header expand, and '
      'inline catalog/module retry',
      (tester) async {
        var retried = false;
        var retriedCatalog = false;
        await tester.pumpWidget(
          _wrap(
            LanguageResourceTreeCard.management(
              language: 'ru',
              label: 'Русский',
              isInstalled: true,
              isActive: true,
              initiallyExpanded: true,
              hasLegacyFullCorpus: true,
              catalogBytes: 11 * 1024 * 1024,
              catalogError: const SocketException('catalog failed'),
              onRetryCatalog: () => retriedCatalog = true,
              managedModules: [
                const ManagedModuleRowData(
                  key: ValueKey('mod-fts'),
                  title: 'Full-text search',
                  description: 'Search by line',
                  isInstalled: false,
                  includedInCorpus: true,
                  isDownloading: false,
                  isQueued: false,
                  isBusy: false,
                  receivedBytes: 0,
                  totalBytes: 0,
                ),
                ManagedModuleRowData(
                  key: const ValueKey('mod-sem'),
                  title: 'Semantic search',
                  description: 'Search by meaning',
                  isInstalled: false,
                  isDownloading: false,
                  isQueued: false,
                  isBusy: false,
                  receivedBytes: 0,
                  totalBytes: 0,
                  error: const SocketException('offline'),
                  onRetry: () => retried = true,
                  retryKey: const ValueKey('retry-sem'),
                ),
              ],
            ),
          ),
        );

        expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
        expect(find.byKey(const ValueKey('retry-sem')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('retry-sem')));
        expect(retried, isTrue);

        // Catalog inline error retry button.
        await tester.tap(find.text('Retry').first);
        expect(retriedCatalog, isTrue);

        // Tapping header label toggles expansion.
        await tester.tap(find.text('Русский'));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.expand_more), findsOneWidget);
      },
    );

    testWidgets(
      'management mode renders extracting and preparing progress for catalog '
      'and modules',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            const LanguageResourceTreeCard.management(
              language: 'ru',
              label: 'Русский',
              isInstalled: false,
              isActive: false,
              isCatalogExtracting: true,
              catalogReceivedBytes: 40,
              catalogTotalBytes: 100,
              catalogBytes: 11 * 1024 * 1024,
              managedModules: [],
            ),
          ),
        );
        expect(find.text('Extracting…'), findsOneWidget);
        expect(find.text('40%'), findsOneWidget);
        expect(find.textContaining('Downloading Русский'), findsNothing);

        await tester.pumpWidget(
          _wrap(
            const LanguageResourceTreeCard.management(
              language: 'ru',
              label: 'Русский',
              isInstalled: true,
              isActive: true,
              initiallyExpanded: true,
              catalogBytes: 11 * 1024 * 1024,
              managedModules: [
                ManagedModuleRowData(
                  key: ValueKey('mod-fts-ext'),
                  title: 'FTS',
                  description: 'Index',
                  isInstalled: false,
                  isDownloading: false,
                  isExtracting: true,
                  isQueued: false,
                  isBusy: true,
                  receivedBytes: 60,
                  totalBytes: 100,
                ),
                ManagedModuleRowData(
                  key: ValueKey('mod-fts-prep'),
                  title: 'FTS 2',
                  description: 'Index 2',
                  isInstalled: false,
                  isDownloading: false,
                  isPreparing: true,
                  isQueued: false,
                  isBusy: true,
                  receivedBytes: 0,
                  totalBytes: 0,
                ),
              ],
            ),
          ),
        );
        expect(find.text('Extracting…'), findsOneWidget);
        expect(find.text('60%'), findsOneWidget);
        expect(find.text('Preparing…'), findsOneWidget);
      },
    );
  });
}
