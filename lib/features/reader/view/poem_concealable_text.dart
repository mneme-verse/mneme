import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/reader/poem_text_search.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';

/// Renders [text] with optional highlighted in-poem search [matches].
class HighlightedPoemText extends StatelessWidget {
  const HighlightedPoemText({
    required this.text,
    required this.style,
    this.matches = const <PoemTextMatch>[],
    this.activeMatchIndex = 0,
    this.textKey,
    super.key,
  });

  final String text;
  final TextStyle style;
  final List<PoemTextMatch> matches;
  final int activeMatchIndex;
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    if (matches.isEmpty) {
      return Text(text, key: textKey, style: style);
    }
    final scheme = Theme.of(context).colorScheme;
    final spans = <TextSpan>[];
    var cursor = 0;
    for (var i = 0; i < matches.length; i++) {
      final match = matches[i];
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final isActive = i == activeMatchIndex;
      spans.add(
        TextSpan(
          text: text.substring(match.start, match.end),
          style: TextStyle(
            backgroundColor: isActive
                ? scheme.primary
                : scheme.primaryContainer.withValues(alpha: 0.55),
            color: isActive ? scheme.onPrimary : null,
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return Text.rich(
      TextSpan(style: style, children: spans),
      key: textKey,
    );
  }
}

/// Renders poem or chunk text with deterministic letter concealment and
/// tap-to-peek per word.
class ConcealablePoemText extends StatefulWidget {
  const ConcealablePoemText({
    required this.normalized,
    required this.fraction,
    required this.seed,
    required this.peekedTokens,
    required this.onTogglePeek,
    required this.style,
    super.key,
  });

  final NormalizedText normalized;
  final double fraction;
  final int seed;
  final Set<int> peekedTokens;
  final ValueChanged<int> onTogglePeek;
  final TextStyle style;

  @override
  State<ConcealablePoemText> createState() => _ConcealablePoemTextState();
}

class _ConcealablePoemTextState extends State<ConcealablePoemText> {
  final Map<int, TapGestureRecognizer> _recognizers =
      <int, TapGestureRecognizer>{};

  void _disposeRecognizers() {
    for (final recognizer in _recognizers.values) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final original = widget.normalized.original;
    final tokens = widget.normalized.tokens;
    final activeIndices = <int>{};
    final spans = <InlineSpan>[];
    var cursor = 0;

    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (token.start > cursor) {
        spans.add(TextSpan(text: original.substring(cursor, token.start)));
      }
      final surface = original.substring(token.start, token.end);
      final masked = concealWordLetters(
        surface,
        fraction: widget.fraction,
        seed: widget.seed ^ (i * 0x9e3779b1),
      );
      final hasHiddenLetters = masked != surface;
      final isPeeked = widget.peekedTokens.contains(i);
      if (hasHiddenLetters) {
        activeIndices.add(i);
        final recognizer = _recognizers.putIfAbsent(i, TapGestureRecognizer.new)
          ..onTap = () => widget.onTogglePeek(i);
        spans.add(
          TextSpan(
            text: isPeeked ? surface : masked,
            style: isPeeked
                ? widget.style.copyWith(
                    color: scheme.primary,
                    decoration: TextDecoration.underline,
                    decorationStyle: TextDecorationStyle.dotted,
                  )
                : widget.style,
            recognizer: recognizer,
          ),
        );
      } else {
        spans.add(TextSpan(text: surface));
      }
      cursor = token.end;
    }
    _recognizers.removeWhere((index, recognizer) {
      if (activeIndices.contains(index)) return false;
      recognizer.dispose();
      return true;
    });
    if (cursor < original.length) {
      spans.add(TextSpan(text: original.substring(cursor)));
    }
    return Text.rich(
      TextSpan(style: widget.style, children: spans),
      key: const ValueKey('chunk-hidden-text'),
    );
  }
}

/// Progressive stanza reveal/hide control bar displayed above or below a
/// collapsed chunk card.
class ChunkContextControlBar extends StatelessWidget {
  const ChunkContextControlBar({
    required this.isBefore,
    required this.isExpanded,
    required this.hasMore,
    required this.onExpand,
    required this.onHide,
    super.key,
  });

  final bool isBefore;
  final bool isExpanded;
  final bool hasMore;
  final VoidCallback onExpand;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final mutedColor = theme.colorScheme.onSurfaceVariant;
    final buttonStyle = TextButton.styleFrom(
      foregroundColor: mutedColor,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    );

    final expandKey = ValueKey(
      isBefore ? 'chunk-context-before-expand' : 'chunk-context-after-expand',
    );
    final hideKey = ValueKey(
      isBefore ? 'chunk-context-before-hide' : 'chunk-context-after-hide',
    );
    final boundaryKey = ValueKey(
      isBefore ? 'chunk-context-start-label' : 'chunk-context-end-label',
    );

    final Widget leading;
    if (!isExpanded || hasMore) {
      final label = isBefore
          ? (isExpanded ? l10n.contextShowEarlier : l10n.contextShowPrevious)
          : (isExpanded ? l10n.contextShowMore : l10n.contextShowNext);
      leading = TextButton.icon(
        key: expandKey,
        style: buttonStyle,
        onPressed: onExpand,
        icon: Icon(
          isBefore ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          size: 18,
        ),
        label: Text(label),
      );
    } else {
      leading = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text(
          isBefore ? l10n.contextStartOfPoem : l10n.contextEndOfPoem,
          key: boundaryKey,
          style: theme.textTheme.labelMedium?.copyWith(color: mutedColor),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: leading,
            ),
          ),
          if (isExpanded)
            TextButton(
              key: hideKey,
              style: buttonStyle,
              onPressed: onHide,
              child: Text(l10n.contextHide),
            ),
        ],
      ),
    );
  }
}
