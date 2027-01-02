import 'dart:async';
import 'dart:convert';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/search/models/filter_preset.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Policy controlling automatic background downloading of poem shards.
enum AutoDownloadPolicy {
  /// Automatically download on any available network connection.
  always,

  /// Automatically download only on Wi-Fi / unmetered connections.
  wifiOnly,

  /// Never automatically download poem shards.
  off,
}

/// True on Android and iOS (non-web).
bool isMobilePlatform({bool isWeb = kIsWeb, TargetPlatform? platform}) {
  if (isWeb) return false;
  final effective = platform ?? defaultTargetPlatform;
  return effective == TargetPlatform.android || effective == TargetPlatform.iOS;
}

/// Platform default for [AutoDownloadPolicy]: [AutoDownloadPolicy.wifiOnly] on
/// mobile platforms, [AutoDownloadPolicy.always] on desktop and web.
AutoDownloadPolicy defaultAutoDownloadPolicy({
  bool isWeb = kIsWeb,
  TargetPlatform? platform,
}) {
  return isMobilePlatform(isWeb: isWeb, platform: platform)
      ? AutoDownloadPolicy.wifiOnly
      : AutoDownloadPolicy.always;
}

/// Supported UI language override modes.
enum AppLanguage {
  /// Follow the device/browser system locale (falls back to English).
  system,

  /// Force English UI.
  english,

  /// Force Russian UI.
  russian;

  /// Explicit [Locale] override for `MaterialApp`, or `null` for system.
  Locale? get locale => switch (this) {
    AppLanguage.system => null,
    AppLanguage.english => const Locale('en'),
    AppLanguage.russian => const Locale('ru'),
  };
}

/// Persisted UI preferences shared across the entire app.
@immutable
class AppPreferencesState {
  const AppPreferencesState({
    this.themeMode = ThemeMode.system,
    this.themeStyle = MnemeThemeStyle.modern,
    this.poemFontSize = MnemeTypography.defaultPoemFontSize,
    this.appLanguage = AppLanguage.system,
    this.lastVoiceLanguage,
    this.autoDownloadPolicy = AutoDownloadPolicy.always,
    this.cellularAutoDownloadPromptShown = false,
    this.searchCopyrightHintDismissed = false,
    this.searchIndexPromptDismissed = false,
    this.readerScrollOffsets = const <String, double>{},
    this.dailyNewChunkLimit = AppPreferencesCubit.defaultDailyNewChunkLimit,
    this.filterPresets = kDefaultFilterPresets,
    this.startupPresetId,
    this.leftPaneWidth = AppPreferencesCubit.defaultLeftPaneWidth,
    this.studyReminders = const StudyReminderConfig(),
  });

  /// Selected Material theme mode.
  final ThemeMode themeMode;

  /// Selected visual theme style.
  final MnemeThemeStyle themeStyle;

  /// Preferred poem font size in logical pixels (`14..24`).
  final double poemFontSize;

  /// Selected UI language mode (`system` follows device locale).
  final AppLanguage appLanguage;

  /// Last language selected for voice search / recitation.
  final String? lastVoiceLanguage;

  /// Policy governing automatic background poem downloads.
  final AutoDownloadPolicy autoDownloadPolicy;

  /// Whether the one-time cellular Wi-Fi-only SnackBar has already been shown.
  final bool cellularAutoDownloadPromptShown;

  /// Whether the compact copyright hint footer in search has been dismissed.
  final bool searchCopyrightHintDismissed;

  /// Whether the inline first-search index download prompt has been dismissed.
  final bool searchIndexPromptDismissed;

  /// Saved reader scroll offsets keyed by `poemKey` (most recent last).
  final Map<String, double> readerScrollOffsets;

  /// Maximum number of new (never-reviewed) chunks unlocked per day.
  final int dailyNewChunkLimit;

  /// Ordered list of built-in and custom filter presets.
  final List<PoemFilterPreset> filterPresets;

  /// Explicitly pinned startup preset ID, or `null` for smart default.
  final String? startupPresetId;

  /// Preferred width in logical pixels of the two-pane left panel.
  final double leftPaneWidth;

  /// Local Android study reminder schedule and one-time opt-in state.
  final StudyReminderConfig studyReminders;

