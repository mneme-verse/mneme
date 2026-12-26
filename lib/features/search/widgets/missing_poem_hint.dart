import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/l10n/l10n.dart';

/// Builds a prefilled [ImportedWorkDraft] using only reliable search context
/// (an active author filter or single/filtered language), never copying the
/// free-text search query into the poem title.
ImportedWorkDraft? buildSearchImportDraft({
  required List<String> activeLanguages,
  String? author,
  String? filterLanguage,
}) {
  final trimmedAuthor = author?.trim() ?? '';
  final resolvedLanguage =
      filterLanguage ??
      (activeLanguages.length == 1 ? activeLanguages.first : null);
  if (trimmedAuthor.isEmpty && resolvedLanguage == null) return null;
  return ImportedWorkDraft(
    author: trimmedAuthor,
    language: resolvedLanguage ?? 'ru',
  );
}

/// Compact pinned footer shown below non-empty search results to explain that
/// missing works may be under copyright and offer manual addition.
class MissingPoemFooterBar extends StatelessWidget {
  const MissingPoemFooterBar({
    required this.onAdd,
    required this.onDismiss,
    super.key,
  });

  final VoidCallback onAdd;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Material(
      key: const ValueKey('search-copyright-footer'),
      color: scheme.surfaceContainerHigh,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.searchCopyrightHintCompact,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  key: const ValueKey('search-copyright-footer-add'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onPressed: onAdd,
                  child: Text(l10n.addPoemAction),
                ),
                IconButton(
                  key: const ValueKey('search-copyright-footer-dismiss'),
                  tooltip: l10n.dismissHintTooltip,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: onDismiss,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Empty-state view shown when a search yields no matches, optionally
/// explaining that copyrighted poems cannot be distributed and offering a
/// manual add button.
class MissingPoemEmptyState extends StatelessWidget {
  const MissingPoemEmptyState({
    required this.onAdd,
    this.onClear,
    this.showCopyrightHint = true,
    super.key,
  });

  final VoidCallback onAdd;
  final VoidCallback? onClear;
  final bool showCopyrightHint;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_off,
                size: 40,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                l10n.noSearchResults,
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              if (showCopyrightHint) ...[
                const SizedBox(height: 8),
                Text(
                  l10n.searchCopyrightHintEmpty,
                  key: const ValueKey('search-copyright-empty-text'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton.tonalIcon(
                  key: const ValueKey('search-copyright-empty-add'),
                  onPressed: onAdd,
                  icon: const Icon(Icons.add),
                  label: Text(l10n.addPoemFullAction),
                ),
              ],
              if (onClear != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: onClear,
                  child: Text(l10n.clearSearch),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
