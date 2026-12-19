import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';

/// [count] values of [points] evenly spaced over ticks [from]..[to]
/// (same formula as the engine: [evalPoints]).
List<double> curveSamples(List<AutoPoint> points,
    {required double from, required double to, required int count}) => [
      for (var i = 0; i < count; i++)
        evalPoints(points, count == 1 ? from : from + (to - from) * i / (count - 1)),
    ];

/// Draws an automation curve: ticks [from]..[to] across the width, value 0..1
/// bottom to top. Used inside Playlist clips and by the point editor.
class CurvePainter extends CustomPainter {
  CurvePainter({
    required this.points,
    required this.from,
    required this.to,
    required this.color,
    this.fill = true,
  });
  final List<AutoPoint> points;
  final double from, to;
  final Color color;
  final bool fill;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || size.width <= 0 || to <= from) return;
    final n = size.width.clamp(2, 4096).round();
    final ys = curveSamples(points, from: from, to: to, count: n);
    final line = Path();
    for (var i = 0; i < n; i++) {
      final x = size.width * i / (n - 1);
      final y = size.height * (1 - ys[i]);
      i == 0 ? line.moveTo(x, y) : line.lineTo(x, y);
    }
    if (fill) {
      final area = Path.from(line)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(area, Paint()..color = color.withValues(alpha: .18));
    }
    canvas.drawPath(
        line,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(CurvePainter o) =>
      !identical(o.points, points) || o.from != from || o.to != to || o.color != color;
}
