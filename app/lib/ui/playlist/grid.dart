import 'package:material_ui/material_ui.dart';

import '../../state/markers.dart';

const double kLaneHeight = 44;

/// Lane lines plus bar/beat/step lines scaled by zoom. Local x = time axis px.
class GridPainter extends CustomPainter {
  GridPainter({
    required this.pxPerBeat,
    required this.bars,
    required this.bar,
    required this.lane,
    this.loopStartPx,
    this.loopEndPx,
    required this.loopColor,
  });
  final double pxPerBeat;
  final BarMap bars;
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
    final showBeats = pxPerBeat >= 14;
    double px(int t) => t / 96 * pxPerBeat;
    void line(double x, Paint p) => canvas.drawRect(Rect.fromLTWH(x - 1, 0, 1, size.height), p);
    for (var b = 0;; b++) {
      final start = bars.barStart(b);
      if (px(start) > size.width) break;
      final next = bars.barStart(b + 1);
      final beat = bars.beatTicksAt(start);
      final step = beat / 4;
      final showSteps = px(beat) / 4 >= 8;
      if (b > 0) line(px(start), barP);
      for (var t = start; t < next; t += beat) {
        if (t > start && showBeats) line(px(t), beatP);
        if (showSteps) {
          for (var k = 1; k < 4; k++) {
            final st = t + k * step;
            if (st < next) line(px(st.round()), stepP);
          }
        }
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
      !identical(o.bars, bars) ||
      o.bar != bar ||
      o.lane != lane ||
      o.loopStartPx != loopStartPx ||
      o.loopEndPx != loopEndPx;
}
