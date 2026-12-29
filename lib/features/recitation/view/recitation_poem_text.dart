import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/features/reader/poem_text_search.dart';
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

typedef _TokenVisualState = ({
  WordVerdict verdict,
  bool isHidden,
  bool hasHeard,
});

typedef _TokenTransition = ({
  _TokenVisualState from,
  Duration startElapsed,
});

/// Renders a located poem with its original line breaks, punctuation, and
/// inline word-level recitation feedback.
///
/// Correctly recited words tint green, unreached words stay muted (or masked
/// when [hidePending] is true), skipped words highlight with a dashed error
/// underline, and substituted words highlight with a wavy error underline
/// followed inline by what was heard. Changes to token states animate smoothly
/// over [transitionDuration].
class RecitationPoemText extends StatefulWidget {
  const RecitationPoemText({
    required this.normalizedText,
    required this.feedback,
    this.hidePending = false,
    this.deferTrailingError = false,
    this.revealUpToToken,
    this.frontierKey,
    this.transitionDuration = const Duration(milliseconds: 280),
    this.searchMatches = const <PoemTextMatch>[],
    this.activeSearchMatchIndex = 0,
    super.key,
  });

  /// Normalized poem carrying the original body and UTF-16 token offsets.
  final NormalizedText normalizedText;

  /// Per-word feedback keyed by token index in [normalizedText].
  final List<WordFeedback> feedback;

  /// When true, unreached pending tokens outside the spoken/peeked span are
  /// masked so recitation stays closed-book.
  final bool hidePending;

  /// When true (during live streaming), treats a trailing substituted word as
  /// pending until either the next word arrives or recognition finishes, so
  /// partially decoded words like `не` → `нежно` do not flash as errors.
  final bool deferTrailingError;

  /// Optional exclusive token index revealed by user peeks when [hidePending]
  /// is true.
  final int? revealUpToToken;

  /// Optional key attached to a zero-width marker at the latest recited token
  /// so scrollable parents can keep the active line in view.
  final GlobalKey? frontierKey;

  /// Duration of smooth per-token reveal/verdict transitions.
  final Duration transitionDuration;

  /// Optional in-text search matches to highlight on visible tokens.
  final List<PoemTextMatch> searchMatches;

  /// Index of the active match inside [searchMatches] for stronger tinting.
  final int activeSearchMatchIndex;

  @override
  State<RecitationPoemText> createState() => _RecitationPoemTextState();
}

