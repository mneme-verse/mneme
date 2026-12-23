import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// Deep Ink Indigo seed color shared with the Rhythm M launcher icon.
const Color mnemeSeedColor = Color(0xFF253668);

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

  /// Light theme semantic palette (WCAG AA verified contrast ratios).
  static const MnemeSemanticColors light = MnemeSemanticColors(
    success: Color(0xFF1B6E3A),
    onSuccess: Color(0xFFFFFFFF),
    successContainer: Color(0xFFC8F0D2),
    onSuccessContainer: Color(0xFF0A391B),
    warning: Color(0xFF8A4B08),
    warningContainer: Color(0xFFFFE4BE),
    onWarningContainer: Color(0xFF472400),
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
  }) {
    return MnemeSemanticColors(
      success: success ?? this.success,
      onSuccess: onSuccess ?? this.onSuccess,
      successContainer: successContainer ?? this.successContainer,
      onSuccessContainer: onSuccessContainer ?? this.onSuccessContainer,
      warning: warning ?? this.warning,
      warningContainer: warningContainer ?? this.warningContainer,
      onWarningContainer: onWarningContainer ?? this.onWarningContainer,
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
    );
  }
}

/// Configurable serif typography settings for poem reading and recitation.
@immutable
class MnemeTypography extends ThemeExtension<MnemeTypography> {
  const MnemeTypography({this.poemFontSize = defaultPoemFontSize});

  /// Default reading size in logical pixels.
  static const double defaultPoemFontSize = 18;

  /// Minimum user-selectable reading size.
  static const double minPoemFontSize = 14;

  /// Maximum user-selectable reading size.
  static const double maxPoemFontSize = 24;

  /// Preferred poem font size configured by the user.
  final double poemFontSize;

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
      fontFamily: 'Georgia',
      fontFamilyFallback: const <String>[
        'Noto Serif',
        'Liberation Serif',
        'Times New Roman',
        'serif',
      ],
      fontSize: resolvedSize,
      height: 1.65,
      color: theme.colorScheme.onSurface,
    );
  }

  @override
  MnemeTypography copyWith({double? poemFontSize}) {
    return MnemeTypography(poemFontSize: poemFontSize ?? this.poemFontSize);
  }

  @override
  MnemeTypography lerp(ThemeExtension<MnemeTypography>? other, double t) {
    if (other is! MnemeTypography) return this;
    return MnemeTypography(
      poemFontSize: lerpDouble(poemFontSize, other.poemFontSize, t)!,
    );
  }
}

/// Material 3 light and dark theme builders for Mneme.
abstract final class MnemeTheme {
  /// Builds the light [ThemeData] with [poemFontSize] applied.
  static ThemeData light({
    double poemFontSize = MnemeTypography.defaultPoemFontSize,
  }) => _build(Brightness.light, poemFontSize: poemFontSize);

  /// Builds the dark [ThemeData] with [poemFontSize] applied.
  static ThemeData dark({
    double poemFontSize = MnemeTypography.defaultPoemFontSize,
  }) => _build(Brightness.dark, poemFontSize: poemFontSize);

  static ThemeData _build(
    Brightness brightness, {
    required double poemFontSize,
  }) {
    final isDark = brightness == Brightness.dark;
    final colorScheme = ColorScheme.fromSeed(
      seedColor: mnemeSeedColor,
      brightness: brightness,
    );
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
      extensions: <ThemeExtension<dynamic>>[
        semantics,
        MnemeTypography(poemFontSize: poemFontSize),
      ],
    );
  }
}
