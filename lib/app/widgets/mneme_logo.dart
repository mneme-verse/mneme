import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';

/// Vector brand mark ("Mneme Lyre") for Mneme.
///
/// Renders the three-stringed lyre emblem over a rounded container matching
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

  /// Optional override for the fill color of the lyre emblem.
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final brand = MnemeBrandTheme.of(context);
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _LyrePainter(
            backgroundColor: backgroundColor ?? brand.logoBackground,
            foregroundColor: foregroundColor ?? brand.logoForeground,
          ),
        ),
      ),
    );
  }
}

class _LyrePainter extends CustomPainter {
  const _LyrePainter({
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final Color backgroundColor;
  final Color foregroundColor;

  static const double _viewBox = 64;
  static const double _opticalShiftY = 0.25;
  static const List<double> _stringXs = <double>[24.2, 30.7, 37.2];

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / _viewBox;
    final bgRect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(14 * s),
    );
    canvas
      ..drawRRect(bgRect, Paint()..color = backgroundColor)
      ..save()
      ..translate(0, _opticalShiftY * s);

    final strokePaint = Paint()
      ..color = foregroundColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.4 * s
      ..strokeCap = StrokeCap.round;

    final framePath = Path()
      ..moveTo(20.5 * s, 15 * s)
      ..cubicTo(14.5 * s, 15 * s, 13 * s, 20 * s, 14 * s, 27 * s)
      ..cubicTo(15.2 * s, 35.4 * s, 17 * s, 48.5 * s, 32 * s, 48.5 * s)
      ..cubicTo(47 * s, 48.5 * s, 48.8 * s, 35.4 * s, 50 * s, 27 * s)
      ..cubicTo(51 * s, 20 * s, 49.5 * s, 15 * s, 43.5 * s, 15 * s);
    canvas.drawPath(framePath, strokePaint);

    final fgPaint = Paint()..color = foregroundColor;

    final yokeRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(14 * s, 19.3 * s, 36 * s, 3.4 * s),
      Radius.circular(1.7 * s),
    );
    canvas.drawRRect(yokeRect, fgPaint);

    final basePath = Path()
      ..moveTo(18.8 * s, 42.5 * s)
      ..quadraticBezierTo(32 * s, 44.3 * s, 45.2 * s, 42.5 * s)
      ..cubicTo(43.2 * s, 47.2 * s, 38.5 * s, 49.5 * s, 32 * s, 49.5 * s)
      ..cubicTo(25.5 * s, 49.5 * s, 20.8 * s, 47.2 * s, 18.8 * s, 42.5 * s)
      ..close();
    canvas.drawPath(basePath, fgPaint);

    for (final x in _stringXs) {
      canvas.drawRect(Rect.fromLTWH(x * s, 21 * s, 2.6 * s, 23.5 * s), fgPaint);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_LyrePainter oldDelegate) {
    return oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.foregroundColor != foregroundColor;
  }
}
