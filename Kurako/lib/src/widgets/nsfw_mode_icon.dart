import 'package:material_ui/material_ui.dart';

/// Devil-heart icon (小恶魔爱心) used to toggle the strict NSFW (里) mode
/// without displaying any text label.
class NsfwModeIcon extends StatelessWidget {
  const NsfwModeIcon({
    super.key,
    required this.active,
    this.size = 22,
    this.color,
  });

  final bool active;
  final double size;
  final Color? color;

  static const activeColor = Color(0xFFE91E63);

  @override
  Widget build(BuildContext context) {
    final resolvedColor =
        color ??
        (active
            ? activeColor
            : Theme.of(context).colorScheme.onSurfaceVariant);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _DevilHeartPainter(
          color: resolvedColor,
          filled: active,
        ),
      ),
    );
  }
}

class _DevilHeartPainter extends CustomPainter {
  const _DevilHeartPainter({required this.color, required this.filled});

  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final paint = Paint()
      ..color = color
      ..style = filled ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = w * 0.085
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    // Heart body (shifted slightly down to leave room for the horns).
    final heart = Path()
      ..moveTo(w * 0.50, h * 0.84)
      ..cubicTo(w * 0.14, h * 0.62, w * 0.10, h * 0.34, w * 0.28, h * 0.26)
      ..cubicTo(w * 0.39, h * 0.21, w * 0.47, h * 0.29, w * 0.50, h * 0.36)
      ..cubicTo(w * 0.53, h * 0.29, w * 0.61, h * 0.21, w * 0.72, h * 0.26)
      ..cubicTo(w * 0.90, h * 0.34, w * 0.86, h * 0.62, w * 0.50, h * 0.84)
      ..close();

    // Left horn.
    final leftHorn = Path()
      ..moveTo(w * 0.23, h * 0.28)
      ..quadraticBezierTo(w * 0.16, h * 0.16, w * 0.20, h * 0.06)
      ..quadraticBezierTo(w * 0.28, h * 0.14, w * 0.33, h * 0.24)
      ..close();

    // Right horn.
    final rightHorn = Path()
      ..moveTo(w * 0.77, h * 0.28)
      ..quadraticBezierTo(w * 0.84, h * 0.16, w * 0.80, h * 0.06)
      ..quadraticBezierTo(w * 0.72, h * 0.14, w * 0.67, h * 0.24)
      ..close();

    canvas
      ..drawPath(leftHorn, paint)
      ..drawPath(rightHorn, paint)
      ..drawPath(heart, paint);

    // Small devil tail curling out from the bottom-right with a pointed tip.
    final tailPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.08
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final tail = Path()
      ..moveTo(w * 0.50, h * 0.83)
      ..cubicTo(w * 0.64, h * 0.95, w * 0.82, h * 0.91, w * 0.87, h * 0.79);
    canvas.drawPath(tail, tailPaint);

    final tip = Path()
      ..moveTo(w * 0.87, h * 0.79)
      ..lineTo(w * 0.94, h * 0.71)
      ..lineTo(w * 0.81, h * 0.74)
      ..close();
    canvas.drawPath(
      tip,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(_DevilHeartPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.filled != filled;
}
