import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart'
    show localizedSpeechModelName;
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/download_manager_cubit.dart';

/// Reads the app-scoped [DownloadManagerCubit] if provided above [context].
DownloadManagerCubit? maybeReadDownloadManager(BuildContext context) {
  try {
    return context.read<DownloadManagerCubit>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// Returns a concise localized title for [task].
String localizedDownloadTaskTitle(AppLocalizations l10n, DownloadTask task) {
  final langLabel = task.language == 'ru'
      ? l10n.languageRussian
      : l10n.languageEnglish;
  return switch (task.kind) {
    DownloadTaskKind.languageCatalog => l10n.languageCatalogTaskTitle(
      langLabel,
    ),
    DownloadTaskKind.fts => l10n.ftsDownloadTaskTitle(langLabel),
    DownloadTaskKind.semantic => l10n.semanticDownloadTaskTitle(langLabel),
    DownloadTaskKind.speechModel => l10n.speechModelDownloadTaskTitle(
      localizedSpeechModelName(l10n, task.modelId ?? ''),
    ),
    DownloadTaskKind.authorPoems => l10n.authorDownloadTaskTitle(
      task.authorName ?? '',
    ),
  };
}

/// Compact AppBar action button displaying aggregate background download
/// progress (hidden when idle). Tapping opens [DownloadsSheet].
class DownloadsActionButton extends StatelessWidget {
  const DownloadsActionButton({super.key});

  @override
  Widget build(BuildContext context) {
    final manager = maybeReadDownloadManager(context);
    if (manager == null) return const SizedBox.shrink();

    return BlocBuilder<DownloadManagerCubit, DownloadManagerState>(
      bloc: manager,
      builder: (context, state) {
        if (!state.hasVisibleTasks) return const SizedBox.shrink();
        final l10n = context.l10n;
        final scheme = Theme.of(context).colorScheme;
        final hasActive = state.hasActiveDownloads;
        final hasError = state.hasFailedDownloads;

        final Widget icon;
        if (hasActive) {
          icon = SizedBox(
            width: 24,
            height: 24,
            child: Stack(
              alignment: Alignment.center,
              children: [
                CircularProgressIndicator(
                  value: state.aggregateProgress,
                  strokeWidth: 2.2,
                  color: hasError ? scheme.error : scheme.primary,
                ),
                Icon(
                  state.hasExtractingTasks
                      ? Icons.unarchive_outlined
                      : Icons.download,
                  size: 13,
                  color: hasError ? scheme.error : scheme.primary,
                ),
              ],
            ),
          );
        } else {
          icon = Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(
                Icons.download_for_offline_outlined,
                color: scheme.error,
              ),
              Positioned(
                right: -1,
                top: -1,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: scheme.error,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ],
          );
        }

        return IconButton(
          key: const ValueKey('global-downloads-button'),
          tooltip: l10n.downloadsTitle,
          onPressed: () => unawaited(showDownloadsSheet(context, manager)),
          icon: icon,
        );
      },
    );
  }
}

/// Opens the unified Material 3 [DownloadsSheet] bottom sheet.
Future<void> showDownloadsSheet(
  BuildContext context, [
  DownloadManagerCubit? manager,
]) {
  final effectiveManager = manager ?? maybeReadDownloadManager(context);
  if (effectiveManager == null) return Future<void>.value();
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => BlocProvider<DownloadManagerCubit>.value(
      value: effectiveManager,
      child: const DownloadsSheet(),
    ),
  );
}

/// Bottom sheet listing all active, queued, and failed downloads with unified
/// progress bars, cancel, retry, and dismiss controls.
class DownloadsSheet extends StatelessWidget {
  const DownloadsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return BlocBuilder<DownloadManagerCubit, DownloadManagerState>(
      builder: (context, state) {
        final manager = context.read<DownloadManagerCubit>();
        final active = state.activeTasks;
        final failed = state.failedTasks;

        return ConstrainedBox(
          key: const ValueKey('downloads-sheet'),
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.72,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.downloadsTitle,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (failed.isNotEmpty)
                      TextButton(
                        key: const ValueKey('downloads-clear-failed'),
                        onPressed: manager.clearFinished,
                        child: Text(l10n.downloadsClearCompleted),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (active.isEmpty && failed.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Text(
                      l10n.downloadsEmpty,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  )
                else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final task in active)
                          _ActiveDownloadTile(
                            key: ValueKey('download-task-${task.id}'),
                            task: task,
                            onCancel: () => manager.cancelTask(task.id),
                          ),
                        for (final task in failed)
                          _FailedDownloadTile(
                            key: ValueKey('download-task-${task.id}'),
                            task: task,
                            onRetry: () =>
                                unawaited(manager.retryTask(task.id)),
                            onDismiss: () => manager.dismissTask(task.id),
                          ),
                      ],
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

class _ActiveDownloadTile extends StatelessWidget {
  const _ActiveDownloadTile({
    required this.task,
    required this.onCancel,
    super.key,
  });

  final DownloadTask task;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final isAuthor = task.kind == DownloadTaskKind.authorPoems;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            localizedDownloadTaskTitle(l10n, task),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          DownloadProgressBar(
            receivedBytes: isAuthor ? 0 : task.receivedBytes,
            totalBytes: isAuthor ? 0 : task.totalBytes,
            progress: isAuthor && task.totalCount > 0
                ? task.completedCount / task.totalCount
                : null,
            detailText: isAuthor && task.totalCount > 0
                ? l10n.downloadingProgress(task.completedCount, task.totalCount)
                : null,
            isQueued: task.isQueued,
            isExtracting: task.isExtracting,
            isPreparing: task.isPreparing,
            compact: true,
            onCancel: onCancel,
            cancelKey: ValueKey('download-cancel-${task.id}'),
          ),
        ],
      ),
    );
  }
}

class _FailedDownloadTile extends StatelessWidget {
  const _FailedDownloadTile({
    required this.task,
    required this.onRetry,
    required this.onDismiss,
    super.key,
  });

  final DownloadTask task;
  final VoidCallback onRetry;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      color: scheme.errorContainer.withValues(alpha: 0.7),
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              downloadErrorIcon(task.error),
              color: scheme.onErrorContainer,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    localizedDownloadTaskTitle(l10n, task),
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    formatDownloadError(l10n, task.error),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: ValueKey('download-retry-${task.id}'),
                      style: TextButton.styleFrom(
                        foregroundColor: scheme.onErrorContainer,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh, size: 16),
                      label: Text(l10n.retry),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: ValueKey('download-dismiss-${task.id}'),
              tooltip: l10n.dismissHintTooltip,
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              onPressed: onDismiss,
              icon: Icon(Icons.close, color: scheme.onErrorContainer),
            ),
          ],
        ),
      ),
    );
  }
}
