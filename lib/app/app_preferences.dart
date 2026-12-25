import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persisted UI preferences shared across the entire app.
@immutable
class AppPreferencesState {
  const AppPreferencesState({
    this.themeMode = ThemeMode.system,
    this.themeStyle = MnemeThemeStyle.modern,
    this.poemFontSize = MnemeTypography.defaultPoemFontSize,
  });

  /// Selected Material theme mode.
  final ThemeMode themeMode;

  /// Selected visual theme style.
  final MnemeThemeStyle themeStyle;

  /// Preferred poem font size in logical pixels (`14..24`).
  final double poemFontSize;

  AppPreferencesState copyWith({
    ThemeMode? themeMode,
    MnemeThemeStyle? themeStyle,
    double? poemFontSize,
  }) {
    return AppPreferencesState(
      themeMode: themeMode ?? this.themeMode,
      themeStyle: themeStyle ?? this.themeStyle,
      poemFontSize: poemFontSize ?? this.poemFontSize,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is AppPreferencesState &&
            other.themeMode == themeMode &&
            other.themeStyle == themeStyle &&
            other.poemFontSize == poemFontSize;
  }

  @override
  int get hashCode => Object.hash(themeMode, themeStyle, poemFontSize);
}

/// Manages persisted appearance settings (`theme_mode`, `theme_style`,
/// `poem_font_size`).
class AppPreferencesCubit extends Cubit<AppPreferencesState> {
  AppPreferencesCubit({Future<SharedPreferences>? prefs})
    : _prefsFuture = prefs ?? SharedPreferences.getInstance(),
      super(const AppPreferencesState());

  /// SharedPreferences key for theme mode (`system`, `light`, `dark`).
  static const String themeModeKey = 'theme_mode';

  /// SharedPreferences key for theme style (`modern`, `classic`).
  static const String themeStyleKey = 'theme_style';

  /// SharedPreferences key for serif poem font size.
  static const String poemFontSizeKey = 'poem_font_size';

  final Future<SharedPreferences> _prefsFuture;

  /// Loads persisted preferences from storage.
  Future<void> load() async {
    final prefs = await _prefsFuture;
    final rawMode = prefs.getString(themeModeKey);
    final rawStyle = prefs.getString(themeStyleKey);
    final rawSize = prefs.getDouble(poemFontSizeKey);
    final mode = switch (rawMode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    final style = switch (rawStyle) {
      'classic' => MnemeThemeStyle.classic,
      _ => MnemeThemeStyle.modern,
    };
    final fontSize = (rawSize ?? MnemeTypography.defaultPoemFontSize).clamp(
      MnemeTypography.minPoemFontSize,
      MnemeTypography.maxPoemFontSize,
    );
    emit(
      AppPreferencesState(
        themeMode: mode,
        themeStyle: style,
        poemFontSize: fontSize,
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
}
