import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/l10n/l10n.dart';

/// Formats an FSRS scheduling [duration] into a concise button subtitle.
String formatFsrsInterval(AppLocalizations l10n, Duration duration) {
  final totalSeconds = duration.inSeconds;
  if (totalSeconds < 60) return l10n.intervalLessThanMinute;
  final totalMinutes = (totalSeconds / 60).round();
  if (totalMinutes < 60) return l10n.intervalMinutes(totalMinutes);
  final totalHours = (totalMinutes / 60).round();
  if (totalHours < 24) return l10n.intervalHours(totalHours);
  final totalDays = (totalHours / 24).round();
  if (totalDays < 30) return l10n.intervalDays(totalDays);
  if (totalDays < 365) return l10n.intervalMonths((totalDays / 30).round());
  return l10n.intervalYears((totalDays / 365).round());
}

/// Accessible, responsive spaced-repetition rating bar (`Again / Hard / Good / Easy`).
///
/// Renders as a 4-column row on standard screens and automatically wraps into
/// a 2×2 grid on narrow viewports (`< 360dp`) or enlarged text scales
/// (`textScaler.scale(14) >= 19`) so labels never truncate or overflow.
class FsrsGradeBar extends StatelessWidget {
  const FsrsGradeBar({
    required this.onGrade,
    this.enabled = true,
    this.recommendedRating,
    this.intervalLabels,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 12),
    super.key,
  });

  /// Called when the user selects one of the four FSRS ratings.
  final ValueChanged<fsrs.Rating> onGrade;

  /// Whether buttons are interactive.
  final bool enabled;

  /// Optional rating suggested after a voice check, highlighted visually.
  final fsrs.Rating? recommendedRating;

  /// Optional formatted next-interval subtitle for each FSRS rating.
  final Map<fsrs.Rating, String>? intervalLabels;

  /// Outer padding surrounding the grade buttons.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final scaled14 = MediaQuery.textScalerOf(context).scale(14);

    final buttons = <Widget>[
      _GradeButton(
        key: const ValueKey('fsrs-grade-again'),
        label: l10n.gradeAgain,
        subtitle: intervalLabels?[fsrs.Rating.again],
        backgroundColor: scheme.errorContainer,
        foregroundColor: scheme.onErrorContainer,
        recommended: recommendedRating == fsrs.Rating.again,
        onPressed: enabled ? () => onGrade(fsrs.Rating.again) : null,
      ),
      _GradeButton(
        key: const ValueKey('fsrs-grade-hard'),
        label: l10n.gradeHard,
        subtitle: intervalLabels?[fsrs.Rating.hard],
        backgroundColor: semantics.warningContainer,
        foregroundColor: semantics.onWarningContainer,
        recommended: recommendedRating == fsrs.Rating.hard,
        onPressed: enabled ? () => onGrade(fsrs.Rating.hard) : null,
      ),
      _GradeButton(
        key: const ValueKey('fsrs-grade-good'),
        label: l10n.gradeGood,
        subtitle: intervalLabels?[fsrs.Rating.good],
        backgroundColor: semantics.successContainer,
        foregroundColor: semantics.onSuccessContainer,
        recommended: recommendedRating == fsrs.Rating.good,
        onPressed: enabled ? () => onGrade(fsrs.Rating.good) : null,
      ),
      _GradeButton(
        key: const ValueKey('fsrs-grade-easy'),
        label: l10n.gradeEasy,
        subtitle: intervalLabels?[fsrs.Rating.easy],
        backgroundColor: semantics.infoContainer,
        foregroundColor: semantics.onInfoContainer,
        recommended: recommendedRating == fsrs.Rating.easy,
        onPressed: enabled ? () => onGrade(fsrs.Rating.easy) : null,
      ),
    ];

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: padding,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final useGrid = constraints.maxWidth < 360 || scaled14 >= 19;
              if (useGrid) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(child: buttons[0]),
                        const SizedBox(width: 8),
                        Expanded(child: buttons[1]),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(child: buttons[2]),
                        const SizedBox(width: 8),
                        Expanded(child: buttons[3]),
                      ],
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  for (var i = 0; i < buttons.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(child: buttons[i]),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _GradeButton extends StatelessWidget {
  const _GradeButton({
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.onPressed,
    this.subtitle,
    this.recommended = false,
    super.key,
  });

  final String label;
  final String? subtitle;
  final Color backgroundColor;
  final Color foregroundColor;
  final VoidCallback? onPressed;
  final bool recommended;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isEnabled = onPressed != null;
    final effectiveForeground = isEnabled
        ? foregroundColor
        : scheme.onSurface.withValues(alpha: 0.38);
    return FilledButton.tonal(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: backgroundColor,
        foregroundColor: foregroundColor,
        minimumSize: const Size(48, 48),
        padding: EdgeInsets.symmetric(
          horizontal: 10,
          vertical: subtitle == null ? 10 : 8,
        ),
        side: recommended
            ? BorderSide(color: effectiveForeground, width: 2)
            : BorderSide.none,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: subtitle == null
          ? Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelSmall?.copyWith(
                    color: effectiveForeground.withValues(
                      alpha: effectiveForeground.a * 0.8,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
