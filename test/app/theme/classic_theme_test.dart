import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/app/widgets/theme_style_picker.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockOnboardingCubit extends MockCubit<OnboardingState>
    implements OnboardingCubit {}

class _MockResourceRepository extends Mock implements ResourceRepository {}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('MnemeTheme classic & modern', () {
    test('builds modern light and dark themes with brand extension', () {
      final light = MnemeTheme.light();
      final dark = MnemeTheme.dark();

      expect(light.brightness, Brightness.light);
      expect(dark.brightness, Brightness.dark);
      expect(light.extension<MnemeBrandTheme>(), MnemeBrandTheme.modern);
      expect(dark.extension<MnemeBrandTheme>(), MnemeBrandTheme.modern);
      expect(
        (light.cardTheme.shape! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(16),
      );
      expect(
        light.colorScheme.primary,
        MnemeTheme.colorSchemeFor(
          Brightness.light,
          MnemeThemeStyle.modern,
        ).primary,
      );
    });

    test('builds classic light and dark themes with serif headings and bookish '
        'geometry', () {
      final light = MnemeTheme.light(
        poemFontSize: 20,
        style: MnemeThemeStyle.classic,
      );
      final dark = MnemeTheme.dark(
        poemFontSize: 22,
        style: MnemeThemeStyle.classic,
      );

      expect(light.brightness, Brightness.light);
      expect(dark.brightness, Brightness.dark);
      expect(light.colorScheme.primary, const Color(0xFF7A2434));
      expect(light.colorScheme.surface, const Color(0xFFF7F1E3));
      expect(dark.colorScheme.primary, const Color(0xFFE49AA6));
      expect(dark.colorScheme.surface, const Color(0xFF1A1511));

      expect(
        light.extension<MnemeSemanticColors>(),
        MnemeSemanticColors.classicLight,
      );
      expect(
        dark.extension<MnemeSemanticColors>(),
        MnemeSemanticColors.classicDark,
      );
      expect(light.extension<MnemeBrandTheme>(), MnemeBrandTheme.classicLight);
      expect(dark.extension<MnemeBrandTheme>(), MnemeBrandTheme.classicDark);
      expect(light.extension<MnemeTypography>()?.poemFontSize, 20);
      expect(dark.extension<MnemeTypography>()?.poemFontSize, 22);
      expect(
        light.extension<MnemeTypography>()?.poemFontFamily,
        mnemeClassicPoemFontFamily,
      );
      expect(
        dark.extension<MnemeTypography>()?.poemFontFamily,
        mnemeClassicPoemFontFamily,
      );
      expect(
        light.extension<MnemeTypography>()?.poemFontFamilyFallback,
        mnemeClassicFontFallback,
      );

      // Headings use bundled Cormorant Garamond; body and label remain sans.
      expect(
        light.textTheme.displayLarge?.fontFamily,
        mnemeClassicHeadingFontFamily,
      );
      expect(
        light.textTheme.headlineSmall?.fontFamily,
        mnemeClassicHeadingFontFamily,
      );
      expect(
        light.textTheme.titleLarge?.fontFamily,
        mnemeClassicHeadingFontFamily,
      );
      expect(
        light.textTheme.titleSmall?.fontFamily,
        mnemeClassicHeadingFontFamily,
      );
      expect(
        light.textTheme.titleLarge?.fontFamilyFallback,
        mnemeClassicFontFallback,
      );
      expect(
        light.textTheme.bodyMedium?.fontFamily,
        isNot(mnemeClassicHeadingFontFamily),
      );
      expect(
        light.textTheme.labelLarge?.fontFamily,
        isNot(mnemeClassicHeadingFontFamily),
      );

      // Bookish rounded geometry.
      expect(
        (light.cardTheme.shape! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(8),
      );
      expect(
        (light.chipTheme.shape! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(6),
      );
      expect(
        (light.dialogTheme.shape! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(10),
      );
    });

    test('configures floating themed snackBarTheme for all 4 variants', () {
      final variants = <({ThemeData theme, double radius})>[
        (theme: MnemeTheme.light(), radius: 12),
        (theme: MnemeTheme.dark(), radius: 12),
        (
          theme: MnemeTheme.light(style: MnemeThemeStyle.classic),
          radius: 10,
        ),
        (
          theme: MnemeTheme.dark(style: MnemeThemeStyle.classic),
          radius: 10,
        ),
      ];

      for (final (:theme, :radius) in variants) {
        final sb = theme.snackBarTheme;
        final scheme = theme.colorScheme;
        expect(sb.behavior, SnackBarBehavior.floating);
        expect(sb.backgroundColor, scheme.surfaceContainerHigh);
        expect(sb.contentTextStyle?.color, scheme.onSurface);
        expect(sb.actionTextColor, scheme.primary);
        expect(sb.closeIconColor, scheme.onSurfaceVariant);
        expect(sb.elevation, 2);
        final shape = sb.shape! as RoundedRectangleBorder;
        expect(shape.side.color, scheme.outlineVariant);
        expect(shape.borderRadius, BorderRadius.circular(radius));
      }
    });

    test('MnemeTypography copyWith and lerp handle font families', () {
      const modern = MnemeTypography();
      const classic = MnemeTypography(
        poemFontSize: 22,
        poemFontFamily: mnemeClassicPoemFontFamily,
        poemFontFamilyFallback: mnemeClassicFontFallback,
      );

      final copied = modern.copyWith(
        poemFontSize: 20,
        poemFontFamily: mnemeClassicPoemFontFamily,
        poemFontFamilyFallback: mnemeClassicFontFallback,
      );
      expect(copied.poemFontSize, 20);
      expect(copied.poemFontFamily, mnemeClassicPoemFontFamily);
      expect(copied.poemFontFamilyFallback, mnemeClassicFontFallback);

      final unchanged = modern.copyWith();
      expect(unchanged.poemFontSize, modern.poemFontSize);
      expect(unchanged.poemFontFamily, modern.poemFontFamily);
      expect(unchanged.poemFontFamilyFallback, modern.poemFontFamilyFallback);

      final low = modern.lerp(classic, 0.25);
      final high = modern.lerp(classic, 0.75);
      expect(low.poemFontFamily, mnemeSerifFontFamily);
      expect(low.poemFontFamilyFallback, mnemeSerifFontFallback);
      expect(high.poemFontFamily, mnemeClassicPoemFontFamily);
      expect(high.poemFontFamilyFallback, mnemeClassicFontFallback);
      expect(modern.lerp(null, 0.5), same(modern));
    });

    testWidgets('MnemeTypography.poemStyle resolves per theme style', (
      tester,
    ) async {
      late TextStyle modernStyle;
      late TextStyle classicStyle;

      await tester.pumpWidget(
        MaterialApp(
          theme: MnemeTheme.light(),
          home: Builder(
            builder: (context) {
              modernStyle = MnemeTypography.poemStyle(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MnemeTheme.light(style: MnemeThemeStyle.classic),
          home: Builder(
            builder: (context) {
              classicStyle = MnemeTypography.poemStyle(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(modernStyle.fontFamily, mnemeSerifFontFamily);
      expect(classicStyle.fontFamily, mnemeClassicPoemFontFamily);
      expect(classicStyle.fontFamilyFallback, mnemeClassicFontFallback);
    });

    test('MnemeBrandTheme copyWith, lerp, and fallback', () {
      const base = MnemeBrandTheme.modern;
      expect(base.copyWith(), isA<MnemeBrandTheme>());
      expect(base.copyWith().style, MnemeThemeStyle.modern);
      expect(
        base.copyWith().logoBackground,
        MnemeBrandTheme.modern.logoBackground,
      );
      expect(
        base.copyWith().logoForeground,
        MnemeBrandTheme.modern.logoForeground,
      );

      final copied = base.copyWith(
        style: MnemeThemeStyle.classic,
        logoBackground: Colors.red,
        logoForeground: Colors.amber,
      );
      expect(copied.style, MnemeThemeStyle.classic);
      expect(copied.logoBackground, Colors.red);
      expect(copied.logoForeground, Colors.amber);

      final midLow = base.lerp(MnemeBrandTheme.classicLight, 0.25);
      final midHigh = base.lerp(MnemeBrandTheme.classicLight, 0.75);
      expect(midLow.style, MnemeThemeStyle.modern);
      expect(midHigh.style, MnemeThemeStyle.classic);
      expect(base.lerp(null, 0.5), same(base));
    });

    testWidgets('MnemeBrandTheme.of falls back to modern outside themed tree', (
      tester,
    ) async {
      late MnemeBrandTheme resolved;
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            resolved = MnemeBrandTheme.of(context);
            return const SizedBox.shrink();
          },
        ),
      );
      expect(resolved, MnemeBrandTheme.modern);
    });

    testWidgets('MnemeLogo adapts colors from MnemeBrandTheme', (tester) async {
      for (final theme in [
        MnemeTheme.light(),
        MnemeTheme.light(style: MnemeThemeStyle.classic),
        MnemeTheme.dark(style: MnemeThemeStyle.classic),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(body: Center(child: MnemeLogo(size: 32))),
          ),
        );
        expect(find.byType(MnemeLogo), findsOneWidget);
      }

      // Explicit override still works.
      await tester.pumpWidget(
        MaterialApp(
          theme: MnemeTheme.light(style: MnemeThemeStyle.classic),
          home: const Scaffold(
            body: Center(
              child: MnemeLogo(
                backgroundColor: Colors.black,
                foregroundColor: Colors.white,
              ),
            ),
          ),
        ),
      );
      expect(find.byType(MnemeLogo), findsOneWidget);
    });
  });

  group('AppPreferencesCubit themeStyle', () {
    test(
      'defaults to modern, persists classic, and updates equality',
      () async {
        const a = AppPreferencesState(
          themeMode: ThemeMode.light,
          themeStyle: MnemeThemeStyle.classic,
          poemFontSize: 20,
        );
        const b = AppPreferencesState(
          themeMode: ThemeMode.light,
          themeStyle: MnemeThemeStyle.classic,
          poemFontSize: 20,
        );
        const c = AppPreferencesState(
          themeMode: ThemeMode.light,
          poemFontSize: 20,
        );
        expect(a, equals(b));
        expect(a.hashCode, equals(b.hashCode));
        expect(a, isNot(equals(c)));

        final prefs = await SharedPreferences.getInstance();
        final cubit = AppPreferencesCubit(prefs: Future.value(prefs));
        await cubit.load();
        expect(cubit.state.themeStyle, MnemeThemeStyle.modern);

        await cubit.setThemeStyle(MnemeThemeStyle.classic);
        expect(cubit.state.themeStyle, MnemeThemeStyle.classic);
        expect(prefs.getString(AppPreferencesCubit.themeStyleKey), 'classic');

        final reloaded = AppPreferencesCubit(prefs: Future.value(prefs));
        await reloaded.load();
        expect(reloaded.state.themeStyle, MnemeThemeStyle.classic);

        await reloaded.setThemeStyle(MnemeThemeStyle.modern);
        expect(reloaded.state.themeStyle, MnemeThemeStyle.modern);
        expect(prefs.getString(AppPreferencesCubit.themeStyleKey), 'modern');

        await cubit.close();
        await reloaded.close();
      },
    );
  });

  group('ThemeStylePicker', () {
    testWidgets('renders in light and dark modes and switches styles on tap', (
      tester,
    ) async {
      var selected = MnemeThemeStyle.modern;

      Widget buildPicker({required ThemeData theme}) => MaterialApp(
        theme: theme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: ThemeStylePicker(
                  selected: selected,
                  onChanged: (next) => setState(() => selected = next),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildPicker(theme: MnemeTheme.light()));
      expect(find.text('Modern'), findsOneWidget);
      expect(find.text('Classic'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('theme-style-classic')));
      await tester.pump();
      expect(selected, MnemeThemeStyle.classic);

      await tester.pumpWidget(
        buildPicker(theme: MnemeTheme.dark(style: MnemeThemeStyle.classic)),
      );
      await tester.tap(find.byKey(const ValueKey('theme-style-modern')));
      await tester.pump();
      expect(selected, MnemeThemeStyle.modern);
      expect(tester.takeException(), isNull);
    });
  });

  group('OnboardingView & SettingsPage style picker integration', () {
    testWidgets('OnboardingView shows ThemeStylePicker above Select Language '
        'and switches live theme', (tester) async {
      final onboardingCubit = _MockOnboardingCubit();
      whenListen(
        onboardingCubit,
        Stream.value(const OnboardingState.languageSelection()),
        initialState: const OnboardingState.languageSelection(),
      );
      when(() => onboardingCubit.toggleLanguage(any())).thenReturn(null);

      final prefs = await SharedPreferences.getInstance();
      final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
      addTearDown(prefsCubit.close);
      await prefsCubit.load();

      await tester.pumpWidget(
        BlocProvider<AppPreferencesCubit>.value(
          value: prefsCubit,
          child: BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
            builder: (context, prefsState) => MaterialApp(
              theme: MnemeTheme.light(
                poemFontSize: prefsState.poemFontSize,
                style: prefsState.themeStyle,
              ),
              darkTheme: MnemeTheme.dark(
                poemFontSize: prefsState.poemFontSize,
                style: prefsState.themeStyle,
              ),
              themeMode: prefsState.themeMode,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: BlocProvider<OnboardingCubit>.value(
                value: onboardingCubit,
                child: const OnboardingView(),
              ),
            ),
          ),
        ),
      );

      final pickerFinder = find.byType(ThemeStylePicker);
      final selectLanguageFinder = find.text('Select Language');
      expect(pickerFinder, findsOneWidget);
      expect(selectLanguageFinder, findsOneWidget);
      expect(
        tester.getTopLeft(pickerFinder).dy <
            tester.getTopLeft(selectLanguageFinder).dy,
        isTrue,
      );

      await tester.tap(find.byKey(const ValueKey('theme-style-classic')));
      await tester.pumpAndSettle();

      expect(prefsCubit.state.themeStyle, MnemeThemeStyle.classic);
      expect(prefs.getString(AppPreferencesCubit.themeStyleKey), 'classic');
      final scaffoldContext = tester.element(find.byType(Scaffold));
      expect(
        Theme.of(scaffoldContext).colorScheme.primary,
        const Color(0xFF7A2434),
      );
    });

    testWidgets('SettingsPage updates themeStyle via ThemeStylePicker', (
      tester,
    ) async {
      final resources = _MockResourceRepository();
      when(() => resources.states).thenAnswer((_) => const Stream.empty());
      when(() => resources.isModelPresent(any())).thenReturn(false);
      when(() => resources.isLanguageInstalled(any())).thenReturn(false);
      when(
        () => resources.isModulePresent(any(), isModel: any(named: 'isModel')),
      ).thenReturn(false);

      final prefs = await SharedPreferences.getInstance();
      final prefsCubit = AppPreferencesCubit(prefs: Future.value(prefs));
      addTearDown(prefsCubit.close);
      await prefsCubit.load();

      await tester.pumpWidget(
        RepositoryProvider<ResourceRepository>.value(
          value: resources,
          child: BlocProvider<AppPreferencesCubit>.value(
            value: prefsCubit,
            child: BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
              builder: (context, prefsState) => MaterialApp(
                theme: MnemeTheme.light(
                  poemFontSize: prefsState.poemFontSize,
                  style: prefsState.themeStyle,
                ),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SettingsPage(language: 'ru', prefs: prefs),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Theme style'), findsOneWidget);
      final classicCard = find.byKey(const ValueKey('theme-style-classic'));
      await tester.ensureVisible(classicCard);
      await tester.tap(classicCard);
      await tester.pumpAndSettle();

      expect(prefsCubit.state.themeStyle, MnemeThemeStyle.classic);
      expect(prefs.getString(AppPreferencesCubit.themeStyleKey), 'classic');
    });
  });
}
