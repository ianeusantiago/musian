import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

/// Draws interleaved (min, max) peaks as a mirrored waveform.
class Waveform extends StatelessWidget {
  const Waveform({super.key, required this.peaks, required this.color});

  final Float32List peaks;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _WaveformPainter(peaks, color), size: Size.infinite);
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter(this.peaks, this.color);

  final Float32List peaks;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final bins = peaks.length ~/ 2;
    if (bins == 0 || size.width <= 0) return;
    final mid = size.height / 2;
    final half = size.height / 2 * 0.9;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    final cols = size.width.floor().clamp(1, 1 << 20);
    for (var x = 0; x < cols; x++) {
      final b0 = x * bins ~/ cols;
      final b1 = ((x + 1) * bins ~/ cols).clamp(b0 + 1, bins);
      var lo = 0.0, hi = 0.0;
      for (var b = b0; b < b1; b++) {
        if (peaks[b * 2] < lo) lo = peaks[b * 2];
        if (peaks[b * 2 + 1] > hi) hi = peaks[b * 2 + 1];
      }
      canvas.drawLine(Offset(x + 0.5, mid - hi.clamp(-1.0, 1.0) * half),
          Offset(x + 0.5, mid - lo.clamp(-1.0, 1.0) * half + 0.5), paint);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter old) => old.peaks != peaks || old.color != color;
}
