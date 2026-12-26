import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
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
    this.dailyNewChunkLimit = AppPreferencesCubit.defaultDailyNewChunkLimit,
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

  /// Maximum number of new (never-reviewed) chunks unlocked per day.
  final int dailyNewChunkLimit;

  AppPreferencesState copyWith({
    ThemeMode? themeMode,
    MnemeThemeStyle? themeStyle,
    double? poemFontSize,
    AppLanguage? appLanguage,
    String? lastVoiceLanguage,
    AutoDownloadPolicy? autoDownloadPolicy,
    bool? cellularAutoDownloadPromptShown,
    bool? searchCopyrightHintDismissed,
    int? dailyNewChunkLimit,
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
      dailyNewChunkLimit: dailyNewChunkLimit ?? this.dailyNewChunkLimit,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is AppPreferencesState &&
            other.themeMode == themeMode &&
            other.themeStyle == themeStyle &&
            other.poemFontSize == poemFontSize &&
            other.appLanguage == appLanguage &&
            other.lastVoiceLanguage == lastVoiceLanguage &&
            other.autoDownloadPolicy == autoDownloadPolicy &&
            other.cellularAutoDownloadPromptShown ==
                cellularAutoDownloadPromptShown &&
            other.searchCopyrightHintDismissed ==
                searchCopyrightHintDismissed &&
            other.dailyNewChunkLimit == dailyNewChunkLimit;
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
    dailyNewChunkLimit,
  );
}

/// Manages persisted appearance and locale settings (`theme_mode`,
/// `theme_style`, `poem_font_size`, `app_locale`, `last_voice_language`,
/// `auto_download_policy`, `cellular_auto_download_prompt_shown`,
/// `search_copyright_hint_dismissed`, `daily_new_chunk_limit`).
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

  /// SharedPreferences key for the daily new chunk pacing limit.
  static const String dailyNewChunkLimitKey = 'daily_new_chunk_limit';

  final Future<SharedPreferences> _prefsFuture;
  final bool _isWeb;
  final TargetPlatform? _targetPlatform;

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
    final rawDailyLimit = prefs.getInt(dailyNewChunkLimitKey);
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
        dailyNewChunkLimit: dailyLimit,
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
}
