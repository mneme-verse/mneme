import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/features/reader/poem_text_search.dart';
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

    testWidgets(
      'masks unrecited words and gaps before firstRecited when starting '
      'mid-poem',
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
                  (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
                  (tokenIndex: 3, verdict: WordVerdict.correct, heard: null),
                ],
                hidePending: true,
              ),
            ),
          ),
        );

        final rendered = textSpansOf(tester).map((s) => s.text ?? '').join();
        expect(rendered, isNot(contains('Once')));
        expect(rendered, isNot(contains('upon')));
        expect(rendered, isNot(contains(',')));
        expect(rendered, contains('____ ____\na midnight!'));
      },
    );

    testWidgets(
      'smoothly transitions revealed words and heard badge opacity over time',
      (tester) async {
        final normalized = normalizeRecitationText(
          'Once upon a midnight',
        );
        Widget buildWith(
          List<WordFeedback> feedback, {
          bool hidePending = true,
          Duration transitionDuration = const Duration(milliseconds: 280),
          bool disableAnimations = false,
        }) {
          return MaterialApp(
            theme: ThemeData.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: Scaffold(
                body: RecitationPoemText(
                  normalizedText: normalized,
                  feedback: feedback,
                  hidePending: hidePending,
                  transitionDuration: transitionDuration,
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildWith(const []));
        expect(textSpansOf(tester).first.text, '____');

        // Reveal token 0 as correct and token 1 as substituted.
        await tester.pumpWidget(
          buildWith(const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 1, verdict: WordVerdict.wrong, heard: 'open'),
          ]),
        );
        await tester.pump(const Duration(milliseconds: 100));

        final midSpans = textSpansOf(tester);
        final midOnce = midSpans.firstWhere((s) => s.text == 'Once');
        // While revealing a correct word, a fading green highlight is applied.
        expect(midOnce.style?.backgroundColor, isNotNull);
        final midOpacity = tester
            .widget<Opacity>(
              find.ancestor(
                of: find.byKey(const ValueKey('heard-1')),
                matching: find.byType(Opacity),
              ),
            )
            .opacity;
        expect(midOpacity, greaterThan(0.0));
        expect(midOpacity, lessThan(1.0));

        // After settling, highlight alpha fades to 0 and heard badge is opaque.
        await tester.pumpAndSettle();
        final endSpans = textSpansOf(tester);
        final endOnce = endSpans.firstWhere((s) => s.text == 'Once');
        expect(endOnce.style?.color, recitationCorrectColor(Brightness.light));
        expect(endOnce.style?.backgroundColor, isNull);
        final endOpacity = tester
            .widget<Opacity>(
              find.ancestor(
                of: find.byKey(const ValueKey('heard-1')),
                matching: find.byType(Opacity),
              ),
            )
            .opacity;
        expect(endOpacity, 1.0);

        // Visible pending -> correct transition lerps from pendingStyle.color.
        await tester.pumpWidget(buildWith(const [], hidePending: false));
        await tester.pumpWidget(
          buildWith(
            const [(tokenIndex: 0, verdict: WordVerdict.correct, heard: null)],
            hidePending: false,
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        final visibleMidOnce = textSpansOf(tester).firstWhere(
          (s) => s.text == 'Once',
        );
        expect(visibleMidOnce.style?.backgroundColor, isNotNull);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'resets active transitions on poem switch and skips when disabled',
      (tester) async {
        final poemA = normalizeRecitationText('Alpha beta');
        final poemB = normalizeRecitationText('Gamma delta');

        Widget buildPoem(
          NormalizedText normalized,
          List<WordFeedback> feedback, {
          Duration duration = const Duration(milliseconds: 280),
          bool disableAnimations = false,
        }) => MaterialApp(
          theme: ThemeData.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: Scaffold(
              body: RecitationPoemText(
                normalizedText: normalized,
                feedback: feedback,
                hidePending: true,
                transitionDuration: duration,
              ),
            ),
          ),
        );

        await tester.pumpWidget(buildPoem(poemA, const []));
        await tester.pumpWidget(
          buildPoem(poemA, const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          ]),
        );
        await tester.pump(const Duration(milliseconds: 50));

        // Switching to a different poem cancels the active transition cleanly.
        await tester.pumpWidget(
          buildPoem(poemB, const [
            (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          ]),
        );
        await tester.pump();
        final switched = textSpansOf(tester).firstWhere(
          (s) => s.text == 'Gamma',
        );
        expect(switched.style?.backgroundColor, isNull);

        // Zero transitionDuration settles immediately.
        await tester.pumpWidget(
          buildPoem(
            poemB,
            const [
              (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
              (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
            ],
            duration: Duration.zero,
          ),
        );
        await tester.pump();
        final instant = textSpansOf(tester).firstWhere(
          (s) => s.text == 'delta',
        );
        expect(instant.style?.color, recitationCorrectColor(Brightness.light));
        expect(instant.style?.backgroundColor, isNull);

        // disableAnimations settles immediately too.
        await tester.pumpWidget(
          buildPoem(
            poemB,
            const [
              (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
              (tokenIndex: 1, verdict: WordVerdict.wrong, heard: 'wrong'),
            ],
            disableAnimations: true,
          ),
        );
        await tester.pump();
        final disabledOpacity = tester
            .widget<Opacity>(
              find.ancestor(
                of: find.byKey(const ValueKey('heard-1')),
                matching: find.byType(Opacity),
              ),
            )
            .opacity;
        expect(disabledOpacity, 1.0);
      },
    );

    testWidgets(
      'deferTrailingError suppresses trailing partial substitution until next '
      'word or stop',
      (tester) async {
        final poem = normalizeRecitationText(
          'Я вас любил так искренно, так нежно',
        );
        final partialFeedback = <WordFeedback>[
          for (var i = 0; i < 6; i++)
            (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 6, verdict: WordVerdict.wrong, heard: 'не'),
        ];
        final resolvedFeedback = <WordFeedback>[
          for (var i = 0; i < 7; i++)
            (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
        ];

        Widget buildSubject(
          List<WordFeedback> feedback, {
          bool hidePending = false,
          bool deferTrailingError = true,
        }) => MaterialApp(
          theme: ThemeData.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: RecitationPoemText(
              normalizedText: poem,
              feedback: feedback,
              hidePending: hidePending,
              deferTrailingError: deferTrailingError,
              transitionDuration: Duration.zero,
            ),
          ),
        );

        // Open-book live: trailing partial "не" for "нежно" is hidden.
        await tester.pumpWidget(buildSubject(partialFeedback));
        expect(find.byKey(const ValueKey('heard-6')), findsNothing);
        final openSpan = textSpansOf(tester).firstWhere(
          (s) => s.text == 'нежно',
        );
        expect(openSpan.style?.decoration, isNull);

        // Closed-book live: trailing word stays masked rather than spoiled.
        await tester.pumpWidget(
          buildSubject(partialFeedback, hidePending: true),
        );
        expect(find.byKey(const ValueKey('heard-6')), findsNothing);
        expect(textSpansOf(tester).any((s) => s.text == 'нежно'), isFalse);
        expect(textSpansOf(tester).any((s) => s.text == '____'), isTrue);

        // Single-word deferred substitution handles empty remaining span.
        await tester.pumpWidget(
          buildSubject(
            const [(tokenIndex: 0, verdict: WordVerdict.wrong, heard: 'э')],
            hidePending: true,
          ),
        );
        expect(find.byKey(const ValueKey('heard-0')), findsNothing);
        expect(textSpansOf(tester).any((s) => s.text == 'Я'), isFalse);

        // Once the recognizer completes "нежно", it turns green.
        await tester.pumpWidget(
          buildSubject(resolvedFeedback, hidePending: true),
        );
        final resolvedSpan = textSpansOf(tester).firstWhere(
          (s) => s.text == 'нежно',
        );
        expect(
          resolvedSpan.style?.color,
          recitationCorrectColor(Brightness.light),
        );

        // A non-trailing substitution is still flagged immediately.
        final nonTrailingError = <WordFeedback>[
          for (var i = 0; i < 5; i++)
            (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 5, verdict: WordVerdict.wrong, heard: 'тут'),
          (tokenIndex: 6, verdict: WordVerdict.correct, heard: null),
        ];
        await tester.pumpWidget(buildSubject(nonTrailingError));
        expect(find.byKey(const ValueKey('heard-5')), findsOneWidget);

        // When live streaming ends (deferTrailingError: false), trailing
        // substitutions are reported as errors.
        await tester.pumpWidget(
          buildSubject(partialFeedback, deferTrailingError: false),
        );
        expect(find.byKey(const ValueKey('heard-6')), findsOneWidget);
      },
    );

    testWidgets(
      'colors leading, trailing, skipped, and substituted punctuation to match '
      'owning words',
      (tester) async {
        final theme = MnemeTheme.light();
        const poem =
            '«Я помню чудное мгновенье:\n'
            '— Передо (мной) явилась ты?»';
        final feedback = <WordFeedback>[
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.wrong, heard: null),
          (tokenIndex: 2, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 3, verdict: WordVerdict.wrong, heard: 'виденье'),
          (tokenIndex: 4, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 5, verdict: WordVerdict.wrong, heard: null),
          (tokenIndex: 6, verdict: WordVerdict.pending, heard: null),
          (tokenIndex: 7, verdict: WordVerdict.pending, heard: null),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RecitationPoemText(
                normalizedText: normalizeRecitationText(poem),
                feedback: feedback,
              ),
            ),
          ),
        );

        final spans = textSpansOf(tester);
        final correctColor = MnemeSemanticColors.light.success;
        final errorColor = theme.colorScheme.error;
        final pendingColor = theme.colorScheme.onSurfaceVariant.withValues(
          alpha: 0.78,
        );

        expect(
          spans.firstWhere((s) => s.text == '«').style?.color,
          correctColor,
        );
        expect(spans.firstWhere((s) => s.text == ':').style?.color, errorColor);
        expect(
          spans.firstWhere((s) => s.text == 'мгновенье').style?.color,
          errorColor,
        );
        expect(
          spans.firstWhere((s) => s.text == '— ').style?.color,
          correctColor,
        );
        expect(spans.firstWhere((s) => s.text == '(').style?.color, errorColor);
        expect(spans.firstWhere((s) => s.text == ')').style?.color, errorColor);
        expect(
          spans.firstWhere((s) => s.text == '?»').style?.color,
          pendingColor,
        );
      },
    );

    testWidgets(
      'colors hyphens, spaced dashes, line-end marks, French spaced '
      'punctuation, stanza dividers, and tail punctuation',
      (tester) async {
        final theme = MnemeTheme.light();
        final correctColor = MnemeSemanticColors.light.success;
        final errorColor = theme.colorScheme.error;
        final pendingColor = theme.colorScheme.onSurfaceVariant.withValues(
          alpha: 0.78,
        );

        Future<List<TextSpan>> pumpCustom(
          String text,
          List<WordFeedback> feedback, {
          bool hidePending = false,
        }) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: RecitationPoemText(
                  normalizedText: normalizeRecitationText(text),
                  feedback: feedback,
                  hidePending: hidePending,
                  transitionDuration: Duration.zero,
                ),
              ),
            ),
          );
          return textSpansOf(tester);
        }

        // Hyphenated direct connector: correct+correct -> green,
        // wrong+wrong -> red, mixed -> red, one pending -> pending.
        var spans = await pumpCustom('Скажи-ка', const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
        ]);
        expect(
          spans.firstWhere((s) => s.text == '-').style?.color,
          correctColor,
        );

        spans = await pumpCustom('Скажи-ка', const [
          (tokenIndex: 0, verdict: WordVerdict.wrong, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.wrong, heard: null),
        ]);
        expect(spans.firstWhere((s) => s.text == '-').style?.color, errorColor);

        spans = await pumpCustom('Скажи-ка', const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.wrong, heard: null),
        ]);
        expect(spans.firstWhere((s) => s.text == '-').style?.color, errorColor);

        spans = await pumpCustom('Скажи-ка', const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
        ]);
        expect(
          spans.firstWhere((s) => s.text == '-').style?.color,
          pendingColor,
        );

        // Spaced em-dash follows preceding clause when verdicts differ.
        spans = await pumpCustom('любил — безмолвно', const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.wrong, heard: null),
        ]);
        expect(
          spans.firstWhere((s) => s.text == ' — ').style?.color,
          correctColor,
        );

        spans = await pumpCustom('любил — безмолвно', const [
          (tokenIndex: 0, verdict: WordVerdict.wrong, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
        ]);
        expect(
          spans.firstWhere((s) => s.text == ' — ').style?.color,
          errorColor,
        );

        spans = await pumpCustom('любил — безмолвно', const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
        ]);
        expect(
          spans.firstWhere((s) => s.text == ' — ').style?.color,
          pendingColor,
        );

        // Line-end dash turns green even while next line is pending or hidden.
        spans = await pumpCustom(
          'любил —\nПередо',
          const [(tokenIndex: 0, verdict: WordVerdict.correct, heard: null)],
          hidePending: true,
        );
        expect(
          spans.firstWhere((s) => s.text == ' —').style?.color,
          correctColor,
        );
        expect(spans.map((s) => s.text).join(), 'любил —\n____');

        // French spaced punctuation: spaced ' :', opening '« ', tail ' ? »'.
        spans = await pumpCustom('Dit-il : « Quoi ? »', const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 2, verdict: WordVerdict.wrong, heard: null),
        ]);
        expect(
          spans.firstWhere((s) => s.text == ' :').style?.color,
          correctColor,
        );
        expect(
          spans.firstWhere((s) => s.text == '« ').style?.color,
          errorColor,
        );
        expect(
          spans.firstWhere((s) => s.text == ' ? »').style?.color,
          errorColor,
        );

        // Multiline stanza ornament colored when both sides are recited,
        // masked when hidden.
        spans = await pumpCustom('First.\n\n* * *\n\nSecond.', const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
          (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
        ]);
        expect(
          spans.firstWhere((s) => s.text == '\n\n* * *\n\n').style?.color,
          correctColor,
        );

        spans = await pumpCustom(
          'First.\n\n* * *\n\nSecond.',
          const [(tokenIndex: 0, verdict: WordVerdict.correct, heard: null)],
          hidePending: true,
        );
        expect(spans.map((s) => s.text).join(), 'First.\n\n  \n\n____');

        // Tail spaced punctuation inherits last word color; hidden strips it.
        spans = await pumpCustom('word —', const [
          (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
        ]);
        expect(
          spans.firstWhere((s) => s.text == ' —').style?.color,
          correctColor,
        );

        spans = await pumpCustom('word —', const [], hidePending: true);
        expect(spans.map((s) => s.text).join(), '____ ');

        // Punctuation-only text with zero tokens renders without error.
        spans = await pumpCustom('—', const []);
        expect(spans.single.text, '—');

        // Closed-book hides leading punctuation at index 0 and reveals
        // line-start punctuation when starting mid-poem.
        spans = await pumpCustom(
          '«First,\n— Second!',
          const [(tokenIndex: 1, verdict: WordVerdict.correct, heard: null)],
          hidePending: true,
        );
        expect(spans.map((s) => s.text).join(), '____\n— Second!');
        expect(
          spans.firstWhere((s) => s.text == '— ').style?.color,
          correctColor,
        );
        expect(
          spans.firstWhere((s) => s.text == '!').style?.color,
          correctColor,
        );
      },
    );

    testWidgets(
      'animates bloom envelope, stagger wave, pair punctuation, underline '
      'fade-in, and interrupted transitions',
      (tester) async {
        final theme = MnemeTheme.light();
        final twelveWords = List<String>.generate(12, (i) => 'w$i');
        final text = '${twelveWords.join(' ')}, end — tail.';
        final normalized = normalizeRecitationText(text);

        Widget buildSubject(
          List<WordFeedback> feedback, {
          bool hidePending = false,
          Duration duration = const Duration(milliseconds: 380),
          List<PoemTextMatch> searchMatches = const [],
          int activeSearchMatchIndex = 0,
        }) => MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: RecitationPoemText(
              normalizedText: normalized,
              feedback: feedback,
              hidePending: hidePending,
              transitionDuration: duration,
              searchMatches: searchMatches,
              activeSearchMatchIndex: activeSearchMatchIndex,
            ),
          ),
        );

        await tester.pumpWidget(buildSubject(const []));

        // Re-pumping with identical feedback hits the no-change fast path.
        await tester.pumpWidget(buildSubject(const []));

        // Reveal all 12 words + punctuation simultaneously (exceeds cap).
        await tester.pumpWidget(
          buildSubject([
            for (var i = 0; i < 12; i++)
              (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 12, verdict: WordVerdict.wrong, heard: 'oops'),
          ]),
        );
        await tester.pump(const Duration(milliseconds: 60));

        final waveSpans = textSpansOf(tester);
        final first = waveSpans.firstWhere((s) => s.text == 'w0');
        final last = waveSpans.firstWhere((s) => s.text == 'w11');
        // Stagger wave: earlier word blooms while later word has not started.
        expect(first.style?.backgroundColor?.a, greaterThan(0));
        expect(last.style?.backgroundColor?.a ?? 0, 0);

        // Wrong word underline fades in smoothly and heard badge translates.
        final endWord = waveSpans.firstWhere((s) => s.text == 'end');
        expect(endWord.style?.decorationColor?.a, lessThan(1));
        expect(find.byType(Transform), findsWidgets);

        // Interrupt mid-transition: flip w0 and w12.
        await tester.pumpWidget(
          buildSubject([
            (tokenIndex: 0, verdict: WordVerdict.wrong, heard: 'bad'),
            for (var i = 1; i < 13; i++)
              (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 13, verdict: WordVerdict.correct, heard: null),
          ]),
        );
        await tester.pump(const Duration(milliseconds: 80));

        // Interrupt a second time while previous transitions are active.
        await tester.pumpWidget(
          buildSubject([
            for (var i = 0; i < 14; i++)
              (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
          ]),
        );
        await tester.pump(const Duration(milliseconds: 80));

        // Pair dash ' — ' should be smoothly tinted mid-transition.
        final midDash = textSpansOf(tester).firstWhere((s) => s.text == ' — ');
        expect(midDash.style?.color, isNotNull);

        await tester.pumpAndSettle();
        final settledSpans = textSpansOf(tester);
        expect(
          settledSpans.firstWhere((s) => s.text == ' — ').style?.color,
          MnemeSemanticColors.light.success,
        );
        expect(
          settledSpans.firstWhere((s) => s.text == 'w0').style?.backgroundColor,
          isNull,
        );

        // Transition pair punctuation when only one neighbor animates.
        await tester.pumpWidget(
          buildSubject([
            for (var i = 0; i < 12; i++)
              (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 12, verdict: WordVerdict.wrong, heard: null),
            (tokenIndex: 13, verdict: WordVerdict.correct, heard: null),
          ]),
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          textSpansOf(tester).firstWhere((s) => s.text == ' — ').style?.color,
          isNotNull,
        );
        await tester.pumpAndSettle();

        // Transition pair punctuation when only prev animates.
        await tester.pumpWidget(
          buildSubject([
            for (var i = 0; i < 13; i++)
              (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
            (tokenIndex: 13, verdict: WordVerdict.correct, heard: null),
          ]),
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          textSpansOf(tester).firstWhere((s) => s.text == ' — ').style?.color,
          isNotNull,
        );
        await tester.pumpAndSettle();

        // Active and inactive search matches overlay cleanly.
        await tester.pumpWidget(
          buildSubject(
            [
              for (var i = 0; i < 14; i++)
                (tokenIndex: i, verdict: WordVerdict.correct, heard: null),
            ],
            searchMatches: const [
              PoemTextMatch(start: 0, end: 2),
              PoemTextMatch(start: 3, end: 5),
            ],
            activeSearchMatchIndex: 1,
          ),
        );
        final searched = textSpansOf(tester);
        expect(
          searched.firstWhere((s) => s.text == 'w0').style?.backgroundColor,
          theme.colorScheme.secondaryContainer.withValues(alpha: 0.7),
        );
        expect(
          searched.firstWhere((s) => s.text == 'w1').style?.backgroundColor,
          theme.colorScheme.tertiaryContainer,
        );

        // Pair punctuation transition from hidden -> visible.
        final hiddenPairText = normalizeRecitationText('a — b');
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RecitationPoemText(
                normalizedText: hiddenPairText,
                feedback: const [],
                hidePending: true,
              ),
            ),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RecitationPoemText(
                normalizedText: hiddenPairText,
                feedback: const [
                  (tokenIndex: 0, verdict: WordVerdict.correct, heard: null),
                  (tokenIndex: 1, verdict: WordVerdict.correct, heard: null),
                ],
                hidePending: true,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          textSpansOf(tester).firstWhere((s) => s.text == ' — ').style?.color,
          isNotNull,
        );
        await tester.pumpAndSettle();
      },
    );
  });
}
