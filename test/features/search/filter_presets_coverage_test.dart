import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide Column, isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_bridge_types.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/models/filter_preset.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/voice/voice_recording_widgets.dart';
import 'package:mneme/features/search/widgets/filter_preset_bar.dart';
import 'package:mneme/features/search/widgets/filter_preset_dialogs.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeWebSessionBridge implements WebSessionBridge {
  _FakeWebSessionBridge(this._raw);

  String? _raw;

  @override
  bool get isEnabled => true;

  @override
  String? read() => _raw;

  @override
  void write(String value) => _raw = value;

  @override
  void setBeforeReloadHandler(VoidCallback? handler) {}

  @override
  void setBusy({required bool busy}) {}
}

Widget _wrap(
  Widget child, {
  PoetryRepository? poetry,
  StudyRepository? study,
  AppPreferencesCubit? prefs,
  WebSessionController? webSession,
}) {
  Widget app = MaterialApp(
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
    if (webSession != null)
      RepositoryProvider<WebSessionController>.value(value: webSession),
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
_seedData({bool enrollWholeDue = false, bool enrollChunks = false}) async {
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
      'contentHash': computePoemContentHash(
        'Frost and sun\nWonderful day\nStill you doze\nDear friend',
      ),
    },
    {
      'id': 2,
      'title': 'The Prophet',
      'author_names': 'Alexander Pushkin',
      'body': 'With spiritual thirst\nI dragged through the desert',
      'year': '1826',
      'alt_titles': null,
      'poemKey': 'ru:prophet',
      'language': 'ru',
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
  if (enrollWholeDue) {
    await study.getOrCreateCard('en:raven');
    await studyDb
        .update(studyDb.studyCards)
        .write(const StudyCardsCompanion(dueMillis: Value(0)));
  }
  if (enrollChunks) {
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

  group('filter_preset.dart and app_preferences.dart edge branches', () {
    test(
      'covers built-in icon fallbacks, custom id label, and id collision',
      () {
        for (final builtIn in BuiltInFilterPreset.values) {
          final parsed = PoemFilterPreset.fromJson({
            'id': builtIn.id,
            'builtIn': builtIn.name,
            'iconKey': 'unknown_icon',
          });
          expect(parsed, isNotNull);
          expect(parsed!.isBuiltIn, isTrue);
        }

        const customNoName = PoemFilterPreset(
          id: 'custom_fallback_label',
          iconKey: 'bookmark',
          filters: PoemFilterState(),
        );
        final enL10n = lookupAppLocalizations(const Locale('en'));
        expect(customNoName.resolveLabel(enL10n), 'custom_fallback_label');

        final first = generateFilterPresetId(timestampMicros: 42);
        final collided = generateFilterPresetId(
          timestampMicros: 42,
          existingIds: {
            first,
            'custom_42_0',
            'custom_42_1',
            'custom_42_2',
            'custom_42_3',
            'custom_42_4',
            'custom_42_5',
            'custom_42_6',
            'custom_42_7',
            'custom_42_8',
            'custom_42_9',
          },
        );
        expect(collided, startsWith('custom_42_'));
        expect(collided, isNot(first));
      },
    );

    test('AppPreferencesCubit handles raw list JSON, malformed JSON, valid '
        'startupPresetId, and clearing startup pin', () async {
      SharedPreferences.setMockInitialValues({
        AppPreferencesCubit.filterPresetsKey: jsonEncode([
          {
            'id': 'custom_raw',
            'customName': 'Raw List',
            'iconKey': 'star',
            'filters': {'status': 'all'},
          },
        ]),
        AppPreferencesCubit.startupPresetIdKey: 'custom_raw',
      });
      final cubit1 = AppPreferencesCubit();
      await cubit1.load();
      expect(cubit1.state.startupPresetId, 'custom_raw');
      await cubit1.setStartupPresetId(null);
      expect(cubit1.state.startupPresetId, isNull);
      await cubit1.close();

      SharedPreferences.setMockInitialValues({
        AppPreferencesCubit.filterPresetsKey: '{not valid json',
      });
      final cubit2 = AppPreferencesCubit();
      await cubit2.load();
      expect(cubit2.state.filterPresets, kDefaultFilterPresets);
      await cubit2.close();
    });

    test('AppPreferencesCubit handles non-list nested JSON presets', () async {
      SharedPreferences.setMockInitialValues({
        AppPreferencesCubit.filterPresetsKey: jsonEncode({'presets': 'bad'}),
      });
      final cubit = AppPreferencesCubit();
      await cubit.load();
      expect(cubit.state.filterPresets, kDefaultFilterPresets);
      await cubit.close();
    });
  });

  group('SearchCubit whole-poem due author filter', () {
    test('skips whole-poem due review when author does not match', () async {
      final seed = await _seedData(enrollWholeDue: true);
      addTearDown(seed.db.close);
      addTearDown(seed.studyDb.close);

      final cubit = SearchCubit(seed.poetry, study: seed.study);
      addTearDown(cubit.close);

      final loadedFuture = cubit.stream
          .where((s) => s is SearchLoaded)
          .cast<SearchLoaded>()
          .first;
      cubit.load(
        query: '',
        activeLanguages: const ['en'],
        filters: const PoemFilterState(
          status: PoemStatusFilter.due,
          author: 'Alexander Pushkin',
        ),
        immediate: true,
      );
      final loaded = await loadedFuture;
      expect(loaded.studyGroups, isEmpty);
    });
  });

  group('FilterPresetBar mobile & desktop actions', () {
    testWidgets(
      'mobile long-press sheet dispatches edit, startup, and remove',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final events = <String>[];
        const custom = PoemFilterPreset(
          id: 'custom_1',
          customName: 'Custom One',
          iconKey: 'bookmark',
          filters: PoemFilterState(source: PoemSourceFilter.my),
        );
        final presets = [kDefaultFilterPresets.first, custom];

        await tester.pumpWidget(
          _wrap(
            Scaffold(
              body: FilterPresetBar(
                presets: presets,
                activePresetId: 'builtin_all',
                startupPresetId: 'custom_1',
                onSelect: (_) {},
                onEdit: (p) => events.add('edit:${p.id}'),
                onToggleStartup: (p) => events.add('startup:${p.id}'),
                onDeleteOrHide: (p) => events.add('remove:${p.id}'),
                onManage: () => events.add('manage'),
              ),
            ),
          ),
        );

        // Edit via long press on custom.
        await tester.longPress(
          find.byKey(const ValueKey('filter-preset-custom_1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('preset-menu-edit')));
        await tester.pumpAndSettle();

        // Startup toggle via long press on built-in.
        await tester.longPress(
          find.byKey(const ValueKey('filter-preset-builtin_all')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('preset-menu-startup')));
        await tester.pumpAndSettle();

        // Remove via long press on built-in (Hide) and custom (Delete).
        await tester.longPress(
          find.byKey(const ValueKey('filter-preset-builtin_all')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('preset-menu-delete-hide')));
        await tester.pumpAndSettle();

        await tester.longPress(
          find.byKey(const ValueKey('filter-preset-custom_1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('preset-menu-delete-hide')));
        await tester.pumpAndSettle();

        expect(events, [
          'edit:custom_1',
          'startup:builtin_all',
          'remove:builtin_all',
          'remove:custom_1',
        ]);
      },
    );

    testWidgets(
      'desktop right-click menu dispatches edit, startup, and remove',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final events = <String>[];
        const custom = PoemFilterPreset(
          id: 'custom_1',
          customName: 'Custom One',
          iconKey: 'bookmark',
          filters: PoemFilterState(source: PoemSourceFilter.my),
        );
        final presets = [kDefaultFilterPresets.first, custom];

        await tester.pumpWidget(
          _wrap(
            Scaffold(
              body: FilterPresetBar(
                presets: presets,
                activePresetId: 'custom_1',
                startupPresetId: 'custom_1',
                onSelect: (_) {},
                onEdit: (p) => events.add('edit:${p.id}'),
                onToggleStartup: (p) => events.add('startup:${p.id}'),
                onDeleteOrHide: (p) => events.add('remove:${p.id}'),
                onManage: () => events.add('manage'),
              ),
            ),
          ),
        );

        Future<void> rightClickChip(String id) async {
          final chip = find.byKey(ValueKey('filter-preset-$id'));
          final center = tester.getCenter(chip);
          final gesture = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await gesture.down(center);
          await gesture.up();
          await tester.pumpAndSettle();
        }

        await rightClickChip('custom_1');
        await tester.tap(find.byKey(const ValueKey('preset-menu-edit')));
        await tester.pumpAndSettle();

        await rightClickChip('custom_1');
        await tester.tap(find.byKey(const ValueKey('preset-menu-startup')));
        await tester.pumpAndSettle();

        await rightClickChip('builtin_all');
        await tester.tap(find.byKey(const ValueKey('preset-menu-delete-hide')));
        await tester.pumpAndSettle();

        await rightClickChip('custom_1');
        await tester.tap(find.byKey(const ValueKey('preset-menu-delete-hide')));
        await tester.pumpAndSettle();

        expect(events, [
          'edit:custom_1',
          'startup:custom_1',
          'remove:builtin_all',
          'remove:custom_1',
        ]);
      },
    );
  });

  group('filter_preset_dialogs & desktop author picker coverage', () {
    testWidgets('desktop author picker + full editor fields + validation', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      FilterPresetEditorResult? saved;
      final builtIn = kDefaultFilterPresets[1];

      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  saved = await showFilterPresetEditor(
                    context: context,
                    activeLanguages: const ['en', 'ru'],
                    existingIds: {builtIn.id},
                    existing: builtIn.copyWith(
                      filters: const PoemFilterState(
                        status: PoemStatusFilter.inStudy,
                        language: 'fr',
                      ),
                    ),
                    loadAuthors: () async => const [
                      AuthorListItem(
                        author: Author(
                          id: 1,
                          name: 'Alexander Pushkin',
                          poemCount: 2,
                        ),
                        language: 'en',
                      ),
                    ],
                  );
                },
                child: const Text('Open Editor'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Editor'));
      await tester.pumpAndSettle();

      // Empty name shows validation error.
      await tester.enterText(
        find.byKey(const ValueKey('preset-editor-name')),
        '',
      );
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();
      expect(find.text('Enter a name'), findsOneWidget);

      // Fill name, select icon, author, dropdowns, query, startup.
      await tester.enterText(
        find.byKey(const ValueKey('preset-editor-name')),
        'Edited Built-In',
      );
      await tester.tap(find.byKey(const ValueKey('preset-icon-star')));
      await tester.pumpAndSettle();

      // Author picker (desktop dialog path in filter_bar.dart).
      await tester.tap(find.byKey(const ValueKey('preset-editor-author')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('author-picker-item-Alexander Pushkin')),
      );
      await tester.pumpAndSettle();

      // Change status, source, language, length, sort dropdowns.
      await tester.tap(find.byKey(const ValueKey('preset-editor-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mistakes').last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('preset-editor-source')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('My').last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('preset-editor-language')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Русский').last);
      await tester.pumpAndSettle();

      final lengthDd = find.byKey(const ValueKey('preset-editor-length'));
      await tester.ensureVisible(lengthDd);
      await tester.tap(lengthDd);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Short (≤16 lines)').last);
      await tester.pumpAndSettle();

      final sortDd = find.byKey(const ValueKey('preset-editor-sort'));
      await tester.ensureVisible(sortDd);
      await tester.tap(sortDd);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Title A–Z').last);
      await tester.pumpAndSettle();

      final queryCheck = find.byKey(
        const ValueKey('preset-editor-include-query'),
      );
      await tester.ensureVisible(queryCheck);
      await tester.tap(queryCheck);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('preset-editor-query')),
        'frost',
      );

      final startupSwitch = find.byKey(const ValueKey('preset-editor-startup'));
      await tester.ensureVisible(startupSwitch);
      await tester.tap(startupSwitch);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();

      expect(saved, isNotNull);
      expect(saved!.setAsStartup, isTrue);
      expect(saved!.preset.customName, 'Edited Built-In');
      expect(saved!.preset.iconKey, 'star');
      expect(saved!.preset.filters.author, 'Alexander Pushkin');
      expect(saved!.preset.filters.status, PoemStatusFilter.mistakes);
      expect(saved!.preset.filters.source, PoemSourceFilter.my);
      expect(saved!.preset.filters.language, 'ru');
      expect(saved!.preset.filters.length, PoemLengthFilter.short);
      expect(saved!.preset.filters.sort, PoemSortOrder.titleAsc);
      expect(saved!.preset.query, 'frost');

      // Also cover summarizeFilterPreset with all fields set.
      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: Builder(
              builder: (context) => Text(
                summarizeFilterPreset(context, saved!.preset),
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('Alexander Pushkin'), findsOneWidget);
      expect(find.textContaining('«frost»'), findsOneWidget);
    });

    testWidgets('manager dialog without prefsCubit covers add, edit, reorder, '
        'startup, hide/show, delete, and restore', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const custom = PoemFilterPreset(
        id: 'custom_local',
        customName: 'Local Custom',
        iconKey: 'bolt',
        filters: PoemFilterState(source: PoemSourceFilter.my),
      );
      final initial = [...kDefaultFilterPresets, custom];

      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showManageFilterPresetsDialog(
                      context: context,
                      activeLanguages: const ['en'],
                      showStudyStatuses: true,
                      initialPresets: initial,
                      initialStartupPresetId: 'builtin_due',
                      callbacks: FilterPresetManagerCallbacks(
                        onSave: (_, {setAsStartup}) async {},
                        onDelete: (_) async {},
                        onSetHidden: (_, {required hidden}) async {},
                        onReorder: (_, _) async {},
                        onSetStartup: (_) async {},
                        onRestoreDefaults: () async {},
                      ),
                    ),
                  );
                },
                child: const Text('Manage'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();

      // Reorder via ReorderableListView callback.
      final listView = tester.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      listView.onReorderItem!(5, 1);
      await tester.pumpAndSettle();

      // Toggle startup pin on builtin_due (off) then on custom_local (on).
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-startup-builtin_due')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-startup-custom_local')),
      );
      await tester.pumpAndSettle();

      // Hide builtin_due (clears startup if matched), then hide custom? No,
      // pin builtin_my then hide builtin_my.
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-startup-builtin_my')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-visibility-builtin_my')),
      );
      await tester.pumpAndSettle();

      // Edit existing preset (custom_local) and turn startup off.
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-startup-custom_local')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-edit-custom_local')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-startup')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();

      // Add new preset with startup ON.
      await tester.tap(find.byKey(const ValueKey('manage-presets-add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('preset-editor-name')),
        'Added One',
      );
      await tester.tap(find.byKey(const ValueKey('preset-editor-startup')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();

      // Delete custom_local.
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-delete-custom_local')),
      );
      await tester.pumpAndSettle();

      // Restore defaults.
      await tester.tap(find.byKey(const ValueKey('manage-presets-restore')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-presets-restore-confirm')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('manage-presets-sheet')),
        findsOneWidget,
      );
    });
  });

  group('HomePage & AuthorPage local fallback + startup edge cases', () {
    testWidgets('HomePage local fallback CRUD without AppPreferencesCubit '
        'covers edit, toggleStartup, hide, manage, reorder, restore', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final seed = await _seedData(enrollChunks: true);
      addTearDown(seed.db.close);
      addTearDown(seed.studyDb.close);

      await tester.pumpWidget(
        _wrap(
          const HomePage(language: 'en', languages: ['en']),
          poetry: seed.poetry,
          study: seed.study,
        ),
      );
      await tester.pumpAndSettle();

      // Create a custom local preset via Save button (with query).
      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'Winter',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final saveBtn = find.byKey(const ValueKey('filter-chip-save'));
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('preset-editor-name')),
        'Local Winter',
      );
      final startupToggle = find.byKey(const ValueKey('preset-editor-startup'));
      await tester.ensureVisible(startupToggle);
      await tester.tap(startupToggle);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();

      // Long-press built-in to toggle startup, edit, and hide.
      final myChip = find.byKey(const ValueKey('filter-preset-builtin_my'));
      await tester.ensureVisible(myChip);
      await tester.pumpAndSettle();
      await tester.longPress(myChip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-menu-startup')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(myChip);
      await tester.pumpAndSettle();
      await tester.longPress(myChip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-menu-edit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(myChip);
      await tester.pumpAndSettle();
      await tester.longPress(myChip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-menu-delete-hide')));
      await tester.pumpAndSettle();

      // Open manager -> unhide, reorder, delete custom, restore defaults.
      await tester.tap(
        find.byKey(const ValueKey('filter-presets-manage-button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-visibility-builtin_my')),
      );
      await tester.pumpAndSettle();
      final listView = tester.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      listView.onReorderItem!(5, 1);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-startup-builtin_all')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('manage-presets-restore')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-presets-restore-confirm')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('manage-presets-sheet')),
        findsOneWidget,
      );
    });

    testWidgets('HomePage initState handles explicit startup query, smart '
        'default query, and invalid web session enum fallbacks', (
      tester,
    ) async {
      final seed = await _seedData(enrollChunks: true);
      addTearDown(seed.db.close);
      addTearDown(seed.studyDb.close);

      // 1) Explicit startup preset with query.
      final prefs1 = AppPreferencesCubit();
      await prefs1.load();
      await prefs1.saveFilterPreset(
        const PoemFilterPreset(
          id: 'custom_start_q',
          customName: 'Start Raven',
          iconKey: 'search',
          filters: PoemFilterState(),
          query: 'Raven',
        ),
        setAsStartup: true,
      );
      addTearDown(prefs1.close);

      await tester.pumpWidget(
        _wrap(
          const HomePage(
            key: ValueKey('explicit-q'),
            language: 'en',
            languages: ['en'],
          ),
          poetry: seed.poetry,
          study: seed.study,
          prefs: prefs1,
        ),
      );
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

      // 2) Smart default preset (due hidden, first visible has query).
      SharedPreferences.setMockInitialValues({});
      final prefs2 = AppPreferencesCubit();
      await prefs2.load();
      await prefs2.setFilterPresetHidden(
        BuiltInFilterPreset.due.id,
        hidden: true,
      );
      await prefs2.saveFilterPreset(
        kDefaultFilterPresets.first.copyWith(query: 'Winter'),
      );
      addTearDown(prefs2.close);

      await tester.pumpWidget(
        _wrap(
          const HomePage(
            key: ValueKey('smart-q'),
            language: 'en',
            languages: ['en'],
          ),
          poetry: seed.poetry,
          study: seed.study,
          prefs: prefs2,
        ),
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

      // 3) Invalid web session enum fields fall back defensively.
      final webSession = WebSessionController(
        bridge: _FakeWebSessionBridge(
          const WebSessionState(
            home: HomeSessionState(
              statusFilter: 'bogus_status',
              sourceFilter: 'bogus_source',
              lengthFilter: 'bogus_length',
              sortOrder: 'bogus_sort',
            ),
          ).encode(),
        ),
      );
      await tester.pumpWidget(
        _wrap(
          const HomePage(
            key: ValueKey('bad-session'),
            language: 'en',
            languages: ['en'],
          ),
          poetry: seed.poetry,
          study: seed.study,
          webSession: webSession,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Status'), findsOneWidget);
    });

    testWidgets('AuthorPage applies saved-query + language-switch preset and '
        'saves locally without AppPreferencesCubit', (tester) async {
      final seed = await _seedData(enrollChunks: true);
      addTearDown(seed.db.close);
      addTearDown(seed.studyDb.close);

      final prefs = AppPreferencesCubit();
      await prefs.load();
      await prefs.saveFilterPreset(
        const PoemFilterPreset(
          id: 'custom_ru_q',
          customName: 'Ru Prophet',
          iconKey: 'translate',
          filters: PoemFilterState(language: 'ru'),
          query: 'Prophet',
        ),
      );
      addTearDown(prefs.close);

      String? notifiedQuery;
      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: AuthorView(
              authorName: 'Alexander Pushkin',
              activeLanguages: const ['en', 'ru'],
              onQueryChanged: (q) => notifiedQuery = q,
            ),
          ),
          poetry: seed.poetry,
          study: seed.study,
          prefs: prefs,
        ),
      );
      await tester.pumpAndSettle();
      final customPresetTab = find.byKey(
        const ValueKey('filter-preset-custom_ru_q'),
      );
      await tester.ensureVisible(customPresetTab);
      await tester.pumpAndSettle();
      await tester.tap(customPresetTab);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<VoiceSearchBar>(
              find.byKey(const ValueKey('author-search-input')),
            )
            .controller
            .text,
        'Prophet',
      );
      expect(notifiedQuery, 'Prophet');

      // Without AppPreferencesCubit: saves locally and updates preset bar.
      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: AuthorView(
              key: const ValueKey('author-no-prefs'),
              authorName: 'Alexander Pushkin',
              activeLanguages: const ['en', 'ru'],
              onQueryChanged: (q) => notifiedQuery = q,
            ),
          ),
          poetry: seed.poetry,
          study: seed.study,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('author-search-input')),
        'Morning',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final saveBtn = find.byKey(const ValueKey('filter-chip-save'));
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('preset-editor-name')),
        'Morning Local',
      );
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();
      expect(find.text('Morning Local'), findsOneWidget);
    });
  });

  group('final 100% coverage branches', () {
    testWidgets('covers dialog cancel/close, SaveAsNew choice, clear author '
        'and language, lockedAuthor scope, and manager cancel/startup clears', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SaveFilterChoice? choice;
      FilterPresetEditorResult? editorResult;

      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: Column(
              children: [
                Builder(
                  builder: (context) => TextButton(
                    onPressed: () async {
                      choice = await showSaveFilterChoiceSheet(
                        context: context,
                        existingPresetName: 'Due',
                      );
                    },
                    child: const Text('Choice'),
                  ),
                ),
                Builder(
                  builder: (context) => TextButton(
                    onPressed: () async {
                      editorResult = await showFilterPresetEditor(
                        context: context,
                        activeLanguages: const ['en', 'ru'],
                        existingIds: const {'custom_a'},
                        existing: const PoemFilterPreset(
                          id: 'custom_a',
                          customName: 'Clear Me',
                          iconKey: 'star',
                          filters: PoemFilterState(
                            author: 'Alexander Pushkin',
                            language: 'ru',
                          ),
                        ),
                        loadAuthors: () async => const [
                          AuthorListItem(
                            author: Author(
                              id: 1,
                              name: 'Alexander Pushkin',
                              poemCount: 2,
                            ),
                            language: 'en',
                          ),
                        ],
                      );
                    },
                    child: const Text('EditClear'),
                  ),
                ),
                Builder(
                  builder: (context) => TextButton(
                    onPressed: () async {
                      await showFilterPresetEditor(
                        context: context,
                        activeLanguages: const ['en'],
                        existingIds: const {'custom_locked'},
                        lockedAuthor: 'Alexander Pushkin',
                        existing: const PoemFilterPreset(
                          id: 'custom_locked',
                          customName: 'Locked Pushkin',
                          iconKey: 'bookmark',
                          filters: PoemFilterState(author: 'Alexander Pushkin'),
                        ),
                      );
                    },
                    child: const Text('EditLocked'),
                  ),
                ),
                Builder(
                  builder: (context) => TextButton(
                    onPressed: () {
                      unawaited(
                        showManageFilterPresetsDialog(
                          context: context,
                          activeLanguages: const ['en'],
                          showStudyStatuses: true,
                          initialPresets: const [
                            ...kDefaultFilterPresets,
                            PoemFilterPreset(
                              id: 'custom_pin',
                              customName: 'Pinned Custom',
                              iconKey: 'bolt',
                              filters: PoemFilterState(
                                source: PoemSourceFilter.my,
                              ),
                            ),
                          ],
                          initialStartupPresetId: 'custom_pin',
                          callbacks: FilterPresetManagerCallbacks(
                            onSave: (_, {setAsStartup}) async {},
                            onDelete: (_) async {},
                            onSetHidden: (_, {required hidden}) async {},
                            onReorder: (_, _) async {},
                            onSetStartup: (_) async {},
                            onRestoreDefaults: () async {},
                          ),
                        ),
                      );
                    },
                    child: const Text('ManagePin'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // Choice sheet -> Save as new.
      await tester.tap(find.text('Choice'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-preset-as-new')));
      await tester.pumpAndSettle();
      expect(choice, SaveFilterChoice.saveAsNew);

      // Editor -> clear author & language, then Save.
      await tester.tap(find.text('EditClear'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-author')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('author-picker-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-language')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();
      expect(editorResult?.preset.filters.author, isNull);
      expect(editorResult?.preset.filters.language, isNull);

      // Editor with lockedAuthor -> Cancel button.
      await tester.tap(find.text('EditLocked'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Manager -> edit pinned custom (keep startup ON), delete pinned custom
      // (clears _localStartupId), cancel restore, close with X button.
      await tester.tap(find.text('ManagePin'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-edit-custom_pin')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-delete-custom_pin')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('manage-presets-restore')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
    });

    testWidgets('covers HomePage local startup-clear/delete/hide and prefs '
        'delete/reorder/startup + loadAuthors callbacks + OpenExisting import', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final seed = await _seedData(enrollChunks: true);
      addTearDown(seed.db.close);
      addTearDown(seed.studyDb.close);

      // A) HomePage WITH AppPreferencesCubit: cover delete, reorder,
      // setStartup, and author-picker loadAuthors callbacks in Save/Edit/Manage.
      final prefs = AppPreferencesCubit();
      await prefs.load();
      await prefs.saveFilterPreset(
        const PoemFilterPreset(
          id: 'custom_home_p',
          customName: 'Home P',
          iconKey: 'star',
          filters: PoemFilterState(source: PoemSourceFilter.my),
        ),
      );
      addTearDown(prefs.close);

      await tester.pumpWidget(
        _wrap(
          const HomePage(
            key: ValueKey('home-with-prefs-cov'),
            language: 'en',
            languages: ['en'],
          ),
          poetry: seed.poetry,
          study: seed.study,
          prefs: prefs,
        ),
      );
      await tester.pumpAndSettle();

      // Long-press custom_home_p -> toggle startup, edit (pick author!),
      // then delete.
      final customChip = find.byKey(
        const ValueKey('filter-preset-custom_home_p'),
      );
      await tester.ensureVisible(customChip);
      await tester.pumpAndSettle();
      await tester.longPress(customChip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-menu-startup')));
      await tester.pumpAndSettle();
      expect(prefs.state.startupPresetId, 'custom_home_p');

      await tester.ensureVisible(customChip);
      await tester.pumpAndSettle();
      await tester.longPress(customChip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-menu-edit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-author')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('author-picker-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();

      // Save button -> loadAuthors callback.
      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'Frost',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final saveBtn = find.byKey(const ValueKey('filter-chip-save'));
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-author')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('author-picker-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Manage -> reorder, add (loadAuthors callback), close, delete custom.
      await tester.tap(
        find.byKey(const ValueKey('filter-presets-manage-button')),
      );
      await tester.pumpAndSettle();
      final listView = tester.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      listView.onReorderItem!(5, 1);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('manage-presets-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-author')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('author-picker-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close).last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(customChip);
      await tester.pumpAndSettle();
      await tester.longPress(customChip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-menu-delete-hide')));
      await tester.pumpAndSettle();
      expect(
        prefs.state.filterPresets.any((p) => p.id == 'custom_home_p'),
        isFalse,
      );

      // Import duplicate corpus poem -> Open existing covers isMyWork == false.
      await tester.tap(find.byKey(const ValueKey('home-import-button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('import-title-field')),
        'Winter Morning',
      );
      await tester.enterText(
        find.byKey(const ValueKey('import-author-field')),
        'Alexander Pushkin',
      );
      await tester.enterText(
        find.byKey(const ValueKey('import-body-field')),
        'Frost and sun\nWonderful day\nStill you doze\nDear friend',
      );
      final importSave = find.byKey(const ValueKey('import-save-button'));
      await tester.ensureVisible(importSave);
      await tester.tap(importSave);
      await tester.pumpAndSettle();
      final openExisting = find.byKey(
        const ValueKey('import-duplicate-open'),
      );
      expect(openExisting, findsOneWidget);
      await tester.tap(openExisting);
      await tester.pumpAndSettle();

      // B) HomePage WITHOUT AppPreferencesCubit: create local custom preset
      // with startup ON, edit it turning startup OFF (580-581), then pin and
      // hide builtin_my via manager (621), then delete custom (601).
      await tester.pumpWidget(
        _wrap(
          const HomePage(
            key: ValueKey('home-no-prefs-cov2'),
            language: 'en',
            languages: ['en'],
          ),
          poetry: seed.poetry,
          study: seed.study,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'Raven',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final saveBtn2 = find.byKey(const ValueKey('filter-chip-save'));
      await tester.ensureVisible(saveBtn2);
      await tester.tap(saveBtn2);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('preset-editor-name')),
        'Local Pin',
      );
      final stSwitch = find.byKey(const ValueKey('preset-editor-startup'));
      await tester.ensureVisible(stSwitch);
      await tester.tap(stSwitch);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();

      // Edit Local Pin -> turn startup OFF (hits line 580-581).
      await tester.tap(
        find.byKey(const ValueKey('filter-presets-manage-button')),
      );
      await tester.pumpAndSettle();
      final editCustom = find
          .descendant(
            of: find.byKey(const ValueKey('manage-presets-sheet')),
            matching: find.byIcon(Icons.edit_outlined),
          )
          .last;
      await tester.ensureVisible(editCustom);
      await tester.tap(editCustom);
      await tester.pumpAndSettle();
      final stSwitch2 = find.byKey(const ValueKey('preset-editor-startup'));
      await tester.ensureVisible(stSwitch2);
      await tester.tap(stSwitch2);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
      await tester.pumpAndSettle();

      // Pin builtin_my then hide builtin_my via manager (hits line 621).
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-startup-builtin_my')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('manage-preset-visibility-builtin_my')),
      );
      await tester.pumpAndSettle();

      // Delete Local Pin via manager (hits line 601).
      final delCustom = find
          .descendant(
            of: find.byKey(const ValueKey('manage-presets-sheet')),
            matching: find.byIcon(Icons.delete_outline),
          )
          .last;
      await tester.ensureVisible(delCustom);
      await tester.tap(delCustom);
      await tester.pumpAndSettle();
    });
  });

  group('unified search feed, recent tab, and offline filter coverage', () {
    test('PoemFilterState and HomeSessionState persist offlineOnly', () {
      const state = PoemFilterState(offlineOnly: true);
      expect(state.restrictsLibrary, isTrue);
      expect(state.copyWith(offlineOnly: false).offlineOnly, isFalse);
      expect(PoemFilterState.fromJson(state.toJson()), state);
      expect(
        PoemFilterState.fromJson(const {'offlineOnly': 'yes'}).offlineOnly,
        isFalse,
      );
      expect(state.hashCode, const PoemFilterState(offlineOnly: true).hashCode);

      const session = HomeSessionState(offlineOnly: true);
      expect(session.toJson()['offlineOnly'], isTrue);
      expect(HomeSessionState.fromJson(session.toJson()), session);
      expect(session.copyWith(offlineOnly: false).offlineOnly, isFalse);
      expect(
        session.hashCode,
        const HomeSessionState(offlineOnly: true).hashCode,
      );
    });

    test(
      'PoetryRepository offlineOnly helpers and SearchCubit recent/offline '
      'branches',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(() async {
          await studyDb.close();
          await db.close();
        });

        await db.batchInsertAuthors([
          {'id': 1, 'name': 'Offline Poet', 'poem_count': 2},
          {'id': 2, 'name': 'Cloud Poet', 'poem_count': 1},
        ]);
        await db.batchInsertPoems([
          {
            'id': 1,
            'title': 'Alpha Local',
            'author_names': 'Offline Poet',
            'body': 'Sun shines bright\nMorning light',
            'year': '1820',
            'alt_titles': null,
            'poemKey': 'en:local1',
            'language': 'en',
            'contentHash': 'a'.padLeft(64, '0'),
            'body_downloaded': 1,
            'popularity': 10,
          },
          {
            'id': 2,
            'title': 'Beta Local',
            'author_names': 'Offline Poet',
            'body': 'Moon glows soft\nNight aloft',
            'year': '1830',
            'alt_titles': null,
            'poemKey': 'en:local2',
            'language': 'en',
            'contentHash': 'b'.padLeft(64, '0'),
            'body_downloaded': 1,
            'popularity': 20,
          },
          {
            'id': 3,
            'title': 'Gamma Cloud',
            'author_names': 'Cloud Poet',
            'body': '',
            'year': '1840',
            'alt_titles': null,
            'poemKey': 'en:cloud1',
            'language': 'en',
            'contentHash': 'c'.padLeft(64, '0'),
            'body_downloaded': 0,
            'popularity': 30,
          },
          {
            'id': 4,
            'title': 'Delta Ru Local',
            'author_names': 'Offline Poet',
            'body': 'Тихая ночь\nЯсный свет',
            'year': '1850',
            'alt_titles': null,
            'poemKey': 'ru:local4',
            'language': 'ru',
            'contentHash': 'd'.padLeft(64, '0'),
            'body_downloaded': 1,
            'popularity': 5,
          },
        ]);
        await db.batchInsertPoemAuthors([
          {'poem_id': 1, 'author_id': 1},
          {'poem_id': 2, 'author_id': 1},
          {'poem_id': 3, 'author_id': 2},
          {'poem_id': 4, 'author_id': 1},
        ]);

        final poetry = PoetryRepository(db, userPoemsDb: studyDb);
        final study = StudyRepository(studyDb);

        expect(await poetry.hasUndownloadedPoems(const []), isTrue);
        expect(await poetry.hasUndownloadedPoems(const ['en']), isTrue);

        final sortOffline = await poetry.getPoemSortEntries(
          const ['en'],
          offlineOnly: true,
        );
        expect(
          sortOffline.map((e) => e.poemKey),
          ['en:local1', 'en:local2', 'ru:local4'],
        );

        final browseOffline = await poetry.getDefaultBrowseKeys(
          const ['en'],
          limit: 10,
          offlineOnly: true,
        );
        expect(browseOffline.keys, ['en:local2', 'en:local1', 'ru:local4']);

        // Record recents: missing key, local1, cloud1, ru:local4, local2.
        await study.recordRecentPoem(
          poemKey: 'en:missing',
          poemId: 999,
          title: 'Missing',
          authorNames: 'Nobody',
          language: 'en',
          openedAt: DateTime.fromMillisecondsSinceEpoch(10, isUtc: true),
        );
        await study.recordRecentPoem(
          poemKey: 'en:local1',
          poemId: 1,
          title: 'Alpha Local',
          authorNames: 'Offline Poet',
          language: 'en',
          openedAt: DateTime.fromMillisecondsSinceEpoch(20, isUtc: true),
        );
        await study.recordRecentPoem(
          poemKey: 'en:cloud1',
          poemId: 3,
          title: 'Gamma Cloud',
          authorNames: 'Cloud Poet',
          language: 'en',
          openedAt: DateTime.fromMillisecondsSinceEpoch(30, isUtc: true),
        );
        await study.recordRecentPoem(
          poemKey: 'ru:local4',
          poemId: 4,
          title: 'Delta Ru Local',
          authorNames: 'Offline Poet',
          language: 'ru',
          openedAt: DateTime.fromMillisecondsSinceEpoch(40, isUtc: true),
        );
        await study.recordRecentPoem(
          poemKey: 'en:local2',
          poemId: 2,
          title: 'Beta Local',
          authorNames: 'Offline Poet',
          language: 'en',
          openedAt: DateTime.fromMillisecondsSinceEpoch(50, isUtc: true),
        );

        // Enroll en:local1 chunks (for recent chunk filter) and en:cloud1
        // whole due (for offlineOnly skip).
        await study.addPoemToStudy(
          poemKey: 'en:local1',
          poemBody: 'Sun shines bright\nMorning light',
        );
        await study.getOrCreateCard('en:cloud1');
        await studyDb
            .update(studyDb.studyCards)
            .write(const StudyCardsCompanion(dueMillis: Value(0)));
        await study.addPoemToStudy(
          poemKey: 'en:local2',
          poemBody: 'Moon glows soft\nNight aloft',
        );

        final cubit = SearchCubit(poetry, study: study);
        addTearDown(cubit.close);

        // Recent default order preserves recency (en:local2 before en:local1).
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.recent),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        var loaded = cubit.state as SearchLoaded;
        expect(loaded.hasCloudPoems, isTrue);
        expect(
          loaded.poems.map((p) => p.poemKey).toList(),
          ['en:local2', 'en:cloud1', 'en:local1'],
        );

        // Recent with non-default sort, source, author, length, offlineOnly.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.recent,
            source: PoemSourceFilter.library,
            author: 'Offline Poet',
            length: PoemLengthFilter.short,
            sort: PoemSortOrder.titleAsc,
            offlineOnly: true,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(
          loaded.poems.map((p) => p.poemKey).toList(),
          ['en:local1', 'en:local2'],
        );

        // Recent search with chunk match + non-recent chunk skipped.
        await study.addPoemToStudy(
          poemKey: 'en:not_recent',
          poemBody: 'Sun appears here too',
        );
        cubit.load(
          query: 'Sun',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(status: PoemStatusFilter.recent),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(loaded.poems.map((p) => p.poemKey), ['en:local1']);

        // Recent with source=my skips library recent rows.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.recent,
            source: PoemSourceFilter.my,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(loaded.poems, isEmpty);

        // Recent with wrong author skips unmatched rows.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.recent,
            author: 'Cloud Poet',
            length: PoemLengthFilter.long,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(loaded.poems, isEmpty);

        // Offline browse + sort + length + due chunk queue.
        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(offlineOnly: true),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(
          loaded.poems.map((p) => p.poemKey),
          ['en:local2', 'en:local1', 'ru:local4'],
        );

        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            offlineOnly: true,
            sort: PoemSortOrder.titleAsc,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(
          loaded.poems.map((p) => p.poemKey),
          ['en:local1', 'en:local2', 'ru:local4'],
        );

        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            offlineOnly: true,
            length: PoemLengthFilter.short,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(
          loaded.poems.map((p) => p.poemKey),
          ['en:local2', 'en:local1', 'ru:local4'],
        );

        cubit.load(
          query: '',
          activeLanguages: const ['en'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.due,
            offlineOnly: true,
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(
          loaded.studyGroups.any((g) => g.poemKey == 'en:cloud1'),
          isFalse,
        );

        // Recent with mismatched language filter inside active languages.
        cubit.load(
          query: '',
          activeLanguages: const ['en', 'ru'],
          filters: const PoemFilterState(
            status: PoemStatusFilter.recent,
            language: 'en',
          ),
          immediate: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        loaded = cubit.state as SearchLoaded;
        expect(
          loaded.poems.every((p) => p.language == 'en'),
          isTrue,
        );

        // All downloaded -> hasUndownloadedPoems returns false.
        await db.customStatement('DELETE FROM poems WHERE body_downloaded = 0');
        expect(await poetry.hasUndownloadedPoems(const []), isFalse);
        expect(await poetry.hasUndownloadedPoems(const ['en']), isFalse);
      },
    );

    testWidgets(
      'HomePage unified search feed expands >3 authors & passages, shows '
      'empty Recent state, and toggles Offline chip + editor switch',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(() async {
          await studyDb.close();
          await db.close();
        });

        await db.batchInsertAuthors([
          for (var i = 1; i <= 4; i++)
            {'id': i, 'name': 'Common Poet $i', 'poem_count': 1},
        ]);
        await db.batchInsertPoems([
          for (var i = 1; i <= 4; i++)
            {
              'id': i,
              'title': 'Common Poem $i',
              'author_names': 'Common Poet $i',
              'body': 'Common verse line $i\nSecond line $i',
              'year': '180$i',
              'alt_titles': null,
              'poemKey': 'en:common:$i',
              'language': 'en',
              'contentHash': '$i'.padLeft(64, '0'),
              'body_downloaded': i == 4 ? 0 : 1,
            },
        ]);
        await db.batchInsertPoemAuthors([
          for (var i = 1; i <= 4; i++) {'poem_id': i, 'author_id': i},
        ]);

        final poetry = PoetryRepository(db, userPoemsDb: studyDb);
        final study = StudyRepository(studyDb);
        for (var i = 1; i <= 4; i++) {
          await study.addPoemToStudy(
            poemKey: 'en:common:$i',
            poemBody: 'Common verse line $i\nSecond line $i',
          );
        }

        final prefs = AppPreferencesCubit();
        await prefs.load();

        await tester.pumpWidget(
          _wrap(
            const HomePage(language: 'en', languages: ['en']),
            poetry: poetry,
            study: study,
            prefs: prefs,
          ),
        );
        await tester.pumpAndSettle();

        // Empty Recent tab shows history empty state + Show all returns to All.
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_recent')),
        );
        await tester.pumpAndSettle();
        expect(find.text('No recent poems yet'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('study-empty-import-button')),
        );
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-empty-show-all')));
        await tester.pumpAndSettle();

        // Offline chip is visible because poem 4 is cloud-only; toggle it on.
        final offlineChip = find.byKey(const ValueKey('filter-chip-offline'));
        await tester.ensureVisible(offlineChip);
        await tester.tap(offlineChip);
        await tester.pumpAndSettle();

        // Open preset editor via Save button and toggle Offline only switch.
        final saveChip = find.byKey(const ValueKey('filter-chip-save'));
        await tester.ensureVisible(saveChip);
        await tester.tap(saveChip);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('save-preset-as-new')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('preset-editor-name')),
          'Local Only',
        );
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        final offlineSwitch = find.byKey(
          const ValueKey('preset-editor-offline'),
        );
        await tester.ensureVisible(offlineSwitch);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(offlineSwitch).value, isTrue);
        await tester.tap(offlineSwitch);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(offlineSwitch).value, isFalse);
        await tester.tap(offlineSwitch);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(offlineSwitch).value, isTrue);
        await tester.tap(find.byKey(const ValueKey('preset-editor-save')));
        await tester.pumpAndSettle();

        // Verify summarizeFilterPreset includes Offline only.
        final managerBtn = find.byKey(
          const ValueKey('filter-presets-manage-button'),
        );
        await tester.tap(managerBtn);
        await tester.pumpAndSettle();
        final offlineSummary = find.textContaining('Offline only');
        await tester.scrollUntilVisible(
          offlineSummary,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        expect(offlineSummary, findsOneWidget);
        await tester.tap(find.byIcon(Icons.close).last);
        await tester.pumpAndSettle();

        // Turn offline filter back off so all 4 authors & 4 study groups match.
        await tester.ensureVisible(offlineChip);
        await tester.tap(offlineChip);
        await tester.pumpAndSettle();

        // Unified search feed shows >3 authors & >3 passages with Show all.
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Common',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('search-section-authors')),
          findsOneWidget,
        );
        final showAllAuthors = find.byKey(
          const ValueKey('search-section-authors-show-all'),
        );
        await tester.scrollUntilVisible(
          showAllAuthors,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(showAllAuthors);
        await tester.pumpAndSettle();

        final showAllPassages = find.byKey(
          const ValueKey('search-section-passages-show-all'),
        );
        await tester.scrollUntilVisible(
          showAllPassages,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(showAllPassages);
        await tester.pumpAndSettle();
      },
    );
  });
}
