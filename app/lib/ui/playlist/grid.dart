import 'package:material_ui/material_ui.dart';

const double kLaneHeight = 44;

/// Lane lines plus bar/beat/step lines scaled by zoom. Local x = time axis px.
class GridPainter extends CustomPainter {
  GridPainter({
    required this.pxPerBeat,
    required this.bar,
    required this.lane,
    this.loopStartPx,
    this.loopEndPx,
    required this.loopColor,
  });
  final double pxPerBeat;
  final Color bar, lane, loopColor;
  final double? loopStartPx, loopEndPx;

  @override
  void paint(Canvas canvas, Size size) {
    if (loopStartPx != null) {
      canvas.drawRect(
        Rect.fromLTRB(loopStartPx!, 0, loopEndPx!, size.height),
        Paint()..color = loopColor,
      );
    }
    final barP = Paint()..color = bar;
    final beatP = Paint()..color = bar.withValues(alpha: bar.a * .5);
    final stepP = Paint()..color = bar.withValues(alpha: bar.a * .25);
    final step = pxPerBeat / 4;
    final showSteps = step >= 8;
    final showBeats = pxPerBeat >= 14;
    final beats = (size.width / pxPerBeat).ceil();
    for (var b = 1; b <= beats; b++) {
      final x = b * pxPerBeat - 1;
      if (showSteps) {
        for (var s = 1; s < 4; s++) {
          canvas.drawRect(Rect.fromLTWH(x - pxPerBeat + s * step, 0, 1, size.height), stepP);
        }
      }
      if (b % 4 == 0) {
        canvas.drawRect(Rect.fromLTWH(x, 0, 1, size.height), barP);
      } else if (showBeats) {
        canvas.drawRect(Rect.fromLTWH(x, 0, 1, size.height), beatP);
      }
    }
    final lp = Paint()..color = lane;
    for (var y = kLaneHeight - 1; y < size.height; y += kLaneHeight) {
      canvas.drawRect(Rect.fromLTWH(0, y, size.width, 1), lp);
    }
  }

  @override
  bool shouldRepaint(GridPainter o) =>
      o.pxPerBeat != pxPerBeat ||
      o.bar != bar ||
      o.lane != lane ||
      o.loopStartPx != loopStartPx ||
      o.loopEndPx != loopEndPx;
}
