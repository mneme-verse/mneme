import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_repository.dart';

/// Reloads the full-text search database of a language after its FTS module
/// was installed, so search picks it up without restarting the app.
class FtsModuleReloader {
  /// Wraps [reload].
  const FtsModuleReloader(this.reload);

  /// Reopens the FTS database for the given language.
  final Future<void> Function(String language) reload;
}

/// Non-dismissible hint for the voice search dock.
///
/// Recognizing a poem while the user recites relies on the full-text search
/// index, so while the FTS module for [language] is missing this shows a
/// warning with an in-place download button (with progress, cancel, and error
/// state). Renders nothing once the module is installed or when the manifest
/// or resources are unavailable.
class VoiceFtsIndexHint extends StatefulWidget {
  /// Creates a hint for [language].
  const VoiceFtsIndexHint({
    required this.language,
    this.onInstalled,
    super.key,
  });

  /// Voice search language whose FTS module is checked.
  final String language;

  /// Called after the module was installed. Defaults to the
  /// [FtsModuleReloader] provided above this widget, if any.
  final Future<void> Function(String language)? onInstalled;

  @override
  State<VoiceFtsIndexHint> createState() => _VoiceFtsIndexHintState();
}

class _VoiceFtsIndexHintState extends State<VoiceFtsIndexHint> {
  CorpusManifest? _manifest;
  bool _installing = false;
  bool _canceled = false;
  bool _failed = false;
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
    final resources = context.read<ResourceRepository>();
    final client = context.read<CorpusManifestClient>();
    final onInstalled =
        widget.onInstalled ?? _maybeRead<FtsModuleReloader>()?.reload;
    _canceled = false;
    setState(() {
      _installing = true;
      _failed = false;
      _receivedBytes = 0;
      _totalBytes = info.sizeBytes;
    });
    _progressSub = resources.states
        .where(
          (s) => s.id == info.file && s.phase == ResourcePhase.downloading,
        )
        .listen((s) {
          if (mounted) setState(() => _receivedBytes = s.receivedBytes);
        });
    var failed = false;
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
    } on Object {
      failed = !_canceled;
    } finally {
      unawaited(_progressSub?.cancel());
      _progressSub = null;
    }
    if (!mounted) return;
    setState(() {
      _installing = false;
      _failed = failed;
    });
  }

  void _cancel(ResourceFileInfo info) {
    _canceled = true;
    context.read<ResourceRepository>().cancel(info.file);
  }

  @override
  Widget build(BuildContext context) {
    final info = _ftsInfo;
    final resources = _maybeRead<ResourceRepository>();
    if (info == null || resources == null) return const SizedBox.shrink();
    if (resources.isModulePresent(info.file)) return const SizedBox.shrink();
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mb = (info.sizeBytes / (1024 * 1024)).round().clamp(1, 9999);
    return Padding(
      key: const ValueKey('voice-search-fts-hint'),
      padding: const EdgeInsets.only(top: 10, right: 8),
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
          if (_installing)
            DownloadProgressBar(
              key: const ValueKey('voice-search-fts-progress'),
              label: l10n.installingSearchIndex,
              receivedBytes: _receivedBytes,
              totalBytes: _totalBytes,
              onCancel: () => _cancel(info),
              cancelKey: const ValueKey('voice-search-fts-cancel'),
            )
          else
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonal(
                key: const ValueKey('voice-search-install-fts'),
                onPressed: () => unawaited(_install(info)),
                child: Text(l10n.voiceReciteDownloadFts(mb)),
              ),
            ),
          if (_failed) ...[
            const SizedBox(height: 8),
            Text(
              l10n.searchIndexInstallFailed,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
        ],
      ),
    );
  }
}
