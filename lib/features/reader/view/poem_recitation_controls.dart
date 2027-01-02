import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/features/recitation/recitation_session.dart';
import 'package:mneme/features/recitation/view/recitation_playback_bar.dart';
import 'package:mneme/features/search/voice/voice_recording_widgets.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/audio/recording_player.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/resources/app_settings_launcher.dart';

/// Bottom contextual dock, recording playback bar, and standalone
/// [VoiceControlBar] used when the unified poem screen runs in standalone
/// recitation mode without an external [VoiceSearchBar].
class RecitationStandaloneControls extends StatelessWidget {
  const RecitationStandaloneControls({
    required this.isListening,
    required this.isFinalizing,
    required this.prepareProgress,
    required this.audioLevel,
    required this.player,
    required this.canAdvancePoem,
    required this.error,
    required this.permissionDenied,
    required this.downloadFailed,
    required this.activeLanguage,
    required this.availableLanguages,
    required this.onLanguageChanged,
    required this.onStart,
    required this.onStop,
    required this.onCancel,
    required this.onNextPoem,
    required this.onCancelDownload,
    required this.showControlBar,
    this.platform,
    super.key,
  });

  final bool isListening;
  final bool isFinalizing;
  final TranscribePrepareProgress? prepareProgress;
  final ValueListenable<double> audioLevel;
  final RecordingPlayer player;
  final bool canAdvancePoem;
  final String? error;
  final bool permissionDenied;
  final bool downloadFailed;
  final TargetPlatform? platform;
  final String? activeLanguage;
  final List<String> availableLanguages;
  final ValueChanged<String> onLanguageChanged;
  final Future<void> Function() onStart;
  final Future<void> Function() onStop;
  final Future<void> Function() onCancel;
  final VoidCallback onNextPoem;
  final VoidCallback onCancelDownload;
  final bool showControlBar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final progress = prepareProgress;
    final isDownloading =
        progress != null &&
        progress.stage == TranscribePrepareStage.downloading;
    final prepareLabel = progress == null
        ? null
        : formatPrepareLabel(l10n, progress);
    final isBusy = progress != null || isFinalizing;
    final voiceState = isBusy
        ? VoiceButtonVisualState.busy
        : isListening
        ? VoiceButtonVisualState.listening
        : VoiceButtonVisualState.idle;
    final barLabel =
        prepareLabel ??
        (isFinalizing
            ? l10n.transcribing
            : (isListening ? l10n.listening : l10n.recite));
    final hasContextualDock =
        isDownloading || error != null || availableLanguages.isNotEmpty;

    Widget wrapMaxWidth(Widget child) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: child,
      ),
    );

    final contextualDock = hasContextualDock
        ? Material(
            color: scheme.surfaceContainerHigh,
            elevation: 6,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            clipBehavior: Clip.antiAlias,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: scheme.outlineVariant)),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (isDownloading)
                      DownloadProgressBar(
                        key: const ValueKey('recitation-prepare-progress'),
                        label: l10n.downloadingSpeechModel,
                        receivedBytes: progress.receivedBytes,
                        totalBytes: progress.totalBytes,
                        compact: true,
                        onCancel: onCancelDownload,
                        cancelKey: const ValueKey('recitation-download-cancel'),
                      )
                    else if (error != null)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            error!,
                            style: TextStyle(color: scheme.error),
                          ),
                          if (downloadFailed && !permissionDenied) ...[
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              key: const ValueKey('recitation-retry-download'),
                              onPressed: onStart,
                              icon: const Icon(Icons.refresh, size: 18),
                              label: Text(l10n.retry),
                            ),
                          ],
                          if (permissionDenied &&
                              canOpenAppSettings(platform: platform)) ...[
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              key: const ValueKey(
                                'recitation-open-app-settings',
                              ),
                              onPressed: () => unawaited(
                                openSystemAppSettings(platform: platform),
                              ),
                              icon: const Icon(
                                Icons.settings_outlined,
                                size: 18,
                              ),
                              label: Text(l10n.openAppSettings),
                            ),
                          ],
                        ],
                      ),
                    if (availableLanguages.isNotEmpty) ...[
                      if (isDownloading || error != null)
                        const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final lang in availableLanguages)
                            ChoiceChip(
                              key: ValueKey('recitation-lang-$lang'),
                              label: Text(lang.toUpperCase()),
                              selected: lang == activeLanguage,
                              onSelected: (_) => onLanguageChanged(lang),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          )
        : null;

    final playback = (!isListening && !isFinalizing && progress == null)
        ? ValueListenableBuilder<RecordingPlaybackState>(
            valueListenable: player.state,
            builder: (context, playbackState, _) {
              if (!playbackState.hasRecording) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  8,
                  16,
                  showControlBar ? 0 : 12,
                ),
                child: wrapMaxWidth(RecitationPlaybackBar(player: player)),
              );
            },
          )
        : null;

    final controlBar = showControlBar && !isDownloading
        ? Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: wrapMaxWidth(
              VoiceControlBar(
                label: barLabel,
                voiceState: voiceState,
                audioLevel: audioLevel,
                waveformKey: const ValueKey('recitation-audio-level'),
                voiceCancelKey: const ValueKey('recitation-cancel'),
                voiceButtonKey: const ValueKey('recitation-voice-button'),
                voiceButtonTooltip:
                    prepareLabel ??
                    (isFinalizing
                        ? l10n.transcribing
                        : (isListening ? l10n.stop : l10n.recite)),
                onVoicePressed: isBusy
                    ? null
                    : (isListening
                          ? () => unawaited(onStop())
                          : () => unawaited(onStart())),
                onVoiceCancel: isListening && !isBusy
                    ? () => unawaited(onCancel())
                    : null,
                trailing: [
                  if (canAdvancePoem && isListening && !isBusy)
                    IconButton(
                      key: const ValueKey('recitation-next-poem'),
                      tooltip: l10n.nextPoem,
                      icon: const Icon(Icons.skip_next),
                      onPressed: onNextPoem,
                    ),
                ],
                bottomProgress: progress != null && !isDownloading
                    ? LinearProgressIndicator(
                        key: const ValueKey('recitation-prepare-progress'),
                        value: progress.fraction,
                        minHeight: 2.5,
                      )
                    : null,
              ),
            ),
          )
        : null;

    if (contextualDock == null && playback == null && controlBar == null) {
      return const SizedBox.shrink();
    }

    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?contextualDock,
          ?playback,
          ?controlBar,
        ],
      ),
    );
  }
}
