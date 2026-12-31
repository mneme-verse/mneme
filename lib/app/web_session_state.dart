import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Current schema version for serialized web session state.
const int webSessionSchemaVersion = 1;

/// Persisted UI state for the unified home screen.
@immutable
class HomeSessionState {
  const HomeSessionState({
    this.searchQuery = '',
    this.studyOnly = false,
    this.customOnly = false,
    this.authorFilter,
    this.languageFilter,
    this.studyTab = 'due',
    this.statusFilter,
    this.sourceFilter,
    this.lengthFilter,
    this.sortOrder,
    this.offlineOnly = false,
    this.activePresetId,
    this.selectedSearchPoemKey,
    this.selectedSearchChunkId,
    this.selectedStudyChunkId,
    this.selectedStudyPoemKey,
    this.embeddedChunkDisplayMode,
    this.embeddedChunkBeforeContext = 0,
    this.embeddedChunkAfterContext = 0,
  });

  /// Parses [json] defensively, falling back to defaults for invalid fields.
  factory HomeSessionState.fromJson(Map<String, Object?> json) {
    return HomeSessionState(
      searchQuery: _asString(json['searchQuery']) ?? '',
      studyOnly: _asBool(json['studyOnly']) ?? false,
      customOnly: _asBool(json['customOnly']) ?? false,
      authorFilter: _asNullableString(json['authorFilter']),
      languageFilter: _asNullableString(json['languageFilter']),
      studyTab: _asStudyTab(json['studyTab']),
      statusFilter: _asNullableString(json['statusFilter']),
      sourceFilter: _asNullableString(json['sourceFilter']),
      lengthFilter: _asNullableString(json['lengthFilter']),
      sortOrder: _asNullableString(json['sortOrder']),
      offlineOnly: _asBool(json['offlineOnly']) ?? false,
      activePresetId: _asNullableString(json['activePresetId']),
      selectedSearchPoemKey: _asNullableString(json['selectedSearchPoemKey']),
      selectedSearchChunkId: _asInt(json['selectedSearchChunkId']),
      selectedStudyChunkId: _asInt(json['selectedStudyChunkId']),
      selectedStudyPoemKey: _asNullableString(json['selectedStudyPoemKey']),
      embeddedChunkDisplayMode: _asNullableString(
        json['embeddedChunkDisplayMode'],
      ),
      embeddedChunkBeforeContext:
          _asNonNegativeInt(json['embeddedChunkBeforeContext']) ?? 0,
      embeddedChunkAfterContext:
          _asNonNegativeInt(json['embeddedChunkAfterContext']) ?? 0,
    );
  }

  final String searchQuery;
  final bool studyOnly;
  final bool customOnly;
  final String? authorFilter;
  final String? languageFilter;
  final String studyTab;
  final String? statusFilter;
  final String? sourceFilter;
  final String? lengthFilter;
  final String? sortOrder;
  final bool offlineOnly;
  final String? activePresetId;
  final String? selectedSearchPoemKey;
  final int? selectedSearchChunkId;
  final int? selectedStudyChunkId;
  final String? selectedStudyPoemKey;
  final String? embeddedChunkDisplayMode;
  final int embeddedChunkBeforeContext;
  final int embeddedChunkAfterContext;

