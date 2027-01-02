import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/recitation/view/recitation_playback_bar.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockResourceRepository extends Mock implements ResourceRepository {}

class _FakeRecitationDriver implements RecitationDriver {
  bool _listening = false;
  bool throwOnStart = false;
  RecordedAudio? recordingToReturn;

  @override
  bool get isListening => _listening;

  @override
  bool get isPreparing => false;

  @override
  bool get isFinalTranscript => false;

  @override
  String get modelPath => 'fake';

  @override
  String? get vadModelPath => null;

  @override
  String? get language => 'en';

  @override
  List<TimedToken> get lastTokens => const [];

  @override
  RecordedAudio? get lastRecording => recordingToReturn;

  @override
  String notificationText = '';

  @override
  FutureOr<void> Function(String text) onTranscript = (_) {};

  @override
  void Function(Object error) onError = (_) {};

  @override
  void Function(TranscribePrepareProgress? progress)? onPrepareProgress;

  @override
  void Function(double level)? onAudioLevel;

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
  void setVocabulary(List<String> vocabulary) {}

  @override
  Future<void> start() async {
    if (throwOnStart) throw StateError('mic failed');
    _listening = true;
  }

  @override
  Future<void> stop() async {
    _listening = false;
  }

  @override
  Future<void> dispose() async {
    _listening = false;
  }
}

class _FakeRecordingPlayer implements RecordingPlayer {
  final ValueNotifier<RecordingPlaybackState> _state =
      ValueNotifier<RecordingPlaybackState>(const RecordingPlaybackState());

  @override
  ValueListenable<RecordingPlaybackState> get state => _state;

  @override
  Future<void> load(RecordedAudio recording) async {
    _state.value = RecordingPlaybackState(
      hasRecording: !recording.isEmpty,
      duration: recording.duration,
    );
  }

  @override
  Future<void> play() async {
    _state.value = _state.value.copyWith(
      status: RecordingPlaybackStatus.playing,
    );
  }

  @override
  Future<void> pause() async {
    _state.value = _state.value.copyWith(
      status: RecordingPlaybackStatus.paused,
    );
  }

  @override
  Future<void> seek(Duration position) async {
    _state.value = _state.value.copyWith(position: position);
  }

  @override
  Future<void> clear() async {
    _state.value = const RecordingPlaybackState();
  }

  @override
  Future<void> dispose() async {
    _state.dispose();
  }
}

Future<void> _seedThreeStanzaPoem(AppDatabase db) async {
  await db.customStatement(
    'INSERT INTO authors (id, name, poem_count) VALUES (1, ?, 1)',
    ['Alice Poet'],
  );
  final poemId = await db
      .into(db.poems)
      .insert(
        PoemsCompanion.insert(
          poemKey: 'poetree:en:42',
          title: 'Three Stanzas',
          authorNames: 'Alice Poet',
          body: 'First alpha beta\n\nSecond gamma delta\n\nThird epsilon zeta',
          language: 'en',
          contentHash: 'b' * 64,
          year: const Value('1920'),
          poetreeId: const Value(42),
        ),
      );
  await db.customStatement(
    'INSERT INTO poem_authors (poem_id, author_id) VALUES (?, 1)',
    [poemId],
  );
  await db.customStatement(
    'INSERT INTO poem_passages (poem_id, start_token, end_token, search_text) '
    'VALUES (?, ?, ?, ?)',
    [poemId, 0, 9, 'first alpha beta second gamma delta third epsilon zeta'],
  );
  await db.customStatement(
    'INSERT INTO passages_fts (rowid, search_text) '
    'SELECT id, search_text FROM poem_passages',
  );
}

List<StudyChunkItem> _toItems(Poem poem, List<StudyChunk> rows) => [
  for (final r in rows)
    StudyChunkItem(
      chunkId: r.id,
      poemId: poem.id,
      poemKey: poem.poemKey,
      poemTitle: poem.title,
      authorNames: poem.authorNames,
      language: poem.language,
      poemBody: poem.body,
      chunkIndex: r.chunkIndex,
      startToken: r.startToken,
      endToken: r.endToken,
      startLine: r.startLine,
      endLine: r.endLine,
      excerpt: r.excerpt,
      status: StudyChunkStatus.fromValue(r.status),
      wrongWordsCount: r.wrongWordsCount,
      totalWordsCount: r.totalWordsCount,
      lastScore: r.lastScore,
      mistakes: decodeMistakesJson(r.lastMistakesJson),
    ),
];