class _RecitationPoemTextState extends State<RecitationPoemText>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  late String _lastOriginal;
  late Map<int, _TokenVisualState> _previousStates;
  final Map<int, _TokenTransition> _transitions = <int, _TokenTransition>{};
  Duration _elapsed = Duration.zero;

  static ({
    Map<int, WordFeedback> feedbackByToken,
    int? firstRecited,
    int? lastRecited,
    int effectiveFrontier,
  })
  _analyzeFeedback(RecitationPoemText widget) {
    final feedbackByToken = <int, WordFeedback>{
      for (final item in widget.feedback) item.tokenIndex: item,
    };
    final nonPending = <int>[
      for (final item in widget.feedback)
        if (item.verdict != WordVerdict.pending) item.tokenIndex,
    ];
    if (widget.deferTrailingError && nonPending.isNotEmpty) {
      final trailingIndex = nonPending.last;
      final trailing = feedbackByToken[trailingIndex];
      if (trailing != null &&
          trailing.verdict == WordVerdict.wrong &&
          trailing.heard != null) {
        feedbackByToken.remove(trailingIndex);
        nonPending.removeLast();
      }
    }
    final firstRecited = nonPending.isEmpty ? null : nonPending.first;
    final lastRecited = nonPending.isEmpty ? null : nonPending.last;
    final spokenFrontier = lastRecited == null ? 0 : lastRecited + 1;
    final effectiveFrontier =
        widget.revealUpToToken != null &&
            widget.revealUpToToken! > spokenFrontier
        ? widget.revealUpToToken!
        : spokenFrontier;
    return (
      feedbackByToken: feedbackByToken,
      firstRecited: firstRecited,
      lastRecited: lastRecited,
      effectiveFrontier: effectiveFrontier,
    );
  }

  static bool _isTokenHidden({
    required bool hidePending,
    required WordVerdict verdict,
    required int index,
    required int effectiveFrontier,
    required int? firstRecited,
  }) =>
      hidePending &&
      verdict == WordVerdict.pending &&
      (index >= effectiveFrontier ||
          (firstRecited != null && index < firstRecited));

  static Map<int, _TokenVisualState> _computeTokenStates(
    RecitationPoemText widget,
  ) {
    final info = _analyzeFeedback(widget);
    final tokens = widget.normalizedText.tokens;
    return <int, _TokenVisualState>{
      for (var i = 0; i < tokens.length; i++)
        i: () {
          final word = info.feedbackByToken[i];
          final verdict = word?.verdict ?? WordVerdict.pending;
          return (
            verdict: verdict,
            isHidden: _isTokenHidden(
              hidePending: widget.hidePending,
              verdict: verdict,
              index: i,
              effectiveFrontier: info.effectiveFrontier,
              firstRecited: info.firstRecited,
            ),
            hasHeard: word?.heard != null,
          );
        }(),
    };
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _lastOriginal = widget.normalizedText.original;
    _previousStates = _computeTokenStates(widget);
  }

  @override
  void didUpdateWidget(RecitationPoemText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextStates = _computeTokenStates(widget);
    final disableAnimations =
        widget.transitionDuration <= Duration.zero ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (disableAnimations || widget.normalizedText.original != _lastOriginal) {
      _transitions.clear();
      if (_ticker.isActive) _ticker.stop();
      _elapsed = Duration.zero;
      _lastOriginal = widget.normalizedText.original;
      _previousStates = nextStates;
      return;
    }

    final startElapsed = _ticker.isActive ? _elapsed : Duration.zero;
    for (final entry in nextStates.entries) {
      final prev = _previousStates[entry.key];
      if (prev != null && prev != entry.value) {
        _transitions[entry.key] = (
          from: prev,
          startElapsed: startElapsed,
        );
      }
    }
    _previousStates = nextStates;
    if (_transitions.isNotEmpty && !_ticker.isActive) {
      _elapsed = Duration.zero;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    _elapsed = elapsed;
    final duration = widget.transitionDuration;
    _transitions.removeWhere((_, tr) => elapsed - tr.startElapsed >= duration);
    if (_transitions.isEmpty) {
      _ticker.stop();
      _elapsed = Duration.zero;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  TextStyle _styleForState({
    required WordVerdict verdict,
    required bool isHidden,
    required bool hasHeard,
    required TextStyle correctStyle,
    required TextStyle substitutedStyle,
    required TextStyle skippedStyle,
    required TextStyle pendingStyle,
    required TextStyle hiddenStyle,
  }) {
    if (isHidden) return hiddenStyle;
    return switch (verdict) {
      WordVerdict.correct => correctStyle,
      WordVerdict.wrong when hasHeard => substitutedStyle,
      WordVerdict.wrong => skippedStyle,
      WordVerdict.pending => pendingStyle,
    };
  }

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
    final hiddenStyle = pendingStyle.copyWith(
      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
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

    final original = widget.normalizedText.original;
    final tokens = widget.normalizedText.tokens;
    final info = _analyzeFeedback(widget);
    final feedbackByToken = info.feedbackByToken;
    final firstRecited = info.firstRecited;
    final lastRecited = info.lastRecited;
    final effectiveFrontier = info.effectiveFrontier;
    final durationMicros = widget.transitionDuration.inMicroseconds;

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
        final hideGap =
            widget.hidePending &&
            (i >= effectiveFrontier ||
                (firstRecited != null &&
                    (i < firstRecited || (i == firstRecited && i > 0))));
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
      final isHidden = _isTokenHidden(
        hidePending: widget.hidePending,
        verdict: verdict,
        index: i,
        effectiveFrontier: effectiveFrontier,
        firstRecited: firstRecited,
      );
      final surface = original.substring(token.start, token.end);
      final targetStyle = _styleForState(
        verdict: verdict,
        isHidden: isHidden,
        hasHeard: heard != null,
        correctStyle: correctStyle,
        substitutedStyle: substitutedStyle,
        skippedStyle: skippedStyle,
        pendingStyle: pendingStyle,
        hiddenStyle: hiddenStyle,
      );
      final transition = _transitions[i];
      var tokenStyle = targetStyle;
      var heardOpacity = 1.0;
      if (transition != null && durationMicros > 0) {
        final rawT =
            ((_elapsed - transition.startElapsed).inMicroseconds /
                    durationMicros)
                .clamp(0.0, 1.0);
        final t = Curves.easeOutCubic.transform(rawT);
        final fromStyle = _styleForState(
          verdict: transition.from.verdict,
          isHidden: transition.from.isHidden,
          hasHeard: transition.from.hasHeard,
          correctStyle: correctStyle,
          substitutedStyle: substitutedStyle,
          skippedStyle: skippedStyle,
          pendingStyle: pendingStyle,
          hiddenStyle: hiddenStyle,
        );
        final color = transition.from.isHidden && !isHidden
            ? Color.lerp(
                targetStyle.color?.withValues(alpha: 0.15),
                targetStyle.color,
                t,
              )
            : Color.lerp(fromStyle.color, targetStyle.color, t);
        final backgroundColor = !isHidden && verdict == WordVerdict.correct
            ? semantics.successContainer.withValues(alpha: 0.65 * (1.0 - t))
            : Color.lerp(
                fromStyle.backgroundColor,
                targetStyle.backgroundColor,
                t,
              );
        tokenStyle = targetStyle.copyWith(
          color: color,
          backgroundColor: backgroundColor,
        );
        heardOpacity = t;
      }
      final searchMatches = widget.searchMatches;
      var inSearchMatch = false;
      var isActiveSearchMatch = false;
      if (!isHidden && searchMatches.isNotEmpty) {
        final activeIdx = widget.activeSearchMatchIndex;
        for (var m = 0; m < searchMatches.length; m++) {
          final match = searchMatches[m];
          if (token.start < match.end && token.end > match.start) {
            inSearchMatch = true;
            if (m == activeIdx) {
              isActiveSearchMatch = true;
              break;
            }
          }
        }
      }
      if (inSearchMatch) {
        tokenStyle = tokenStyle.copyWith(
          backgroundColor: isActiveSearchMatch
              ? colorScheme.tertiaryContainer
              : colorScheme.secondaryContainer.withValues(alpha: 0.7),
        );
      }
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
              opacity: heardOpacity,
            ),
          );
        }
      }
      if (widget.frontierKey != null && i == lastRecited) {
        spans.add(
          WidgetSpan(
            child: SizedBox(key: widget.frontierKey, width: 0, height: 1),
          ),
        );
      }
    }

    if (cursor < original.length) {
      final rawTail = original.substring(cursor);
      final hideTail = widget.hidePending && tokens.length > effectiveFrontier;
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
    double opacity = 1.0,
  }) {
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Opacity(
            opacity: opacity,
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
      ),
    );
  }
}
