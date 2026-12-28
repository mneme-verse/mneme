import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/features/search/models/filter_preset.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/widgets/filter_bar.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';

bool _isDesktop(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= 840;

Future<T?> _showAdaptiveFrame<T>({
  required BuildContext context,
  required String title,
  required WidgetBuilder bodyBuilder,
  double maxWidth = 480,
  double maxHeight = 680,
}) {
  if (_isDesktop(context)) {
    return showDialog<T>(
      context: context,
      builder: (dialogContext) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
          child: _DialogFrame(title: title, child: bodyBuilder(dialogContext)),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    clipBehavior: Clip.antiAlias,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
        ),
        child: _DialogFrame(title: title, child: bodyBuilder(sheetContext)),
      ),
    ),
  );
}

class _DialogFrame extends StatelessWidget {
  const _DialogFrame({required this.title, required this.child});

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

/// Result returned from [showFilterPresetEditor].
class FilterPresetEditorResult {
  const FilterPresetEditorResult({
    required this.preset,
    required this.setAsStartup,
  });

  final PoemFilterPreset preset;
  final bool setAsStartup;
}

/// Choice returned by [showSaveFilterChoiceSheet].
enum SaveFilterChoice { updateExisting, saveAsNew }

/// Asks whether to update a modified active preset or save a new preset.
Future<SaveFilterChoice?> showSaveFilterChoiceSheet({
  required BuildContext context,
  required String existingPresetName,
}) {
  final l10n = context.l10n;
  return _showAdaptiveFrame<SaveFilterChoice>(
    context: context,
    title: l10n.filterSave,
    maxWidth: 400,
    maxHeight: 260,
    bodyBuilder: (pickerContext) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          key: const ValueKey('save-preset-update-existing'),
          leading: const Icon(Icons.save_outlined),
          title: Text(l10n.filterUpdatePreset(existingPresetName)),
          onTap: () => Navigator.of(
            pickerContext,
          ).pop(SaveFilterChoice.updateExisting),
        ),
        ListTile(
          key: const ValueKey('save-preset-as-new'),
          leading: const Icon(Icons.bookmark_add_outlined),
          title: Text(l10n.filterSaveAsNew),
          onTap: () => Navigator.of(
            pickerContext,
          ).pop(SaveFilterChoice.saveAsNew),
        ),
        const SizedBox(height: 8),
      ],
    ),
  );
}

/// Opens the full preset editor to create a new preset or edit [existing].
Future<FilterPresetEditorResult?> showFilterPresetEditor({
  required BuildContext context,
  required List<String> activeLanguages,
  required Set<String> existingIds,
  PoemFilterPreset? existing,
  PoemFilterState? initialFilters,
  String initialQuery = '',
  bool isStartup = false,
  bool showStudyStatuses = true,
  bool showOfflineFilter = false,
  bool allowStartupToggle = true,
  String? lockedAuthor,
  Future<List<AuthorListItem>> Function()? loadAuthors,
  Map<String, int> studiedCountByAuthor = const <String, int>{},
}) {
  final l10n = context.l10n;
  final title = existing == null ? l10n.filterPresetNew : l10n.filterPresetEdit;
  return _showAdaptiveFrame<FilterPresetEditorResult>(
    context: context,
    title: title,
    bodyBuilder: (dialogContext) => _FilterPresetEditorBody(
      activeLanguages: activeLanguages,
      existingIds: existingIds,
      existing: existing,
      initialFilters: initialFilters,
      initialQuery: initialQuery,
      isStartup: isStartup,
      showStudyStatuses: showStudyStatuses,
      showOfflineFilter: showOfflineFilter,
      allowStartupToggle: allowStartupToggle,
      lockedAuthor: lockedAuthor,
      loadAuthors: loadAuthors,
      studiedCountByAuthor: studiedCountByAuthor,
    ),
  );
}