  AppPreferencesState copyWith({
    ThemeMode? themeMode,
    MnemeThemeStyle? themeStyle,
    double? poemFontSize,
    AppLanguage? appLanguage,
    String? lastVoiceLanguage,
    AutoDownloadPolicy? autoDownloadPolicy,
    bool? cellularAutoDownloadPromptShown,
    bool? searchCopyrightHintDismissed,
    bool? searchIndexPromptDismissed,
    Map<String, double>? readerScrollOffsets,
    int? dailyNewChunkLimit,
    List<PoemFilterPreset>? filterPresets,
    String? startupPresetId,
    bool clearStartupPreset = false,
    double? leftPaneWidth,
    StudyReminderConfig? studyReminders,
  }) {
    return AppPreferencesState(
      themeMode: themeMode ?? this.themeMode,
      themeStyle: themeStyle ?? this.themeStyle,
      poemFontSize: poemFontSize ?? this.poemFontSize,
      appLanguage: appLanguage ?? this.appLanguage,
      lastVoiceLanguage: lastVoiceLanguage ?? this.lastVoiceLanguage,
      autoDownloadPolicy: autoDownloadPolicy ?? this.autoDownloadPolicy,
      cellularAutoDownloadPromptShown:
          cellularAutoDownloadPromptShown ??
          this.cellularAutoDownloadPromptShown,
      searchCopyrightHintDismissed:
          searchCopyrightHintDismissed ?? this.searchCopyrightHintDismissed,
      searchIndexPromptDismissed:
          searchIndexPromptDismissed ?? this.searchIndexPromptDismissed,
      readerScrollOffsets: readerScrollOffsets ?? this.readerScrollOffsets,
      dailyNewChunkLimit: dailyNewChunkLimit ?? this.dailyNewChunkLimit,
      filterPresets: filterPresets ?? this.filterPresets,
      startupPresetId: clearStartupPreset
          ? null
          : (startupPresetId ?? this.startupPresetId),
      leftPaneWidth: leftPaneWidth ?? this.leftPaneWidth,
      studyReminders: studyReminders ?? this.studyReminders,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! AppPreferencesState) return false;
    if (other.readerScrollOffsets.length != readerScrollOffsets.length) {
      return false;
    }
    for (final entry in readerScrollOffsets.entries) {
      if (other.readerScrollOffsets[entry.key] != entry.value) return false;
    }
    if (other.filterPresets.length != filterPresets.length) {
      return false;
    }
    for (var i = 0; i < filterPresets.length; i++) {
      if (other.filterPresets[i] != filterPresets[i]) return false;
    }
    return other.themeMode == themeMode &&
        other.themeStyle == themeStyle &&
        other.poemFontSize == poemFontSize &&
        other.appLanguage == appLanguage &&
        other.lastVoiceLanguage == lastVoiceLanguage &&
        other.autoDownloadPolicy == autoDownloadPolicy &&
        other.cellularAutoDownloadPromptShown ==
            cellularAutoDownloadPromptShown &&
        other.searchCopyrightHintDismissed == searchCopyrightHintDismissed &&
        other.searchIndexPromptDismissed == searchIndexPromptDismissed &&
        other.dailyNewChunkLimit == dailyNewChunkLimit &&
        other.startupPresetId == startupPresetId &&
        other.leftPaneWidth == leftPaneWidth &&
        other.studyReminders == studyReminders;
  }

