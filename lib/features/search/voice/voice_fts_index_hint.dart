import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_repository.dart';

/// Reloads the full-text search database of a language after its FTS module
/// was installed, so search picks it up without restarting the app.
class FtsModuleReloader {
  /// Wraps [reload].
  const FtsModuleReloader(this.reload);

  /// Reopens the FTS database for the given language.
  final Future<void> Function(String language) reload;
}

/// Non-dismissible hint for the voice search dock and free recitation screen.
///
/// Recognizing a poem while the user recites relies on the full-text search
/// index, so while the FTS module for [language] is missing (and no legacy
/// monolithic `<lang>.db.gz` corpus is installed) this shows a warning with an
/// in-place download button (with live progress via [DownloadManagerCubit],
/// cancel, formatted error, and retry).
class VoiceFtsIndexHint extends StatefulWidget {
  /// Creates a hint for [language].
  const VoiceFtsIndexHint({
    required this.language,
    this.onInstalled,
    this.shellBuilder,
    super.key,
  });

  /// Voice search language whose FTS module is checked.
  final String language;

  /// Called after the module was installed. Defaults to the
  /// [FtsModuleReloader] provided above this widget, if any.
  final Future<void> Function(String language)? onInstalled;

  /// Optional wrapper applied only when the hint is visible (for example,
  /// wrapping it in a bottom dock surface during voice search without rendering
  /// an empty shell when the FTS index is already installed).
  final Widget Function(BuildContext context, Widget child)? shellBuilder;

  @override
  State<VoiceFtsIndexHint> createState() => _VoiceFtsIndexHintState();
}

class _VoiceFtsIndexHintState extends State<VoiceFtsIndexHint> {
  CorpusManifest? _manifest;
  bool _installing = false;
  bool _canceled = false;
  Object? _error;
  ResourcePhase _phase = ResourcePhase.downloading;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  StreamSubscription<ResourceState>? _progressSub;

