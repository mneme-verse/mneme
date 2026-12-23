import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/recording_player.dart';

/// Formats a recording duration as `m:ss` (or `h:mm:ss` for one hour or more).
String formatRecordingDuration(Duration duration) {
  final safe = duration.isNegative ? Duration.zero : duration;
  final totalSeconds = safe.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final mm = minutes.toString().padLeft(2, '0');
    return '$hours:$mm:$ss';
  }
  return '$minutes:$ss';
}

/// Compact playback bar for listening to a recorded recitation take.
class RecitationPlaybackBar extends StatefulWidget {
  /// Creates a playback bar bound to [player].
  const RecitationPlaybackBar({
    required this.player,
    super.key,
  });

  /// Player supplying state and handling transport commands.
  final RecordingPlayer player;

  @override
  State<RecitationPlaybackBar> createState() => _RecitationPlaybackBarState();
}

class _RecitationPlaybackBarState extends State<RecitationPlaybackBar> {
  double? _dragPositionMs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return ValueListenableBuilder<RecordingPlaybackState>(
      valueListenable: widget.player.state,
      builder: (context, state, _) {
        if (!state.hasRecording) return const SizedBox.shrink();

        final durationMs = state.duration.inMilliseconds;
        final maxMs = durationMs > 0 ? durationMs.toDouble() : 1.0;
        final rawMs =
            _dragPositionMs ?? state.position.inMilliseconds.toDouble();
        final displayMs = durationMs > 0 ? rawMs.clamp(0.0, maxMs) : 0.0;
        final displayPosition = Duration(milliseconds: displayMs.round());

        return DecoratedBox(
          key: const ValueKey('recitation-playback-bar'),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton.filledTonal(
                      key: const ValueKey('recitation-playback-toggle'),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      tooltip: state.isPlaying
                          ? l10n.pauseRecording
                          : l10n.playRecording,
                      icon: Icon(
                        state.isPlaying ? Icons.pause : Icons.play_arrow,
                      ),
                      onPressed: state.isPlaying
                          ? () => unawaited(widget.player.pause())
                          : () => unawaited(widget.player.play()),
                    ),
                    Expanded(
                      child: Semantics(
                        label: l10n.recordingPosition,
                        child: Slider(
                          key: const ValueKey('recitation-playback-slider'),
                          max: maxMs,
                          value: displayMs,
                          onChanged: durationMs > 0
                              ? (value) {
                                  setState(() => _dragPositionMs = value);
                                }
                              : null,
                          onChangeEnd: durationMs > 0
                              ? (value) {
                                  setState(() => _dragPositionMs = null);
                                  unawaited(
                                    widget.player.seek(
                                      Duration(milliseconds: value.round()),
                                    ),
                                  );
                                }
                              : null,
                        ),
                      ),
                    ),
                    Text(
                      '${formatRecordingDuration(displayPosition)} / '
                      '${formatRecordingDuration(state.duration)}',
                      key: const ValueKey('recitation-playback-time'),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                if (state.error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                    child: Text(
                      state.error!,
                      key: const ValueKey('recitation-playback-error'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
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
