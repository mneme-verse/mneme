import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart'
    show localizedSpeechModelName;
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';

/// Size breakdown for a set of language selections, deduplicating the shared
/// embedding model and shared speech/VAD models.
class LanguageSelectionEstimate {
  const LanguageSelectionEstimate({
    required this.immediateBytes,
    required this.backgroundBytes,
  });

  final int immediateBytes;
  final int backgroundBytes;

  int get totalBytes => immediateBytes + backgroundBytes;
  int get immediateMb => roundedDownloadMb(immediateBytes);
  int get backgroundMb => roundedDownloadMb(backgroundBytes);
  int get totalMb => roundedDownloadMb(totalBytes);
}

/// Computes the compressed catalog size in bytes for [language], preferring
/// live manifest byte counts over static fallbacks.
int catalogBytesFor(
  String language, {
  Map<String, int> catalogPackBytes = const <String, int>{},
}) {
  return catalogPackBytes[language] ??
      fallbackCatalogPackBytes[language] ??
      defaultFallbackCorpusPackBytes;
}

/// Computes the compressed FTS index size in bytes for [language], preferring
/// live manifest byte counts over static fallbacks.
int ftsBytesFor(
  String language, {
  Map<String, int> ftsPackBytes = const <String, int>{},
}) {
  return ftsPackBytes[language] ?? fallbackFtsPackBytes[language] ?? 0;
}

/// Computes the compressed vector index size in bytes for [language],
/// preferring live manifest byte counts over static fallbacks.
int vectorBytesFor(
  String language, {
  Map<String, int> vectorPackBytes = const <String, int>{},
}) {
  return vectorPackBytes[language] ?? fallbackVectorPackBytes[language] ?? 0;
}

/// Computes the combined offline speech model (+ VAD) byte size for
/// [language].
int speechModelBytesFor(String language) {
  final model = speechModelForLanguage(language);
  final vad = requiredVadModelFor(model.id);
  return model.sizeBytes + (vad?.sizeBytes ?? 0);
}

/// Estimates immediate (L0 catalog) and background (FTS, semantic, speech)
/// download bytes across [selections], deduplicating shared models.
LanguageSelectionEstimate estimateLanguageSelectionBytes({
  required Map<String, LanguageDownloadSelection> selections,
  Map<String, int> catalogPackBytes = const <String, int>{},
  Map<String, int> ftsPackBytes = const <String, int>{},
  Map<String, int> vectorPackBytes = const <String, int>{},
  int? embeddingModelBytes,
  bool isWeb = false,
  bool embeddingAlreadyInstalled = false,
}) {
  var immediate = 0;
  var background = 0;
  var needsEmbedding = false;
  final speechModels = <String, int>{};

  for (final entry in selections.entries) {
    final lang = entry.key;
    final sel = entry.value;
    if (!sel.enabled) continue;
    immediate += catalogBytesFor(lang, catalogPackBytes: catalogPackBytes);
    if (sel.fts) {
      background += ftsBytesFor(lang, ftsPackBytes: ftsPackBytes);
    }
    if (sel.semantic) {
      background += vectorBytesFor(lang, vectorPackBytes: vectorPackBytes);
      if (!embeddingAlreadyInstalled) needsEmbedding = true;
    }
    if (!isWeb && sel.speechModel) {
      final model = speechModelForLanguage(lang);
      speechModels[model.id] = model.sizeBytes;
      final vad = requiredVadModelFor(model.id);
      if (vad != null) {
        speechModels[vad.id] = vad.sizeBytes; // coverage:ignore-line
      }
    }
  }

  if (needsEmbedding) {
    background += embeddingModelBytes ?? fallbackEmbeddingModelBytes;
  }
  for (final bytes in speechModels.values) {
    background += bytes;
  }

  return LanguageSelectionEstimate(
    immediateBytes: immediate,
    backgroundBytes: background,
  );
}

