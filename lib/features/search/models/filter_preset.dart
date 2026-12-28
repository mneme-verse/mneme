import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/l10n/l10n.dart';

/// Built-in filter presets bundled with the app.
enum BuiltInFilterPreset {
  all('builtin_all'),
  recent('builtin_recent'),
  due('builtin_due'),
  mistakes('builtin_mistakes'),
  inStudy('builtin_in_study'),
  my('builtin_my');

  const BuiltInFilterPreset(this.id);

  /// Stable persisted identifier for this built-in preset.
  final String id;

  static BuiltInFilterPreset? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final value in values) {
      if (value.name == raw || value.id == raw) return value;
    }
    return null;
  }
}

/// Curated icon keys selectable for filter presets.
const List<String> filterPresetIconKeys = <String>[
  'library',
  'history',
  'schedule',
  'mistakes',
  'study',
  'person',
  'bookmark',
  'star',
  'filter',
  'search',
  'bolt',
  'timer',
  'translate',
];

/// Resolves a stored icon key to a Material [IconData].
IconData filterPresetIconData(String key) => switch (key) {
  'library' => Icons.menu_book_outlined,
  'history' => Icons.history,
  'schedule' => Icons.schedule_outlined,
  'mistakes' => Icons.error_outline,
  'study' => Icons.school_outlined,
  'person' => Icons.person_outline,
  'bookmark' => Icons.bookmark_outline,
  'star' => Icons.star_outline,
  'filter' => Icons.filter_list,
  'search' => Icons.saved_search,
  'bolt' => Icons.bolt_outlined,
  'timer' => Icons.timelapse_outlined,
  'translate' => Icons.translate,
  _ => Icons.bookmark_outline,
};

/// Default built-in presets shown out of the box.
const List<PoemFilterPreset> kDefaultFilterPresets = <PoemFilterPreset>[
  PoemFilterPreset(
    id: 'builtin_all',
    builtIn: BuiltInFilterPreset.all,
    iconKey: 'library',
    filters: PoemFilterState(),
  ),
  PoemFilterPreset(
    id: 'builtin_recent',
    builtIn: BuiltInFilterPreset.recent,
    iconKey: 'history',
    filters: PoemFilterState(status: PoemStatusFilter.recent),
  ),
  PoemFilterPreset(
    id: 'builtin_due',
    builtIn: BuiltInFilterPreset.due,
    iconKey: 'schedule',
    filters: PoemFilterState(status: PoemStatusFilter.due),
  ),
  PoemFilterPreset(
    id: 'builtin_mistakes',
    builtIn: BuiltInFilterPreset.mistakes,
    iconKey: 'mistakes',
    filters: PoemFilterState(status: PoemStatusFilter.mistakes),
  ),
  PoemFilterPreset(
    id: 'builtin_in_study',
    builtIn: BuiltInFilterPreset.inStudy,
    iconKey: 'study',
    filters: PoemFilterState(status: PoemStatusFilter.inStudy),
  ),
  PoemFilterPreset(
    id: 'builtin_my',
    builtIn: BuiltInFilterPreset.my,
    iconKey: 'person',
    filters: PoemFilterState(source: PoemSourceFilter.my),
  ),
];

/// A predefined or user-defined filter preset with an optional saved query.
@immutable
class PoemFilterPreset {
  const PoemFilterPreset({
    required this.id,
    required this.iconKey,
    required this.filters,
    this.builtIn,
    this.customName,
    this.query,
    this.hidden = false,
  });

