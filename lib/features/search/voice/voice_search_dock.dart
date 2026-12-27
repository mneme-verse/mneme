import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/l10n/l10n.dart';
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
    super.key,
  });

  final VoiceSearchController controller;
  final VoidCallback onStop;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final ValueChanged<String> onLanguageSelected;
  final TargetPlatform? platform;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.bottomCenter,
          child: controller.isOpen
              ? _VoiceSearchDockBody(
                  controller: controller,
                  onStop: onStop,
                  onCancel: onCancel,
                  onRetry: onRetry,
                  onLanguageSelected: onLanguageSelected,
                  platform: platform,
                )
              : const SizedBox.shrink(),
        );
      },
    );
  }
}

class _VoiceSearchDockBody extends StatelessWidget {
  const _VoiceSearchDockBody({
    required this.controller,
    required this.onStop,
    required this.onCancel,
    required this.onRetry,
    required this.onLanguageSelected,
    this.platform,
  });

  final VoiceSearchController controller;
  final VoidCallback onStop;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final ValueChanged<String> onLanguageSelected;
  final TargetPlatform? platform;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final phase = controller.phase;
    final progress = controller.prepareProgress;
    final located = controller.locatedMatch;
    final languages = controller.availableLanguages;
    final activeLang = controller.activeLanguage;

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

    return Material(
      key: const ValueKey('voice-search-dock'),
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
              if (phase == VoiceSearchPhase.downloading ||
                  phase == VoiceSearchPhase.preparing)
                LinearProgressIndicator(
                  key: const ValueKey('voice-search-prepare-progress'),
                  value: progress?.fraction,
                )
              else if (phase == VoiceSearchPhase.listening)
                ValueListenableBuilder<double?>(
                  valueListenable: controller.silenceProgress,
                  builder: (context, silenceValue, _) {
                    if (silenceValue == null) return const SizedBox.shrink();
                    return LinearProgressIndicator(
                      key: const ValueKey('voice-search-silence-progress'),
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
                          key: const ValueKey('voice-search-cancel'),
                          tooltip: l10n.voiceSearchCancel,
                          onPressed: onCancel,
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    if (languages.length > 1) ...[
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
                              selected: lang == activeLang,
                              onSelected: (_) => onLanguageSelected(lang),
                            ),
                        ],
                      ),
                    ],
                    if (phase == VoiceSearchPhase.listening) ...[
                      if (controller.transcript.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          controller.transcript,
                          key: const ValueKey('voice-search-transcript'),
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      if (located != null) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: ActionChip(
                            key: const ValueKey('voice-search-escalate-chip'),
                            avatar: const Icon(Icons.graphic_eq, size: 16),
                            label: Text(
                              l10n.voiceSearchCheckPoem(located.poemTitle),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onPressed: controller.escalateNow,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _VoiceWaveform(
                              audioLevel: controller.audioLevel,
                            ),
                          ),
                          const SizedBox(width: 12),
                          FilledButton.tonalIcon(
                            key: const ValueKey('voice-search-stop'),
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
                          if (controller.isPermissionDenied &&
                              canOpenAppSettings(platform: platform))
                            OutlinedButton.icon(
                              key: const ValueKey('voice-search-open-settings'),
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
                            key: const ValueKey('voice-search-retry'),
                            onPressed: onRetry,
                            icon: const Icon(Icons.refresh, size: 18),
                            label: Text(l10n.retry),
                          ),
                        ],
                      ),
                    ],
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
  const _VoiceWaveform({required this.audioLevel});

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
      key: const ValueKey('voice-search-waveform'),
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
