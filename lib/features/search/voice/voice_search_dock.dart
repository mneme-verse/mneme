import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/resources/app_settings_launcher.dart';

/// Non-modal Gemini-style bottom dock displayed while voice search is active.
///
/// The search results above remain scrollable and clickable; tapping a poem or
/// author stops recording and navigates immediately.
class VoiceSearchDock extends StatelessWidget {
  const VoiceSearchDock({
    required this.controller,
    required this.onStop,
    required this.onCancel,
    required this.onRetry,
    required this.onLanguageSelected,
    this.platform,
    this.footerBuilder,
    super.key,
  });

  final VoiceSearchController controller;
  final VoidCallback onStop;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final ValueChanged<String> onLanguageSelected;
  final TargetPlatform? platform;

  /// Optional builder for a contextual hint shown at the bottom of the open
  /// dock (for example, a missing search index warning for the active
  /// [VoiceSearchController.activeLanguage]). The footer owns its spacing.
  final Widget Function(BuildContext context, String language)? footerBuilder;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final l10n = context.l10n;
        final phase = controller.phase;
        final progress = controller.prepareProgress;
        final statusLabel = switch (phase) {
          VoiceSearchPhase.listening => l10n.voiceSearchListening,
          VoiceSearchPhase.error =>
            controller.downloadError != null
                ? formatDownloadError(l10n, controller.downloadError)
                : (controller.errorMessage ?? ''),
          _ =>
            progress != null
                ? formatPrepareLabel(l10n, progress)
                : l10n.preparingSpeechModel,
        };
        final isListening = phase == VoiceSearchPhase.listening;
        final chipTitle = isListening ? controller.escalationChipTitle : null;
        return VoiceDockPanel(
          isOpen: controller.isOpen,
          phase: phase,
          statusLabel: statusLabel,
          transcript: controller.transcript,
          audioLevel: isListening ? controller.audioLevel : null,
          prepareProgress: progress,
          silenceProgress: isListening ? controller.silenceProgress : null,
          languages: controller.availableLanguages,
          activeLanguage: controller.activeLanguage,
          escalationChipLabel: chipTitle != null
              ? l10n.voiceSearchCheckPoem(chipTitle)
              : null,
          onEscalate: chipTitle != null ? controller.escalateNow : null,
          isPermissionDenied: controller.isPermissionDenied,
          platform: platform,
          onStop: onStop,
          onCancel: onCancel,
          onRetry: onRetry,
          onLanguageSelected: onLanguageSelected,
          footer: switch ((controller.isOpen, controller.activeLanguage)) {
            (true, final String lang) => footerBuilder?.call(context, lang),
            _ => null,
          },
        );
      },
    );
  }
}

/// Reusable non-modal bottom dock panel for voice search and chunk checking.
class VoiceDockPanel extends StatelessWidget {
  const VoiceDockPanel({
    required this.isOpen,
    required this.phase,
    required this.statusLabel,
    required this.transcript,
    required this.onStop,
    required this.onCancel,
    required this.onRetry,
    this.audioLevel,
    this.prepareProgress,
    this.silenceProgress,
    this.languages = const <String>[],
    this.activeLanguage,
    this.escalationChipLabel,
    this.onEscalate,
    this.isFinalizing = false,
    this.isPermissionDenied = false,
    this.platform,
    this.onLanguageSelected,
    this.dockKey = const ValueKey('voice-search-dock'),
    this.prepareProgressKey = const ValueKey('voice-search-prepare-progress'),
    this.silenceProgressKey = const ValueKey('voice-search-silence-progress'),
    this.cancelKey = const ValueKey('voice-search-cancel'),
    this.transcriptKey = const ValueKey('voice-search-transcript'),
    this.escalateChipKey = const ValueKey('voice-search-escalate-chip'),
    this.waveformKey = const ValueKey('voice-search-waveform'),
    this.stopKey = const ValueKey('voice-search-stop'),
    this.openSettingsKey = const ValueKey('voice-search-open-settings'),
    this.retryKey = const ValueKey('voice-search-retry'),
    this.footer,
    super.key,
  });