  T? _maybeRead<T>() {
    try {
      return context.read<T>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  ResourceFileInfo? get _ftsInfo =>
      _manifest?.packs[widget.language]?.modules?.fts;

  @override
  void initState() {
    super.initState();
    final client = _maybeRead<CorpusManifestClient>();
    if (client == null) return;
    unawaited(
      client
          .fetchManifest(retry: false)
          .then((manifest) {
            if (mounted) setState(() => _manifest = manifest);
          })
          .catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    unawaited(_progressSub?.cancel());
    super.dispose();
  }

  Future<void> _install(ResourceFileInfo info) async {
    final manager = maybeReadDownloadManager(context);
    if (manager != null) {
      await manager.enqueueFts(
        widget.language,
        priority: DownloadPriority.urgent,
      );
      return;
    }
    final resources = context.read<ResourceRepository>();
    final client = context.read<CorpusManifestClient>();
    final onInstalled =
        widget.onInstalled ?? _maybeRead<FtsModuleReloader>()?.reload;
    _canceled = false;
    setState(() {
      _installing = true;
      _error = null;
      _phase = ResourcePhase.downloading;
      _receivedBytes = 0;
      _totalBytes = info.sizeBytes;
    });
    _progressSub = resources.states
        .where(
          (s) =>
              s.id == info.file &&
              (s.phase == ResourcePhase.downloading ||
                  s.phase == ResourcePhase.extracting ||
                  s.phase == ResourcePhase.preparing),
        )
        .listen((s) {
          if (!mounted) return;
          final isPreparing = s.phase == ResourcePhase.preparing;
          setState(() {
            _phase = s.phase;
            _receivedBytes = isPreparing ? 0 : s.receivedBytes;
            _totalBytes = isPreparing
                ? 0
                : (s.totalBytes > 0 ? s.totalBytes : _totalBytes);
          });
        });
    Object? failure;
    try {
      await resources.installModule(
        info.file,
        client.resourceUrl(info.file).toString(),
        info.sha256,
        sizeBytes: info.sizeBytes,
        fallbackUrl: client.fallbackResourceUrl(info.file)?.toString(),
      );
      if (!_canceled) await onInstalled?.call(widget.language);
    } on InstallCanceledException {
      // Canceled by the user: return to the download button silently.
    } on Object catch (error) {
      if (!_canceled) failure = error;
    } finally {
      unawaited(_progressSub?.cancel());
      _progressSub = null;
    }
    if (!mounted) return;
    setState(() {
      _installing = false;
      _phase = ResourcePhase.downloading;
      _error = failure;
    });
  }

  void _cancel(ResourceFileInfo info) {
    final manager = maybeReadDownloadManager(context);
    if (manager != null) {
      manager.cancelTask(DownloadManagerCubit.ftsTaskId(widget.language));
      return;
    }
    _canceled = true;
    context.read<ResourceRepository>().cancel(info.file);
  }

  @override
  Widget build(BuildContext context) {
    final info = _ftsInfo;
    final resources = _maybeRead<ResourceRepository>();
    if (info == null || resources == null) return const SizedBox.shrink();
    if (resources.isModulePresent(info.file) ||
        fullPackCandidates(widget.language).any(resources.isModulePresent)) {
      return const SizedBox.shrink();
    }

    final manager = maybeReadDownloadManager(context);
    if (manager == null) {
      return _buildContent(
        context,
        info: info,
        isInstalling: _installing,
        isQueued: false,
        isExtracting: _phase == ResourcePhase.extracting,
        isPreparing: _phase == ResourcePhase.preparing,
        receivedBytes: _receivedBytes,
        totalBytes: _totalBytes,
        error: _error,
      );
    }

    return BlocBuilder<DownloadManagerCubit, DownloadManagerState>(
      bloc: manager,
      builder: (context, dlState) {
        final task = dlState.taskFor(
          DownloadManagerCubit.ftsTaskId(widget.language),
        );
        return _buildContent(
          context,
          info: info,
          isInstalling: task?.isActive ?? false,
          isQueued: task?.isQueued ?? false,
          isExtracting: task?.isExtracting ?? false,
          isPreparing: task?.isPreparing ?? false,
          receivedBytes: task?.receivedBytes ?? 0,
          totalBytes: task?.totalBytes ?? info.sizeBytes,
          error: task?.isFailed == true ? task!.error : null,
        );
      },
    );
  }

  Widget _buildContent(
    BuildContext context, {
    required ResourceFileInfo info,
    required bool isInstalling,
    required bool isQueued,
    required bool isExtracting,
    required bool isPreparing,
    required int receivedBytes,
    required int totalBytes,
    required Object? error,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mb = roundedDownloadMb(info.sizeBytes);
    final shell = widget.shellBuilder;
    final content = Padding(
      key: const ValueKey('voice-search-fts-hint'),
      padding: shell != null
          ? EdgeInsets.zero
          : const EdgeInsets.only(top: 10, right: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.manage_search, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.voiceReciteNeedsFtsIndex,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (isInstalling)
            DownloadProgressBar(
              key: const ValueKey('voice-search-fts-progress'),
              label: (isExtracting || isPreparing)
                  ? null
                  : l10n.installingSearchIndex,
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              isQueued: isQueued,
              isExtracting: isExtracting,
              isPreparing: isPreparing,
              compact: true,
              onCancel: () => _cancel(info),
              cancelKey: const ValueKey('voice-search-fts-cancel'),
            )
          else
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonal(
                key: const ValueKey('voice-search-install-fts'),
                onPressed: () => unawaited(_install(info)),
                child: Text(
                  error != null ? l10n.retry : l10n.voiceReciteDownloadFts(mb),
                ),
              ),
            ),
          if (error != null) ...[
            const SizedBox(height: 8),
            Text(
              formatDownloadError(l10n, error),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
        ],
      ),
    );
    return shell != null ? shell(context, content) : content;
  }
}