  /// Parses [json] defensively, returning `null` if required identity fields
  /// are missing or invalid.
  static PoemFilterPreset? fromJson(Map<Object?, Object?> json) {
    final rawId = json['id'];
    if (rawId is! String || rawId.trim().isEmpty) return null;
    final id = rawId.trim();
    final builtIn = BuiltInFilterPreset.tryParse(
      json['builtIn'] is String ? json['builtIn']! as String : null,
    );
    final rawCustomName = json['customName'];
    final customName =
        rawCustomName is String && rawCustomName.trim().isNotEmpty
        ? rawCustomName.trim()
        : null;
    final rawIconKey = json['iconKey'];
    final iconKey =
        rawIconKey is String && filterPresetIconKeys.contains(rawIconKey)
        ? rawIconKey
        : (builtIn != null ? _defaultIconFor(builtIn) : 'bookmark');
    final rawFilters = json['filters'];
    final filters = rawFilters is Map<Object?, Object?>
        ? PoemFilterState.fromJson(rawFilters)
        : const PoemFilterState();
    final rawQuery = json['query'];
    final query = rawQuery is String && rawQuery.trim().isNotEmpty
        ? rawQuery.trim()
        : null;
    final rawHidden = json['hidden'];
    final hidden = rawHidden is bool && rawHidden;

    return PoemFilterPreset(
      id: id,
      builtIn: builtIn,
      customName: customName,
      iconKey: iconKey,
      filters: filters,
      query: query,
      hidden: hidden,
    );
  }

  static String _defaultIconFor(BuiltInFilterPreset builtIn) =>
      switch (builtIn) {
        BuiltInFilterPreset.all => 'library',
        BuiltInFilterPreset.recent => 'history',
        BuiltInFilterPreset.due => 'schedule',
        BuiltInFilterPreset.mistakes => 'mistakes',
        BuiltInFilterPreset.inStudy => 'study',
        BuiltInFilterPreset.my => 'person',
      };

  final String id;
  final BuiltInFilterPreset? builtIn;
  final String? customName;
  final String iconKey;
  final PoemFilterState filters;
  final String? query;
  final bool hidden;

  /// True for bundled built-in presets (which can be hidden, edited, or
  /// restored).
  bool get isBuiltIn => builtIn != null;

  /// True when this preset stores a non-empty search query.
  bool get hasQuery => query != null && query!.trim().isNotEmpty;

  /// True when this preset filters by study status and therefore requires a
  /// study repository to be meaningful.
  bool get requiresStudy => filters.status != PoemStatusFilter.all;

  /// Whether this preset should appear in the Home preset strip.
  bool isVisibleOnHome({required bool hasStudy}) =>
      !hidden && (hasStudy || !requiresStudy);

  /// Whether this preset should appear in the Author page preset strip.
  bool isVisibleOnAuthorPage({required bool hasStudy}) =>
      !hidden && filters.author == null && (hasStudy || !requiresStudy);

  /// Localized display label, preferring [customName] when set.
  String resolveLabel(AppLocalizations l10n) {
    final override = customName?.trim();
    if (override != null && override.isNotEmpty) return override;
    return switch (builtIn) {
      BuiltInFilterPreset.all => l10n.filterStatusAll,
      BuiltInFilterPreset.recent => l10n.filterStatusRecent,
      BuiltInFilterPreset.due => l10n.studyTabDue,
      BuiltInFilterPreset.mistakes => l10n.studyTabMistakes,
      BuiltInFilterPreset.inStudy => l10n.filterStatusInStudy,
      BuiltInFilterPreset.my => l10n.searchFilterMy,
      null => id,
    };
  }

  /// True when [currentFilters] (and [currentQuery], if this preset defines
  /// one) match this preset under [activeLanguages] and optional
  /// [lockedAuthor].
  bool matches({
    required PoemFilterState currentFilters,
    required String currentQuery,
    required List<String> activeLanguages,
    String? lockedAuthor,
  }) {
    final expectedBase = filters.sanitizeLanguages(activeLanguages);
    final expected = lockedAuthor != null
        ? expectedBase.copyWith(author: lockedAuthor)
        : expectedBase;
    if (currentFilters != expected) return false;
    if (hasQuery && currentQuery.trim() != query!.trim()) return false;
    return true;
  }

