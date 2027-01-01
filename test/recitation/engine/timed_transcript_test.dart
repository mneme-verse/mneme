import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/timed_transcript.dart';
import 'package:mneme/recitation/normalized_text.dart';

void main() {
  group('alignTokenTimingsToWords', () {
    test('returns empty list when normalized has no tokens', () {
      final norm = normalizeRecitationText('');
      expect(
        alignTokenTimingsToWords(normalized: norm, tokens: const []),
        isEmpty,
      );
    });

    test('returns nulls when tokens are empty', () {
      final norm = normalizeRecitationText('мороз и солнце');
      expect(
        alignTokenTimingsToWords(normalized: norm, tokens: const []),
        const [null, null, null],
      );
    });

    test('maps subword tokens with leading space onto normalized words', () {
      final norm = normalizeRecitationText('мороз и солнце');
      final timings = alignTokenTimingsToWords(
        normalized: norm,
        tokens: const [
          TimedToken(text: ' мор', t0Ms: 100, t1Ms: 180),
          TimedToken(text: 'оз', t0Ms: 180, t1Ms: 260),
          TimedToken(text: ' и', t0Ms: 280, t1Ms: 320),
          TimedToken(text: ' сол', t0Ms: 340, t1Ms: 420),
          TimedToken(text: 'нце', t0Ms: 420, t1Ms: 560),
        ],
      );
      expect(timings, hasLength(3));
      expect(timings[0]!.t0Ms, 100);
      expect(timings[0]!.t1Ms, 260);
      expect(timings[1]!.t0Ms, 280);
      expect(timings[1]!.t1Ms, 320);
      expect(timings[2]!.t0Ms, 340);
      expect(timings[2]!.t1Ms, 560);
    });

    test(
      'normalizes SentencePiece U+2581 marker so trailing 1-char tokens are '
      'included',
      () {
        final norm = normalizeRecitationText('мог бы молодое');
        final timings = alignTokenTimingsToWords(
          normalized: norm,
          tokens: const [
            TimedToken(text: '\u2581мо', t0Ms: 100, t1Ms: 160),
            TimedToken(text: 'г', t0Ms: 160, t1Ms: 220),
            TimedToken(text: '\u2581бы', t0Ms: 260, t1Ms: 320),
            TimedToken(text: '\u2581мо', t0Ms: 360, t1Ms: 420),
            TimedToken(text: 'ло', t0Ms: 420, t1Ms: 480),
            TimedToken(text: 'до', t0Ms: 480, t1Ms: 540),
            TimedToken(text: 'е', t0Ms: 540, t1Ms: 620),
          ],
        );
        expect(timings, hasLength(3));
        expect(timings[0]!.t0Ms, 100);
        expect(timings[0]!.t1Ms, 220);
        expect(timings[1]!.t0Ms, 260);
        expect(timings[1]!.t1Ms, 320);
        expect(timings[2]!.t0Ms, 360);
        expect(timings[2]!.t1Ms, 620);
      },
    );
  });

  group('TimedTranscript and AcousticRescoreResult', () {
    test('store fields cleanly', () {
      const transcript = TimedTranscript(
        text: 'hello',
        tokens: [TimedToken(text: 'hello', t0Ms: 0, t1Ms: 120)],
      );
      expect(transcript.text, 'hello');
      expect(transcript.tokens.single.t1Ms, 120);

      const res = AcousticRescoreResult(
        expectedScore: -1.2,
        heardScore: -2.4,
        deltaScore: 1.2,
        expectedMinTokenLogp: -0.5,
        heardMinTokenLogp: -1.5,
        expectedTokenCount: 2,
        heardTokenCount: 1,
        frameCount: 18,
      );
      expect(res.deltaScore, 1.2);
      expect(res.frameCount, 18);
    });
  });

  group('matchesRedecodedSpan', () {
    test('requires exact contiguous normalized left+expected+right match', () {
      expect(
        matchesRedecodedSpan(
          redecodedText: 'Достался в плен Драгой, залог!',
          leftContext: 'плен',
          expectedSpan: 'драгой',
          rightContext: 'залог',
        ),
        isTrue,
      );
      expect(
        matchesRedecodedSpan(
          redecodedText: 'еж в лесу',
          leftContext: '',
          expectedSpan: 'ёж',
          rightContext: '',
        ),
        isTrue,
      );
      expect(
        matchesRedecodedSpan(
          redecodedText: 'плен дорогой залог',
          leftContext: 'плен',
          expectedSpan: 'драгой',
          rightContext: 'залог',
        ),
        isFalse,
      );
      expect(
        matchesRedecodedSpan(
          redecodedText: 'иной драгой залог',
          leftContext: 'плен',
          expectedSpan: 'драгой',
          rightContext: 'залог',
        ),
        isFalse,
      );
      expect(
        matchesRedecodedSpan(
          redecodedText: 'плен драгой',
          leftContext: 'плен',
          expectedSpan: 'драгой',
          rightContext: 'залог',
        ),
        isFalse,
      );
      expect(
        matchesRedecodedSpan(
          redecodedText: 'драгой',
          leftContext: '',
          expectedSpan: '   ',
          rightContext: '',
        ),
        isFalse,
      );
    });
  });
}
