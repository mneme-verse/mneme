import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// Deep Ink Indigo seed color for the Modern theme style.
const Color mnemeSeedColor = Color(0xFF253668);

/// Primary serif font family used for poem verses and Classic headings.
const String mnemeSerifFontFamily = 'Georgia';

/// Cross-platform serif fallback stack matching [mnemeSerifFontFamily].
const List<String> mnemeSerifFontFallback = <String>[
  'Noto Serif',
  'Liberation Serif',
  'Times New Roman',
  'serif',
];

/// Display/heading serif font bundled for the Classic theme.
const String mnemeClassicHeadingFontFamily = 'CormorantGaramond';

/// Literary body serif font bundled for poem verses in the Classic theme.
const String mnemeClassicPoemFontFamily = 'EBGaramond';

/// Fallback stack for Classic bundled serif fonts.
const List<String> mnemeClassicFontFallback = <String>[
  mnemeSerifFontFamily,
  ...mnemeSerifFontFallback,
];

/// Visual style orthogonal to [ThemeMode] brightness.
enum MnemeThemeStyle {
  /// Default Material 3 Deep Ink Indigo styling.
  modern,

  /// Bookish burgundy-binding and warm-brass styling with serif headings.
  classic,
}

/// Theme-adaptive brand colors for the Mneme Lyre logo badge.
@immutable
class MnemeBrandTheme extends ThemeExtension<MnemeBrandTheme> {
  const MnemeBrandTheme({
    required this.style,
    required this.logoBackground,
    required this.logoForeground,
  });

  /// Active visual theme style.
  final MnemeThemeStyle style;

  /// Default background fill color of the Mneme Lyre badge.
  final Color logoBackground;

  /// Default foreground fill color of the Mneme Lyre emblem.
  final Color logoForeground;

  /// Brand palette for the Modern theme style.
  static const MnemeBrandTheme modern = MnemeBrandTheme(
    style: MnemeThemeStyle.modern,
    logoBackground: mnemeSeedColor,
    logoForeground: Colors.white,
  );

  /// Brand palette for the Classic light theme style.
  static const MnemeBrandTheme classicLight = MnemeBrandTheme(
    style: MnemeThemeStyle.classic,
    logoBackground: Color(0xFF7A2434),
    logoForeground: Color(0xFFFFF8F0),
  );

  /// Brand palette for the Classic dark theme style.
  static const MnemeBrandTheme classicDark = MnemeBrandTheme(
    style: MnemeThemeStyle.classic,
    logoBackground: Color(0xFF621D2B),
    logoForeground: Color(0xFFF7E7C4),
  );

  /// Returns the [MnemeBrandTheme] attached to the ambient [Theme].
  static MnemeBrandTheme of(BuildContext context) {
    return Theme.of(context).extension<MnemeBrandTheme>() ?? modern;
  }

  @override
  MnemeBrandTheme copyWith({
    MnemeThemeStyle? style,
    Color? logoBackground,
    Color? logoForeground,
  }) {
    return MnemeBrandTheme(
      style: style ?? this.style,
      logoBackground: logoBackground ?? this.logoBackground,
      logoForeground: logoForeground ?? this.logoForeground,
    );
  }

  @override
  MnemeBrandTheme lerp(ThemeExtension<MnemeBrandTheme>? other, double t) {
    if (other is! MnemeBrandTheme) return this;
    return MnemeBrandTheme(
      style: t < 0.5 ? style : other.style,
      logoBackground: Color.lerp(logoBackground, other.logoBackground, t)!,
      logoForeground: Color.lerp(logoForeground, other.logoForeground, t)!,
    );
  }
}

/// WCAG AA semantic feedback colors that adapt to light and dark surfaces.
@immutable
class MnemeSemanticColors extends ThemeExtension<MnemeSemanticColors> {
  const MnemeSemanticColors({
    required this.success,
    required this.onSuccess,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.infoContainer,
    required this.onInfoContainer,
  });

  /// High-contrast green for mastered / correct indicators.
  final Color success;

  /// Foreground color rendered over [success].
  final Color onSuccess;

  /// Tonal container surface for success chips and banners.
  final Color successContainer;

  /// Foreground color rendered over [successContainer].
  final Color onSuccessContainer;

  /// High-contrast amber for skipped / caution indicators.
  final Color warning;

  /// Tonal container surface for caution chips and badges.
  final Color warningContainer;

  /// Foreground color rendered over [warningContainer].
  final Color onWarningContainer;

  /// Tonal container surface for informational and Easy-rating accents.
  final Color infoContainer;