  PoemFilterPreset copyWith({
    String? id,
    BuiltInFilterPreset? builtIn,
    bool clearBuiltIn = false,
    String? customName,
    bool clearCustomName = false,
    String? iconKey,
    PoemFilterState? filters,
    String? query,
    bool clearQuery = false,
    bool? hidden,
  }) {
    final nextQuery = clearQuery
        ? null
        : (query != null
              ? (query.trim().isEmpty ? null : query.trim())
              : this.query);
    final nextCustomName = clearCustomName
        ? null
        : (customName != null
              ? (customName.trim().isEmpty ? null : customName.trim())
              : this.customName);
    return PoemFilterPreset(
      id: id ?? this.id,
      builtIn: clearBuiltIn ? null : (builtIn ?? this.builtIn),
      customName: nextCustomName,
      iconKey: iconKey ?? this.iconKey,
      filters: filters ?? this.filters,
      query: nextQuery,
      hidden: hidden ?? this.hidden,
    );
  }

  /// Serializes this preset to a JSON-compatible map.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    if (builtIn != null) 'builtIn': builtIn!.name,
    if (customName != null && customName!.trim().isNotEmpty)
      'customName': customName!.trim(),
    'iconKey': iconKey,
    'filters': filters.toJson(),
    if (query != null && query!.trim().isNotEmpty) 'query': query!.trim(),
    if (hidden) 'hidden': true,
  };

  @override
  bool operator ==(Object other) {
    return other is PoemFilterPreset &&
        other.id == id &&
        other.builtIn == builtIn &&
        other.customName == customName &&
        other.iconKey == iconKey &&
        other.filters == filters &&
        other.query == query &&
        other.hidden == hidden;
  }

  @override
  int get hashCode =>
      Object.hash(id, builtIn, customName, iconKey, filters, query, hidden);
}

/// Deduplicates [stored] presets, preserves order and user customizations, and
/// appends any missing built-in presets. Returns [kDefaultFilterPresets] when
/// [stored] is empty.
List<PoemFilterPreset> mergeStoredFilterPresets(
  List<PoemFilterPreset> stored,
) {
  if (stored.isEmpty) return kDefaultFilterPresets;
  final seen = <String>{};
  final merged = <PoemFilterPreset>[];
  for (final preset in stored) {
    if (seen.add(preset.id)) {
      merged.add(preset);
    }
  }
  for (final builtIn in kDefaultFilterPresets) {
    if (seen.add(builtIn.id)) {
      merged.add(builtIn);
    }
  }
  return List<PoemFilterPreset>.unmodifiable(merged);
}

/// Selects the active matching preset among [presets].
///
/// Prefers a matching preset that defines a saved query when [currentQuery] is
/// non-empty, then [preferredId], then the first match in list order.
PoemFilterPreset? resolveActiveFilterPreset({
  required List<PoemFilterPreset> presets,
  required PoemFilterState currentFilters,
  required String currentQuery,
  required List<String> activeLanguages,
  String? preferredId,
  String? lockedAuthor,
}) {
  final matches = <PoemFilterPreset>[
    for (final preset in presets)
      if (preset.matches(
        currentFilters: currentFilters,
        currentQuery: currentQuery,
        activeLanguages: activeLanguages,
        lockedAuthor: lockedAuthor,
      ))
        preset,
  ];
  if (matches.isEmpty) return null;

  if (currentQuery.trim().isNotEmpty) {
    final queryMatches = matches.where((p) => p.hasQuery).toList();
    if (queryMatches.isNotEmpty) {
      if (preferredId != null) {
        final preferred = queryMatches
            .where((p) => p.id == preferredId)
            .firstOrNull;
        if (preferred != null) return preferred;
      }
      return queryMatches.first;
    }
  }

  if (preferredId != null) {
    final preferred = matches.where((p) => p.id == preferredId).firstOrNull;
    if (preferred != null) return preferred;
  }
  return matches.first;
}

int _presetIdCounter = 0;

/// Generates a unique identifier for a user-created filter preset.
String generateFilterPresetId({
  Set<String> existingIds = const <String>{},
  int? timestampMicros,
}) {
  final micros = timestampMicros ?? DateTime.now().microsecondsSinceEpoch;
  var candidate = 'custom_${micros}_${_presetIdCounter++}';
  while (existingIds.contains(candidate)) {
    candidate = 'custom_${micros}_${_presetIdCounter++}';
  }
  return candidate;
}
