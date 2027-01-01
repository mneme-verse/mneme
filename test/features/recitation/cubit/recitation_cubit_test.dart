import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mocktail/mocktail.dart';

class MockPoetryRepository extends Mock implements PoetryRepository {
  @override
  Stream<Set<String>> get onPoemsDownloaded =>
      const Stream<Set<String>>.empty();
}

const _body = 'Once upon a midnight dreary, while I pondered weak and weary';

RecitationCandidate candidate({
  String body = _body,
  String authorNames = 'Edgar Allan Poe',
  int poemId = 1,
  String poemTitle = 'The Raven',
  String language = '',
  int passageId = 1,
  int startToken = 0,
  int endToken = 12,
}) => RecitationCandidate(
  passageId: passageId,
  poemId: poemId,
  poemTitle: poemTitle,
  poemAuthorNames: authorNames,
  language: language,
  poemBody: body,
  startToken: startToken,
  endToken: endToken,
);

void main() {
  group('RecitationCubit', () {
    late PoetryRepository poetryRepository;

    setUp(() {
      poetryRepository = MockPoetryRepository();
    });

    test('starts idle and ignores transcripts until started', () async {
      final cubit = RecitationCubit(poetryRepository: poetryRepository);
      addTearDown(cubit.close);
      expect(cubit.state.phase, RecitationPhase.idle);

      await cubit.onTranscript('once upon a midnight');
      expect(cubit.state.phase, RecitationPhase.idle);
      expect(cubit.state.hypothesis, isEmpty);
      verifyNever(() => poetryRepository.findCandidatePassages(any()));
    });

    blocTest<RecitationCubit, RecitationState>(
      'locates the poem and marks every word correct',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [candidate()]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('Once upon a midnight');
      },
      expect: () => [
        isA<RecitationState>()
            .having((s) => s.phase, 'phase', RecitationPhase.listening)
            .having((s) => s.located, 'located', isNull),
        isA<RecitationState>()
            .having(
              (s) => s.located?.poemTitle,
              'poem title',
              'The Raven',
            )
            .having(
              (s) => s.located?.poemAuthorNames,
              'poem author',
              'Edgar Allan Poe',
            )
            .having(
              (s) => s.located?.normalizedText.original,
              'poem body',
              _body,
            )
            .having((s) => s.score, 'score', 1.0)
            .having(
              (s) => s.feedback.take(4).map((w) => w.verdict),
              'first words',
              everyElement(WordVerdict.correct),
            )
            .having(
              (s) => s.feedback.skip(4).map((w) => w.verdict),
              'unreached words',
              everyElement(WordVerdict.pending),
            ),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'marks a misrecognized word wrong with what was heard',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [candidate()]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('Once upon banana midnight');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.located, 'located', isNotNull)
            .having(
              (s) => s.feedback[2].verdict,
              'third word',
              WordVerdict.wrong,
            )
            .having((s) => s.feedback[2].heard, 'heard', 'banana')
            .having(
              (s) => s.feedback[3].verdict,
              'fourth word',
              WordVerdict.correct,
            ),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'stays unlocated on silence without failing',
      build: () => RecitationCubit(poetryRepository: poetryRepository),
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('   ');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.hypothesis, 'hypothesis', '   ')
            .having((s) => s.located, 'located', isNull)
            .having((s) => s.error, 'error', isNull),
      ],
      verify: (_) {
        verifyNever(() => poetryRepository.findCandidatePassages(any()));
      },
    );

    blocTest<RecitationCubit, RecitationState>(
      'stays unlocated when nothing matches well enough',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [candidate()]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('completely unrelated utterance here');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.located, 'located', isNull)
            .having((s) => s.error, 'error', isNull),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'keeps the hypothesis and reports retrieval failures',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenThrow(Exception('database is locked'));
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('once upon a midnight');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.hypothesis, 'hypothesis', 'once upon a midnight')
            .having((s) => s.error, 'error', isNotNull),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'stop ends listening but keeps the last attempt visible',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [candidate()]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('once upon a midnight');
        cubit.stop();
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>().having(
          (s) => s.located?.poemTitle,
          'located',
          'The Raven',
        ),
        isA<RecitationState>()
            .having((s) => s.phase, 'phase', RecitationPhase.idle)
            .having(
              (s) => s.located?.poemTitle,
              'kept title',
              'The Raven',
            ),
      ],
    );
    blocTest<RecitationCubit, RecitationState>(
      'locates mid-window recitation at its offset',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [candidate()]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('midnight dreary while I');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.located?.startToken, 'start', 3)
            .having((s) => s.score, 'score', 1.0)
            .having(
              (s) => s.feedback.map((w) => w.verdict),
              'verdicts',
              everyElement(isNot(WordVerdict.wrong)),
            ),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'discards transcripts that finish after stop',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return [candidate()];
        });
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        final pending = cubit.onTranscript('once upon a midnight');
        cubit.stop();
        await pending;
      },
      expect: () => [
        isA<RecitationState>().having(
          (s) => s.located,
          'listening unlocated',
          isNull,
        ),
        isA<RecitationState>()
            .having((s) => s.phase, 'phase', RecitationPhase.idle)
            .having((s) => s.located, 'stays unlocated', isNull),
      ],
    );

    for (final order in ['wide-first', 'narrow-first']) {
      blocTest<RecitationCubit, RecitationState>(
        'resolves overlapping windows identically ($order)',
        build: () {
          final wide = candidate(passageId: 9);
          final narrow = candidate(passageId: 2, startToken: 3, endToken: 8);
          when(
            () => poetryRepository.findCandidatePassages(any()),
          ).thenAnswer(
            (_) async =>
                order == 'wide-first' ? [wide, narrow] : [narrow, wide],
          );
          return RecitationCubit(poetryRepository: poetryRepository);
        },
        act: (cubit) async {
          cubit.start();
          await cubit.onTranscript('midnight dreary while I');
        },
        expect: () => [
          isA<RecitationState>(),
          isA<RecitationState>()
              .having((s) => s.located?.startToken, 'start', 3)
              .having((s) => s.located?.endToken, 'end', 8),
        ],
      );
    }

    blocTest<RecitationCubit, RecitationState>(
      'locates transcripts longer than the passage window',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [candidate()]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        final long = List.filled(
          6,
          'Once upon a midnight dreary while I pondered weak and weary',
        ).join(' ');
        await cubit.onTranscript(long);
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.located?.startToken, 'start', 0)
            .having((s) => s.score, 'score', 1.0)
            .having((s) => s.extraWords, 'extra words', greaterThan(0)),
      ],
    );

    test('closing during retrieval discards the result silently', () async {
      when(
        () => poetryRepository.findCandidatePassages(any()),
      ).thenAnswer((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return [candidate()];
      });
      final cubit = RecitationCubit(poetryRepository: poetryRepository);
      addTearDown(() async {
        if (!cubit.isClosed) await cubit.close();
      });
      cubit.start();
      final pending = cubit.onTranscript('once upon a midnight');
      await cubit.close();
      // Must not throw or emit on the closed cubit.
      await pending;
      expect(cubit.state.located, isNull);
    });

    blocTest<RecitationCubit, RecitationState>(
      'emits single-word hypothesis without querying the database',
      build: () => RecitationCubit(poetryRepository: poetryRepository),
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('Once');
      },
      expect: () => [
        isA<RecitationState>().having(
          (s) => s.phase,
          'phase',
          RecitationPhase.listening,
        ),
        isA<RecitationState>()
            .having((s) => s.hypothesis, 'hypothesis', 'Once')
            .having((s) => s.located, 'located', isNull),
      ],
      verify: (_) {
        verifyNever(() => poetryRepository.findCandidatePassages(any()));
      },
    );

    test(
      'coalesces concurrent lookups and emits live hypothesis immediately',
      () async {
        final first = Completer<List<RecitationCandidate>>();
        final second = Completer<List<RecitationCandidate>>();
        final queries = <List<String>>[];
        when(() => poetryRepository.findCandidatePassages(any())).thenAnswer((
          inv,
        ) {
          queries.add(List<String>.from(inv.positionalArguments[0] as List));
          return queries.length == 1 ? first.future : second.future;
        });

        final cubit = RecitationCubit(poetryRepository: poetryRepository);
        addTearDown(cubit.close);
        cubit.start();

        final f1 = cubit.onTranscript('once upon');
        final f2 = cubit.onTranscript('once upon a');
        final f3 = cubit.onTranscript('once upon a midnight');

        expect(cubit.state.hypothesis, 'once upon a midnight');
        expect(queries.length, 1);

        first.complete([candidate()]);
        await Future<void>.delayed(Duration.zero);
        expect(queries.length, 2);
        expect(queries[1], ['once', 'upon', 'a', 'midnight']);

        second.complete([candidate()]);
        await Future.wait([f1, f2, f3]);

        expect(cubit.state.located?.poemTitle, 'The Raven');
        expect(cubit.state.hypothesis, 'once upon a midnight');
        expect(queries.length, 2);
      },
    );

    test(
      'stop and restart during in-flight lookup discards stale result and '
      'runs the new take',
      () async {
        final first = Completer<List<RecitationCandidate>>();
        final second = Completer<List<RecitationCandidate>>();
        var calls = 0;
        when(() => poetryRepository.findCandidatePassages(any())).thenAnswer((
          _,
        ) {
          calls++;
          return calls == 1 ? first.future : second.future;
        });

        final cubit = RecitationCubit(poetryRepository: poetryRepository);
        addTearDown(cubit.close);
        cubit.start();
        final f1 = cubit.onTranscript('once upon a midnight');

        cubit
          ..stop()
          ..start();
        final f2 = cubit.onTranscript('midnight dreary while I');

        first.complete([candidate()]);
        await Future<void>.delayed(Duration.zero);
        expect(calls, 2);

        second.complete([candidate()]);
        await Future.wait([f1, f2]);

        expect(cubit.state.located?.startToken, 3);
        expect(cubit.state.hypothesis, 'midnight dreary while I');
      },
    );

    blocTest<RecitationCubit, RecitationState>(
      'catches non-Exception retrieval errors',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenThrow(StateError('worker crashed'));
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('once upon a midnight');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.hypothesis, 'hypothesis', 'once upon a midnight')
            .having((s) => s.error, 'error', isA<StateError>()),
      ],
    );

    test('extends free recitation incrementally across 32 lines without '
        're-querying the database', () async {
      final lines = [
        for (var i = 0; i < 32; i++)
          'stanza $i beneath the quiet moon at silver dawn',
      ];
      final fullBody = lines.join('\n');
      const totalTokens = 32 * 9;
      // Simulate real corpus: only returns a single 32-token window [0..32).
      final firstWindow = RecitationCandidate(
        passageId: 1,
        poemId: 42,
        poemKey: 'test:en:long',
        poemTitle: 'Long Poem',
        poemAuthorNames: 'Clara Bennett',
        poemBody: fullBody,
        startToken: 0,
        endToken: 32,
      );
      when(
        () => poetryRepository.findCandidatePassages(any()),
      ).thenAnswer((_) async => [firstWindow]);

      final cubit = RecitationCubit(poetryRepository: poetryRepository);
      addTearDown(cubit.close);
      cubit.start();

      // Recite line by line from line 1 through line 32.
      for (var i = 0; i < lines.length; i++) {
        await cubit.onTranscript(lines.take(i + 1).join(' '));
      }

      verify(() => poetryRepository.findCandidatePassages(any())).called(1);
      expect(cubit.state.located?.poemTitle, 'Long Poem');
      expect(cubit.state.located?.startToken, 0);
      expect(cubit.state.located?.endToken, totalTokens);
      expect(cubit.state.score, 1.0);
      expect(
        cubit.state.feedback.where((w) => w.verdict == WordVerdict.correct),
        hasLength(totalTokens),
      );
    });

    test('extends single long 32-line transcript past the 32-token '
        'candidate window', () async {
      final lines = [
        for (var i = 0; i < 32; i++)
          'stanza $i beneath the quiet moon at silver dawn',
      ];
      final fullBody = lines.join('\n');
      const totalTokens = 32 * 9;
      final firstWindow = RecitationCandidate(
        passageId: 1,
        poemId: 42,
        poemKey: 'test:en:long',
        poemTitle: 'Long Poem',
        poemAuthorNames: 'Clara Bennett',
        poemBody: fullBody,
        startToken: 0,
        endToken: 32,
      );
      when(
        () => poetryRepository.findCandidatePassages(any()),
      ).thenAnswer((_) async => [firstWindow]);

      final cubit = RecitationCubit(poetryRepository: poetryRepository);
      addTearDown(cubit.close);
      cubit.start();

      await cubit.onTranscript(lines.join(' '));

      expect(cubit.state.located?.poemTitle, 'Long Poem');
      expect(cubit.state.located?.startToken, 0);
      expect(cubit.state.located?.endToken, totalTokens);
      expect(cubit.state.score, 1.0);
      expect(
        cubit.state.feedback.where((w) => w.verdict == WordVerdict.correct),
        hasLength(totalTokens),
      );
    });

    test('falls back to FTS5 lookup when switching to unrelated text or '
        'exceeding poem length', () async {
      when(
        () => poetryRepository.findCandidatePassages(any()),
      ).thenAnswer((_) async => [candidate()]);

      final cubit = RecitationCubit(poetryRepository: poetryRepository);
      addTearDown(cubit.close);
      cubit.start();

      // Initial match against The Raven (12 tokens).
      await cubit.onTranscript('once upon a midnight dreary');
      expect(cubit.state.located?.poemTitle, 'The Raven');
      verify(() => poetryRepository.findCandidatePassages(any())).called(1);

      // Completely unrelated utterance fails _tryExtendLocated score check.
      await cubit.onTranscript('completely different poem words here now');
      verify(() => poetryRepository.findCandidatePassages(any())).called(1);

      // Re-locate, then pass > total + 16 tokens to hit length guard.
      await cubit.onTranscript('once upon a midnight');
      expect(cubit.state.located?.poemTitle, 'The Raven');
      final tooLong = List.filled(40, 'unrelated').join(' ');
      await cubit.onTranscript(tooLong);
      expect(cubit.state.located, isNull);
    });

    group('continuous multi-poem recitation', () {
      const poem1Body = 'alpha beta gamma delta epsilon zeta';
      const poem2Body = 'one two three four five six seven eight';
      const poem3Body = 'north south east west high low far near';

      const poem1 = RecitationCandidate(
        passageId: 10,
        poemId: 10,
        poemKey: 'test:en:1',
        poemTitle: 'Poem One',
        poemAuthorNames: 'Author One',
        poemBody: poem1Body,
        startToken: 0,
        endToken: 6,
      );
      const poem2 = RecitationCandidate(
        passageId: 20,
        poemId: 20,
        poemKey: 'test:en:2',
        poemTitle: 'Poem Two',
        poemAuthorNames: 'Author Two',
        poemBody: poem2Body,
        startToken: 0,
        endToken: 8,
      );
      const poem3 = RecitationCandidate(
        passageId: 30,
        poemId: 30,
        poemKey: 'test:en:3',
        poemTitle: 'Poem Three',
        poemAuthorNames: 'Author Three',
        poemBody: poem3Body,
        startToken: 0,
        endToken: 8,
      );

      List<RecitationCandidate> stubSearch(List<String> keys) {
        final joined = keys.join(' ');
        final hits = <RecitationCandidate>[];
        if (keys.any(
          (k) => const {'alpha', 'beta', 'gamma', 'delta'}.contains(k),
        )) {
          hits.add(poem1);
        }
        if (keys.any(
          (k) => const {'one', 'two', 'three', 'four'}.contains(k),
        )) {
          hits.add(poem2);
        }
        if (keys.any(
              (k) => const {'north', 'south', 'east', 'west'}.contains(k),
            ) ||
            joined.contains('north')) {
          hits.add(poem3);
        }
        return hits;
      }

      test(
        'automatically transitions across three consecutive poems',
        () async {
          when(
            () => poetryRepository.findCandidatePassages(any()),
          ).thenAnswer(
            (inv) async =>
                stubSearch(inv.positionalArguments[0] as List<String>),
          );

          final cubit = RecitationCubit(poetryRepository: poetryRepository);
          addTearDown(cubit.close);
          cubit.start();

          await cubit.onTranscript(poem1Body);
          expect(cubit.state.located?.poemId, 10);
          expect(cubit.state.trailingAfterEnd, isFalse);

          // Two words of poem 2 set trailingAfterEnd without probing yet.
          await cubit.onTranscript('$poem1Body one two');
          expect(cubit.state.located?.poemId, 10);
          expect(cubit.state.trailingAfterEnd, isTrue);

          // Third word triggers automatic transition to poem 2.
          await cubit.onTranscript('$poem1Body one two three');
          expect(cubit.state.completed, hasLength(1));
          expect(cubit.state.completed.first.passage.poemId, 10);
          expect(cubit.state.completed.first.score, 1.0);
          expect(cubit.state.located?.poemId, 20);
          expect(cubit.state.trailingAfterEnd, isFalse);
          expect(cubit.state.hypothesis, 'one two three');

          // Continue through poem 2 into poem 3.
          await cubit.onTranscript('$poem1Body $poem2Body north south east');
          expect(cubit.state.completed, hasLength(2));
          expect(cubit.state.completed[1].passage.poemId, 20);
          expect(cubit.state.completed[1].score, 1.0);
          expect(cubit.state.located?.poemId, 30);
          expect(cubit.state.score, 1.0);
          expect(cubit.state.hypothesis, 'north south east');
        },
      );

      test(
        'rescores disputed span after poem transition with segStart > 0',
        () async {
          when(
            () => poetryRepository.findCandidatePassages(any()),
          ).thenAnswer(
            (inv) async =>
                stubSearch(inv.positionalArguments[0] as List<String>),
          );
          var rescoreCalls = 0;
          final cubit = RecitationCubit(
            poetryRepository: poetryRepository,
            rescoreSpan:
                ({
                  required t0Ms,
                  required t1Ms,
                  required leftContext,
                  required expectedSpan,
                  required rightContext,
                  heardSpan,
                  ilmWeight = 0.2,
                }) async {
                  rescoreCalls++;
                  return const AcousticRescoreResult(
                    expectedScore: -1,
                    heardScore: -2.5,
                    deltaScore: 1.5,
                    expectedMinTokenLogp: -0.5,
                    heardMinTokenLogp: -1.8,
                    expectedTokenCount: 1,
                    heardTokenCount: 1,
                    frameCount: 12,
                  );
                },
          );
          addTearDown(cubit.close);
          cubit.start();

          List<TimedToken> makeTokens(String text) {
            final words = text.split(' ');
            return [
              for (var i = 0; i < words.length; i++)
                TimedToken(
                  text: i == 0 ? words[i] : ' ${words[i]}',
                  t0Ms: i * 200,
                  t1Ms: (i + 1) * 200,
                ),
            ];
          }

          await cubit.onTranscript(poem1Body, tokens: makeTokens(poem1Body));
          const hypOk = '$poem1Body one two three four five six seven eight';
          await cubit.onTranscript(hypOk, tokens: makeTokens(hypOk));
          const hypErr = '$poem1Body one two wrong four five six seven eight';
          await cubit.onTranscript(hypErr, tokens: makeTokens(hypErr));
          expect(cubit.state.located?.poemId, 20);
          expect(rescoreCalls, greaterThan(0));
          // Short token list (length < segStart) hits empty activeTimings
          // slice.
          const hypErr2 = '$poem1Body one two other four five six seven eight';
          await cubit.onTranscript(
            hypErr2,
            tokens: const [TimedToken(text: 'a', t0Ms: 0, t1Ms: 40)],
          );
        },
      );

      test('keeps 1-2 mispronounced trailing words on poem 1', () async {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer(
          (inv) async => stubSearch(inv.positionalArguments[0] as List<String>),
        );

        final cubit = RecitationCubit(poetryRepository: poetryRepository);
        addTearDown(cubit.close);
        cubit.start();

        await cubit.onTranscript('alpha beta gamma delta epsilon');
        await cubit.onTranscript(
          'alpha beta gamma delta epsilon oops one two three four',
        );

        expect(cubit.state.completed, hasLength(1));
        final p1 = cubit.state.completed.first;
        expect(p1.passage.poemId, 10);
        expect(p1.feedback.last.verdict, WordVerdict.wrong);
        expect(p1.feedback.last.heard, 'oops');
        expect(cubit.state.located?.poemId, 20);
        expect(cubit.state.extraWords, 0);
      });

      test('skips short and long filler between poems cleanly', () async {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer(
          (inv) async => stubSearch(inv.positionalArguments[0] as List<String>),
        );

        final cubit = RecitationCubit(poetryRepository: poetryRepository);
        addTearDown(cubit.close);
        cubit.start();

        await cubit.onTranscript(poem1Body);
        // Short filler (5 words <= 12).
        await cubit.onTranscript(
          '$poem1Body now let me recite another one two three four',
        );
        expect(cubit.state.completed, hasLength(1));
        expect(cubit.state.completed.first.score, 1.0);
        expect(cubit.state.completed.first.extraWords, 0);
        expect(cubit.state.located?.poemId, 20);
        expect(cubit.state.extraWords, 0);

        // Long filler (15 words > _maxProbeTokens = 12) before poem 3.
        final longFiller = List.generate(15, (i) => 'chatter$i').join(' ');
        await cubit.onTranscript(
          '$poem1Body now let me recite another '
          '$poem2Body $longFiller north south east west',
        );
        expect(cubit.state.completed, hasLength(2));
        expect(cubit.state.completed[1].passage.poemId, 20);
        expect(cubit.state.completed[1].extraWords, 0);
        expect(cubit.state.located?.poemId, 30);
        expect(cubit.state.extraWords, 0);
      });

      test(
        'mid-poem switch requires 4 strong matches while 3-word stumble stays',
        () async {
          const longPoem1 = RecitationCandidate(
            passageId: 11,
            poemId: 11,
            poemKey: 'test:en:long1',
            poemTitle: 'Long One',
            poemAuthorNames: 'Author One',
            poemBody:
                'alpha beta gamma delta epsilon zeta eta theta '
                'iota kappa lambda mu nu xi omicron pi',
            startToken: 0,
            endToken: 16,
          );
          when(() => poetryRepository.findCandidatePassages(any())).thenAnswer(
            (inv) async {
              final keys = inv.positionalArguments[0] as List<String>;
              if (keys.contains('alpha')) return [longPoem1];
              if (keys.contains('one')) return [poem2];
              return [];
            },
          );

          final cubit = RecitationCubit(poetryRepository: poetryRepository);
          addTearDown(cubit.close);
          cubit.start();

          await cubit.onTranscript('alpha beta gamma delta epsilon');
          expect(cubit.state.located?.poemId, 11);

          // 3 words of poem 2 mid-poem should NOT switch (threshold is 4).
          await cubit.onTranscript(
            'alpha beta gamma delta epsilon one two three',
          );
          expect(cubit.state.located?.poemId, 11);
          expect(cubit.state.completed, isEmpty);

          // 4th strong word switches mid-poem cleanly.
          await cubit.onTranscript(
            'alpha beta gamma delta epsilon one two three four',
          );
          expect(cubit.state.completed, hasLength(1));
          expect(cubit.state.completed.first.passage.poemId, 11);
          expect(cubit.state.located?.poemId, 20);
          expect(cubit.state.score, 1.0);
        },
      );

      test('stays on poem 1 when trailing words match no other poem', () async {
        when(() => poetryRepository.findCandidatePassages(any())).thenAnswer(
          (inv) async {
            final keys = inv.positionalArguments[0] as List<String>;
            return keys.contains('alpha') ? [poem1] : [];
          },
        );

        final cubit = RecitationCubit(poetryRepository: poetryRepository);
        addTearDown(cubit.close);
        cubit.start();

        await cubit.onTranscript(poem1Body);
        await cubit.onTranscript('$poem1Body random filler words here now');
        expect(cubit.state.completed, isEmpty);
        expect(cubit.state.located?.poemId, 10);
        expect(cubit.state.trailingAfterEnd, isTrue);
      });

      test('repeating the same poem after finishing commits take 1', () async {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [poem1]);

        final cubit = RecitationCubit(poetryRepository: poetryRepository);
        addTearDown(cubit.close);
        cubit.start();

        await cubit.onTranscript(poem1Body);
        await cubit.onTranscript('$poem1Body alpha beta gamma delta');

        expect(cubit.state.completed, hasLength(1));
        expect(cubit.state.completed.first.passage.poemId, 10);
        expect(cubit.state.located?.poemId, 10);
        expect(cubit.state.hypothesis, 'alpha beta gamma delta');
      });

      test(
        'backward walk recovers opening tokens outside probeKeys window',
        () async {
          const longPoem2 = RecitationCandidate(
            passageId: 21,
            poemId: 21,
            poemKey: 'test:en:long2',
            poemTitle: 'Long Two',
            poemAuthorNames: 'Author Two',
            poemBody: 'w0 w1 w2 w3 w4 w5 w6 w7 w8 w9 w10 w11 w12 w13 w14 w15',
            startToken: 0,
            endToken: 10,
          );
          when(() => poetryRepository.findCandidatePassages(any())).thenAnswer(
            (inv) async {
              final keys = inv.positionalArguments[0] as List<String>;
              if (keys.contains('alpha')) return [poem1];
              if (keys.contains('w3') && keys.contains('w14')) {
                return [longPoem2];
              }
              return [];
            },
          );

          final cubit = RecitationCubit(poetryRepository: poetryRepository);
          addTearDown(cubit.close);
          cubit.start();

          await cubit.onTranscript(poem1Body);
          // Leading 12-token window (10 filler + w0..w1) misses; trailing
          // 12-token window (w3..w14) hits, so backward walk recovers w0..w2
          // and endToken extends from 10 to cover w10..w14.
          const filler = 'f0 f1 f2 f3 f4 f5 f6 f7 f8 f9';
          const poem2Tokens =
              'w0 w1 w2 w3 w4 w5 w6 w7 w8 w9 w10 w11 w12 w13 w14';
          await cubit.onTranscript('$poem1Body $filler $poem2Tokens');

          expect(cubit.state.completed, hasLength(1));
          expect(cubit.state.located?.poemId, 21);
          expect(cubit.state.located?.startToken, 0);
          expect(cubit.state.located?.endToken, 16);
          expect(cubit.state.hypothesis, poem2Tokens);
        },
      );

      test(
        'splits multiple poems arriving in one large transcript batch',
        () async {
          when(
            () => poetryRepository.findCandidatePassages(any()),
          ).thenAnswer(
            (inv) async =>
                stubSearch(inv.positionalArguments[0] as List<String>),
          );

          final cubit = RecitationCubit(poetryRepository: poetryRepository);
          addTearDown(cubit.close);
          cubit.start();

          await cubit.onTranscript(poem1Body);
          // Jump straight to poem 1 + poem 2 + poem 3 in a single transcript.
          await cubit.onTranscript('$poem1Body $poem2Body $poem3Body');

          expect(cubit.state.completed, hasLength(2));
          expect(cubit.state.completed[0].passage.poemId, 10);
          expect(cubit.state.completed[1].passage.poemId, 20);
          expect(cubit.state.located?.poemId, 30);
          expect(cubit.state.score, 1.0);
        },
      );

      test(
        'manual nextPoem commits, survives prefix drift, and resets on start',
        () async {
          when(
            () => poetryRepository.findCandidatePassages(any()),
          ).thenAnswer(
            (inv) async =>
                stubSearch(inv.positionalArguments[0] as List<String>),
          );

          final cubit = RecitationCubit(poetryRepository: poetryRepository);
          addTearDown(cubit.close);

          // Ignored while idle or unlocated.
          expect(cubit.nextPoem(), isNull);
          cubit.start();
          expect(cubit.nextPoem(), isNull);

          await cubit.onTranscript(poem1Body);
          final committed = cubit.nextPoem();
          expect(committed?.passage.poemId, 10);
          expect(cubit.state.located, isNull);
          expect(cubit.state.hypothesis, isEmpty);
          expect(cubit.state.completed, hasLength(1));

          // Empty active tail after manual advance clears hypothesis cleanly.
          await cubit.onTranscript(poem1Body);
          expect(cubit.state.hypothesis, isEmpty);
          expect(cubit.state.completed, hasLength(1));

          // Completely replaced transcript misses anchors and clamps cursor.
          await cubit.onTranscript('completely replaced text');
          expect(cubit.state.located, isNull);
          expect(cubit.state.completed, hasLength(1));

          // Reset and verify anchor-drift recovery.
          cubit.start();
          await cubit.onTranscript(poem1Body);
          cubit.nextPoem();

          // Prefix drift (+1 token in poem 1) recovered via prefix anchor.
          await cubit.onTranscript('uh $poem1Body one two three four');
          expect(cubit.state.located?.poemId, 20);
          expect(cubit.state.hypothesis, 'one two three four');

          // Start anchor drift (+1 token earlier) recovered via start anchor.
          await cubit.onTranscript('uh oh $poem1Body one two three four five');
          expect(cubit.state.located?.poemId, 20);
          expect(cubit.state.hypothesis, 'one two three four five');

          // Starting a fresh take clears completed history.
          cubit.start();
          expect(cubit.state.completed, isEmpty);
          expect(cubit.state.located, isNull);
        },
      );

      test(
        'manual nextPoem is ignored in targeted mode and clears on empty text',
        () async {
          const target = RecitationTarget(
            poemId: 10,
            poemKey: 'test:en:1',
            poemTitle: 'Poem One',
            poemBody: poem1Body,
          );
          final cubit = RecitationCubit(
            poetryRepository: poetryRepository,
            target: target,
          );
          addTearDown(cubit.close);
          cubit.start();

          await cubit.onTranscript('alpha beta');
          expect(cubit.state.located?.poemId, 10);
          expect(cubit.nextPoem(), isNull);

          await cubit.onTranscript('   ');
          expect(cubit.state.located, isNull);
          expect(cubit.state.hypothesis, '   ');
        },
      );

      test(
        'coalesces transcripts during next-poem probe and handles errors',
        () async {
          final probe = Completer<List<RecitationCandidate>>();
          var calls = 0;
          when(() => poetryRepository.findCandidatePassages(any())).thenAnswer((
            inv,
          ) {
            calls++;
            if (calls == 1) return Future.value([poem1]);
            if (calls == 2) return probe.future;
            return Future.error(StateError('probe failed'));
          });

          final cubit = RecitationCubit(poetryRepository: poetryRepository);
          addTearDown(cubit.close);
          cubit.start();

          await cubit.onTranscript(poem1Body);
          final f1 = cubit.onTranscript('$poem1Body unrelated one two');
          // Queues _pendingText while probe runs (hits _displayHypothesis).
          final f2 = cubit.onTranscript('$poem1Body one two three four');
          // Empty probe keeps poem 1, then loops to _pendingText and fails.
          probe.complete([]);
          await Future.wait([f1, f2]);
          expect(cubit.state.error, isA<StateError>());
          expect(cubit.state.located?.poemId, 10);
        },
      );

      test(
        'handles queued transcript with short tail inside lookup loop',
        () async {
          final first = Completer<List<RecitationCandidate>>();
          when(
            () => poetryRepository.findCandidatePassages(any()),
          ).thenAnswer((_) => first.future);

          final cubit = RecitationCubit(poetryRepository: poetryRepository);
          addTearDown(cubit.close);
          cubit.start();

          final f1 = cubit.onTranscript('alpha beta gamma');
          final f2 = cubit.onTranscript('$poem1Body one two');
          first.complete([poem1]);
          await Future.wait([f1, f2]);
          expect(cubit.state.located?.poemId, 10);
          expect(cubit.state.trailingAfterEnd, isTrue);
        },
      );

      test(
        'handles queued transcript shrinking below 2 active keys after '
        'transition',
        () async {
          final probe = Completer<List<RecitationCandidate>>();
          var calls = 0;
          when(() => poetryRepository.findCandidatePassages(any())).thenAnswer((
            _,
          ) {
            calls++;
            return calls == 1 ? Future.value([poem1]) : probe.future;
          });

          final cubit = RecitationCubit(poetryRepository: poetryRepository);
          addTearDown(cubit.close);
          cubit.start();

          await cubit.onTranscript(poem1Body);
          final f1 = cubit.onTranscript('$poem1Body one two three');
          final f2 = cubit.onTranscript('$poem1Body one');
          probe.complete([poem2]);
          await Future.wait([f1, f2]);

          expect(cubit.state.completed, hasLength(1));
          expect(cubit.state.located, isNull);
          expect(cubit.state.hypothesis, 'one');
        },
      );

      test('discards invalidated next-poem probe after stop', () async {
        final probe = Completer<List<RecitationCandidate>>();
        var calls = 0;
        when(() => poetryRepository.findCandidatePassages(any())).thenAnswer((
          _,
        ) {
          calls++;
          return calls == 1 ? Future.value([poem1]) : probe.future;
        });

        final cubit = RecitationCubit(poetryRepository: poetryRepository);
        addTearDown(cubit.close);
        cubit.start();

        await cubit.onTranscript(poem1Body);
        final pending = cubit.onTranscript('$poem1Body one two three');
        cubit.stop();
        probe.complete([poem2]);
        await pending;

        expect(cubit.state.phase, RecitationPhase.idle);
        expect(cubit.state.completed, isEmpty);
        expect(cubit.state.located?.poemId, 10);
      });
    });

    blocTest<RecitationCubit, RecitationState>(
      'accepts Cyrillic ASR output for French and English words in Onegin',
      build: () => RecitationCubit(
        poetryRepository: poetryRepository,
        target: const RecitationTarget(
          poemId: 42,
          poemKey: 'onegin-ch1',
          poemTitle: 'Евгений Онегин',
          poemBody:
              'Как dandy лондонский одет\n'
              'Пред ним roast-beef окровавленный\n'
              'comme il faut',
        ),
      ),
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript(
          'Как денди лондонский одет '
          'Пред ним ростбиф окровавленный '
          'комильфо',
        );
      },
      expect: () => [
        isA<RecitationState>().having(
          (s) => s.phase,
          'phase',
          RecitationPhase.listening,
        ),
        isA<RecitationState>()
            .having((s) => s.score, 'score', 1.0)
            .having((s) => s.extraWords, 'extraWords', 0)
            .having(
              (s) => s.feedback.map((w) => w.verdict),
              'all spoken words correct',
              everyElement(WordVerdict.correct),
            ),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      "matches Monsieur l'Abbé via injected Phonemizer",
      build: () => RecitationCubit(
        poetryRepository: poetryRepository,
        phonemizer: const _FakePhonemizer({
          ('fr', 'monsieur'): 'məsjˈø',
          ('fr', "l'abbé"): 'labˈe',
          ('ru', 'месье'): 'mʲˈesʲjə',
          ('ru', 'лабе'): 'ɫˈabʲɪ',
        }),
        target: const RecitationTarget(
          poemId: 43,
          poemKey: 'onegin-ch1-st3',
          poemTitle: 'Евгений Онегин',
          poemBody: "Monsieur l'Abbé, француз убогой",
        ),
      ),
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('месье лабе француз убогой');
      },
      expect: () => [
        isA<RecitationState>().having(
          (s) => s.phase,
          'phase',
          RecitationPhase.listening,
        ),
        isA<RecitationState>()
            .having((s) => s.score, 'score', 1.0)
            .having((s) => s.extraWords, 'extraWords', 0)
            .having(
              (s) => s.feedback.map((w) => w.verdict),
              'all spoken words correct',
              everyElement(WordVerdict.correct),
            ),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'prefers contiguous chunk over fragmented match with higher gaps',
      build: () {
        final fragmented = candidate(
          poemTitle: 'Fragmented',
          body: 'p a x b c',
          endToken: 5,
        );
        final contiguous = candidate(
          poemId: 2,
          passageId: 2,
          poemTitle: 'Contiguous',
          body: 'p q a b c',
          endToken: 5,
        );
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [fragmented, contiguous]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('a b c');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.located?.poemId, 'poemId', 2)
            .having((s) => s.located?.startToken, 'startToken', 2),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'prefers startToken 0 on repeated refrain and 1-word missed opening',
      build: () {
        final refrain = candidate(
          body: 'once upon a midnight foo bar baz once upon a midnight dreary',
        );
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [refrain]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('upon a midnight');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>().having(
          (s) => s.located?.startToken,
          'startToken',
          0,
        ),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'breaks quality ties by score, earlier non-zero startToken, and poemId',
      build: () {
        final lowerScore = candidate(
          body: 'a b c d',
          endToken: 4,
        );
        final higherScore = candidate(
          poemId: 2,
          passageId: 2,
          body: 'a b c',
          endToken: 3,
        );
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [lowerScore, higherScore]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('x a b c');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.located?.poemId, 'poemId', 2)
            .having((s) => s.score, 'score', 1.0),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'breaks score ties by earlier non-zero startToken and then poemId',
      build: () {
        final repeated = candidate(
          body: 'p0 p1 a b c p2 a b c',
          endToken: 9,
        );
        final sameBodyOtherPoem = candidate(
          poemId: 2,
          passageId: 2,
          body: 'p0 p1 a b c p2 a b c',
          endToken: 9,
        );
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) async => [sameBodyOtherPoem, repeated]);
        return RecitationCubit(poetryRepository: poetryRepository);
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('a b c');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.located?.poemId, 'poemId', 1)
            .having((s) => s.located?.startToken, 'startToken', 2),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'matches digits returned by GigaAM in target mode via lazy CLDR preload',
      build: () => RecitationCubit(
        poetryRepository: poetryRepository,
        numberNormalizer: CldrNumberNormalizer(
          loadAsset: (path) => File(path).readAsString(),
        ),
        target: const RecitationTarget(
          poemId: 10,
          poemKey: 'pushkin-33',
          poemTitle: 'Сказка о царе Салтане',
          language: 'ru',
          poemBody: 'Тридцать три богатыря\nВ чешуе как жар горя',
        ),
      ),
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('33 богатыря в чешуе как жар горя');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.score, 'score', 1.0)
            .having((s) => s.extraWords, 'extraWords', 0)
            .having(
              (s) => s.feedback.map((w) => w.verdict),
              'all verdicts',
              everyElement(WordVerdict.correct),
            ),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'locates Russian poem in free mode when GigaAM emits ordinal digits',
      build: () {
        const poemBody = 'Двадцать первого. Ночь. Понедельник.';
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer(
          (_) async => [
            candidate(
              poemId: 21,
              poemTitle: 'Двадцать первого',
              authorNames: 'Анна Ахматова',
              language: 'ru',
              body: poemBody,
              endToken: 4,
            ),
          ],
        );
        return RecitationCubit(
          poetryRepository: poetryRepository,
          numberNormalizer: CldrNumberNormalizer(
            loadAsset: (path) => File(path).readAsString(),
          ),
        );
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('21-го ночь понедельник');
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>()
            .having((s) => s.located?.poemId, 'poemId', 21)
            .having((s) => s.score, 'score', 1.0)
            .having((s) => s.extraWords, 'extraWords', 0)
            .having(
              (s) => s.feedback.map((w) => w.verdict),
              'all verdicts',
              everyElement(WordVerdict.correct),
            ),
      ],
    );

    blocTest<RecitationCubit, RecitationState>(
      'lazily preloads CLDR rules for probe window transitions with digits',
      build: () {
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((invocation) async {
          final keys = invocation.positionalArguments.first as List<String>;
          if (keys.contains('once')) {
            return [candidate(body: 'Once upon a midnight', endToken: 4)];
          }
          return [
            candidate(
              poemId: 21,
              poemTitle: 'Двадцать первого',
              authorNames: 'Анна Ахматова',
              language: 'ru',
              body: 'Двадцать первого. Ночь. Понедельник. Вечер.',
              endToken: 5,
            ),
          ];
        });
        return RecitationCubit(
          poetryRepository: poetryRepository,
          numberNormalizer: CldrNumberNormalizer(
            loadAsset: (path) => File(path).readAsString(),
          ),
        );
      },
      act: (cubit) async {
        cubit.start();
        await cubit.onTranscript('once upon a midnight');
        await cubit.onTranscript(
          'once upon a midnight 21-го ночь понедельник вечер',
        );
      },
      expect: () => [
        isA<RecitationState>(),
        isA<RecitationState>().having((s) => s.located?.poemId, 'poemId', 1),
        isA<RecitationState>().having((s) => s.located?.poemId, 'poemId', 21),
      ],
    );

    test('preloads CLDR rules when expected target contains digits', () async {
      final normalizer = CldrNumberNormalizer(
        loadAsset: (path) => File(path).readAsString(),
      );
      final cubit = RecitationCubit(
        poetryRepository: poetryRepository,
        numberNormalizer: normalizer,
        target: const RecitationTarget(
          poemId: 19,
          poemKey: 'pushkin-19',
          poemTitle: '19 июля',
          language: 'ru',
          poemBody: '19 июля 1825',
        ),
      );
      addTearDown(cubit.close);
      cubit.start();
      await cubit.onTranscript(
        'девятнадцатого июля тысяча восемьсот двадцать пятого',
      );
      expect(cubit.state.score, 1.0);
      expect(cubit.state.extraWords, 0);
    });

    test(
      'discards stale target, FTS, and probe results on stop during preload',
      () async {
        // Target mode cancellation.
        final targetGate = Completer<String>();
        final targetCubit = RecitationCubit(
          poetryRepository: poetryRepository,
          numberNormalizer: CldrNumberNormalizer(
            loadAsset: (path) => targetGate.future,
          ),
          target: const RecitationTarget(
            poemId: 10,
            poemKey: 'pushkin-33',
            poemTitle: '33',
            language: 'ru',
            poemBody: 'Тридцать три богатыря',
          ),
        );
        addTearDown(targetCubit.close);
        targetCubit.start();
        final targetFuture = targetCubit.onTranscript('33 богатыря');
        targetCubit.stop();
        targetGate.complete('{}');
        await targetFuture;
        expect(targetCubit.state.located, isNull);

        // Free FTS lookup mode cancellation.
        final ftsGate = Completer<String>();
        when(() => poetryRepository.findCandidatePassages(any())).thenAnswer(
          (_) async => [
            candidate(
              poemId: 21,
              language: 'ru',
              body: 'Двадцать первого. Ночь. Понедельник.',
              endToken: 4,
            ),
          ],
        );
        final ftsCubit = RecitationCubit(
          poetryRepository: poetryRepository,
          numberNormalizer: CldrNumberNormalizer(
            loadAsset: (path) => ftsGate.future,
          ),
        );
        addTearDown(ftsCubit.close);
        ftsCubit.start();
        final ftsFuture = ftsCubit.onTranscript('21-го ночь понедельник');
        await Future<void>.delayed(Duration.zero);
        ftsCubit.stop();
        ftsGate.complete('{}');
        await ftsFuture;
        expect(ftsCubit.state.located, isNull);

        // Probe window mode cancellation.
        final probeGate = Completer<String>();
        when(() => poetryRepository.findCandidatePassages(any())).thenAnswer((
          invocation,
        ) async {
          final keys = invocation.positionalArguments.first as List<String>;
          if (keys.contains('once')) {
            return [candidate(body: 'Once upon a midnight', endToken: 4)];
          }
          return [
            candidate(
              poemId: 21,
              language: 'ru',
              body: 'Двадцать первого. Ночь. Понедельник. Вечер.',
              endToken: 5,
            ),
          ];
        });
        final probeCubit = RecitationCubit(
          poetryRepository: poetryRepository,
          numberNormalizer: CldrNumberNormalizer(
            loadAsset: (path) => probeGate.future,
          ),
        );
        addTearDown(probeCubit.close);
        probeCubit.start();
        await probeCubit.onTranscript('once upon a midnight');
        final probeFuture = probeCubit.onTranscript(
          'once upon a midnight 21-го ночь понедельник вечер',
        );
        await Future<void>.delayed(Duration.zero);
        probeCubit.stop();
        probeGate.complete('{}');
        await probeFuture;
        expect(probeCubit.state.located?.poemId, 1);
      },
    );

    test('scores 1:M spoken numbers at 1.0 in partial recitation', () async {
      const body =
          'In 1984 the moon was bright and clear over the silent valley';
      final numNormalizer = CldrNumberNormalizer(
        loadAsset: (path) => File(path).readAsString(),
      );
      when(
        () => poetryRepository.findCandidatePassages(any()),
      ).thenAnswer(
        (_) async => [candidate(body: body)],
      );
      final numCubit = RecitationCubit(
        poetryRepository: poetryRepository,
        numberNormalizer: numNormalizer,
      );
      addTearDown(numCubit.close);
      numCubit.start();
      await numCubit.onTranscript('in nineteen eighty four the moon');
      expect(numCubit.state.located, isNotNull);
      expect(numCubit.state.score, 1.0);
    });

    test('reduces partial recitation score when a word is skipped', () async {
      when(
        () => poetryRepository.findCandidatePassages(any()),
      ).thenAnswer((_) async => [candidate()]);
      final skipCubit = RecitationCubit(poetryRepository: poetryRepository);
      addTearDown(skipCubit.close);
      skipCubit.start();
      // 4 matched (once, upon, midnight, dreary) + 1 skipped (a) = 4/5 = 0.8.
      await skipCubit.onTranscript('once upon midnight dreary');
      expect(skipCubit.state.located, isNotNull);
      expect(skipCubit.state.score, 0.8);
    });

    test('preloads number normalizer on fast extension path', () async {
      const body = 'Once upon a midnight dreary in 19 the moon was bright';
      var loads = 0;
      final numNormalizer = CldrNumberNormalizer(
        loadAsset: (path) {
          loads++;
          return File(path).readAsString();
        },
      );
      when(
        () => poetryRepository.findCandidatePassages(any()),
      ).thenAnswer(
        (_) async => [candidate(body: body, language: 'en', endToken: 4)],
      );
      final extCubit = RecitationCubit(
        poetryRepository: poetryRepository,
        numberNormalizer: numNormalizer,
      );
      addTearDown(extCubit.close);
      extCubit.start();
      // Initial locate window [0, 4) has no digits.
      await extCubit.onTranscript('once upon a midnight');
      expect(extCubit.state.located, isNotNull);
      expect(loads, 0);
      // Fast extension path extends past token 4 and sees expected '19'.
      await extCubit.onTranscript('once upon a midnight dreary in nineteen');
      expect(loads, greaterThan(0));
      expect(extCubit.state.feedback[6].verdict, WordVerdict.correct);
      expect(extCubit.state.score, 1.0);
    });

    test(
      'aborts lookup-loop number normalizer preload when attempt is superseded '
      'mid-load',
      () async {
        const body = 'Once upon a midnight dreary in 19 the moon was bright';
        final lookupGate = Completer<List<RecitationCandidate>>();
        final cldrGate = Completer<String>();
        String? requestedPath;
        final numNormalizer = CldrNumberNormalizer(
          loadAsset: (path) {
            requestedPath = path;
            return cldrGate.future;
          },
        );
        var lookups = 0;
        when(
          () => poetryRepository.findCandidatePassages(any()),
        ).thenAnswer((_) {
          lookups++;
          if (lookups == 1) return lookupGate.future;
          return Future.value([
            candidate(body: body, language: 'en', endToken: 4),
          ]);
        });
        final cubit = RecitationCubit(
          poetryRepository: poetryRepository,
          numberNormalizer: numNormalizer,
        );
        addTearDown(cubit.close);
        cubit.start();

        // Start iteration 1 (in flight while state.located is still null).
        final loopFuture = cubit.onTranscript('once upon a midnight');
        await Future<void>.delayed(Duration.zero);

        // Queue a follow-up transcript containing 'nineteen' so iteration 2
        // runs inside _runLookupLoop with state.located non-null.
        unawaited(
          cubit.onTranscript('once upon a midnight dreary in nineteen'),
        );
        lookupGate.complete([
          candidate(body: body, language: 'en', endToken: 4),
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(requestedPath, isNotNull);

        cubit.stop();
        cldrGate.complete(File(requestedPath!).readAsStringSync());
        await loopFuture;
        expect(cubit.state.phase, RecitationPhase.idle);
      },
    );

    test('setLanguageFilter updates language passed to repository', () async {
      final seen = <String?>[];
      when(
        () => poetryRepository.findCandidatePassages(
          any(),
          language: any(named: 'language'),
        ),
      ).thenAnswer((inv) async {
        seen.add(inv.namedArguments[#language] as String?);
        return const [];
      });
      final langCubit = RecitationCubit(
        poetryRepository: poetryRepository,
        languageFilter: 'ru',
      );
      addTearDown(langCubit.close);
      langCubit.start();
      await langCubit.onTranscript('hello world test');
      langCubit.setLanguageFilter('en');
      await langCubit.onTranscript('hello world test');
      langCubit.setLanguageFilter('');
      await langCubit.onTranscript('hello world test');
      expect(seen, ['ru', 'en', null]);
    });
  });

  group('acoustic span rescoring verification', () {
    const poem = 'мороз и солнце день чудесный';

    RecitationTarget makeTarget() => const RecitationTarget(
      poemId: 42,
      poemKey: 'p42',
      poemTitle: 'Зимнее утро',
      poemAuthorNames: 'Пушкин',
      language: 'ru',
      poemBody: poem,
    );

    List<TimedToken> tokensFor(String text) {
      final words = text.split(' ');
      return [
        for (var i = 0; i < words.length; i++)
          TimedToken(
            text: i == 0 ? words[i] : ' ${words[i]}',
            t0Ms: i * 200,
            t1Ms: i * 200 + 160,
          ),
      ];
    }

    test('promotes false ASR substitution and caches verdict', () async {
      var calls = 0;
      final cubit = RecitationCubit(
        poetryRepository: MockPoetryRepository(),
        target: makeTarget(),
        rescoreSpan:
            ({
              required t0Ms,
              required t1Ms,
              required leftContext,
              required expectedSpan,
              required rightContext,
              heardSpan,
              ilmWeight = 0.2,
            }) async {
              calls++;
              expect(leftContext, 'мороз');
              expect(expectedSpan, 'и');
              expect(heardSpan, 'а');
              expect(rightContext, 'солнце');
              return const AcousticRescoreResult(
                expectedScore: -1,
                heardScore: -2.5,
                deltaScore: 1.5,
                expectedMinTokenLogp: -0.6,
                heardMinTokenLogp: -1.8,
                expectedTokenCount: 1,
                heardTokenCount: 1,
                frameCount: 15,
              );
            },
      )..start();
      addTearDown(cubit.close);

      const hyp = 'мороз а солнце день чудесный';
      await cubit.onTranscript(hyp, tokens: tokensFor(hyp));
      expect(cubit.state.feedback[1].verdict, WordVerdict.correct);
      expect(cubit.state.score, 1.0);
      expect(calls, 1);

      // Identical span uses cache instead of calling rescoreSpan again.
      await cubit.onTranscript(hyp, tokens: tokensFor(hyp));
      expect(calls, 1);
      expect(cubit.state.feedback[1].verdict, WordVerdict.correct);
    });

    test('keeps real error wrong when delta or min_token_logp fails', () async {
      final cubit = RecitationCubit(
        poetryRepository: MockPoetryRepository(),
        target: makeTarget(),
        rescoreSpan:
            ({
              required t0Ms,
              required t1Ms,
              required leftContext,
              required expectedSpan,
              required rightContext,
              heardSpan,
              ilmWeight = 0.2,
            }) async => const AcousticRescoreResult(
              expectedScore: -3,
              heardScore: -2,
              deltaScore: -1,
              expectedMinTokenLogp: -3.2,
              heardMinTokenLogp: -0.9,
              expectedTokenCount: 1,
              heardTokenCount: 1,
              frameCount: 12,
            ),
      )..start();
      addTearDown(cubit.close);

      const hyp = 'мороз а солнце день чудесный';
      await cubit.onTranscript(hyp, tokens: tokensFor(hyp));
      expect(cubit.state.feedback[1].verdict, WordVerdict.wrong);
      expect(cubit.state.feedback[1].heard, 'а');
    });

    test(
      'defers unanchored error until isFinal and rescues deletion',
      () async {
        var calls = 0;
        final cubit = RecitationCubit(
          poetryRepository: MockPoetryRepository(),
          target: makeTarget(),
          rescoreSpan:
              ({
                required t0Ms,
                required t1Ms,
                required leftContext,
                required expectedSpan,
                required rightContext,
                heardSpan,
                ilmWeight = 0.2,
              }) async {
                calls++;
                return const AcousticRescoreResult(
                  expectedScore: -1.2,
                  heardScore: -2.4,
                  deltaScore: 1.2,
                  expectedMinTokenLogp: -0.8,
                  heardMinTokenLogp: -1.9,
                  expectedTokenCount: 1,
                  heardTokenCount: 0,
                  frameCount: 14,
                );
              },
        )..start();
        addTearDown(cubit.close);

        const hypTrailing = 'мороз и солнце день чудесной';
        await cubit.onTranscript(hypTrailing, tokens: tokensFor(hypTrailing));
        expect(calls, 0);
        expect(cubit.state.feedback[4].verdict, WordVerdict.wrong);

        await cubit.onTranscript(
          hypTrailing,
          tokens: tokensFor(hypTrailing),
          isFinal: true,
        );
        expect(calls, 1);
        expect(cubit.state.feedback[4].verdict, WordVerdict.correct);

        // Pure deletion rescue.
        const hypDel = 'мороз солнце день чудесный';
        await cubit.onTranscript(
          hypDel,
          tokens: tokensFor(hypDel),
          isFinal: true,
        );
        expect(cubit.state.feedback[1].verdict, WordVerdict.correct);
      },
    );

    test('discards stale async rescore result after newer attempt', () async {
      final gate = Completer<AcousticRescoreResult?>();
      final cubit = RecitationCubit(
        poetryRepository: MockPoetryRepository(),
        target: makeTarget(),
        rescoreSpan: ({
          required t0Ms,
          required t1Ms,
          required leftContext,
          required expectedSpan,
          required rightContext,
          heardSpan,
          ilmWeight = 0.2,
        }) => gate.future,
      )..start();
      addTearDown(cubit.close);

      const hyp = 'мороз а солнце день чудесный';
      final pending = cubit.onTranscript(hyp, tokens: tokensFor(hyp));
      cubit.stop();
      gate.complete(
        const AcousticRescoreResult(
          expectedScore: -1,
          heardScore: -2,
          deltaScore: 1,
          expectedMinTokenLogp: -0.5,
          heardMinTokenLogp: -1,
          expectedTokenCount: 1,
          heardTokenCount: 1,
          frameCount: 10,
        ),
      );
      await pending;
      expect(cubit.state.phase, RecitationPhase.idle);
      expect(cubit.state.feedback[1].verdict, WordVerdict.wrong);
    });

    test('redecodeSpan promotes exact match, caches, rejects mismatch, and '
        'discards stale results', () async {
      var calls = 0;
      String? reply = 'мороз и солнце';
      final cubit = RecitationCubit(
        poetryRepository: MockPoetryRepository(),
        target: makeTarget(),
        redecodeSpan:
            ({
              required t0Ms,
              required t1Ms,
              required leftContext,
              required expectedSpan,
              required rightContext,
              beamSize = 4,
            }) async {
              calls++;
              expect(beamSize, 4);
              return reply;
            },
      )..start();
      addTearDown(cubit.close);

      const hyp = 'мороз а солнце день чудесный';
      await cubit.onTranscript(hyp, tokens: tokensFor(hyp));
      expect(cubit.state.feedback[1].verdict, WordVerdict.correct);
      expect(calls, 1);

      // Cached verdict avoids calling redecodeSpan again.
      await cubit.onTranscript(hyp, tokens: tokensFor(hyp));
      expect(calls, 1);

      // Wrong word / anchor mismatch keeps error wrong.
      reply = 'мороз у солнце';
      const hypMismatch = 'мороз у солнце день чудесный';
      await cubit.onTranscript(hypMismatch, tokens: tokensFor(hypMismatch));
      expect(cubit.state.feedback[1].verdict, WordVerdict.wrong);

      // Stale async result after stop() is ignored.
      final gate = Completer<String?>();
      final staleCubit = RecitationCubit(
        poetryRepository: MockPoetryRepository(),
        target: makeTarget(),
        redecodeSpan: ({
          required t0Ms,
          required t1Ms,
          required leftContext,
          required expectedSpan,
          required rightContext,
          beamSize = 4,
        }) => gate.future,
      )..start();
      addTearDown(staleCubit.close);
      final pending = staleCubit.onTranscript(hyp, tokens: tokensFor(hyp));
      staleCubit.stop();
      gate.complete('мороз и солнце');
      await pending;
      expect(staleCubit.state.phase, RecitationPhase.idle);
      expect(staleCubit.state.feedback[1].verdict, WordVerdict.wrong);
    });

    test('verifies 3-word disputed spans and skips 4-word spans', () async {
      var calls = 0;
      const stanzaBody =
          'он мог бы чувства обнаружить а не щетиниться как зверь';
      final cubit = RecitationCubit(
        poetryRepository: MockPoetryRepository(),
        target: const RecitationTarget(
          poemId: 99,
          poemKey: 'onegin',
          poemTitle: 'Евгений Онегин',
          poemBody: stanzaBody,
          language: 'ru',
        ),
        redecodeSpan:
            ({
              required t0Ms,
              required t1Ms,
              required leftContext,
              required expectedSpan,
              required rightContext,
              beamSize = 4,
            }) async {
              calls++;
              expect(leftContext, 'обнаружить');
              expect(expectedSpan, 'а не щетиниться');
              expect(rightContext, 'как');
              return 'обнаружить а не щетиниться как';
            },
      )..start();
      addTearDown(cubit.close);

      const hyp3 = 'он мог бы чувства обнаружить о нищетиниться как зверь';
      await cubit.onTranscript(hyp3, tokens: tokensFor(hyp3));
      expect(calls, 1);
      expect(cubit.state.feedback[5].verdict, WordVerdict.correct);
      expect(cubit.state.feedback[6].verdict, WordVerdict.correct);
      expect(cubit.state.feedback[7].verdict, WordVerdict.correct);

      // 4-word disputed span is still skipped.
      const hyp4 = 'он мог бы чувства икс игрек зет омега зверь';
      await cubit.onTranscript(hyp4, tokens: tokensFor(hyp4));
      expect(calls, 1);
      expect(cubit.state.feedback[5].verdict, WordVerdict.wrong);
    });

    test(
      'preserves pending tokens and isFinal and verifies prefixMatch spans',
      () async {
        final poetryRepo = MockPoetryRepository();
        const body = 'мороз и солнце день чудесный';
        const cand = RecitationCandidate(
          poemId: 77,
          poemKey: 'winter',
          poemTitle: 'Зимнее утро',
          poemBody: body,
          passageId: 1,
          startToken: 0,
          endToken: 5,
        );
        final redecodeCalls = <String>[];
        final cubit = RecitationCubit(
          poetryRepository: poetryRepo,
          redecodeSpan:
              ({
                required t0Ms,
                required t1Ms,
                required leftContext,
                required expectedSpan,
                required rightContext,
                beamSize = 4,
              }) async {
                redecodeCalls.add(
                  '$leftContext|$expectedSpan|$rightContext',
                );
                return 'мороз и солнце день чудесный';
              },
        )..start();
        addTearDown(cubit.close);

        // 1. Short-tail prefixMatch path with queued pending tokens + isFinal.
        final first = Completer<List<RecitationCandidate>>();
        when(
          () => poetryRepo.findCandidatePassages(
            any(),
            language: any(named: 'language'),
          ),
        ).thenAnswer((_) => first.future);
        const hypShortTail = 'мороз и солнце день чудесной один';
        final f1 = cubit.onTranscript('мороз и солнце');
        final f2 = cubit.onTranscript(
          hypShortTail,
          tokens: tokensFor(hypShortTail),
          isFinal: true,
        );
        first.complete([cand]);
        await Future.wait([f1, f2]);
        expect(redecodeCalls, contains('день|чудесный|'));
        expect(cubit.state.feedback[4].verdict, WordVerdict.correct);

        // 2. Non-transitioning probe prefixMatch path invokes verification too.
        redecodeCalls.clear();
        final probe = Completer<List<RecitationCandidate>>();
        var lookupCount = 0;
        when(
          () => poetryRepo.findCandidatePassages(
            any(),
            language: any(named: 'language'),
          ),
        ).thenAnswer((_) {
          lookupCount++;
          return lookupCount == 1 ? Future.value([cand]) : probe.future;
        });
        cubit.start();
        await cubit.onTranscript(body);
        const hypLongTail = 'мороз а солнце день чудесной один два три';
        final p1 = cubit.onTranscript(
          hypLongTail,
          tokens: tokensFor(hypLongTail),
          isFinal: true,
        );
        probe.complete(const []);
        await p1;
        expect(redecodeCalls, contains('мороз|и|солнце'));
        expect(cubit.state.feedback[1].verdict, WordVerdict.correct);
      },
    );
  });
}

class _FakePhonemizer implements Phonemizer {
  const _FakePhonemizer(this._table);

  final Map<(String, String), String> _table;

  @override
  bool get isAvailable => true;

  @override
  Future<void> prepare() async {}

  @override
  String? phonemize(String text, String lang) => _table[(lang, text)];

  @override
  void dispose() {}
}
