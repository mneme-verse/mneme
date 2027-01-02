import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_search_dock.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRecitationDriver implements RecitationDriver {
  @override
  List<TimedToken> get lastTokens => const [];

  @override
  bool get isFinalTranscript => false;

  @override
  Future<AcousticRescoreResult?> rescoreSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async => null;

  @override
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async => null;

  @override
  FutureOr<void> Function(String text) onTranscript = (_) {};

  @override
  void Function(Object error) onError = (_) {};

  @override
  void Function(TranscribePrepareProgress? progress)? onPrepareProgress;

  @override
  void Function(double level)? onAudioLevel;

  @override
  String notificationText = '';

  @override
  String get modelPath => '/tmp/fake-model';

  @override
  String? get vadModelPath => null;

  @override
  String? get language => 'en';

  @override
  RecordedAudio? get lastRecording => null;

  bool listening = false;
  bool stopCalled = false;
  bool startShouldFail = false;

  @override
  bool get isListening => listening;

  @override
  bool get isPreparing => false;

  @override
  Future<void> start() async {
    if (startShouldFail) {
      throw const TranscribeEngineException('mic boom');
    }
    listening = true;
  }

  @override
  Future<void> stop() async {
    listening = false;
    stopCalled = true;
  }

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> dispose() async {}
}