/// One expandable child module row rendered in Settings management mode.
class ManagedModuleRowData {
  const ManagedModuleRowData({
    required this.key,
    required this.title,
    required this.description,
    required this.isInstalled,
    required this.isDownloading,
    required this.isQueued,
    required this.isBusy,
    required this.receivedBytes,
    required this.totalBytes,
    this.isExtracting = false,
    this.isPreparing = false,
    this.sizeBytes,
    this.includedInCorpus = false,
    this.error,
    this.onInstall,
    this.onRemove,
    this.onCancel,
    this.onRetry,
    this.cancelKey,
    this.retryKey,
  });

  final Key key;
  final String title;
  final String description;
  final int? sizeBytes;
  final bool isInstalled;
  final bool includedInCorpus;
  final bool isDownloading;
  final bool isExtracting;
  final bool isPreparing;
  final bool isQueued;
  final bool isBusy;
  final int receivedBytes;
  final int totalBytes;
  final Object? error;
  final VoidCallback? onInstall;
  final VoidCallback? onRemove;
  final VoidCallback? onCancel;
  final VoidCallback? onRetry;
  final Key? cancelKey;
  final Key? retryKey;
}

/// Expandable hierarchical language card shared by Onboarding (selection mode)
/// and Settings (management mode).
class LanguageResourceTreeCard extends StatefulWidget {
  const LanguageResourceTreeCard.selection({
    required this.language,
    required this.label,
    required this.selection,
    required this.onToggleLanguage,
    required this.onToggleModule,
    required this.catalogBytes,
    required this.ftsBytes,
    required this.semanticBytes,
    required this.speechBytes,
    required this.isWeb,
    this.initiallyExpanded = false,
    super.key,
  }) : _isManagement = false,
       isInstalled = false,
       isActive = false,
       isCatalogBusy = false,
       isCatalogDownloading = false,
       isCatalogExtracting = false,
       isCatalogPreparing = false,
       isCatalogQueued = false,
       catalogReceivedBytes = 0,
       catalogTotalBytes = 0,
       catalogError = null,
       onInstallCatalog = null,
       onCancelCatalog = null,
       onRetryCatalog = null,
       onToggleActive = null,
       managedModules = const <ManagedModuleRowData>[],
       poemStats = null,
       hasLegacyFullCorpus = false;

  const LanguageResourceTreeCard.management({
    required this.language,
    required this.label,
    required this.isInstalled,
    required this.isActive,
    required this.catalogBytes,
    required this.managedModules,
    this.isCatalogBusy = false,
    this.isCatalogDownloading = false,
    this.isCatalogExtracting = false,
    this.isCatalogPreparing = false,
    this.isCatalogQueued = false,
    this.catalogReceivedBytes = 0,
    this.catalogTotalBytes = 0,
    this.catalogError,
    this.onInstallCatalog,
    this.onCancelCatalog,
    this.onRetryCatalog,
    this.onToggleActive,
    this.poemStats,
    this.hasLegacyFullCorpus = false,
    this.initiallyExpanded = false,
    super.key,
  }) : _isManagement = true,
       selection = const LanguageDownloadSelection(),
       onToggleLanguage = null,
       onToggleModule = null,
       ftsBytes = 0,
       semanticBytes = 0,
       speechBytes = 0,
       isWeb = false;

  final bool _isManagement;
  final String language;
  final String label;
  final bool initiallyExpanded;

  // Selection mode fields.
  final LanguageDownloadSelection selection;
  final ValueChanged<bool>? onToggleLanguage;
  final void Function({bool? fts, bool? semantic, bool? speechModel})?
  onToggleModule;
  final int catalogBytes;
  final int ftsBytes;
  final int semanticBytes;
  final int speechBytes;
  final bool isWeb;