  @override
  int get hashCode => Object.hash(
    themeMode,
    themeStyle,
    poemFontSize,
    appLanguage,
    lastVoiceLanguage,
    autoDownloadPolicy,
    cellularAutoDownloadPromptShown,
    searchCopyrightHintDismissed,
    searchIndexPromptDismissed,
    Object.hashAllUnordered(
      readerScrollOffsets.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    dailyNewChunkLimit,
    Object.hashAll(filterPresets),
    startupPresetId,
    leftPaneWidth,
    studyReminders,
  );
}

/// Manages persisted appearance and locale settings (`theme_mode`,
/// `theme_style`, `poem_font_size`, `app_locale`, `last_voice_language`,
/// `auto_download_policy`, `cellular_auto_download_prompt_shown`,
/// `search_copyright_hint_dismissed`, `search_index_prompt_dismissed`,
/// `reader_scroll_offsets`, `daily_new_chunk_limit`, `filter_presets`,
/// `startup_preset_id`, `left_pane_width`).
class AppPreferencesCubit extends Cubit<AppPreferencesState> {
  AppPreferencesCubit({
    Future<SharedPreferences>? prefs,
    bool isWeb = kIsWeb,
    TargetPlatform? targetPlatform,
  }) : _prefsFuture = prefs ?? SharedPreferences.getInstance(),
       _isWeb = isWeb,
       _targetPlatform = targetPlatform,
       super(
         AppPreferencesState(
           autoDownloadPolicy: defaultAutoDownloadPolicy(
             isWeb: isWeb,
             platform: targetPlatform,
           ),
         ),
       );

  /// Default number of new chunks unlocked per day.
  static const int defaultDailyNewChunkLimit = 4;

  /// Minimum configurable daily new chunk limit.
  static const int minDailyNewChunkLimit = 1;

  /// Maximum configurable daily new chunk limit.
  static const int maxDailyNewChunkLimit = 20;

  /// SharedPreferences key for theme mode (`system`, `light`, `dark`).
  static const String themeModeKey = 'theme_mode';

  /// SharedPreferences key for theme style (`modern`, `classic`).
  static const String themeStyleKey = 'theme_style';

  /// SharedPreferences key for serif poem font size.
  static const String poemFontSizeKey = 'poem_font_size';

  /// SharedPreferences key for UI language override (`system`, `en`, `ru`).
  static const String appLanguageKey = 'app_locale';

  /// SharedPreferences key for last voice search / recitation language.
  static const String lastVoiceLanguageKey = 'last_voice_language';

  /// SharedPreferences key for [AutoDownloadPolicy] (`always`, `wifi_only`,
  /// `off`).
  static const String autoDownloadPolicyKey = 'auto_download_policy';

  /// SharedPreferences key tracking whether the one-time cellular prompt has
  /// been shown.
  static const String cellularAutoDownloadPromptShownKey =
      'cellular_auto_download_prompt_shown';

  /// SharedPreferences key tracking whether the compact search copyright hint
  /// footer has been dismissed.
  static const String searchCopyrightHintDismissedKey =
      'search_copyright_hint_dismissed';

  /// SharedPreferences key tracking whether the inline first-search index
  /// download prompt has been dismissed.
  static const String searchIndexPromptDismissedKey =
      'search_index_prompt_dismissed';

  /// SharedPreferences key storing per-poem reader scroll offsets as JSON.
  static const String readerScrollOffsetsKey = 'reader_scroll_offsets';

  /// Maximum number of per-poem reader scroll positions retained.
  static const int maxReaderScrollOffsets = 50;

  /// SharedPreferences key for the daily new chunk pacing limit.
  static const String dailyNewChunkLimitKey = 'daily_new_chunk_limit';

  /// SharedPreferences key storing customized filter presets as versioned JSON.
  static const String filterPresetsKey = 'filter_presets';

  /// SharedPreferences key storing the explicitly pinned startup preset ID.
  static const String startupPresetIdKey = 'startup_preset_id';

  /// Default width in logical pixels of the two-pane left panel.
  static const double defaultLeftPaneWidth = 396;

  /// Minimum width in logical pixels of the two-pane left panel.
  static const double minLeftPaneWidth = 280;

  /// Maximum width in logical pixels of the two-pane left panel.
  static const double maxLeftPaneWidth = 720;

  /// SharedPreferences key storing the preferred two-pane left panel width.
  static const String leftPaneWidthKey = 'left_pane_width';

  /// SharedPreferences key storing local Android study reminder settings.
  static const String studyRemindersKey = 'study_reminders_config';

  static const int _filterPresetsSchemaVersion = 1;

  final Future<SharedPreferences> _prefsFuture;
  final bool _isWeb;
  final TargetPlatform? _targetPlatform;