void main() {
  late AppDatabase corpusDb;
  late StudyDatabase studyDb;
  late PoetryRepository poetry;
  late StudyRepository study;
  late _MockResourceRepository resources;
  late Poem poem;
  late List<StudyChunkItem> chunks;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
    corpusDb = AppDatabase(NativeDatabase.memory());
    studyDb = StudyDatabase(NativeDatabase.memory());
    poetry = PoetryRepository(corpusDb, language: 'en');
    study = StudyRepository(studyDb);
    resources = _MockResourceRepository();
    when(() => resources.isModelPresent(any())).thenReturn(true);
    when(() => resources.states).thenAnswer((_) => const Stream.empty());

    await _seedThreeStanzaPoem(corpusDb);
    poem = (await poetry.getPoemById(1))!;
    final rows = await study.addPoemToStudy(
      poemKey: poem.poemKey,
      poemBody: poem.body,
    );
    chunks = _toItems(poem, rows);
  });

  tearDown(() async {
    await corpusDb.close();
    await studyDb.close();
  });

  Widget wrap(Widget home, {bool withNavigator = false}) =>
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<PoetryRepository>.value(value: poetry),
          RepositoryProvider<StudyRepository>.value(value: study),
          RepositoryProvider<ResourceRepository>.value(value: resources),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: withNavigator
              ? Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      key: const ValueKey('open-poem'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => home),
                      ),
                      child: const Text('Open'),
                    ),
                  ),
                )
              : home,
        ),
      );

  group('Unified poem screen', () {
    testWidgets(
      'reading switches in-place to practice and mobile Back returns to '
      'reading before popping route',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: poem.id,
              poemKey: poem.poemKey,
              language: poem.language,
            ),
            withNavigator: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('open-poem')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-practice-button')),
          findsOneWidget,
        );
        expect(find.byType(FsrsGradeBar), findsNothing);

        // Switch in-place to chunk practice.
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-exit-practice')),
          findsOneWidget,
        );
        expect(find.byType(FsrsGradeBar), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chunk-open-full-poem')),
          findsNothing,
        );

        // First system Back exits in-place practice back to reading mode.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-exit-practice')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('reader-practice-button')),
          findsOneWidget,
        );

        // Second system Back pops the ReaderPage route back to launcher.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('open-poem')), findsOneWidget);
      },
    );

    testWidgets(
      'chunk review collapses surrounding stanzas in Hide mode and renders '
      'full poem with muted context in Show mode',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            ReaderPage.chunkReview(
              chunks: chunks,
              initialIndex: 1,
              initialDisplayMode: ChunkDisplayMode.hidden,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chunk-context-before-expand')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-context-after-expand')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-full-before-text')),
          findsNothing,
        );

        // Switch to Show/Reveal mode -> full poem + muted context + source.
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('chunk-display-mode')),
            matching: find.text('Reveal'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-full-before-text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-full-after-text')),
          findsOneWidget,
        );
        expect(find.text('First alpha beta'), findsOneWidget);
        expect(find.text('Third epsilon zeta'), findsOneWidget);
        expect(find.textContaining('PoeTree'), findsOneWidget);
      },
    );

    testWidgets(
      'single-chunk voice check shows suggested rating without saving; '
      'continuing past boundary saves, prunes queue, overrides rating '
      'idempotently, and supports undo',
      (tester) async {
        final driver = _FakeRecitationDriver()
          ..recordingToReturn = RecordedAudio(pcm16Bytes: Uint8List(3200));
        final player = _FakeRecordingPlayer();

        await tester.pumpWidget(
          wrap(
            ReaderPage.chunkReview(
              chunks: chunks,
              recitationDriver: driver,
              recordingPlayer: player,
              autoStopGraceDuration: const Duration(seconds: 5),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Recite only within chunk 1 (< 2 words past boundary) -> single.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver.onTranscript('First alpha beta');
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-voice-result')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsNothing,
        );
        expect(find.byType(RecitationPlaybackBar), findsOneWidget);

        // 2) Recite >= 2 evaluated words past chunk 1 boundary -> expands &
        //    persists immediately, pruning covered chunk 2 from queue.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver.onTranscript(
          'First alpha beta second gamma delta third epsilon zeta',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('recitation-override-hard')),
          findsOneWidget,
        );
        // Toggle Markup / Clean text without losing recording playback bar.
        await tester.tap(find.text('Clean text'));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPlaybackBar), findsOneWidget);
        await tester.tap(find.text('Markup'));
        await tester.pumpAndSettle();

        // Override FSRS rating uniformly & verify repeated override is
        // idempotent (no duplicate review logs).
        final hardChip = find.byKey(const ValueKey('recitation-override-hard'));
        await tester.ensureVisible(hardChip);
        await tester.pumpAndSettle();
        await tester.tap(hardChip);
        await tester.pumpAndSettle();
        final logsAfterFirst =
            (await studyDb.select(studyDb.studyChunkReviewLogs).get()).length;
        final easyChip = find.byKey(const ValueKey('recitation-override-easy'));
        await tester.ensureVisible(easyChip);
        await tester.pumpAndSettle();
        await tester.tap(easyChip);
        await tester.pumpAndSettle();
        final logsAfterSecond =
            (await studyDb.select(studyDb.studyChunkReviewLogs).get()).length;
        expect(logsAfterSecond, logsAfterFirst);

        // Undo restores exact pre-take DB + queue state.
        final undoBtn = find.byKey(const ValueKey('recitation-undo-saved'));
        await tester.ensureVisible(undoBtn);
        await tester.pumpAndSettle();
        await tester.tap(undoBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsNothing,
        );
        expect(
          (await studyDb.select(studyDb.studyChunkReviewLogs).get()).length,
          0,
        );
        expect(find.text('Chunk 1 of 3'), findsOneWidget);
      },
    );

    testWidgets(
      'whole-poem reviewMode includes VoiceSearchBar, concealment slider, '
      'tap-word-to-peek, voice check, and FSRS grading',
      (tester) async {
        final driver = _FakeRecitationDriver();
        final player = _FakeRecordingPlayer();

        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: poem.id,
              poemKey: poem.poemKey,
              language: poem.language,
              reviewMode: true,
              recitationDriver: driver,
              recordingPlayer: player,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('reader-search-input')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chunk-concealment-slider')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);
        expect(find.byType(FsrsGradeBar), findsOneWidget);

        // Tap a concealed word to peek it.
        final hiddenText = tester.widget<Text>(
          find.byKey(const ValueKey('chunk-hidden-text')),
        );
        final root = hiddenText.textSpan! as TextSpan;
        final tapSpan = root.children!.whereType<TextSpan>().firstWhere(
          (s) => s.recognizer is TapGestureRecognizer,
        );
        (tapSpan.recognizer! as TapGestureRecognizer).onTap!();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('chunk-hidden-text')))
              .textSpan!
              .toPlainText(),
          contains('First'),
        );

        // Run voice check in whole-poem reviewMode.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver.onTranscript(
          'First alpha beta second gamma delta third epsilon zeta',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-voice-result')),
          findsOneWidget,
        );

        // Dismiss voice take restores concealed whole-poem review.
        await tester.tap(
          find.byKey(const ValueKey('chunk-discard-voice')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chunk-voice-result')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'free recitation surfaces reader actions in embedded desktop mode once '
      'a poem is located',
      (tester) async {
        final driver = _FakeRecitationDriver();
        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: ReaderPage.recitation(
                language: 'en',
                embedded: true,
                driver: driver,
                player: _FakeRecordingPlayer(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-practice-button')),
          findsNothing,
        );

        await driver.onTranscript('First alpha beta second gamma delta');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-practice-button')),
          findsOneWidget,
        );
        expect(find.byType(RecitationPoemText), findsOneWidget);
      },
    );

    testWidgets(
      'expanded chunk supports pending line peek, Next chunk across poems, '
      'and Close check dismissal',
      (tester) async {
        final poem2Id = await corpusDb
            .into(corpusDb.poems)
            .insert(
              PoemsCompanion.insert(
                poemKey: 'poetree:en:99',
                title: 'Second Poem',
                authorNames: 'Alice Poet',
                body: 'Other poem words',
                language: 'en',
                contentHash: 'c' * 64,
                year: const Value('1925'),
                poetreeId: const Value(99),
              ),
            );
        final poem2 = (await poetry.getPoemById(poem2Id))!;
        final rows2 = await study.addPoemToStudy(
          poemKey: poem2.poemKey,
          poemBody: poem2.body,
        );
        final queue = [...chunks, ..._toItems(poem2, rows2)];
        final driver = _FakeRecitationDriver();
        final player = _FakeRecordingPlayer();

        await tester.pumpWidget(
          wrap(
            ReaderPage.chunkReview(
              chunks: queue,
              initialDisplayMode: ChunkDisplayMode.hidden,
              recitationDriver: driver,
              recordingPlayer: player,
              autoStopGraceDuration: const Duration(seconds: 5),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver.onTranscript('First alpha beta second gamma delta');
        await tester.pumpAndSettle();

        // Tap a pending line while expanded to exercise _togglePeekLine.
        final expandedText = tester.widget<Text>(
          find.byKey(const ValueKey('recitation-poem-body')),
        );
        final root = expandedText.textSpan! as TextSpan;
        final tapSpan = root.children!.whereType<TextSpan>().firstWhere(
          (s) => s.recognizer is TapGestureRecognizer,
        );
        (tapSpan.recognizer! as TapGestureRecognizer).onTap!();
        await tester.pumpAndSettle();

        // Finish poem 1 so Next chunk advances to poem 2.
        await driver.onTranscript(
          'First alpha beta second gamma delta third epsilon zeta',
        );
        await tester.pumpAndSettle();

        // Stop -> saves expanded take, keeps poem 2 chunk for Next chunk.
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        final nextBtn = find.byKey(const ValueKey('recitation-next-chunk'));
        expect(nextBtn, findsOneWidget);
        await tester.ensureVisible(nextBtn);
        await tester.pumpAndSettle();
        await tester.tap(nextBtn);
        await tester.pumpAndSettle();
        expect(find.text('Second Poem'), findsOneWidget);

        // Expand again on a 2-poem queue and dismiss via Close check.
        final driver2 = _FakeRecitationDriver();
        final player2 = _FakeRecordingPlayer();
        await tester.pumpWidget(
          wrap(
            ReaderPage.chunkReview(
              key: const ValueKey('dismiss-expanded'),
              chunks: queue,
              recitationDriver: driver2,
              recordingPlayer: player2,
              autoStopGraceDuration: const Duration(seconds: 5),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver2.onTranscript('First alpha beta second gamma');
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        final dismissBtn = find.byKey(
          const ValueKey('recitation-dismiss-result'),
        );
        await tester.ensureVisible(dismissBtn);
        await tester.pumpAndSettle();
        await tester.tap(dismissBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'editing a poem during chunk review resyncs multi-poem queue',
      (tester) async {
        final poem2Id = await corpusDb
            .into(corpusDb.poems)
            .insert(
              PoemsCompanion.insert(
                poemKey: 'poetree:en:100',
                title: 'Keep Me',
                authorNames: 'Alice Poet',
                body: 'Kept stanza line',
                language: 'en',
                contentHash: 'd' * 64,
                poetreeId: const Value(100),
              ),
            );
        final poem2 = (await poetry.getPoemById(poem2Id))!;
        final rows2 = await study.addPoemToStudy(
          poemKey: poem2.poemKey,
          poemBody: poem2.body,
        );
        final queue = [...chunks, ..._toItems(poem2, rows2)];

        await tester.pumpWidget(
          wrap(
            ReaderPage.chunkReview(chunks: queue),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Edit'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('import-mode-text')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('import-body-field')),
          'Updated first line\n\nUpdated second line',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('import-save-button')));
        await tester.pumpAndSettle();
        final confirmReset = find.byKey(
          const ValueKey('import-confirm-edit-reset'),
        );
        if (confirmReset.evaluate().isNotEmpty) {
          await tester.tap(confirmReset);
          await tester.pumpAndSettle();
        }
        expect(find.textContaining('Updated first line'), findsOneWidget);
      },
    );

    testWidgets(
      'in-place practice exits while listening, reuses cubit on re-entry, '
      'removes chunks, and exits after grading last chunk',
      (tester) async {
        final driver = _FakeRecitationDriver();
        final player = _FakeRecordingPlayer();

        final cubit = ReaderCubit(poetry, study);
        addTearDown(cubit.close);
        await cubit.load(
          poem.id,
          poemKey: poem.poemKey,
          language: poem.language,
        );

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: BlocProvider<ReaderCubit>.value(
                value: cubit,
                child: ReaderView(
                  reviewMode: false,
                  embedded: true,
                  recitationDriver: driver,
                  recordingPlayer: player,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enter in-place practice -> start voice -> exit while listening.
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        expect(driver.isListening, isTrue);

        await tester.tap(find.byKey(const ValueKey('reader-exit-practice')));
        await tester.pumpAndSettle();
        expect(driver.isListening, isFalse);
        expect(
          find.byKey(const ValueKey('reader-practice-button')),
          findsOneWidget,
        );

        // Re-enter practice (reuses _recitationCubit), remove 2 chunks, then
        // grade the last remaining chunk to return to reading mode.
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove chunk from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(find.text('Chunk 1 of 2'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove chunk from study'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(find.text('Chunk 1 of 1'), findsOneWidget);

        ScaffoldMessenger.of(
          tester.element(find.byType(ReaderView)),
        ).clearSnackBars();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('fsrs-grade-good')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-exit-practice')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'in-place practice removes entire poem from study cleanly',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: poem.id,
              poemKey: poem.poemKey,
              language: poem.language,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-review-overflow-menu')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-menu-remove-study')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-exit-practice')),
          findsNothing,
        );
        expect(await study.isStudyingPoem(poem.poemKey), isFalse);
      },
    );

    testWidgets(
      'whole-poem reviewMode supports slider, reveal/hide toggle, un-peek, '
      'line peek while listening, auto-stop, playback, and markup toggle',
      (tester) async {
        final driver = _FakeRecitationDriver()
          ..recordingToReturn = RecordedAudio(pcm16Bytes: Uint8List(3200));
        final player = _FakeRecordingPlayer();

        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: poem.id,
              poemKey: poem.poemKey,
              language: poem.language,
              reviewMode: true,
              recitationDriver: driver,
              recordingPlayer: player,
              autoStopGraceDuration: const Duration(milliseconds: 50),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Peek and un-peek the first concealed word.
        TextSpan firstTapSpan() {
          final hiddenText = tester.widget<Text>(
            find.byKey(const ValueKey('chunk-hidden-text')),
          );
          final root = hiddenText.textSpan! as TextSpan;
          return root.children!.whereType<TextSpan>().firstWhere(
            (s) => s.recognizer is TapGestureRecognizer,
          );
        }

        (firstTapSpan().recognizer! as TapGestureRecognizer).onTap!();
        await tester.pumpAndSettle();
        (firstTapSpan().recognizer! as TapGestureRecognizer).onTap!();
        await tester.pumpAndSettle();

        // Adjust concealment slider to 0% -> reveals, then tap Hide -> 100%.
        final slider = tester.widget<Slider>(
          find.byKey(const ValueKey('chunk-concealment-slider')),
        );
        slider.onChanged!(0);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsNothing);
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('chunk-display-mode')),
            matching: find.text('Hide'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);

        // Start voice check -> tap pending line -> finish poem -> auto-stop.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await driver.onTranscript('First wrong');
        await tester.pumpAndSettle();
        final liveText = tester.widget<Text>(
          find.byKey(const ValueKey('recitation-poem-body')),
        );
        final liveRoot = liveText.textSpan! as TextSpan;
        final liveTap = liveRoot.children!.whereType<TextSpan>().firstWhere(
          (s) => s.recognizer is TapGestureRecognizer,
        );
        (liveTap.recognizer! as TapGestureRecognizer).onTap!();
        await tester.pumpAndSettle();

        await driver.onTranscript(
          'First wrong beta second gamma delta third epsilon zeta',
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(find.byType(RecitationPlaybackBar), findsOneWidget);

        // Toggle Clean text -> Markup.
        await tester.tap(find.text('Clean text'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Markup'));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'targeted recitation without PoetryRepository uses target author link; '
      'free recitation handles error+language spacer and completed author tap',
      (tester) async {
        // 1) Without PoetryRepository -> renders target fallback & author link.
        String? tappedTargetAuthor;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ReaderPage.recitation(
              autoStart: false,
              driver: _FakeRecitationDriver(),
              player: _FakeRecordingPlayer(),
              onAuthorTap: (name) => tappedTargetAuthor = name,
              target: const RecitationTarget(
                poemId: 1,
                poemKey: 'poetree:en:42',
                poemTitle: 'Three Stanzas',
                poemAuthorNames: 'Alice Poet',
                poemBody: 'First alpha beta',
                language: 'en',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('recitation-target-author-link')),
        );
        await tester.pumpAndSettle();
        expect(tappedTargetAuthor, 'Alice Poet');

        // 2) Free recitation with error + language chips spacer, override,
        //    undo, Next poem, and CompletedRecitationsSection author tap.
        final driver = _FakeRecitationDriver()..throwOnStart = true;
        String? completedAuthor;
        await tester.pumpWidget(
          wrap(
            RepositoryProvider<SelectedSpeechModel>.value(
              value: SelectedSpeechModel(null, const {
                'en': 'model-en',
                'ru': 'model-ru',
              }),
              child: ReaderPage.recitation(
                key: const ValueKey('free-rec-errors'),
                language: 'en',
                availableLanguages: const ['en', 'ru'],
                driver: driver,
                player: _FakeRecordingPlayer(),
                onAuthorTap: (name) => completedAuthor = name,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('mic failed'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('recitation-lang-en')),
          findsOneWidget,
        );

        driver.throwOnStart = false;
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pumpAndSettle();
        await driver.onTranscript('First alpha beta second gamma delta');
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.stop));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('recitation-override-hard')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('recitation-undo-saved')));
        await tester.pumpAndSettle();

        // Advance to Next poem and tap author link in CompletedRecitations.
        await tester.tap(find.byIcon(Icons.mic));
        await tester.pumpAndSettle();
        await driver.onTranscript('First alpha beta second gamma delta');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('recitation-next-poem')));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.stop));
        await tester.pumpAndSettle();
        final completedAuthorFinder = find.text('Alice Poet').last;
        await tester.ensureVisible(completedAuthorFinder);
        await tester.pumpAndSettle();
        await tester.tap(completedAuthorFinder);
        await tester.pumpAndSettle();
        expect(completedAuthor, 'Alice Poet');
      },
    );

    testWidgets(
      'open-poem voice search escalates into recitation with save, override, '
      'undo, playback bar, and second escalation cleanup',
      (tester) async {
        final drivers = <_FakeRecitationDriver>[];
        final player = _FakeRecordingPlayer();

        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: poem.id,
              poemKey: poem.poemKey,
              language: poem.language,
              recordingPlayer: player,
              voiceDriverFactory: ({required language, modelId}) {
                final d = _FakeRecitationDriver()
                  ..recordingToReturn = RecordedAudio(
                    pcm16Bytes: Uint8List(3200),
                  );
                drivers.add(d);
                return d;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start voice search in reading mode and escalate into recitation.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await drivers.last.onTranscript('First alpha beta second gamma delta');
        await tester.pumpAndSettle();

        // Stop recitation to save result with playback bar + override + undo.
        await tester.tap(find.byIcon(Icons.stop));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsOneWidget,
        );
        expect(find.byType(RecitationPlaybackBar), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('recitation-override-hard')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('recitation-undo-saved')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('recitation-study-saved')),
          findsNothing,
        );

        // Dismiss recitation via search clear and trigger a second escalation.
        await tester.tap(find.byKey(const ValueKey('reader-search-clear')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await drivers.last.onTranscript('First alpha beta second gamma delta');
        await tester.pumpAndSettle();
        expect(drivers.length, greaterThanOrEqualTo(2));
      },
    );

    testWidgets(
      'in-place practice escalation disposes prior session and removing last '
      'chunk exits practice',
      (tester) async {
        final drivers = <_FakeRecitationDriver>[];
        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: poem.id,
              poemKey: poem.poemKey,
              language: poem.language,
              recitationDriver: _FakeRecitationDriver(),
              recordingPlayer: _FakeRecordingPlayer(),
              voiceDriverFactory: ({required language, modelId}) {
                final d = _FakeRecitationDriver();
                drivers.add(d);
                return d;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enter in-place practice -> start voice -> exit practice so
        // _recitationSub/_recitationDriver/_recitationCubit stay non-null.
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('chunk-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-exit-practice')));
        await tester.pumpAndSettle();

        // Escalate from reading-mode voice search -> disposes prior session.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        await drivers.last.onTranscript('First alpha beta second gamma delta');
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.stop));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-search-clear')));
        await tester.pumpAndSettle();

        // Re-enter practice and remove all 3 chunks one by one -> exits.
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        for (var i = 0; i < 3; i++) {
          await tester.tap(
            find.byKey(const ValueKey('chunk-review-overflow-menu')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Remove chunk from study'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Remove'));
          await tester.pumpAndSettle();
        }
        expect(
          find.byKey(const ValueKey('reader-exit-practice')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'whole-poem reviewMode reveals on search query and peeks pending line '
      'before any transcript',
      (tester) async {
        final driver = _FakeRecitationDriver();
        await tester.pumpWidget(
          wrap(
            ReaderPage(
              poemId: poem.id,
              poemKey: poem.poemKey,
              language: poem.language,
              reviewMode: true,
              recitationDriver: driver,
              recordingPlayer: _FakeRecordingPlayer(),
              autoStopGraceDuration: const Duration(seconds: 5),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Typing a query while hidden temporarily reveals full poem text.
        await tester.enterText(
          find.byKey(const ValueKey('reader-search-input')),
          'alpha',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('reader-search-clear')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('chunk-hidden-text')), findsOneWidget);

        // Start voice check without transcript -> tap pending line to peek.
        await tester.tap(
          find.byKey(const ValueKey('reader-voice-search-button')),
        );
        await tester.pumpAndSettle();
        final recText = tester.widget<Text>(
          find.byKey(const ValueKey('recitation-poem-body')),
        );
        final root = recText.textSpan! as TextSpan;
        final tapSpan = root.children!.whereType<TextSpan>().firstWhere(
          (s) => s.recognizer is TapGestureRecognizer,
        );
        (tapSpan.recognizer! as TapGestureRecognizer).onTap!();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'editing poem to drop active chunk in chunk review handles in-place, '
      'embedded, and pushed exits',
      (tester) async {
        Future<void> editToSingleStanza() async {
          await tester.tap(
            find.byKey(const ValueKey('chunk-review-overflow-menu')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Edit'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('import-mode-text')));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('import-body-field')),
            'Only one stanza left',
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('import-save-button')));
          await tester.pumpAndSettle();
          final confirmReset = find.byKey(
            const ValueKey('import-confirm-edit-reset'),
          );
          if (confirmReset.evaluate().isNotEmpty) {
            await tester.tap(confirmReset);
            await tester.pumpAndSettle();
          }
        }

        Future<List<StudyChunkItem>> freshPoemAndQueue(int poetreeId) async {
          final id = await corpusDb
              .into(corpusDb.poems)
              .insert(
                PoemsCompanion.insert(
                  poemKey: 'poetree:en:$poetreeId',
                  title: 'Fresh $poetreeId',
                  authorNames: 'Alice Poet',
                  body: 'Fresh line one\n\nFresh line two',
                  language: 'en',
                  contentHash: '$poetreeId'.padLeft(64, 'e'),
                  poetreeId: Value(poetreeId),
                ),
              );
          final freshPoem = (await poetry.getPoemById(id))!;
          final rows = await study.addPoemToStudy(
            poemKey: freshPoem.poemKey,
            poemBody: freshPoem.body,
          );
          return _toItems(freshPoem, rows);
        }

        // 1) In-place practice: remove chunks 0 and 1 so only chunkIndex 2
        //    remains, then shrink poem to 1 stanza -> exits back to reading.
        await tester.pumpWidget(
          wrap(
            ReaderPage(
              key: const ValueKey('empty-edit-inplace'),
              poemId: poem.id,
              poemKey: poem.poemKey,
              language: poem.language,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-practice-button')));
        await tester.pumpAndSettle();
        for (var i = 0; i < 2; i++) {
          await tester.tap(
            find.byKey(const ValueKey('chunk-review-overflow-menu')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Remove chunk from study'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Remove'));
          await tester.pumpAndSettle();
        }
        await editToSingleStanza();
        expect(
          find.byKey(const ValueKey('reader-exit-practice')),
          findsNothing,
        );

        // 2) Embedded chunk review with only chunk 2 -> calls onCompleted.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        final queue2 = await freshPoemAndQueue(201);
        var completed = false;
        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: ReaderPage.chunkReview(
                key: const ValueKey('empty-edit-embedded'),
                chunks: [queue2.last],
                embedded: true,
                onCompleted: () => completed = true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await editToSingleStanza();
        expect(completed, isTrue);

        // 3) Pushed chunk review with only chunk 2 -> pops route.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        final queue3 = await freshPoemAndQueue(202);
        await tester.pumpWidget(
          wrap(
            ReaderPage.chunkReview(
              key: const ValueKey('empty-edit-pushed'),
              chunks: [queue3.last],
            ),
            withNavigator: true,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('open-poem')));
        await tester.pumpAndSettle();
        await editToSingleStanza();
        expect(find.byKey(const ValueKey('open-poem')), findsOneWidget);
      },
    );
  });
}
