import 'package:material_ui/material_ui.dart';
import 'package:mneme/l10n/l10n.dart';

/// How poem or chunk text is presented during active-recall review or after a
/// voice recitation check.
enum ChunkDisplayMode {
  /// Uniform letter concealment with tap-to-peek for self-testing.
  hidden,

  /// Recitation feedback or previous mistakes highlighted inline.
  mistakes,

  /// Clean full text revealed.
  revealed,
}

/// Responsive display-mode switcher (`Hide / Mistakes|Markup / Show|Clean`)
/// with an optional letter-concealment slider.
class PoemDisplayModeBar extends StatelessWidget {
  const PoemDisplayModeBar({
    required this.mode,
    required this.onModeChanged,
    this.showHiddenOption = true,
    this.showMarkupOption = false,
    this.markupLabel,
    this.cleanLabel,
    this.concealment = 1.0,
    this.isListening = false,
    this.onConcealmentChanged,
    super.key,
  });

  final ChunkDisplayMode mode;
  final bool showHiddenOption;
  final bool showMarkupOption;
  final String? markupLabel;
  final String? cleanLabel;
  final double concealment;
  final bool isListening;
  final ValueChanged<ChunkDisplayMode> onModeChanged;
  final ValueChanged<double>? onConcealmentChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final effectiveMarkupLabel = markupLabel ?? l10n.showMistakes;
    final effectiveCleanLabel = cleanLabel ?? l10n.showText;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final useChips =
                constraints.maxWidth < 380 ||
                MediaQuery.textScalerOf(context).scale(14) >= 19;
            if (useChips) {
              return Wrap(
                key: const ValueKey('chunk-display-mode'),
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (showHiddenOption)
                    ChoiceChip(
                      showCheckmark: false,
                      avatar: const Icon(
                        Icons.visibility_off_outlined,
                        size: 18,
                      ),
                      label: Text(l10n.hideText),
                      selected: mode == ChunkDisplayMode.hidden,
                      onSelected: (_) => onModeChanged(ChunkDisplayMode.hidden),
                    ),
                  if (showMarkupOption)
                    ChoiceChip(
                      showCheckmark: false,
                      avatar: const Icon(Icons.error_outline, size: 18),
                      label: Text(effectiveMarkupLabel),
                      selected: mode == ChunkDisplayMode.mistakes,
                      onSelected: (_) =>
                          onModeChanged(ChunkDisplayMode.mistakes),
                    ),
                  ChoiceChip(
                    showCheckmark: false,
                    avatar: const Icon(Icons.visibility_outlined, size: 18),
                    label: Text(effectiveCleanLabel),
                    selected: mode == ChunkDisplayMode.revealed,
                    onSelected: (_) => onModeChanged(ChunkDisplayMode.revealed),
                  ),
                ],
              );
            }
            return SegmentedButton<ChunkDisplayMode>(
              key: const ValueKey('chunk-display-mode'),
              showSelectedIcon: false,
              style: const ButtonStyle(
                padding: WidgetStatePropertyAll<EdgeInsets>(
                  EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              segments: [
                if (showHiddenOption)
                  ButtonSegment<ChunkDisplayMode>(
                    value: ChunkDisplayMode.hidden,
                    label: Text(
                      l10n.hideText,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                    icon: const Icon(Icons.visibility_off_outlined),
                  ),
                if (showMarkupOption)
                  ButtonSegment<ChunkDisplayMode>(
                    value: ChunkDisplayMode.mistakes,
                    label: Text(
                      effectiveMarkupLabel,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                    icon: const Icon(Icons.error_outline),
                  ),
                ButtonSegment<ChunkDisplayMode>(
                  value: ChunkDisplayMode.revealed,
                  label: Text(
                    effectiveCleanLabel,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                  icon: const Icon(Icons.visibility_outlined),
                ),
              ],
              selected: {mode},
              onSelectionChanged: (selection) => onModeChanged(selection.first),
            );
          },
        ),
        if (showHiddenOption &&
            onConcealmentChanged != null &&
            mode != ChunkDisplayMode.mistakes &&
            !isListening) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.concealmentLabel((concealment * 100).round()),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (mode == ChunkDisplayMode.hidden)
                Text(
                  l10n.tapWordToPeekHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          Slider(
            key: const ValueKey('chunk-concealment-slider'),
            divisions: 10,
            value: concealment,
            label: '${(concealment * 100).round()}%',
            onChanged: onConcealmentChanged,
          ),
        ],
      ],
    );
  }
}