  /// Optional contextual content shown at the bottom of the open dock.
  final Widget? footer;
  final bool isOpen;
  final VoiceSearchPhase phase;
  final String statusLabel;
  final String transcript;
  final ValueListenable<double>? audioLevel;
  final TranscribePrepareProgress? prepareProgress;
  final ValueListenable<double?>? silenceProgress;
  final List<String> languages;
  final String? activeLanguage;
  final String? escalationChipLabel;
  final VoidCallback? onEscalate;
  final bool isFinalizing;
  final bool isPermissionDenied;
  final TargetPlatform? platform;
  final VoidCallback onStop;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final ValueChanged<String>? onLanguageSelected;

  final Key dockKey;
  final Key prepareProgressKey;
  final Key silenceProgressKey;
  final Key cancelKey;
  final Key transcriptKey;
  final Key escalateChipKey;
  final Key waveformKey;
  final Key stopKey;
  final Key openSettingsKey;
  final Key retryKey;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: isOpen
          ? _VoiceDockBody(
              phase: phase,
              statusLabel: statusLabel,
              transcript: transcript,
              audioLevel: audioLevel,
              prepareProgress: prepareProgress,
              silenceProgress: silenceProgress,
              languages: languages,
              activeLanguage: activeLanguage,
              escalationChipLabel: escalationChipLabel,
              onEscalate: onEscalate,
              isFinalizing: isFinalizing,
              isPermissionDenied: isPermissionDenied,
              platform: platform,
              onStop: onStop,
              onCancel: onCancel,
              onRetry: onRetry,
              onLanguageSelected: onLanguageSelected,
              dockKey: dockKey,
              prepareProgressKey: prepareProgressKey,
              silenceProgressKey: silenceProgressKey,
              cancelKey: cancelKey,
              transcriptKey: transcriptKey,
              escalateChipKey: escalateChipKey,
              waveformKey: waveformKey,
              stopKey: stopKey,
              openSettingsKey: openSettingsKey,
              retryKey: retryKey,
              footer: footer,
            )
          : const SizedBox.shrink(),
    );
  }
}

class _VoiceDockBody extends StatelessWidget {
  const _VoiceDockBody({
    required this.phase,
    required this.statusLabel,
    required this.transcript,
    required this.audioLevel,
    required this.prepareProgress,
    required this.silenceProgress,
    required this.languages,
    required this.activeLanguage,
    required this.escalationChipLabel,
    required this.onEscalate,
    required this.isFinalizing,
    required this.isPermissionDenied,
    required this.platform,
    required this.onStop,
    required this.onCancel,
    required this.onRetry,
    required this.onLanguageSelected,
    required this.dockKey,
    required this.prepareProgressKey,
    required this.silenceProgressKey,
    required this.cancelKey,
    required this.transcriptKey,
    required this.escalateChipKey,
    required this.waveformKey,
    required this.stopKey,
    required this.openSettingsKey,
    required this.retryKey,
    required this.footer,
  });

  final Widget? footer;
  final VoiceSearchPhase phase;
  final String statusLabel;
  final String transcript;
  final ValueListenable<double>? audioLevel;
  final TranscribePrepareProgress? prepareProgress;
  final ValueListenable<double?>? silenceProgress;
  final List<String> languages;
  final String? activeLanguage;
  final String? escalationChipLabel;
  final VoidCallback? onEscalate;
  final bool isFinalizing;
  final bool isPermissionDenied;
  final TargetPlatform? platform;
  final VoidCallback onStop;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final ValueChanged<String>? onLanguageSelected;

  final Key dockKey;
  final Key prepareProgressKey;
  final Key silenceProgressKey;
  final Key cancelKey;
  final Key transcriptKey;
  final Key escalateChipKey;
  final Key waveformKey;
  final Key stopKey;
  final Key openSettingsKey;
  final Key retryKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final progress = prepareProgress;
    final silence = silenceProgress;
    final chipLabel = escalationChipLabel;

