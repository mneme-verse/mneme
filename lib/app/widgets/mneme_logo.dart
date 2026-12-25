import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';

/// Vector brand mark ("Rhythm M") for Mneme.
///
/// Renders five vertically centered pill bars over a rounded container matching
/// the active [MnemeBrandTheme] palette (Deep Ink Indigo `#253668` in Modern,
/// burgundy binding in Classic).
class MnemeLogo extends StatelessWidget {
  /// Creates a [MnemeLogo].
  const MnemeLogo({
    this.size = 40,
    this.backgroundColor,
    this.foregroundColor,
    super.key,
  });

  /// Square width and height in logical pixels.
  final double size;

  /// Optional override for the background fill color of the rounded badge.
  final Color? backgroundColor;

  /// Optional override for the fill color of the five vertical rhythm bars.
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final brand = MnemeBrandTheme.of(context);
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _RhythmMPainter(
            backgroundColor: backgroundColor ?? brand.logoBackground,
            foregroundColor: foregroundColor ?? brand.logoForeground,
          ),
        ),
      ),
    );
  }
}

class _RhythmMPainter extends CustomPainter {
  const _RhythmMPainter({
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final Color backgroundColor;
  final Color foregroundColor;

  static const double _viewBox = 64;
  static const double _barWidth = 6.5;
  static const List<(double x, double height)> _bars = <(double, double)>[
    (11, 38),
    (20.5, 22),
    (28.75, 14),
    (37, 22),
    (46.5, 38),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / _viewBox;
    final bgRect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(14 * scale),
    );
    canvas.drawRRect(bgRect, Paint()..color = backgroundColor);

    final fgPaint = Paint()..color = foregroundColor;
    final barRadius = Radius.circular((_barWidth * scale) / 2);
    for (final (x, height) in _bars) {
      final y = (_viewBox - height) / 2;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x * scale, y * scale, _barWidth * scale, height * scale),
        barRadius,
      );
      canvas.drawRRect(rect, fgPaint);
    }
  }

  @override
  bool shouldRepaint(_RhythmMPainter oldDelegate) {
    return oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.foregroundColor != foregroundColor;
  }
}
