import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/l10n/l10n.dart';

/// Visual state shared by voice recording buttons across search and recitation
/// screens.
enum VoiceButtonVisualState {
  /// Ready to start recording.
  idle,

  /// Actively capturing audio.
  listening,

  /// Downloading, preparing the model, or finalizing a transcript.
  busy,
}

/// Returns `true` when [languages] require a manual model switcher in the
/// recording UI.
///
/// On native platforms, multilingual speech models (such as GigaAM-v4 for `ru`
/// and `en`, or Nemotron-3.5) handle multiple languages within a single model,
/// so the switcher is hidden unless the resolved model IDs differ. On web,
/// `sherpa-onnx` loads separate per-language models so the switcher remains
/// visible whenever more than one language is active.
bool languagesRequireModelSwitcher(
  List<String> languages, {
  required String? Function(String language) resolveModelId,
  bool isWeb = kIsWeb,
}) {
  if (languages.length <= 1) return false;
  if (isWeb) return true;
  final models = <String>{
    for (final language in languages) resolveModelId(language) ?? language,
  };
  return models.length > 1;
}

/// Animated multi-bar microphone level indicator shared across voice search
/// and recitation surfaces.
class VoiceWaveform extends StatelessWidget {
  const VoiceWaveform({
    required this.audioLevel,
    this.barCount = 9,
    this.height = 32,
    this.barWidth = 4,
    this.barSpacing = 2.5,
    super.key,
  }) : assert(barCount > 0, 'barCount must be positive');

  final ValueListenable<double> audioLevel;
  final int barCount;
  final double height;
  final double barWidth;
  final double barSpacing;

  static const _nineBarWeights = <double>[
    0.35,
    0.6,
    0.85,
    1,
    0.75,
    0.95,
    0.65,
    0.45,
    0.8,
  ];

  static const _fiveBarWeights = <double>[
    0.5,
    0.85,
    1,
    0.75,
    0.45,
  ];

  List<double> _weights() {
    if (barCount == 9) return _nineBarWeights;
    if (barCount == 5) return _fiveBarWeights;
    return List<double>.generate(
      barCount,
      (index) => _nineBarWeights[index % _nineBarWeights.length],
      growable: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final weights = _weights();
    final minBarHeight = (height * 0.18).clamp(3.0, 6.0);
    final dynamicHeight = (height - minBarHeight - 2).clamp(4.0, height);

    return ValueListenableBuilder<double>(
      valueListenable: audioLevel,
      builder: (context, level, _) {
        final normalized = level.clamp(0.0, 1.0);
        return Semantics(
          role: SemanticsRole.progressBar,
          minValue: '0',
          maxValue: '100',
          value: '${(normalized * 100).round()}',
          child: SizedBox(
            height: height,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final weight in weights)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: barSpacing),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 90),
                      width: barWidth,
                      height:
                          minBarHeight + (dynamicHeight * normalized * weight),
                      decoration: BoxDecoration(
                        color: normalized >= 0.06
                            ? scheme.primary
                            : scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(barWidth / 2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Circular accent microphone / stop / busy button used inside [VoiceSearchBar].
class VoiceRecordButton extends StatelessWidget {
  const VoiceRecordButton({
    required this.state,
    required this.onPressed,
    this.tooltip,
    super.key,
  });

  final VoiceButtonVisualState state;
  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;

    final (
      backgroundColor,
      foregroundColor,
      icon,
      effectiveTooltip,
    ) = switch (state) {
      VoiceButtonVisualState.idle => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        const Icon(Icons.mic, size: 20),
        tooltip ?? l10n.voiceSearchTooltip,
      ),
      VoiceButtonVisualState.listening => (
        scheme.primary,
        scheme.onPrimary,
        const Icon(Icons.stop, size: 20),
        tooltip ?? l10n.stop,
      ),
      VoiceButtonVisualState.busy => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: scheme.onPrimaryContainer,
          ),
        ),
        tooltip ?? l10n.stop,
      ),
    };

    return IconButton(
      tooltip: effectiveTooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        backgroundColor: backgroundColor,
        disabledBackgroundColor: backgroundColor,
        foregroundColor: foregroundColor,
        disabledForegroundColor: foregroundColor,
        fixedSize: const Size(40, 40),
        minimumSize: const Size(40, 40),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const CircleBorder(),
      ),
      icon: icon,
    );
  }
}