  /// Foreground color rendered over [infoContainer].
  final Color onInfoContainer;

  /// Light theme semantic palette (WCAG AA verified contrast ratios).
  static const MnemeSemanticColors light = MnemeSemanticColors(
    success: Color(0xFF1B6E3A),
    onSuccess: Color(0xFFFFFFFF),
    successContainer: Color(0xFFC8F0D2),
    onSuccessContainer: Color(0xFF0A391B),
    warning: Color(0xFF8A4B08),
    warningContainer: Color(0xFFFFE4BE),
    onWarningContainer: Color(0xFF472400),
    infoContainer: Color(0xFFDBE1FF),
    onInfoContainer: Color(0xFF1B2E63),
  );

  /// Dark theme semantic palette (WCAG AA verified contrast ratios).
  static const MnemeSemanticColors dark = MnemeSemanticColors(
    success: Color(0xFF7ADBA0),
    onSuccess: Color(0xFF003919),
    successContainer: Color(0xFF134D2A),
    onSuccessContainer: Color(0xFFC8F0D2),
    warning: Color(0xFFFFBA68),
    warningContainer: Color(0xFF5C3300),
    onWarningContainer: Color(0xFFFFE4BE),
    infoContainer: Color(0xFF2B3E70),
    onInfoContainer: Color(0xFFDBE1FF),
  );

  /// Classic light theme semantic palette (WCAG AA verified contrast ratios).
  static const MnemeSemanticColors classicLight = MnemeSemanticColors(
    success: Color(0xFF265D3B),
    onSuccess: Color(0xFFFFFDF8),
    successContainer: Color(0xFFD6E8D8),
    onSuccessContainer: Color(0xFF12331E),
    warning: Color(0xFF844E0E),
    warningContainer: Color(0xFFF3D8A8),
    onWarningContainer: Color(0xFF422503),
    infoContainer: Color(0xFFD3E1EE),
    onInfoContainer: Color(0xFF152D47),
  );

  /// Classic dark theme semantic palette (WCAG AA verified contrast ratios).
  static const MnemeSemanticColors classicDark = MnemeSemanticColors(
    success: Color(0xFF8CC99E),
    onSuccess: Color(0xFF0B3318),
    successContainer: Color(0xFF1F472B),
    onSuccessContainer: Color(0xFFD5ECDB),
    warning: Color(0xFFE6BE74),
    warningContainer: Color(0xFF54390C),
    onWarningContainer: Color(0xFFFAE8C5),
    infoContainer: Color(0xFF24415C),
    onInfoContainer: Color(0xFFD8E8F7),
  );

  /// Returns the [MnemeSemanticColors] attached to the ambient [Theme].
  static MnemeSemanticColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<MnemeSemanticColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  MnemeSemanticColors copyWith({
    Color? success,
    Color? onSuccess,
    Color? successContainer,
    Color? onSuccessContainer,
    Color? warning,
    Color? warningContainer,
    Color? onWarningContainer,
    Color? infoContainer,
    Color? onInfoContainer,
  }) {
    return MnemeSemanticColors(
      success: success ?? this.success,
      onSuccess: onSuccess ?? this.onSuccess,
      successContainer: successContainer ?? this.successContainer,
      onSuccessContainer: onSuccessContainer ?? this.onSuccessContainer,
      warning: warning ?? this.warning,
      warningContainer: warningContainer ?? this.warningContainer,
      onWarningContainer: onWarningContainer ?? this.onWarningContainer,
      infoContainer: infoContainer ?? this.infoContainer,
      onInfoContainer: onInfoContainer ?? this.onInfoContainer,
    );
  }

  @override
  MnemeSemanticColors lerp(
    ThemeExtension<MnemeSemanticColors>? other,
    double t,
  ) {
    if (other is! MnemeSemanticColors) return this;
    return MnemeSemanticColors(
      success: Color.lerp(success, other.success, t)!,
      onSuccess: Color.lerp(onSuccess, other.onSuccess, t)!,
      successContainer: Color.lerp(
        successContainer,
        other.successContainer,
        t,
      )!,
      onSuccessContainer: Color.lerp(
        onSuccessContainer,
        other.onSuccessContainer,
        t,
      )!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningContainer: Color.lerp(
        warningContainer,
        other.warningContainer,
        t,
      )!,
      onWarningContainer: Color.lerp(
        onWarningContainer,
        other.onWarningContainer,
        t,
      )!,
      infoContainer: Color.lerp(infoContainer, other.infoContainer, t)!,
      onInfoContainer: Color.lerp(
        onInfoContainer,
        other.onInfoContainer,
        t,
      )!,
    );
  }
}

