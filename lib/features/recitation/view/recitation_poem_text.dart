import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';

/// Closing/trailing punctuation attached to the preceding word, so inline
/// heard annotations sit cleanly after `мгновенье:` or `dreary,` instead of
/// splitting the word from its punctuation.
final _trailingPunctuation = RegExp(r'''^[,.:;!?…»”’'")\]]+''');

/// Readable green accent for correctly recited words across themes.
Color recitationCorrectColor(Brightness brightness) {
  return brightness == Brightness.dark
      ? MnemeSemanticColors.dark.success
      : MnemeSemanticColors.light.success;
}

/// Renders a located poem with its original line breaks, punctuation, and
/// inline word-level recitation feedback.
///
/// Correctly recited words tint green, unreached words stay muted, skipped
/// words highlight with a dashed error underline, and substituted words
/// highlight with a wavy error underline followed inline by what was heard.
class RecitationPoemText extends StatelessWidget {
  const RecitationPoemText({
    required this.normalizedText,
    required this.feedback,
    this.hidePending = false,
    this.revealUpToToken,
    this.frontierKey,
    super.key,
  });

  /// Normalized poem carrying the original body and UTF-16 token offsets.
  final NormalizedText normalizedText;

  /// Per-word feedback keyed by token index in [normalizedText].
  final List<WordFeedback> feedback;

  /// When true, unreached pending tokens at or after the spoken/peeked frontier
  /// are masked so targeted recitation stays closed-book.
  final bool hidePending;

  /// Optional exclusive token index revealed by user peeks when [hidePending]
  /// is true.
  final int? revealUpToToken;

  /// Optional key attached to a zero-width marker at the latest recited token
  /// so scrollable parents can keep the active line in view.
  final GlobalKey? frontierKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final baseStyle = MnemeTypography.poemStyle(context);
    final correctStyle = baseStyle.copyWith(color: semantics.success);
    final pendingStyle = baseStyle.copyWith(
      color: colorScheme.onSurfaceVariant,
    );
    final punctuationStyle = baseStyle.copyWith(color: colorScheme.onSurface);
    final substitutedStyle = baseStyle.copyWith(
      color: colorScheme.onErrorContainer,
      backgroundColor: colorScheme.errorContainer,
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.wavy,
      decorationColor: colorScheme.error,
    );
    final skippedStyle = baseStyle.copyWith(
      color: colorScheme.error,
      backgroundColor: colorScheme.errorContainer.withValues(alpha: 0.55),
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.dashed,
      decorationColor: colorScheme.error,
    );
    final heardStyle = theme.textTheme.labelMedium!.copyWith(
      color: colorScheme.error,
      decoration: TextDecoration.lineThrough,
      decorationColor: colorScheme.error,
      fontWeight: FontWeight.w600,
    );

    final original = normalizedText.original;
    final tokens = normalizedText.tokens;
    final feedbackByToken = <int, WordFeedback>{
      for (final item in feedback) item.tokenIndex: item,
    };

    int? firstRecited;
    int? lastRecited;
    for (final item in feedback) {
      if (item.verdict == WordVerdict.pending) continue;
      firstRecited ??= item.tokenIndex;
      lastRecited = item.tokenIndex;
    }
    final spokenFrontier = lastRecited == null ? 0 : lastRecited + 1;
    final effectiveFrontier =
        revealUpToToken != null && revealUpToToken! > spokenFrontier
        ? revealUpToToken!
        : spokenFrontier;

    final spans = <InlineSpan>[];
    var cursor = 0;

    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (token.start > cursor) {
        final inRecited =
            firstRecited != null &&
            lastRecited != null &&
            i >= firstRecited &&
            i <= lastRecited;
        final rawGap = original.substring(cursor, token.start);
        final hideGap = hidePending && i >= effectiveFrontier;
        final gapText = hideGap
            ? rawGap.replaceAll(RegExp(r'[^\n ]'), '')
            : rawGap;
        spans.add(
          TextSpan(
            text: gapText,
            style: inRecited ? punctuationStyle : pendingStyle,
          ),
        );
      }

      final word = feedbackByToken[i];
      final verdict = word?.verdict ?? WordVerdict.pending;
      final heard = word?.heard;
      final isHidden =
          hidePending &&
          verdict == WordVerdict.pending &&
          i >= effectiveFrontier;
      final surface = original.substring(token.start, token.end);
      final tokenStyle = switch (verdict) {
        WordVerdict.correct => correctStyle,
        WordVerdict.wrong when heard != null => substitutedStyle,
        WordVerdict.wrong => skippedStyle,
        WordVerdict.pending => pendingStyle,
      };
      final semanticsLabel = switch (verdict) {
        WordVerdict.wrong when heard != null => l10n.wordSubstituted(
          surface,
          heard,
        ),
        WordVerdict.wrong => l10n.wordSkipped(surface),
        WordVerdict.correct || WordVerdict.pending => null,
      };
      spans.add(
        TextSpan(
          text: isHidden ? '____' : surface,
          style: tokenStyle,
          semanticsLabel: semanticsLabel,
        ),
      );
      cursor = token.end;

      if (verdict != WordVerdict.pending) {
        final gapEnd = i + 1 < tokens.length
            ? tokens[i + 1].start
            : original.length;
        final trailing = _trailingPunctuation.firstMatch(
          original.substring(cursor, gapEnd),
        );
        if (trailing != null) {
          spans.add(
            TextSpan(
              text: trailing.group(0),
              style: punctuationStyle,
            ),
          );
          cursor += trailing.end;
        }
        if (verdict == WordVerdict.wrong && heard != null) {
          spans.add(
            _heardSpan(
              tokenIndex: i,
              heard: heard,
              colorScheme: colorScheme,
              style: heardStyle,
            ),
          );
        }
      }
      if (frontierKey != null && i == lastRecited) {
        spans.add(
          WidgetSpan(
            child: SizedBox(key: frontierKey, width: 0, height: 1),
          ),
        );
      }
    }

    if (cursor < original.length) {
      final rawTail = original.substring(cursor);
      final hideTail = hidePending && tokens.length > effectiveFrontier;
      spans.add(
        TextSpan(
          text: hideTail ? rawTail.replaceAll(RegExp(r'[^\n ]'), '') : rawTail,
          style: pendingStyle,
        ),
      );
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      key: const ValueKey('recitation-poem-body'),
    );
  }

  InlineSpan _heardSpan({
    required int tokenIndex,
    required String heard,
    required ColorScheme colorScheme,
    required TextStyle style,
  }) {
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: DecoratedBox(
            key: ValueKey('heard-$tokenIndex'),
            decoration: BoxDecoration(
              color: colorScheme.errorContainer.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: colorScheme.error.withValues(alpha: 0.35),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              child: Text(heard, style: style),
            ),
          ),
        ),
      ),
    );
  }
}
