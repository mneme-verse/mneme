import 'package:material_ui/material_ui.dart';

/// Vector brand mark ("Rhythm M") for Mneme.
///
/// Renders five vertically centered white pill bars over a rounded
/// Deep Ink Indigo (`#253668`) container matching the launcher and web icons.
class MnemeLogo extends StatelessWidget {
  /// Creates a [MnemeLogo].
  const MnemeLogo({
    this.size = 40,
    this.backgroundColor = const Color(0xFF253668),
    this.foregroundColor = Colors.white,
    super.key,
  });

  /// Square width and height in logical pixels.
  final double size;

  /// Background fill color of the rounded badge.
  final Color backgroundColor;

  /// Fill color of the five vertical rhythm bars.
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      image: true,
      label: 'Mneme logo',
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _RhythmMPainter(
            backgroundColor: backgroundColor,
            foregroundColor: foregroundColor,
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
        Rect.fromLTWH(
          x * scale,
          y * scale,
          _barWidth * scale,
          height * scale,
        ),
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
