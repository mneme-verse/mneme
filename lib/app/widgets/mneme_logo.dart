import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';

/// Vector brand mark ("Mneme Lyre") for Mneme.
///
/// Renders the three-stringed classical lyre emblem over a rounded container
/// matching the active [MnemeBrandTheme] palette (Deep Ink Indigo `#253668` in
/// Modern, burgundy binding in Classic).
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
  static const double _opticalShiftY = 0.3;
  static const List<double> _stringXs = <double>[25.5, 31, 36.5];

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
      ..strokeWidth = 3.8 * s
      ..strokeCap = StrokeCap.round;

    final leftHorn = Path()
      ..moveTo(14 * s, 13.5 * s)
      ..cubicTo(15.5 * s, 15.5 * s, 18 * s, 17.8 * s, 17.8 * s, 21.5 * s)
      ..cubicTo(17.6 * s, 25 * s, 14.2 * s, 27.2 * s, 14.2 * s, 31.5 * s)
      ..cubicTo(14.2 * s, 36.8 * s, 17 * s, 41.2 * s, 22 * s, 43 * s);
    final rightHorn = Path()
      ..moveTo(50 * s, 13.5 * s)
      ..cubicTo(48.5 * s, 15.5 * s, 46 * s, 17.8 * s, 46.2 * s, 21.5 * s)
      ..cubicTo(46.4 * s, 25 * s, 49.8 * s, 27.2 * s, 49.8 * s, 31.5 * s)
      ..cubicTo(49.8 * s, 36.8 * s, 47 * s, 41.2 * s, 42 * s, 43 * s);
    canvas
      ..drawPath(leftHorn, strokePaint)
      ..drawPath(rightHorn, strokePaint);

    final fgPaint = Paint()..color = foregroundColor;

    final yokeRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(13.5 * s, 18.6 * s, 37 * s, 3 * s),
      Radius.circular(1.5 * s),
    );
    final basePath = Path()
      ..moveTo(20.5 * s, 40.2 * s)
      ..quadraticBezierTo(32 * s, 41.8 * s, 43.5 * s, 40.2 * s)
      ..cubicTo(43 * s, 46.2 * s, 39 * s, 49.4 * s, 32 * s, 49.4 * s)
      ..cubicTo(25 * s, 49.4 * s, 21 * s, 46.2 * s, 20.5 * s, 40.2 * s)
      ..close();
    final footRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(24.5 * s, 48.8 * s, 15 * s, 3 * s),
      Radius.circular(1.5 * s),
    );
    canvas
      ..drawRRect(yokeRect, fgPaint)
      ..drawPath(basePath, fgPaint)
      ..drawRRect(footRect, fgPaint);

    for (final x in _stringXs) {
      canvas.drawRect(
        Rect.fromLTWH(x * s, 20 * s, 2 * s, 22 * s),
        fgPaint,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_LyrePainter oldDelegate) {
    return oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.foregroundColor != foregroundColor;
  }
}
