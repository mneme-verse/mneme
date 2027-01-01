import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_recording_widgets.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:mneme/resources/resource_locks.dart';

export 'package:mneme/features/search/voice/voice_recording_widgets.dart';

/// Wraps contextual dock content (such as an FTS index hint) in the rounded
/// dock surface only when that content is actually visible.
typedef VoiceDockShellBuilder = Widget Function(
  BuildContext context,
  Widget child,
);

/// Contextual bottom dock displayed for voice search when secondary UI is
/// needed (model download/preparation, errors, distinct-model language
/// switching, or a missing FTS index hint).
///
/// During ordinary listening on a single multilingual model with an installed
/// FTS index, this dock renders nothing because recording controls and the
/// live multi-line transcript live inside [VoiceSearchBar].
class VoiceSearchDock extends StatefulWidget {
  const VoiceSearchDock({
    required this.controller,
    required this.onCancel,
    required this.onRetry,
    required this.onLanguageSelected,
    this.platform,
    this.modelIdResolver,
    this.footerBuilder,
    super.key,
  });

  /// Grace period before expanding the bottom dock for `idle -> preparing`,
  /// preventing a quick pop-up/collapse flash when the engine starts fast.
  static const Duration preparingShowDelay = Duration(milliseconds: 350);

  final VoiceSearchController controller;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final ValueChanged<String> onLanguageSelected;
  final TargetPlatform? platform;

  /// Resolves the speech model ID for a language so the switcher is hidden
  /// whenever all active languages share one multilingual model.
  final String? Function(String language)? modelIdResolver;

  /// Optional builder for a contextual hint shown at the bottom of the dock
  /// (for example, a missing search index warning for the active
  /// `VoiceSearchController.activeLanguage`). When `shellBuilder` is non-null,
  /// the footer is the only potential content during listening and must wrap
  /// itself in `shellBuilder` only when visible.
  final Widget Function(
    BuildContext context,
    String language,
    VoiceDockShellBuilder? shellBuilder,
  )?
  footerBuilder;

  @override
  State<VoiceSearchDock> createState() => _VoiceSearchDockState();
}

class _VoiceSearchDockState extends State<VoiceSearchDock> {
  Timer? _preparingTimer;
  VoiceSearchPhase? _lastPhase;
  bool _deferPreparing = false;
  String? _footerLanguage;
  GlobalKey? _footerKey;