/// Configurable serif typography settings for poem reading and recitation.
@immutable
class MnemeTypography extends ThemeExtension<MnemeTypography> {
  const MnemeTypography({
    this.poemFontSize = defaultPoemFontSize,
    this.poemFontFamily = mnemeSerifFontFamily,
    this.poemFontFamilyFallback = mnemeSerifFontFallback,
  });

  /// Default reading size in logical pixels.
  static const double defaultPoemFontSize = 18;

  /// Minimum user-selectable reading size.
  static const double minPoemFontSize = 14;

  /// Maximum user-selectable reading size.
  static const double maxPoemFontSize = 24;

  /// Preferred poem font size configured by the user.
  final double poemFontSize;

  /// Serif font family used for poem verses.
  final String poemFontFamily;

  /// Fallback serif font stack used when [poemFontFamily] lacks a glyph.
  final List<String> poemFontFamilyFallback;

  /// Returns the [MnemeTypography] extension attached to [context].
  // ignore: prefer_constructors_over_static_methods -- ThemeExtension.of convention
  static MnemeTypography of(BuildContext context) {
    return Theme.of(context).extension<MnemeTypography>() ??
        const MnemeTypography();
  }

  /// Resolves the serif [TextStyle] used for poem verses.
  static TextStyle poemStyle(BuildContext context, {double? fontSize}) {
    final theme = Theme.of(context);
    final typography = of(context);
    final resolvedSize = fontSize ?? typography.poemFontSize;
    return TextStyle(
      fontFamily: typography.poemFontFamily,
      fontFamilyFallback: typography.poemFontFamilyFallback,
      fontSize: resolvedSize,
      height: 1.65,
      color: theme.colorScheme.onSurface,
    );
  }

  @override
  MnemeTypography copyWith({
    double? poemFontSize,
    String? poemFontFamily,
    List<String>? poemFontFamilyFallback,
  }) {
    return MnemeTypography(
      poemFontSize: poemFontSize ?? this.poemFontSize,
      poemFontFamily: poemFontFamily ?? this.poemFontFamily,
      poemFontFamilyFallback:
          poemFontFamilyFallback ?? this.poemFontFamilyFallback,
    );
  }

  @override
  MnemeTypography lerp(ThemeExtension<MnemeTypography>? other, double t) {
    if (other is! MnemeTypography) return this;
    return MnemeTypography(
      poemFontSize: lerpDouble(poemFontSize, other.poemFontSize, t)!,
      poemFontFamily: t < 0.5 ? poemFontFamily : other.poemFontFamily,
      poemFontFamilyFallback: t < 0.5
          ? poemFontFamilyFallback
          : other.poemFontFamilyFallback,
    );
  }
}

const ColorScheme _classicLightColorScheme = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF7A2434),
  onPrimary: Color(0xFFFFF8F0),
  primaryContainer: Color(0xFFF2D4D9),
  onPrimaryContainer: Color(0xFF3D0B16),
  secondary: Color(0xFF7A5A24),
  onSecondary: Color(0xFFFFF9F0),
  secondaryContainer: Color(0xFFEFE0C0),
  onSecondaryContainer: Color(0xFF332308),
  tertiary: Color(0xFF3E5645),
  onTertiary: Color(0xFFF7FBF8),
  tertiaryContainer: Color(0xFFD6E6DA),
  onTertiaryContainer: Color(0xFF172B1E),
  error: Color(0xFFA3261B),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFADBD7),
  onErrorContainer: Color(0xFF4A0D07),
  surface: Color(0xFFF7F1E3),
  onSurface: Color(0xFF241C15),
  surfaceDim: Color(0xFFE5DCC8),
  surfaceBright: Color(0xFFFCF9F1),
  surfaceContainerLowest: Color(0xFFFCF9F1),
  surfaceContainerLow: Color(0xFFF2EBD9),
  surfaceContainer: Color(0xFFEBE2CC),
  surfaceContainerHigh: Color(0xFFE4D9BF),
  surfaceContainerHighest: Color(0xFFDDD0B3),
  onSurfaceVariant: Color(0xFF574A3D),
  outline: Color(0xFF8C7C68),
  outlineVariant: Color(0xFFD4C6AE),
  shadow: Color(0xFF000000),
  scrim: Color(0xFF000000),
  inverseSurface: Color(0xFF332B22),
  onInverseSurface: Color(0xFFF7F1E3),
  inversePrimary: Color(0xFFE49AA6),
  surfaceTint: Color(0xFF7A2434),
);

