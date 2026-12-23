import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/l10n/l10n.dart';

/// Accessible, responsive spaced-repetition rating bar (`Again / Hard / Good / Easy`).
///
/// Renders as a 4-column row on standard screens and automatically wraps into
/// a 2×2 grid on narrow viewports (`< 360dp`) or enlarged text scales
/// (`textScaler.scale(14) >= 19`) so labels never truncate or overflow.
class FsrsGradeBar extends StatelessWidget {
  const FsrsGradeBar({
    required this.onGrade,
    this.enabled = true,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 12),
    super.key,
  });

  /// Called when the user selects one of the four FSRS ratings.
  final ValueChanged<fsrs.Rating> onGrade;

  /// Whether buttons are interactive.
  final bool enabled;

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
        backgroundColor: scheme.errorContainer,
        foregroundColor: scheme.onErrorContainer,
        onPressed: enabled ? () => onGrade(fsrs.Rating.again) : null,
      ),
      _GradeButton(
        key: const ValueKey('fsrs-grade-hard'),
        label: l10n.gradeHard,
        backgroundColor: semantics.warningContainer,
        foregroundColor: semantics.onWarningContainer,
        onPressed: enabled ? () => onGrade(fsrs.Rating.hard) : null,
      ),
      _GradeButton(
        key: const ValueKey('fsrs-grade-good'),
        label: l10n.gradeGood,
        backgroundColor: semantics.successContainer,
        foregroundColor: semantics.onSuccessContainer,
        onPressed: enabled ? () => onGrade(fsrs.Rating.good) : null,
      ),
      _GradeButton(
        key: const ValueKey('fsrs-grade-easy'),
        label: l10n.gradeEasy,
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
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
    super.key,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return FilledButton.tonal(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: backgroundColor,
        foregroundColor: foregroundColor,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}
