import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mocktail/mocktail.dart';

class MockPoetryRepository extends Mock implements PoetryRepository {}

const _body = 'Once upon a midnight dreary, while I pondered weak and weary';

RecitationCandidate candidate({
  String body = _body,
  String authorNames = 'Edgar Allan Poe',
  int passageId = 1,
  int startToken = 0,
  int endToken = 12,
}) => RecitationCandidate(
  passageId: passageId,
  poemId: 1,
  poemTitle: 'The Raven',
  poemAuthorNames: authorNames,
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
  });
}