const ColorScheme _classicDarkColorScheme = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFFE49AA6),
  onPrimary: Color(0xFF440C18),
  primaryContainer: Color(0xFF621D2B),
  onPrimaryContainer: Color(0xFFFCDCE1),
  secondary: Color(0xFFDBC088),
  onSecondary: Color(0xFF382807),
  secondaryContainer: Color(0xFF523C14),
  onSecondaryContainer: Color(0xFFF7E7C4),
  tertiary: Color(0xFFA6C9B0),
  onTertiary: Color(0xFF122D1B),
  tertiaryContainer: Color(0xFF294432),
  onTertiaryContainer: Color(0xFFD6EBD9),
  error: Color(0xFFF2A499),
  onError: Color(0xFF4F1009),
  errorContainer: Color(0xFF751E14),
  onErrorContainer: Color(0xFFFDDED9),
  surface: Color(0xFF1A1511),
  onSurface: Color(0xFFEFE6D6),
  surfaceDim: Color(0xFF14100D),
  surfaceBright: Color(0xFF3D3329),
  surfaceContainerLowest: Color(0xFF14100D),
  surfaceContainerLow: Color(0xFF221C16),
  surfaceContainer: Color(0xFF29221B),
  surfaceContainerHigh: Color(0xFF332A22),
  surfaceContainerHighest: Color(0xFF3D3329),
  onSurfaceVariant: Color(0xFFC4B5A0),
  outline: Color(0xFF8C7C68),
  outlineVariant: Color(0xFF463A2F),
  shadow: Color(0xFF000000),
  scrim: Color(0xFF000000),
  inverseSurface: Color(0xFFEFE6D6),
  onInverseSurface: Color(0xFF2B231B),
  inversePrimary: Color(0xFF7A2434),
  surfaceTint: Color(0xFFE49AA6),
);

/// Material 3 light and dark theme builders for Mneme.
abstract final class MnemeTheme {
  /// Resolves the [ColorScheme] for [brightness] and [style].
  static ColorScheme colorSchemeFor(
    Brightness brightness,
    MnemeThemeStyle style,
  ) {
    if (style == MnemeThemeStyle.classic) {
      return brightness == Brightness.dark
          ? _classicDarkColorScheme
          : _classicLightColorScheme;
    }
    return ColorScheme.fromSeed(
      seedColor: mnemeSeedColor,
      brightness: brightness,
    );
  }

  /// Builds the light [ThemeData] with [poemFontSize] and [style] applied.
  static ThemeData light({
    double poemFontSize = MnemeTypography.defaultPoemFontSize,
    MnemeThemeStyle style = MnemeThemeStyle.modern,
  }) => _build(Brightness.light, poemFontSize: poemFontSize, style: style);

  /// Builds the dark [ThemeData] with [poemFontSize] and [style] applied.
  static ThemeData dark({
    double poemFontSize = MnemeTypography.defaultPoemFontSize,
    MnemeThemeStyle style = MnemeThemeStyle.modern,
  }) => _build(Brightness.dark, poemFontSize: poemFontSize, style: style);

  static TextStyle _classicHeading(
    TextStyle style, {
    required double fontSize,
  }) => style.copyWith(
    fontFamily: mnemeClassicHeadingFontFamily,
    fontFamilyFallback: mnemeClassicFontFallback,
    fontSize: fontSize,
    fontWeight: FontWeight.w600,
  );

