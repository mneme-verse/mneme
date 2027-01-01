import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/search/models/filter_preset.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/voice/voice_recording_widgets.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrapApp(
  Widget child, {
  PoetryRepository? poetry,
  StudyRepository? study,
  AppPreferencesCubit? prefs,
  Locale locale = const Locale('en'),
}) {
  Widget app = MaterialApp(
    locale: locale,
    theme: MnemeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
  if (prefs != null) {
    app = BlocProvider<AppPreferencesCubit>.value(value: prefs, child: app);
  }
  final providers = [
    if (poetry != null)
      RepositoryProvider<PoetryRepository>.value(value: poetry),
    if (study != null) RepositoryProvider<StudyRepository>.value(value: study),
  ];
  if (providers.isEmpty) return app;
  return MultiRepositoryProvider(providers: providers, child: app);
}

Future<
  ({
    AppDatabase db,
    StudyDatabase studyDb,
    PoetryRepository poetry,
    StudyRepository study,
  })
>
_seedTestData({bool enrollPushkin = false}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final studyDb = StudyDatabase(NativeDatabase.memory());

  await db.batchInsertAuthors([
    {'id': 1, 'name': 'Alexander Pushkin', 'poem_count': 2},
    {'id': 2, 'name': 'Edgar Allan Poe', 'poem_count': 1},
  ]);
  await db.batchInsertPoems([
    {
      'id': 1,
      'title': 'Winter Morning',
      'author_names': 'Alexander Pushkin',
      'body': 'Frost and sun\nWonderful day\nStill you doze\nDear friend',
      'year': '1829',
      'alt_titles': null,
      'poemKey': 'en:winter',
      'language': 'en',
      'contentHash': '1'.padLeft(64, '0'),
    },
    {
      'id': 2,
      'title': 'The Prophet',
      'author_names': 'Alexander Pushkin',
      'body': 'With spiritual thirst\nI dragged through the desert',
      'year': '1826',
      'alt_titles': null,
      'poemKey': 'en:prophet',
      'language': 'en',
      'contentHash': '2'.padLeft(64, '0'),
    },
    {
      'id': 3,
      'title': 'The Raven',
      'author_names': 'Edgar Allan Poe',
      'body': 'Once upon a midnight dreary\nWhile I pondered weak and weary',
      'year': '1845',
      'alt_titles': null,
      'poemKey': 'en:raven',
      'language': 'en',
      'contentHash': '3'.padLeft(64, '0'),
    },
  ]);
  await db.batchInsertPoemAuthors([
    {'poem_id': 1, 'author_id': 1},
    {'poem_id': 2, 'author_id': 1},
    {'poem_id': 3, 'author_id': 2},
  ]);

  final poetry = PoetryRepository(db, userPoemsDb: studyDb);
  final study = StudyRepository(studyDb);
  if (enrollPushkin) {
    await study.addPoemToStudy(
      poemKey: 'en:winter',
      poemBody: 'Frost and sun\nWonderful day\nStill you doze\nDear friend',
    );
  }
  return (db: db, studyDb: studyDb, poetry: poetry, study: study);
}

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  group('PoemFilterState JSON & sanitizeLanguages', () {
    test('round-trips JSON and handles invalid/blank values defensively', () {
      const state = PoemFilterState(
        status: PoemStatusFilter.inStudy,
        author: 'Pushkin',
        source: PoemSourceFilter.my,
        language: 'ru',
        length: PoemLengthFilter.short,
        sort: PoemSortOrder.yearAsc,
      );
      expect(PoemFilterState.fromJson(state.toJson()), state);

      final parsed = PoemFilterState.fromJson(const <String, Object?>{
        'status': 'unknown',
        'author': '   ',
        'source': 123,
        'language': '',
        'length': 'giant',
        'sort': 'random',
      });
      expect(parsed, const PoemFilterState());
    });

    test('sanitizeLanguages drops disabled language', () {
      const state = PoemFilterState(language: 'ru');
      expect(state.sanitizeLanguages(const ['ru', 'en']).language, 'ru');
      expect(state.sanitizeLanguages(const ['en']).language, isNull);
    });
  });

  group('PoemFilterPreset model helpers', () {
    test('JSON round-trip and defensive parsing', () {
      const preset = PoemFilterPreset(
        id: 'custom_1',
        customName: 'Short Pushkin',
        iconKey: 'star',
        filters: PoemFilterState(
          author: 'Alexander Pushkin',
          length: PoemLengthFilter.short,
        ),
        query: 'winter',
        hidden: true,
      );
      final restored = PoemFilterPreset.fromJson(preset.toJson());
      expect(restored, preset);
      expect(PoemFilterPreset.fromJson(const {'id': '   '}), isNull);
      expect(PoemFilterPreset.fromJson(const {}), isNull);

      final fallbackIcon = PoemFilterPreset.fromJson(const {
        'id': 'builtin_due',
        'builtIn': 'due',
        'iconKey': 'missing',
      });
      expect(fallbackIcon?.iconKey, 'schedule');
      expect(fallbackIcon?.isBuiltIn, isTrue);
    });

    test(
      'mergeStoredFilterPresets deduplicates and appends missing built-ins',
      () {
        const custom = PoemFilterPreset(
          id: 'custom_a',
          customName: 'Custom',
          iconKey: 'bookmark',
          filters: PoemFilterState(source: PoemSourceFilter.my),
        );
        final renamedDue = kDefaultFilterPresets[2].copyWith(
          customName: 'Review',
        );
        final merged = mergeStoredFilterPresets([
          renamedDue,
          renamedDue,
          custom,
        ]);
        expect(merged.first.id, BuiltInFilterPreset.due.id);
        expect(merged.first.customName, 'Review');
        expect(merged[1], custom);
        expect(merged.length, kDefaultFilterPresets.length + 1);
        expect(mergeStoredFilterPresets(const []), kDefaultFilterPresets);
      },
    );

    test('resolveActiveFilterPreset prefers saved-query match', () {
      const savedSearch = PoemFilterPreset(
        id: 'custom_winter',
        customName: 'Winter Search',
        iconKey: 'search',
        filters: PoemFilterState(),
        query: 'winter',
      );
      final presets = [...kDefaultFilterPresets, savedSearch];

      final matchedWithQuery = resolveActiveFilterPreset(
        presets: presets,
        currentFilters: const PoemFilterState(),
        currentQuery: 'winter',
        activeLanguages: const ['en'],
      );
      expect(matchedWithQuery?.id, 'custom_winter');

      final matchedWithoutQuery = resolveActiveFilterPreset(
        presets: presets,
        currentFilters: const PoemFilterState(),
        currentQuery: 'other',
        activeLanguages: const ['en'],
      );
      expect(matchedWithoutQuery?.id, BuiltInFilterPreset.all.id);
    });
  });

  group('AppPreferencesCubit filter presets', () {
    test(
      'supports CRUD, hide/show, reorder, startup pin, and restore defaults',
      () async {
        final prefsCubit = AppPreferencesCubit();
        await prefsCubit.load();
        expect(prefsCubit.state.filterPresets, kDefaultFilterPresets);
        expect(prefsCubit.state.startupPresetId, isNull);

        // Save a custom preset and pin it as startup.
        const custom = PoemFilterPreset(
          id: 'custom_1',
          customName: 'Short En',
          iconKey: 'bolt',
          filters: PoemFilterState(length: PoemLengthFilter.short),
        );
        await prefsCubit.saveFilterPreset(custom, setAsStartup: true);
        expect(prefsCubit.state.filterPresets.last, custom);
        expect(prefsCubit.state.startupPresetId, 'custom_1');

        // Reorder custom_1 from index 6 to index 1 (post-removal semantics).
        await prefsCubit.reorderFilterPresets(6, 1);
        expect(prefsCubit.state.filterPresets[1].id, 'custom_1');

        // Hiding a built-in keeps it in list with hidden: true; deleting custom
        // removes it.
        await prefsCubit.setStartupPresetId(BuiltInFilterPreset.due.id);
        expect(prefsCubit.state.startupPresetId, BuiltInFilterPreset.due.id);
        await prefsCubit.deleteFilterPreset(BuiltInFilterPreset.due.id);
        final hiddenDue = prefsCubit.state.filterPresets.firstWhere(
          (p) => p.id == BuiltInFilterPreset.due.id,
        );
        expect(hiddenDue.hidden, isTrue);
        expect(prefsCubit.state.startupPresetId, isNull);

        // Rename a built-in and verify persistence across reload.
        final renamedAll = kDefaultFilterPresets.first.copyWith(
          customName: 'Everything',
        );
        await prefsCubit.saveFilterPreset(renamedAll);
        await prefsCubit.setFilterPresetHidden(
          BuiltInFilterPreset.due.id,
          hidden: false,
        );

        final reloaded = AppPreferencesCubit();
        await reloaded.load();
        expect(reloaded.state.filterPresets[1].id, 'custom_1');
        expect(
          reloaded.state.filterPresets
              .firstWhere((p) => p.id == BuiltInFilterPreset.all.id)
              .customName,
          'Everything',
        );

        // Restore defaults resets built-ins at front and preserves custom_1.
        await reloaded.restoreDefaultFilterPresets();
        expect(
          reloaded.state.filterPresets
              .take(kDefaultFilterPresets.length)
              .toList(),
          kDefaultFilterPresets,
        );
        expect(
          reloaded.state.filterPresets.any((p) => p.id == 'custom_1'),
          isTrue,
        );
        expect(reloaded.state.startupPresetId, isNull);

        // Delete custom preset removes it completely.
        await reloaded.deleteFilterPreset('custom_1');
        expect(
          reloaded.state.filterPresets.any((p) => p.id == 'custom_1'),
          isFalse,
        );
        await prefsCubit.close();
        await reloaded.close();
      },
    );
  });

  group('GitHubFilterBar widget', () {
    testWidgets(
      'shows compact Status chip when neutral and Save when enabled',
      (tester) async {
        var current = const PoemFilterState(
          status: PoemStatusFilter.due,
        );
        var saveCalls = 0;

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => GitHubFilterBar(
                  filters: current,
                  defaultFilters: const PoemFilterState(),
                  activeLanguages: const ['en'],
                  onChanged: (next) => setState(() => current = next),
                  onSavePreset: () => saveCalls++,
                ),
              ),
            ),
          ),
        );

        expect(find.text('Status: Due'), findsOneWidget);
        final saveChip = find.byKey(const ValueKey('filter-chip-save'));
        expect(saveChip, findsOneWidget);
        await tester.ensureVisible(saveChip);
        await tester.pumpAndSettle();
        await tester.tap(saveChip);
        expect(saveCalls, 1);

        final resetChip = find.byKey(const ValueKey('filter-chip-reset'));
        await tester.ensureVisible(resetChip);
        await tester.pumpAndSettle();
        await tester.tap(resetChip);
        await tester.pumpAndSettle();
        expect(current, const PoemFilterState());
        expect(find.text('Status'), findsOneWidget);
        expect(find.text('Status: All'), findsNothing);
      },
    );
  });

  group('HomePage filter presets', () {
    testWidgets(
      'empty study falls back to All; explicit startup preset overrides',
      (tester) async {
        final seed = await _seedTestData();
        addTearDown(seed.db.close);
        addTearDown(seed.studyDb.close);

        final prefs = AppPreferencesCubit();
        await prefs.load();
        addTearDown(prefs.close);

        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'en', languages: ['en']),
            poetry: seed.poetry,
            study: seed.study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();

        // All 5 built-in presets are present.
        for (final preset in kDefaultFilterPresets) {
          expect(
            find.byKey(ValueKey('filter-preset-${preset.id}')),
            findsOneWidget,
          );
        }
        // Smart fallback on empty study displays library poems.
        expect(find.text('Winter Morning'), findsOneWidget);
        expect(find.text('The Raven'), findsOneWidget);

        // Pin Mistakes explicitly as startup preset and remount.
        await prefs.setStartupPresetId(BuiltInFilterPreset.mistakes.id);
        await tester.pumpWidget(
          _wrapApp(
            const HomePage(
              key: ValueKey('home-explicit-startup'),
              language: 'en',
              languages: ['en'],
            ),
            poetry: seed.poetry,
            study: seed.study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();
        // Honors explicit startup preset even though study is empty.
        expect(find.text('Winter Morning'), findsNothing);
        expect(find.text('Status: Mistakes'), findsOneWidget);
      },
    );

    testWidgets(
      'Reset clears filters to All keeping query; query-less vs saved-query '
      'presets behave as designed',
      (tester) async {
        final seed = await _seedTestData(enrollPushkin: true);
        addTearDown(seed.db.close);
        addTearDown(seed.studyDb.close);

        final prefs = AppPreferencesCubit();
        await prefs.load();
        await prefs.saveFilterPreset(
          const PoemFilterPreset(
            id: 'custom_raven',
            customName: 'Find Raven',
            iconKey: 'search',
            filters: PoemFilterState(),
            query: 'Raven',
          ),
        );
        addTearDown(prefs.close);

        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'en', languages: ['en']),
            poetry: seed.poetry,
            study: seed.study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();

        // Populated study starts on Due.
        expect(find.text('Status: Due'), findsOneWidget);

        // Type a query and switch to a query-less preset -> query preserved.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Winter',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_in_study')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('home-search-input')),
              )
              .controller
              .text,
          'Winter',
        );

        // Reset clears filters to neutral All while keeping search text.
        await tester.tap(find.byKey(const ValueKey('filter-chip-reset')));
        await tester.pumpAndSettle();
        expect(find.text('Status'), findsOneWidget);
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('home-search-input')),
              )
              .controller
              .text,
          'Winter',
        );

        // Tapping a preset with a saved query fills the search bar.
        final ravenChip = find.byKey(
          const ValueKey('filter-preset-custom_raven'),
        );
        await tester.ensureVisible(ravenChip);
        await tester.tap(ravenChip);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('home-search-input')),
              )
              .controller
              .text,
          'Raven',
        );
      },
    );

    testWidgets(
      'Save button creates new preset, choice sheet updates modified preset, '
      'and manager restores defaults',
      (tester) async {
        final seed = await _seedTestData(enrollPushkin: true);
        addTearDown(seed.db.close);
        addTearDown(seed.studyDb.close);

        final prefs = AppPreferencesCubit();
        await prefs.load();
        addTearDown(prefs.close);

        await tester.pumpWidget(
          _wrapApp(
            const HomePage(language: 'en', languages: ['en']),
            poetry: seed.poetry,
            study: seed.study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();

        // Start on All, type a query -> Save button appears even though All
        // matches filters (because All has no saved query).
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_all')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Prophet',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        final saveBtn = find.byKey(const ValueKey('filter-chip-save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        // Opens editor directly (no overwrite choice for query-less All).
        expect(
          find.byKey(const ValueKey('preset-editor-name')),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const ValueKey('preset-editor-name')),
          'My Prophet',
        );
        await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
        await tester.pumpAndSettle();

        expect(
          prefs.state.filterPresets.any(
            (p) => p.customName == 'My Prophet' && p.query == 'Prophet',
          ),
          isTrue,
        );

        // Modify filters after activating custom preset -> Save opens choice
        // sheet to update existing vs save as new.
        await tester.tap(find.byKey(const ValueKey('filter-chip-source')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-source-library')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('save-preset-update-existing')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('save-preset-update-existing')),
        );
        await tester.pumpAndSettle();
        final updated = prefs.state.filterPresets.firstWhere(
          (p) => p.customName == 'My Prophet',
        );
        expect(updated.filters.source, PoemSourceFilter.library);

        // Open manager dialog, hide a built-in, then restore defaults.
        await tester.tap(
          find.byKey(const ValueKey('filter-presets-manage-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('manage-preset-visibility-builtin_my')),
        );
        await tester.pumpAndSettle();
        expect(
          prefs.state.filterPresets
              .firstWhere((p) => p.id == BuiltInFilterPreset.my.id)
              .hidden,
          isTrue,
        );
        await tester.tap(find.byKey(const ValueKey('manage-presets-restore')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('manage-presets-restore-confirm')),
        );
        await tester.pumpAndSettle();
        expect(
          prefs.state.filterPresets
              .firstWhere((p) => p.id == BuiltInFilterPreset.my.id)
              .hidden,
          isFalse,
        );
        expect(
          prefs.state.filterPresets.any((p) => p.customName == 'My Prophet'),
          isTrue,
        );
      },
    );
  });

  group('AuthorPage filter presets', () {
    testWidgets(
      'shows only compatible author-less presets and saves with scope',
      (tester) async {
        final seed = await _seedTestData(enrollPushkin: true);
        addTearDown(seed.db.close);
        addTearDown(seed.studyDb.close);

        final prefs = AppPreferencesCubit();
        await prefs.load();
        await prefs.saveFilterPreset(
          const PoemFilterPreset(
            id: 'custom_poe_only',
            customName: 'Poe Only',
            iconKey: 'star',
            filters: PoemFilterState(author: 'Edgar Allan Poe'),
          ),
        );
        addTearDown(prefs.close);

        await tester.pumpWidget(
          _wrapApp(
            const AuthorPage(
              authorName: 'Alexander Pushkin',
              activeLanguages: ['en'],
            ),
            poetry: seed.poetry,
            study: seed.study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();

        // Starts on All for Pushkin.
        expect(find.text('Winter Morning'), findsOneWidget);
        expect(find.text('The Prophet'), findsOneWidget);
        expect(find.text('The Raven'), findsNothing);

        // Compatible author-less preset visible; author-scoped preset hidden.
        expect(
          find.byKey(const ValueKey('filter-preset-builtin_in_study')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('filter-preset-custom_poe_only')),
          findsNothing,
        );

        // Apply In study on top of current author.
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_in_study')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Winter Morning'), findsOneWidget);
        expect(find.text('The Prophet'), findsNothing);

        // Save a new preset scoped to this author via editor scope toggle.
        await tester.tap(find.byKey(const ValueKey('filter-chip-source')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('picker-option-source-library')),
        );
        await tester.pumpAndSettle();

        final saveBtn = find.byKey(const ValueKey('filter-chip-save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('preset-editor-name')),
          'Pushkin Lib',
        );
        await tester.tap(find.text('Only Alexander Pushkin'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
        await tester.pumpAndSettle();

        final saved = prefs.state.filterPresets.firstWhere(
          (p) => p.customName == 'Pushkin Lib',
        );
        expect(saved.filters.author, 'Alexander Pushkin');
        expect(saved.filters.status, PoemStatusFilter.inStudy);
        expect(saved.filters.source, PoemSourceFilter.library);
      },
    );
  });
}