  @override
  void initState() {
    super.initState();
    _lastPhase = widget.controller.phase;
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant VoiceSearchDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _cancelPreparingTimer();
      _deferPreparing = false;
      _lastPhase = widget.controller.phase;
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    _cancelPreparingTimer();
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _cancelPreparingTimer() {
    _preparingTimer?.cancel();
    _preparingTimer = null;
  }

  void _onControllerChanged() {
    final next = widget.controller.phase;
    final prev = _lastPhase;
    _lastPhase = next;
    if (next == VoiceSearchPhase.preparing) {
      if (prev == VoiceSearchPhase.idle) {
        _cancelPreparingTimer();
        _deferPreparing = true;
        _preparingTimer = Timer(VoiceSearchDock.preparingShowDelay, () {
          _preparingTimer = null;
          if (!mounted ||
              widget.controller.phase != VoiceSearchPhase.preparing) {
            return;
          }
          setState(() => _deferPreparing = false);
        });
      }
    } else {
      _cancelPreparingTimer();
      _deferPreparing = false;
    }
    if (mounted) setState(() {});
  }

  GlobalKey _keyForFooter(String language) {
    if (_footerLanguage != language || _footerKey == null) {
      _footerLanguage = language;
      _footerKey = GlobalKey();
    }
    return _footerKey!;
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final l10n = context.l10n;
    final rawPhase = controller.phase;
    final phase = _deferPreparing ? VoiceSearchPhase.idle : rawPhase;
    final isOpen = !_deferPreparing && controller.isOpen;
    final progress = controller.prepareProgress;
    final statusLabel = switch (phase) {
      VoiceSearchPhase.error =>
        controller.downloadError != null
            ? formatDownloadError(l10n, controller.downloadError)
            : (controller.errorMessage ?? ''),
      VoiceSearchPhase.downloading || VoiceSearchPhase.preparing =>
        progress != null
            ? formatPrepareLabel(l10n, progress)
            : l10n.preparingSpeechModel,
      _ => '',
    };
    final showLanguageSwitcher = languagesRequireModelSwitcher(
      controller.availableLanguages,
      resolveModelId: (lang) =>
          widget.modelIdResolver?.call(lang) ?? speechModelIdForLanguage(lang),
    );
    final languages = showLanguageSwitcher
        ? controller.availableLanguages
        : const <String>[];
    final activeLanguage = controller.activeLanguage;
    final footerBuilder = widget.footerBuilder;
    final isListening = phase == VoiceSearchPhase.listening;
    final isStandaloneFooter =
        isListening && languages.length <= 1 && footerBuilder != null;
    final footerKey = (activeLanguage != null && footerBuilder != null)
        ? _keyForFooter(activeLanguage)
        : null;

    return VoiceDockPanel(
      isOpen: isOpen,
      phase: phase,
      statusLabel: statusLabel,
      prepareProgress: progress,
      languages: languages,
      activeLanguage: activeLanguage,
      isPermissionDenied: controller.isPermissionDenied,
      platform: widget.platform,
      onCancel: widget.onCancel,
      onRetry: widget.onRetry,
      onLanguageSelected: widget.onLanguageSelected,
      footer:
          (!isStandaloneFooter &&
              isOpen &&
              activeLanguage != null &&
              footerBuilder != null)
          ? KeyedSubtree(
              key: footerKey,
              child: footerBuilder(context, activeLanguage, null),
            )
          : null,
      standaloneFooterBuilder: (isStandaloneFooter && activeLanguage != null)
          ? (context, shellBuilder) => KeyedSubtree(
              key: footerKey,
              child: footerBuilder(context, activeLanguage, shellBuilder),
            )
          : null,
    );
  }
}

/// Reusable contextual bottom dock panel for voice search and chunk checking.
class VoiceDockPanel extends StatelessWidget {
  const VoiceDockPanel({
    required this.isOpen,
    required this.phase,
    required this.statusLabel,
    required this.onCancel,
    required this.onRetry,
    this.prepareProgress,
    this.languages = const <String>[],
    this.activeLanguage,
    this.isPermissionDenied = false,
    this.platform,
    this.onLanguageSelected,
    this.dockKey = const ValueKey('voice-search-dock'),
    this.prepareProgressKey = const ValueKey('voice-search-prepare-progress'),
    this.cancelKey = const ValueKey('voice-search-cancel'),
    this.openSettingsKey = const ValueKey('voice-search-open-settings'),
    this.retryKey = const ValueKey('voice-search-retry'),
    this.diagnosticsKey = const ValueKey('voice-search-open-diagnostics'),
    this.onOpenDiagnostics,
    this.footer,
    this.standaloneFooterBuilder,
    super.key,
  });

  /// Optional contextual content rendered inside the open dock.
  final Widget? footer;

  /// Optional contextual footer rendered during listening when there are no
  /// language chips. It receives a [VoiceDockShellBuilder] so it can avoid
  /// rendering an empty dock surface when the footer itself is hidden.
  final Widget Function(
    BuildContext context,
    VoiceDockShellBuilder shellBuilder,
  )?
  standaloneFooterBuilder;

  final bool isOpen;
  final VoiceSearchPhase phase;
  final String statusLabel;
  final TranscribePrepareProgress? prepareProgress;
  final List<String> languages;
  final String? activeLanguage;
  final bool isPermissionDenied;
  final TargetPlatform? platform;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final ValueChanged<String>? onLanguageSelected;
  final VoidCallback? onOpenDiagnostics;

  final Key dockKey;
  final Key prepareProgressKey;
  final Key cancelKey;
  final Key openSettingsKey;
  final Key retryKey;
  final Key diagnosticsKey;

