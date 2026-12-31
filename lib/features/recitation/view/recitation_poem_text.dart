import 'package:flutter/gestures.dart';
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
final _trailingPunctuation = RegExp(r'''^[,.:;!?…»”’'")\]}›]+''');

/// Spaced closing punctuation (e.g. French `Quoi ?`, `Dit-il :`) at the start
/// of a same-line gap, owned by the preceding word.
final _spacedTrailingPunctuation = RegExp(r'''^[ \t]+[,.:;!?…»”’'")\]}›]+''');

/// Opening punctuation attached to the following word after horizontal space
/// (e.g. ` «Спи`, ` (тихо`, ` “Once`, ` « Quoi`).
final _leadingPunctuation = RegExp(r'''(?<=[ \t])[«„“‘'"(\[{‹¡¿]+[ \t]*$''');

final _maskHiddenChars = RegExp(r'[^\n ]');
final _whitespaceOnly = RegExp(r'^\s+$');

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
  _TokenVisualState? midTarget,
  double midRawT,
  Duration startElapsed,
});

typedef _BlendedVisual = ({
  Color? color,
  Color? punctColor,
  Color? backgroundColor,
  Color? decorationColor,
});

typedef _ResolvedToken = ({
  _TokenVisualState state,
  TextStyle wordStyle,
  TextStyle punctStyle,
  String? heard,
  double heardOpacity,
  _TokenTransition? transition,
});

/// Returns the token index of a trailing substituted or unclear word in
/// [feedback] that should be deferred while live streaming so half-recognized
/// words do not flash as errors, or `null` if none should be deferred.
int? deferredTrailingErrorToken(
  List<WordFeedback> feedback, {
  required bool deferTrailingError,
}) {
  if (!deferTrailingError) return null;
  for (var i = feedback.length - 1; i >= 0; i--) {
    final item = feedback[i];
    if (item.verdict == WordVerdict.pending) continue;
    return (item.verdict == WordVerdict.wrong ||
                item.verdict == WordVerdict.unclear) &&
            item.heard != null
        ? item.tokenIndex
        : null;
  }
  return null;
}

/// Renders a located poem with its original line breaks, punctuation, and
/// inline word-level recitation feedback.
///
/// Correctly recited words and their punctuation tint green, unreached words
/// stay muted (or masked when [hidePending] is true unless their line index is
/// in [peekedLines]), skipped words highlight with a dashed error underline,
/// and substituted words highlight with a wavy error underline followed inline
/// by what was heard. When [onTogglePeekLine] is provided and [hidePending] is
/// true, tapping any line with maskable pending words invokes it with that
/// line's index. Changes to token states animate smoothly over
/// [transitionDuration].
class RecitationPoemText extends StatefulWidget {
  const RecitationPoemText({
    required this.normalizedText,
    required this.feedback,
    this.hidePending = false,
    this.deferTrailingError = false,
    this.peekedLines = const <int>{},
    this.onTogglePeekLine,
    this.frontierKey,
    this.transitionDuration = const Duration(milliseconds: 380),
    this.searchMatches = const <PoemTextMatch>[],
    this.activeSearchMatchIndex = 0,
    super.key,
  });

  /// Normalized poem carrying the original body and UTF-16 token offsets.
  final NormalizedText normalizedText;

  /// Per-word feedback keyed by token index in [normalizedText].
  final List<WordFeedback> feedback;

  /// When true, unreached pending tokens outside the spoken span are masked
  /// unless their line index is present in [peekedLines].
  final bool hidePending;

  /// When true (during live streaming), treats a trailing substituted word as
  /// pending until either the next word arrives or recognition finishes, so
  /// partially decoded words like `не` → `нежно` do not flash as errors.
  final bool deferTrailingError;

  /// Line indices whose maskable pending tokens are temporarily revealed when
  /// [hidePending] is true.
  final Set<int> peekedLines;

  /// Optional callback invoked with a `RecitationToken.lineIndex` when the user
  /// taps a line that still has maskable pending tokens.
  final ValueChanged<int>? onTogglePeekLine;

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
  final Map<int, TapGestureRecognizer> _lineRecognizers =
      <int, TapGestureRecognizer>{};
  Duration _elapsed = Duration.zero;

