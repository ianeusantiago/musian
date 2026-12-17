import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

/// One screen column of a waveform: [peak] is the loudest sample magnitude,
/// [rms] an energy estimate from the min/max bins; both 0..1.
class WaveColumn {
  WaveColumn(this.peak, this.rms);
  double peak;
  double rms;
}

/// Reduces interleaved min/max bins ([minMax] = min0, max0, min1, max1, ...)
/// to exactly [width] columns. RMS is approximated per bin as the half-range
/// of a sine (half-range / sqrt 2), averaged as power over the column.
List<WaveColumn> waveColumns(Float32List minMax, int width) {
  if (width <= 0) return const [];
  final bins = minMax.length ~/ 2;
  final out = List.generate(width, (_) => WaveColumn(0, 0));
  if (bins == 0) return out;
  for (var x = 0; x < width; x++) {
    final b0 = math.min(x * bins ~/ width, bins - 1);
    final b1 = ((x + 1) * bins ~/ width).clamp(b0 + 1, bins);
    var peak = 0.0, power = 0.0;
    for (var b = b0; b < b1; b++) {
      final lo = minMax[b * 2].clamp(-1.0, 1.0), hi = minMax[b * 2 + 1].clamp(-1.0, 1.0);
      peak = math.max(peak, math.max(lo.abs(), hi.abs()));
      final half = (hi - lo) / 2;
      power += half * half / 2;
    }
    out[x]
      ..peak = peak
      ..rms = math.sqrt(power / (b1 - b0)).clamp(0.0, 1.0);
  }
  return out;
}

/// Mirrored waveform: a soft peak envelope with a denser RMS body.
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
    if (size.width <= 0 || peaks.isEmpty) return;
    final cols = waveColumns(peaks, size.width.floor());
    final mid = size.height / 2;
    final half = size.height / 2;
    final soft = Paint()..color = color.withValues(alpha: color.a * .45);
    final body = Paint()..color = color;
    for (var x = 0; x < cols.length; x++) {
      final c = cols[x];
      final p = math.max(c.peak * half, .5);
      canvas.drawRect(Rect.fromLTRB(x.toDouble(), mid - p, x + 1.0, mid + p), soft);
      final r = math.max(c.rms * half, .5);
      canvas.drawRect(Rect.fromLTRB(x.toDouble(), mid - r, x + 1.0, mid + r), body);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter old) => old.peaks != peaks || old.color != color;
}