  Widget _buildShell(
    BuildContext context, {
    required Widget body,
    Widget? topBar,
  }) {
    final scheme = Theme.of(context).colorScheme;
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
              ?topBar,
              body,
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget child;
    if (!isOpen || phase == VoiceSearchPhase.idle) {
      child = const SizedBox.shrink();
    } else if (phase == VoiceSearchPhase.listening) {
      final hasLanguages = languages.length > 1 && onLanguageSelected != null;
      if (hasLanguages) {
        child = _buildShell(
          context,
          body: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _LanguageSwitcherChips(
                  languages: languages,
                  activeLanguage: activeLanguage,
                  onLanguageSelected: onLanguageSelected!,
                ),
                ?footer,
              ],
            ),
          ),
        );
      } else if (standaloneFooterBuilder != null) {
        child = standaloneFooterBuilder!(
          context,
          (ctx, content) => _buildShell(
            ctx,
            body: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: content,
            ),
          ),
        );
      } else {
        child = const SizedBox.shrink();
      }
    } else {
      child = _buildShell(
        context,
        topBar: phase == VoiceSearchPhase.preparing
            ? LinearProgressIndicator(
                key: prepareProgressKey,
                value: prepareProgress?.fraction,
              )
            : null,
        body: _VoiceDockStatusBody(
          phase: phase,
          statusLabel: statusLabel,
          prepareProgress: prepareProgress,
          languages: languages,
          activeLanguage: activeLanguage,
          isPermissionDenied: isPermissionDenied,
          platform: platform,
          onCancel: onCancel,
          onRetry: onRetry,
          onLanguageSelected: onLanguageSelected,
          prepareProgressKey: prepareProgressKey,
          cancelKey: cancelKey,
          openSettingsKey: openSettingsKey,
          retryKey: retryKey,
          diagnosticsKey: diagnosticsKey,
          onOpenDiagnostics: onOpenDiagnostics,
          footer: footer,
        ),
      );
    }

    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: child,
    );
  }
}

class _LanguageSwitcherChips extends StatelessWidget {
  const _LanguageSwitcherChips({
    required this.languages,
    required this.activeLanguage,
    required this.onLanguageSelected,
  });

  final List<String> languages;
  final String? activeLanguage;
  final ValueChanged<String> onLanguageSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final lang in languages)
          ChoiceChip(
            key: ValueKey('voice-search-lang-$lang'),
            label: Text(lang.toUpperCase()),
            visualDensity: VisualDensity.compact,
            selected: lang == activeLanguage,
            onSelected: (_) => onLanguageSelected(lang),
          ),
      ],
    );
  }
}

class _VoiceDockStatusBody extends StatelessWidget {
  const _VoiceDockStatusBody({
    required this.phase,
    required this.statusLabel,
    required this.prepareProgress,
    required this.languages,
    required this.activeLanguage,
    required this.isPermissionDenied,
    required this.platform,
    required this.onCancel,
    required this.onRetry,
    required this.onLanguageSelected,
    required this.prepareProgressKey,
    required this.cancelKey,
    required this.openSettingsKey,
    required this.retryKey,
    required this.diagnosticsKey,
    required this.onOpenDiagnostics,
    required this.footer,
  });

  final Widget? footer;
  final VoiceSearchPhase phase;
  final String statusLabel;
  final TranscribePrepareProgress? prepareProgress;
  final List<String> languages;
  final String? activeLanguage;
  final bool isPermissionDenied;
  final TargetPlatform? platform;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final ValueChanged<String>? onLanguageSelected;
  final VoidCallback? onOpenDiagnostics;

  final Key prepareProgressKey;
  final Key cancelKey;
  final Key openSettingsKey;
  final Key retryKey;
  final Key diagnosticsKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final progress = prepareProgress;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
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
            _LanguageSwitcherChips(
              languages: languages,
              activeLanguage: activeLanguage,
              onLanguageSelected: onLanguageSelected!,
            ),
          ],
          if (phase == VoiceSearchPhase.downloading) ...[
            const SizedBox(height: 8),
            DownloadProgressBar(
              key: prepareProgressKey,
              receivedBytes: progress?.receivedBytes ?? 0,
              totalBytes: progress?.totalBytes ?? 0,
              compact: true,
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
                      openSystemAppSettings(platform: platform).ignore();
                    },
                    icon: const Icon(Icons.settings_outlined, size: 18),
                    label: Text(l10n.openAppSettings),
                  ),
                if (onOpenDiagnostics != null)
                  OutlinedButton.icon(
                    key: diagnosticsKey,
                    onPressed: onOpenDiagnostics,
                    icon: const Icon(Icons.troubleshoot_outlined, size: 18),
                    label: Text(l10n.diagnosticsActionButton),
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
    );
  }
}