  // Management mode fields.
  final bool isInstalled;
  final bool isActive;
  final bool isCatalogBusy;
  final bool isCatalogDownloading;
  final bool isCatalogExtracting;
  final bool isCatalogPreparing;
  final bool isCatalogQueued;
  final int catalogReceivedBytes;
  final int catalogTotalBytes;
  final Object? catalogError;
  final VoidCallback? onInstallCatalog;
  final VoidCallback? onCancelCatalog;
  final VoidCallback? onRetryCatalog;
  final ValueChanged<bool>? onToggleActive;
  final List<ManagedModuleRowData> managedModules;
  final ({int downloaded, int total})? poemStats;
  final bool hasLegacyFullCorpus;

  @override
  State<LanguageResourceTreeCard> createState() =>
      _LanguageResourceTreeCardState();
}

class _LanguageResourceTreeCardState extends State<LanguageResourceTreeCard> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  Widget build(BuildContext context) {
    if (widget._isManagement) {
      return _buildManagementCard(context);
    }
    return _buildSelectionCard(context);
  }

  Widget _buildSelectionCard(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sel = widget.selection;
    final immediateMb = roundedDownloadMb(widget.catalogBytes);
    final bgBytes =
        (sel.fts ? widget.ftsBytes : 0) +
        (sel.semantic ? widget.semanticBytes : 0) +
        (!widget.isWeb && sel.speechModel ? widget.speechBytes : 0);
    final bgMb = roundedDownloadMb(bgBytes);

    final totalOptional = widget.isWeb ? 2 : 3;
    final checkedOptional =
        (sel.fts ? 1 : 0) +
        (sel.semantic ? 1 : 0) +
        (!widget.isWeb && sel.speechModel ? 1 : 0);
    final parentValue = !sel.enabled
        ? false
        : (checkedOptional == totalOptional ? true : null);

    final subtitle = !sel.enabled
        ? l10n.onboardingLangSummaryImmediateOnly(immediateMb)
        : (bgMb > 0
              ? l10n.onboardingLangSummaryWithBg(immediateMb, bgMb)
              : l10n.onboardingLangSummaryImmediateOnly(immediateMb));

    final model = speechModelForLanguage(widget.language);
    final modelName = localizedSpeechModelName(l10n, model.id);

    return Material(
      color: sel.enabled
          ? scheme.secondaryContainer.withValues(alpha: 0.42)
          : scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: sel.enabled ? scheme.primary : scheme.outlineVariant,
          width: sel.enabled ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => widget.onToggleLanguage?.call(!sel.enabled),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
              child: Row(
                children: [
                  Checkbox(
                    tristate: true,
                    value: parentValue,
                    onChanged: (_) =>
                        widget.onToggleLanguage?.call(!sel.enabled),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.label,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          subtitle,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: ValueKey('onboarding-expand-${widget.language}'),
                    tooltip: l10n.onboardingCustomizeModules,
                    onPressed: () => setState(() => _expanded = !_expanded),
                    icon: Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 200),
            crossFadeState: _expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox.shrink(),
            secondChild: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Divider(height: 1),
                _SelectionChildRow(
                  key: ValueKey('onboarding-mod-${widget.language}-catalog'),
                  value: sel.enabled,
                  enabled: false,
                  title: l10n.downloadCatalogLabel,
                  subtitle: l10n.downloadCatalogDesc,
                  sizeLabel: l10n.sizeMegabytes(
                    formatDownloadSizeMb(widget.catalogBytes),
                  ),
                ),
                if (widget.ftsBytes > 0)
                  _SelectionChildRow(
                    key: ValueKey('onboarding-mod-${widget.language}-fts'),
                    value: sel.fts,
                    onChanged: (v) =>
                        widget.onToggleModule?.call(fts: v ?? false),
                    title: l10n.ftsIndexTitle(widget.label),
                    subtitle: l10n.ftsSearchDesc,
                    sizeLabel: l10n.sizeMegabytes(
                      formatDownloadSizeMb(widget.ftsBytes),
                    ),
                  ),
                if (widget.semanticBytes > 0)
                  _SelectionChildRow(
                    key: ValueKey('onboarding-mod-${widget.language}-semantic'),
                    value: sel.semantic,
                    onChanged: (v) =>
                        widget.onToggleModule?.call(semantic: v ?? false),
                    title: l10n.semanticSearchTitle(widget.label),
                    subtitle: l10n.semanticSearchDesc,
                    sizeLabel: l10n.sizeMegabytes(
                      formatDownloadSizeMb(widget.semanticBytes),
                    ),
                  ),
                if (!widget.isWeb)
                  _SelectionChildRow(
                    key: ValueKey('onboarding-mod-${widget.language}-speech'),
                    value: sel.speechModel,
                    onChanged: (v) =>
                        widget.onToggleModule?.call(speechModel: v ?? false),
                    title: l10n.downloadSpeechOptionLabel,
                    subtitle: l10n.downloadSpeechOptionDesc(modelName),
                    sizeLabel: l10n.sizeMegabytes(
                      formatDownloadSizeMb(widget.speechBytes),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildManagementCard(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final modules = widget.managedModules;
    final installedCount = modules
        .where((m) => m.isInstalled || m.includedInCorpus)
        .length;
    final subtitle = widget.isInstalled
        ? (modules.isNotEmpty
              ? l10n.settingsLangSummaryInstalled(
                  installedCount,
                  modules.length,
                )
              : l10n.languageCatalogOnlyDesc)
        : '${l10n.settingsLangNotDownloaded} · '
              '${l10n.sizeMegabytes(
                formatDownloadSizeMb(widget.catalogBytes),
              )}';
    final canExpand = widget.isInstalled && modules.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (widget.isInstalled)
                Checkbox(
                  key: ValueKey('settings-lang-check-${widget.language}'),
                  value: widget.isActive,
                  onChanged: widget.isCatalogBusy
                      ? null
                      : (v) => widget.onToggleActive?.call(v ?? false),
                )
              else
                const SizedBox(width: 12),
              Expanded(
                child: InkWell(
                  onTap: canExpand
                      ? () => setState(() => _expanded = !_expanded)
                      : null,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.label,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!widget.isInstalled) ...[
                const SizedBox(width: 8),
                FilledButton.tonal(
                  key: ValueKey('settings-lang-install-${widget.language}'),
                  onPressed:
                      widget.isCatalogBusy ||
                          widget.isCatalogDownloading ||
                          widget.isCatalogExtracting ||
                          widget.isCatalogPreparing ||
                          widget.isCatalogQueued
                      ? null
                      : widget.onInstallCatalog,
                  child: Text(l10n.downloadAction),
                ),
              ] else if (canExpand)
                IconButton(
                  key: ValueKey('settings-lang-expand-${widget.language}'),
                  tooltip: l10n.onboardingCustomizeModules,
                  onPressed: () => setState(() => _expanded = !_expanded),
                  icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                ),
            ],
          ),
          if (widget.isCatalogDownloading ||
              widget.isCatalogExtracting ||
              widget.isCatalogPreparing ||
              widget.isCatalogQueued) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: DownloadProgressBar(
                label: (widget.isCatalogExtracting || widget.isCatalogPreparing)
                    ? null
                    : l10n.downloadingLanguageCatalog(widget.label),
                receivedBytes: widget.catalogReceivedBytes,
                totalBytes: widget.catalogTotalBytes,
                isQueued: widget.isCatalogQueued,
                isExtracting: widget.isCatalogExtracting,
                isPreparing: widget.isCatalogPreparing,
                compact: true,
                onCancel: widget.onCancelCatalog,
                cancelKey: ValueKey('settings-lang-cancel-${widget.language}'),
              ),
            ),
          ],
          if (widget.catalogError != null) ...[
            const SizedBox(height: 8),
            _InlineDownloadError(
              error: widget.catalogError!,
              onRetry: widget.onRetryCatalog,
            ),
          ],
          if (canExpand)
            AnimatedCrossFade(
              duration: const Duration(milliseconds: 200),
              crossFadeState: _expanded
                  ? CrossFadeState.showSecond
                  : CrossFadeState.showFirst,
              firstChild: const SizedBox.shrink(),
              secondChild: Padding(
                padding: const EdgeInsets.only(left: 16, top: 6, bottom: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.poemStats != null &&
                        widget.poemStats!.total > 0 &&
                        widget.poemStats!.downloaded < widget.poemStats!.total)
                      Padding(
                        key: ValueKey(
                          'settings-offline-poems-${widget.language}',
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.menu_book_outlined,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${l10n.poemTextsOfflineStatus(widget.label)}'
                                ' · '
                                '${l10n.offlineAvailableCount(
                                  widget.poemStats!.downloaded,
                                  widget.poemStats!.total,
                                )}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    for (final mod in modules) _ManagedModuleTile(data: mod),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SelectionChildRow extends StatelessWidget {
  const _SelectionChildRow({
    required this.value,
    required this.title,
    required this.subtitle,
    required this.sizeLabel,
    this.onChanged,
    this.enabled = true,
    super.key,
  });

  final bool value;
  final String title;
  final String subtitle;
  final String sizeLabel;
  final ValueChanged<bool?>? onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: enabled ? () => onChanged?.call(!value) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 6, 14, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: value,
              onChanged: enabled ? onChanged : null,
              visualDensity: VisualDensity.compact,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          sizeLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ManagedModuleTile extends StatelessWidget {
  const _ManagedModuleTile({required this.data});

  final ManagedModuleRowData data;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mbLabel = data.sizeBytes == null
        ? null
        : l10n.sizeMegabytes(formatDownloadSizeMb(data.sizeBytes!));
    final statusText = data.includedInCorpus
        ? l10n.moduleIncludedInCorpus
        : (data.isInstalled
              ? l10n.moduleInstalled
              : (mbLabel ?? l10n.settingsLangNotDownloaded));

    return Padding(
      key: data.key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(data.title, style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 1),
                    Text(
                      data.description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      statusText,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: data.isInstalled || data.includedInCorpus
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (data.includedInCorpus)
                const Icon(Icons.check_circle_outline, size: 18)
              else if (data.isInstalled)
                TextButton(
                  onPressed: data.isBusy ? null : data.onRemove,
                  child: Text(l10n.removeModule),
                )
              else if (!data.isDownloading &&
                  !data.isExtracting &&
                  !data.isPreparing &&
                  !data.isQueued)
                FilledButton.tonal(
                  onPressed: data.isBusy ? null : data.onInstall,
                  child: Text(l10n.downloadAction),
                ),
            ],
          ),
          if (data.isDownloading ||
              data.isExtracting ||
              data.isPreparing ||
              data.isQueued) ...[
            const SizedBox(height: 6),
            DownloadProgressBar(
              receivedBytes: data.receivedBytes,
              totalBytes: data.totalBytes,
              isQueued: data.isQueued,
              isExtracting: data.isExtracting,
              isPreparing: data.isPreparing,
              compact: true,
              onCancel: data.onCancel,
              cancelKey: data.cancelKey,
            ),
          ],
          if (data.error != null) ...[
            const SizedBox(height: 6),
            _InlineDownloadError(
              error: data.error!,
              onRetry: data.onRetry,
              retryKey: data.retryKey,
            ),
          ],
        ],
      ),
    );
  }
}

class _InlineDownloadError extends StatelessWidget {
  const _InlineDownloadError({
    required this.error,
    this.onRetry,
    this.retryKey,
  });

  final Object error;
  final VoidCallback? onRetry;
  final Key? retryKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(
            downloadErrorIcon(error),
            size: 16,
            color: scheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              formatDownloadError(l10n, error),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
              ),
            ),
          ),
          if (onRetry != null)
            TextButton(
              key: retryKey,
              style: TextButton.styleFrom(
                foregroundColor: scheme.onErrorContainer,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: onRetry,
              child: Text(l10n.retry),
            ),
        ],
      ),
    );
  }
}
