import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/recitation/view/recitation_poem_text.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';

void main() {
  group('RecitationPoemText', () {
    Future<void> pumpPoem(
      WidgetTester tester, {
      required String poem,
      required List<WordFeedback> feedback,
      Brightness brightness = Brightness.light,
    }) {
      return tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.indigo,
              brightness: brightness,
            ),
            useMaterial3: true,
          ),
          home: Scaffold(
            body: RecitationPoemText(
              normalizedText: normalizeRecitationText(poem),
              feedback: feedback,
            ),
          ),
        ),
      );
    }

    List<TextSpan> textSpansOf(WidgetTester tester) {
      final text = tester.widget<Text>(
        find.byKey(const ValueKey('recitation-poem-body')),
      );
      final root = text.textSpan! as TextSpan;
      return root.children!.whereType<TextSpan>().toList();
    }

    testWidgets(
      'preserves multi-line verse formatting and colors correct/pending words',
      (tester) async {
        const poem =
            '«Я помню чудное мгновенье:\n'
            'Передо мной явилась ты,\n\n'
            'Как мимолётное виденье.';
        final feedback = <WordFeedback>[
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 4, verdict: WordVerdict.pending, heard: null),
          (tokenIndex: 5, verdict: WordVerdict.pending, heard: null),
        ];

        await pumpPoem(tester, poem: poem, feedback: feedback);

        final spans = textSpansOf(tester);
        expect(spans.map((span) => span.text).join(), poem);

        final correctColor = recitationCorrectColor(Brightness.light);
        final firstWord = spans.firstWhere((span) => span.text == 'Я');
        expect(firstWord.style?.color, correctColor);

        final unreachedWord = spans.firstWhere(
          (span) => span.text == 'мимолётное',
        );
        expect(unreachedWord.style?.color, isNot(correctColor));
      },
    );

    testWidgets(
      'shows substituted word inline after trailing punctuation and marks '
      'skipped words with a dashed underline',
      (tester) async {
        const poem =
            'Я помню чудное мгновенье:\n'
            'Передо мной явилась ты.';
        final feedback = <WordFeedback>[
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.wrong, heard: null),
          (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 3, verdict: WordVerdict.wrong, heard: 'виденье'),
          (tokenIndex: 4, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 5, verdict: WordVerdict.pending, heard: null),
        ];

        await pumpPoem(tester, poem: poem, feedback: feedback);

        final text = tester.widget<Text>(
          find.byKey(const ValueKey('recitation-poem-body')),
        );
        final children = (text.textSpan! as TextSpan).children!;

        // Skipped word ('помню') has dashed underline and no heard badge.
        final skipped = children.whereType<TextSpan>().firstWhere(
          (span) => span.text == 'помню',
        );
        expect(skipped.style?.decoration, TextDecoration.underline);
        expect(skipped.style?.decorationStyle, TextDecorationStyle.dashed);
        expect(find.byKey(const ValueKey('heard-1')), findsNothing);

        // Substituted word ('мгновенье') has wavy underline, keeps its ':'
        // attached, and displays the heard word inline right before '\n'.
        final substitutedIndex = children.indexWhere(
          (span) => span is TextSpan && span.text == 'мгновенье',
        );
        final substituted = children[substitutedIndex] as TextSpan;
        expect(substituted.style?.decoration, TextDecoration.underline);
        expect(substituted.style?.decorationStyle, TextDecorationStyle.wavy);

        final colon = children[substitutedIndex + 1] as TextSpan;
        expect(colon.text, ':');
        expect(children[substitutedIndex + 2], isA<WidgetSpan>());
        expect(find.byKey(const ValueKey('heard-3')), findsOneWidget);
        expect(find.text('виденье'), findsOneWidget);

        final heardText = tester.widget<Text>(find.text('виденье'));
        expect(heardText.style?.decoration, TextDecoration.lineThrough);

        final newline = children[substitutedIndex + 3] as TextSpan;
        expect(newline.text, '\n');
      },
    );

    testWidgets(
      'announces skipped and substituted words to screen readers without '
      'duplicating the heard badge',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          const poem = 'Once upon a midnight dreary.';
          final feedback = <WordFeedback>[
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.wrong, heard: null),
            (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 3, verdict: WordVerdict.wrong, heard: 'banana'),
            (tokenIndex: 4, verdict: WordVerdict.pending, heard: null),
          ];

          await pumpPoem(tester, poem: poem, feedback: feedback);

          final node = tester.getSemantics(
            find.byKey(const ValueKey('recitation-poem-body')),
          );
          final labels = <String>[];
          void collect(SemanticsNode current) {
            if (current.label.isNotEmpty) labels.add(current.label);
            current.visitChildren((child) {
              collect(child);
              return true;
            });
          }

          collect(node);
          final combined = labels.join(' ');

          expect(combined, contains('upon, skipped'));
          expect(combined, contains('midnight, heard banana'));
          // The visual badge is wrapped in ExcludeSemantics, so 'banana' is
          // announced only once (inside the substituted word's label).
          expect('banana'.allMatches(combined).length, 1);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets('uses dark-theme green accent when brightness is dark', (
      tester,
    ) async {
      await pumpPoem(
        tester,
        poem: 'Once upon a midnight dreary.',
        feedback: const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
        ],
        brightness: Brightness.dark,
      );

      final spans = textSpansOf(tester);
      final once = spans.firstWhere((span) => span.text == 'Once');
      expect(once.style?.color, recitationCorrectColor(Brightness.dark));
    });

    testWidgets(
      'masks upcoming words, gaps, and trailing punctuation when hidePending '
      'is enabled',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RecitationPoemText(
                normalizedText: normalizeRecitationText(
                  'Once, upon\na midnight!',
                ),
                feedback: const [
                  (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
                ],
                hidePending: true,
                revealUpToToken: 2,
              ),
            ),
          ),
        );

        final rendered = textSpansOf(tester).map((s) => s.text ?? '').join();
        expect(rendered, contains('Once, upon'));
        expect(rendered, contains('____ ____'));
        expect(rendered, isNot(contains('midnight')));
        expect(rendered, isNot(contains('!')));
      },
    );
  });
}
