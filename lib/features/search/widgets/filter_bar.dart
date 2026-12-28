import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';

/// Always-visible horizontal GitHub-for-Android style filter bar supporting
/// status, searchable author picker, source, language, sort, and reset.
class GitHubFilterBar extends StatelessWidget {
  const GitHubFilterBar({
    required this.filters,
    required this.defaultFilters,
    required this.activeLanguages,
    required this.onChanged,
    this.showAuthorFilter = true,
    this.showStudyStatuses = true,
    this.showOfflineFilter = false,
    this.loadAuthors,
    this.studiedCountByAuthor = const <String, int>{},
    this.onSavePreset,
    super.key,
  });

  final PoemFilterState filters;
  final PoemFilterState defaultFilters;
  final List<String> activeLanguages;
  final ValueChanged<PoemFilterState> onChanged;
  final bool showAuthorFilter;
  final bool showStudyStatuses;
  final bool showOfflineFilter;
  final Future<List<AuthorListItem>> Function()? loadAuthors;
  final Map<String, int> studiedCountByAuthor;
  final VoidCallback? onSavePreset;

  static bool _isDesktop(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 840;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final statusModified = filters.status != defaultFilters.status;
    final authorModified = filters.author != defaultFilters.author;
    final sourceModified = filters.source != defaultFilters.source;
    final langModified = filters.language != defaultFilters.language;
    final lengthModified = filters.length != defaultFilters.length;
    final sortModified = filters.sort != defaultFilters.sort;
    final isModified = filters.isModifiedFrom(defaultFilters);

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: Row(
          children: [
            _FilterDropdownChip(
              key: const ValueKey('filter-chip-status'),
              label: filters.status == PoemStatusFilter.all
                  ? l10n.filterStatus
                  : '${l10n.filterStatus}: '
                        '${filterStatusLabel(context, filters.status)}',
              active: statusModified,
              onPressed: () => _pickStatus(context),
            ),
            if (showAuthorFilter) ...[
              const SizedBox(width: 6),
              _FilterDropdownChip(
                key: const ValueKey('filter-chip-author'),
                label: filters.author == null
                    ? l10n.filterAuthor
                    : '${l10n.filterAuthor}: ${filters.author}',
                active: authorModified,
                onPressed: () => _pickAuthor(context),
              ),
            ],
            const SizedBox(width: 6),
            _FilterDropdownChip(
              key: const ValueKey('filter-chip-source'),
              label: filters.source == PoemSourceFilter.all
                  ? l10n.filterSource
                  : filterSourceLabel(context, filters.source),
              active: sourceModified,
              onPressed: () => _pickSource(context),
            ),
            if (showOfflineFilter || filters.offlineOnly) ...[
              const SizedBox(width: 6),
              _FilterToggleChip(
                key: const ValueKey('filter-chip-offline'),
                label: l10n.filterOffline,
                icon: Icons.offline_pin_outlined,
                active: filters.offlineOnly,
                onPressed: () => onChanged(
                  filters.copyWith(offlineOnly: !filters.offlineOnly),
                ),
              ),
            ],
            if (activeLanguages.length > 1) ...[
              const SizedBox(width: 6),
              _FilterDropdownChip(
                key: const ValueKey('filter-chip-language'),
                label: filters.language == null
                    ? l10n.filterLanguage
                    : filterLanguageLabel(context, filters.language!),
                active: langModified,
                onPressed: () => _pickLanguage(context),
              ),
            ],
            const SizedBox(width: 6),
            _FilterDropdownChip(
              key: const ValueKey('filter-chip-length'),
              label: filters.length == PoemLengthFilter.all
                  ? l10n.filterLength
                  : filterLengthLabel(context, filters.length),
              active: lengthModified,
              onPressed: () => _pickLength(context),
            ),
            const SizedBox(width: 6),
            _FilterDropdownChip(
              key: const ValueKey('filter-chip-sort'),
              label: filters.sort == PoemSortOrder.defaultOrder
                  ? l10n.filterSort
                  : filterSortLabel(context, filters.sort),
              active: sortModified,
              onPressed: () => _pickSort(context),
            ),
            if (isModified) ...[
              const SizedBox(width: 6),
              TextButton.icon(
                key: const ValueKey('filter-chip-reset'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () => onChanged(defaultFilters),
                icon: const Icon(Icons.refresh, size: 16),
                label: Text(l10n.filterReset),
              ),
            ],
            if (onSavePreset != null) ...[
              const SizedBox(width: 4),
              TextButton.icon(
                key: const ValueKey('filter-chip-save'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: onSavePreset,
                icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                label: Text(l10n.filterSave),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<T?> _showPicker<T>({
    required BuildContext context,
    required String title,
    required WidgetBuilder bodyBuilder,
  }) {
    if (_isDesktop(context)) {
      return showDialog<T>(
        context: context,
        builder: (dialogContext) => Dialog(
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400, maxHeight: 520),
            child: _PickerFrame(
              title: title,
              child: bodyBuilder(dialogContext),
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      clipBehavior: Clip.antiAlias,
      builder: (sheetContext) => _PickerFrame(
        title: title,
        child: bodyBuilder(sheetContext),
      ),
    );
  }

  Future<void> _pickOption<T>({
    required BuildContext context,
    required String title,
    required List<({T value, String label, String keySuffix})> options,
    required T current,
    required ValueChanged<T> onSelected,
  }) async {
    final chosen = await _showPicker<T>(
      context: context,
      title: title,
      bodyBuilder: (pickerContext) => ListView(
        shrinkWrap: true,
        children: [
          for (final option in options)
            ListTile(
              key: ValueKey('picker-option-${option.keySuffix}'),
              title: Text(option.label),
              trailing: option.value == current
                  ? Icon(
                      Icons.check,
                      color: Theme.of(pickerContext).colorScheme.primary,
                    )
                  : null,
              selected: option.value == current,
              onTap: () => Navigator.of(pickerContext).pop(option.value),
            ),
        ],
      ),
    );
    if (chosen != null) onSelected(chosen);
  }

  Future<void> _pickStatus(BuildContext context) async {
    final l10n = context.l10n;
    final options = [
      (
        value: PoemStatusFilter.all,
        label: l10n.filterStatusAll,
        keySuffix: 'status-all',
      ),
      if (showStudyStatuses) ...[
        (
          value: PoemStatusFilter.recent,
          label: l10n.filterStatusRecent,
          keySuffix: 'status-recent',
        ),
        (
          value: PoemStatusFilter.inStudy,
          label: l10n.filterStatusInStudy,
          keySuffix: 'status-inStudy',
        ),
        (
          value: PoemStatusFilter.notStarted,
          label: l10n.filterStatusNotStarted,
          keySuffix: 'status-notStarted',
        ),
        (
          value: PoemStatusFilter.due,
          label: l10n.studyTabDue,
          keySuffix: 'status-due',
        ),
        (
          value: PoemStatusFilter.mistakes,
          label: l10n.studyTabMistakes,
          keySuffix: 'status-mistakes',
        ),
        (
          value: PoemStatusFilter.unlearned,
          label: l10n.studyTabUnlearned,
          keySuffix: 'status-unlearned',
        ),
      ],
    ];
    await _pickOption<PoemStatusFilter>(
      context: context,
      title: l10n.filterStatus,
      options: options,
      current: filters.status,
      onSelected: (value) => onChanged(filters.copyWith(status: value)),
    );
  }

  Future<void> _pickSource(BuildContext context) async {
    final l10n = context.l10n;
    await _pickOption<PoemSourceFilter>(
      context: context,
      title: l10n.filterSource,
      options: [
        (
          value: PoemSourceFilter.all,
          label: l10n.filterSourceAll,
          keySuffix: 'source-all',
        ),
        (
          value: PoemSourceFilter.my,
          label: l10n.searchFilterMy,
          keySuffix: 'source-my',
        ),
        (
          value: PoemSourceFilter.library,
          label: l10n.filterSourceLibrary,
          keySuffix: 'source-library',
        ),
      ],
      current: filters.source,
      onSelected: (value) => onChanged(filters.copyWith(source: value)),
    );
  }

  Future<void> _pickLanguage(BuildContext context) async {
    final l10n = context.l10n;
    await _pickOption<String>(
      context: context,
      title: l10n.filterLanguage,
      options: [
        (value: '', label: l10n.allLanguages, keySuffix: 'lang-all'),
        for (final lang in activeLanguages)
          (
            value: lang,
            label: filterLanguageLabel(context, lang),
            keySuffix: 'lang-$lang',
          ),
      ],
      current: filters.language ?? '',
      onSelected: (value) => onChanged(
        value.isEmpty
            ? filters.copyWith(clearLanguage: true)
            : filters.copyWith(language: value),
      ),
    );
  }

  Future<void> _pickLength(BuildContext context) async {
    final l10n = context.l10n;
    await _pickOption<PoemLengthFilter>(
      context: context,
      title: l10n.filterLength,
      options: [
        (
          value: PoemLengthFilter.all,
          label: l10n.filterLengthAll,
          keySuffix: 'length-all',
        ),
        (
          value: PoemLengthFilter.short,
          label: l10n.filterLengthShort,
          keySuffix: 'length-short',
        ),
        (
          value: PoemLengthFilter.medium,
          label: l10n.filterLengthMedium,
          keySuffix: 'length-medium',
        ),
        (
          value: PoemLengthFilter.long,
          label: l10n.filterLengthLong,
          keySuffix: 'length-long',
        ),
      ],
      current: filters.length,
      onSelected: (value) => onChanged(filters.copyWith(length: value)),
    );
  }

  Future<void> _pickSort(BuildContext context) async {
    final l10n = context.l10n;
    await _pickOption<PoemSortOrder>(
      context: context,
      title: l10n.filterSort,
      options: [
        (
          value: PoemSortOrder.defaultOrder,
          label: l10n.sortDefault,
          keySuffix: 'sort-default',
        ),
        (
          value: PoemSortOrder.titleAsc,
          label: l10n.sortTitleAsc,
          keySuffix: 'sort-title',
        ),
        (
          value: PoemSortOrder.yearAsc,
          label: l10n.sortYearAsc,
          keySuffix: 'sort-year',
        ),
        (
          value: PoemSortOrder.studyProgress,
          label: l10n.sortStudyProgress,
          keySuffix: 'sort-progress',
        ),
      ],
      current: filters.sort,
      onSelected: (value) => onChanged(filters.copyWith(sort: value)),
    );
  }

  Future<void> _pickAuthor(BuildContext context) async {
    final loader = loadAuthors;
    if (loader == null) return;
    final authors = await loader();
    if (!context.mounted) return;
    final selected = await showFilterAuthorPicker(
      context: context,
      authors: authors,
      studiedCountByAuthor: studiedCountByAuthor,
      currentAuthor: filters.author,
    );
    if (selected == null) return;
    onChanged(
      selected.isEmpty
          ? filters.copyWith(clearAuthor: true)
          : filters.copyWith(author: selected),
    );
  }
}

/// Opens the searchable author picker adaptively as a dialog on desktop or a
/// bottom sheet on mobile. Returns `''` for "All authors", the selected name,
/// or `null` when dismissed.
Future<String?> showFilterAuthorPicker({
  required BuildContext context,
  required List<AuthorListItem> authors,
  required Map<String, int> studiedCountByAuthor,
  required String? currentAuthor,
}) {
  final isDesktop = MediaQuery.sizeOf(context).width >= 840;
  final title = context.l10n.filterAuthor;
  Widget bodyBuilder(BuildContext pickerContext) => _AuthorPickerBody(
    authors: authors,
    studiedCountByAuthor: studiedCountByAuthor,
    currentAuthor: currentAuthor,
  );
  if (isDesktop) {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400, maxHeight: 520),
          child: _PickerFrame(
            title: title,
            child: bodyBuilder(dialogContext),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    clipBehavior: Clip.antiAlias,
    builder: (sheetContext) => _PickerFrame(
      title: title,
      child: bodyBuilder(sheetContext),
    ),
  );
}

/// Localized display label for [status].
String filterStatusLabel(BuildContext context, PoemStatusFilter status) {
  final l10n = context.l10n;
  return switch (status) {
    PoemStatusFilter.all => l10n.filterStatusAll,
    PoemStatusFilter.recent => l10n.filterStatusRecent,
    PoemStatusFilter.inStudy => l10n.filterStatusInStudy,
    PoemStatusFilter.notStarted => l10n.filterStatusNotStarted,
    PoemStatusFilter.due => l10n.studyTabDue,
    PoemStatusFilter.mistakes => l10n.studyTabMistakes,
    PoemStatusFilter.unlearned => l10n.studyTabUnlearned,
  };
}

/// Localized display label for [source].
String filterSourceLabel(BuildContext context, PoemSourceFilter source) {
  final l10n = context.l10n;
  return switch (source) {
    PoemSourceFilter.all => l10n.filterSourceAll,
    PoemSourceFilter.my => l10n.searchFilterMy,
    PoemSourceFilter.library => l10n.filterSourceLibrary,
  };
}

/// Localized display label for corpus language code [lang].
String filterLanguageLabel(BuildContext context, String lang) {
  final l10n = context.l10n;
  return lang == 'ru' ? l10n.languageRussian : l10n.languageEnglish;
}

/// Localized display label for [length].
String filterLengthLabel(BuildContext context, PoemLengthFilter length) {
  final l10n = context.l10n;
  return switch (length) {
    PoemLengthFilter.all => l10n.filterLengthAll,
    PoemLengthFilter.short => l10n.filterLengthShort,
    PoemLengthFilter.medium => l10n.filterLengthMedium,
    PoemLengthFilter.long => l10n.filterLengthLong,
  };
}

/// Localized display label for [sort].
String filterSortLabel(BuildContext context, PoemSortOrder sort) {
  final l10n = context.l10n;
  return switch (sort) {
    PoemSortOrder.defaultOrder => l10n.sortDefault,
    PoemSortOrder.titleAsc => l10n.sortTitleAsc,
    PoemSortOrder.yearAsc => l10n.sortYearAsc,
    PoemSortOrder.studyProgress => l10n.sortStudyProgress,
  };
}

class _FilterDropdownChip extends StatelessWidget {
  const _FilterDropdownChip({
    required this.label,
    required this.active,
    required this.onPressed,
    super.key,
  });

  final String label;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = active ? scheme.primaryContainer : scheme.surface;
    final fg = active ? scheme.onPrimaryContainer : scheme.onSurface;
    final border = active ? scheme.primary : scheme.outlineVariant;

    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        side: BorderSide(color: border),
        shape: const StadiumBorder(),
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        visualDensity: VisualDensity.compact,
      ),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: fg,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.keyboard_arrow_down, size: 16, color: fg),
        ],
      ),
    );
  }
}

class _FilterToggleChip extends StatelessWidget {
  const _FilterToggleChip({
    required this.label,
    required this.icon,
    required this.active,
    required this.onPressed,
    super.key,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = active ? scheme.primaryContainer : scheme.surface;
    final fg = active ? scheme.onPrimaryContainer : scheme.onSurface;
    final border = active ? scheme.primary : scheme.outlineVariant;

    return Semantics(
      toggled: active,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: fg,
          side: BorderSide(color: border),
          shape: const StadiumBorder(),
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          visualDensity: VisualDensity.compact,
        ),
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 4),
            Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: fg,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PickerFrame extends StatelessWidget {
  const _PickerFrame({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.cancel,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(child: child),
        ],
      ),
    );
  }
}

class _AuthorPickerBody extends StatefulWidget {
  const _AuthorPickerBody({
    required this.authors,
    required this.studiedCountByAuthor,
    required this.currentAuthor,
  });

  final List<AuthorListItem> authors;
  final Map<String, int> studiedCountByAuthor;
  final String? currentAuthor;

  @override
  State<_AuthorPickerBody> createState() => _AuthorPickerBodyState();
}

class _AuthorPickerBodyState extends State<_AuthorPickerBody> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final normalized = normalizeForSearch(_query.trim());

    final filtered = widget.authors.where((item) {
      if (normalized.isEmpty) return true;
      return normalizeForSearch(item.author.name).contains(normalized);
    }).toList();

    final studied =
        [
          for (final item in filtered)
            if ((widget.studiedCountByAuthor[item.author.name] ?? 0) > 0) item,
        ]..sort((a, b) {
          final countCmp = (widget.studiedCountByAuthor[b.author.name] ?? 0)
              .compareTo(widget.studiedCountByAuthor[a.author.name] ?? 0);
          if (countCmp != 0) return countCmp;
          return compareNatural(a.author.name, b.author.name);
        });
    final others = [
      for (final item in filtered)
        if ((widget.studiedCountByAuthor[item.author.name] ?? 0) == 0) item,
    ];

    Widget buildAuthorTile(AuthorListItem item) {
      final name = item.author.name;
      final studiedCount = widget.studiedCountByAuthor[name] ?? 0;
      final selected = widget.currentAuthor == name;
      final subtitle = studiedCount > 0
          ? '${l10n.poemsCount(item.author.poemCount)} · '
                '${l10n.authorStudiedCount(studiedCount)}'
          : l10n.poemsCount(item.author.poemCount);
      return ListTile(
        key: ValueKey('author-picker-item-$name'),
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(subtitle),
        selected: selected,
        trailing: selected ? Icon(Icons.check, color: scheme.primary) : null,
        onTap: () => Navigator.of(context).pop(name),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            key: const ValueKey('author-picker-search'),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: l10n.filterAuthorSearchHint,
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(24),
              ),
            ),
            onChanged: (value) => setState(() => _query = value),
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                key: const ValueKey('author-picker-all'),
                title: Text(l10n.filterAllAuthors),
                selected: widget.currentAuthor == null,
                trailing: widget.currentAuthor == null
                    ? Icon(Icons.check, color: scheme.primary)
                    : null,
                onTap: () => Navigator.of(context).pop(''),
              ),
              if (studied.isNotEmpty) ...[
                _SectionBanner(label: l10n.filterStudiedAuthors),
                for (final item in studied) buildAuthorTile(item),
              ],
              if (others.isNotEmpty) ...[
                _SectionBanner(label: l10n.filterAllAuthors),
                for (final item in others) buildAuthorTile(item),
              ],
              if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    l10n.noAuthorsFound,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionBanner extends StatelessWidget {
  const _SectionBanner({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ColoredBox(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
