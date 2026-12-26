import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Custom Material-style Mikan (蜜柑计划) tangerine icon for navigation & buttons.
class MikanIcon extends StatelessWidget {
  const MikanIcon({
    super.key,
    this.size = 24,
    this.color,
    this.filled = false,
  });

  final double size;
  final Color? color;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final resolvedColor =
        color ?? IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurface;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _MikanPainter(color: resolvedColor, filled: filled),
      ),
    );
  }
}

class _MikanPainter extends CustomPainter {
  const _MikanPainter({required this.color, required this.filled});

  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final strokeW = math.max(1.5, w * 0.08);

    // Tangerine body: slightly flattened plump circle positioned in lower 72%.
    final bodyRect = Rect.fromCenter(
      center: Offset(w * 0.50, h * 0.60),
      width: w * 0.78,
      height: h * 0.66,
    );

    if (filled) {
      final fillPaint = Paint()
        ..color = color
        ..style = PaintingStyle.fill;
      canvas.drawOval(bodyRect, fillPaint);

      // Subtle glossy crescent highlight on upper-left of tangerine.
      final shinePaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.32)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = strokeW * 0.85;
      final shineRect = Rect.fromCenter(
        center: Offset(w * 0.48, h * 0.60),
        width: w * 0.54,
        height: h * 0.44,
      );
      canvas.drawArc(shineRect, math.pi * 1.10, math.pi * 0.34, false, shinePaint);
    } else {
      final outlinePaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawOval(bodyRect, outlinePaint);

      // Subtle small highlight arc inside outline mode for crisp tangerine feel.
      final innerArc = Rect.fromCenter(
        center: Offset(w * 0.48, h * 0.60),
        width: w * 0.48,
        height: h * 0.38,
      );
      canvas.drawArc(
        innerArc,
        math.pi * 1.12,
        math.pi * 0.28,
        false,
        outlinePaint..strokeWidth = strokeW * 0.78,
      );
    }

    // Small stem at top center of the fruit.
    final stemPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeW
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(w * 0.50, h * 0.27),
      Offset(w * 0.47, h * 0.14),
      stemPaint,
    );

    // Leaf sprouting to the upper right.
    final leafPath = Path()
      ..moveTo(w * 0.50, h * 0.25)
      ..quadraticBezierTo(w * 0.66, h * 0.08, w * 0.82, h * 0.19)
      ..quadraticBezierTo(w * 0.68, h * 0.32, w * 0.50, h * 0.25)
      ..close();

    final leafPaint = Paint()
      ..color = color
      ..style = filled ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = strokeW * 0.9
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(leafPath, leafPaint);
  }

  @override
  bool shouldRepaint(covariant _MikanPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.filled != filled;
}