  HomeSessionState copyWith({
    String? searchQuery,
    bool? studyOnly,
    bool? customOnly,
    Object? authorFilter = _sentinel,
    Object? languageFilter = _sentinel,
    String? studyTab,
    Object? statusFilter = _sentinel,
    Object? sourceFilter = _sentinel,
    Object? lengthFilter = _sentinel,
    Object? sortOrder = _sentinel,
    bool? offlineOnly,
    Object? activePresetId = _sentinel,
    Object? selectedSearchPoemKey = _sentinel,
    Object? selectedSearchChunkId = _sentinel,
    Object? selectedStudyChunkId = _sentinel,
    Object? selectedStudyPoemKey = _sentinel,
    Object? embeddedChunkDisplayMode = _sentinel,
    int? embeddedChunkBeforeContext,
    int? embeddedChunkAfterContext,
  }) {
    return HomeSessionState(
      searchQuery: searchQuery ?? this.searchQuery,
      studyOnly: studyOnly ?? this.studyOnly,
      customOnly: customOnly ?? this.customOnly,
      authorFilter: identical(authorFilter, _sentinel)
          ? this.authorFilter
          : authorFilter as String?,
      languageFilter: identical(languageFilter, _sentinel)
          ? this.languageFilter
          : languageFilter as String?,
      studyTab: studyTab ?? this.studyTab,
      statusFilter: identical(statusFilter, _sentinel)
          ? this.statusFilter
          : statusFilter as String?,
      sourceFilter: identical(sourceFilter, _sentinel)
          ? this.sourceFilter
          : sourceFilter as String?,
      lengthFilter: identical(lengthFilter, _sentinel)
          ? this.lengthFilter
          : lengthFilter as String?,
      sortOrder: identical(sortOrder, _sentinel)
          ? this.sortOrder
          : sortOrder as String?,
      offlineOnly: offlineOnly ?? this.offlineOnly,
      activePresetId: identical(activePresetId, _sentinel)
          ? this.activePresetId
          : activePresetId as String?,
      selectedSearchPoemKey: identical(selectedSearchPoemKey, _sentinel)
          ? this.selectedSearchPoemKey
          : selectedSearchPoemKey as String?,
      selectedSearchChunkId: identical(selectedSearchChunkId, _sentinel)
          ? this.selectedSearchChunkId
          : selectedSearchChunkId as int?,
      selectedStudyChunkId: identical(selectedStudyChunkId, _sentinel)
          ? this.selectedStudyChunkId
          : selectedStudyChunkId as int?,
      selectedStudyPoemKey: identical(selectedStudyPoemKey, _sentinel)
          ? this.selectedStudyPoemKey
          : selectedStudyPoemKey as String?,
      embeddedChunkDisplayMode: identical(embeddedChunkDisplayMode, _sentinel)
          ? this.embeddedChunkDisplayMode
          : embeddedChunkDisplayMode as String?,
      embeddedChunkBeforeContext:
          embeddedChunkBeforeContext ?? this.embeddedChunkBeforeContext,
      embeddedChunkAfterContext:
          embeddedChunkAfterContext ?? this.embeddedChunkAfterContext,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'searchQuery': searchQuery,
    'studyOnly': studyOnly,
    'customOnly': customOnly,
    'authorFilter': authorFilter,
    'languageFilter': languageFilter,
    'studyTab': studyTab,
    if (statusFilter != null) 'statusFilter': statusFilter,
    if (sourceFilter != null) 'sourceFilter': sourceFilter,
    if (lengthFilter != null) 'lengthFilter': lengthFilter,
    if (sortOrder != null) 'sortOrder': sortOrder,
    if (offlineOnly) 'offlineOnly': true,
    if (activePresetId != null) 'activePresetId': activePresetId,
    'selectedSearchPoemKey': selectedSearchPoemKey,
    'selectedSearchChunkId': selectedSearchChunkId,
    'selectedStudyChunkId': selectedStudyChunkId,
    'selectedStudyPoemKey': selectedStudyPoemKey,
    'embeddedChunkDisplayMode': embeddedChunkDisplayMode,
    'embeddedChunkBeforeContext': embeddedChunkBeforeContext,
    'embeddedChunkAfterContext': embeddedChunkAfterContext,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is HomeSessionState &&
            other.searchQuery == searchQuery &&
            other.studyOnly == studyOnly &&
            other.customOnly == customOnly &&
            other.authorFilter == authorFilter &&
            other.languageFilter == languageFilter &&
            other.studyTab == studyTab &&
            other.statusFilter == statusFilter &&
            other.sourceFilter == sourceFilter &&
            other.lengthFilter == lengthFilter &&
            other.sortOrder == sortOrder &&
            other.offlineOnly == offlineOnly &&
            other.activePresetId == activePresetId &&
            other.selectedSearchPoemKey == selectedSearchPoemKey &&
            other.selectedSearchChunkId == selectedSearchChunkId &&
            other.selectedStudyChunkId == selectedStudyChunkId &&
            other.selectedStudyPoemKey == selectedStudyPoemKey &&
            other.embeddedChunkDisplayMode == embeddedChunkDisplayMode &&
            other.embeddedChunkBeforeContext == embeddedChunkBeforeContext &&
            other.embeddedChunkAfterContext == embeddedChunkAfterContext;
  }

  @override
  int get hashCode => Object.hash(
    searchQuery,
    studyOnly,
    customOnly,
    authorFilter,
    languageFilter,
    studyTab,
    statusFilter,
    sourceFilter,
    lengthFilter,
    sortOrder,
    offlineOnly,
    activePresetId,
    selectedSearchPoemKey,
    selectedSearchChunkId,
    selectedStudyChunkId,
    selectedStudyPoemKey,
    embeddedChunkDisplayMode,
    embeddedChunkBeforeContext,
    embeddedChunkAfterContext,
  );
}

/// Serialized representation of a pushed top-level route.
sealed class SavedRouteState {
  const SavedRouteState();

