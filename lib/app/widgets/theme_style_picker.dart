import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/l10n/l10n.dart';

/// Compact two-card live preview picker for switching between
/// [MnemeThemeStyle.modern] and [MnemeThemeStyle.classic].
class ThemeStylePicker extends StatelessWidget {
  /// Creates a [ThemeStylePicker].
  const ThemeStylePicker({
    required this.selected,
    required this.onChanged,
    super.key,
  });

  /// Currently selected visual theme style.
  final MnemeThemeStyle selected;

  /// Called when the user picks a style card.
  final ValueChanged<MnemeThemeStyle> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      children: [
        Expanded(
          child: _ThemeStyleCard(
            key: const ValueKey('theme-style-modern'),
            style: MnemeThemeStyle.modern,
            label: l10n.themeStyleModern,
            isSelected: selected == MnemeThemeStyle.modern,
            onTap: () => onChanged(MnemeThemeStyle.modern),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _ThemeStyleCard(
            key: const ValueKey('theme-style-classic'),
            style: MnemeThemeStyle.classic,
            label: l10n.themeStyleClassic,
            isSelected: selected == MnemeThemeStyle.classic,
            onTap: () => onChanged(MnemeThemeStyle.classic),
          ),
        ),
      ],
    );
  }
}

class _ThemeStyleCard extends StatelessWidget {
  const _ThemeStyleCard({
    required this.style,
    required this.label,
    required this.isSelected,
    required this.onTap,
    super.key,
  });

  final MnemeThemeStyle style;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final previewScheme = MnemeTheme.colorSchemeFor(theme.brightness, style);
    final isClassic = style == MnemeThemeStyle.classic;
    final cardRadius = isClassic ? 8.0 : 14.0;
    final swatchRadius = isClassic ? 4.0 : 10.0;

    return Semantics(
      button: true,
      selected: isSelected,
      inMutuallyExclusiveGroup: true,
      label: label,
      child: Material(
        color: isSelected
            ? scheme.secondaryContainer.withValues(alpha: 0.45)
            : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cardRadius),
          side: BorderSide(
            color: isSelected ? scheme.primary : scheme.outlineVariant,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: previewScheme.surface,
                    borderRadius: BorderRadius.circular(swatchRadius),
                    border: Border.all(color: previewScheme.outlineVariant),
                  ),
                  child: Row(
                    children: [
                      Text(
                        'Aa',
                        style: TextStyle(
                          fontFamily: isClassic
                              ? mnemeClassicHeadingFontFamily
                              : null,
                          fontFamilyFallback: isClassic
                              ? mnemeClassicFontFallback
                              : null,
                          fontSize: isClassic ? 19 : 16,
                          height: 1,
                          fontWeight: FontWeight.w700,
                          color: previewScheme.onSurface,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              height: 4,
                              decoration: BoxDecoration(
                                color: previewScheme.primary.withValues(
                                  alpha: 0.85,
                                ),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                            const SizedBox(height: 5),
                            FractionallySizedBox(
                              widthFactor: 0.7,
                              child: Container(
                                height: 4,
                                decoration: BoxDecoration(
                                  color: previewScheme.onSurfaceVariant
                                      .withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: previewScheme.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: previewScheme.secondary,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: isSelected
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      isSelected
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      size: 18,
                      color: isSelected
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
