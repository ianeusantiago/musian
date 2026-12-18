import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';

/// FL-style L/R peak meter: green → yellow → red, full at 1.0 (0 dBFS);
/// 0, NaN and −∞ show as empty.
class MixerMeter extends StatelessWidget {
  const MixerMeter({super.key, required this.left, required this.right});
  final double left, right;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return CustomPaint(
      painter: MeterPainter(left, right, p),
      size: Size.infinite,
    );
  }
}

class MeterPainter extends CustomPainter {
  MeterPainter(double l, double r, this.p)
      : fillL = _fill(l),
        fillR = _fill(r);

  final double fillL, fillR;
  final MusianPalette p;

  static double _fill(double v) => v.isFinite && v > 0 ? (v > 1 ? 1.0 : v) : 0.0;

  @override
  void paint(Canvas canvas, Size size) {
    const gap = 1.0;
    final w = (size.width - gap) / 2;
    final bg = Paint()..color = p.faderTrack;
    final full = Rect.fromLTWH(0, 0, size.width, size.height);
    final grad = Paint()
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: [p.meterGreen, p.meterGreen, p.meterYellow, p.meterRed],
        stops: const [0, .6, .85, 1],
      ).createShader(full);
    for (final (x, f) in [(0.0, fillL), (w + gap, fillR)]) {
      canvas.drawRect(Rect.fromLTWH(x, 0, w, size.height), bg);
      if (f <= 0) continue;
      final h = size.height * f;
      canvas.drawRect(Rect.fromLTWH(x, size.height - h, w, h), grad);
    }
  }

  @override
  bool shouldRepaint(MeterPainter old) => old.fillL != fillL || old.fillR != fillR || old.p != p;
}
