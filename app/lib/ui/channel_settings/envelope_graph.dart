import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../state/sampler_settings.dart';

/// Draws one INS envelope (DAHDSR + tension) from its normalised params.
/// Segment widths follow the engine's seconds; a short gap holds sustain.
class EnvelopeGraphPainter extends CustomPainter {
  EnvelopeGraphPainter({
    required this.on,
    required this.delay,
    required this.attack,
    required this.hold,
    required this.decay,
    required this.sustain,
    required this.release,
    required this.attackTension,
    required this.decayTension,
    required this.releaseTension,
    required this.line,
    required this.grid,
    required this.fill,
  });

  /// From a channel's flat params for target [t] (1..4).
  factory EnvelopeGraphPainter.of(List<double> ps, int t,
      {required Color line, required Color grid, required Color fill}) {
    double v(int p) => ps[insEnv(t, p)];
    return EnvelopeGraphPainter(
      on: v(InsP.on) >= 0.5,
      delay: v(InsP.delay),
      attack: v(InsP.attack),
      hold: v(InsP.hold),
      decay: v(InsP.decay),
      sustain: v(InsP.sustain),
      release: v(InsP.release),
      attackTension: v(InsP.attackTension),
      decayTension: v(InsP.decayTension),
      releaseTension: v(InsP.releaseTension),
      line: line,
      grid: grid,
      fill: fill,
    );
  }

  final bool on;
  final double delay, attack, hold, decay, sustain, release;
  final double attackTension, decayTension, releaseTension;
  final Color line, grid, fill;

  /// Engine curve: progress p → p^(2^(3t)).
  static double shape(double p, double t) => math.pow(p, math.pow(2, 3 * t)).toDouble();

  @override
  void paint(Canvas canvas, Size size) {
    final g = Paint()
      ..color = grid
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height - .5), Offset(size.width, size.height - .5), g);
    // Seconds per segment; the sustain plateau gets a fixed share.
    final segs = [
      insEnvSeconds(InsP.delay, delay),
      insEnvSeconds(InsP.attack, attack),
      insEnvSeconds(InsP.hold, hold),
      insEnvSeconds(InsP.decay, decay),
      0.0,
      insEnvSeconds(InsP.release, release),
    ];
    final total = segs.fold(0.0, (a, b) => a + b);
    segs[4] = math.max(total * .25, .05);
    final sum = total + segs[4];
    final w = size.width, h = size.height - 2;
    Offset at(double sec, double level) => Offset(sec / sum * w, 1 + (1 - level) * h);
    final path = Path()..moveTo(0, at(0, 0).dy);
    var x = segs[0];
    path.lineTo(at(x, 0).dx, at(x, 0).dy);
    void curve(double len, double from, double to, double tension) {
      const n = 24;
      for (var i = 1; i <= n; i++) {
        final pr = shape(i / n, tension);
        final o = at(x + len * i / n, from + (to - from) * pr);
        path.lineTo(o.dx, o.dy);
      }
      x += len;
    }

    curve(segs[1], 0, 1, attackTension);
    x += segs[2];
    path.lineTo(at(x, 1).dx, at(x, 1).dy);
    curve(segs[3], 1, sustain, decayTension);
    x += segs[4];
    path.lineTo(at(x, sustain).dx, at(x, sustain).dy);
    curve(segs[5], sustain, 0, releaseTension);
    final area = Path.from(path)
      ..lineTo(w, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(area, Paint()..color = fill.withValues(alpha: on ? .25 : .08));
    canvas.drawPath(
      path,
      Paint()
        ..color = on ? line : line.withValues(alpha: .4)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(EnvelopeGraphPainter o) =>
      o.on != on ||
      o.delay != delay ||
      o.attack != attack ||
      o.hold != hold ||
      o.decay != decay ||
      o.sustain != sustain ||
      o.release != release ||
      o.attackTension != attackTension ||
      o.decayTension != decayTension ||
      o.releaseTension != releaseTension ||
      o.line != line ||
      o.grid != grid ||
      o.fill != fill;
}