  static ({
    Map<int, WordFeedback> feedbackByToken,
    int? firstRecited,
    int? lastRecited,
    int spokenFrontier,
  })
  _analyzeFeedback(RecitationPoemText widget) {
    final deferredToken = deferredTrailingErrorToken(
      widget.feedback,
      deferTrailingError: widget.deferTrailingError,
    );
    final feedbackByToken = <int, WordFeedback>{};
    final nonPending = <int>[];
    for (final item in widget.feedback) {
      if (item.tokenIndex == deferredToken) continue;
      feedbackByToken[item.tokenIndex] = item;
      if (item.verdict != WordVerdict.pending) {
        nonPending.add(item.tokenIndex);
      }
    }
    final firstRecited = nonPending.isEmpty ? null : nonPending.first;
    final lastRecited = nonPending.isEmpty ? null : nonPending.last;
    final spokenFrontier = lastRecited == null ? 0 : lastRecited + 1;
    return (
      feedbackByToken: feedbackByToken,
      firstRecited: firstRecited,
      lastRecited: lastRecited,
      spokenFrontier: spokenFrontier,
    );
  }

  static bool _isTokenMaskable({
    required bool hidePending,
    required WordVerdict verdict,
    required int index,
    required int spokenFrontier,
    required int? firstRecited,
  }) =>
      hidePending &&
      verdict == WordVerdict.pending &&
      (index >= spokenFrontier ||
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
          final isMaskable = _isTokenMaskable(
            hidePending: widget.hidePending,
            verdict: verdict,
            index: i,
            spokenFrontier: info.spokenFrontier,
            firstRecited: info.firstRecited,
          );
          return (
            verdict: verdict,
            isHidden:
                isMaskable && !widget.peekedLines.contains(tokens[i].lineIndex),
            hasHeard: word?.heard != null,
          );
        }(),
    };
  }

  /// C1 bloom-and-fade envelope peaking at `1.0` near `rawT = 1/3`.
  static double _bloomEnvelope(double rawT) {
    if (rawT <= 0 || rawT >= 1) return 0;
    final inverse = 1 - rawT;
    return (6.75 * rawT * inverse * inverse).clamp(0.0, 1.0);
  }

  static Color? _punctuationColorFor({
    required WordVerdict verdict,
    required bool isHidden,
    required TextStyle correctStyle,
    required TextStyle unclearStyle,
    required TextStyle skippedStyle,
    required TextStyle pendingStyle,
    required TextStyle hiddenStyle,
  }) {
    if (isHidden) return hiddenStyle.color;
    return switch (verdict) {
      WordVerdict.correct => correctStyle.color,
      WordVerdict.unclear => unclearStyle.color,
      WordVerdict.wrong => skippedStyle.color,
      WordVerdict.pending => pendingStyle.color,
    };
  }

  static WordVerdict _pairVerdict(
    _TokenVisualState prev,
    _TokenVisualState next, {
    required bool isDirectConnector,
  }) {
    if (prev.verdict == WordVerdict.pending ||
        next.verdict == WordVerdict.pending) {
      return WordVerdict.pending;
    }
    if (prev.verdict == next.verdict) return prev.verdict;
    if (!isDirectConnector) return prev.verdict;
    return prev.verdict == WordVerdict.wrong ||
            next.verdict == WordVerdict.wrong
        ? WordVerdict.wrong
        : WordVerdict.unclear;
  }

  static TextStyle _styleForState({
    required _TokenVisualState state,
    required TextStyle correctStyle,
    required TextStyle unclearStyle,
    required TextStyle substitutedStyle,
    required TextStyle skippedStyle,
    required TextStyle pendingStyle,
    required TextStyle hiddenStyle,
  }) {
    if (state.isHidden) return hiddenStyle;
    return switch (state.verdict) {
      WordVerdict.correct => correctStyle,
      WordVerdict.unclear => unclearStyle,
      WordVerdict.wrong when state.hasHeard => substitutedStyle,
      WordVerdict.wrong => skippedStyle,
      WordVerdict.pending => pendingStyle,
    };
  }

  static _BlendedVisual _blendVisuals({
    required _BlendedVisual from,
    required bool fromHidden,
    required _BlendedVisual target,
    required _TokenVisualState targetState,
    required double rawT,
    required Color bloomColor,
  }) {
    final t = Curves.easeOutCubic.transform(rawT);
    final color = fromHidden && !targetState.isHidden
        ? Color.lerp(target.color?.withValues(alpha: 0), target.color, t)
        : Color.lerp(from.color, target.color, t);
    final punctColor = fromHidden && !targetState.isHidden
        ? Color.lerp(
            target.punctColor?.withValues(alpha: 0),
            target.punctColor,
            t,
          )
        : Color.lerp(from.punctColor, target.punctColor, t);
    final backgroundColor =
        !targetState.isHidden && targetState.verdict == WordVerdict.correct
        ? bloomColor.withValues(alpha: 0.48 * _bloomEnvelope(rawT))
        : Color.lerp(from.backgroundColor, target.backgroundColor, t);
    final decorationColor = target.decorationColor != null
        ? Color.lerp(
            from.decorationColor ??
                target.decorationColor!.withValues(alpha: 0),
            target.decorationColor,
            t,
          )
        : null;
    return (
      color: color,
      punctColor: punctColor,
      backgroundColor: backgroundColor,
      decorationColor: decorationColor,
    );
  }

  static _BlendedVisual _snapshotForState({
    required _TokenVisualState state,
    required TextStyle correctStyle,
    required TextStyle unclearStyle,
    required TextStyle substitutedStyle,
    required TextStyle skippedStyle,
    required TextStyle pendingStyle,
    required TextStyle hiddenStyle,
  }) {
    final style = _styleForState(
      state: state,
      correctStyle: correctStyle,
      unclearStyle: unclearStyle,
      substitutedStyle: substitutedStyle,
      skippedStyle: skippedStyle,
      pendingStyle: pendingStyle,
      hiddenStyle: hiddenStyle,
    );
    return (
      color: style.color,
      punctColor: _punctuationColorFor(
        verdict: state.verdict,
        isHidden: state.isHidden,
        correctStyle: correctStyle,
        unclearStyle: unclearStyle,
        skippedStyle: skippedStyle,
        pendingStyle: pendingStyle,
        hiddenStyle: hiddenStyle,
      ),
      backgroundColor: style.backgroundColor,
      decorationColor: style.decorationColor,
    );
  }

  static TextStyle _pairPunctStyle({
    required int prevIndex,
    required int nextIndex,
    required bool isDirectConnector,
    required List<_ResolvedToken> resolved,
    required Duration elapsed,
    required int durationMicros,
    required TextStyle baseStyle,
    required TextStyle correctStyle,
    required TextStyle unclearStyle,
    required TextStyle skippedStyle,
    required TextStyle pendingStyle,
    required TextStyle hiddenStyle,
  }) {
    final prev = resolved[prevIndex];
    final next = resolved[nextIndex];
    final targetColor = _punctuationColorFor(
      verdict: _pairVerdict(
        prev.state,
        next.state,
        isDirectConnector: isDirectConnector,
      ),
      isHidden: prev.state.isHidden || next.state.isHidden,
      correctStyle: correctStyle,
      unclearStyle: unclearStyle,
      skippedStyle: skippedStyle,
      pendingStyle: pendingStyle,
      hiddenStyle: hiddenStyle,
    );
    final prevTr = prev.transition;
    final nextTr = next.transition;
    final activeTr = switch ((prevTr, nextTr)) {
      (null, null) => null,
      (final p?, null) => p,
      (null, final n?) => n,
      (final p?, final n?) => n.startElapsed >= p.startElapsed ? n : p,
    };
    if (activeTr == null || durationMicros <= 0) {
      return baseStyle.copyWith(color: targetColor);
    }
    final rawT =
        ((elapsed - activeTr.startElapsed).inMicroseconds / durationMicros)
            .clamp(0.0, 1.0);
    final t = Curves.easeOutCubic.transform(rawT);
    final prevFrom = prevTr?.from ?? prev.state;
    final nextFrom = nextTr?.from ?? next.state;
    final fromHidden = prevFrom.isHidden || nextFrom.isHidden;
    final fromColor = fromHidden
        ? targetColor?.withValues(alpha: 0)
        : _punctuationColorFor(
            verdict: _pairVerdict(
              prevFrom,
              nextFrom,
              isDirectConnector: isDirectConnector,
            ),
            isHidden: false,
            correctStyle: correctStyle,
            unclearStyle: unclearStyle,
            skippedStyle: skippedStyle,
            pendingStyle: pendingStyle,
            hiddenStyle: hiddenStyle,
          );
    return baseStyle.copyWith(color: Color.lerp(fromColor, targetColor, t));
  }

  static void _addPunctSpan(
    List<InlineSpan> spans,
    String text, {
    required bool hide,
    required TextStyle style,
    GestureRecognizer? recognizer,
  }) {
    final rendered = hide ? text.replaceAll(_maskHiddenChars, '') : text;
    if (rendered.isEmpty) return;
    spans.add(TextSpan(text: rendered, style: style, recognizer: recognizer));
  }

  static void _emitSameLineGap({
    required List<InlineSpan> spans,
    required String segment,
    required int prevIndex,
    required int nextIndex,
    required List<_ResolvedToken> resolved,
    required Duration elapsed,
    required int durationMicros,
    required TextStyle baseStyle,
    required TextStyle correctStyle,
    required TextStyle unclearStyle,
    required TextStyle skippedStyle,
    required TextStyle pendingStyle,
    required TextStyle hiddenStyle,
    GestureRecognizer? recognizer,
  }) {
    final prev = resolved[prevIndex];
    final next = resolved[nextIndex];
    var remaining = segment;

    final spacedTrailing = _spacedTrailingPunctuation.firstMatch(remaining);
    if (spacedTrailing != null) {
      _addPunctSpan(
        spans,
        spacedTrailing.group(0)!,
        hide: prev.state.isHidden,
        style: prev.punctStyle,
        recognizer: recognizer,
      );
      remaining = remaining.substring(spacedTrailing.end);
    }

    String? openingText;
    final leading = _leadingPunctuation.firstMatch(remaining);
    if (leading != null) {
      openingText = leading.group(0);
      remaining = remaining.substring(0, leading.start);
    }

    if (remaining.isNotEmpty) {
      if (_whitespaceOnly.hasMatch(remaining)) {
        spans.add(
          TextSpan(
            text: remaining,
            style: pendingStyle,
            recognizer: recognizer,
          ),
        );
      } else {
        final isDirectConnector =
            !remaining.startsWith(' ') &&
            !remaining.startsWith('\t') &&
            !remaining.endsWith(' ') &&
            !remaining.endsWith('\t');
        _addPunctSpan(
          spans,
          remaining,
          hide: prev.state.isHidden || next.state.isHidden,
          style: _pairPunctStyle(
            prevIndex: prevIndex,
            nextIndex: nextIndex,
            isDirectConnector: isDirectConnector,
            resolved: resolved,
            elapsed: elapsed,
            durationMicros: durationMicros,
            baseStyle: baseStyle,
            correctStyle: correctStyle,
            unclearStyle: unclearStyle,
            skippedStyle: skippedStyle,
            pendingStyle: pendingStyle,
            hiddenStyle: hiddenStyle,
          ),
          recognizer: recognizer,
        );
      }
    }

    if (openingText != null) {
      _addPunctSpan(
        spans,
        openingText,
        hide: next.state.isHidden,
        style: next.punctStyle,
        recognizer: recognizer,
      );
    }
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

    final changed = <int>[
      for (final entry in nextStates.entries)
        if (_previousStates[entry.key] != null &&
            _previousStates[entry.key] != entry.value)
          entry.key,
    ];
    if (changed.isEmpty) {
      _previousStates = nextStates;
      return;
    }

    final baseStart = _ticker.isActive ? _elapsed : Duration.zero;
    final durationMicros = widget.transitionDuration.inMicroseconds;
    const perStepMicros = 28000;
    final threeQuarters = durationMicros * 3 ~/ 4;
    final maxSpreadMicros = threeQuarters < 220000 ? threeQuarters : 220000;
    final rawSpread = (changed.length - 1) * perStepMicros;
    final totalSpread = rawSpread > maxSpreadMicros
        ? maxSpreadMicros
        : rawSpread;

    for (var k = 0; k < changed.length; k++) {
      final tokenIndex = changed[k];
      final prev = _previousStates[tokenIndex]!;
      final staggerMicros = changed.length == 1
          ? 0
          : (totalSpread * k) ~/ (changed.length - 1);
      final tokenStart = baseStart + Duration(microseconds: staggerMicros);
      final existing = _transitions[tokenIndex];
      if (existing != null) {
        final existingRawT =
            ((baseStart - existing.startElapsed).inMicroseconds /
                    durationMicros)
                .clamp(0.0, 1.0);
        _transitions[tokenIndex] = (
          from: existing.midTarget ?? existing.from,
          midTarget: prev,
          midRawT: existingRawT,
          startElapsed: tokenStart,
        );
      } else {
        _transitions[tokenIndex] = (
          from: prev,
          midTarget: null,
          midRawT: 0,
          startElapsed: tokenStart,
        );
      }
    }
    _previousStates = nextStates;
    if (!_ticker.isActive) {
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
    for (final recognizer in _lineRecognizers.values) {
      recognizer.dispose();
    }
    _lineRecognizers.clear();
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final semantics = MnemeSemanticColors.of(context);
    final baseStyle = MnemeTypography.poemStyle(context);
    final correctStyle = baseStyle.copyWith(color: semantics.success);
    final unclearStyle = baseStyle.copyWith(
      color: semantics.warning,
      backgroundColor: semantics.warningContainer.withValues(alpha: 0.36),
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.dotted,
      decorationColor: semantics.warning.withValues(alpha: 0.85),
      decorationThickness: 1.35,
    );
    final pendingStyle = baseStyle.copyWith(
      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.78),
    );
    final hiddenStyle = pendingStyle.copyWith(
      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.26),
      letterSpacing: 0.6,
    );
    final substitutedStyle = baseStyle.copyWith(
      color: colorScheme.error,
      backgroundColor: colorScheme.errorContainer.withValues(alpha: 0.42),
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.wavy,
      decorationColor: colorScheme.error.withValues(alpha: 0.85),
      decorationThickness: 1.35,
    );
    final skippedStyle = baseStyle.copyWith(
      color: colorScheme.error,
      backgroundColor: colorScheme.errorContainer.withValues(alpha: 0.22),
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.dashed,
      decorationColor: colorScheme.error.withValues(alpha: 0.78),
      decorationThickness: 1.35,
    );
    final heardStyle = theme.textTheme.labelMedium!.copyWith(
      color: colorScheme.error,
      decoration: TextDecoration.lineThrough,
      decorationColor: colorScheme.error.withValues(alpha: 0.72),
      fontWeight: FontWeight.w500,
      height: 1.15,
    );
    final unclearHeardStyle = theme.textTheme.labelMedium!.copyWith(
      color: semantics.warning,
      fontWeight: FontWeight.w500,
      height: 1.15,
    );

    final original = widget.normalizedText.original;
    final tokens = widget.normalizedText.tokens;
    final info = _analyzeFeedback(widget);
    final feedbackByToken = info.feedbackByToken;
    final firstRecited = info.firstRecited;
    final lastRecited = info.lastRecited;
    final spokenFrontier = info.spokenFrontier;
    final durationMicros = widget.transitionDuration.inMicroseconds;
    final tappableLines = <int>{};

    final resolved = <_ResolvedToken>[
      for (var i = 0; i < tokens.length; i++)
        () {
          final word = feedbackByToken[i];
          final verdict = word?.verdict ?? WordVerdict.pending;
          final heard = word?.heard;
          final isMaskable = _isTokenMaskable(
            hidePending: widget.hidePending,
            verdict: verdict,
            index: i,
            spokenFrontier: spokenFrontier,
            firstRecited: firstRecited,
          );
          final lineIndex = tokens[i].lineIndex;
          if (isMaskable && widget.onTogglePeekLine != null) {
            tappableLines.add(lineIndex);
          }
          final isHidden =
              isMaskable && !widget.peekedLines.contains(lineIndex);
          final state = (
            verdict: verdict,
            isHidden: isHidden,
            hasHeard: heard != null,
          );
          final targetStyle = _styleForState(
            state: state,
            correctStyle: correctStyle,
            unclearStyle: unclearStyle,
            substitutedStyle: substitutedStyle,
            skippedStyle: skippedStyle,
            pendingStyle: pendingStyle,
            hiddenStyle: hiddenStyle,
          );
          final transition = _transitions[i];
          var wordStyle = targetStyle;
          var punctColor = _punctuationColorFor(
            verdict: verdict,
            isHidden: isHidden,
            correctStyle: correctStyle,
            unclearStyle: unclearStyle,
            skippedStyle: skippedStyle,
            pendingStyle: pendingStyle,
            hiddenStyle: hiddenStyle,
          );
          var heardOpacity = 1.0;
          if (transition != null && durationMicros > 0) {
            final rawT =
                ((_elapsed - transition.startElapsed).inMicroseconds /
                        durationMicros)
                    .clamp(0.0, 1.0);
            final fromBase = _snapshotForState(
              state: transition.from,
              correctStyle: correctStyle,
              unclearStyle: unclearStyle,
              substitutedStyle: substitutedStyle,
              skippedStyle: skippedStyle,
              pendingStyle: pendingStyle,
              hiddenStyle: hiddenStyle,
            );
            final targetSnap = (
              color: targetStyle.color,
              punctColor: punctColor,
              backgroundColor: targetStyle.backgroundColor,
              decorationColor: targetStyle.decorationColor,
            );
            final midTarget = transition.midTarget;
            final _BlendedVisual blended;
            if (midTarget != null) {
              final midVisual = _blendVisuals(
                from: fromBase,
                fromHidden: transition.from.isHidden,
                target: _snapshotForState(
                  state: midTarget,
                  correctStyle: correctStyle,
                  unclearStyle: unclearStyle,
                  substitutedStyle: substitutedStyle,
                  skippedStyle: skippedStyle,
                  pendingStyle: pendingStyle,
                  hiddenStyle: hiddenStyle,
                ),
                targetState: midTarget,
                rawT: transition.midRawT,
                bloomColor: semantics.successContainer,
              );
              blended = _blendVisuals(
                from: midVisual,
                fromHidden: midTarget.isHidden,
                target: targetSnap,
                targetState: state,
                rawT: rawT,
                bloomColor: semantics.successContainer,
              );
            } else {
              blended = _blendVisuals(
                from: fromBase,
                fromHidden: transition.from.isHidden,
                target: targetSnap,
                targetState: state,
                rawT: rawT,
                bloomColor: semantics.successContainer,
              );
            }
            wordStyle = targetStyle.copyWith(
              color: blended.color,
              backgroundColor: blended.backgroundColor,
              decorationColor: blended.decorationColor,
            );
            punctColor = blended.punctColor;
            heardOpacity = Curves.easeOutCubic.transform(rawT);
          }
          return (
            state: state,
            wordStyle: wordStyle,
            punctStyle: baseStyle.copyWith(color: punctColor),
            heard: heard,
            heardOpacity: heardOpacity,
            transition: transition,
          );
        }(),
    ];

    _lineRecognizers.removeWhere((lineIndex, recognizer) {
      if (tappableLines.contains(lineIndex)) return false;
      recognizer.dispose();
      return true;
    });
    TapGestureRecognizer? recognizerForLine(int lineIndex) {
      if (!tappableLines.contains(lineIndex)) return null;
      return _lineRecognizers.putIfAbsent(
        lineIndex,
        () =>
            TapGestureRecognizer()
              ..onTap = () => widget.onTogglePeekLine?.call(lineIndex),
      );
    }

    final spans = <InlineSpan>[];
    var cursor = 0;

    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      final current = resolved[i];
      final lineRecognizer = recognizerForLine(token.lineIndex);
      if (token.start > cursor) {
        final rawGap = original.substring(cursor, token.start);
        if (i == 0) {
          _addPunctSpan(
            spans,
            rawGap,
            hide: current.state.isHidden,
            style: current.punctStyle,
            recognizer: lineRecognizer,
          );
        } else {
          final firstNl = rawGap.indexOf('\n');
          if (firstNl < 0) {
            _emitSameLineGap(
              spans: spans,
              segment: rawGap,
              prevIndex: i - 1,
              nextIndex: i,
              resolved: resolved,
              elapsed: _elapsed,
              durationMicros: durationMicros,
              baseStyle: baseStyle,
              correctStyle: correctStyle,
              unclearStyle: unclearStyle,
              skippedStyle: skippedStyle,
              pendingStyle: pendingStyle,
              hiddenStyle: hiddenStyle,
              recognizer: lineRecognizer,
            );
          } else {
            final lastNl = rawGap.lastIndexOf('\n');
            final beforeFirstNl = rawGap.substring(0, firstNl);
            if (beforeFirstNl.isNotEmpty) {
              _addPunctSpan(
                spans,
                beforeFirstNl,
                hide: resolved[i - 1].state.isHidden,
                style: resolved[i - 1].punctStyle,
                recognizer: recognizerForLine(tokens[i - 1].lineIndex),
              );
            }
            final betweenNl = rawGap.substring(firstNl, lastNl + 1);
            if (_whitespaceOnly.hasMatch(betweenNl)) {
              spans.add(TextSpan(text: betweenNl, style: pendingStyle));
            } else {
              _addPunctSpan(
                spans,
                betweenNl,
                hide: resolved[i - 1].state.isHidden || current.state.isHidden,
                style: _pairPunctStyle(
                  prevIndex: i - 1,
                  nextIndex: i,
                  isDirectConnector: false,
                  resolved: resolved,
                  elapsed: _elapsed,
                  durationMicros: durationMicros,
                  baseStyle: baseStyle,
                  correctStyle: correctStyle,
                  unclearStyle: unclearStyle,
                  skippedStyle: skippedStyle,
                  pendingStyle: pendingStyle,
                  hiddenStyle: hiddenStyle,
                ),
              );
            }
            final afterLastNl = rawGap.substring(lastNl + 1);
            if (afterLastNl.isNotEmpty) {
              _addPunctSpan(
                spans,
                afterLastNl,
                hide: current.state.isHidden,
                style: current.punctStyle,
                recognizer: lineRecognizer,
              );
            }
          }
        }
      }

      final verdict = current.state.verdict;
      final heard = current.heard;
      final isHidden = current.state.isHidden;
      final surface = original.substring(token.start, token.end);
      var tokenStyle = current.wordStyle;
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
        WordVerdict.unclear when heard != null => l10n.wordUnclear(
          surface,
          heard,
        ),
        WordVerdict.wrong when heard != null => l10n.wordSubstituted(
          surface,
          heard,
        ),
        WordVerdict.wrong => l10n.wordSkipped(surface),
        WordVerdict.correct ||
        WordVerdict.unclear ||
        WordVerdict.pending => null,
      };
      spans.add(
        TextSpan(
          text: isHidden ? '____' : surface,
          style: tokenStyle,
          semanticsLabel: semanticsLabel,
          recognizer: lineRecognizer,
        ),
      );
      cursor = token.end;

      if (!isHidden) {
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
              style: current.punctStyle,
              recognizer: lineRecognizer,
            ),
          );
          cursor += trailing.end;
        }
        if ((verdict == WordVerdict.wrong || verdict == WordVerdict.unclear) &&
            heard != null) {
          final isUnclear = verdict == WordVerdict.unclear;
          spans.add(
            _heardSpan(
              tokenIndex: i,
              heard: heard,
              backgroundColor: isUnclear
                  ? semantics.warningContainer.withValues(alpha: 0.6)
                  : colorScheme.errorContainer.withValues(alpha: 0.6),
              borderColor: isUnclear
                  ? semantics.warning.withValues(alpha: 0.32)
                  : colorScheme.error.withValues(alpha: 0.28),
              style: isUnclear ? unclearHeardStyle : heardStyle,
              opacity: current.heardOpacity,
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
      if (tokens.isEmpty) {
        spans.add(TextSpan(text: rawTail, style: pendingStyle));
      } else {
        _addPunctSpan(
          spans,
          rawTail,
          hide: resolved.last.state.isHidden,
          style: resolved.last.punctStyle,
          recognizer: recognizerForLine(tokens.last.lineIndex),
        );
      }
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      key: const ValueKey('recitation-poem-body'),
    );
  }

  InlineSpan _heardSpan({
    required int tokenIndex,
    required String heard,
    required Color backgroundColor,
    required Color borderColor,
    required TextStyle style,
    double opacity = 1,
  }) {
    Widget badge = DecoratedBox(
      key: ValueKey('heard-$tokenIndex'),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: borderColor),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
        child: Text(heard, style: style),
      ),
    );
    if (opacity < 1) {
      badge = Transform.translate(
        offset: Offset(0, 2.5 * (1 - opacity)),
        child: Transform.scale(
          scale: 0.94 + 0.06 * opacity,
          child: badge,
        ),
      );
    }
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(left: 5),
          child: Opacity(
            opacity: opacity,
            child: badge,
          ),
        ),
      ),
    );
  }
}