  /// Parses a single route object, returning `null` if unknown or malformed.
  static SavedRouteState? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final json = <String, Object?>{
      for (final entry in raw.entries)
        if (entry.key is String) entry.key! as String: entry.value,
    };
    final type = _asString(json['type']);
    return switch (type) {
      SavedSettingsRoute.routeType => const SavedSettingsRoute(),
      SavedReaderRoute.routeType => SavedReaderRoute.tryFromJson(json),
      SavedChunkReviewRoute.routeType => SavedChunkReviewRoute.tryFromJson(
        json,
      ),
      SavedRecitationRoute.routeType => SavedRecitationRoute.fromJson(json),
      SavedImportPoemRoute.routeType => SavedImportPoemRoute.fromJson(json),
      _ => null,
    };
  }

  Map<String, Object?> toJson();
}

/// Saved state for `SettingsPage`.
@immutable
class SavedSettingsRoute extends SavedRouteState {
  const SavedSettingsRoute();

  static const String routeType = 'settings';

  @override
  Map<String, Object?> toJson() => const <String, Object?>{'type': routeType};

  @override
  bool operator ==(Object other) => other is SavedSettingsRoute;

  @override
  int get hashCode => routeType.hashCode;
}

/// Saved state for `ReaderPage`.
@immutable
class SavedReaderRoute extends SavedRouteState {
  const SavedReaderRoute({
    required this.poemId,
    this.poemKey,
    this.language,
    this.reviewMode = false,
  });

  static const String routeType = 'reader';

  static SavedReaderRoute? tryFromJson(Map<String, Object?> json) {
    final poemId = _asInt(json['poemId']);
    if (poemId == null) return null;
    return SavedReaderRoute(
      poemId: poemId,
      poemKey: _asNullableString(json['poemKey']),
      language: _asNullableString(json['language']),
      reviewMode: _asBool(json['reviewMode']) ?? false,
    );
  }

  final int poemId;
  final String? poemKey;
  final String? language;
  final bool reviewMode;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': routeType,
    'poemId': poemId,
    'poemKey': poemKey,
    'language': language,
    'reviewMode': reviewMode,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SavedReaderRoute &&
            other.poemId == poemId &&
            other.poemKey == poemKey &&
            other.language == language &&
            other.reviewMode == reviewMode;
  }

  @override
  int get hashCode =>
      Object.hash(routeType, poemId, poemKey, language, reviewMode);
}

/// Saved state for full-screen `ChunkReviewPage`.
@immutable
class SavedChunkReviewRoute extends SavedRouteState {
  const SavedChunkReviewRoute({
    required this.chunkIds,
    this.index = 0,
    this.displayMode,
    this.beforeContext = 0,
    this.afterContext = 0,
  });

  static const String routeType = 'chunk_review';

  static SavedChunkReviewRoute? tryFromJson(Map<String, Object?> json) {
    final rawIds = json['chunkIds'];
    if (rawIds is! List<Object?>) return null;
    final ids = <int>[
      for (final item in rawIds) ?_asInt(item),
    ];
    if (ids.isEmpty) return null;
    return SavedChunkReviewRoute(
      chunkIds: List<int>.unmodifiable(ids),
      index: _asNonNegativeInt(json['index']) ?? 0,
      displayMode: _asNullableString(json['displayMode']),
      beforeContext: _asNonNegativeInt(json['beforeContext']) ?? 0,
      afterContext: _asNonNegativeInt(json['afterContext']) ?? 0,
    );
  }