class _FilterPresetEditorBody extends StatefulWidget {
  const _FilterPresetEditorBody({
    required this.activeLanguages,
    required this.existingIds,
    required this.initialQuery,
    required this.isStartup,
    required this.showStudyStatuses,
    required this.showOfflineFilter,
    required this.allowStartupToggle,
    required this.studiedCountByAuthor,
    this.existing,
    this.initialFilters,
    this.lockedAuthor,
    this.loadAuthors,
  });

  final List<String> activeLanguages;
  final Set<String> existingIds;
  final PoemFilterPreset? existing;
  final PoemFilterState? initialFilters;
  final String initialQuery;
  final bool isStartup;
  final bool showStudyStatuses;
  final bool showOfflineFilter;
  final bool allowStartupToggle;
  final String? lockedAuthor;
  final Future<List<AuthorListItem>> Function()? loadAuthors;
  final Map<String, int> studiedCountByAuthor;

  @override
  State<_FilterPresetEditorBody> createState() =>
      _FilterPresetEditorBodyState();
}

class _FilterPresetEditorBodyState extends State<_FilterPresetEditorBody> {
  late final TextEditingController _nameController;
  late final TextEditingController _queryController;
  late String _iconKey;
  late PoemFilterState _filters;
  late bool _includeQuery;
  late bool _setAsStartup;
  late bool _scopeToAuthor;
  String? _nameError;
  bool _initializedLocalizedName = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _nameController = TextEditingController(
      text: existing?.customName ?? '',
    );
    final seedQuery = existing?.query ?? widget.initialQuery.trim();
    _queryController = TextEditingController(text: seedQuery);
    _iconKey = existing?.iconKey ?? 'bookmark';
    final rawFilters =
        existing?.filters ?? widget.initialFilters ?? const PoemFilterState();
    _filters = widget.lockedAuthor != null && existing == null
        ? rawFilters.copyWith(clearAuthor: true)
        : rawFilters;
    _includeQuery = existing != null
        ? existing.hasQuery
        : widget.initialQuery.trim().isNotEmpty;
    _setAsStartup = widget.isStartup;
    _scopeToAuthor =
        widget.lockedAuthor != null &&
        existing != null &&
        existing.filters.author == widget.lockedAuthor;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initializedLocalizedName) {
      _initializedLocalizedName = true;
      final existing = widget.existing;
      if (existing != null &&
          (existing.customName == null || existing.customName!.isEmpty)) {
        _nameController.text = existing.resolveLabel(context.l10n);
      }
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _queryController.dispose();
    super.dispose();
  }

  void _save() {
    final trimmedName = _nameController.text.trim();
    if (trimmedName.isEmpty) {
      setState(() => _nameError = context.l10n.filterPresetNameRequired);
      return;
    }
    final existing = widget.existing;
    final nextFilters = widget.lockedAuthor != null
        ? (_scopeToAuthor
              ? _filters.copyWith(author: widget.lockedAuthor)
              : _filters.copyWith(clearAuthor: true))
        : _filters;
    final nextQuery = _includeQuery && _queryController.text.trim().isNotEmpty
        ? _queryController.text.trim()
        : null;

    final String? customName;
    if (existing != null && existing.isBuiltIn) {
      final defaultLabel = existing
          .copyWith(clearCustomName: true)
          .resolveLabel(context.l10n);
      customName = trimmedName == defaultLabel ? null : trimmedName;
    } else {
      customName = trimmedName;
    }

    final preset = existing != null
        ? existing.copyWith(
            customName: customName,
            clearCustomName: customName == null,
            iconKey: _iconKey,
            filters: nextFilters,
            query: nextQuery,
            clearQuery: nextQuery == null,
          )
        : PoemFilterPreset(
            id: generateFilterPresetId(existingIds: widget.existingIds),
            customName: customName,
            iconKey: _iconKey,
            filters: nextFilters,
            query: nextQuery,
          );

    Navigator.of(context).pop(
      FilterPresetEditorResult(preset: preset, setAsStartup: _setAsStartup),
    );
  }

  Future<void> _pickAuthor() async {
    final loader = widget.loadAuthors;
    if (loader == null) return;
    final authors = await loader();
    if (!mounted) return;
    final selected = await showFilterAuthorPicker(
      context: context,
      authors: authors,
      studiedCountByAuthor: widget.studiedCountByAuthor,
      currentAuthor: _filters.author,
    );
    if (selected == null || !mounted) return;
    setState(() {
      _filters = selected.isEmpty
          ? _filters.copyWith(clearAuthor: true)
          : _filters.copyWith(author: selected);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showLang =
        widget.activeLanguages.length > 1 || _filters.language != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('preset-editor-name'),
                  controller: _nameController,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: l10n.filterPresetName,
                    hintText: l10n.filterPresetNameHint,
                    errorText: _nameError,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) {
                    if (_nameError != null) setState(() => _nameError = null);
                  },
                ),
                const SizedBox(height: 14),
                Text(
                  l10n.filterPresetIcon,
                  style: theme.textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final key in filterPresetIconKeys)
                      ChoiceChip(
                        key: ValueKey('preset-icon-$key'),
                        selected: _iconKey == key,
                        showCheckmark: false,
                        padding: const EdgeInsets.all(6),
                        label: Icon(
                          filterPresetIconData(key),
                          size: 20,
                          color: _iconKey == key
                              ? scheme.onPrimaryContainer
                              : scheme.onSurfaceVariant,
                        ),
                        onSelected: (_) => setState(() => _iconKey = key),
                      ),
                  ],
                ),
                if (widget.lockedAuthor != null) ...[
                  const SizedBox(height: 14),
                  Text(
                    l10n.filterPresetScope,
                    style: theme.textTheme.labelLarge,
                  ),
                  const SizedBox(height: 6),
                  SegmentedButton<bool>(
                    key: const ValueKey('preset-editor-scope'),
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment<bool>(
                        value: false,
                        label: Text(l10n.filterPresetScopeAllAuthors),
                      ),
                      ButtonSegment<bool>(
                        value: true,
                        label: Text(
                          l10n.filterPresetScopeAuthor(widget.lockedAuthor!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    selected: {_scopeToAuthor},
                    onSelectionChanged: (sel) =>
                        setState(() => _scopeToAuthor = sel.first),
                  ),
                ],
                const SizedBox(height: 14),
                if (widget.showStudyStatuses) ...[
                  _EditorDropdown<PoemStatusFilter>(
                    key: const ValueKey('preset-editor-status'),
                    label: l10n.filterStatus,
                    value: _filters.status,
                    items: [
                      for (final status in PoemStatusFilter.values)
                        DropdownMenuItem(
                          value: status,
                          child: Text(filterStatusLabel(context, status)),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(
                          () => _filters = _filters.copyWith(status: value),
                        );
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                ],
                if (widget.lockedAuthor == null &&
                    widget.loadAuthors != null) ...[
                  _EditorPickerField(
                    key: const ValueKey('preset-editor-author'),
                    label: l10n.filterAuthor,
                    valueText: _filters.author ?? l10n.filterAllAuthors,
                    onTap: () => unawaited(_pickAuthor()),
                  ),
                  const SizedBox(height: 10),
                ],
                _EditorDropdown<PoemSourceFilter>(
                  key: const ValueKey('preset-editor-source'),
                  label: l10n.filterSource,
                  value: _filters.source,
                  items: [
                    for (final source in PoemSourceFilter.values)
                      DropdownMenuItem(
                        value: source,
                        child: Text(filterSourceLabel(context, source)),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(
                        () => _filters = _filters.copyWith(source: value),
                      );
                    }
                  },
                ),
                if (showLang) ...[
                  const SizedBox(height: 10),
                  _EditorDropdown<String>(
                    key: const ValueKey('preset-editor-language'),
                    label: l10n.filterLanguage,
                    value: _filters.language ?? '',
                    items: [
                      DropdownMenuItem(
                        value: '',
                        child: Text(l10n.allLanguages),
                      ),
                      for (final lang in widget.activeLanguages)
                        DropdownMenuItem(
                          value: lang,
                          child: Text(filterLanguageLabel(context, lang)),
                        ),
                      if (_filters.language != null &&
                          !widget.activeLanguages.contains(_filters.language))
                        DropdownMenuItem(
                          value: _filters.language,
                          child: Text(
                            filterLanguageLabel(context, _filters.language!),
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      setState(() {
                        _filters = value == null || value.isEmpty
                            ? _filters.copyWith(clearLanguage: true)
                            : _filters.copyWith(language: value);
                      });
                    },
                  ),
                ],
                const SizedBox(height: 10),
                _EditorDropdown<PoemLengthFilter>(
                  key: const ValueKey('preset-editor-length'),
                  label: l10n.filterLength,
                  value: _filters.length,
                  items: [
                    for (final length in PoemLengthFilter.values)
                      DropdownMenuItem(
                        value: length,
                        child: Text(filterLengthLabel(context, length)),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(
                        () => _filters = _filters.copyWith(length: value),
                      );
                    }
                  },
                ),
                const SizedBox(height: 10),
                _EditorDropdown<PoemSortOrder>(
                  key: const ValueKey('preset-editor-sort'),
                  label: l10n.filterSort,
                  value: _filters.sort,
                  items: [
                    for (final sort in PoemSortOrder.values)
                      DropdownMenuItem(
                        value: sort,
                        child: Text(filterSortLabel(context, sort)),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _filters = _filters.copyWith(sort: value));
                    }
                  },
                ),
                if (widget.showOfflineFilter || _filters.offlineOnly)
                  SwitchListTile(
                    key: const ValueKey('preset-editor-offline'),
                    contentPadding: EdgeInsets.zero,
                    value: _filters.offlineOnly,
                    title: Text(l10n.filterOfflineOnly),
                    onChanged: (value) => setState(
                      () => _filters = _filters.copyWith(offlineOnly: value),
                    ),
                  ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  key: const ValueKey('preset-editor-include-query'),
                  contentPadding: EdgeInsets.zero,
                  value: _includeQuery,
                  title: Text(l10n.filterPresetIncludeQuery),
                  controlAffinity: ListTileControlAffinity.leading,
                  onChanged: (value) =>
                      setState(() => _includeQuery = value ?? false),
                ),
                if (_includeQuery)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: TextField(
                      key: const ValueKey('preset-editor-query'),
                      controller: _queryController,
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search, size: 18),
                        hintText: l10n.filterPresetQueryHint,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                if (widget.allowStartupToggle)
                  SwitchListTile(
                    key: const ValueKey('preset-editor-startup'),
                    contentPadding: EdgeInsets.zero,
                    value: _setAsStartup,
                    title: Text(l10n.filterPresetStartup),
                    onChanged: (value) => setState(() => _setAsStartup = value),
                  ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.cancel),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const ValueKey('preset-editor-save'),
                onPressed: _save,
                child: Text(l10n.filterSave),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EditorDropdown<T> extends StatelessWidget {
  const _EditorDropdown({
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
    super.key,
  });

  final String label;
  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          isDense: true,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class _EditorPickerField extends StatelessWidget {
  const _EditorPickerField({
    required this.label,
    required this.valueText,
    required this.onTap,
    super.key,
  });

  final String label;
  final String valueText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 4,
          ),
        ),
        child: SizedBox(
          height: 24,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  valueText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              Icon(
                Icons.arrow_drop_down,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Builds a compact human-readable summary of a preset's filters and query.
String summarizeFilterPreset(BuildContext context, PoemFilterPreset preset) {
  final parts = <String>[];
  final f = preset.filters;
  if (f.status != PoemStatusFilter.all) {
    parts.add(filterStatusLabel(context, f.status));
  }
  if (f.author != null) {
    parts.add(f.author!);
  }
  if (f.source != PoemSourceFilter.all) {
    parts.add(filterSourceLabel(context, f.source));
  }
  if (f.language != null) {
    parts.add(filterLanguageLabel(context, f.language!));
  }
  if (f.length != PoemLengthFilter.all) {
    parts.add(filterLengthLabel(context, f.length));
  }
  if (f.sort != PoemSortOrder.defaultOrder) {
    parts.add(filterSortLabel(context, f.sort));
  }
  if (f.offlineOnly) {
    parts.add(context.l10n.filterOfflineOnly);
  }
  if (preset.hasQuery) {
    parts.add('«${preset.query!}»');
  }
  if (parts.isEmpty) {
    return context.l10n.filterStatusAll;
  }
  return parts.join(' · ');
}

/// Controller callbacks for managing presets inside
/// [showManageFilterPresetsDialog].
class FilterPresetManagerCallbacks {
  const FilterPresetManagerCallbacks({
    required this.onSave,
    required this.onDelete,
    required this.onSetHidden,
    required this.onReorder,
    required this.onSetStartup,
    required this.onRestoreDefaults,
  });

  final Future<void> Function(PoemFilterPreset preset, {bool? setAsStartup})
  onSave;
  final Future<void> Function(String id) onDelete;
  final Future<void> Function(String id, {required bool hidden}) onSetHidden;
  final Future<void> Function(int oldIndex, int newIndex) onReorder;
  final Future<void> Function(String? id) onSetStartup;
  final Future<void> Function() onRestoreDefaults;
}

/// Opens the filter presets manager allowing reordering, hiding/showing,
/// editing, deleting, startup pinning, creating, and restoring defaults.
Future<void> showManageFilterPresetsDialog({
  required BuildContext context,
  required List<String> activeLanguages,
  required bool showStudyStatuses,
  required List<PoemFilterPreset> initialPresets,
  required String? initialStartupPresetId,
  required FilterPresetManagerCallbacks callbacks,
  bool showOfflineFilter = false,
  AppPreferencesCubit? prefsCubit,
  Future<List<AuthorListItem>> Function()? loadAuthors,
  Map<String, int> studiedCountByAuthor = const <String, int>{},
}) {
  return _showAdaptiveFrame<void>(
    context: context,
    title: context.l10n.filterPresetsManage,
    maxWidth: 520,
    maxHeight: 640,
    bodyBuilder: (dialogContext) => _ManageFilterPresetsBody(
      activeLanguages: activeLanguages,
      showStudyStatuses: showStudyStatuses,
      showOfflineFilter: showOfflineFilter,
      initialPresets: initialPresets,
      initialStartupPresetId: initialStartupPresetId,
      callbacks: callbacks,
      prefsCubit: prefsCubit,
      loadAuthors: loadAuthors,
      studiedCountByAuthor: studiedCountByAuthor,
    ),
  );
}

class _ManageFilterPresetsBody extends StatefulWidget {
  const _ManageFilterPresetsBody({
    required this.activeLanguages,
    required this.showStudyStatuses,
    required this.showOfflineFilter,
    required this.initialPresets,
    required this.initialStartupPresetId,
    required this.callbacks,
    required this.studiedCountByAuthor,
    this.prefsCubit,
    this.loadAuthors,
  });

  final List<String> activeLanguages;
  final bool showStudyStatuses;
  final bool showOfflineFilter;
  final List<PoemFilterPreset> initialPresets;
  final String? initialStartupPresetId;
  final FilterPresetManagerCallbacks callbacks;
  final AppPreferencesCubit? prefsCubit;
  final Future<List<AuthorListItem>> Function()? loadAuthors;
  final Map<String, int> studiedCountByAuthor;

  @override
  State<_ManageFilterPresetsBody> createState() =>
      _ManageFilterPresetsBodyState();
}

class _ManageFilterPresetsBodyState extends State<_ManageFilterPresetsBody> {
  late List<PoemFilterPreset> _localPresets;
  String? _localStartupId;

  @override
  void initState() {
    super.initState();
    _localPresets = List<PoemFilterPreset>.of(widget.initialPresets);
    _localStartupId = widget.initialStartupPresetId;
  }

  List<PoemFilterPreset> _currentPresets() =>
      widget.prefsCubit?.state.filterPresets ?? _localPresets;

  String? _currentStartupId() =>
      widget.prefsCubit?.state.startupPresetId ?? _localStartupId;

  Future<void> _addNew() async {
    final presets = _currentPresets();
    final result = await showFilterPresetEditor(
      context: context,
      activeLanguages: widget.activeLanguages,
      existingIds: {for (final p in presets) p.id},
      showStudyStatuses: widget.showStudyStatuses,
      showOfflineFilter: widget.showOfflineFilter,
      loadAuthors: widget.loadAuthors,
      studiedCountByAuthor: widget.studiedCountByAuthor,
    );
    if (result == null || !mounted) return;
    await widget.callbacks.onSave(
      result.preset,
      setAsStartup: result.setAsStartup,
    );
    if (widget.prefsCubit == null && mounted) {
      setState(() {
        _localPresets = [..._localPresets, result.preset];
        if (result.setAsStartup) _localStartupId = result.preset.id;
      });
    }
  }

  Future<void> _edit(PoemFilterPreset preset) async {
    final presets = _currentPresets();
    final startupId = _currentStartupId();
    final result = await showFilterPresetEditor(
      context: context,
      activeLanguages: widget.activeLanguages,
      existingIds: {for (final p in presets) p.id},
      existing: preset,
      isStartup: startupId == preset.id,
      showStudyStatuses: widget.showStudyStatuses,
      showOfflineFilter: widget.showOfflineFilter,
      loadAuthors: widget.loadAuthors,
      studiedCountByAuthor: widget.studiedCountByAuthor,
    );
    if (result == null || !mounted) return;
    await widget.callbacks.onSave(
      result.preset,
      setAsStartup: result.setAsStartup,
    );
    if (widget.prefsCubit == null && mounted) {
      setState(() {
        final idx = _localPresets.indexWhere((p) => p.id == result.preset.id);
        if (idx >= 0) _localPresets[idx] = result.preset;
        if (result.setAsStartup) {
          _localStartupId = result.preset.id;
        } else if (_localStartupId == result.preset.id) {
          _localStartupId = null;
        }
      });
    }
  }

  Future<void> _restoreDefaults() async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (confirmContext) => AlertDialog(
        title: Text(l10n.filterPresetRestoreDefaults),
        content: Text(l10n.filterPresetRestoreDefaultsConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(confirmContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('manage-presets-restore-confirm'),
            onPressed: () => Navigator.of(confirmContext).pop(true),
            child: Text(l10n.filterPresetRestoreDefaults),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.callbacks.onRestoreDefaults();
    if (widget.prefsCubit == null && mounted) {
      setState(() {
        final custom = _localPresets.where((p) => !p.isBuiltIn).toList();
        _localPresets = [...kDefaultFilterPresets, ...custom];
        _localStartupId = null;
      });
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.filterPresetDefaultsRestored)),
      );
    }
  }

  Widget _buildContent(
    BuildContext context,
    List<PoemFilterPreset> presets,
    String? startupId,
  ) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Column(
      key: const ValueKey('manage-presets-sheet'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            itemCount: presets.length,
            onReorderItem: (oldIndex, newIndex) {
              unawaited(widget.callbacks.onReorder(oldIndex, newIndex));
              if (widget.prefsCubit == null) {
                setState(() {
                  if (newIndex >= 0 && newIndex < _localPresets.length) {
                    final moved = _localPresets.removeAt(oldIndex);
                    _localPresets.insert(newIndex, moved);
                  }
                });
              }
            },
            itemBuilder: (context, index) {
              final preset = presets[index];
              final isStartup = startupId == preset.id;
              final tags = <String>[
                if (preset.isBuiltIn) l10n.filterPresetBuiltInTag,
                if (preset.hidden) l10n.filterPresetHiddenTag,
                if (isStartup) l10n.filterPresetStartupBadge,
              ];
              final summary = summarizeFilterPreset(context, preset);
              final subtitle = tags.isEmpty
                  ? summary
                  : '$summary · ${tags.join(' · ')}';
              return Opacity(
                key: ValueKey('manage-preset-item-${preset.id}'),
                opacity: preset.hidden ? 0.55 : 1.0,
                child: ListTile(
                  leading: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ReorderableDragStartListener(
                        index: index,
                        child: Icon(
                          Icons.drag_handle,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(filterPresetIconData(preset.iconKey)),
                    ],
                  ),
                  title: Text(
                    preset.resolveLabel(l10n),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!preset.hidden)
                        IconButton(
                          key: ValueKey('manage-preset-startup-${preset.id}'),
                          tooltip: isStartup
                              ? l10n.filterPresetClearStartup
                              : l10n.filterPresetSetStartup,
                          iconSize: 20,
                          color: isStartup ? scheme.primary : null,
                          icon: Icon(
                            isStartup ? Icons.star : Icons.star_outline,
                          ),
                          onPressed: () {
                            final next = isStartup ? null : preset.id;
                            unawaited(widget.callbacks.onSetStartup(next));
                            if (widget.prefsCubit == null) {
                              setState(() => _localStartupId = next);
                            }
                          },
                        ),
                      IconButton(
                        key: ValueKey('manage-preset-edit-${preset.id}'),
                        tooltip: l10n.filterPresetEdit,
                        iconSize: 20,
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () => unawaited(_edit(preset)),
                      ),
                      if (preset.isBuiltIn)
                        IconButton(
                          key: ValueKey(
                            'manage-preset-visibility-${preset.id}',
                          ),
                          tooltip: preset.hidden
                              ? l10n.filterPresetShow
                              : l10n.filterPresetHide,
                          iconSize: 20,
                          icon: Icon(
                            preset.hidden
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () {
                            final nextHidden = !preset.hidden;
                            unawaited(
                              widget.callbacks.onSetHidden(
                                preset.id,
                                hidden: nextHidden,
                              ),
                            );
                            if (widget.prefsCubit == null) {
                              setState(() {
                                _localPresets[index] = preset.copyWith(
                                  hidden: nextHidden,
                                );
                                if (nextHidden &&
                                    _localStartupId == preset.id) {
                                  _localStartupId = null;
                                }
                              });
                            }
                          },
                        )
                      else
                        IconButton(
                          key: ValueKey('manage-preset-delete-${preset.id}'),
                          tooltip: l10n.filterPresetDelete,
                          iconSize: 20,
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () {
                            unawaited(widget.callbacks.onDelete(preset.id));
                            if (widget.prefsCubit == null) {
                              setState(() {
                                _localPresets.removeWhere(
                                  (p) => p.id == preset.id,
                                );
                                if (_localStartupId == preset.id) {
                                  _localStartupId = null;
                                }
                              });
                            }
                          },
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              TextButton.icon(
                key: const ValueKey('manage-presets-restore'),
                onPressed: () => unawaited(_restoreDefaults()),
                icon: const Icon(Icons.restore, size: 18),
                label: Text(l10n.filterPresetRestoreDefaults),
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                key: const ValueKey('manage-presets-add'),
                onPressed: () => unawaited(_addNew()),
                icon: const Icon(Icons.add, size: 18),
                label: Text(l10n.filterPresetNew),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cubit = widget.prefsCubit;
    if (cubit == null) {
      return _buildContent(context, _localPresets, _localStartupId);
    }
    return BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
      bloc: cubit,
      builder: (context, state) => _buildContent(
        context,
        state.filterPresets,
        state.startupPresetId,
      ),
    );
  }
}
