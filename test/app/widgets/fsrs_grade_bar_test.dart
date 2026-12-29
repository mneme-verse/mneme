import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

double _circularHueDiff(double a, double b) {
  final diff = (a - b).abs();
  return diff > 180 ? 360 - diff : diff;
}

Widget _wrapBar({
  required ThemeData theme,
  required bool enabled,
  fsrs.Rating? recommendedRating,
  Map<fsrs.Rating, String>? intervalLabels,
}) {
  return MaterialApp(
    theme: theme,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: FsrsGradeBar(
          enabled: enabled,
          recommendedRating: recommendedRating,
          intervalLabels: intervalLabels,
          onGrade: (_) {},
        ),
      ),
    ),
  );
}

void main() {
  const intervalLabels = <fsrs.Rating, String>{
    fsrs.Rating.again: '<1m',
    fsrs.Rating.hard: '10m',
    fsrs.Rating.good: '1d',
    fsrs.Rating.easy: '4d',
  };

  final variants = <({String name, ThemeData theme, bool isClassic})>[
    (name: 'Modern Light', theme: MnemeTheme.light(), isClassic: false),
    (name: 'Modern Dark', theme: MnemeTheme.dark(), isClassic: false),
    (
      name: 'Classic Light',
      theme: MnemeTheme.light(style: MnemeThemeStyle.classic),
      isClassic: true,
    ),
    (
      name: 'Classic Dark',
      theme: MnemeTheme.dark(style: MnemeThemeStyle.classic),
      isClassic: true,
    ),
  ];

  const buttonKeys = <fsrs.Rating, String>{
    fsrs.Rating.again: 'fsrs-grade-again',
    fsrs.Rating.hard: 'fsrs-grade-hard',
    fsrs.Rating.good: 'fsrs-grade-good',
    fsrs.Rating.easy: 'fsrs-grade-easy',
  };

  group('FsrsGradeBar colors & contrast', () {
    for (final variant in variants) {
      testWidgets(
        '${variant.name}: tokens, contrast ratios, and hue separation',
        (tester) async {
          final theme = variant.theme;
          final scheme = theme.colorScheme;
          final semantics = theme.extension<MnemeSemanticColors>()!;

          await tester.pumpWidget(
            _wrapBar(
              theme: theme,
              enabled: true,
              recommendedRating: fsrs.Rating.good,
              intervalLabels: intervalLabels,
            ),
          );

          final expectedColors = <fsrs.Rating, (Color bg, Color fg)>{
            fsrs.Rating.again: (scheme.errorContainer, scheme.onErrorContainer),
            fsrs.Rating.hard: (
              semantics.warningContainer,
              semantics.onWarningContainer,
            ),
            fsrs.Rating.good: (
              semantics.successContainer,
              semantics.onSuccessContainer,
            ),
            fsrs.Rating.easy: (
              semantics.infoContainer,
              semantics.onInfoContainer,
            ),
          };

          final hues = <fsrs.Rating, double>{};

          for (final rating in fsrs.Rating.values) {
            final buttonFinder = find.descendant(
              of: find.byKey(ValueKey(buttonKeys[rating]!)),
              matching: find.byType(FilledButton),
            );
            final button = tester.widget<FilledButton>(buttonFinder);
            final style = button.style!;
            final bg = style.backgroundColor!.resolve(const <WidgetState>{})!;
            final fg = style.foregroundColor!.resolve(const <WidgetState>{})!;
            final (expectedBg, expectedFg) = expectedColors[rating]!;

            expect(bg, expectedBg, reason: '${variant.name} $rating bg');
            expect(fg, expectedFg, reason: '${variant.name} $rating fg');

            if (variant.isClassic && rating == fsrs.Rating.easy) {
              expect(
                bg,
                isNot(scheme.primaryContainer),
                reason: '${variant.name} Easy must not reuse burgundy primary',
              );
            }

            final labelContrast = _contrastRatio(fg, bg);
            expect(
              labelContrast,
              greaterThanOrEqualTo(7.0),
              reason: '${variant.name} $rating label contrast',
            );

            final subtitleFinder = find.descendant(
              of: buttonFinder,
              matching: find.text(intervalLabels[rating]!),
            );
            final subtitleColor = tester
                .widget<Text>(subtitleFinder)
                .style!
                .color!;
            final compositedSubtitle = Color.alphaBlend(subtitleColor, bg);
            final subtitleContrast = _contrastRatio(compositedSubtitle, bg);
            expect(
              subtitleContrast,
              greaterThanOrEqualTo(4.5),
              reason: '${variant.name} $rating subtitle contrast',
            );

            if (rating == fsrs.Rating.good) {
              final border = style.side!.resolve(const <WidgetState>{})!;
              expect(border.color, fg);
              expect(
                _contrastRatio(border.color, scheme.surfaceContainerLow),
                greaterThanOrEqualTo(3.0),
                reason: '${variant.name} recommended border contrast',
              );
            }

            hues[rating] = HSLColor.fromColor(bg).hue;
          }

          const ratings = fsrs.Rating.values;
          for (var i = 0; i < ratings.length; i++) {
            for (var j = i + 1; j < ratings.length; j++) {
              final r1 = ratings[i];
              final r2 = ratings[j];
              final diff = _circularHueDiff(hues[r1]!, hues[r2]!);
              expect(
                diff,
                greaterThanOrEqualTo(25.0),
                reason: '${variant.name} $r1 vs $r2 hue separation',
              );
            }
          }

          expect(
            _circularHueDiff(hues[fsrs.Rating.again]!, hues[fsrs.Rating.easy]!),
            greaterThanOrEqualTo(120.0),
            reason: '${variant.name} Again vs Easy hue separation',
          );
          expect(
            hues[fsrs.Rating.easy],
            inInclusiveRange(200.0, 240.0),
            reason: '${variant.name} Easy hue must be cool blue',
          );
        },
      );
    }

    for (final variant in variants.where((v) => !v.isClassic)) {
      testWidgets(
        '${variant.name}: disabled state dims subtitle and recommended border',
        (tester) async {
          final theme = variant.theme;
          final scheme = theme.colorScheme;
          final semantics = theme.extension<MnemeSemanticColors>()!;
          final disabledFg = scheme.onSurface.withValues(alpha: 0.38);
          final expectedDisabledSubtitle = disabledFg.withValues(
            alpha: disabledFg.a * 0.8,
          );

          await tester.pumpWidget(
            _wrapBar(
              theme: theme,
              enabled: false,
              recommendedRating: fsrs.Rating.good,
              intervalLabels: intervalLabels,
            ),
          );

          for (final rating in fsrs.Rating.values) {
            final buttonFinder = find.descendant(
              of: find.byKey(ValueKey(buttonKeys[rating]!)),
              matching: find.byType(FilledButton),
            );
            final button = tester.widget<FilledButton>(buttonFinder);
            expect(button.onPressed, isNull);

            final subtitleFinder = find.descendant(
              of: buttonFinder,
              matching: find.text(intervalLabels[rating]!),
            );
            final subtitleColor = tester
                .widget<Text>(subtitleFinder)
                .style!
                .color!;
            expect(subtitleColor, expectedDisabledSubtitle);

            if (rating == fsrs.Rating.good) {
              expect(
                subtitleColor,
                isNot(semantics.onSuccessContainer.withValues(alpha: 0.8)),
              );
              final border = button.style!.side!.resolve(const <WidgetState>{
                WidgetState.disabled,
              })!;
              expect(border.color, disabledFg);
            }
          }
        },
      );
    }

    test(
      'MnemeSemanticColors.lerp interpolates info tokens and handles null',
      () {
        const a = MnemeSemanticColors.light;
        const b = MnemeSemanticColors.dark;
        final mid = a.lerp(b, 0.5);

        expect(
          mid.infoContainer,
          Color.lerp(a.infoContainer, b.infoContainer, 0.5),
        );
        expect(
          mid.onInfoContainer,
          Color.lerp(a.onInfoContainer, b.onInfoContainer, 0.5),
        );
        expect(a.lerp(null, 0.5), same(a));
      },
    );
  });
}
