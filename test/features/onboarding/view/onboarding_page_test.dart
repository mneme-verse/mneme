import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/language_resource_tree.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MockOnboardingCubit extends MockCubit<OnboardingState>
    implements OnboardingCubit {}

void main() {
  group('OnboardingView', () {
    late OnboardingCubit onboardingCubit;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      onboardingCubit = MockOnboardingCubit();
      whenListen(
        onboardingCubit,
        Stream.value(const OnboardingState.languageSelection()),
        initialState: const OnboardingState.languageSelection(),
      );
      when(() => onboardingCubit.toggleLanguage(any())).thenReturn(null);
      when(() => onboardingCubit.installLanguages(any()))
          .thenAnswer((_) async {});
      when(() => onboardingCubit.selectLanguage(any()))
          .thenAnswer((_) async {});
    });

    Widget buildSubject() {
      return MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BlocProvider.value(
          value: onboardingCubit,
          child: const OnboardingView(),
        ),
      );
    }

    testWidgets('renders language selection with Russian first', (
      tester,
    ) async {
      await tester.pumpWidget(buildSubject());
      expect(find.text('Select Language'), findsOneWidget);
      final russian = find.text('Русский');
      final english = find.text('English');
      expect(russian, findsOneWidget);
      expect(english, findsOneWidget);
      expect(
        tester.getTopLeft(russian).dy < tester.getTopLeft(english).dy,
        isTrue,
        reason: 'Russian must be offered first',
      );
    });

    testWidgets('toggles language and installs on Continue', (tester) async {
      await tester.pumpWidget(buildSubject());
      await tester.tap(find.text('English'));
      verify(() => onboardingCubit.toggleLanguage('en')).called(1);
      final continueBtn = find.byKey(
        const ValueKey('onboarding-continue-button'),
      );
      await tester.ensureVisible(continueBtn);
      await tester.tap(continueBtn);
      verify(() => onboardingCubit.installLanguages(['ru'])).called(1);
    });

    testWidgets('continue button skips corpus when no language is selected', (
      tester,
    ) async {
      when(() => onboardingCubit.skipCorpusDownload()).thenAnswer((_) async {});
      whenListen(
        onboardingCubit,
        Stream.value(
          const OnboardingState.languageSelection(
            selectedLanguages: <String>[],
            selections: <String, LanguageDownloadSelection>{
              'ru': LanguageDownloadSelection(),
              'en': LanguageDownloadSelection(),
            },
          ),
        ),
        initialState: const OnboardingState.languageSelection(
          selectedLanguages: <String>[],
          selections: <String, LanguageDownloadSelection>{
            'ru': LanguageDownloadSelection(),
            'en': LanguageDownloadSelection(),
          },
        ),
      );
      await tester.pumpWidget(buildSubject());
      final continueBtn = find.byKey(
        const ValueKey('onboarding-continue-button'),
      );
      await tester.ensureVisible(continueBtn);
      await tester.tap(continueBtn);
      verify(() => onboardingCubit.skipCorpusDownload()).called(1);
    });

    testWidgets('shows progress and cancel while installing', (tester) async {
      whenListen(
        onboardingCubit,
        Stream.value(
          const OnboardingState(
            phase: OnboardingPhase.installing,
            language: 'ru',
            resource: OnboardingResource.corpus,
            receivedBytes: 10,
            totalBytes: 100,
          ),
        ),
        initialState: const OnboardingState(
          phase: OnboardingPhase.installing,
          language: 'ru',
          resource: OnboardingResource.corpus,
          receivedBytes: 10,
          totalBytes: 100,
        ),
      );
      await tester.pumpWidget(buildSubject());
      expect(find.text('Downloading poem corpus'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('shows retry and language change after failure', (
      tester,
    ) async {
      whenListen(
        onboardingCubit,
        Stream.value(
          OnboardingState(
            phase: OnboardingPhase.failed,
            language: 'ru',
            error: StateError('boom'),
          ),
        ),
        initialState: OnboardingState(
          phase: OnboardingPhase.failed,
          language: 'ru',
          error: StateError('boom'),
        ),
      );
      await tester.pumpWidget(buildSubject());
      expect(find.text('Installation failed'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      verify(() => onboardingCubit.installLanguages(['ru'])).called(1);
      await tester.tap(find.text('Choose a different language'));
      verify(() => onboardingCubit.resetToLanguageSelection()).called(1);
    });

    testWidgets('shows the model label while the model downloads', (
      tester,
    ) async {
      const installing = OnboardingState(
        phase: OnboardingPhase.installing,
        language: 'ru',
        resource: OnboardingResource.speechModel,
        receivedBytes: 10,
        totalBytes: 100,
      );
      whenListen(
        onboardingCubit,
        Stream.value(installing),
        initialState: installing,
      );
      await tester.pumpWidget(buildSubject());
      expect(find.text('Downloading speech model'), findsOneWidget);
    });

    testWidgets(
      'shows extracting and preparing states without download label',
      (
        tester,
      ) async {
        const extracting = OnboardingState(
          phase: OnboardingPhase.installing,
          language: 'ru',
          resource: OnboardingResource.corpus,
          resourcePhase: ResourcePhase.extracting,
          receivedBytes: 25,
          totalBytes: 100,
        );
        final controller = StreamController<OnboardingState>.broadcast();
        addTearDown(controller.close);
        whenListen(
          onboardingCubit,
          controller.stream,
          initialState: extracting,
        );
        await tester.pumpWidget(buildSubject());
        expect(find.text('Extracting…'), findsOneWidget);
        expect(find.text('25%'), findsOneWidget);
        expect(find.text('Downloading poem corpus'), findsNothing);

        const preparing = OnboardingState(
          phase: OnboardingPhase.installing,
          language: 'ru',
          resource: OnboardingResource.corpus,
          resourcePhase: ResourcePhase.preparing,
        );
        controller.add(preparing);
        await tester.pump();
        expect(find.text('Preparing…'), findsOneWidget);
        expect(find.text('Downloading poem corpus'), findsNothing);
      },
    );

    testWidgets('shows progress while completing', (tester) async {
      const completed = OnboardingState(
        phase: OnboardingPhase.completed,
        language: 'ru',
      );
      whenListen(
        onboardingCubit,
        Stream.value(completed),
        initialState: completed,
      );
      await tester.pumpWidget(buildSubject());
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('notifies when onboarding completes', (tester) async {
      String? completedWith;
      whenListen(
        onboardingCubit,
        Stream.value(
          const OnboardingState(
            phase: OnboardingPhase.completed,
            language: 'ru',
          ),
        ),
        initialState: const OnboardingState.languageSelection(),
      );
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BlocProvider.value(
            value: onboardingCubit,
            child: OnboardingView(
              onCompleted: (language) => completedWith = language,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(completedWith, 'ru');
    });

    testWidgets('displays per-language fallback and live corpus sizes', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BlocProvider.value(
            value: onboardingCubit,
            child: const OnboardingView(isWeb: true),
          ),
        ),
      );
      const ruCardKey = ValueKey('onboarding-lang-ru');
      const enCardKey = ValueKey('onboarding-lang-en');
      final ruCatBytes = fallbackCatalogPackBytes['ru']!;
      final enCatBytes = fallbackCatalogPackBytes['en']!;
      const ruEmbBytes = fallbackEmbeddingModelBytes;
      final ruSelectedEst = estimateLanguageSelectionBytes(
        selections: {
          'ru': const LanguageDownloadSelection(enabled: true),
          'en': const LanguageDownloadSelection(),
        },
        isWeb: true,
      );
      expect(
        find.descendant(
          of: find.byKey(ruCardKey),
          matching: find.text(
            'Catalog ~${roundedDownloadMb(ruCatBytes)} MB',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(enCardKey),
          matching: find.text(
            'Catalog ~${roundedDownloadMb(enCatBytes)} MB',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Catalog (~${ruSelectedEst.immediateMb} MB) downloads now',
        ),
        findsOneWidget,
      );

      const liveSelections = {
        'ru': LanguageDownloadSelection(enabled: true, fts: true),
        'en': LanguageDownloadSelection(enabled: true, semantic: true),
      };
      const liveState = OnboardingState.languageSelection(
        selectedLanguages: ['ru', 'en'],
        selections: liveSelections,
        catalogPackBytes: {'ru': 12 * 1024 * 1024, 'en': 16 * 1024 * 1024},
        ftsPackBytes: {'ru': 8 * 1024 * 1024},
        vectorPackBytes: {'en': 10 * 1024 * 1024},
        embeddingModelBytes: 20 * 1024 * 1024,
      );
      final liveEst = estimateLanguageSelectionBytes(
        selections: liveSelections,
        catalogPackBytes: liveState.catalogPackBytes,
        ftsPackBytes: liveState.ftsPackBytes,
        vectorPackBytes: liveState.vectorPackBytes,
        embeddingModelBytes: liveState.embeddingModelBytes,
        isWeb: true,
      );
      final liveCubit = MockOnboardingCubit();
      whenListen(
        liveCubit,
        Stream.value(liveState),
        initialState: liveState,
      );
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BlocProvider<OnboardingCubit>.value(
            value: liveCubit,
            child: const OnboardingView(isWeb: true),
          ),
        ),
      );
      await tester.pump();
      expect(ruEmbBytes, greaterThan(0));
      expect(
        find.descendant(
          of: find.byKey(ruCardKey),
          matching: find.textContaining('Catalog ~12 MB · +8 MB in background'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(enCardKey),
          matching: find.textContaining(
            'Catalog ~16 MB · +10 MB in background',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Catalog (~${liveEst.immediateMb} MB) downloads now; '
          '~${liveEst.backgroundMb} MB more in background',
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      'hides Fast Start switch when no monolithic full pack is available',
      (tester) async {
        const catalogOnlyState = OnboardingState.languageSelection(
          fullPackAvailable: false,
          catalogPackBytes: {'ru': 9 * 1024 * 1024},
        );
        final catCubit = MockOnboardingCubit();
        whenListen(
          catCubit,
          Stream.value(catalogOnlyState),
          initialState: catalogOnlyState,
        );
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BlocProvider<OnboardingCubit>.value(
              value: catCubit,
              child: const OnboardingView(isWeb: true),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('onboarding-fast-start-switch')),
          findsNothing,
        );
      },
    );
  });

  group('OnboardingPage', () {
    late ResourceRepository resources;
    late CorpusManifestClient manifestClient;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      resources = ResourceRepository(
        modelDir: Directory.systemTemp.createTempSync('page-models'),
        corpusDir: Directory.systemTemp.createTempSync('page-corpora'),
      );
      manifestClient = CorpusManifestClient(
        manifestUrl: Uri.parse('https://example.test/manifest.json'),
      );
    });

    test('route builds a page with the provided dependencies', () {
      final route = OnboardingPage.route(
        resources: resources,
        manifestClient: manifestClient,
      );
      expect(route, isA<MaterialPageRoute<void>>());
    });

    testWidgets('route shows onboarding when pushed', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                OnboardingPage.route(
                  resources: resources,
                  manifestClient: manifestClient,
                ),
              ),
              child: const Text('go'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Select Language'), findsOneWidget);
    });
  });
}
