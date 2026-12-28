import 'package:flutter/material.dart';
import 'package:sona/core/theme/sona_theme.dart';

/// Geometric 5-bar soundwave mark matching the studio design language.
class SonaLogoMark extends StatelessWidget {
  const SonaLogoMark({
    super.key,
    this.size = 24,
    this.color,
  });

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.palette.accent;
    return CustomPaint(
      size: Size.square(size),
      painter: _SonaLogoPainter(c),
    );
  }
}

class _SonaLogoPainter extends CustomPainter {
  _SonaLogoPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    const bars = [
      (0.14, 0.36),
      (0.32, 0.72),
      (0.50, 0.96),
      (0.68, 0.62),
      (0.86, 0.30),
    ];
    final bw = size.width * 0.11;
    final radius = Radius.circular(bw / 2);

    for (final (bx, bh) in bars) {
      final h = size.height * bh;
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(size.width * bx, size.height * 0.5),
          width: bw,
          height: h,
        ),
        radius,
      );
      canvas.drawRRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(_SonaLogoPainter oldDelegate) => oldDelegate.color != color;
}