  final List<int> chunkIds;
  final int index;
  final String? displayMode;
  final int beforeContext;
  final int afterContext;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': routeType,
    'chunkIds': chunkIds,
    'index': index,
    'displayMode': displayMode,
    'beforeContext': beforeContext,
    'afterContext': afterContext,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SavedChunkReviewRoute &&
            listEquals(other.chunkIds, chunkIds) &&
            other.index == index &&
            other.displayMode == displayMode &&
            other.beforeContext == beforeContext &&
            other.afterContext == afterContext;
  }

  @override
  int get hashCode => Object.hash(
    routeType,
    Object.hashAll(chunkIds),
    index,
    displayMode,
    beforeContext,
    afterContext,
  );
}

/// Saved state for `RecitationPage`.
@immutable
class SavedRecitationRoute extends SavedRouteState {
  const SavedRecitationRoute({
    this.language,
    this.targetPoemId,
    this.targetPoemKey,
    this.targetLanguage,
    this.startToken,
    this.endToken,
  });

  factory SavedRecitationRoute.fromJson(Map<String, Object?> json) {
    return SavedRecitationRoute(
      language: _asNullableString(json['language']),
      targetPoemId: _asInt(json['targetPoemId']),
      targetPoemKey: _asNullableString(json['targetPoemKey']),
      targetLanguage: _asNullableString(json['targetLanguage']),
      startToken: _asNonNegativeInt(json['startToken']),
      endToken: _asNonNegativeInt(json['endToken']),
    );
  }

  static const String routeType = 'recitation';

  final String? language;
  final int? targetPoemId;
  final String? targetPoemKey;
  final String? targetLanguage;
  final int? startToken;
  final int? endToken;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': routeType,
    'language': language,
    'targetPoemId': targetPoemId,
    'targetPoemKey': targetPoemKey,
    'targetLanguage': targetLanguage,
    'startToken': startToken,
    'endToken': endToken,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SavedRecitationRoute &&
            other.language == language &&
            other.targetPoemId == targetPoemId &&
            other.targetPoemKey == targetPoemKey &&
            other.targetLanguage == targetLanguage &&
            other.startToken == startToken &&
            other.endToken == endToken;
  }

  @override
  int get hashCode => Object.hash(
    routeType,
    language,
    targetPoemId,
    targetPoemKey,
    targetLanguage,
    startToken,
    endToken,
  );
}

/// Saved draft state for `ImportPoemPage`.
@immutable
class SavedImportPoemRoute extends SavedRouteState {
  const SavedImportPoemRoute({
    this.editingPoemKey,
    this.editingPoemId,
    this.editingPoemLanguage,
    this.title = '',
    this.author = '',
    this.year = '',
    this.body = '',
    this.editorMode = 'text',
    this.language = 'ru',
    this.languageManuallySet = false,
    this.addToStudy = true,
    this.sourceUrl,
  });

  factory SavedImportPoemRoute.fromJson(Map<String, Object?> json) {
    final rawMode = _asString(json['editorMode']);
    final rawLang = _asString(json['language']);
    return SavedImportPoemRoute(
      editingPoemKey: _asNullableString(json['editingPoemKey']),
      editingPoemId: _asInt(json['editingPoemId']),
      editingPoemLanguage: _asNullableString(json['editingPoemLanguage']),
      title: _asString(json['title']) ?? '',
      author: _asString(json['author']) ?? '',
      year: _asString(json['year']) ?? '',
      body: _asString(json['body']) ?? '',
      editorMode: rawMode == 'blocks' ? 'blocks' : 'text',
      language: (rawLang != null && rawLang.trim().isNotEmpty)
          ? rawLang.trim()
          : 'ru',
      languageManuallySet: _asBool(json['languageManuallySet']) ?? false,
      addToStudy: _asBool(json['addToStudy']) ?? true,
      sourceUrl: _asNullableString(json['sourceUrl']),
    );
  }

  static const String routeType = 'import';