    return Material(
      key: dockKey,
      color: scheme.surfaceContainerHigh,
      elevation: 6,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (phase == VoiceSearchPhase.preparing)
                LinearProgressIndicator(
                  key: prepareProgressKey,
                  value: progress?.fraction,
                )
              else if (phase == VoiceSearchPhase.listening && silence != null)
                ValueListenableBuilder<double?>(
                  valueListenable: silence,
                  builder: (context, silenceValue, _) {
                    if (silenceValue == null) return const SizedBox.shrink();
                    return LinearProgressIndicator(
                      key: silenceProgressKey,
                      value: silenceValue,
                      minHeight: 3,
                    );
                  },
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: scheme.outlineVariant,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            statusLabel,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: phase == VoiceSearchPhase.error
                                  ? scheme.error
                                  : scheme.onSurfaceVariant,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          key: cancelKey,
                          tooltip: l10n.voiceSearchCancel,
                          onPressed: onCancel,
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    if (languages.length > 1 && onLanguageSelected != null) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final lang in languages)
                            ChoiceChip(
                              key: ValueKey('voice-search-lang-$lang'),
                              label: Text(lang.toUpperCase()),
                              visualDensity: VisualDensity.compact,
                              selected: lang == activeLanguage,
                              onSelected: (_) => onLanguageSelected!(lang),
                            ),
                        ],
                      ),
                    ],
                    if (phase == VoiceSearchPhase.downloading) ...[
                      const SizedBox(height: 8),
                      DownloadProgressBar(
                        key: prepareProgressKey,
                        receivedBytes: progress?.receivedBytes ?? 0,
                        totalBytes: progress?.totalBytes ?? 0,
                        compact: true,
                        onCancel: onCancel,
                      ),
                    ] else if (phase == VoiceSearchPhase.listening) ...[
                      if (transcript.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          transcript,
                          key: transcriptKey,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      if (chipLabel != null && onEscalate != null) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: ActionChip(
                            key: escalateChipKey,
                            avatar: const Icon(Icons.graphic_eq, size: 16),
                            label: Text(
                              chipLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onPressed: onEscalate,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: switch (audioLevel) {
                              final level? => _VoiceWaveform(
                                waveformKey: waveformKey,
                                audioLevel: level,
                              ),
                              null => const SizedBox(height: 32),
                            },
                          ),
                          const SizedBox(width: 12),
                          if (isFinalizing)
                            FilledButton.tonalIcon(
                              key: stopKey,
                              onPressed: null,
                              icon: const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              label: Text(l10n.transcribing),
                            )
                          else
                            FilledButton.tonalIcon(
                              key: stopKey,
                              onPressed: onStop,
                              icon: const Icon(Icons.stop, size: 18),
                              label: Text(l10n.stop),
                            ),
                        ],
                      ),
                    ] else if (phase == VoiceSearchPhase.error) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (isPermissionDenied &&
                              canOpenAppSettings(platform: platform))
                            OutlinedButton.icon(
                              key: openSettingsKey,
                              onPressed: () {
                                openSystemAppSettings(
                                  platform: platform,
                                ).ignore();
                              },
                              icon: const Icon(
                                Icons.settings_outlined,
                                size: 18,
                              ),
                              label: Text(l10n.openAppSettings),
                            ),
                          TextButton(
                            onPressed: onCancel,
                            child: Text(l10n.voiceSearchCancel),
                          ),
                          FilledButton.tonalIcon(
                            key: retryKey,
                            onPressed: onRetry,
                            icon: const Icon(Icons.refresh, size: 18),
                            label: Text(l10n.retry),
                          ),
                        ],
                      ),
                    ],
                    ?footer,
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceWaveform extends StatelessWidget {
  const _VoiceWaveform({
    required this.waveformKey,
    required this.audioLevel,
  });

  final Key waveformKey;
  final ValueListenable<double> audioLevel;

  static const _barWeights = <double>[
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<double>(
      key: waveformKey,
      valueListenable: audioLevel,
      builder: (context, level, _) {
        final normalized = level.clamp(0.0, 1.0);
        return Semantics(
          role: SemanticsRole.progressBar,
          minValue: '0',
          maxValue: '100',
          value: '${(normalized * 100).round()}',
          child: SizedBox(
            height: 32,
            child: Row(
              children: [
                for (final weight in _barWeights)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2.5),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 90),
                      width: 4,
                      height: 6 + (24 * normalized * weight),
                      decoration: BoxDecoration(
                        color: normalized >= 0.06
                            ? scheme.primary
                            : scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(2),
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