  static TextTheme _classicTextTheme(
    Brightness brightness,
    ColorScheme colorScheme,
  ) {
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
    ).textTheme;
    // Material 3 unlocalized TextTheme leaves fontSize null; add optical +2
    // (+1 for titleSmall) to the M3 scale for Cormorant Garamond's x-height.
    return base.copyWith(
      displayLarge: _classicHeading(base.displayLarge!, fontSize: 59),
      displayMedium: _classicHeading(base.displayMedium!, fontSize: 47),
      displaySmall: _classicHeading(base.displaySmall!, fontSize: 38),
      headlineLarge: _classicHeading(base.headlineLarge!, fontSize: 34),
      headlineMedium: _classicHeading(base.headlineMedium!, fontSize: 30),
      headlineSmall: _classicHeading(base.headlineSmall!, fontSize: 26),
      titleLarge: _classicHeading(base.titleLarge!, fontSize: 24),
      titleMedium: _classicHeading(base.titleMedium!, fontSize: 18),
      titleSmall: _classicHeading(base.titleSmall!, fontSize: 15),
    );
  }

  static SnackBarThemeData _snackBarTheme(
    Brightness brightness,
    ColorScheme colorScheme, {
    required MnemeThemeStyle style,
  }) {
    final baseBodyMedium = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
    ).textTheme.bodyMedium;
    final contentTextStyle = Typography.englishLike2021.bodyMedium!
        .merge(baseBodyMedium)
        .copyWith(color: colorScheme.onSurface);
    final radius = style == MnemeThemeStyle.classic ? 10.0 : 12.0;
    return SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: colorScheme.surfaceContainerHigh,
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: colorScheme.outlineVariant),
      ),
      contentTextStyle: contentTextStyle,
      actionTextColor: colorScheme.primary,
      disabledActionTextColor: colorScheme.onSurface.withValues(alpha: 0.38),
      closeIconColor: colorScheme.onSurfaceVariant,
      insetPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
    );
  }

  static ThemeData _build(
    Brightness brightness, {
    required double poemFontSize,
    required MnemeThemeStyle style,
  }) {
    final isDark = brightness == Brightness.dark;
    final colorScheme = colorSchemeFor(brightness, style);

    if (style == MnemeThemeStyle.classic) {
      final semantics = isDark
          ? MnemeSemanticColors.classicDark
          : MnemeSemanticColors.classicLight;
      final brand = isDark
          ? MnemeBrandTheme.classicDark
          : MnemeBrandTheme.classicLight;
      final buttonShape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
      );
      return ThemeData(
        useMaterial3: true,
        brightness: brightness,
        colorScheme: colorScheme,
        textTheme: _classicTextTheme(brightness, colorScheme),
        scaffoldBackgroundColor: colorScheme.surface,
        appBarTheme: AppBarTheme(
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          surfaceTintColor: colorScheme.surfaceTint,
          elevation: 0,
          scrolledUnderElevation: 2,
          centerTitle: false,
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          color: colorScheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: colorScheme.outlineVariant),
          ),
          margin: EdgeInsets.zero,
        ),
        navigationDrawerTheme: NavigationDrawerThemeData(
          backgroundColor: colorScheme.surfaceContainerLow,
          indicatorColor: colorScheme.secondaryContainer,
          indicatorShape: buttonShape,
          tileHeight: 48,
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(64, 48),
            shape: buttonShape,
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(64, 48),
            shape: buttonShape,
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            shape: buttonShape,
          ),
        ),
        segmentedButtonTheme: SegmentedButtonThemeData(
          style: ButtonStyle(
            minimumSize: const WidgetStatePropertyAll<Size>(Size(48, 48)),
            shape: WidgetStatePropertyAll<OutlinedBorder>(buttonShape),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: colorScheme.outlineVariant),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: colorScheme.outlineVariant),
          ),
        ),
        chipTheme: ChipThemeData(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        dialogTheme: DialogThemeData(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: colorScheme.outlineVariant),
          ),
        ),
        dividerTheme: DividerThemeData(
          color: colorScheme.outlineVariant,
          thickness: 1,
        ),
        snackBarTheme: _snackBarTheme(brightness, colorScheme, style: style),
        extensions: <ThemeExtension<dynamic>>[
          semantics,
          MnemeTypography(
            poemFontSize: poemFontSize,
            poemFontFamily: mnemeClassicPoemFontFamily,
            poemFontFamilyFallback: mnemeClassicFontFallback,
          ),
          brand,
        ],
      );
    }

    final semantics = isDark
        ? MnemeSemanticColors.dark
        : MnemeSemanticColors.light;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: colorScheme.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        surfaceTintColor: colorScheme.surfaceTint,
        elevation: 0,
        scrolledUnderElevation: 2,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colorScheme.outlineVariant),
        ),
        margin: EdgeInsets.zero,
      ),
      navigationDrawerTheme: NavigationDrawerThemeData(
        backgroundColor: colorScheme.surfaceContainerLow,
        indicatorColor: colorScheme.secondaryContainer,
        tileHeight: 48,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(minimumSize: const Size(64, 48)),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
      ),
      segmentedButtonTheme: const SegmentedButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStatePropertyAll<Size>(Size(48, 48)),
        ),
      ),
      snackBarTheme: _snackBarTheme(brightness, colorScheme, style: style),
      extensions: <ThemeExtension<dynamic>>[
        semantics,
        MnemeTypography(poemFontSize: poemFontSize),
        MnemeBrandTheme.modern,
      ],
    );
  }
}