/// Shared multi-line search and voice-recitation input pill.
///
/// Grows cleanly from 1 to 3 lines while keeping Enter mapped to search
/// submission. During active listening, replaces the leading search icon with
/// a compact [VoiceWaveform], switches the hint to `Listening…` /
/// `Transcribing…`, surfaces a single cancel `X` button beside the accent
/// [VoiceRecordButton], and optionally displays a thin silence countdown bar
/// along the bottom edge.
class VoiceSearchBar extends StatefulWidget {
  const VoiceSearchBar({
    required this.controller,
    this.focusNode,
    this.hintText,
    this.onChanged,
    this.onSubmitted,
    this.trailing = const <Widget>[],
    this.voiceState = VoiceButtonVisualState.idle,
    this.isFinalizing = false,
    this.audioLevel,
    this.silenceProgress,
    this.onVoicePressed,
    this.onVoiceCancel,
    this.showVoiceButton = true,
    this.voiceButtonKey,
    this.voiceCancelKey = const ValueKey('voice-search-cancel'),
    this.waveformKey = const ValueKey('voice-search-waveform'),
    this.silenceProgressKey = const ValueKey('voice-search-silence-progress'),
    super.key,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String? hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final List<Widget> trailing;
  final VoiceButtonVisualState voiceState;
  final bool isFinalizing;
  final ValueListenable<double>? audioLevel;
  final ValueListenable<double?>? silenceProgress;
  final VoidCallback? onVoicePressed;
  final VoidCallback? onVoiceCancel;
  final bool showVoiceButton;
  final Key? voiceButtonKey;
  final Key voiceCancelKey;
  final Key waveformKey;
  final Key silenceProgressKey;

  @override
  State<VoiceSearchBar> createState() => _VoiceSearchBarState();
}

class _VoiceSearchBarState extends State<VoiceSearchBar> {
  FocusNode? _ownedFocusNode;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void didUpdateWidget(covariant VoiceSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode && widget.focusNode != null) {
      _ownedFocusNode?.dispose();
      _ownedFocusNode = null;
    }
  }

  @override
  void dispose() {
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isListening = widget.voiceState == VoiceButtonVisualState.listening;
    final silence = widget.silenceProgress;
    final effectiveHint = widget.isFinalizing
        ? l10n.transcribing
        : isListening
        ? l10n.listening
        : (widget.hintText ?? l10n.searchOrReciteHint);

    return _VoiceBarShell(
      leadingIcon: Icons.search,
      voiceState: widget.voiceState,
      audioLevel: widget.audioLevel,
      waveformKey: widget.waveformKey,
      trailing: widget.trailing,
      onVoiceCancel: widget.onVoiceCancel,
      voiceCancelKey: widget.voiceCancelKey,
      showVoiceButton: widget.showVoiceButton,
      voiceButtonKey: widget.voiceButtonKey,
      onVoicePressed: widget.onVoicePressed,
      onTap: _effectiveFocusNode.requestFocus,
      bottomBar: isListening && silence != null
          ? ValueListenableBuilder<double?>(
              valueListenable: silence,
              builder: (context, silenceValue, _) {
                if (silenceValue == null) return const SizedBox.shrink();
                return LinearProgressIndicator(
                  key: widget.silenceProgressKey,
                  value: silenceValue,
                  minHeight: 2.5,
                );
              },
            )
          : null,
      content: TextField(
        controller: widget.controller,
        focusNode: _effectiveFocusNode,
        minLines: 1,
        maxLines: 3,
        keyboardType: TextInputType.text,
        textInputAction: TextInputAction.search,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
        style: theme.textTheme.bodyLarge,
        decoration: InputDecoration(
          isCollapsed: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          disabledBorder: InputBorder.none,
          errorBorder: InputBorder.none,
          focusedErrorBorder: InputBorder.none,
          hintText: effectiveHint,
          hintStyle: theme.textTheme.bodyLarge?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Non-editable voice recording control pill sharing the exact visual chrome
/// of [VoiceSearchBar], used on standalone `RecitationPage`.
class VoiceControlBar extends StatelessWidget {
  const VoiceControlBar({
    required this.label,
    required this.voiceState,
    required this.audioLevel,
    this.onVoicePressed,
    this.onVoiceCancel,
    this.voiceButtonTooltip,
    this.trailing = const <Widget>[],
    this.bottomProgress,
    this.voiceButtonKey,
    this.voiceCancelKey = const ValueKey('voice-search-cancel'),
    this.waveformKey = const ValueKey('voice-search-waveform'),
    super.key,
  });

  final String label;
  final VoiceButtonVisualState voiceState;
  final ValueListenable<double> audioLevel;
  final VoidCallback? onVoicePressed;
  final VoidCallback? onVoiceCancel;
  final String? voiceButtonTooltip;
  final List<Widget> trailing;
  final Widget? bottomProgress;
  final Key? voiceButtonKey;
  final Key voiceCancelKey;
  final Key waveformKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return _VoiceBarShell(
      leadingIcon: Icons.graphic_eq,
      voiceState: voiceState,
      audioLevel: audioLevel,
      waveformKey: waveformKey,
      trailing: trailing,
      onVoiceCancel: onVoiceCancel,
      voiceCancelKey: voiceCancelKey,
      showVoiceButton: true,
      voiceButtonKey: voiceButtonKey,
      voiceButtonTooltip: voiceButtonTooltip,
      onVoicePressed: onVoicePressed,
      bottomBar: bottomProgress,
      content: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyLarge?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _VoiceBarShell extends StatelessWidget {
  const _VoiceBarShell({
    required this.leadingIcon,
    required this.content,
    required this.voiceState,
    required this.audioLevel,
    required this.waveformKey,
    required this.trailing,
    required this.onVoiceCancel,
    required this.voiceCancelKey,
    required this.showVoiceButton,
    required this.voiceButtonKey,
    required this.onVoicePressed,
    this.voiceButtonTooltip,
    this.onTap,
    this.bottomBar,
  });

  static final ButtonStyle _compactActionStyle = IconButton.styleFrom(
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: const Size(36, 40),
    padding: EdgeInsets.zero,
    shape: const CircleBorder(),
  );

  final IconData leadingIcon;
  final Widget content;
  final VoiceButtonVisualState voiceState;
  final ValueListenable<double>? audioLevel;
  final Key waveformKey;
  final List<Widget> trailing;
  final VoidCallback? onVoiceCancel;
  final Key voiceCancelKey;
  final bool showVoiceButton;
  final Key? voiceButtonKey;
  final String? voiceButtonTooltip;
  final VoidCallback? onVoicePressed;
  final VoidCallback? onTap;
  final Widget? bottomBar;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final isListening = voiceState == VoiceButtonVisualState.listening;

    final inner = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 4, 8, 4),
            child: Row(
              children: [
                SizedBox(
                  width: 34,
                  height: 28,
                  child: Center(
                    child: isListening && audioLevel != null
                        ? VoiceWaveform(
                            key: waveformKey,
                            audioLevel: audioLevel!,
                            barCount: 5,
                            height: 22,
                            barWidth: 2.5,
                            barSpacing: 1.5,
                          )
                        : Icon(leadingIcon, color: scheme.onSurfaceVariant),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(child: content),
                const SizedBox(width: 4),
                ...trailing,
                if (isListening && onVoiceCancel != null)
                  IconButton(
                    key: voiceCancelKey,
                    style: _compactActionStyle,
                    tooltip: l10n.voiceSearchCancel,
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: onVoiceCancel,
                  ),
                if (showVoiceButton)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 2),
                    child: VoiceRecordButton(
                      key: voiceButtonKey,
                      state: voiceState,
                      tooltip: voiceButtonTooltip,
                      onPressed: onVoicePressed,
                    ),
                  ),
              ],
            ),
          ),
          if (bottomBar != null)
            Positioned(left: 0, right: 0, bottom: 0, child: bottomBar!),
        ],
      ),
    );

    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(28),
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? inner
          : GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: onTap,
              child: inner,
            ),
    );
  }
}