  final String? editingPoemKey;
  final int? editingPoemId;
  final String? editingPoemLanguage;
  final String title;
  final String author;
  final String year;
  final String body;
  final String editorMode;
  final String language;
  final bool languageManuallySet;
  final bool addToStudy;
  final String? sourceUrl;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': routeType,
    'editingPoemKey': editingPoemKey,
    'editingPoemId': editingPoemId,
    'editingPoemLanguage': editingPoemLanguage,
    'title': title,
    'author': author,
    'year': year,
    'body': body,
    'editorMode': editorMode,
    'language': language,
    'languageManuallySet': languageManuallySet,
    'addToStudy': addToStudy,
    'sourceUrl': sourceUrl,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SavedImportPoemRoute &&
            other.editingPoemKey == editingPoemKey &&
            other.editingPoemId == editingPoemId &&
            other.editingPoemLanguage == editingPoemLanguage &&
            other.title == title &&
            other.author == author &&
            other.year == year &&
            other.body == body &&
            other.editorMode == editorMode &&
            other.language == language &&
            other.languageManuallySet == languageManuallySet &&
            other.addToStudy == addToStudy &&
            other.sourceUrl == sourceUrl;
  }

  @override
  int get hashCode => Object.hash(
    routeType,
    editingPoemKey,
    editingPoemId,
    editingPoemLanguage,
    title,
    author,
    year,
    body,
    editorMode,
    language,
    languageManuallySet,
    addToStudy,
    sourceUrl,
  );
}

/// Complete tab-scoped web session snapshot stored in `sessionStorage`.
@immutable
class WebSessionState {
  const WebSessionState({
    this.schemaVersion = webSessionSchemaVersion,
    this.home = const HomeSessionState(),
    this.routes = const <SavedRouteState>[],
  });

  final int schemaVersion;
  final HomeSessionState home;
  final List<SavedRouteState> routes;

  WebSessionState copyWith({
    HomeSessionState? home,
    List<SavedRouteState>? routes,
  }) {
    return WebSessionState(
      schemaVersion: schemaVersion,
      home: home ?? this.home,
      routes: routes != null
          ? List<SavedRouteState>.unmodifiable(routes)
          : this.routes,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'home': home.toJson(),
    'routes': [for (final route in routes) route.toJson()],
  };

  /// Encodes this snapshot as JSON.
  String encode() => jsonEncode(toJson());

  /// Defensively decodes [raw] JSON, returning `null` if invalid or mismatched.
  static WebSessionState? tryDecode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<Object?, Object?>) return null;
    final version = _asInt(decoded['schemaVersion']);
    if (version != webSessionSchemaVersion) return null;

    final rawHome = decoded['home'];
    final home = rawHome is Map<Object?, Object?>
        ? HomeSessionState.fromJson(<String, Object?>{
            for (final entry in rawHome.entries)
              if (entry.key is String) entry.key! as String: entry.value,
          })
        : const HomeSessionState();

    final rawRoutes = decoded['routes'];
    final routes = <SavedRouteState>[];
    if (rawRoutes is List<Object?>) {
      for (final item in rawRoutes) {
        final parsed = SavedRouteState.tryFromJson(item);
        if (parsed != null) routes.add(parsed);
      }
    }

    return WebSessionState(
      home: home,
      routes: List<SavedRouteState>.unmodifiable(routes),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is WebSessionState &&
            other.schemaVersion == schemaVersion &&
            other.home == home &&
            listEquals(other.routes, routes);
  }

  @override
  int get hashCode => Object.hash(schemaVersion, home, Object.hashAll(routes));
}

const Object _sentinel = Object();

String? _asString(Object? value) => value is String ? value : null;

String? _asNullableString(Object? value) {
  if (value is! String || value.isEmpty) return null;
  return value;
}

bool? _asBool(Object? value) => value is bool ? value : null;

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num && value.isFinite && value == value.roundToDouble()) {
    return value.toInt();
  }
  return null;
}

int? _asNonNegativeInt(Object? value) {
  final parsed = _asInt(value);
  if (parsed == null || parsed < 0) return null;
  return parsed;
}

String _asStudyTab(Object? value) {
  return switch (value) {
    'mistakes' => 'mistakes',
    'unlearned' => 'unlearned',
    _ => 'due',
  };
}
