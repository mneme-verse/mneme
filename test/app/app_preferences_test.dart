import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'loads defaults and persists theme, font, language, and policies',
    () async {
      final cubit = AppPreferencesCubit();
      addTearDown(cubit.close);
      await cubit.load();

      expect(cubit.state.themeMode, ThemeMode.system);
      expect(cubit.state.themeStyle, MnemeThemeStyle.modern);
      expect(cubit.state.appLanguage, AppLanguage.system);
      expect(cubit.state.poemFontSize, MnemeTypography.defaultPoemFontSize);

      await cubit.setThemeMode(ThemeMode.dark);
      await cubit.setThemeStyle(MnemeThemeStyle.classic);
      await cubit.setPoemFontSize(20);
      await cubit.setAppLanguage(AppLanguage.russian);
      await cubit.setLastVoiceLanguage('ru');
      await cubit.setAutoDownloadPolicy(AutoDownloadPolicy.off);
      await cubit.setDailyNewChunkLimit(12);
      await cubit.setLeftPaneWidth(420);

      final reloaded = AppPreferencesCubit();
      addTearDown(reloaded.close);
      await reloaded.load();

      expect(reloaded.state.themeMode, ThemeMode.dark);
      expect(reloaded.state.themeStyle, MnemeThemeStyle.classic);
      expect(reloaded.state.poemFontSize, 20);
      expect(reloaded.state.appLanguage, AppLanguage.russian);
      expect(reloaded.state.appLanguage.locale, const Locale('ru'));
      expect(reloaded.state.lastVoiceLanguage, 'ru');
      expect(reloaded.state.autoDownloadPolicy, AutoDownloadPolicy.off);
      expect(reloaded.state.dailyNewChunkLimit, 12);
      expect(reloaded.state.leftPaneWidth, 420);
    },
  );

  test('persists startup preset selection and clears cleanly', () async {
    final cubit = AppPreferencesCubit();
    addTearDown(cubit.close);
    await cubit.load();

    final firstPresetId = cubit.state.filterPresets.first.id;
    await cubit.setStartupPresetId(firstPresetId);
    expect(cubit.state.startupPresetId, firstPresetId);

    final reloaded = AppPreferencesCubit();
    addTearDown(reloaded.close);
    await reloaded.load();
    expect(reloaded.state.startupPresetId, firstPresetId);

    await reloaded.setStartupPresetId(null);
    expect(reloaded.state.startupPresetId, isNull);
  });
}