void main() {
  late AppDatabase db;
  late StudyDatabase studyDb;
  late PoetryRepository poetry;
  late StudyRepository study;
  late AppPreferencesCubit prefsCubit;
  late String longPoemBody;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    studyDb = StudyDatabase(NativeDatabase.memory());
    poetry = PoetryRepository(db, language: 'en');
    study = StudyRepository(studyDb);
    prefsCubit = AppPreferencesCubit(prefs: SharedPreferences.getInstance());

    final lines = <String>[
      for (var i = 1; i <= 40; i++) 'Line $i about gentle dawn and quiet sky',
      'Final lantern glowing bright',
      'Another lantern shines afar',
    ];
    longPoemBody = lines.join('\n');

    await db
        .into(db.authors)
        .insert(
          AuthorsCompanion.insert(name: 'Alexander Pushkin', poemCount: 1),
        );
    await db
        .into(db.poems)
        .insert(
          PoemsCompanion.insert(
            title: 'Winter Lantern',
            authorNames: 'Alexander Pushkin',
            body: longPoemBody,
            poemKey: 'test:en:winter-lantern',
            language: 'en',
            contentHash: 'a' * 64,
          ),
        );
    await db
        .into(db.poemAuthors)
        .insert(
          PoemAuthorsCompanion.insert(poemId: 1, authorId: 1),
        );
  });

  tearDown(() async {
    await prefsCubit.close();
    await studyDb.close();
    await db.close();
  });

  Widget wrap(Widget child) {
    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider<PoetryRepository>.value(value: poetry),
        RepositoryProvider<StudyRepository>.value(value: study),
      ],
      child: BlocProvider<AppPreferencesCubit>.value(
        value: prefsCubit,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: child,
        ),
      ),
    );
  }

  group('No-jump SearchBar alignment', () {
    testWidgets(
      'keeps SearchBar at the exact same vertical top across Home, Author, '
      'and Reader on mobile',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          wrap(const HomePage(language: 'en', languages: ['en'])),
        );
        await tester.pumpAndSettle();
        final homeBarTop = tester
            .getTopLeft(find.byKey(const ValueKey('home-search-input')))
            .dy;
        final switcherTop = tester
            .getTopLeft(find.byKey(const ValueKey('filter-preset-bar')))
            .dy;
        expect(
          homeBarTop,
          lessThan(switcherTop),
          reason: 'SearchBar must sit above FilterPresetBar to avoid jumping',
        );

        await tester.pumpWidget(
          wrap(
            const AuthorPage(
              authorName: 'Alexander Pushkin',
              activeLanguages: ['en'],
            ),
          ),
        );
        await tester.pumpAndSettle();
        final authorBarTop = tester
            .getTopLeft(find.byKey(const ValueKey('author-search-input')))
            .dy;

        await tester.pumpWidget(
          wrap(
            const ReaderPage(
              poemId: 1,
              poemKey: 'test:en:winter-lantern',
              language: 'en',
            ),
          ),
        );
        await tester.pumpAndSettle();
        final readerBarTop = tester
            .getTopLeft(find.byKey(const ValueKey('reader-search-input')))
            .dy;

        expect(authorBarTop, equals(homeBarTop));
        expect(readerBarTop, equals(homeBarTop));
      },
    );
  });

  group('In-poem smart search and scrolling', () {
    testWidgets(
      'highlights matches, shows 1/N counter, wraps prev/next, handles '
      'Enter/Shift+Enter, clears, and auto-scrolls over saved offset',
      (tester) async {
        tester.view.physicalSize = const Size(390, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(
          () =>
              prefsCubit.saveReaderScrollOffset('test:en:winter-lantern', 120),
        );

        await tester.pumpWidget(
          wrap(
            const ReaderPage(
              poemId: 1,
              poemKey: 'test:en:winter-lantern',
              language: 'en',
              initialSearchQuery: 'lantern',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('1/2'), findsOneWidget);
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).last,
        );
        expect(scrollable.position.pixels, greaterThan(120));

        final richBody = tester.widget<Text>(
          find.byWidgetPredicate(
            (w) => w is Text && w.textSpan != null && w.key is GlobalKey,
          ),
        );
        final spans = (richBody.textSpan! as TextSpan).children!;
        expect(
          spans.whereType<TextSpan>().where(
            (s) => s.style?.backgroundColor != null,
          ),
          hasLength(2),
        );

        // Next button wraps 1/2 -> 2/2 -> 1/2.
        await tester.tap(find.byKey(const ValueKey('reader-search-next')));
        await tester.pumpAndSettle();
        expect(find.text('2/2'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('reader-search-next')));
        await tester.pumpAndSettle();
        expect(find.text('1/2'), findsOneWidget);

        // Prev wraps 1/2 -> 2/2.
        await tester.tap(find.byKey(const ValueKey('reader-search-prev')));
        await tester.pumpAndSettle();
        expect(find.text('2/2'), findsOneWidget);

        // Enter moves next; Shift+Enter moves prev.
        await tester.tap(find.byKey(const ValueKey('reader-search-input')));
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.text('1/2'), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(find.text('2/2'), findsOneWidget);

        // Escape unfocuses mobile search bar.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();

        // Typing a non-matching query displays 0/0.
        await tester.enterText(
          find.byKey(const ValueKey('reader-search-input')),
          'nonexistentphrase',
        );
        await tester.pumpAndSettle();
        expect(find.text('0/0'), findsOneWidget);

        // Typing matching query highlights & scrolls.
        await tester.enterText(
          find.byKey(const ValueKey('reader-search-input')),
          'bright',
        );
        await tester.pumpAndSettle();
        expect(find.text('1/1'), findsOneWidget);

        // Clearing removes counter.
        await tester.tap(find.byKey(const ValueKey('reader-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('reader-search-count')), findsNothing);
      },
    );

    testWidgets(
      'preserves saved scroll offset when initial query has 0 body matches',
      (tester) async {
        tester.view.physicalSize = const Size(390, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(
          () =>
              prefsCubit.saveReaderScrollOffset('test:en:winter-lantern', 200),
        );
        await tester.pumpWidget(
          wrap(
            const ReaderPage(
              poemId: 1,
              poemKey: 'test:en:winter-lantern',
              language: 'en',
              initialSearchQuery: 'Pushkin',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('0/0'), findsOneWidget);
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).last,
        );
        expect(scrollable.position.pixels, closeTo(200, 1));
      },
    );

    testWidgets('hides search UI and ignores shortcuts in reviewMode', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          const ReaderPage(
            poemId: 1,
            poemKey: 'test:en:winter-lantern',
            language: 'en',
            reviewMode: true,
            initialSearchQuery: 'lantern',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('reader-search-input')), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-search-toggle-button')),
        findsNothing,
      );
      expect(find.byType(VoiceSearchDock), findsNothing);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(const ValueKey('reader-search-input')), findsNothing);
    });
  });

  group('Desktop embedded search and shortcuts', () {
    testWidgets(
      'keeps Search / recite visible, highlights externalSearchQuery when '
      'local query is empty, and supports Ctrl/Meta+F and Escape focus',
      (tester) async {
        String? externalQuery = 'lantern';
        late StateSetter rebuild;

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  rebuild = setState;
                  return BlocProvider(
                    create: (_) => ReaderCubit(poetry, study)
                      // ignore: discarded_futures -- fire and forget
                      ..load(
                        1,
                        poemKey: 'test:en:winter-lantern',
                        language: 'en',
                      ),
                    child: ReaderView(
                      reviewMode: false,
                      embedded: true,
                      externalSearchQuery: externalQuery,
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('reader-search-input')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('reader-search-toggle-button')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('reader-recite-button')),
          findsNothing,
        );
        expect(find.text('Search / recite'), findsOneWidget);
        expect(
          find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
          findsOneWidget,
        );

        // External query update re-highlights while local query is empty.
        rebuild(() => externalQuery = 'bright');
        await tester.pumpAndSettle();
        expect(
          find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
          findsOneWidget,
        );

        // Ctrl+F seeds external query 'bright' and focuses the bar.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('1/1'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('reader-search-clear')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-search-input')),
          findsOneWidget,
        );

        // Meta+F focuses and Escape unfocuses without hiding the search bar.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-search-input')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-search-input')),
          findsOneWidget,
        );
      },
    );
  });

  group('In-poem voice search', () {
    testWidgets(
      'starts voice search without escalation, updates query, handles clear '
      'and dock actions',
      (tester) async {
        final drivers = <_FakeRecitationDriver>[];
        RecitationDriver factory({required String language, String? modelId}) {
          final d = _FakeRecitationDriver();
          drivers.add(d);
          return d;
        }

        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: 1,
              poemKey: 'test:en:winter-lantern',
              language: 'en',
              voiceDriverFactory: factory,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start voice search.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(drivers, hasLength(1));
        expect(find.byType(VoiceSearchDock), findsOneWidget);

        // Stream transcript matching 'lantern'; must NOT escalate.
        await drivers.last.onTranscript('lantern');
        await tester.pumpAndSettle();
        expect(find.text('1/2'), findsOneWidget);
        expect(find.byType(ReaderPage), findsOneWidget);

        // Stop via mic button keeps query.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(drivers.last.stopCalled, isTrue);
        expect(find.text('1/2'), findsOneWidget);

        // Start again and cancel/clear via in-bar cancel button while listening.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await drivers.last.onTranscript('bright');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('reader-search-clear')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('reader-search-count')), findsNothing);

        // Exercise accent stop button and cancel callback while listening.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('VoiceSearchDock retry works after mic start error', (
      tester,
    ) async {
      var attempt = 0;
      RecitationDriver factory({required String language, String? modelId}) {
        attempt++;
        return _FakeRecitationDriver()..startShouldFail = attempt == 1;
      }

      await tester.pumpWidget(
        wrap(
          ReaderPage(
            poemId: 1,
            poemKey: 'test:en:winter-lantern',
            language: 'en',
            voiceDriverFactory: factory,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('reader-search-input')),
        'lantern',
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('reader-voice-search-button')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-search-retry')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('reader-search-clear')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

      // Re-trigger error via another failing driver to cover dock cancel.
      attempt = 0;
      await tester.tap(
        find.byKey(const ValueKey('reader-voice-search-button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);

      attempt = 0;
      await tester.tap(
        find.byKey(const ValueKey('reader-voice-search-button')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-search-retry')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('voice-search-retry')));
      await tester.pumpAndSettle();
      expect(attempt, 2);

      // Typing stops active voice session.
      await tester.enterText(
        find.byKey(const ValueKey('reader-search-input')),
        'lantern',
      );
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);

      // Exercise VoiceSearchDock.onLanguageSelected callback directly.
      final dock = tester.widget<VoiceSearchDock>(find.byType(VoiceSearchDock));
      dock.onLanguageSelected('ru');
      await tester.pumpAndSettle();
      dock.onLanguageSelected('en');
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('reader-voice-search-button')),
      );
      await tester.pumpAndSettle();
    });

    testWidgets(
      'prompts to download missing speech model when starting voice search',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('reader-voice-test-');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final resources = ResourceRepository(
          modelDir: Directory('${tmp.path}/models'),
          corpusDir: Directory('${tmp.path}/corpora'),
        );
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: poetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<ResourceRepository>.value(value: resources),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: const MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: ReaderPage(
                  poemId: 1,
                  poemKey: 'test:en:winter-lantern',
                  language: 'en',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('Cancel').last);
        await tester.pumpAndSettle();
      },
    );
  });

  group('Cross-screen navigation pass-through', () {
    testWidgets(
      'Home -> Author strips author name, Author -> Reader carries query, '
      'Reader -> Author starts clean, and editing child keeps Home intact',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          wrap(const HomePage(language: 'en', languages: ['en'])),
        );
        await tester.pumpAndSettle();

        // Switch to Library tab and search for "Pushkin lantern".
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_all')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'Pushkin lantern',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        // Open poem from Home -> Reader receives 'Pushkin lantern'.
        await tester.tap(find.text('Winter Lantern').first);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('reader-search-input')),
              )
              .controller
              .text,
          'Pushkin lantern',
        );

        // Edit inside Reader; pop back -> Home query stays 'Pushkin lantern'.
        await tester.enterText(
          find.byKey(const ValueKey('reader-search-input')),
          'bright',
        );
        await tester.pumpAndSettle();
        expect(find.text('1/1'), findsOneWidget);

        // Reader -> Author opens with clean empty search (auto-scroll moved
        // header off-screen when matching 'bright', so scroll back to top).
        tester
            .state<ScrollableState>(find.byType(Scrollable).last)
            .position
            .jumpTo(0);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-author-link')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('author-search-input')),
              )
              .controller
              .text,
          isEmpty,
        );

        // Type inside Author, open poem -> Reader carries author's query.
        await tester.enterText(
          find.byKey(const ValueKey('author-search-input')),
          'lantern',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Winter Lantern').first);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('reader-search-input')),
              )
              .controller
              .text,
          'lantern',
        );

        // Pop back to Home -> original query untouched.
        Navigator.of(tester.element(find.byType(ReaderPage).last))
            .popUntil((route) => route.isFirst);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('home-search-input')),
              )
              .controller
              .text,
          'Pushkin lantern',
        );
      },
    );

    testWidgets('desktop Home -> Author strips author and syncs right pane', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(const HomePage(language: 'en', languages: ['en'])),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('filter-preset-builtin_all')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('home-search-input')),
        'Pushkin lantern',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      // Open Author on desktop via embedded reader author link -> clean.
      await tester.tap(find.byKey(const ValueKey('reader-author-link')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<VoiceSearchBar>(
              find.byKey(const ValueKey('author-search-input')),
            )
            .controller
            .text,
        isEmpty,
      );

      // Typing in desktop Author updates _desktopAuthorQuery on right pane.
      await tester.enterText(
        find.byKey(const ValueKey('author-search-input')),
        'bright',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
        findsOneWidget,
      );

      // Pop desktop Author back to Home.
      await tester.tap(find.byKey(const ValueKey('author-back-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-search-input')), findsOneWidget);
    });
  });

  group('Multi-language speech model resolution in Reader', () {
    testWidgets(
      'uses Russian GigaAM instead of primary English Nemotron across '
      'Home -> Reader, Author -> Reader, and desktop embedded preview',
      (tester) async {
        final ruDb = AppDatabase(NativeDatabase.memory());
        addTearDown(ruDb.close);
        await ruDb
            .into(ruDb.authors)
            .insert(
              AuthorsCompanion.insert(
                name: 'Валерий Яковлевич Брюсов',
                poemCount: 1,
              ),
            );
        await ruDb
            .into(ruDb.poems)
            .insert(
              PoemsCompanion.insert(
                title: 'Памятник',
                authorNames: 'Валерий Яковлевич Брюсов',
                body: 'Я памятник воздвиг не из металла\nИ не из мрамора',
                poemKey: 'test:ru:monument',
                language: 'ru',
                contentHash: 'b' * 64,
              ),
            );
        await ruDb
            .into(ruDb.poemAuthors)
            .insert(PoemAuthorsCompanion.insert(poemId: 1, authorId: 1));

        final multiPoetry = PoetryRepository.multi({'en': db, 'ru': ruDb});
        final selectedModels = SelectedSpeechModel(defaultSpeechModelId, {
          'en': defaultSpeechModelId,
          'ru': russianSpeechModelId,
        });
        final requestedModels = <(String language, String? modelId)>[];

        RecitationDriver recordingFactory({
          required String language,
          String? modelId,
        }) {
          requestedModels.add((language, modelId));
          return _FakeRecitationDriver();
        }

        Widget wrapMulti(Widget child, {required String key}) {
          return MultiRepositoryProvider(
            providers: [
              RepositoryProvider<PoetryRepository>.value(value: multiPoetry),
              RepositoryProvider<StudyRepository>.value(value: study),
              RepositoryProvider<SelectedSpeechModel>.value(
                value: selectedModels,
              ),
            ],
            child: BlocProvider<AppPreferencesCubit>.value(
              value: prefsCubit,
              child: MaterialApp(
                key: ValueKey(key),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: child,
              ),
            ),
          );
        }

        // 1. Mobile Home -> Reader on a Russian poem.
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          wrapMulti(
            HomePage(
              language: 'en',
              languages: const ['en', 'ru'],
              speechModelId: defaultSpeechModelId,
              voiceDriverFactory: recordingFactory,
            ),
            key: 'multi-home-mobile',
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_all')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'я памятник',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Памятник').first);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(requestedModels.last, ('ru', russianSpeechModelId));

        // 2. Mobile Author -> Reader on a Russian poem.
        await tester.pumpWidget(
          wrapMulti(
            AuthorPage(
              authorName: 'Валерий Яковлевич Брюсов',
              activeLanguages: const ['en', 'ru'],
              speechModelId: defaultSpeechModelId,
              voiceDriverFactory: recordingFactory,
            ),
            key: 'multi-author-mobile',
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Памятник').first);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(requestedModels.last, ('ru', russianSpeechModelId));

        // 3. Desktop Home -> embedded poem preview on a Russian poem.
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pumpWidget(
          wrapMulti(
            HomePage(
              language: 'en',
              languages: const ['en', 'ru'],
              speechModelId: defaultSpeechModelId,
              voiceDriverFactory: recordingFactory,
            ),
            key: 'multi-home-desktop',
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('filter-preset-builtin_all')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('home-search-input')),
          'я памятник',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(requestedModels.last, ('ru', russianSpeechModelId));
        expect(requestedModels, hasLength(3));
      },
    );

    testWidgets(
      'ReaderPage mic shows immediate Recite chip, escalates on tap, and '
      'auto-escalates on matched lines with back-to-search support',
      (tester) async {
        final fakeDriver = _FakeRecitationDriver();
        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: 1,
              poemKey: 'test:en:winter-lantern',
              language: 'en',
              speechModelId: defaultSpeechModelId,
              voiceDriverFactory: ({required language, modelId}) => fakeDriver,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('reader-recite-button')),
          findsNothing,
        );
        expect(find.text('Search / recite'), findsOneWidget);

        // 1. Start listening -> dock and manual Check poem chip stay hidden;
        //    waveform and cancel live inside VoiceSearchBar.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-search-dock')), findsNothing);
        expect(
          find.byKey(const ValueKey('voice-search-escalate-chip')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('voice-search-waveform')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('voice-search-cancel')));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);

        // 2. Speaking matched lines auto-escalates into RecitationPage.
        final fakeDriver2 = _FakeRecitationDriver();
        await tester.pumpWidget(
          wrap(
            ReaderPage(
              key: const ValueKey('reader-auto-escalate'),
              poemId: 1,
              poemKey: 'test:en:winter-lantern',
              language: 'en',
              speechModelId: defaultSpeechModelId,
              voiceDriverFactory: ({required language, modelId}) => fakeDriver2,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await fakeDriver2.onTranscript(
            'Line 1 about gentle dawn and quiet sky\n'
            'Line 2 about gentle dawn and quiet sky',
          );
        });
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsOneWidget);

        // Tapping Search results restores query in ReaderPage.
        await tester.tap(
          find.byKey(const ValueKey('recitation-back-to-search')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);
        expect(
          tester
              .widget<VoiceSearchBar>(
                find.byKey(const ValueKey('reader-search-input')),
              )
              .controller
              .text,
          contains('gentle dawn'),
        );

        // Escalate again -> Stop saves/reloads study state; Clear exits inline.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await fakeDriver2.onTranscript(
            'Line 1 about gentle dawn and quiet sky\n'
            'Line 2 about gentle dawn and quiet sky',
          );
        });
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPage), findsNothing);
      },
    );

    testWidgets(
      'embedded externalSearchQuery shows controls and Clear dismisses '
      'highlights',
      (tester) async {
        final readerCubit = ReaderCubit(poetry, study);
        addTearDown(readerCubit.close);
        await readerCubit.load(
          1,
          language: 'en',
          poemKey: 'test:en:winter-lantern',
        );

        await tester.pumpWidget(
          wrap(
            BlocProvider<ReaderCubit>.value(
              value: readerCubit,
              child: const Scaffold(
                body: ReaderView(
                  reviewMode: false,
                  embedded: true,
                  externalSearchQuery: 'lantern',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('reader-search-count')), findsOne);
        expect(find.text('1/2'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('reader-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('reader-search-count')), findsNothing);
      },
    );
  });
}