  static Map<String, double> _decodeScrollOffsets(String? raw) {
    if (raw == null || raw.isEmpty) return const <String, double>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return const <String, double>{};
      final result = <String, double>{};
      for (final entry in decoded.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is num && value.isFinite && value >= 0) {
          result[key] = value.toDouble();
        }
      }
      return Map<String, double>.unmodifiable(result);
    } on FormatException {
      return const <String, double>{};
    }
  }

  static List<PoemFilterPreset> _decodeFilterPresets(String? raw) {
    if (raw == null || raw.isEmpty) return kDefaultFilterPresets;
    try {
      final decoded = jsonDecode(raw);
      final List<Object?>? items;
      if (decoded is Map<Object?, Object?>) {
        final nested = decoded['presets'];
        items = nested is List<Object?> ? nested : null;
      } else if (decoded is List<Object?>) {
        items = decoded;
      } else {
        items = null;
      }
      if (items == null) return kDefaultFilterPresets;
      final parsed = <PoemFilterPreset>[];
      for (final item in items) {
        if (item is Map<Object?, Object?>) {
          final preset = PoemFilterPreset.fromJson(item);
          if (preset != null) parsed.add(preset);
        }
      }
      return mergeStoredFilterPresets(parsed);
    } on FormatException {
      return kDefaultFilterPresets;
    }
  }

  static String _encodeFilterPresets(List<PoemFilterPreset> presets) =>
      jsonEncode(<String, Object?>{
        'version': _filterPresetsSchemaVersion,
        'presets': [for (final preset in presets) preset.toJson()],
      });

  /// Loads persisted preferences from storage.
  Future<void> load() async {
    final prefs = await _prefsFuture;
    final rawMode = prefs.getString(themeModeKey);
    final rawStyle = prefs.getString(themeStyleKey);
    final rawSize = prefs.getDouble(poemFontSizeKey);
    final rawLocale = prefs.getString(appLanguageKey);
    final rawVoiceLang = prefs.getString(lastVoiceLanguageKey);
    final rawPolicy = prefs.getString(autoDownloadPolicyKey);
    final promptShown =
        prefs.getBool(cellularAutoDownloadPromptShownKey) ?? false;
    final hintDismissed =
        prefs.getBool(searchCopyrightHintDismissedKey) ?? false;
    final indexPromptDismissed =
        prefs.getBool(searchIndexPromptDismissedKey) ?? false;
    final scrollOffsets = _decodeScrollOffsets(
      prefs.getString(readerScrollOffsetsKey),
    );
    final rawDailyLimit = prefs.getInt(dailyNewChunkLimitKey);
    final presets = _decodeFilterPresets(prefs.getString(filterPresetsKey));
    final rawStartupId = prefs.getString(startupPresetIdKey);
    final startupPresetId =
        rawStartupId != null &&
            rawStartupId.isNotEmpty &&
            presets.any((p) => p.id == rawStartupId && !p.hidden)
        ? rawStartupId
        : null;
    final rawLeftPaneWidth = prefs.getDouble(leftPaneWidthKey);
    final leftPaneWidth =
        (rawLeftPaneWidth != null && rawLeftPaneWidth.isFinite
                ? rawLeftPaneWidth
                : defaultLeftPaneWidth)
            .clamp(minLeftPaneWidth, maxLeftPaneWidth);
    final studyReminders = StudyReminderConfig.decodeJson(
      prefs.getString(studyRemindersKey),
    );
    final mode = switch (rawMode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    final style = switch (rawStyle) {
      'classic' => MnemeThemeStyle.classic,
      _ => MnemeThemeStyle.modern,
    };
    final appLanguage = switch (rawLocale) {
      'en' => AppLanguage.english,
      'ru' => AppLanguage.russian,
      _ => AppLanguage.system,
    };
    final policy = switch (rawPolicy) {
      'always' => AutoDownloadPolicy.always,
      'wifi_only' => AutoDownloadPolicy.wifiOnly,
      'off' => AutoDownloadPolicy.off,
      _ => defaultAutoDownloadPolicy(
        isWeb: _isWeb,
        platform: _targetPlatform,
      ),
    };
    final fontSize = (rawSize ?? MnemeTypography.defaultPoemFontSize).clamp(
      MnemeTypography.minPoemFontSize,
      MnemeTypography.maxPoemFontSize,
    );
    final dailyLimit = (rawDailyLimit ?? defaultDailyNewChunkLimit).clamp(
      minDailyNewChunkLimit,
      maxDailyNewChunkLimit,
    );
    emit(
      AppPreferencesState(
        themeMode: mode,
        themeStyle: style,
        poemFontSize: fontSize,
        appLanguage: appLanguage,
        lastVoiceLanguage: (rawVoiceLang == null || rawVoiceLang.isEmpty)
            ? null
            : rawVoiceLang,
        autoDownloadPolicy: policy,
        cellularAutoDownloadPromptShown: promptShown,
        searchCopyrightHintDismissed: hintDismissed,
        searchIndexPromptDismissed: indexPromptDismissed,
        readerScrollOffsets: scrollOffsets,
        dailyNewChunkLimit: dailyLimit,
        filterPresets: presets,
        startupPresetId: startupPresetId,
        leftPaneWidth: leftPaneWidth,
        studyReminders: studyReminders,
      ),
    );
  }

  /// Updates and persists [themeMode].
  Future<void> setThemeMode(ThemeMode themeMode) async {
    emit(state.copyWith(themeMode: themeMode));
    final prefs = await _prefsFuture;
    final raw = switch (themeMode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    unawaited(prefs.setString(themeModeKey, raw));
  }

  /// Updates and persists [themeStyle].
  Future<void> setThemeStyle(MnemeThemeStyle themeStyle) async {
    emit(state.copyWith(themeStyle: themeStyle));
    final prefs = await _prefsFuture;
    final raw = switch (themeStyle) {
      MnemeThemeStyle.classic => 'classic',
      MnemeThemeStyle.modern => 'modern',
    };
    unawaited(prefs.setString(themeStyleKey, raw));
  }

  /// Clamps, updates, and persists [poemFontSize].
  Future<void> setPoemFontSize(double poemFontSize) async {
    final clamped = poemFontSize.clamp(
      MnemeTypography.minPoemFontSize,
      MnemeTypography.maxPoemFontSize,
    );
    emit(state.copyWith(poemFontSize: clamped));
    final prefs = await _prefsFuture;
    unawaited(prefs.setDouble(poemFontSizeKey, clamped));
  }

  /// Updates and persists [appLanguage].
  Future<void> setAppLanguage(AppLanguage appLanguage) async {
    emit(state.copyWith(appLanguage: appLanguage));
    final prefs = await _prefsFuture;
    final raw = switch (appLanguage) {
      AppLanguage.english => 'en',
      AppLanguage.russian => 'ru',
      AppLanguage.system => 'system',
    };
    unawaited(prefs.setString(appLanguageKey, raw));
  }

  /// Updates and persists `lastVoiceLanguage`.
  Future<void> setLastVoiceLanguage(String language) async {
    final trimmed = language.trim();
    if (trimmed.isEmpty) return;
    emit(state.copyWith(lastVoiceLanguage: trimmed));
    final prefs = await _prefsFuture;
    unawaited(prefs.setString(lastVoiceLanguageKey, trimmed));
  }

  /// Updates and persists [policy].
  Future<void> setAutoDownloadPolicy(AutoDownloadPolicy policy) async {
    emit(state.copyWith(autoDownloadPolicy: policy));
    final prefs = await _prefsFuture;
    final raw = switch (policy) {
      AutoDownloadPolicy.always => 'always',
      AutoDownloadPolicy.wifiOnly => 'wifi_only',
      AutoDownloadPolicy.off => 'off',
    };
    unawaited(prefs.setString(autoDownloadPolicyKey, raw));
  }

  /// Persists that the one-time cellular auto-download notice was shown.
  Future<void> markCellularAutoDownloadPromptShown() async {
    if (!state.cellularAutoDownloadPromptShown) {
      emit(state.copyWith(cellularAutoDownloadPromptShown: true));
    }
    final prefs = await _prefsFuture;
    unawaited(prefs.setBool(cellularAutoDownloadPromptShownKey, true));
  }

  /// Persists that the compact search copyright hint footer was dismissed.
  Future<void> dismissSearchCopyrightHint() async {
    if (!state.searchCopyrightHintDismissed) {
      emit(state.copyWith(searchCopyrightHintDismissed: true));
    }
    final prefs = await _prefsFuture;
    unawaited(prefs.setBool(searchCopyrightHintDismissedKey, true));
  }

  /// Persists that the inline first-search index download prompt was dismissed.
  Future<void> dismissSearchIndexPrompt() async {
    if (!state.searchIndexPromptDismissed) {
      emit(state.copyWith(searchIndexPromptDismissed: true));
    }
    final prefs = await _prefsFuture;
    unawaited(prefs.setBool(searchIndexPromptDismissedKey, true));
  }

  /// Returns the saved scroll offset for [poemKey], or `0` if none is stored.
  double getReaderScrollOffset(String poemKey) =>
      state.readerScrollOffsets[poemKey] ?? 0;

  /// Saves the scroll [offset] for [poemKey] using an LRU cap of
  /// [maxReaderScrollOffsets] entries.
  Future<void> saveReaderScrollOffset(String poemKey, double offset) async {
    if (poemKey.isEmpty || !offset.isFinite) return;
    final updated = Map<String, double>.of(state.readerScrollOffsets)
      ..remove(poemKey);
    if (offset > 0) {
      updated[poemKey] = offset;
      while (updated.length > maxReaderScrollOffsets) {
        updated.remove(updated.keys.first);
      }
    }
    emit(
      state.copyWith(
        readerScrollOffsets: Map<String, double>.unmodifiable(updated),
      ),
    );
    final prefs = await _prefsFuture;
    unawaited(prefs.setString(readerScrollOffsetsKey, jsonEncode(updated)));
  }

  /// Clamps, updates, and persists [limit] for daily new chunk pacing.
  Future<void> setDailyNewChunkLimit(int limit) async {
    final clamped = limit.clamp(
      minDailyNewChunkLimit,
      maxDailyNewChunkLimit,
    );
    emit(state.copyWith(dailyNewChunkLimit: clamped));
    final prefs = await _prefsFuture;
    unawaited(prefs.setInt(dailyNewChunkLimitKey, clamped));
  }

  Future<void> _persistFilterPresets(
    List<PoemFilterPreset> presets, {
    required String? startupPresetId,
  }) async {
    final prefs = await _prefsFuture;
    unawaited(prefs.setString(filterPresetsKey, _encodeFilterPresets(presets)));
    if (startupPresetId == null || startupPresetId.isEmpty) {
      unawaited(prefs.remove(startupPresetIdKey));
    } else {
      unawaited(prefs.setString(startupPresetIdKey, startupPresetId));
    }
  }

  /// Inserts or updates [preset] by `id` and optionally updates the pinned
  /// startup preset.
  Future<void> saveFilterPreset(
    PoemFilterPreset preset, {
    bool? setAsStartup,
  }) async {
    final updated = List<PoemFilterPreset>.of(state.filterPresets);
    final idx = updated.indexWhere((p) => p.id == preset.id);
    if (idx >= 0) {
      updated[idx] = preset;
    } else {
      updated.add(preset);
    }
    var nextStartup = state.startupPresetId;
    if (setAsStartup == true && !preset.hidden) {
      nextStartup = preset.id;
    } else if (setAsStartup == false && nextStartup == preset.id) {
      nextStartup = null;
    } else if (preset.hidden && nextStartup == preset.id) {
      nextStartup = null;
    }
    final frozen = List<PoemFilterPreset>.unmodifiable(updated);
    emit(
      state.copyWith(
        filterPresets: frozen,
        startupPresetId: nextStartup,
        clearStartupPreset: nextStartup == null,
      ),
    );
    await _persistFilterPresets(frozen, startupPresetId: nextStartup);
  }

  /// Removes a custom preset or hides a built-in preset, clearing the startup
  /// pin if it referenced [id].
  Future<void> deleteFilterPreset(String id) async {
    final idx = state.filterPresets.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final target = state.filterPresets[idx];
    final updated = List<PoemFilterPreset>.of(state.filterPresets);
    if (target.isBuiltIn) {
      updated[idx] = target.copyWith(hidden: true);
    } else {
      updated.removeAt(idx);
    }
    final nextStartup = state.startupPresetId == id
        ? null
        : state.startupPresetId;
    final frozen = List<PoemFilterPreset>.unmodifiable(updated);
    emit(
      state.copyWith(
        filterPresets: frozen,
        startupPresetId: nextStartup,
        clearStartupPreset: nextStartup == null,
      ),
    );
    await _persistFilterPresets(frozen, startupPresetId: nextStartup);
  }

  /// Toggles visibility of the preset with [id]. Hiding the pinned startup
  /// preset clears the pin.
  Future<void> setFilterPresetHidden(
    String id, {
    required bool hidden,
  }) async {
    final idx = state.filterPresets.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final updated = List<PoemFilterPreset>.of(state.filterPresets);
    updated[idx] = updated[idx].copyWith(hidden: hidden);
    final nextStartup = hidden && state.startupPresetId == id
        ? null
        : state.startupPresetId;
    final frozen = List<PoemFilterPreset>.unmodifiable(updated);
    emit(
      state.copyWith(
        filterPresets: frozen,
        startupPresetId: nextStartup,
        clearStartupPreset: nextStartup == null,
      ),
    );
    await _persistFilterPresets(frozen, startupPresetId: nextStartup);
  }

  /// Reorders a preset from [oldIndex] to [newIndex] using
  /// `ReorderableListView.onReorderItem` post-removal indexing semantics.
  Future<void> reorderFilterPresets(int oldIndex, int newIndex) async {
    final list = List<PoemFilterPreset>.of(state.filterPresets);
    if (oldIndex < 0 || oldIndex >= list.length) return;
    if (newIndex < 0 || newIndex >= list.length) return;
    if (newIndex == oldIndex) return;
    final moved = list.removeAt(oldIndex);
    list.insert(newIndex, moved);
    final frozen = List<PoemFilterPreset>.unmodifiable(list);
    emit(state.copyWith(filterPresets: frozen));
    await _persistFilterPresets(frozen, startupPresetId: state.startupPresetId);
  }

  /// Pins [id] as the explicit startup preset, or passes `null` to restore
  /// the smart default behavior.
  Future<void> setStartupPresetId(String? id) async {
    final valid =
        id != null &&
            id.isNotEmpty &&
            state.filterPresets.any((p) => p.id == id && !p.hidden)
        ? id
        : null;
    emit(
      state.copyWith(
        startupPresetId: valid,
        clearStartupPreset: valid == null,
      ),
    );
    final prefs = await _prefsFuture;
    if (valid == null) {
      unawaited(prefs.remove(startupPresetIdKey));
    } else {
      unawaited(prefs.setString(startupPresetIdKey, valid));
    }
  }

  /// Restores the bundled built-in presets to their factory order, labels,
  /// icons, and filters while preserving any custom user-created presets.
  Future<void> restoreDefaultFilterPresets() async {
    final customPresets = [
      for (final preset in state.filterPresets)
        if (!preset.isBuiltIn) preset,
    ];
    final restored = List<PoemFilterPreset>.unmodifiable([
      ...kDefaultFilterPresets,
      ...customPresets,
    ]);
    emit(
      state.copyWith(
        filterPresets: restored,
        clearStartupPreset: true,
      ),
    );
    await _persistFilterPresets(restored, startupPresetId: null);
  }

  /// Clamps, updates, and persists [width] for the two-pane left panel.
  Future<void> setLeftPaneWidth(double width) async {
    if (!width.isFinite) return;
    final clamped = width.clamp(minLeftPaneWidth, maxLeftPaneWidth);
    emit(state.copyWith(leftPaneWidth: clamped));
    final prefs = await _prefsFuture;
    unawaited(prefs.setDouble(leftPaneWidthKey, clamped));
  }

  /// Updates and persists local Android study reminder settings.
  Future<void> setStudyReminders(StudyReminderConfig config) async {
    emit(state.copyWith(studyReminders: config));
    final prefs = await _prefsFuture;
    unawaited(prefs.setString(studyRemindersKey, config.encodeJson()));
  }

  /// Marks the one-time reminder opt-in card as dismissed.
  Future<void> dismissReminderPrompt() => setStudyReminders(
    state.studyReminders.copyWith(promptDismissed: true),
  );
}
